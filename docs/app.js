// OnCall case board. Static: reads docs/data (copied from cases/ and contracts/deployments/ by scripts/build-docs.mjs).
// The only network call besides those files is an optional read-only eth_call to a public Sepolia RPC.
import { keccak256 } from "./keccak.js";

const SEPOLIA_RPC = "https://ethereum-sepolia-rpc.publicnode.com";
const EX = { 11155111: "https://sepolia.etherscan.io/", 5318007: "https://lasna.reactscan.net/" };
const STATUS = { 0: ["none", "mute"], 1: ["open", "warn"], 2: ["treated", "warn"], 3: ["human needed", "bad"], 4: ["recovered", "ok"] };
const ACTION = { 1: "TOP_UP", 2: "PAY_DEST (reserved)", 3: "PAGE_HUMAN" };
const FAULT = {
  "a-1": "The patient stopped responding after running out of funds.",
  "a-2": "The patient stopped responding because it could not pay its debt.",
  "c-1": "The patient was listening for the wrong event topic, so the Ping never reached it.",
};
const NOTE_LABEL = { model: "Model diagnosis", rules: "Rule-based diagnosis", guard: "Safety check" };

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
  if (r.event === "Prescription") return ["Signed prescription posted", r.detail.replace(/amount (\d+)/, (_, w) => "amount " + react(w) + " lREACT").replace("action 1", "TOP_UP").replace("action 3", "PAGE_HUMAN")];
  if (r.event === "Verdict") return ["WatchdogRC verified and acted", r.detail.replace(/spent (\d+)/, (_, w) => "spent " + react(w) + " lREACT")];
  if (r.event === "Outcome") return ["Callback delivered: outcome recorded", r.detail.replace(/spent (\d+)/, (_, w) => "spent " + react(w) + " lREACT")];
  if (r.event === "CaseClosed") return ["Callback delivered: case closed", r.detail];
  if (r.event === "Watching") return ["WatchdogRC cron switched", "setCron by the operator"];
  return [r.event, r.detail];
}

// Keep the case in its own deployment, from the unanswered Ping to recovery or escalation.
function sliceCase(rows, id, evidence) {
  const isCase = (r) => r.detail.startsWith(`case ${id},`);
  const open = rows.findIndex((r) => r.event === "CaseOpened" && isCase(r));
  if (open < 0) return null;
  const pings = Number(/pings (\d+)/.exec(rows[open].detail)[1]);
  const pingTx = evidence.mcp?.calls.find((call) => call.tool === "trace_origin_event")?.arguments?.txHash;
  let a = rows.findIndex((r) => r.event === "Ping" && (pingTx ? r.tx.toLowerCase() === pingTx.toLowerCase() : r.detail === `n=${pings}`));
  if (a < 0 || a > open) a = open;
  const closed = rows.findIndex((r) => r.event === "CaseClosed" && isCase(r));
  const paged = rows.findIndex((r) => r.event === "Outcome" && isCase(r) && r.detail.includes(", status 3,"));
  const b = (closed >= 0 ? closed : paged >= 0 ? paged : rows.length - 1);
  // A prescription can share its block timestamp with the Lasna reaction it triggered.
  const timeline = rows.slice(a, b + 1).sort((x, y) => x.time - y.time || Number(y.event === "Prescription") - Number(x.event === "Prescription"));
  return { rows: timeline, opened: rows[open], closed: rows[closed], paged: rows[paged] };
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
  const prescription = sl.rows.find((r) => r.event === "Prescription");
  const verdict = sl.rows.find((r) => r.event === "Verdict");
  const clockNote = prescription && verdict && verdict.time < prescription.time
    ? '<p class="small">Times come from each chain’s blocks. The Lasna verdict was triggered by the Sepolia prescription.</p>'
    : "";
  return clockNote + h + "</div>";
}

function renderDecision(ev) {
  if (!ev.engine) {
    return `<div class="box"><h3>Decision</h3><p class="small" style="margin:0 0 8px">This prescription was typed by a person to test the wiring. No model was involved, and the evidence file says so.</p>
      <dl class="kv"><dt>note</dt><dd>${esc(ev.note || "")}</dd><dt>code</dt><dd class="mono">${esc(ev.code)}</dd><dt>action</dt><dd class="mono">${esc(ev.action)}</dd><dt>amount</dt><dd>${react(ev.amountWei)} lREACT</dd></dl></div>`;
  }
  const e = ev.engine, v = ev.verdict;
  const tools = ev.mcp.calls.map((c) => `<tr><td class="mono">${esc(c.tool)}</td><td><span class="mono">${esc(c.result?.verdict ?? "no answer")}</span> <span class="small">${esc(c.result?.confidence ?? "")}</span><div class="small">${esc(c.result?.summary ?? "")}</div></td></tr>`).join("");
  const model = e.kind === "llm";
  const attempts = (model ? e.attempts : e.modelAttempts)?.length ?? 0;
  const engine = model ? `<span class="tag ok">model</span> <span class="mono">${esc(e.model)}</span>` : `<span class="tag warn">rule table</span>`;
  const output = typeof e.rawOutput === "string" ? `<pre aria-label="Raw model response">${esc(e.rawOutput)}</pre>` : "";
  const rule = v.ruleTableWouldSay ? `<dt>fixed rule table</dt><dd><span class="mono">${esc(v.ruleTableWouldSay.action)} ${esc(v.ruleTableWouldSay.code)}</span> <span class="small">${v.ruleTableWouldSay.sameAction ? "same action as the model" : "different from the model. Recorded for comparison only, not used"}</span></dd>` : "";
  return `<div class="box"><h3>1. What Reactive MCP said</h3><table>${tools}</table><p class="small" style="margin:8px 0 0">${esc(ev.mcp.url)}, network ${esc(ev.mcp.network)}. Full tool inputs and outputs are in the evidence file.</p></div>
  <div class="box"><h3>2. ${model ? "What the model decided" : "What the rule table decided"}</h3>
    <dl class="kv"><dt>engine</dt><dd>${engine}, ${attempts} model call${attempts === 1 ? "" : "s"}${model ? `, ${e.usage?.prompt_tokens ?? "?"} tokens in, ${e.usage?.completion_tokens ?? "?"} out` : ""}</dd>
    ${model ? `<dt>prompt sha256</dt><dd class="mono">${esc(e.promptSha256)}</dd>` : ""}</dl>
    ${output}</div>
  <div class="box"><h3>3. Guard, before signing</h3>
    <dl class="kv"><dt>allowed codes</dt><dd class="mono">${v.allowedCodes.map(esc).join(", ")}</dd>
    <dt>funding finding in MCP</dt><dd>${v.fundingFindingInMcp ? "yes" : "no"}</dd>
    <dt>result</dt><dd><span class="tag ${v.final.guard === "ok" ? "ok" : "bad"}">${esc(v.final.guard)}</span> <span class="mono">${esc(v.final.action)} ${esc(v.final.code)}</span>, ${react(v.final.amountWei)} lREACT</dd>${rule}</dl></div>`;
}

const scenarioLabel = (scenario) => `Scenario ${scenario === "c-note" ? "C-note" : scenario.toUpperCase()}`;
const caseLabel = (c) => `${scenarioLabel(c.scenario)} · Case ${c.id}`;
const caseKey = (c) => `${c.scenario}-${c.id}`;

function renderDiagnosis(c) {
  const { humanNote, humanNoteSource } = c.evidence;
  const fault = FAULT[caseKey(c)];
  const label = NOTE_LABEL[humanNoteSource] ?? "Operator diagnosis";
  return `<section class="box diagnosis" aria-live="polite">
    <h2>${caseLabel(c)} · What went wrong</h2>
    ${fault ? `<p class="fault">${esc(fault)}</p>` : ""}
    ${humanNote ? `<p><strong>${label}</strong> ${esc(humanNote)}</p>` : `<p class="small">The earlier A and C cases predate operator notes. C-note is the first testnet case with a humanNote.</p>`}
  </section>`;
}

function showCase(c) {
  for (const b of document.querySelectorAll(".case")) b.setAttribute("aria-pressed", String(b.dataset.case === caseKey(c)));
  const sl = c.slice;
  const receipt = c.receipt;
  $("diagnosis").innerHTML = renderDiagnosis(c);
  $("detail").innerHTML = `<h2>${caseLabel(c)} · Timeline on both chains</h2>
  <div class="detail"><div>${sl ? renderTimeline(sl) : "<p>No collected events for this case.</p>"}</div>
  <div>${renderDecision(c.evidence)}
    <div class="box"><h3>${c.evidence.engine ? "4. " : ""}Check the evidence file against the chain</h3>
      <dl class="kv"><dt>file</dt><dd><a href="data/${c.meta.evidence}" target="_blank" rel="noopener">${c.meta.evidence}</a>${c.meta.agentLog ? ` · <a href="data/${c.meta.agentLog}" target="_blank" rel="noopener">agent log</a>` : ""}</dd>
      <dt>keccak256 of the file</dt><dd class="mono">${c.fileHash}</dd>
      ${receipt ? `<dt>hash in the signed prescription</dt><dd class="mono">${esc(receipt.evidenceHash)}</dd>` : ""}
      <dt>CaseBoard</dt><dd>${addrLink(c.run.origin.chainId, c.run.origin.caseBoard)}</dd>
      <dt>on CaseBoard now</dt><dd id="live" class="mono mute">not read yet</dd></dl>
      <p style="margin:10px 0 0"><button class="act" id="check">Read cases(${c.id}) from Sepolia</button> <span class="small">read-only eth_call to a public RPC, from your browser</span></p></div>
  </div></div>`;
  const btn = $("check"), live = $("live");
  btn.onclick = async () => {
    btn.disabled = true;
    live.textContent = "reading…";
    try {
      const oc = await onChainCase(c.run.origin.caseBoard, c.id);
      const same = oc.evidenceHash.toLowerCase() === c.fileHash.toLowerCase();
      const [st, cls] = STATUS[oc.status] || ["?", "mute"];
      live.className = "mono";
      live.innerHTML = `${oc.evidenceHash} <span class="tag ${same ? "ok" : "bad"}">${same ? "matches the file" : "does not match"}</span><br><span class="small">status ${oc.status} <span class="${cls}">${st}</span>, code ${esc(oc.code)}, ${esc(ACTION[oc.action] || oc.action)}, spent ${react(oc.spent)} lREACT, last reason ${esc(oc.lastReason)}${oc.recoverySeconds ? `, recovery ${oc.recoverySeconds} s` : ""}</span>`;
    } catch (err) {
      live.textContent = "could not read: " + err.message + ". Use the CaseBoard link above on Etherscan.";
    }
    btn.disabled = false;
  };
}

async function main() {
  const manifest = await getJson("manifest.json");
  const runs = await Promise.all(manifest.deployments.map(async (run) => {
    const prefix = run.dataDir ? run.dataDir + "/" : "";
    const [origin, reactive, txlog] = await Promise.all(["origin.json", "reactive.json", "txlog.json"].map((file) => getJson(prefix + file)));
    return { ...run, origin, reactive, txlog };
  }));
  const byScenario = new Map(runs.map((run) => [run.scenario, run]));
  $("addr").innerHTML = `<tr><th>Contract</th><th>Chain</th>${runs.map((run) => `<th>${scenarioLabel(run.scenario)}</th>`).join("")}</tr>` + [
    ["WatchdogRC", "reactive", "watchdogRC"],
    ["PatientRC", "reactive", "patientRC"],
    ["CaseBoard", "origin", "caseBoard"],
    ["DemoOrigin", "origin", "demoOrigin"],
    ["DemoDest", "origin", "demoDest"],
  ].map(([name, side, field]) => `<tr><td>${name}</td><td><span class="tag ${side === "reactive" ? "las" : "sep"}">${side === "reactive" ? "Reactive Lasna" : "Ethereum Sepolia"}</span></td>${runs.map((run) => `<td>${addrLink(run[side].chainId, run[side][field])}</td>`).join("")}</tr>`).join("");

  const cases = await Promise.all(manifest.cases.map(async (meta) => {
    const [bytes, receipt] = await Promise.all([getBytes(meta.evidence), meta.receipt ? getJson(meta.receipt) : null]);
    const evidence = JSON.parse(new TextDecoder().decode(bytes));
    const run = byScenario.get(meta.scenario);
    return { id: meta.id, scenario: meta.scenario, run, meta, evidence, receipt, fileHash: keccak256(bytes), slice: sliceCase(run.txlog.rows, meta.id, evidence) };
  }));
  const featured = (c) => c.id === c.run.featuredCase;
  cases.sort((a, b) => Number(featured(b)) - Number(featured(a)) || a.scenario.localeCompare(b.scenario) || a.id - b.id);
  $("cases").innerHTML = cases.map((c) => {
    const ev = c.evidence, fin = ev.verdict?.final || ev;
    const closed = c.slice?.closed;
    const by = ev.engine ? (ev.engine.kind === "llm" ? `model ${ev.engine.model}` : "rule table (model failed)") : "a person (wiring test)";
    const st = closed ? `<span class="tag ok">recovered</span>` : c.slice?.paged ? `<span class="tag warn">human needed</span>` : `<span class="tag warn">open</span>`;
    return `<button class="case" data-case="${caseKey(c)}" aria-pressed="false"><span class="n">${caseLabel(c)}</span> ${st}
      ${ev.humanNote || FAULT[caseKey(c)] ? `<span class="case-fault">${esc(ev.humanNote || FAULT[caseKey(c)])}</span>` : ""}
      <dl><dt>decided by</dt><dd>${esc(by)}</dd><dt>diagnosis</dt><dd class="mono">${esc(fin.code)}</dd><dt>treatment</dt><dd><span class="mono">${esc(fin.action)}</span>, ${react(fin.amountWei)} lREACT</dd>
      ${closed ? `<dt>recovery</dt><dd>${esc(/recovery (\d+ s)/.exec(closed.detail)?.[1] || "")}, recorded on-chain</dd>` : ""}
      ${c.slice?.paged ? `<dt>outcome</dt><dd class="mono">${esc(c.slice.paged.detail.split(", ").slice(2).join(" · ").replace(/spent (\d+)/, (_, w) => `${react(w)} lREACT spent`))}</dd>` : ""}
      <dt>opened</dt><dd>${c.slice ? new Date(c.slice.opened.time * 1000).toISOString().replace("T", " ").slice(0, 19) + " UTC" : "n/a"}</dd></dl></button>`;
  }).join("");
  for (const b of document.querySelectorAll(".case")) b.onclick = () => showCase(cases.find((c) => caseKey(c) === b.dataset.case));
  const query = new URLSearchParams(location.search);
  const scenario = query.get("scenario")?.toLowerCase() || "c-note";
  const want = Number(query.get("case") || byScenario.get(scenario)?.featuredCase);
  showCase(cases.find((c) => c.scenario === scenario && c.id === want) || cases[0]);

  const allRows = runs.flatMap((run) => run.txlog.rows.map((row) => ({ ...row, scenario: run.scenario }))).sort((a, b) => a.time - b.time);
  $("allrows").innerHTML = `<table><tr><th>#</th><th>UTC</th><th>Scenario</th><th>Chain</th><th>Contract</th><th>Event</th><th>Detail</th><th>Tx</th></tr>` + allRows.map((r, i) =>
    `<tr><td class="mono">${i + 1}</td><td class="mono">${new Date(r.time * 1000).toISOString().slice(5, 19).replace("T", " ")}</td><td>${scenarioLabel(r.scenario)}</td><td><span class="tag ${r.chainId === 5318007 ? "las" : "sep"}">${esc(r.chain)}</span></td><td>${esc(r.contract)}</td><td>${esc(r.event)}</td><td class="small">${esc(r.detail)}</td><td class="mono">${txLink(r.chainId, r.tx)}</td></tr>`).join("") + "</table>";
  $("foot").innerHTML = `Data built ${esc(manifest.builtAt)} from Ethereum Sepolia and Reactive Lasna logs. ${runs.map((run) => `${scenarioLabel(run.scenario)} collected ${esc(run.txlog.collectedAt)}.`).join(" ")}`;
}
main().catch((e) => { $("detail").innerHTML = `<p class="bad">Could not load data: ${esc(e.message)}</p>`; });
