// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "@reactive/base/AbstractCallback.sol";
import {IPayable} from "@reactive/interfaces/IPayable.sol";
import {LendingVault} from "./LendingVault.sol";

/// @title VaultCallback
/// @notice Receives the Reactive Network callback on Sepolia and asks the vault to
/// rebalance. The callback proxy overwrites the first 160 bits of the payload with
/// the address of the reactive contract that requested it, so the first argument is
/// the proof of origin: `onlyServiceProvider` proves the call came through the
/// proxy, `onlyCallbackSender` proves it came from our rebalancer.
/// Inherits `AbstractCallback` so the proxy can bill this contract for the callback
/// it delivers (`pay`/`debt`), which is how callback fees work on this network.
contract VaultCallback is AbstractCallback {
    LendingVault public immutable vault;
    uint256 public handled;

    event RebalanceForwarded(address indexed reactive, bool moved);

    constructor(IPayable callbackProxy_, address callbackSender_, LendingVault vault_)
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        vault = vault_;
    }

    function onRebalance(address reactive_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
        returns (bool moved)
    {
        (moved,,) = vault.rebalance();
        handled += 1;
        emit RebalanceForwarded(reactive_, moved);
    }

    /// @notice Settle any callback debt from this contract's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
