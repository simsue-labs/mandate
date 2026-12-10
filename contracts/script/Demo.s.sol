// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {MandateVault, IERC20, IOracle} from "../src/MandateVault.sol";
import {EquityOracle} from "../src/EquityOracle.sol";
import {ExecutionPool, IERC20Like, IOracleLike} from "../src/ExecutionPool.sol";
import {SyntheticEquity} from "../src/SyntheticEquity.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";

/// @notice One-shot demo bring-up on a Base fork: USDC, oracle, ten synthetic
///         equity desks, the vault, a 25,000 USDC book, then the agent's first
///         rebalance, anchored with the keccak256 of its decision file.
contract Demo is Script {
    string[] internal tickers;

    function setUp() public {
        tickers = ["AAPL", "MSFT", "NVDA", "AMZN", "GOOGL", "META", "TSLA", "JPM", "XOM", "COST"];
    }

    function run() external {
        string memory pricesJson = vm.readFile("config/prices.json");
        string memory targetsJson = vm.readFile("config/targets.json");
        bytes32 decisionHash = vm.envBytes32("DECISION_HASH");
        string memory decisionUri = vm.envString("DECISION_URI");

        address[] memory equities = new address[](tickers.length);

        vm.startBroadcast();

        MockUSDC usdc = new MockUSDC();
        EquityOracle oracle = new EquityOracle(msg.sender, msg.sender);
        MandateVault vault = new MandateVault(IERC20(address(usdc)), IOracle(address(oracle)), msg.sender);

        for (uint256 i = 0; i < tickers.length; i++) {
            string memory t = tickers[i];
            SyntheticEquity equity =
                new SyntheticEquity(string.concat("Synthetic ", t), string.concat("s", t), msg.sender);
            ExecutionPool pool = new ExecutionPool(
                IERC20Like(address(usdc)), IOracleLike(address(oracle)), IERC20Like(address(equity)), msg.sender, 30
            );

            uint256 price6 = vm.parseJsonUint(pricesJson, string.concat(".", t));
            oracle.setPrice(address(equity), uint128(price6));

            equity.mint(msg.sender, 100_000e18);
            usdc.mint(msg.sender, 60_000e6);
            equity.approve(address(pool), type(uint256).max);
            usdc.approve(address(pool), type(uint256).max);
            pool.seed(30_000e6, 100_000e18);

            vault.setAsset(address(equity), true, address(pool), 3_000);
            equities[i] = address(equity);
        }

        vault.setLimits(10_000, 1_000);
        vault.setAgent(msg.sender);

        usdc.mint(msg.sender, 60_000e6);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(25_000e6);

        // the agent's first rebalance: every target weight in one anchored call
        uint256 nav = vault.navUsdc();
        uint256 buys;
        for (uint256 i = 0; i < tickers.length; i++) {
            if (vm.parseJsonUint(targetsJson, string.concat(".", tickers[i])) > 0) buys++;
        }
        MandateVault.Trade[] memory trades = new MandateVault.Trade[](buys);
        uint256 k;
        for (uint256 i = 0; i < tickers.length; i++) {
            uint256 bps = vm.parseJsonUint(targetsJson, string.concat(".", tickers[i]));
            if (bps == 0) continue;
            trades[k] = MandateVault.Trade({asset: equities[i], isBuy: true, amount: (nav * bps) / 10_000});
            k++;
        }
        vault.execute(trades, decisionHash, decisionUri);

        vm.stopBroadcast();

        console.log("USDC", address(usdc));
        console.log("oracle", address(oracle));
        console.log("vault", address(vault));
        console.log("navAfter", vault.navUsdc());
        (address[] memory toks, uint256[] memory bpsOut, uint256 cashBps) = vault.weightsBps();
        for (uint256 i = 0; i < toks.length; i++) {
            if (bpsOut[i] > 0) console.log("weight bps", bpsOut[i]);
        }
        console.log("cash bps", cashBps);
    }
}
