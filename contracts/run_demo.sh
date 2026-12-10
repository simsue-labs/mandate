#!/usr/bin/env bash
# Bring up a Base fork, deploy the demo, run the agent's first anchored rebalance,
# and export everything the dashboard needs as web/data/chain.json.
set -euo pipefail
cd "$(dirname "$0")"
export PATH=/workspace/.foundry/bin:$PATH

export DECISION_HASH=$(grep DECISION_HASH config/anchor.env | cut -d= -f2)
export DECISION_URI=$(grep DECISION_URI config/anchor.env | cut -d= -f2)

anvil --fork-url https://mainnet.base.org --chain-id 8453 --port 8545 > /tmp/anvil.log 2>&1 &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
sleep 9

forge script script/Demo.s.sol:Demo --rpc-url http://127.0.0.1:8545 --broadcast \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 > /tmp/demo.log 2>&1

python3 - <<'PY'
import json, os, urllib.request

R = "http://127.0.0.1:8545"

def rpc(method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(R, data=body, headers={"content-type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=20))["result"]

txs = json.load(open('broadcast/Demo.s.sol/8453/run-latest.json'))['transactions']
execs = [t for t in txs if (t.get('function') or '').startswith('execute')]
last = execs[-1]
vault = [t for t in txs if t.get('contractName') == 'MandateVault'][0]['contractAddress']
usdc = [t for t in txs if t.get('contractName') == 'MockUSDC'][0]['contractAddress']
oracle = [t for t in txs if t.get('contractName') == 'EquityOracle'][0]['contractAddress']

rc = rpc("eth_getTransactionReceipt", [last['hash']])
blk = rpc("eth_getBlockByNumber", [rc['blockNumber'], False])
weights_raw = rpc("eth_call", [{"to": vault, "data": "0x" + "weightsBps()"[:0]}, "latest"]) if False else None

chain = {
    "network": "base-fork",
    "chainId": 8453,
    "forkBlock": int(blk['number'], 16),
    "blockTimestamp": int(blk['timestamp'], 16),
    "contracts": {"vault": vault, "usdc": usdc, "oracle": oracle},
    "anchor": {
        "txHash": last['hash'],
        "block": int(rc['blockNumber'], 16),
        "gasUsed": int(rc['gasUsed'], 16),
        "status": int(rc['status'], 16),
        "rationaleHash": os.environ['DECISION_HASH'],
        "uri": os.environ['DECISION_URI'],
        "logs": len(rc['logs']),
    },
    "syntheticEquities": sorted(
        {t['contractAddress'] for t in txs if t.get('contractName') == 'SyntheticEquity'}
    ),
    "explorer": "https://basescan.org/tx/",
}
os.makedirs('../docs/data', exist_ok=True)
json.dump(chain, open('../docs/data/chain.json', 'w'), indent=2)
print(json.dumps(chain, indent=2))
PY

VAULT=$(python3 -c "import json;print(json.load(open('../docs/data/chain.json'))['contracts']['vault'])")
echo "nav: $(cast call "$VAULT" "navUsdc()(uint256)" --rpc-url http://127.0.0.1:8545)"
echo "weights: $(cast call "$VAULT" "weightsBps()(address[],uint256[],uint256)" --rpc-url http://127.0.0.1:8545 | head -c 300)"
