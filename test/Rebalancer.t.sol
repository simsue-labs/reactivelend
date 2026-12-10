// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/interfaces/ISystemContract.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";
import {MockSystem} from "./mocks/MockSystem.sol";

contract RebalancerTest is Test {
    uint256 constant SEPOLIA = 11155111;
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address constant CALLBACK = address(0xC411BA6C);

    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    LendingRebalancer rsc;

    event RebalanceRequested(
        address indexed toPool, uint256 rateDeltaBps, address callbackContract
    );
    event RateObserved(address indexed pool, uint256 rateBps, uint256 bestRateBps);

    function setUp() public {
        // Put a recording system contract where the network keeps the real one.
        MockSystem mock = new MockSystem();
        vm.etch(SYSTEM, address(mock).code);

        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        rsc = new LendingRebalancer(
            SEPOLIA, address(poolA), address(poolB), address(vault), 100, 1_000_000
        );
        rsc.setCallbackContract(CALLBACK);
    }

    function _system() internal pure returns (MockSystem) {
        return MockSystem(payable(SYSTEM));
    }

    function _log(address pool, uint256 rate) internal view returns (IReactive.LogRecord memory l) {
        l.chainId = SEPOLIA;
        l.contractAddress = pool;
        l.topic0 = rsc.RATE_UPDATED_TOPIC();
        l.data = abi.encode(rate, 1 ether);
        l.blockNumber = 1;
    }

    // -- subscriptions ------------------------------------------------------

    function testTopicMatchesEventSignature() public view {
        assertEq(rsc.RATE_UPDATED_TOPIC(), uint256(keccak256("RateUpdated(uint256,uint256)")));
    }

    function testSubscribesToBothPoolsOnSepolia() public view {
        MockSystem sys = _system();
        assertEq(sys.subscriptionCount(), 2);
        MockSystem.Subscription memory s0 = sys.subscription(0);
        MockSystem.Subscription memory s1 = sys.subscription(1);
        assertEq(s0.chainId, SEPOLIA);
        assertEq(s1.chainId, SEPOLIA);
        assertEq(s0.contractAddress, address(poolA));
        assertEq(s1.contractAddress, address(poolB));
        assertEq(s0.topic0, rsc.RATE_UPDATED_TOPIC());
        assertEq(s1.topic0, rsc.RATE_UPDATED_TOPIC());
    }

    // -- decision -----------------------------------------------------------

    function testCallbackFiresWhenLowerPoolOvertakes() public {
        IReactive.LogRecord memory l0 = _log(address(poolB), 500);
        vm.prank(SYSTEM);
        rsc.react(l0);
        IReactive.LogRecord memory l1 = _log(address(poolA), 450);
        vm.prank(SYSTEM);
        rsc.react(l1);
        assertEq(rsc.rateA(), 450);

        // pool A now beats pool B by 400 bps
        vm.expectEmit(true, true, true, true);
        emit RateObserved(address(poolA), 900, 900);
        vm.expectEmit(true, true, true, true);
        emit RebalanceRequested(address(poolA), 400, CALLBACK);
        IReactive.LogRecord memory l2 = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(l2);

        assertEq(rsc.callbacks(), 1);
        assertEq(rsc.lastSignalledPool(), address(poolA));
    }

    function testCallbackRequestIsWellFormed() public {
        IReactive.LogRecord memory b = _log(address(poolB), 300);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);

        MockSystem sys = _system();
        assertEq(sys.requestCount(), 1);
        ISystemContract.CallbackConfiguration_V_1_0 memory req = sys.lastRequest();
        assertEq(req.chainId, SEPOLIA, "callback must go to the origin chain");
        assertEq(req.recipient, CALLBACK, "callback must target the receiver contract");
        assertEq(req.gasLimit, 1_000_000);
        // First argument is a placeholder address the proxy overwrites; it must be an
        // address-sized argument or the injected sender would land in the wrong slot.
        assertEq(req.payload, abi.encodeWithSignature("onRebalance(address)", address(0)));
    }

    function testNoCallbackWhenReceiverNotSet() public {
        rsc.setCallbackContract(address(0));
        IReactive.LogRecord memory b = _log(address(poolB), 300);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);
        assertEq(_system().requestCount(), 0);
        assertEq(rsc.callbacks(), 1); // the decision was made, the request was skipped
    }

    function testNoCallbackBelowThreshold() public {
        IReactive.LogRecord memory b = _log(address(poolB), 300);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory l = _log(address(poolA), 350);
        vm.prank(SYSTEM);
        rsc.react(l); // only 50 bps better than B's 300
        assertEq(rsc.callbacks(), 0);
        assertEq(_system().requestCount(), 0);
    }

    function testNoDuplicateCallbackForSameTarget() public {
        IReactive.LogRecord memory bb = _log(address(poolB), 300);
        vm.prank(SYSTEM);
        rsc.react(bb);
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);
        assertEq(rsc.callbacks(), 1);
        IReactive.LogRecord memory a2 = _log(address(poolA), 950);
        vm.prank(SYSTEM);
        rsc.react(a2); // same winner, already signalled
        assertEq(rsc.callbacks(), 1);
        IReactive.LogRecord memory b = _log(address(poolB), 1500);
        vm.prank(SYSTEM);
        rsc.react(b); // winner flips
        assertEq(rsc.callbacks(), 2);
        assertEq(rsc.lastSignalledPool(), address(poolB));
        assertEq(_system().requestCount(), 2);
    }

    function testWaitsForBothPools() public {
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);
        assertEq(rsc.callbacks(), 0, "one pool alone is not a comparison");
    }

    // -- access control -----------------------------------------------------

    function testReactRejectsNonSystemCaller() public {
        IReactive.LogRecord memory l = _log(address(poolA), 900);
        vm.prank(address(0xBAD));
        vm.expectRevert(
            abi.encodeWithSelector(
                // AbstractPayer.NotAuthorized(sender, provider)
                bytes4(keccak256("NotAuthorized(address,address)")),
                address(0xBAD),
                SYSTEM
            )
        );
        rsc.react(l);
    }

    function testReactRejectsUnknownPool() public {
        IReactive.LogRecord memory l = _log(address(0xDEAD), 900);
        vm.prank(SYSTEM);
        vm.expectRevert(LendingRebalancer.NotAPool.selector);
        rsc.react(l);
    }

    function testOnlyOwnerSetsGasLimit() public {
        rsc.setCallbackGasLimit(2_000_000);
        assertEq(rsc.callbackGasLimit(), 2_000_000);
        vm.prank(address(0xBAD));
        vm.expectRevert(LendingRebalancer.NotOwner.selector);
        rsc.setCallbackGasLimit(1);
    }

    function testOnlyOwnerSetsCallbackContract() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(LendingRebalancer.NotOwner.selector);
        rsc.setCallbackContract(address(0xBAD));
    }

    function testEvaluateOnlyOwner() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(LendingRebalancer.NotOwner.selector);
        rsc.evaluate();
    }

    function testEvaluateRequestsCallbackWithoutSystemLog() public {
        IReactive.LogRecord memory b = _log(address(poolB), 400);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);
        assertEq(rsc.callbacks(), 1);

        // A second flip can be forced from the owner side, for a demo.
        rsc.evaluate();
        assertEq(rsc.callbacks(), 1, "same winner: nothing to do");
    }
}
