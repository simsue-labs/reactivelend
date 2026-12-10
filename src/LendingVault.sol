// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

interface IPool {
    function rateBps() external view returns (uint256);
    function deposit() external payable;
    function withdraw(uint256 amount, address to) external;
    function balanceOf(address who) external view returns (uint256);
}

/// @title LendingVault
/// @notice One deposit for the user, automatic allocation across lending pools.
/// The vault is the only account that holds pool positions; users hold shares.
/// Rebalancing is performed by `executor`, which in production is the Reactive
/// callback proxy acting on a rate signal observed on another chain.
contract LendingVault {
    address public owner;
    address public executor;
    address[] public pools;

    uint256 public totalShares;
    mapping(address => uint256) public shares;
    uint256 public minRateDeltaBps;
    uint256 public rebalanceCount;
    address public lastPool;

    event Deposited(address indexed user, uint256 amount, uint256 sharesIssued);
    event Withdrawn(address indexed user, uint256 amount, uint256 sharesBurned);
    event Rebalanced(
        address indexed from, address indexed to, uint256 amount, uint256 rateDeltaBps
    );
    event ExecutorChanged(address indexed executor);
    event PoolAdded(address indexed pool);
    event MinRateDeltaChanged(uint256 bps);

    error NotOwner();
    error NotExecutor();
    error UnknownPool();
    error ZeroAmount();
    error InsufficientShares();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(uint256 minRateDeltaBps_) {
        owner = msg.sender;
        executor = msg.sender;
        minRateDeltaBps = minRateDeltaBps_;
    }

    receive() external payable {}

    // -- user surface ------------------------------------------------------

    /// @notice Deposit ETH once; the vault allocates it to the best pool.
    function deposit() external payable {
        if (msg.value == 0) revert ZeroAmount();
        // msg.value is already in this contract's balance, so price the shares on
        // the assets that existed before this deposit.
        uint256 assetsBefore = totalAssets() - msg.value;
        uint256 issued = totalShares == 0 ? msg.value : (msg.value * totalShares) / assetsBefore;
        shares[msg.sender] += issued;
        totalShares += issued;
        emit Deposited(msg.sender, msg.value, issued);
        _allocate(msg.value, _bestPool());
    }

    /// @notice Burn shares for ETH. Funds are pulled back from pools if needed.
    function withdraw(uint256 shareAmount) external {
        if (shareAmount == 0 || shares[msg.sender] < shareAmount) revert InsufficientShares();
        uint256 amount = (shareAmount * totalAssets()) / totalShares;
        shares[msg.sender] -= shareAmount;
        totalShares -= shareAmount;
        _ensureLiquid(amount);
        emit Withdrawn(msg.sender, amount, shareAmount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        require(ok, "transfer failed");
    }

    // -- keeper / reactive surface ----------------------------------------

    /// @notice Move everything to the pool with the highest supply rate when the
    /// advantage over the current pool exceeds `minRateDeltaBps`.
    function rebalance() external returns (bool moved, address to, uint256 amount) {
        if (msg.sender != executor && msg.sender != owner) revert NotExecutor();
        address best = _bestPool();
        address current = lastPool;
        if (best == address(0)) return (false, address(0), 0);
        uint256 bestRate = IPool(best).rateBps();
        uint256 currentRate = current == address(0) ? 0 : IPool(current).rateBps();
        if (best != current && bestRate >= currentRate + minRateDeltaBps) {
            uint256 balance = current == address(0) ? 0 : IPool(current).balanceOf(address(this));
            uint256 idle = address(this).balance;
            if (current != address(0) && balance > 0) {
                IPool(current).withdraw(balance, address(this));
                idle += balance;
            }
            // Nothing to move is not a rebalance: report it honestly instead of
            // emitting an event that says funds changed hands.
            if (idle == 0) return (false, best, 0);
            _allocate(idle, best);
            rebalanceCount += 1;
            emit Rebalanced(current, best, idle, bestRate - currentRate);
            return (true, best, idle);
        }
        return (false, best, 0);
    }

    // -- views -------------------------------------------------------------

    function totalAssets() public view returns (uint256 total) {
        total = address(this).balance;
        for (uint256 i = 0; i < pools.length; i++) {
            total += IPool(pools[i]).balanceOf(address(this));
        }
    }

    function poolCount() external view returns (uint256) {
        return pools.length;
    }

    function allocations() external view returns (address[] memory list, uint256[] memory amounts) {
        list = pools;
        amounts = new uint256[](pools.length);
        for (uint256 i = 0; i < pools.length; i++) {
            amounts[i] = IPool(pools[i]).balanceOf(address(this));
        }
    }

    function bestPool() external view returns (address) {
        return _bestPool();
    }

    // -- admin -------------------------------------------------------------

    function addPool(address pool) external onlyOwner {
        for (uint256 i = 0; i < pools.length; i++) {
            if (pools[i] == pool) revert UnknownPool();
        }
        pools.push(pool);
        emit PoolAdded(pool);
    }

    function setExecutor(address executor_) external onlyOwner {
        executor = executor_;
        emit ExecutorChanged(executor_);
    }

    function setMinRateDeltaBps(uint256 bps) external onlyOwner {
        minRateDeltaBps = bps;
        emit MinRateDeltaChanged(bps);
    }

    // -- internals ---------------------------------------------------------

    function _bestPool() internal view returns (address best) {
        uint256 bestRate;
        for (uint256 i = 0; i < pools.length; i++) {
            uint256 r = IPool(pools[i]).rateBps();
            if (best == address(0) || r > bestRate) {
                best = pools[i];
                bestRate = r;
            }
        }
    }

    function _allocate(uint256 amount, address pool) internal {
        if (amount == 0 || pool == address(0)) return;
        IPool(pool).deposit{value: amount}();
        lastPool = pool;
    }

    function _ensureLiquid(uint256 amount) internal {
        if (address(this).balance >= amount) return;
        for (uint256 i = 0; i < pools.length && address(this).balance < amount; i++) {
            address pool = pools[i];
            uint256 bal = IPool(pool).balanceOf(address(this));
            if (bal == 0) continue;
            uint256 need = amount - address(this).balance;
            uint256 take = need > bal ? bal : need;
            IPool(pool).withdraw(take, address(this));
        }
    }
}
