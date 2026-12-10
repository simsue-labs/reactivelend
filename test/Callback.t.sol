// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {VaultCallback} from "../src/VaultCallback.sol";

contract CallbackTest is Test {
    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    VaultCallback callback;

    address proxy = address(0xBEEF);
    address rsc = address(0x515C);
    address user = address(0xA11CE);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        callback = new VaultCallback(proxy, rsc, vault);
        vault.setExecutor(address(callback));
        vm.deal(user, 10 ether);
        vm.prank(user);
        vault.deposit{value: 10 ether}();
    }

    function testProxyCallRebalances() public {
        poolA.setRate(900);
        vm.prank(proxy);
        bool moved = callback.onRebalance(rsc);
        assertTrue(moved);
        assertEq(poolA.balanceOf(address(vault)), 10 ether);
        assertEq(callback.handled(), 1);
    }

    function testDirectCallerCannotRebalance() public {
        poolA.setRate(900);
        vm.prank(user);
        vm.expectRevert(VaultCallback.NotProxy.selector);
        callback.onRebalance(rsc);
    }

    function testForeignReactiveRejected() public {
        poolA.setRate(900);
        vm.prank(proxy);
        vm.expectRevert(VaultCallback.NotReactive.selector);
        callback.onRebalance(address(0xBAD));
    }

    function testVaultRejectsNonExecutor() public {
        poolA.setRate(900);
        vm.prank(proxy);
        vm.expectRevert(LendingVault.NotExecutor.selector);
        vault.rebalance();
    }

    function testCallbackWithNothingToDo() public {
        vm.prank(proxy);
        bool moved = callback.onRebalance(rsc);
        assertFalse(moved);
        assertEq(callback.handled(), 1);
    }
}
