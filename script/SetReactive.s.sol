// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {VaultCallback} from "../src/VaultCallback.sol";
import {LendingVault} from "../src/LendingVault.sol";

/// @notice The callback contract is immutable, so the deployment order is:
/// deploy Sepolia side, deploy RSC, then deploy the final callback with the real
/// RSC address and point the vault's executor at it.
contract SetReactive is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address proxy = vm.envOr("CALLBACK_PROXY", address(0));
        address reactive = vm.envAddress("RSC");
        LendingVault vault = LendingVault(payable(vm.envAddress("VAULT")));
        vm.startBroadcast(pk);
        VaultCallback callback = new VaultCallback(proxy, reactive, vault);
        console.log("CALLBACK", address(callback));
        vm.stopBroadcast();
    }
}
