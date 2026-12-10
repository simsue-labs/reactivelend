// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {IPayable} from "@reactive/interfaces/IPayable.sol";
import {VaultCallback} from "../src/VaultCallback.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";

/// @notice Breaks the deployment cycle the way Reactive Network documents it:
/// deploy the reactive contract, deploy the callback receiver with its address,
/// then set the receiver on the reactive contract (and the executor on the vault).
///
/// Step 3a, on Sepolia: deploy the receiver, fund it with `CALLBACK_FUNDING` wei so
/// the proxy can bill it, and make it the vault's only executor.
///   forge script script/SetReactive.s.sol:WireSepolia --rpc-url $SEPOLIA_RPC --broadcast
contract WireSepolia is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        IPayable proxy = IPayable(payable(vm.envAddress("CALLBACK_PROXY")));
        address rsc = vm.envAddress("RSC");
        LendingVault vault = LendingVault(payable(vm.envAddress("VAULT")));
        uint256 funding = vm.envOr("CALLBACK_FUNDING", uint256(0));
        vm.startBroadcast(pk);
        VaultCallback callback = new VaultCallback(proxy, rsc, vault);
        vault.setExecutor(address(callback));
        if (funding > 0) payable(address(callback)).transfer(funding);
        vm.stopBroadcast();
        console.log("CALLBACK", address(callback));
    }
}

/// Step 3b, on Reactive Lasna: name the receiver. Only the owner (deployer) can.
///   forge script script/SetReactive.s.sol:SetCallback --rpc-url $LASNA_RPC --broadcast
contract SetCallback is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        LendingRebalancer rsc = LendingRebalancer(payable(vm.envAddress("RSC")));
        address callback = vm.envAddress("CALLBACK");
        vm.startBroadcast(pk);
        rsc.setCallbackContract(callback);
        vm.stopBroadcast();
        console.log("RSC_CALLBACK", rsc.callbackContract());
    }
}
