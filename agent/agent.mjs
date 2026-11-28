#!/usr/bin/env node
// OnCall agent: the on-call doctor for a stalled reactive contract.
//
//   CaseOpened on the case board (origin chain)
//     -> ask Reactive MCP what is wrong with the patient (read-only diagnostic tools)
//     -> write everything it saw to an evidence file
//     -> a model picks one of two treatments from that evidence (top up within the cap, or page a human)
//     -> sign the prescription with the diagnoser key and post it with CaseBoard.submitRx
//
// The agent never holds funds. Its signature is only a request: WatchdogRC re-checks the signature, the case id,
// the deadline, the per-case cap, the daily cap, the cooldown and its own minimum reserve before it pays anything.
//
// No npm dependencies. Signing and sending go through scripts/rx.sh (Foundry `cast`), so there is exactly one
// implementation of the prescription digest outside Solidity.
//
// Environment
//   ORIGIN_RPC        origin chain RPC (Ethereum Sepolia)                                   required
//   REACTIVE_RPC      Reactive RPC, default https://lasna-rpc.rnk.dev/
//   SIGN_ARGS         e.g. "--account oncall-diagnoser --password-file /path/pw"            required unless DRY_RUN=1
//   SEND_ARGS         e.g. "--account oncall-deployer  --password-file /path/pw"            required unless DRY_RUN=1
//   MCP_URL           default https://mcp.rnk.dev/mcp        MCP_NETWORK  default lasna
//   LLM_URL           OpenAI-compatible base URL (Gemini: https://generativelanguage.googleapis.com/v1beta/openai)
//   LLM_MODEL         model that makes the decision      LLM_MODEL_FALLBACK  tried once if the first one fails
//   LLM_KEY_FILE      path of a dotenv-style file that holds the API key, LLM_KEY_VAR the variable name in it.
//                     The key is read at call time, sent only as the Authorization header and never logged or
//                     written to the evidence file. (LLM_KEY works too, for local servers that need none.)
//   ALLOW_RULES=1     if the model fails, decide with the fixed rule table instead
//                     (the evidence file then says engine.kind = "rules"; without this flag nothing is signed)
//   AGENT_ENV_FILE    dotenv-style defaults for the variables above, default agent/.env (real env wins)
//   DEPLOYMENTS_DIR   default contracts/deployments          CASES_DIR  default cases
//   TOPUP_WEI         default top-up 50000000000000000 (0.05)  POLL_MS default 6000
//   ONCE=1            exit after the first case is handled    DRY_RUN=1  write the evidence file, do not sign or send
//   FROM_BLOCK        first origin block to scan (default: the deployment block)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, "..");
const env = process.env;
// Defaults from agent/.env (git-ignored). A variable that is already set, even to "", is left alone.
const dotenv = (file) => Object.fromEntries(fs.readFileSync(file, "utf8").split("\n").map((l) => l.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/))
  .filter(Boolean).map((m) => [m[1], m[2].replace(/^(["'])(.*)\1$/, "$2")]));
{
  const f = env.AGENT_ENV_FILE ?? path.join(here, ".env");
  if (f && fs.existsSync(f) && fs.statSync(f).isFile()) for (const [k, v] of Object.entries(dotenv(f))) if (!(k in env)) env[k] = v;
}
const dir = env.DEPLOYMENTS_DIR || path.join(root, "contracts/deployments");
const casesDir = env.CASES_DIR || path.join(root, "cases");
const originRpc = env.ORIGIN_RPC;
const reactiveRpc = env.REACTIVE_RPC || "https://lasna-rpc.rnk.dev/";
const mcpUrl = env.MCP_URL || "https://mcp.rnk.dev/mcp";
const network = env.MCP_NETWORK || "lasna";
const DRY = env.DRY_RUN === "1";
if (!originRpc) throw new Error("set ORIGIN_RPC");
if (!DRY && (!env.SIGN_ARGS || !env.SEND_ARGS)) throw new Error("set SIGN_ARGS and SEND_ARGS (or DRY_RUN=1)");

const origin = JSON.parse(fs.readFileSync(path.join(dir, "origin.json"), "utf8"));
const reactive = JSON.parse(fs.readFileSync(path.join(dir, "reactive.json"), "utf8"));
const topics = JSON.parse(fs.readFileSync(path.join(root, "scripts/topics.json"), "utf8"));
const topicOf = (name) => Object.keys(topics).find((k) => topics[k] === name);
const T_OPENED = topicOf("CaseOpened"), T_PING = topicOf("Ping");
const SYSTEM = "0x8888888888888888888888888888888888888888";
const log = (...a) => console.log(new Date().toISOString(), ...a);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const hex = (n) => "0x" + n.toString(16);

async function rpc(url, method, params) {
  const r = await fetch(url, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }), signal: AbortSignal.timeout(20000) });
  const j = await r.json();
  if (j.error) throw new Error(`${method}: ${j.error.message}`);
  return j.result;
}
const cast = (...args) => execFileSync("cast", args, { encoding: "utf8" }).trim();
const firstWord = (line) => line.trim().split(/\s+/)[0];

// ---- Reactive MCP (streamable HTTP, no auth). Every call is kept verbatim for the evidence file. ----
let mcpId = 0;
async function mcpCall(name, args) {
  const started = new Date().toISOString();
  const rec = { tool: name, arguments: args, calledAt: started };
  try {
    const r = await fetch(mcpUrl, { method: "POST", signal: AbortSignal.timeout(60000),
      headers: { "content-type": "application/json", accept: "application/json, text/event-stream" },
      body: JSON.stringify({ jsonrpc: "2.0", id: ++mcpId, method: "tools/call", params: { name, arguments: args } }) });
    const text = await r.text();
    // The server answers either plain JSON or one SSE "data:" line.
    const line = text.split("\n").find((l) => l.startsWith("data:"));
    const j = JSON.parse(line ? line.slice(5) : text);
    if (j.error) throw new Error(j.error.message || JSON.stringify(j.error));
    if (j.result?.isError) throw new Error(j.result.content?.[0]?.text || "tool error");
    rec.ok = true;
    rec.result = j.result.structuredContent ?? { text: j.result.content?.map((c) => c.text).join("\n") };
  } catch (e) {
    rec.ok = false;
    rec.error = String(e.message || e);
  }
  return rec;
}

// ---- what the model is allowed to choose from ----
const ACTIONS = { TOP_UP: 1, PAGE_HUMAN: 3 };

/// Verdict codes that literally appear in the MCP answers. The model may only use one of these as its diagnosis,
/// so it cannot invent a cause that the diagnostic tools did not report.
function mcpCodes(calls) {
  const s = new Set();
  for (const c of calls) {
    if (!c.ok) continue;
    if (c.result.verdict) s.add(c.result.verdict);
    for (const f of c.result.findings || []) if (f.verdict) s.add(f.verdict);
  }
  return [...s];
}

function facts(c, calls, capWei) {
  return {
    case: { id: c.id, patient: c.patient, pingsSeen: c.pings, pongsSeen: c.pongs, openedAt: c.openedAt },
    limits: { perCaseCapWei: capWei.toString(), defaultTopUpWei: (env.TOPUP_WEI || "50000000000000000") },
    mcp: calls.map((x) => x.ok
      ? { tool: x.tool, verdict: x.result.verdict, confidence: x.result.confidence, summary: x.result.summary,
          findings: (x.result.findings || []).map((f) => ({ stage: f.stage, verdict: f.verdict, confidence: f.confidence, summary: f.summary })),
          fix: x.result.fix, limits: x.result.limits, account: x.result.data?.account, subscriptions: x.result.data?.subscriptions }
      : { tool: x.tool, error: x.error }),
  };
}

const SYSTEM_PROMPT = `You are the on-call diagnostician for a stalled Reactive Network contract ("the patient").
You are given the output of Reactive MCP diagnostic tools for one open case. Decide ONE treatment:
- "TOP_UP": only when the MCP output shows the patient stopped because it cannot pay (debt > 0, or a funding
  finding such as low reserves). Choose amountWei (wei of REACT): enough to clear the debt plus a few reactions,
  normally limits.defaultTopUpWei, never above limits.perCaseCapWei.
- "PAGE_HUMAN": for every other cause (wrong subscription or topic, reverting react(), destination problem,
  anything unclear or unproven). Money cannot fix those. amountWei must be "0".
"code" must be the MCP verdict code that best names the cause; it must be one of the codes present in the MCP output.
"evidenceSummary": two or three sentences that cite the tool names, verdicts and numbers you relied on.
Answer with JSON only: {"code": string, "action": "TOP_UP" | "PAGE_HUMAN", "amountWei": string, "evidenceSummary": string}`;
const sha256 = (x) => "0x" + createHash("sha256").update(x).digest("hex");
const schemaFor = (codes) => ({ type: "object", required: ["code", "action", "amountWei", "evidenceSummary"],
  properties: { code: { type: "string", enum: codes }, action: { type: "string", enum: Object.keys(ACTIONS) },
    amountWei: { type: "string", description: "decimal integer, wei" }, evidenceSummary: { type: "string" } } });
const LLM = { url: env.LLM_URL, models: [...new Set([env.LLM_MODEL, env.LLM_MODEL_FALLBACK].filter(Boolean))] };

function llmKey() {
  if (env.LLM_KEY) return env.LLM_KEY;
  if (!env.LLM_KEY_FILE) return null;
  const k = dotenv(env.LLM_KEY_FILE)[env.LLM_KEY_VAR || "LLM_KEY"];
  if (!k) throw new Error("key variable not found in LLM_KEY_FILE");
  return k;
}

async function askModel(f, codes, model) {
  const key = llmKey();
  const scrub = (t) => (key ? String(t).split(key).join("<key>") : String(t));
  const url = LLM.url.replace(/\/$/, "") + "/chat/completions";
  const headers = { "content-type": "application/json" };
  if (key) headers.authorization = "Bearer " + key;
  const schema = schemaFor(codes);
  const messages = [{ role: "system", content: SYSTEM_PROMPT }, { role: "user", content: JSON.stringify(f) }];
  const r = await fetch(url, { method: "POST", headers, signal: AbortSignal.timeout(60000),
    body: JSON.stringify({ model, temperature: 0, messages,
      response_format: { type: "json_schema", json_schema: { name: "prescription", schema } } }) });
  if (!r.ok) throw new Error(scrub(`model HTTP ${r.status} ${(await r.text()).replace(/\s+/g, " ").slice(0, 200)}`));
  const j = await r.json();
  const raw = j.choices?.[0]?.message?.content ?? "";
  return { raw, parsed: JSON.parse(raw.match(/\{[\s\S]*\}/)[0]), model, modelReported: j.model, usage: j.usage, schema,
    promptSha256: sha256(JSON.stringify(messages)), systemPromptSha256: sha256(SYSTEM_PROMPT) };
}

/// True when the MCP output itself shows a payment problem. Money is only ever spent if this holds.
function fundingSeen(f) {
  const health = f.mcp.find((m) => m.tool === "get_rc_health" && !m.error);
  if (!health) return false;
  const debt = BigInt(health.account?.debt || "0") + BigInt(health.account?.legacyDebt || "0");
  const re = /DEBT|RESERVE|FUND|BLACKLIST/;
  return debt > 0n || re.test(health.verdict || "") || (health.findings || []).some((x) => x.stage === "funding" && re.test(x.verdict || ""));
}

/// Fixed rule table. It does not decide when a model answers: it is the stand-in when the model fails (only with
/// ALLOW_RULES=1, always labelled engine.kind = "rules") and its answer is stored next to the model's for comparison.
function rules(f) {
  const health = f.mcp.find((m) => m.tool === "get_rc_health" && !m.error);
  const debt = BigInt(health.account?.debt || "0") + BigInt(health.account?.legacyDebt || "0");
  const funding = (health.findings || []).find((x) => x.stage === "funding" && /DEBT|RESERVE|FUND|BLACKLIST/.test(x.verdict || ""));
  const other = f.mcp.flatMap((m) => m.findings || []).find((x) => /MISMATCH|INACTIVE|NO_SUBSCRIPTION|NO_FILTER|REVERT/.test(x.verdict || ""));
  if (other) return { code: other.verdict, action: "PAGE_HUMAN", amountWei: "0", reasoning: `rule: ${other.verdict} is not a funding problem, spending would not fix it` };
  if (debt > 0n || funding) {
    let amt = BigInt(f.limits.defaultTopUpWei);
    if (debt * 2n > amt) amt = debt * 2n;
    if (amt > BigInt(f.limits.perCaseCapWei)) amt = BigInt(f.limits.perCaseCapWei);
    return { code: funding?.verdict || health.verdict, action: "TOP_UP", amountWei: amt.toString(), reasoning: `rule: funding finding ${funding?.verdict || health.verdict}, debt ${debt} wei` };
  }
  return { code: health.verdict, action: "PAGE_HUMAN", amountWei: "0", reasoning: "rule: no funding finding, cause not established" };
}

/// The model's answer is a request, not an order: anything outside the two treatments is turned into "page a human".
function guard(v, codes, capWei, funding) {
  const bad = (why) => ({ code: codes[0] || "UNDIAGNOSED", action: "PAGE_HUMAN", amountWei: "0", guard: why });
  if (!v || !(v.action in ACTIONS)) return bad("unknown action");
  if (!codes.includes(v.code)) return bad("code not present in MCP output");
  if (Buffer.byteLength(v.code) > 31) return bad("code longer than 31 bytes");
  let amt;
  try { amt = BigInt(v.amountWei); } catch { return bad("amount is not an integer"); }
  if (v.action === "PAGE_HUMAN" && amt !== 0n) return bad("page-human with a non-zero amount");
  if (v.action === "TOP_UP" && (amt <= 0n || amt > capWei)) return bad("top-up outside (0, per-case cap]");
  if (v.action === "TOP_UP" && !funding) return bad("top-up without a funding finding in the MCP output");
  return { code: v.code, action: v.action, amountWei: amt.toString(), guard: "ok" };
}

async function lastPingTx() {
  const latest = Number(await rpc(originRpc, "eth_blockNumber", []));
  const logs = await rpc(originRpc, "eth_getLogs", [{ address: origin.demoOrigin, topics: [T_PING], fromBlock: hex(Math.max(origin.block, latest - 2000)), toBlock: hex(latest) }]);
  return logs.length ? logs[logs.length - 1].transactionHash : null;
}

async function handle(c) {
  const file = path.join(casesDir, `${c.id}.json`);
  if (fs.existsSync(file)) return log(`case ${c.id}: evidence file already exists, skipping`);
  log(`case ${c.id} opened for patient ${c.patient} (pings ${c.pings}, pongs ${c.pongs}); asking Reactive MCP`);
  const cfg = cast("call", reactive.watchdogRC, "cfg()(uint256,address,address,address,address,address,address,uint256,uint64,uint64,uint64,uint256,uint256,uint256)", "--rpc-url", reactiveRpc).split("\n");
  const capWei = BigInt(firstWord(cfg[11]));

  const calls = [await mcpCall("get_rc_health", { rc: c.patient, network })];
  calls.push(await mcpCall("list_subscriptions", { rc: c.patient, network }));
  const ping = await lastPingTx();
  if (ping) calls.push(await mcpCall("trace_origin_event", { originChainId: origin.chainId, txHash: ping, rc: c.patient, network }));
  for (const x of calls) log(`  MCP ${x.tool}: ${x.ok ? `${x.result.verdict} (${x.result.confidence})` : "FAILED " + x.error}`);

  const ev = { schema: "oncall.evidence.v1", createdAt: new Date().toISOString(),
    case: { id: c.id, chainId: origin.chainId, board: origin.caseBoard, patient: c.patient, pings: c.pings, pongs: c.pongs, openedTx: c.tx },
    mcp: { url: mcpUrl, network, calls } };

  // No diagnosis without MCP. There is deliberately no RPC-only fallback: the watchdog pages a human after rxTimeout.
  if (!calls[0].ok) {
    ev.engine = { kind: "none" };
    ev.verdict = null;
    ev.note = "get_rc_health failed, so no prescription was signed";
    fs.writeFileSync(path.join(casesDir, `${c.id}.undiagnosed.json`), JSON.stringify(ev, null, 2));
    log(`case ${c.id}: MCP unavailable, nothing signed`);
    return false;
  }
  const f = facts(c, calls, capWei), codes = mcpCodes(calls);
  let proposal;
  const attempts = [];
  if (LLM.url) for (const model of LLM.models) {
    try {
      const m = await askModel(f, codes, model);
      attempts.push({ model, ok: true });
      ev.engine = { kind: "llm", model: m.model, modelReported: m.modelReported, endpointHost: new URL(LLM.url).host,
        promptSha256: m.promptSha256, systemPromptSha256: m.systemPromptSha256, systemPrompt: SYSTEM_PROMPT,
        responseSchema: m.schema, input: f, rawOutput: m.raw, usage: m.usage, attempts };
      proposal = m.parsed;
      log(`  model ${model}: answered (${attempts.length} call${attempts.length > 1 ? "s" : ""})`);
      break;
    } catch (e) {
      attempts.push({ model, ok: false, error: String(e.message || e) });
      log(`  model ${model}: FAILED ${attempts.at(-1).error.slice(0, 120)}`);
    }
  }
  if (!proposal) {
    if (env.ALLOW_RULES !== "1") {
      ev.engine = { kind: "none", modelAttempts: attempts };
      ev.verdict = null;
      ev.note = "no model answer and ALLOW_RULES is not set, so no prescription was signed";
      fs.writeFileSync(path.join(casesDir, `${c.id}.undiagnosed.json`), JSON.stringify(ev, null, 2));
      log(`case ${c.id}: no model answer, nothing signed`);
      return false;
    }
    ev.engine = { kind: "rules", note: "fixed rule table, NOT a model decision (the model was not configured or failed)", modelAttempts: attempts, input: f };
    proposal = rules(f);
  }
  const funding = fundingSeen(f);
  const v = guard(proposal, codes, capWei, funding);
  ev.verdict = { proposed: proposal, allowedCodes: codes, fundingFindingInMcp: funding, final: v };
  if (ev.engine.kind === "llm") { const r = rules(f); ev.verdict.ruleTableWouldSay = { code: r.code, action: r.action, amountWei: r.amountWei, sameAction: r.action === v.action }; }
  // The file is written once and never touched again: evidenceHash = keccak256(file bytes).
  const bytes = Buffer.from(JSON.stringify(ev, null, 2));
  fs.writeFileSync(file, bytes);
  const hash = cast("keccak", "0x" + bytes.toString("hex"));
  log(`case ${c.id}: ${ev.engine.kind} says ${v.action} ${v.code} amount ${v.amountWei} (guard: ${v.guard}); evidence ${hash}`);
  if (DRY) return true;

  const out = execFileSync(path.join(root, "scripts/rx.sh"), [String(c.id), v.code, String(ACTIONS[v.action]), v.amountWei, hash],
    { encoding: "utf8", env: { ...env, ORIGIN_RPC: originRpc, DEPLOYMENTS_DIR: dir } });
  const tx = out.match(/submitRx tx (0x[0-9a-f]{64})/)?.[1];
  fs.writeFileSync(path.join(casesDir, `${c.id}.receipt.json`), JSON.stringify({ caseId: c.id, evidenceFile: `${c.id}.json`, evidenceHash: hash, submitRxTx: tx, sentAt: new Date().toISOString() }, null, 2));
  log(`case ${c.id}: prescription posted, tx ${tx}`);
  return true;
}

fs.mkdirSync(casesDir, { recursive: true });
let from = Number(env.FROM_BLOCK || origin.block);
log(`watching CaseBoard ${origin.caseBoard} from block ${from}; MCP ${mcpUrl}; engine ${LLM.url && LLM.models.length ? "llm " + LLM.models.join(" then ") + (env.ALLOW_RULES === "1" ? " (rule table if it fails)" : "") : env.ALLOW_RULES === "1" ? "rules" : "none (will not sign)"}${DRY ? "; DRY_RUN" : ""}`);
for (;;) {
  try {
    const latest = Number(await rpc(originRpc, "eth_blockNumber", []));
    for (let a = from; a <= latest; a += 5000) {
      const b = Math.min(a + 4999, latest);
      const logs = await rpc(originRpc, "eth_getLogs", [{ address: origin.caseBoard, topics: [T_OPENED], fromBlock: hex(a), toBlock: hex(b) }]);
      for (const l of logs) {
        const id = Number(BigInt(l.topics[1])), d = l.data.slice(2);
        // Only cases that are still open on the board (status 1). Closed or already judged cases are left alone.
        const st = cast("call", origin.caseBoard, "cases(uint256)(address,uint8,uint64,uint64,uint64,uint256,uint256,bytes32,uint8,uint256,bytes32,bytes32)", String(id), "--rpc-url", originRpc).split("\n");
        if (firstWord(st[1]) !== "1" || firstWord(st[8]) !== "0") continue;
        const done = await handle({ id, patient: "0x" + l.topics[2].slice(26), tx: l.transactionHash,
          pings: Number(BigInt("0x" + d.slice(0, 64))), pongs: Number(BigInt("0x" + d.slice(64, 128))), openedAt: Number(BigInt("0x" + d.slice(128, 192))) });
        if (env.ONCE === "1") process.exit(done ? 0 : 3);
      }
    }
    from = latest + 1;
  } catch (e) {
    log("error:", e.message || e);
  }
  await sleep(Number(env.POLL_MS || 6000));
}
