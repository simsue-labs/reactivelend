// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {LendingVault} from "../src/LendingVault.sol";
import {LendingRebalancer} from "../src/LendingRebalancer.sol";

/// @notice Step 1, on Sepolia: the two lending pools and the vault. No callback
/// receiver yet - it needs the reactive contract's address, which does not exist
/// until step 2, and the vault's executor stays with the owner until then.
///   forge script script/Deploy.s.sol:DeploySepolia --rpc-url $SEPOLIA_RPC --broadcast
contract DeploySepolia is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(pk);
        MockLendingPool poolA = new MockLendingPool("Sepolia Pool A", 320);
        MockLendingPool poolB = new MockLendingPool("Sepolia Pool B", 480);
        LendingVault vault = new LendingVault(100);
        vault.addPool(address(poolA));
        vault.addPool(address(poolB));
        vm.stopBroadcast();
        console.log("POOL_A", address(poolA));
        console.log("POOL_B", address(poolB));
        console.log("VAULT", address(vault));
    }
}

/// @notice Step 2, on Reactive Lasna: the reactive contract that subscribes to both
/// pools' `RateUpdated` logs. It needs lREACT for reactive gas; pass RSC_VALUE.
///   forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC --broadcast
contract DeployReactive is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address poolA = vm.envAddress("POOL_A");
        address poolB = vm.envAddress("POOL_B");
        address vault = vm.envAddress("VAULT");
        uint256 value = vm.envOr("RSC_VALUE", uint256(0));
        vm.startBroadcast(pk);
        LendingRebalancer rsc =
            new LendingRebalancer{value: value}(11155111, poolA, poolB, vault, 100, 1_000_000);
        vm.stopBroadcast();
        console.log("RSC", address(rsc));
    }
}
