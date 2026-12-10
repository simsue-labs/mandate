// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

interface IOracle {
    function priceOf(address asset) external view returns (uint256);
}

interface IPool {
    function buy(uint256 usdcAmount) external returns (uint256 tokenAmount);
    function sell(uint256 tokenAmount) external returns (uint256 usdcAmount);
}

/// @title MandateVault
/// @notice A USDC vault whose owner hands an agent a written, enforceable mandate:
///         which assets it may touch, how much of the book any one may become, how
///         much cash must stay behind, and how much of the book it may turn over in
///         a day. The agent can rebalance inside those limits and nothing more, and
///         each rebalance carries the hash of the reasoning that produced it, so the
///         decision can be checked later against the file the agent published.
contract MandateVault {
    struct AssetConfig {
        bool allowed;
        address pool;
        uint16 maxWeightBps;
    }

    struct Trade {
        address asset;
        bool isBuy;
        uint256 amount; // USDC (6dp) when buying, token units (18dp) when selling
    }

    IERC20 public immutable usdc;   // 6 decimals
    IOracle public immutable oracle;

    address public owner;
    address public agent;
    bool public paused;

    uint16 public maxTurnoverBpsPerDay = 2_500; // 25% of NAV per UTC day
    uint16 public minCashBps = 1_000;           // 10% cash floor

    mapping(address => AssetConfig) public assets;
    address[] public assetList;

    uint256 public dayIndex;
    uint256 public tradedUsdcToday;

    event Decision(bytes32 indexed rationaleHash, string uri, uint256 navUsdc, address indexed agent, uint256 at);
    event Fill(address indexed asset, bool isBuy, uint256 amountIn, uint256 amountOut);
    event AgentSet(address indexed agent);
    event AssetSet(address indexed asset, bool allowed, address pool, uint16 maxWeightBps);
    event LimitsSet(uint16 maxTurnoverBpsPerDay, uint16 minCashBps);
    event Paused(bool paused);
    event Deposited(address indexed from, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);

    error NotOwner();
    error NotAgent();
    error IsPaused();
    error NotAllowed();
    error WeightsOutOfBand();
    error CashBelowFloor();
    error TurnoverExceeded();
    error MissingRationale();
    error BadTrade();

    constructor(IERC20 usdc_, IOracle oracle_, address owner_) {
        usdc = usdc_;
        oracle = oracle_;
        owner = owner_;
        dayIndex = block.timestamp / 1 days;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyAgent() {
        if (msg.sender != agent) revert NotAgent();
        _;
    }

    // ---------------------------------------------------------------- owner side

    function setAgent(address agent_) external onlyOwner {
        agent = agent_;
        emit AgentSet(agent_);
    }

    function setAsset(address asset, bool allowed, address pool, uint16 maxWeightBps) external onlyOwner {
        require(maxWeightBps <= 10_000, "weight>100%");
        if (assets[asset].pool == address(0) && pool != address(0)) assetList.push(asset);
        assets[asset] = AssetConfig({allowed: allowed, pool: pool, maxWeightBps: maxWeightBps});
        if (pool != address(0)) {
            // the desk settles by pulling from this vault, so the vault approves it once
            IERC20(asset).approve(pool, type(uint256).max);
            usdc.approve(pool, type(uint256).max);
        }
        emit AssetSet(asset, allowed, pool, maxWeightBps);
    }

    function setLimits(uint16 maxTurnoverBpsPerDay_, uint16 minCashBps_) external onlyOwner {
        require(minCashBps_ <= 10_000, "cash>100%");
        maxTurnoverBpsPerDay = maxTurnoverBpsPerDay_;
        minCashBps = minCashBps_;
        emit LimitsSet(maxTurnoverBpsPerDay_, minCashBps_);
    }

    function setPaused(bool paused_) external onlyOwner {
        paused = paused_;
        emit Paused(paused_);
    }

    function deposit(uint256 amount) external {
        require(amount > 0, "zero");
        usdc.transferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, amount);
    }

    function withdraw(uint256 amount) external onlyOwner {
        usdc.transfer(owner, amount);
        emit Withdrawn(owner, amount);
    }

    // ---------------------------------------------------------------- agent side

    /// @notice Rebalance the book inside the mandate. `rationaleHash` is the
    ///         keccak256 of the decision file the agent published; `uri` points at it.
    function execute(Trade[] calldata trades, bytes32 rationaleHash, string calldata uri)
        external
        onlyAgent
    {
        if (paused) revert IsPaused();
        if (rationaleHash == 0 || bytes(uri).length == 0) revert MissingRationale();

        uint256 navBefore = navUsdc();
        uint256 usdcLeg;

        for (uint256 i = 0; i < trades.length; i++) {
            Trade calldata t = trades[i];
            AssetConfig memory cfg = assets[t.asset];
            if (!cfg.allowed || cfg.pool == address(0)) revert NotAllowed();
            if (t.amount == 0) revert BadTrade();

            if (t.isBuy) {
                uint256 out = IPool(cfg.pool).buy(t.amount);
                usdcLeg += t.amount;
                emit Fill(t.asset, true, t.amount, out);
            } else {
                uint256 out = IPool(cfg.pool).sell(t.amount);
                usdcLeg += out;
                emit Fill(t.asset, false, t.amount, out);
            }
        }

        _rollDay();
        tradedUsdcToday += usdcLeg;
        if (navBefore > 0 && (tradedUsdcToday * 10_000) / navBefore > maxTurnoverBpsPerDay) {
            revert TurnoverExceeded();
        }

        uint256 navAfter = navUsdc();
        if (navAfter > 0) {
            uint256 cashBps = (usdc.balanceOf(address(this)) * 10_000) / navAfter;
            if (cashBps < minCashBps) revert CashBelowFloor();

            for (uint256 i = 0; i < assetList.length; i++) {
                address a = assetList[i];
                AssetConfig memory cfg = assets[a];
                uint256 value = _assetValue(a);
                if (value == 0) continue;
                uint256 bps = (value * 10_000) / navAfter;
                if (bps > cfg.maxWeightBps) revert WeightsOutOfBand();
            }
        }

        emit Decision(rationaleHash, uri, navAfter, msg.sender, block.timestamp);
    }

    // ---------------------------------------------------------------- views

    function navUsdc() public view returns (uint256 nav) {
        nav = usdc.balanceOf(address(this));
        for (uint256 i = 0; i < assetList.length; i++) {
            nav += _assetValue(assetList[i]);
        }
    }

    /// @notice Current book, in bps of NAV, for the dashboard and for tests.
    function weightsBps() external view returns (address[] memory tokens, uint256[] memory bps, uint256 cashBps) {
        uint256 nav = navUsdc();
        uint256 n = assetList.length;
        tokens = new address[](n);
        bps = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            tokens[i] = assetList[i];
            bps[i] = nav == 0 ? 0 : (_assetValue(assetList[i]) * 10_000) / nav;
        }
        cashBps = nav == 0 ? 0 : (usdc.balanceOf(address(this)) * 10_000) / nav;
    }

    function _assetValue(address asset) internal view returns (uint256) {
        uint256 bal = IERC20(asset).balanceOf(address(this));
        if (bal == 0) return 0;
        return (bal * oracle.priceOf(asset)) / 1e18;
    }

    function _rollDay() internal {
        uint256 today = block.timestamp / 1 days;
        if (today != dayIndex) {
            dayIndex = today;
            tradedUsdcToday = 0;
        }
    }
}
