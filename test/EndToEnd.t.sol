// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IPayable} from "@reactive/interfaces/IPayable.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/interfaces/ISystemContract.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {VaultCallback} from "../src/VaultCallback.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";
import {MockSystem} from "./mocks/MockSystem.sol";

/// @notice Walks the whole path a real rebalance takes:
/// `RateUpdated` log on Sepolia -> `react()` on Reactive Lasna -> a callback request
/// -> the callback proxy on Sepolia -> `VaultCallback.onRebalance` -> the vault moves
/// the funds. The only piece the test stands in for is the proxy's delivery: it reads
/// the callback request the reactive contract made and replays it, injecting the
/// reactive contract's address into the first argument exactly as the proxy does.
contract EndToEndTest is Test {
    uint256 constant SEPOLIA = 11155111;
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address payable constant PROXY = payable(address(0xBEEF));

    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    LendingRebalancer rsc;
    VaultCallback callback;

    address alice = address(0xA11CE);

    function setUp() public {
        MockSystem mock = new MockSystem();
        vm.etch(SYSTEM, address(mock).code);

        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 600);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        rsc = new LendingRebalancer(
            SEPOLIA, address(poolA), address(poolB), address(vault), 100, 1_000_000
        );
        callback = new VaultCallback(IPayable(PROXY), address(rsc), vault);
        vault.setExecutor(address(callback));
        rsc.setCallbackContract(address(callback));
        vm.deal(alice, 100 ether);
    }

    function _rateLog(address pool, uint256 rate)
        internal
        view
        returns (IReactive.LogRecord memory l)
    {
        l.chainId = SEPOLIA;
        l.contractAddress = pool;
        l.topic0 = rsc.RATE_UPDATED_TOPIC();
        l.data = abi.encode(rate, 0);
    }

    function _deliverLastCallback() internal returns (bool) {
        ISystemContract.CallbackConfiguration_V_1_0 memory req =
            MockSystem(payable(SYSTEM)).lastRequest();
        assertEq(req.chainId, SEPOLIA);
        assertEq(req.recipient, address(callback));
        // decode the payload the reactive contract asked for
        (address injected) = abi.decode(_argsOf(req.payload), (address));
        assertEq(injected, address(0));
        // the proxy overwrites that argument with the sender's address
        vm.prank(PROXY);
        return callback.onRebalance(address(rsc));
    }

    function _argsOf(bytes memory payload) internal pure returns (bytes memory args) {
        args = new bytes(payload.length - 4);
        for (uint256 i = 4; i < payload.length; i++) {
            args[i - 4] = payload[i];
        }
    }

    function testDepositThenRateFlipMovesTheMoney() public {
        // 1. user deposits once; the vault picks the better pool (B, 600 bps)
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        assertEq(poolB.balanceOf(address(vault)), 10 ether);

        // 2. both pools report so the reactive contract has a baseline
        IReactive.LogRecord memory lb = _rateLog(address(poolB), 600);
        vm.prank(SYSTEM);
        rsc.react(lb);
        poolA.setRate(550); // within threshold of B, so no callback
        IReactive.LogRecord memory la = _rateLog(address(poolA), 550);
        vm.prank(SYSTEM);
        rsc.react(la);

        // 3. pool A overtakes pool B by 400 bps: the log drives the decision
        poolA.setRate(1000); // the pool itself moves, and its log carries the news
        IReactive.LogRecord memory flip = _rateLog(address(poolA), 1000);
        vm.prank(SYSTEM);
        rsc.react(flip);
        assertEq(rsc.callbacks(), 1);

        // 4. a repeated winner and a still-behind pool must not request again
        poolA.setRate(1100);
        IReactive.LogRecord memory same = _rateLog(address(poolA), 1100);
        vm.prank(SYSTEM);
        rsc.react(same);
        poolB.setRate(700); // still behind pool A
        IReactive.LogRecord memory behind = _rateLog(address(poolB), 700);
        vm.prank(SYSTEM);
        rsc.react(behind);
        assertEq(rsc.callbacks(), 1);

        // the proxy delivers the callback the flip produced
        bool moved = _deliverLastCallback();
        assertTrue(moved);
        assertEq(poolA.balanceOf(address(vault)), 10 ether);
        assertEq(poolB.balanceOf(address(vault)), 0);
        assertEq(vault.totalAssets(), 10 ether);

        // 5. the user can still withdraw the full principal
        vm.prank(alice);
        vault.withdraw(10 ether);
        assertEq(alice.balance, 100 ether);
    }
}
