// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title MockLendingPool
/// @notice A minimal lending market used to demonstrate cross-chain rebalancing.
/// It exposes the same surface a real pool does for our purposes: deposit,
/// withdraw and an on-chain supply rate that changes over time.
contract MockLendingPool {
    string public name;
    address public owner;
    uint256 public rateBps;
    uint256 public totalAssets;
    mapping(address => uint256) public balanceOf;

    event RateUpdated(uint256 rateBps, uint256 totalAssets);
    event Deposited(address indexed from, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);

    error NotOwner();
    error InsufficientBalance();

    constructor(string memory name_, uint256 rateBps_) {
        name = name_;
        owner = msg.sender;
        rateBps = rateBps_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @notice The yield signal a rebalancer watches.
    function setRate(uint256 rateBps_) external onlyOwner {
        rateBps = rateBps_;
        emit RateUpdated(rateBps_, totalAssets);
    }

    function deposit() external payable {
        balanceOf[msg.sender] += msg.value;
        totalAssets += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function withdraw(uint256 amount, address to) external {
        if (balanceOf[msg.sender] < amount) revert InsufficientBalance();
        balanceOf[msg.sender] -= amount;
        totalAssets -= amount;
        (bool ok,) = payable(to).call{value: amount}("");
        require(ok, "transfer failed");
        emit Withdrawn(to, amount);
    }

    /// @notice Utilisation proxy, useful for a frontend and for tests.
    function utilisationBps() external view returns (uint256) {
        return totalAssets == 0 ? 0 : (totalAssets * 10_000) / (totalAssets + 1_000 ether);
    }
}
