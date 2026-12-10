"""
Mandate agent — research, decide, and publish.

The agent scores a universe of listed equities on trend and risk-adjusted
momentum, sizes them under the same caps the vault enforces on chain, and writes
a decision record whose keccak256 is what the vault anchors in its Decision event.
Nothing here talks to a broker: it produces the decision and the trade plan, and
`anchor.py` puts that plan on chain.
"""
from __future__ import annotations

import json
import math
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "data" / "prices.json"

UNIVERSE = [
    ("AAPL", "Apple Inc.", "sAAPL"),
    ("MSFT", "Microsoft Corp.", "sMSFT"),
    ("NVDA", "NVIDIA Corp.", "sNVDA"),
    ("AMZN", "Amazon.com Inc.", "sAMZN"),
    ("GOOGL", "Alphabet Inc.", "sGOOGL"),
    ("META", "Meta Platforms Inc.", "sMETA"),
    ("TSLA", "Tesla Inc.", "sTSLA"),
    ("JPM", "JPMorgan Chase & Co.", "sJPM"),
    ("XOM", "Exxon Mobil Corp.", "sXOM"),
    ("COST", "Costco Wholesale Corp.", "sCOST"),
]

MAX_WEIGHT = 0.30      # per name, matches the vault's 3,000 bps cap
CASH_FLOOR = 0.10      # matches the vault's 1,000 bps floor
TOP_N = 4
VOL_TARGET_WINDOW = 20
BENCHMARK = "SPY"


def _fetch(ticker: str, months: int = 15) -> list[dict]:
    rng = f"{months}mo"
    url = (
        "https://query1.finance.yahoo.com/v8/finance/chart/"
        f"{ticker}?range={rng}&interval=1d"
    )
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (mandate-agent)"})
    with urllib.request.urlopen(req, timeout=30) as r:
        payload = json.load(r)
    res = payload["chart"]["result"][0]
    ts = res["timestamp"]
    closes = res["indicators"]["quote"][0]["close"]
    out = []
    for t, c in zip(ts, closes):
        if c is None:
            continue
        out.append({"t": int(t), "close": float(c)})
    return out


def load_prices(force: bool = False) -> Dict[str, list[dict]]:
    tickers = [t for t, _, _ in UNIVERSE] + [BENCHMARK]
    if CACHE.exists() and not force:
        data = json.loads(CACHE.read_text())
        if all(t in data for t in tickers):
            return data
    data = {}
    for t in tickers:
        data[t] = _fetch(t)
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    CACHE.write_text(json.dumps(data))
    return data


def pct(a: float, b: float) -> float:
    return (a / b) - 1.0


def stdev(xs: List[float]) -> float:
    if len(xs) < 2:
        return 0.0
    m = sum(xs) / len(xs)
    return math.sqrt(sum((x - m) ** 2 for x in xs) / (len(xs) - 1))


def daily_returns(closes: List[float]) -> List[float]:
    return [closes[i] / closes[i - 1] - 1.0 for i in range(1, len(closes))]


def score_series(prices: list[dict], idx: int) -> Dict[str, float] | None:
    """Signal for one name at bar `idx` using only bars up to `idx`."""
    if idx < 210:
        return None
    closes = [p["close"] for p in prices[: idx + 1]]
    last = closes[-1]
    mom_3m = pct(last, closes[idx - 63])
    sma50 = sum(closes[-50:]) / 50
    sma200 = sum(closes[-200:]) / 200
    vol20 = stdev(daily_returns(closes[-VOL_TARGET_WINDOW:])) * math.sqrt(252)
    if vol20 <= 0:
        return None
    trend = 1 if (last > sma50 > sma200) else (0.5 if last > sma200 else 0)
    # risk-adjusted momentum, damped when the long trend is broken
    score = (mom_3m / vol20) * (0.4 + 0.6 * trend)
    return {
        "close": last,
        "mom_3m": mom_3m,
        "vol_20d": vol20,
        "trend": trend,
        "score": score,
    }


def target_weights(signals: Dict[str, Dict[str, float]]) -> Dict[str, float]:
    ranked = sorted(signals.items(), key=lambda kv: kv[1]["score"], reverse=True)
    picks = [(t, s) for t, s in ranked if s["score"] > 0][:TOP_N]
    if not picks:
        return {}
    inv = {t: 1.0 / max(s["vol_20d"], 0.05) for t, s in picks}
    total = sum(inv.values())
    raw = {t: (1.0 - CASH_FLOOR) * inv[t] / total for t in inv}
    # cap and re-spread the excess over the uncapped names, twice is enough here
    for _ in range(2):
        excess = sum(max(0.0, w - MAX_WEIGHT) for w in raw.values())
        raw = {t: min(w, MAX_WEIGHT) for t, w in raw.items()}
        room = {t: MAX_WEIGHT - w for t, w in raw.items() if w < MAX_WEIGHT}
        room_total = sum(room.values())
        if excess <= 1e-9 or room_total <= 1e-9:
            break
        for t in room:
            raw[t] += excess * room[t] / room_total
    return {t: round(w, 4) for t, w in raw.items()}


def build_decision(prices: Dict[str, list[dict]], as_of_index: int | None = None) -> dict:
    spy = prices[BENCHMARK]
    idx = len(spy) - 1 if as_of_index is None else as_of_index
    as_of = datetime.fromtimestamp(spy[idx]["t"], tz=timezone.utc).strftime("%Y-%m-%d")

    signals, skipped = {}, []
    for ticker, name, _ in UNIVERSE:
        s = score_series(prices[ticker], idx)
        if s is None:
            skipped.append(ticker)
            continue
        signals[ticker] = s

    weights = target_weights(signals)
    ranked = sorted(signals.items(), key=lambda kv: kv[1]["score"], reverse=True)

    reasons = []
    for t in weights:
        s = signals[t]
        reasons.append(
            f"{t}: 3-month {s['mom_3m']*100:+.1f}%, 20-day vol {s['vol_20d']*100:.0f}% annualised, "
            f"{'uptrend intact' if s['trend'] == 1.0 else ('above the 200-day' if s['trend'] == 0.5 else 'below the 200-day')}"
        )
    rationale = (
        f"As of {as_of} the agent holds {len(weights)} names at {sum(weights.values())*100:.0f}% invested "
        f"and {100 - sum(weights.values())*100:.0f}% cash. Names are ranked by risk-adjusted 3-month momentum "
        f"with trend damping; size is inverse to 20-day volatility, capped at {MAX_WEIGHT*100:.0f}% a name "
        f"with a {CASH_FLOOR*100:.0f}% cash floor. Selected: " + "; ".join(reasons) + ". "
        f"Benchmark for comparison: {BENCHMARK}."
    )

    return normalise({
        "asOf": as_of,
        "universe": [t for t, _, _ in UNIVERSE],
        "signals": {t: {k: round(v, 6) for k, v in s.items()} for t, s in signals.items()},
        "ranking": [t for t, _ in ranked],
        "targetWeights": weights,
        "constraints": {
            "maxWeightPerName": MAX_WEIGHT,
            "cashFloor": CASH_FLOOR,
            "topN": TOP_N,
            "turnoverCapPerDay": 0.25,
        },
        "rationale": rationale,
        "skipped": skipped,
    })


def normalise(value):
    """Integral floats become ints so the JSON and its canonical bytes agree in any language."""
    if isinstance(value, float) and value.is_integer():
        return int(value)
    if isinstance(value, dict):
        return {k: normalise(v) for k, v in value.items()}
    if isinstance(value, list):
        return [normalise(v) for v in value]
    return value


def canonical(obj: dict) -> bytes:
    return json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()


def keccak_hex(data: bytes) -> str:
    from Crypto.Hash import keccak  # pycryptodome

    k = keccak.new(digest_bits=256)
    k.update(data)
    return "0x" + k.hexdigest()


def trade_plan(decision: dict, current: Dict[str, float] | None = None) -> list[dict]:
    """USDC-notional trades that move `current` weights onto the targets.

    The calling script converts each leg into a vault Trade (buy amount in USDC,
    sell amount in token units at the quoted price).
    """
    current = current or {}
    plan = []
    for t, w in decision["targetWeights"].items():
        delta = w - current.get(t, 0.0)
        if abs(delta) >= 0.01:
            plan.append({"ticker": t, "side": "buy" if delta > 0 else "sell", "weightDelta": round(delta, 4)})
    for t, w in current.items():
        if t not in decision["targetWeights"] and w >= 0.01:
            plan.append({"ticker": t, "side": "sell", "weightDelta": round(-w, 4)})
    return plan


if __name__ == "__main__":
    prices = load_prices(force="--refresh" in __import__("sys").argv)
    d = build_decision(prices)
    out = ROOT / "data" / "decision.json"
    out.write_text(json.dumps(d, indent=2))
    print(json.dumps({"asOf": d["asOf"], "weights": d["targetWeights"], "hashInput": keccak_hex(canonical(d))}, indent=2))
