// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IERC20Like {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

interface IOracleLike {
    function priceOf(address asset) external view returns (uint256);
}

/// @title ExecutionPool
/// @notice The venue the vault trades against in this testnet build: a single
///         inventory desk per asset that quotes the oracle price with a fixed
///         fee. It exists so a rebalance settles on chain, token for USDC, with
///         the same accounting a real venue would expose. Production would point
///         the vault at a DEX router instead; only the call target changes.
contract ExecutionPool {
    IERC20Like public immutable usdc;
    IOracleLike public immutable oracle;
    IERC20Like public immutable asset;
    address public immutable owner;
    uint16 public immutable feeBps;

    event Swap(address indexed trader, bool isBuy, uint256 usdcAmount, uint256 tokenAmount, uint256 fee);

    error NotOwner();
    error NotVault();
    error Empty();
    error Slippage();

    constructor(IERC20Like usdc_, IOracleLike oracle_, IERC20Like asset_, address owner_, uint16 feeBps_) {
        usdc = usdc_;
        oracle = oracle_;
        asset = asset_;
        owner = owner_;
        feeBps = feeBps_;
    }

    function seed(uint256 usdcAmount, uint256 tokenAmount) external {
        if (msg.sender != owner) revert NotOwner();
        if (usdcAmount > 0) usdc.transferFrom(msg.sender, address(this), usdcAmount);
        if (tokenAmount > 0) asset.transferFrom(msg.sender, address(this), tokenAmount);
    }

    /// @notice USDC in, tokens out at the oracle price minus the fee.
    function buy(uint256 usdcAmount) external returns (uint256 tokenAmount) {
        if (usdcAmount == 0) revert Empty();
        uint256 price = oracle.priceOf(address(asset)); // USDC per whole token, 6dp
        uint256 gross = (usdcAmount * 1e18) / price;    // token units, 18dp
        uint256 fee = (gross * feeBps) / 10_000;
        tokenAmount = gross - fee;
        if (asset.balanceOf(address(this)) < tokenAmount) revert Slippage();
        usdc.transferFrom(msg.sender, address(this), usdcAmount);
        asset.transfer(msg.sender, tokenAmount);
        emit Swap(msg.sender, true, usdcAmount, tokenAmount, fee);
    }

    /// @notice Tokens in, USDC out at the oracle price minus the fee.
    function sell(uint256 tokenAmount) external returns (uint256 usdcAmount) {
        if (tokenAmount == 0) revert Empty();
        uint256 price = oracle.priceOf(address(asset));
        uint256 gross = (tokenAmount * price) / 1e18;
        uint256 fee = (gross * feeBps) / 10_000;
        usdcAmount = gross - fee;
        if (usdc.balanceOf(address(this)) < usdcAmount) revert Slippage();
        asset.transferFrom(msg.sender, address(this), tokenAmount);
        usdc.transfer(msg.sender, usdcAmount);
        emit Swap(msg.sender, false, usdcAmount, tokenAmount, fee);
    }

    function quoteBuy(uint256 usdcAmount) external view returns (uint256) {
        uint256 price = oracle.priceOf(address(asset));
        uint256 gross = (usdcAmount * 1e18) / price;
        return gross - (gross * feeBps) / 10_000;
    }

    function quoteSell(uint256 tokenAmount) external view returns (uint256) {
        uint256 price = oracle.priceOf(address(asset));
        uint256 gross = (tokenAmount * price) / 1e18;
        return gross - (gross * feeBps) / 10_000;
    }
}
