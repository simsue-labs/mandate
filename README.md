# Mandate — an auditable equity agent on Base

An autonomous agent that rebalances a book of tokenized equities under a written
mandate, and anchors the reasoning behind every trade on chain.

**Live app:** https://simsue-labs.github.io/mandate/ · **Entry:** Base Stocks Maxxing
Season, *Agentic Stock Finance* track.

---

## The problem it answers

Agents that touch money are asked to be autonomous *and* accountable, and today
they are neither verifiable nor bounded. A user hands an agent a balance, the
agent trades, and afterwards nobody can show what it was allowed to do, what it
actually did, or why.

Mandate splits that into three things that can each be checked:

1. **A mandate the chain enforces.** Assets, per-name caps, a cash floor, a daily
   turnover cap, price staleness — all in the vault contract. An order outside the
   mandate reverts; the agent cannot widen its own limits, withdraw, or approve.
2. **A decision the agent publishes.** Every rebalance is preceded by a decision
   file: the signals it used, the ranking, the target weights, the constraints in
   force and a plain-English rationale.
3. **A hash that ties the two together.** The vault stores only
   `keccak256(canonical decision file)` in its `Decision` event. Anyone can take the
   published file, canonicalise it, hash it, and compare. The app does exactly that
   in your browser on the **Audit** tab.

The result is an agent whose behaviour can be replayed and whose reasoning can be
disputed, not just trusted.

## What the agent does

- Universe: ten listed equities (AAPL, MSFT, NVDA, AMZN, GOOGL, META, TSLA, JPM,
  XOM, COST), tracked on chain as synthetic equity tokens for this build.
- Signal: 3-month return divided by 20-day realised volatility, damped when price
  is below its 200-day average (trend filter), with a 50/200 stack bonus.
- Portfolio: top four names with a positive score, inverse-volatility sized, 30%
  cap per name, 10% cash floor — the same numbers the vault enforces.
- Cadence: one decision per rebalance, anchored on chain, published as JSON.

On 2026-12-09 the agent chose **COST 30.0%, AAPL 30.0%, AMZN 15.9%, META 14.1%, cash 10.0%**
and anchored that decision in transaction
`0x592fc96…` (block 68,555,201 of the demo fork).

## Architecture

```
agent/mandate_agent.py   signals, ranking, sizing, decision file, keccak of canonical bytes
agent/replay.py          twelve months of the same rules against SPY
contracts/src/
  MandateVault.sol       the mandate: allowlist, caps, cash floor, turnover, rationale hash
  EquityOracle.sol       prices with staleness limit and a per-update deviation band
  ExecutionPool.sol      testnet settlement desk: oracle price ± 30 bps fee
  SyntheticEquity.sol    ERC-20 tracker, no shareholder rights of any kind
contracts/test/          12 Foundry tests covering every guardrail
docs/                    the dashboard (static, no backend, hashes in the browser)
```

A rebalance is one call:

```solidity
vault.execute(Trade[] trades, bytes32 rationaleHash, string uri)
```

The vault checks the mandate after applying the trades. If the book would breach a
cap, the cash floor, the turnover limit, a stale price or the deviation band, the
whole call reverts — there is no partial state.

## Run it

```bash
# contracts
cd contracts && forge test            # 12 guardrail tests
./run_demo.sh                         # Base fork: deploy, seed, anchor the agent's decision

# agent
cd agent && python3 mandate_agent.py  # writes data/decision.json + its hash
python3 replay.py                     # twelve-month replay vs SPY

# app
cd docs && python3 -m http.server 8099 # http://127.0.0.1:8099
```

Deploying to Base Sepolia uses the same script with `--rpc-url $SEPOLIA_RPC` and a
funded key; the demo runs against a fork of Base mainnet so the USDC and DEX
semantics are the real ones without spending gas.

## Twelve-month replay

Same rules, daily closes, weekly rebalance, 15 bps round-trip cost:

| | Mandate | SPY |
|---|---|---|
| Return | -0.4% | -1.9% |
| Volatility | 15.8% | — |
| Max drawdown | 8.3% | — |
| Sharpe | 0.03 | — |

Small, honest numbers: the point of this entry is the accountability layer, not a
return claim.

## What this is not

- The equity tokens are synthetic testnet trackers. They carry **no** shareholder
  rights, no dividends, no voting, and no claim on any issuer. Nothing here
  references or implies an endorsement by any company.
- Not investment advice, and not a product that enables trading for US users; the
  build runs on a fork/testnet with paper USDC.
- The agent is deliberately simple. The contribution is the mandate + anchor
  pattern, which any strategy can sit inside.

## Roadmap

1. Deploy to Base Sepolia, then mainnet with a real DEX router behind the same
   vault interface (only the settlement target changes).
2. Chainlink or Pyth feeds instead of the pushed oracle; keep the staleness and
   deviation bands as a second line of defence.
3. Multi-agent mandates: several agents, disjoint mandates, one book.
4. Dispute flow: stake against a decision hash, resolve on the published file.

MIT licensed.
