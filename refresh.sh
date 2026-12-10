#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0,'agent')
from mandate_agent import canonical, keccak_hex
d=json.loads(Path('data/decision.json').read_text())
Path('docs/data/decision.json').write_text(json.dumps(d, indent=2))
Path('docs/data/decision.canonical.json').write_text(canonical(d).decode())
h=keccak_hex(canonical(d))
Path('docs/data/decision.hash.txt').write_text(h+"\n")
Path('docs/data/backtest.json').write_text(Path('data/backtest.json').read_text())
Path('docs/data/prices.json').write_text(json.dumps({t: round(s['close'],2) for t,s in d['signals'].items()}, indent=2))
prices={t: round(s['close']*1e6) for t,s in d['signals'].items()}
targets={t: int(round(w*10000)) for t,w in d['targetWeights'].items()}
for t in d['universe']: targets.setdefault(t,0)
Path('contracts/config').mkdir(parents=True, exist_ok=True)
Path('contracts/config/prices.json').write_text(json.dumps(prices, indent=2))
Path('contracts/config/targets.json').write_text(json.dumps(targets, indent=2))
Path('contracts/config/anchor.env').write_text(f"DECISION_HASH={h}\nDECISION_URI=https://simsue-labs.github.io/mandate/data/decision.json\n")
print("hash", h)
PY
cd contracts && ./run_demo.sh 2>&1 | tail -4
