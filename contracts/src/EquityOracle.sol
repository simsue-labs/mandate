// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title EquityOracle
/// @notice Prices for synthetic equity trackers, in USDC per whole token, 6dp.
///         The vault refuses to rebalance on a price that is stale or that moved
///         more than the configured deviation band in one update, so a bad quote
///         cannot quietly move the portfolio.
contract EquityOracle {
    struct Price {
        uint128 price; // USDC per whole token, 6 decimals
        uint64 updatedAt;
    }

    address public owner;
    address public reporter;
    uint64 public maxAge = 1 days;
    uint16 public maxDeviationBps = 1_000; // 10%

    mapping(address => Price) public prices;

    event PriceSet(address indexed asset, uint128 price, uint64 updatedAt);
    event ReporterSet(address indexed reporter);
    event LimitsSet(uint64 maxAge, uint16 maxDeviationBps);

    error NotOwner();
    error NotReporter();
    error BadPrice();
    error PriceTooOld();
    error DeviationTooLarge();

    constructor(address owner_, address reporter_) {
        owner = owner_;
        reporter = reporter_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function setReporter(address reporter_) external onlyOwner {
        reporter = reporter_;
        emit ReporterSet(reporter_);
    }

    function setLimits(uint64 maxAge_, uint16 maxDeviationBps_) external onlyOwner {
        require(maxDeviationBps_ <= 5_000, "band too wide");
        maxAge = maxAge_;
        maxDeviationBps = maxDeviationBps_;
        emit LimitsSet(maxAge_, maxDeviationBps_);
    }

    /// @notice Push a new price. The first price for an asset has no band to check.
    function setPrice(address asset, uint128 price) external {
        if (msg.sender != reporter && msg.sender != owner) revert NotReporter();
        if (price == 0) revert BadPrice();

        Price memory prev = prices[asset];
        if (prev.price != 0) {
            uint256 diff = price > prev.price ? price - prev.price : prev.price - price;
            uint256 band = (uint256(prev.price) * maxDeviationBps) / 10_000;
            if (diff > band) revert DeviationTooLarge();
        }

        prices[asset] = Price({price: price, updatedAt: uint64(block.timestamp)});
        emit PriceSet(asset, price, uint64(block.timestamp));
    }

    /// @notice Fresh price for `asset`, reverting when the quote is stale.
    function priceOf(address asset) external view returns (uint256) {
        Price memory p = prices[asset];
        if (p.price == 0) revert BadPrice();
        if (block.timestamp > uint256(p.updatedAt) + maxAge) revert PriceTooOld();
        return p.price;
    }

    function peek(address asset) external view returns (uint128 price, uint64 updatedAt) {
        Price memory p = prices[asset];
        return (p.price, p.updatedAt);
    }
}
