// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {MandateVault, IERC20, IOracle} from "../src/MandateVault.sol";
import {EquityOracle} from "../src/EquityOracle.sol";
import {ExecutionPool} from "../src/ExecutionPool.sol";
import {SyntheticEquity} from "../src/SyntheticEquity.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";
import {IERC20Like, IOracleLike} from "../src/ExecutionPool.sol";

contract MandateVaultTest is Test {
    MockUSDC usdc;
    EquityOracle oracle;
    MandateVault vault;

    SyntheticEquity aapl;
    SyntheticEquity nvda;
    ExecutionPool aaplPool;
    ExecutionPool nvdaPool;

    address owner = address(this);
    address agent = address(0xA9E47);

    bytes32 constant HASH = keccak256("decision-1");

    function setUp() public {
        usdc = new MockUSDC();
        oracle = new EquityOracle(owner, owner);
        vault = new MandateVault(IERC20(address(usdc)), IOracle(address(oracle)), owner);
        vault.setAgent(agent);

        aapl = new SyntheticEquity("Synthetic Apple", "sAAPL", address(this));
        nvda = new SyntheticEquity("Synthetic NVIDIA", "sNVDA", address(this));
        aaplPool = new ExecutionPool(IERC20Like(address(usdc)), IOracleLike(address(oracle)), IERC20Like(address(aapl)), owner, 30);
        nvdaPool = new ExecutionPool(IERC20Like(address(usdc)), IOracleLike(address(oracle)), IERC20Like(address(nvda)), owner, 30);

        oracle.setPrice(address(aapl), 250e6);
        oracle.setPrice(address(nvda), 180e6);

        vault.setAsset(address(aapl), true, address(aaplPool), 3_000);
        vault.setAsset(address(nvda), true, address(nvdaPool), 3_000);
        vault.setLimits(10_000, 1_000);

        // inventory for the desks, and the owner's own book
        aapl.mint(address(this), 1_000e18);
        nvda.mint(address(this), 1_000e18);
        usdc.mint(address(this), 500_000e6);
        aapl.approve(address(aaplPool), type(uint256).max);
        nvda.approve(address(nvdaPool), type(uint256).max);
        usdc.approve(address(aaplPool), type(uint256).max);
        usdc.approve(address(nvdaPool), type(uint256).max);
        aaplPool.seed(50_000e6, 500e18);
        nvdaPool.seed(50_000e6, 500e18);

        usdc.mint(address(vault), 1_000e6); // 1,000 USDC book
    }

    function _buy(address asset, uint256 amount) internal pure returns (MandateVault.Trade[] memory trades) {
        trades = new MandateVault.Trade[](1);
        trades[0] = MandateVault.Trade({asset: asset, isBuy: true, amount: amount});
    }

    function test_rebalance_inside_the_mandate() public {
        vm.prank(agent);
        vault.execute(_buy(address(aapl), 300e6), HASH, "ipfs://decision-1.json");

        (address[] memory tokens, uint256[] memory bps, uint256 cashBps) = vault.weightsBps();
        assertEq(tokens.length, 2);
        assertGt(bps[0], 2_500);
        assertLt(bps[0], 3_001);
        assertGt(cashBps, 6_000);
    }

    function test_rejects_asset_outside_the_mandate() public {
        SyntheticEquity rogue = new SyntheticEquity("Rogue", "RGE", address(this));
        rogue.mint(address(this), 100e18);
        oracle.setPrice(address(rogue), 10e6);
        ExecutionPool roguePool = new ExecutionPool(IERC20Like(address(usdc)), IOracleLike(address(oracle)), IERC20Like(address(rogue)), owner, 30);
        rogue.approve(address(roguePool), type(uint256).max);
        usdc.approve(address(roguePool), type(uint256).max);
        roguePool.seed(1_000e6, 100e18);

        vm.prank(agent);
        vm.expectRevert(MandateVault.NotAllowed.selector);
        vault.execute(_buy(address(rogue), 10e6), HASH, "ipfs://d.json");
    }

    function test_rejects_breaching_asset_cap() public {
        // 40% of the book into a 30% asset
        vm.prank(agent);
        vm.expectRevert(MandateVault.WeightsOutOfBand.selector);
        vault.execute(_buy(address(aapl), 400e6), HASH, "ipfs://d.json");
    }

    function test_rejects_breaching_cash_floor() public {
        vm.prank(agent);
        vm.expectRevert(MandateVault.CashBelowFloor.selector);
        vault.execute(_buy(address(aapl), 950e6), keccak256("d2"), "ipfs://d2.json");
    }

    function test_rejects_breaching_daily_turnover() public {
        vault.setLimits(2_500, 1_000);
        vm.startPrank(agent);
        vault.execute(_buy(address(aapl), 200e6), keccak256("d3"), "ipfs://d3.json");
        vm.expectRevert(MandateVault.TurnoverExceeded.selector);
        vault.execute(_buy(address(nvda), 200e6), keccak256("d4"), "ipfs://d4.json");
        vm.stopPrank();
    }

    function test_turnover_resets_next_day() public {
        vm.startPrank(agent);
        vault.execute(_buy(address(aapl), 200e6), keccak256("d5"), "ipfs://d5.json");
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);
        oracle.setPrice(address(nvda), 180e6);
        vm.startPrank(agent);
        vault.execute(_buy(address(nvda), 200e6), keccak256("d6"), "ipfs://d6.json");
        vm.stopPrank();
    }

    function test_rejects_stale_price() public {
        vm.warp(block.timestamp + 2 days);
        vm.prank(agent);
        vm.expectRevert(EquityOracle.PriceTooOld.selector);
        vault.execute(_buy(address(aapl), 100e6), HASH, "ipfs://d.json");
    }

    function test_oracle_rejects_a_jump_outside_the_band() public {
        vm.expectRevert(EquityOracle.DeviationTooLarge.selector);
        oracle.setPrice(address(aapl), 300e6); // +20% against a 10% band
    }

    function test_requires_a_rationale() public {
        vm.prank(agent);
        vm.expectRevert(MandateVault.MissingRationale.selector);
        vault.execute(_buy(address(aapl), 100e6), bytes32(0), "");
    }

    function test_only_the_agent_can_execute() public {
        vm.expectRevert(MandateVault.NotAgent.selector);
        vault.execute(_buy(address(aapl), 100e6), HASH, "ipfs://d.json");
    }

    function test_pause_stops_the_agent() public {
        vault.setPaused(true);
        vm.prank(agent);
        vm.expectRevert(MandateVault.IsPaused.selector);
        vault.execute(_buy(address(aapl), 100e6), HASH, "ipfs://d.json");
    }

    function test_decision_event_carries_the_reasoning_hash() public {
        vm.recordLogs();
        vm.prank(agent);
        vault.execute(_buy(address(aapl), 300e6), HASH, "ipfs://decision-1.json");

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 sig = keccak256("Decision(bytes32,string,uint256,address,uint256)");
        bool found;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == sig) {
                assertEq(logs[i].topics[1], HASH, "rationale hash");
                assertEq(address(uint160(uint256(logs[i].topics[2]))), agent, "agent");
                found = true;
            }
        }
        assertTrue(found, "Decision event missing");
    }
}
