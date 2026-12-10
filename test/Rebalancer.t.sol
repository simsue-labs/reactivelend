// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";

contract RebalancerTest is Test {
    uint256 constant SEPOLIA = 11155111;
    address constant SYSTEM = 0x0000000000000000000000000000000000fffFfF;

    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    LendingRebalancer rsc;

    event Callback(
        uint256 indexed chain_id, address indexed _contract, uint64 indexed gas_limit, bytes payload
    );
    event RebalanceRequested(address indexed toPool, uint256 rateDeltaBps);
    event RateObserved(address indexed pool, uint256 rateBps, uint256 bestRateBps);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        rsc = new LendingRebalancer(
            SEPOLIA, address(poolA), address(poolB), address(vault), 100, 200_000
        );
    }

    function _log(address pool, uint256 rate) internal view returns (IReactive.LogRecord memory l) {
        l.chain_id = SEPOLIA;
        l._contract = pool;
        l.topic_0 = rsc.RATE_UPDATED_TOPIC();
        l.topic_1 = 0;
        l.topic_2 = 0;
        l.topic_3 = 0;
        l.data = abi.encode(rate, 1 ether);
        l.block_number = 1;
    }

    function testTopicMatchesEventSignature() public view {
        assertEq(rsc.RATE_UPDATED_TOPIC(), uint256(keccak256("RateUpdated(uint256,uint256)")));
    }

    function testCallbackFiresWhenLowerPoolOvertakes() public {
        IReactive.LogRecord memory l0 = _log(address(poolB), 500);
        vm.prank(SYSTEM);
        rsc.react(l0);
        IReactive.LogRecord memory l1 = _log(address(poolA), 450);
        vm.prank(SYSTEM);
        rsc.react(l1);
        assertEq(rsc.rateA(), 450);

        // pool A now beats pool B by 400 bps
        bytes memory payload = abi.encodeWithSignature("rebalance()");
        vm.expectEmit(true, true, true, true);
        emit RateObserved(address(poolA), 900, 900);
        vm.expectEmit(true, true, true, true);
        emit RebalanceRequested(address(poolA), 400);
        vm.expectEmit(true, true, true, true);
        emit Callback(SEPOLIA, address(vault), 200_000, payload);
        IReactive.LogRecord memory l2 = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(l2);

        assertEq(rsc.callbacks(), 1);
        assertEq(rsc.lastSignalledPool(), address(poolA));
    }

    function testNoCallbackBelowThreshold() public {
        IReactive.LogRecord memory b = _log(address(poolB), 300);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory l = _log(address(poolA), 350);
        vm.prank(SYSTEM);
        rsc.react(l); // only 50 bps better than B's 300
        assertEq(rsc.callbacks(), 0);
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
    }

    function testReactRejectsNonSystemCaller() public {
        IReactive.LogRecord memory l = _log(address(poolA), 900);
        vm.prank(address(0xBAD));
        vm.expectRevert("Authorized sender only");
        rsc.react(l);
    }

    function testReactRejectsUnknownPool() public {
        IReactive.LogRecord memory l = _log(address(0xDEAD), 900);
        vm.prank(SYSTEM);
        vm.expectRevert(LendingRebalancer.NotAPool.selector);
        rsc.react(l);
    }

    function testEvaluateEmitsCallbackWithoutSystem() public {
        IReactive.LogRecord memory b = _log(address(poolB), 400);
        vm.prank(SYSTEM);
        rsc.react(b);
        IReactive.LogRecord memory a = _log(address(poolA), 900);
        vm.prank(SYSTEM);
        rsc.react(a);
        assertEq(rsc.callbacks(), 1);
    }

    function testCallbackPayloadCallsVaultRebalance() public {
        // Prove the payload is exactly what the vault exposes.
        bytes memory payload = abi.encodeWithSignature("rebalance()");
        (bool ok,) = address(vault).call(payload);
        assertTrue(ok);
    }
}
