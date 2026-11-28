#!/usr/bin/env node
// Collects every transaction of the loop from both chains and writes them in time order:
//   <deployments>/txlog.json  (machine readable)   <deployments>/txlog.md  (table for the README)
// Read-only: only eth_getLogs / eth_getBlockByNumber. No keys, no dependencies (Node 18+).
//
//   ORIGIN_RPC=<Ethereum Sepolia RPC> node scripts/collect.mjs
//   optional: REACTIVE_RPC (default https://lasna-rpc.rnk.dev/), DEPLOYMENTS_DIR, CHUNK (blocks per request)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const dir = process.env.DEPLOYMENTS_DIR || path.join(here, "../contracts/deployments");
const originRpc = process.env.ORIGIN_RPC;
const reactiveRpc = process.env.REACTIVE_RPC || "https://lasna-rpc.rnk.dev/";
if (!originRpc) throw new Error("set ORIGIN_RPC");
const CHUNK = Number(process.env.CHUNK || 5000);
const SYSTEM = "0x8888888888888888888888888888888888888888";
const o = JSON.parse(fs.readFileSync(path.join(dir, "origin.json"), "utf8"));
const r = JSON.parse(fs.readFileSync(path.join(dir, "reactive.json"), "utf8"));
const names = JSON.parse(fs.readFileSync(path.join(here, "topics.json"), "utf8"));
const topicOf = (name) => Object.keys(names).find((k) => names[k] === name);
const explorer = { [o.chainId]: "https://sepolia.etherscan.io/tx/", [r.chainId]: "https://lasna.reactscan.net/tx/" };
const chainName = { [o.chainId]: "Ethereum Sepolia", [r.chainId]: "Reactive Lasna" };

let id = 0;
async function rpc(url, method, params) {
  for (let attempt = 0; ; attempt++) {
    const res = await fetch(url, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }),
    });
    const j = await res.json().catch(() => ({ error: { message: `HTTP ${res.status}` } }));
    if (!j.error) return j.result;
    if (attempt >= 3) throw new Error(`${method}: ${j.error.message}`);
    await new Promise((s) => setTimeout(s, 800 * (attempt + 1)));
  }
}
const hex = (n) => "0x" + n.toString(16);
const pad = (a) => "0x" + a.toLowerCase().replace(/^0x/, "").padStart(64, "0");

async function logs(url, from, filter) {
  const latest = Number(await rpc(url, "eth_blockNumber", []));
  const out = [];
  for (let a = from; a <= latest; a += CHUNK) {
    const b = Math.min(a + CHUNK - 1, latest);
    out.push(...(await rpc(url, "eth_getLogs", [{ ...filter, fromBlock: hex(a), toBlock: hex(b) }])));
  }
  return out;
}
const tsCache = new Map();
async function timestamp(url, log) {
  if (Number(log.blockTimestamp || 0) > 0) return Number(log.blockTimestamp); // Lasna returns "0x0" here
  const key = url + log.blockNumber;
  if (!tsCache.has(key)) tsCache.set(key, Number((await rpc(url, "eth_getBlockByNumber", [log.blockNumber, false])).timestamp));
  return tsCache.get(key);
}
function detail(name, l) {
  const t = l.topics, d = l.data.slice(2);
  const word = (i) => BigInt("0x" + d.slice(64 * i, 64 * (i + 1)));
  const text = (i) => Buffer.from(d.slice(64 * i, 64 * (i + 1)), "hex").toString("latin1").replace(/\0+$/, "");
  if (name === "Ping" || name === "Pong") return `n=${BigInt(t[1])}`;
  if (name === "CaseOpened") return `case ${BigInt(t[1])}, pings ${word(0)}, pongs ${word(1)}`;
  if (name === "Prescription") return `case ${BigInt(t[1])}, ${text(0)}, action ${word(1)}, amount ${word(2)}`;
  if (name === "RxRefused") return `case ${BigInt(t[1])}, ${text(0)}`;
  if (name === "Outcome" || name === "Verdict") return `case ${BigInt(t[1])}, status ${word(0)}, ${text(1)}, spent ${word(2)}`;
  if (name === "CaseClosed") return `case ${BigInt(t[1])}, recovery ${word(0)} s`;
  if (name === "CallbackRequest") return `to chain ${BigInt(t[1])}, from 0x${t[2].slice(26)}, recipient 0x${t[3].slice(26)}`;
  return "";
}

const rows = [];
const add = async (url, chainId, contract, list) => {
  for (const l of list) {
    const name = names[l.topics[0]] || l.topics[0];
    rows.push({
      time: await timestamp(url, l), chainId, chain: chainName[chainId], contract, event: name,
      detail: detail(name, l), block: Number(l.blockNumber), logIndex: Number(l.logIndex), tx: l.transactionHash,
    });
  }
};
for (const [label, addr] of [["DemoOrigin", o.demoOrigin], ["DemoDest", o.demoDest], ["CaseBoard", o.caseBoard]]) {
  await add(originRpc, o.chainId, label, await logs(originRpc, o.block, { address: addr }));
}
for (const [label, addr] of [["PatientRC", r.patientRC], ["WatchdogRC", r.watchdogRC]]) {
  await add(reactiveRpc, r.chainId, label, await logs(reactiveRpc, r.block, { address: addr }));
  // The reactive transaction itself: the system contract logs each callback this contract requested.
  const cb = await logs(reactiveRpc, r.block, { address: SYSTEM, topics: [topicOf("CallbackRequest"), null, pad(addr)] });
  await add(reactiveRpc, r.chainId, `System (for ${label})`, cb);
}
rows.sort((a, b) => a.time - b.time || a.chainId - b.chainId || a.block - b.block || a.logIndex - b.logIndex);

const iso = (t) => new Date(t * 1000).toISOString().replace(".000Z", "Z");
const t0 = rows.length ? rows[0].time : 0;
fs.writeFileSync(path.join(dir, "txlog.json"), JSON.stringify({ collectedAt: new Date().toISOString(), origin: o, reactive: r, rows }, null, 2));
const md = [
  "| # | time (UTC) | +s | chain | contract | event | detail | tx |",
  "|---|---|---|---|---|---|---|---|",
  ...rows.map((x, i) => `| ${i + 1} | ${iso(x.time)} | ${x.time - t0} | ${x.chain} | ${x.contract} | ${x.event} | ${x.detail} | [${x.tx.slice(0, 10)}…](${explorer[x.chainId]}${x.tx}) |`),
].join("\n");
fs.writeFileSync(path.join(dir, "txlog.md"), md + "\n");
console.log(`${rows.length} log rows -> ${path.join(dir, "txlog.md")}`);
const count = {};
rows.forEach((x) => (count[x.event] = (count[x.event] || 0) + 1));
console.log(count);
