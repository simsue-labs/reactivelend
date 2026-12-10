// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {VaultCallback} from "../src/VaultCallback.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";

/// @notice Deploy the Sepolia side: two lending pools, the vault and the callback
/// receiver. Run with:
///   forge script script/Deploy.s.sol:DeploySepolia --rpc-url $SEPOLIA_RPC --broadcast
contract DeploySepolia is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address proxy = vm.envOr("CALLBACK_PROXY", address(0));
        vm.startBroadcast(pk);
        MockLendingPool poolA = new MockLendingPool("Sepolia Pool A", 320);
        MockLendingPool poolB = new MockLendingPool("Sepolia Pool B", 480);
        LendingVault vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        // reactive address unknown until the Lasna deploy; set later with setReactive
        VaultCallback callback = new VaultCallback(proxy, address(0), vault);
        vault.setExecutor(address(callback));
        vm.stopBroadcast();
        console.log("POOL_A", address(poolA));
        console.log("POOL_B", address(poolB));
        console.log("VAULT", address(vault));
        console.log("CALLBACK", address(callback));
    }
}

/// @notice Deploy the Reactive Lasna side and point it at the Sepolia vault.
///   forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC --broadcast
contract DeployReactive is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address poolA = vm.envAddress("POOL_A");
        address poolB = vm.envAddress("POOL_B");
        address vault = vm.envAddress("VAULT");
        vm.startBroadcast(pk);
        LendingRebalancer rsc = new LendingRebalancer(11155111, poolA, poolB, vault, 100, 300_000);
        vm.stopBroadcast();
        console.log("RSC", address(rsc));
    }
}
