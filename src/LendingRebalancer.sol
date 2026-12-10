// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "reactive-lib/abstract-base/AbstractReactive.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";

/// @title LendingRebalancer
/// @notice Reactive contract (deployed on Reactive Lasna) that watches the supply
/// rates of two lending pools on Sepolia and asks the vault to rebalance when one
/// pool is meaningfully better than the other. The decision is made on Reactive
/// Network from the observed logs; the vault on Sepolia only executes it.
contract LendingRebalancer is AbstractReactive {
    /// keccak256("RateUpdated(uint256,uint256)")
    uint256 public constant RATE_UPDATED_TOPIC =
        0xb38780ddde1f073d91c150de2696f3f7085883648ba21cc5ef01029cb21d1916;

    uint256 public immutable originChainId;
    address public immutable poolA;
    address public immutable poolB;
    address public immutable vault;
    uint256 public immutable minRateDeltaBps;
    uint64 public immutable callbackGasLimit;

    uint256 public rateA;
    uint256 public rateB;
    address public lastSignalledPool;
    uint256 public callbacks;

    event RateObserved(address indexed pool, uint256 rateBps, uint256 bestRateBps);
    event RebalanceRequested(address indexed toPool, uint256 rateDeltaBps);

    error NotAPool();

    constructor(
        uint256 originChainId_,
        address poolA_,
        address poolB_,
        address vault_,
        uint256 minRateDeltaBps_,
        uint64 callbackGasLimit_
    ) payable {
        originChainId = originChainId_;
        poolA = poolA_;
        poolB = poolB_;
        vault = vault_;
        minRateDeltaBps = minRateDeltaBps_;
        callbackGasLimit = callbackGasLimit_;

        if (!vm) {
            _subscribe(poolA_);
            _subscribe(poolB_);
        }
    }

    function _subscribe(address pool) internal {
        service.subscribe(
            originChainId,
            pool,
            RATE_UPDATED_TOPIC,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log) external authorizedSenderOnly {
        if (log._contract != poolA && log._contract != poolB) revert NotAPool();
        (uint256 rate,) = abi.decode(log.data, (uint256, uint256));
        if (log._contract == poolA) {
            rateA = rate;
        } else {
            rateB = rate;
        }

        // wait until both pools have reported at least once
        if (rateA == 0 || rateB == 0) return;

        address best = rateA >= rateB ? poolA : poolB;
        uint256 bestRate = rateA >= rateB ? rateA : rateB;
        uint256 otherRate = rateA >= rateB ? rateB : rateA;
        emit RateObserved(log._contract, rate, bestRate);

        if (best == lastSignalledPool) return;
        if (bestRate < otherRate + minRateDeltaBps) return;

        lastSignalledPool = best;
        callbacks += 1;
        emit RebalanceRequested(best, bestRate - otherRate);
        emit Callback(
            originChainId, vault, callbackGasLimit, abi.encodeWithSignature("rebalance()")
        );
    }

    /// @notice Owner/front-end helper so a demo can force the decision without
    /// waiting for the next rate update. Never callable by the system contract.
    function evaluate() external returns (bool) {
        // wait until both pools have reported at least once
        if (rateA == 0 || rateB == 0) return false;

        address best = rateA >= rateB ? poolA : poolB;
        uint256 bestRate = rateA >= rateB ? rateA : rateB;
        uint256 otherRate = rateA >= rateB ? rateB : rateA;
        if (best == lastSignalledPool || bestRate < otherRate + minRateDeltaBps) return false;
        lastSignalledPool = best;
        callbacks += 1;
        emit RebalanceRequested(best, bestRate - otherRate);
        emit Callback(
            originChainId, vault, callbackGasLimit, abi.encodeWithSignature("rebalance()")
        );
        return true;
    }
}
