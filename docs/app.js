// OnCall case board. Static: reads docs/data (copied from cases/ and contracts/deployments/ by scripts/build-docs.mjs).
// The only network call besides those files is an optional read-only eth_call to a public Sepolia RPC.
import { keccak256 } from "./keccak.js";

const REPO = "https://github.com/coo001/oncall-reactive"; // public repository URL, filled in when the repository is published
const SEPOLIA_RPC = "https://ethereum-sepolia-rpc.publicnode.com";
const EX = { 11155111: "https://sepolia.etherscan.io/", 5318007: "https://lasna.reactscan.net/" };
const STATUS = { 0: ["none", "mute"], 1: ["open", "warn"], 2: ["treated", "warn"], 3: ["human needed", "bad"], 4: ["recovered", "ok"] };
const ACTION = { 1: "TOP_UP", 2: "PAY_DEST (reserved)", 3: "PAGE_HUMAN" };

const $ = (id) => document.getElementById(id);
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const short = (h) => h.slice(0, 10) + "…" + h.slice(-6);
const txLink = (chainId, tx) => `<a href="${EX[chainId]}tx/${tx}" target="_blank" rel="noopener" title="${tx}">${short(tx)}</a>`;
const addrLink = (chainId, a) => `<a class="mono" href="${EX[chainId]}address/${a}" target="_blank" rel="noopener">${a}</a>`;
const clock = (t) => new Date(t * 1000).toISOString().slice(11, 19);
const react = (wei) => (Number(BigInt(wei)) / 1e18).toString();
const getJson = async (p) => (await fetch("data/" + p)).json();
const getBytes = async (p) => new Uint8Array(await (await fetch("data/" + p)).arrayBuffer());
const ascii = (hex) => { let s = ""; for (let i = 2; i < 66; i += 2) { const c = parseInt(hex.slice(i, i + 2), 16); if (c) s += String.fromCharCode(c); } return s; };

// What each collected row means, in plain words.
function describe(r) {
  const who = r.contract;
  if (r.event === "Ping") return ["Origin event: Ping " + r.detail, "DemoOrigin"];
  if (r.event === "Pong") return ["Callback delivered: Pong " + r.detail, "DemoDest (sent by PatientRC)"];
  if (r.event === "CallbackRequest" && /PatientRC/.test(who)) return ["PatientRC reacted", "requests the Pong callback"];
  if (r.event === "CallbackRequest" && /WatchdogRC/.test(who)) return ["WatchdogRC reacted", "requests a callback to CaseBoard"];
  if (r.event === "CaseOpened") return ["Callback delivered: case opened", r.detail];
  if (r.event === "Prescription") return ["Agent posted a signed prescription", r.detail.replace(/amount (\d+)/, (_, w) => "amount " + react(w) + " lREACT").replace("action 1", "TOP_UP").replace("action 3", "PAGE_HUMAN")];
  if (r.event === "Verdict") return ["WatchdogRC verified and acted", r.detail.replace(/spent (\d+)/, (_, w) => "spent " + react(w) + " lREACT")];
  if (r.event === "Outcome") return ["Callback delivered: outcome recorded", r.detail.replace(/spent (\d+)/, (_, w) => "spent " + react(w) + " lREACT")];
  if (r.event === "CaseClosed") return ["Callback delivered: case closed", r.detail];
  if (r.event === "Watching") return ["WatchdogRC cron switched", "setCron by the operator"];
  return [r.event, r.detail];
}

// Rows that belong to one case: from the Ping nobody answered up to CaseClosed.
function sliceCase(rows, id) {
  const open = rows.findIndex((r) => r.event === "CaseOpened" && r.detail.startsWith(`case ${id},`));
  if (open < 0) return null;
  const pings = Number(/pings (\d+)/.exec(rows[open].detail)[1]);
  let a = rows.findIndex((r) => r.event === "Ping" && r.detail === `n=${pings}`);
  if (a < 0 || a > open) a = open;
  let b = rows.findIndex((r) => r.event === "CaseClosed" && r.detail.startsWith(`case ${id},`));
  if (b < 0) b = rows.length - 1;
  return { rows: rows.slice(a, b + 1), opened: rows[open], closed: rows[b].event === "CaseClosed" ? rows[b] : null };
}

async function onChainCase(board, id) {
  const data = "0xf09790dd" + id.toString(16).padStart(64, "0");
  const res = await fetch(SEPOLIA_RPC, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to: board, data }, "latest"] }) });
  const j = await res.json();
  if (!j.result || j.result.length < 2 + 64 * 12) throw new Error(j.error?.message || "unexpected RPC answer");
  const w = (i) => "0x" + j.result.slice(2 + 64 * i, 2 + 64 * (i + 1));
  return { status: Number(BigInt(w(1))), recoverySeconds: Number(BigInt(w(4))), code: ascii(w(7)), action: Number(BigInt(w(8))), spent: BigInt(w(9)), evidenceHash: w(10), lastReason: ascii(w(11)) };
}

function renderTimeline(sl) {
  let h = `<div class="tl"><div class="h">UTC</div><div class="h sep">Ethereum Sepolia</div><div class="h las">Reactive Lasna</div>`;
  for (const r of sl.rows) {
    const [title, sub] = describe(r);
    const cls = r.chainId === 5318007 ? "las" : "sep";
    const cell = `<div class="ev ${cls}"><b>${esc(title)}</b><span>${esc(sub)}</span>${txLink(r.chainId, r.tx)}</div>`;
    h += `<div class="t">${clock(r.time)}</div>` + (cls === "sep" ? `<div>${cell}</div><div></div>` : `<div></div><div>${cell}</div>`);
  }
  return h + "</div>";
}

function renderDecision(ev) {
  if (!ev.engine) {
    return `<div class="box"><h3>Decision</h3><p class="small" style="margin:0 0 8px">This prescription was typed by a person to test the wiring. No model was involved, and the evidence file says so.</p>
      <dl class="kv"><dt>note</dt><dd>${esc(ev.note || "")}</dd><dt>code</dt><dd class="mono">${esc(ev.code)}</dd><dt>action</dt><dd class="mono">${esc(ev.action)}</dd><dt>amount</dt><dd>${react(ev.amountWei)} lREACT</dd></dl></div>`;
  }
  const e = ev.engine, v = ev.verdict;
  const tools = ev.mcp.calls.map((c) => `<tr><td class="mono">${esc(c.tool)}</td><td><span class="mono">${esc(c.result?.verdict ?? "no answer")}</span> <span class="small">${esc(c.result?.confidence ?? "")}</span><div class="small">${esc(c.result?.summary ?? "")}</div></td></tr>`).join("");
  const engine = e.kind === "llm" ? `<span class="tag ok">model</span> <span class="mono">${esc(e.model)}</span>` : `<span class="tag warn">rule table</span> the model did not answer`;
  const rule = v.ruleTableWouldSay ? `<dt>fixed rule table</dt><dd><span class="mono">${esc(v.ruleTableWouldSay.action)} ${esc(v.ruleTableWouldSay.code)}</span> <span class="small">${v.ruleTableWouldSay.sameAction ? "same action as the model" : "different from the model. Recorded for comparison only, not used"}</span></dd>` : "";
  return `<div class="box"><h3>1. What Reactive MCP said</h3><table>${tools}</table><p class="small" style="margin:8px 0 0">${esc(ev.mcp.url)}, network ${esc(ev.mcp.network)}. Full tool inputs and outputs are in the evidence file.</p></div>
  <div class="box"><h3>2. What the model decided</h3>
    <dl class="kv"><dt>engine</dt><dd>${engine}, ${e.attempts.length} call${e.attempts.length > 1 ? "s" : ""}, ${e.usage?.prompt_tokens ?? "?"} tokens in, ${e.usage?.completion_tokens ?? "?"} out</dd>
    <dt>prompt sha256</dt><dd class="mono">${esc(e.promptSha256)}</dd></dl>
    <pre>${esc(e.rawOutput)}</pre></div>
  <div class="box"><h3>3. Guard, before signing</h3>
    <dl class="kv"><dt>allowed codes</dt><dd class="mono">${v.allowedCodes.map(esc).join(", ")}</dd>
    <dt>funding finding in MCP</dt><dd>${v.fundingFindingInMcp ? "yes" : "no"}</dd>
    <dt>result</dt><dd><span class="tag ${v.final.guard === "ok" ? "ok" : "bad"}">${esc(v.final.guard)}</span> <span class="mono">${esc(v.final.action)} ${esc(v.final.code)}</span>, ${react(v.final.amountWei)} lREACT</dd>${rule}</dl></div>`;
}

async function showCase(S, c) {
  for (const b of document.querySelectorAll(".case")) b.setAttribute("aria-pressed", String(Number(b.dataset.id) === c.id));
  const sl = c.slice;
  const receipt = c.receipt;
  $("detail").innerHTML = `<h2>Case ${c.id}: timeline on both chains</h2>
  <div class="detail"><div>${sl ? renderTimeline(sl) : "<p>No collected events for this case.</p>"}</div>
  <div>${renderDecision(c.evidence)}
    <div class="box"><h3>${c.evidence.engine ? "4. " : ""}Check the evidence file against the chain</h3>
      <dl class="kv"><dt>file</dt><dd><a href="data/${c.meta.evidence}" target="_blank" rel="noopener">${c.meta.evidence}</a>${c.meta.agentLog ? ` · <a href="data/${c.meta.agentLog}" target="_blank" rel="noopener">agent log</a>` : ""}</dd>
      <dt>keccak256 of the file</dt><dd class="mono">${c.fileHash}</dd>
      ${receipt ? `<dt>hash the agent signed</dt><dd class="mono">${esc(receipt.evidenceHash)}</dd>` : ""}
      <dt>on CaseBoard now</dt><dd id="live" class="mono mute">not read yet</dd></dl>
      <p style="margin:10px 0 0"><button class="act" id="check">Read cases(${c.id}) from Sepolia</button> <span class="small">read-only eth_call to a public RPC, from your browser</span></p></div>
  </div></div>`;
  $("check").onclick = async () => {
    const btn = $("check"); btn.disabled = true; $("live").textContent = "reading…";
    try {
      const oc = await onChainCase(S.origin.caseBoard, c.id);
      const same = oc.evidenceHash.toLowerCase() === c.fileHash.toLowerCase();
      const [st, cls] = STATUS[oc.status] || ["?", "mute"];
      $("live").className = "mono";
      $("live").innerHTML = `${oc.evidenceHash} <span class="tag ${same ? "ok" : "bad"}">${same ? "matches the file" : "does not match"}</span><br><span class="small">status ${oc.status} <span class="${cls}">${st}</span>, code ${esc(oc.code)}, ${esc(ACTION[oc.action] || oc.action)}, spent ${react(oc.spent)} lREACT, last reason ${esc(oc.lastReason)}, recovery ${oc.recoverySeconds} s</span>`;
    } catch (err) {
      $("live").textContent = "could not read: " + err.message + ". Use the CaseBoard link above on Etherscan instead.";
    }
    btn.disabled = false;
  };
}

async function main() {
  const [manifest, origin, reactive, txlog] = await Promise.all(["manifest.json", "origin.json", "reactive.json", "txlog.json"].map(getJson));
  const S = { origin, reactive, rows: txlog.rows };
  $("links").innerHTML = `${REPO ? `<a href="${REPO}">Repository</a>` : ""}<a href="${EX[11155111]}address/${origin.caseBoard}" target="_blank" rel="noopener">CaseBoard on Etherscan</a><a href="${EX[5318007]}address/${reactive.watchdogRC}" target="_blank" rel="noopener">WatchdogRC on Reactscan</a>`;
  $("addr").innerHTML = `<tr><th>Contract</th><th>Chain</th><th>Address</th></tr>` + [
    ["WatchdogRC, the reactive contract that watches and pays", 5318007, reactive.watchdogRC],
    ["PatientRC, the reactive contract being watched", 5318007, reactive.patientRC],
    ["CaseBoard, callback target and public record", 11155111, origin.caseBoard],
    ["DemoOrigin, emits Ping", 11155111, origin.demoOrigin],
    ["DemoDest, receives the Pong callback", 11155111, origin.demoDest],
  ].map(([n, c, a]) => `<tr><td>${n}</td><td><span class="tag ${c === 5318007 ? "las" : "sep"}">${c === 5318007 ? "Reactive Lasna" : "Ethereum Sepolia"}</span></td><td>${addrLink(c, a)}</td></tr>`).join("");

  const cases = [];
  for (const meta of manifest.cases) {
    const bytes = await getBytes(meta.evidence);
    const evidence = JSON.parse(new TextDecoder().decode(bytes));
    const receipt = meta.receipt ? await getJson(meta.receipt) : null;
    cases.push({ id: meta.id, meta, evidence, receipt, fileHash: keccak256(bytes), slice: sliceCase(S.rows, meta.id) });
  }
  $("cases").innerHTML = cases.map((c) => {
    const ev = c.evidence, fin = ev.verdict?.final || ev;
    const closed = c.slice?.closed;
    const by = ev.engine ? (ev.engine.kind === "llm" ? `model ${ev.engine.model}` : "rule table (model failed)") : "a person (wiring test)";
    const st = closed ? `<span class="tag ok">recovered</span>` : `<span class="tag warn">not closed in the log</span>`;
    return `<button class="case" data-id="${c.id}" aria-pressed="false"><span class="n">Case ${c.id}</span> ${st}
      <dl><dt>decided by</dt><dd>${esc(by)}</dd><dt>diagnosis</dt><dd class="mono">${esc(fin.code)}</dd><dt>treatment</dt><dd><span class="mono">${esc(fin.action)}</span>, ${react(fin.amountWei)} lREACT</dd>
      <dt>recovery</dt><dd>${closed ? esc(/recovery (\d+ s)/.exec(closed.detail)?.[1] || "") + ", recorded on-chain" : "n/a"}</dd><dt>opened</dt><dd>${c.slice ? new Date(c.slice.opened.time * 1000).toISOString().replace("T", " ").slice(0, 19) + " UTC" : "n/a"}</dd></dl></button>`;
  }).join("");
  for (const b of document.querySelectorAll(".case")) b.onclick = () => showCase(S, cases.find((c) => c.id === Number(b.dataset.id)));
  const want = Number(new URLSearchParams(location.search).get("case"));
  await showCase(S, cases.find((c) => c.id === want) || cases[cases.length - 1]);

  $("allrows").innerHTML = `<table><tr><th>#</th><th>UTC</th><th>Chain</th><th>Contract</th><th>Event</th><th>Detail</th><th>Tx</th></tr>` + S.rows.map((r, i) =>
    `<tr><td class="mono">${i + 1}</td><td class="mono">${new Date(r.time * 1000).toISOString().slice(5, 19).replace("T", " ")}</td><td><span class="tag ${r.chainId === 5318007 ? "las" : "sep"}">${esc(r.chain)}</span></td><td>${esc(r.contract)}</td><td>${esc(r.event)}</td><td class="small">${esc(r.detail)}</td><td class="mono">${txLink(r.chainId, r.tx)}</td></tr>`).join("") + "</table>";
  $("foot").innerHTML = `Data collected from chain logs by <span class="mono">scripts/collect.mjs</span> at ${esc(txlog.collectedAt || "")}; page data built ${esc(manifest.builtAt)}. Testnets only: Ethereum Sepolia (11155111) and Reactive Lasna (5318007). The patient is a demo contract.`;
}
main().catch((e) => { $("detail").innerHTML = `<p class="bad">Could not load data: ${esc(e.message)}</p>`; });
