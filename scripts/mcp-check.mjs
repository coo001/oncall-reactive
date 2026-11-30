#!/usr/bin/env node
// Read-only: ask Reactive MCP about a reactive contract and print the verdict codes. Sends nothing, signs nothing.
//   node scripts/mcp-check.mjs <rc address> [origin tx hash] [origin chain id, default 11155111]
// Exit code 2 when the health check reports a payment problem (debt / reserves), 0 otherwise.
const [rc, tx, chain = "11155111"] = process.argv.slice(2);
if (!rc) { console.error("usage: mcp-check.mjs <rc> [originTxHash] [originChainId]"); process.exit(1); }
const url = process.env.MCP_URL || "https://mcp.rnk.dev/mcp", network = process.env.MCP_NETWORK || "lasna";
let id = 0;
async function call(name, args) {
  const r = await fetch(url, { method: "POST", headers: { "content-type": "application/json", accept: "application/json, text/event-stream" },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method: "tools/call", params: { name, arguments: args } }), signal: AbortSignal.timeout(60000) });
  const t = await r.text(), l = t.split("\n").find((x) => x.startsWith("data:"));
  const s = JSON.parse(l ? l.slice(5) : t).result?.structuredContent || {};
  console.log(`${name}: ${s.verdict} (${s.confidence}) ${s.summary || ""}`);
  for (const f of s.findings || []) console.log(`  - ${f.stage}: ${f.verdict} (${f.confidence}) ${f.summary || ""}`);
  return s;
}
const h = await call("get_rc_health", { rc, network });
if (h.data?.account) console.log(`  account: debt ${h.data.account.debt} reserves ${h.data.account.reserves}`);
await call("list_subscriptions", { rc, network });
if (tx) await call("trace_origin_event", { originChainId: Number(chain), txHash: tx, rc, network });
const money = /^(?!FUNDED$).*(DEBT|RESERVE|FUND|BLACKLIST)/;
process.exit(money.test(h.verdict || "") || (h.findings || []).some((f) => f.stage === "funding" && money.test(f.verdict || "")) ? 2 : 0);
