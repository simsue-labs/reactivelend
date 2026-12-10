// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IPayable} from "@reactive/interfaces/IPayable.sol";
import {AbstractPayer} from "@reactive/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/base/AbstractCallback.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {VaultCallback} from "../src/VaultCallback.sol";

contract CallbackTest is Test {
    MockLendingPool poolA;
    MockLendingPool poolB;
    LendingVault vault;
    VaultCallback callback;

    address payable proxy = payable(address(0xBEEF));
    address rsc = address(0x515C);
    address user = address(0xA11CE);

    function setUp() public {
        poolA = new MockLendingPool("Pool A", 300);
        poolB = new MockLendingPool("Pool B", 500);
        vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        callback = new VaultCallback(IPayable(proxy), rsc, vault);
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
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, user, proxy));
        callback.onRebalance(rsc);
    }

    function testForeignReactiveRejected() public {
        poolA.setRate(900);
        vm.prank(proxy);
        vm.expectRevert(
            abi.encodeWithSelector(
                AbstractCallback.CallbackNotAuthorized.selector, address(0xBAD), rsc
            )
        );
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

    function testCallbackHoldsFundsForProxyFees() public {
        // The proxy bills the receiver, so it must be able to hold and pay ETH.
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(callback).call{value: 0.1 ether}("");
        assertTrue(ok);
        assertEq(address(callback).balance, 0.1 ether);
    }
}
