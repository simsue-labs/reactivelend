// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {VaultCallback} from "../src/VaultCallback.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";

/// @notice Walks the whole path a real rebalance takes:
/// rate log on Sepolia -> react() on Reactive Network -> Callback ->
/// callback proxy on Sepolia -> VaultCallback -> vault moves the funds.
/// The only piece the test stands in for is the proxy's delivery, which it does
/// by reading the Callback the reactive contract emitted and replaying it.
contract EndToEndTest is Test {
    uint256 constant SEPOLIA = 11155111;
    address constant SYSTEM = 0x0000000000000000000000000000000000fffFfF;
    address constant PROXY = address(0xBEEF);

    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    LendingRebalancer rsc;
    VaultCallback callback;

    address alice = address(0xA11CE);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 600);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        rsc = new LendingRebalancer(SEPOLIA, address(poolA), address(poolB), address(vault), 100, 300_000);
        callback = new VaultCallback(PROXY, address(rsc), vault);
        vault.setExecutor(address(callback));
        vm.deal(alice, 100 ether);
    }

    function _rateLog(address pool, uint256 rate) internal view returns (IReactive.LogRecord memory l) {
        l.chain_id = SEPOLIA;
        l._contract = pool;
        l.topic_0 = rsc.RATE_UPDATED_TOPIC();
        l.data = abi.encode(rate, 0);
    }

    function _deliverLastCallback() internal returns (bool) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] != keccak256("Callback(uint256,address,uint64,bytes)")) continue;
            // gas_limit is an indexed topic, so only the payload is in data
            uint64 gasLimit = uint64(uint256(logs[i].topics[3]));
            bytes memory payload = abi.decode(logs[i].data, (bytes));
            assertEq(gasLimit, 300_000);
            assertEq(payload, abi.encodeWithSignature("rebalance()"));
            vm.prank(PROXY);
            return callback.onRebalance(address(rsc));
        }
        return false;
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
        vm.recordLogs();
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
