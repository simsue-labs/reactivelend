// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";

contract VaultTest is Test {
    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    function testDepositAllocatesToBestPool() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        assertEq(poolB.balanceOf(address(vault)), 10 ether);
        assertEq(poolA.balanceOf(address(vault)), 0);
        assertEq(vault.totalAssets(), 10 ether);
        assertEq(vault.shares(alice), 10 ether);
    }

    function testSharesSplitProRata() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        vm.prank(bob);
        vault.deposit{value: 30 ether}();
        assertEq(vault.shares(alice), 10 ether);
        assertEq(vault.shares(bob), 30 ether);
        assertEq(vault.totalShares(), 40 ether);
    }

    function testWithdrawPullsFromPool() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        vm.prank(alice);
        vault.withdraw(4 ether);
        assertEq(alice.balance, 94 ether);
        assertEq(poolB.balanceOf(address(vault)), 6 ether);
        assertEq(vault.totalAssets(), 6 ether);
    }

    function testRebalanceMovesWhenDeltaExceedsThreshold() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        poolA.setRate(900);
        (bool moved, address to, uint256 amount) = vault.rebalance();
        assertTrue(moved);
        assertEq(to, address(poolA));
        assertEq(amount, 10 ether);
        assertEq(poolA.balanceOf(address(vault)), 10 ether);
        assertEq(poolB.balanceOf(address(vault)), 0);
        assertEq(vault.rebalanceCount(), 1);
    }

    function testRebalanceDoesNotMoveBelowThreshold() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        poolA.setRate(550); // only 50 bps better than pool B, threshold is 100
        (bool moved,,) = vault.rebalance();
        assertFalse(moved);
        assertEq(poolB.balanceOf(address(vault)), 10 ether);
    }

    function testRebalanceRestrictedToExecutor() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        poolA.setRate(900);
        vm.prank(alice);
        vm.expectRevert(LendingVault.NotExecutor.selector);
        vault.rebalance();
    }

    function testExecutorCanRebalance() public {
        vm.prank(alice);
        vault.deposit{value: 10 ether}();
        address proxy = address(0xCA11);
        vault.setExecutor(proxy);
        poolA.setRate(1200);
        vm.prank(proxy);
        (bool moved,,) = vault.rebalance();
        assertTrue(moved);
        assertEq(poolA.balanceOf(address(vault)), 10 ether);
    }

    function testAddPoolTwiceReverts() public {
        vm.expectRevert(LendingVault.UnknownPool.selector);
        vault.addPool(address(poolA));
    }

    function testAllocationsView() public {
        vm.prank(alice);
        vault.deposit{value: 7 ether}();
        (address[] memory pools, uint256[] memory amounts) = vault.allocations();
        assertEq(pools.length, 2);
        assertEq(amounts[0], 0);
        assertEq(amounts[1], 7 ether);
    }

    function testWithdrawWithoutSharesReverts() public {
        vm.prank(alice);
        vm.expectRevert(LendingVault.InsufficientShares.selector);
        vault.withdraw(1 ether);
    }
}

contract VaultMultiPoolTest is Test {
    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    address alice = address(0xA11CE);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        vault.deposit{value: 10 ether}();  // goes to pool B (500 bps)
        poolA.setRate(900);
        vault.rebalance();                  // all to pool A
    }

    function testWithdrawPullsFromThePoolThatHoldsFunds() public {
        vm.prank(alice);
        vault.withdraw(6 ether);
        assertEq(poolA.balanceOf(address(vault)), 4 ether);
        assertEq(alice.balance, 96 ether);
    }

    function testWithdrawAfterSecondDepositIsProRata() public {
        address bob = address(0xB0B);
        vm.deal(bob, 10 ether);
        vm.prank(bob);
        vault.deposit{value: 10 ether}();   // 50/50 shares
        vm.prank(bob);
        vault.withdraw(10 ether);
        assertEq(alice.balance, 90 ether);  // untouched principal minus nothing
        assertEq(vault.totalAssets(), 10 ether);
        assertEq(vault.shares(bob), 0);
    }
}
