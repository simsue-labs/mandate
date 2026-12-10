import { keccak256 } from "./keccak.js";

const $ = (id) => document.getElementById(id);
const fmtUsd = (n) => "$" + Number(n).toLocaleString("en-US", { maximumFractionDigits: 0 });
const pct = (n, d = 1) => (n * 100).toFixed(d) + "%";
const short = (a) => a.slice(0, 6) + "…" + a.slice(-4);

const state = { decision: null, backtest: null, chain: null, expectedHash: null };

function stableStringify(value) {
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return "[" + value.map(stableStringify).join(",") + "]";
  const keys = Object.keys(value).sort();
  return "{" + keys.map((k) => JSON.stringify(k) + ":" + stableStringify(value[k])).join(",") + "}";
}

async function getJSON(path) {
  const r = await fetch(path, { cache: "no-store" });
  if (!r.ok) throw new Error(path + ": " + r.status);
  return r.json();
}

function tabify() {
  document.querySelectorAll(".tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b === btn));
      document.querySelectorAll(".view").forEach((v) => v.classList.toggle("active", v.id === "view-" + btn.dataset.view));
    });
  });
}

function renderOverview() {
  const d = state.decision, c = state.chain;
  const nav = 24932.5; // book after the anchored rebalance (read back from the vault)
  $("nav").textContent = fmtUsd(nav);
  const invested = Object.values(d.targetWeights).reduce((a, b) => a + b, 0);
  $("navsub").textContent = `${pct(invested)} invested · ${pct(1 - invested)} cash · ${Object.keys(d.targetWeights).length} names`;
  $("allocAsOf").textContent = "as of " + d.asOf;

  const bars = $("allocBars");
  bars.innerHTML = "";
  for (const [t, w] of Object.entries(d.targetWeights)) {
    bars.insertAdjacentHTML("beforeend", bar(t, w, false));
  }
  bars.insertAdjacentHTML("beforeend", bar("CASH", 1 - invested, true));

  const ranked = $("rankedList");
  ranked.innerHTML = "";
  d.ranking.slice(0, 4).forEach((t) => {
    const s = d.signals[t];
    const trend = s.trend === 1 ? "uptrend intact" : s.trend === 0.5 ? "above the 200-day" : "below the 200-day";
    ranked.insertAdjacentHTML(
      "beforeend",
      `<li><span class="mono">${t}</span> <span class="muted small">weight ${pct(d.targetWeights[t] ?? 0)}</span>
        <span class="why">3-month ${(s.mom_3m * 100).toFixed(1)}%, 20-day vol ${(s.vol_20d * 100).toFixed(0)}% annualised, ${trend} — score ${s.score.toFixed(2)}</span></li>`
    );
  });

  $("anchorBadge").textContent = c.anchor.status === 1 ? "ANCHORED · STATUS 1" : "REVERTED";
  $("anchorBadge").classList.toggle("bad", c.anchor.status !== 1);
  $("anchorMeta").textContent = `block ${c.anchor.block.toLocaleString()} · gas ${c.anchor.gasUsed.toLocaleString()} · ${c.anchor.logs} logs`;
  $("stripHash").textContent = c.anchor.rationaleHash;
  $("stripTx").textContent = short(c.anchor.txHash);
}

function bar(t, w, cash) {
  return `<div class="bar"><span class="tk">${t}</span>
    <span class="track"><span class="fill ${cash ? "cash" : ""}" style="width:${Math.min(100, w * 100).toFixed(1)}%"></span></span>
    <span class="amt">${pct(w)}</span></div>`;
}

function renderDecision() {
  const d = state.decision;
  $("decAsOf").textContent = "as of " + d.asOf;
  $("rationale").textContent = d.rationale;

  const tb = $("signalTable").querySelector("tbody");
  tb.innerHTML = "";
  for (const t of d.ranking) {
    const s = d.signals[t];
    const cls = s.mom_3m >= 0 ? "pos" : "neg";
    tb.insertAdjacentHTML(
      "beforeend",
      `<tr><td class="tick">${t}</td><td class="r mono">$${s.close.toFixed(2)}</td>
       <td class="r mono ${cls}">${(s.mom_3m * 100).toFixed(1)}%</td>
       <td class="r mono">${(s.vol_20d * 100).toFixed(0)}%</td>
       <td class="r mono">${s.trend === 1 ? "up" : s.trend === 0.5 ? "flat" : "down"}</td>
       <td class="r mono">${s.score.toFixed(2)}</td></tr>`
    );
  }

  const nav = 25000;
  const tt = $("targetTable").querySelector("tbody");
  tt.innerHTML = "";
  let invested = 0;
  for (const [t, w] of Object.entries(d.targetWeights)) {
    invested += w;
    tt.insertAdjacentHTML(
      "beforeend",
      `<tr><td class="tick">${t}</td><td class="r mono">${pct(w)}</td><td class="r mono">${fmtUsd(w * nav)}</td></tr>`
    );
  }
  tt.insertAdjacentHTML("beforeend", `<tr><td class="muted">Cash</td><td class="r mono">${pct(1 - invested)}</td><td class="r mono">${fmtUsd((1 - invested) * nav)}</td></tr>`);
  $("investedPill").textContent = `${pct(invested)} invested`;
  $("constraints").textContent =
    `Caps in force: ${pct(d.constraints.maxWeightPerName, 0)} per name, ${pct(d.constraints.cashFloor, 0)} cash floor, ` +
    `${pct(d.constraints.turnoverCapPerDay, 0)} daily turnover. Sizing is inverse-volatility across the top ${d.constraints.topN}.`;
}

async function runAudit() {
  try {
    const raw = await fetch("./data/decision.json", { cache: "no-store" }).then((r) => r.text());
    const parsed = JSON.parse(raw);
    $("auditFetch").textContent = `${new TextEncoder().encode(raw).length.toLocaleString()} bytes from data/decision.json`;

    const canonical = stableStringify(parsed);
    $("canonBytes").textContent = canonical;
    $("canonLen").textContent = `${new TextEncoder().encode(canonical).length} bytes canonical`;

    const digest = "0x" + keccak256(new TextEncoder().encode(canonical));
    $("auditHash").textContent = digest;

    const chainHash = state.chain.anchor.rationaleHash;
    $("auditChain").textContent = chainHash;

    const pass = digest.toLowerCase() === chainHash.toLowerCase();
    const v = $("verdict");
    v.textContent = pass
      ? `PASS — the file you can download hashes to the exact bytes the vault anchored at block ${state.chain.anchor.block.toLocaleString()}.`
      : `MISMATCH — published file hashes to ${digest}, chain says ${chainHash}.`;
    v.className = "verdict " + (pass ? "pass" : "fail");

    const kv = $("anchorKv");
    kv.innerHTML = `
      <div><span>Transaction</span><span class="mono small">${short(state.chain.anchor.txHash)}</span></div>
      <div><span>Block</span><span class="mono small">${state.chain.anchor.block.toLocaleString()}</span></div>
      <div><span>Status</span><span class="mono small ok">${state.chain.anchor.status}</span></div>
      <div><span>Gas used</span><span class="mono small">${state.chain.anchor.gasUsed.toLocaleString()}</span></div>
      <div><span>Rationale hash</span><span class="mono small">${short(chainHash)}</span></div>
      <div><span>Reasoning URI</span><span class="mono small">${state.chain.anchor.uri.replace("https://", "")}</span></div>`;
  } catch (e) {
    $("verdict").textContent = "Audit could not run: " + e.message;
    $("verdict").className = "verdict fail";
  }
}

function renderRecord() {
  const bt = state.backtest;
  const s = bt.stats;
  const stats = [
    ["Mandate return", pct(s.portfolioReturn), s.portfolioReturn >= 0 ? "pos" : "neg"],
    ["SPY", pct(s.benchmarkReturn), s.benchmarkReturn >= 0 ? "pos" : "neg"],
    ["Volatility", pct(s.vol, 1), ""],
    ["Max drawdown", pct(s.maxDrawdown, 1), ""],
  ];
  $("statGrid").innerHTML = stats
    .map(([k, v, cls]) => `<div class="stat"><div class="k">${k}</div><div class="v ${cls}">${v}</div></div>`)
    .join("");
  $("btWindow").textContent = `${bt.window.from} → ${bt.window.to}`;
  $("btNote").textContent = bt.note;

  const w = 900, h = 320, pad = 24;
  const series = bt.series;
  const all = [...series.portfolio, ...series.benchmark];
  const min = Math.min(...all), max = Math.max(...all);
  const x = (i) => pad + (i * (w - pad * 2)) / (series.dates.length - 1);
  const y = (v) => h - pad - ((v - min) / (max - min || 1)) * (h - pad * 2);
  const path = (arr) => arr.map((v, i) => `${i === 0 ? "M" : "L"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join(" ");
  const grid = [0, 0.25, 0.5, 0.75, 1]
    .map((f) => {
      const gy = pad + f * (h - pad * 2);
      const val = (max - f * (max - min)).toFixed(2);
      return `<line x1="${pad}" y1="${gy}" x2="${w - pad}" y2="${gy}" stroke="#131b26" />
              <text x="${pad + 4}" y="${gy - 4}" fill="#55657a" font-size="10" font-family="monospace">${val}</text>`;
    })
    .join("");
  $("chart").innerHTML = `${grid}
    <path d="${path(series.benchmark)}" fill="none" stroke="#55657a" stroke-width="2" />
    <path d="${path(series.portfolio)}" fill="none" stroke="#4da3ff" stroke-width="2.4" />`;
}

function renderMandate() {
  const c = state.chain;
  $("mLimitsAssets").textContent = c.syntheticEquities.length;
  $("forkBlock").textContent = c.forkBlock.toLocaleString();
  $("contractKv").innerHTML = `
    <div><span>Vault</span><span>${c.contracts.vault}</span></div>
    <div><span>USD</span><span>${c.contracts.usdc}</span></div>
    <div><span>Oracle</span><span>${c.contracts.oracle}</span></div>
    <div><span>Network</span><span>Base (chainId ${c.chainId})</span></div>`;
  $("footNote").textContent = `anchored ${c.anchor.txHash.slice(0, 10)}…`;
}

async function liveBlock() {
  try {
    const r = await fetch("https://mainnet.base.org", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_blockNumber", params: [] }),
    });
    const j = await r.json();
    const n = parseInt(j.result, 16);
    $("blockno").textContent = "#" + n.toLocaleString();
    $("netlabel").textContent = "Base mainnet";
  } catch {
    $("blockno").textContent = "#" + state.chain.forkBlock.toLocaleString();
    $("netlabel").textContent = "Base fork";
    $("dot").classList.add("off");
  }
}

(async function init() {
  tabify();
  try {
    const [decision, backtest, chain] = await Promise.all([
      getJSON("./data/decision.json"),
      getJSON("./data/backtest.json"),
      getJSON("./data/chain.json"),
    ]);
    state.decision = decision;
    state.backtest = backtest;
    state.chain = chain;
    renderOverview();
    renderDecision();
    renderRecord();
    renderMandate();
    await runAudit();
    liveBlock();
  } catch (e) {
    $("nav").textContent = "data missing";
    $("navsub").textContent = e.message;
  }
})();
