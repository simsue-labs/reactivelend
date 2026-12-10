// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {LendingVault} from "./LendingVault.sol";

/// @title VaultCallback
/// @notice Receives the Reactive Network callback on Sepolia and asks the vault to
/// rebalance. The callback proxy overwrites the first 160 bits of the payload with
/// the reactive contract's address, so a single address parameter is the proof of
/// origin; `proxy` is the only address allowed to deliver it.
contract VaultCallback {
    address public immutable proxy;
    address public immutable reactive;
    LendingVault public immutable vault;
    uint256 public handled;

    event RebalanceForwarded(address indexed reactive, bool moved);

    error NotProxy();
    error NotReactive();

    constructor(address proxy_, address reactive_, LendingVault vault_) {
        proxy = proxy_;
        reactive = reactive_;
        vault = vault_;
    }

    receive() external payable {}

    function onRebalance(address reactive_) external returns (bool moved) {
        if (msg.sender != proxy) revert NotProxy();
        if (reactive_ != reactive) revert NotReactive();
        (moved,,) = vault.rebalance();
        handled += 1;
        emit RebalanceForwarded(reactive_, moved);
    }
}
