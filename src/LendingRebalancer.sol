// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "@reactive/base/AbstractReactive.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/interfaces/ISystemContract.sol";

/// @title LendingRebalancer
/// @notice Reactive contract (deployed on Reactive Lasna) that watches the supply
/// rates of two lending pools on Sepolia and asks the vault to move liquidity when
/// one pool is meaningfully better than the other. The decision is made on Reactive
/// Network from the observed logs; the vault on Sepolia only executes it.
///
/// The callback is requested with the current system-contract API
/// (`requestCallback` / `CallbackConfiguration_V_1_0`), not the deprecated
/// `Callback` event, and it is addressed to the `VaultCallback` contract on
/// Sepolia, whose first `address` argument the callback proxy overwrites with this
/// contract's address so the receiver can prove the call came from here.
contract LendingRebalancer is AbstractReactive {
    /// keccak256("RateUpdated(uint256,uint256)")
    uint256 public constant RATE_UPDATED_TOPIC =
        0xb38780ddde1f073d91c150de2696f3f7085883648ba21cc5ef01029cb21d1916;

    address public owner;
    uint256 public immutable originChainId;
    address public immutable poolA;
    address public immutable poolB;
    address public immutable vault;
    uint256 public immutable minRateDeltaBps;

    /// @notice Gas the callback is executed with on the origin chain. The callback
    /// proxy reserves a large part of the requested limit for its own accounting and
    /// for settling the callback fee, so this must be well above what the receiving
    /// function needs: at 300k the vault call was left with ~53k and ran out of gas.
    uint64 public callbackGasLimit;

    /// @notice The callback receiver on the origin chain. Set once both contracts
    /// exist: the receiver needs this contract's address at construction, so the
    /// cycle is broken here rather than with an immutable.
    address public callbackContract;

    uint256 public rateA;
    uint256 public rateB;
    address public lastSignalledPool;
    uint256 public callbacks;

    event RateObserved(address indexed pool, uint256 rateBps, uint256 bestRateBps);
    event RebalanceRequested(
        address indexed toPool, uint256 rateDeltaBps, address callbackContract
    );
    event CallbackContractChanged(address indexed callbackContract);
    event CallbackGasLimitChanged(uint64 callbackGasLimit);
    event CallbackSkipped(address indexed toPool);

    error NotAPool();
    error NotOwner();

    constructor(
        uint256 originChainId_,
        address poolA_,
        address poolB_,
        address vault_,
        uint256 minRateDeltaBps_,
        uint64 callbackGasLimit_
    ) payable {
        owner = msg.sender;
        originChainId = originChainId_;
        poolA = poolA_;
        poolB = poolB_;
        vault = vault_;
        minRateDeltaBps = minRateDeltaBps_;
        callbackGasLimit = callbackGasLimit_;

        _subscribe(poolA_);
        _subscribe(poolB_);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function _subscribe(address pool) internal {
        SYSTEM.subscribe(
            originChainId,
            pool,
            RATE_UPDATED_TOPIC,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Point the rebalancer at the callback receiver. Owner only, and the
    /// only mutable address in the system: everything else is immutable.
    function setCallbackContract(address callbackContract_) external onlyOwner {
        callbackContract = callbackContract_;
        emit CallbackContractChanged(callbackContract_);
    }

    function setCallbackGasLimit(uint64 callbackGasLimit_) external onlyOwner {
        callbackGasLimit = callbackGasLimit_;
        emit CallbackGasLimitChanged(callbackGasLimit_);
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log) external onlySystem {
        if (log.contractAddress != poolA && log.contractAddress != poolB) revert NotAPool();
        (uint256 rate,) = abi.decode(log.data, (uint256, uint256));
        if (log.contractAddress == poolA) {
            rateA = rate;
        } else {
            rateB = rate;
        }

        // wait until both pools have reported at least once
        if (rateA == 0 || rateB == 0) return;

        address best = rateA >= rateB ? poolA : poolB;
        uint256 bestRate = rateA >= rateB ? rateA : rateB;
        uint256 otherRate = rateA >= rateB ? rateB : rateA;
        emit RateObserved(log.contractAddress, rate, bestRate);

        if (best == lastSignalledPool) return;
        if (bestRate < otherRate + minRateDeltaBps) return;

        lastSignalledPool = best;
        callbacks += 1;
        _requestRebalance(best, bestRate - otherRate);
    }

    /// @notice Owner helper so a demo (or an operator) can force the decision after
    /// both rates are in. It cannot be used to move funds: the vault still checks
    /// the rates itself, and only the callback contract can reach it.
    function evaluate() external onlyOwner returns (bool) {
        if (rateA == 0 || rateB == 0) return false;

        address best = rateA >= rateB ? poolA : poolB;
        uint256 bestRate = rateA >= rateB ? rateA : rateB;
        uint256 otherRate = rateA >= rateB ? rateB : rateA;
        if (best == lastSignalledPool || bestRate < otherRate + minRateDeltaBps) return false;
        lastSignalledPool = best;
        callbacks += 1;
        _requestRebalance(best, bestRate - otherRate);
        return true;
    }

    function _requestRebalance(address toPool, uint256 rateDeltaBps) internal {
        emit RebalanceRequested(toPool, rateDeltaBps, callbackContract);
        if (callbackContract == address(0)) {
            emit CallbackSkipped(toPool);
            return;
        }
        // The proxy overwrites the first `address` argument with this contract's
        // address, which is what VaultCallback checks against its authorized sender.
        bytes memory payload = abi.encodeWithSignature("onRebalance(address)", address(0));
        SYSTEM.requestCallback(
            ISystemContract.CallbackVersion.V_1_0,
            abi.encode(
                ISystemContract.CallbackConfiguration_V_1_0({
                    chainId: originChainId,
                    recipient: callbackContract,
                    gasLimit: callbackGasLimit,
                    payload: payload
                })
            )
        );
    }
}
