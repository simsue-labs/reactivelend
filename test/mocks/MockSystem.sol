// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "@reactive/interfaces/ISystemContract.sol";

/// @notice Stand-in for the Reactive Network system contract, etched at
/// 0x8888888888888888888888888888888888888888 in tests so a reactive contract's
/// constructor and `react()` can be exercised without the network. It records
/// subscriptions and callback requests instead of acting on them.
contract MockSystem {
    struct Subscription {
        uint256 chainId;
        address contractAddress;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
    }

    Subscription[] internal _subscriptions;
    ISystemContract.CallbackConfiguration_V_1_0[] internal _requests;
    uint256 public requestCount;

    function subscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external {
        _subscriptions.push(
            Subscription({
                chainId: chainId_,
                contractAddress: contract_,
                topic0: topic0_,
                topic1: topic1_,
                topic2: topic2_,
                topic3: topic3_
            })
        );
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}

    function requestCallback(ISystemContract.CallbackVersion, bytes memory config_) external {
        ISystemContract.CallbackConfiguration_V_1_0 memory c =
            abi.decode(config_, (ISystemContract.CallbackConfiguration_V_1_0));
        _requests.push(c);
        requestCount += 1;
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_)
        external
    {
        _requests.push(config_);
        requestCount += 1;
    }

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function subscriptionCount() external view returns (uint256) {
        return _subscriptions.length;
    }

    function subscription(uint256 i) external view returns (Subscription memory) {
        return _subscriptions[i];
    }

    function lastRequest()
        external
        view
        returns (ISystemContract.CallbackConfiguration_V_1_0 memory)
    {
        return _requests[_requests.length - 1];
    }

    receive() external payable {}
}
