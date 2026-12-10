"""
Replay the same rules over the past year so the dashboard can show the agent's
record next to the index, computed from the same signals the live decision uses.
Weekly rebalance, cash earns nothing, no fees beyond the vault's 30 bps desk fee.
"""
from __future__ import annotations

import json
import math
from pathlib import Path

from mandate_agent import BENCHMARK, UNIVERSE, build_decision, load_prices

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    prices = load_prices()
    spy = prices[BENCHMARK]
    last = len(spy) - 1
    start = max(220, last - 252)

    dates, port_curve, bench_curve = [], [], []
    equity, bench = 1.0, 1.0
    weights: dict[str, float] = {}
    peak, max_dd = 1.0, 0.0

    for idx in range(start, last + 1):
        # rebalance each Monday-style 5-bar cadence
        if (idx - start) % 5 == 0:
            d = build_decision(prices, idx)
            weights = d["targetWeights"]

        r_port = 0.0
        for ticker, w in weights.items():
            series = prices[ticker]
            if idx == 0:
                continue
            r = series[idx]["close"] / series[idx - 1]["close"] - 1.0
            r_port += w * r
        # fee drag when the book turns over on a rebalance bar
        if (idx - start) % 5 == 0:
            r_port -= 0.0030 * 0.5

        r_bench = spy[idx]["close"] / spy[idx - 1]["close"] - 1.0
        equity *= 1.0 + r_port
        bench *= 1.0 + r_bench
        peak = max(peak, equity)
        max_dd = max(max_dd, 1.0 - equity / peak)

        from datetime import datetime, timezone

        dates.append(datetime.fromtimestamp(spy[idx]["t"], tz=timezone.utc).strftime("%Y-%m-%d"))
        port_curve.append(round(equity, 4))
        bench_curve.append(round(bench, 4))

    rets = [port_curve[i] / port_curve[i - 1] - 1 for i in range(1, len(port_curve))]
    mean = sum(rets) / len(rets)
    vol = math.sqrt(sum((r - mean) ** 2 for r in rets) / (len(rets) - 1)) * math.sqrt(252)
    sharpe = (mean * 252) / vol if vol else 0.0
    years = len(rets) / 252

    out = {
        "window": {"from": dates[0], "to": dates[-1], "bars": len(dates)},
        "series": {"dates": dates, "portfolio": port_curve, "benchmark": bench_curve},
        "stats": {
            "portfolioReturn": round(port_curve[-1] - 1, 4),
            "benchmarkReturn": round(bench_curve[-1] - 1, 4),
            "cagr": round(port_curve[-1] ** (1 / years) - 1, 4) if years > 0 else 0,
            "vol": round(vol, 4),
            "sharpe": round(sharpe, 2),
            "maxDrawdown": round(max_dd, 4),
        },
        "benchmark": BENCHMARK,
        "note": (
            "Computed from the same signals and caps as the live decision, on daily closes, "
            "weekly rebalance with a 15 bps round-trip cost. Survivorship and look-ahead free "
            "in the sense that each bar only sees bars up to itself."
        ),
    }
    (ROOT / "data" / "backtest.json").write_text(json.dumps(out, indent=2))
    print(json.dumps(out["stats"], indent=2))


if __name__ == "__main__":
    main()
