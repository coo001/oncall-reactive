// Rewrites a deployment's address and loop tables from its collected chain data.
//   CASE=2 node scripts/readme-tables.mjs
//   SCENARIO=c node scripts/readme-tables.mjs
//   SCENARIO=c-note node scripts/readme-tables.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const scenario = (process.env.SCENARIO || "a").toLowerCase();
const subdirs = { a: "", c: "c", "c-note": "c-note" };
if (!Object.hasOwn(subdirs, scenario)) throw new Error("unknown scenario: " + scenario);
const subdir = subdirs[scenario];
const isC = scenario !== "a";
const marker = subdir ? subdir.toUpperCase() + "-" : "";
const readJson = (...parts) => JSON.parse(fs.readFileSync(path.join(root, ...parts), "utf8"));
const j = readJson("contracts/deployments", subdir, "txlog.json");
const id = Number(process.env.CASE || (isC ? 1 : 2));
const r = j.rows;
const ex = { 11155111: "https://sepolia.etherscan.io/", 5318007: "https://lasna.reactscan.net/" };
const link = (x) => `[\`${x.tx}\`](${ex[x.chainId]}tx/${x.tx})`;
const t = (x) => new Date(x.time * 1000).toISOString().slice(11, 19);
const need = (x, what) => { if (!x) throw new Error("row not found: " + what); return x; };
const mine = (ev) => need(r.find((y) => y.event === ev && y.detail.startsWith(`case ${id},`)), ev);
const A = (n, a, c) => `| ${n} | [\`${a}\`](${ex[c]}address/${a}) |`;
const addr = [
  A("WatchdogRC (reactive, Lasna)", j.reactive.watchdogRC, 5318007),
  A("PatientRC (reactive, Lasna, the contract being watched)", j.reactive.patientRC, 5318007),
  A("CaseBoard (callback target, Sepolia)", j.origin.caseBoard, 11155111),
  A("DemoOrigin (emits Ping, Sepolia)", j.origin.demoOrigin, 11155111),
  A("DemoDest (receives the Pong callback, Sepolia)", j.origin.demoDest, 11155111),
].join("\n");
const opened = mine("CaseOpened");
const pings = /pings (\d+)/.exec(opened.detail)[1];
const evidencePath = path.join(root, "cases", subdir, `${id}.json`);
const evidence = fs.existsSync(evidencePath) ? JSON.parse(fs.readFileSync(evidencePath, "utf8")) : null;
const pingTx = evidence?.mcp?.calls.find((call) => call.tool === "trace_origin_event")?.arguments?.txHash;
const lost = need(r.find((x) => x.event === "Ping" && (pingTx ? x.tx.toLowerCase() === pingTx.toLowerCase() : x.detail === `n=${pings}`)), "unanswered Ping");
const openTx = need([...r].reverse().find((x) => x.event === "CallbackRequest" && /WatchdogRC/.test(x.contract) && x.time <= opened.time), "open reaction");
const rx = mine("Prescription");
const code = rx.detail.split(", ")[1];
const reason = isC ? "PAGED_NO_SPEND" : "TOPPED_UP";
const outcomeRow = (event) => need(r.find((x) => x.event === event && x.detail.startsWith(`case ${id},`) && x.detail.split(", ")[2] === reason), event);
const verdict = outcomeRow("Verdict");
const outcome = outcomeRow("Outcome");
const by = process.env.RX_BY || (scenario === "c-note"
  ? "The operator posts the model's prescription after checking the agent's preview"
  : "The agent posts the prescription the model chose");
const steps = [
  ["1 origin event", `Ping ${lost.detail} on DemoOrigin. ${isC ? "The patient's topic filter misses the event" : "The patient is in debt, so nobody answers"}`, lost],
  ["2 reactive tx", `WatchdogRC Cron100 tick: a Ping unanswered for 180 s, opens case ${id} and requests a callback`, openTx],
  ["3 callback", "CaseBoard.openCase lands on Sepolia (CaseOpened)", opened],
  ["4 prescription", `${by}: CaseBoard.submitRx (${code}, ${isC ? "PAGE_HUMAN, 0 lREACT" : "top up 0.05 lREACT"})`, rx],
  ["5 reactive tx", isC ? "WatchdogRC verifies the prescription and emits PAGED_NO_SPEND, spent 0" : "WatchdogRC checks signer, caps and cooldown, then pays the patient with SYSTEM.depositTo inside react()", verdict],
  ["6 callback", isC ? "CaseBoard.recordOutcome (status 3 human needed, spent 0)" : "CaseBoard.recordOutcome (status 2 treated, spent 0.05)", outcome],
];
if (isC) {
  const cronOff = need(r.find((x) => x.event === "Watching" && x.block > verdict.block), "Cron off");
  steps.push(["7 operator cleanup", "WatchdogRC.setCron(false)", cronOff]);
} else {
  const ping2 = need(r.find((x) => x.event === "Ping" && x.time >= verdict.time), "Ping after refill");
  const pong2 = need(r.find((x) => x.event === "Pong" && x.detail === ping2.detail), "Pong after refill");
  const closed = mine("CaseClosed");
  steps.push(
    ["7 origin event", `Ping ${ping2.detail} after the refill`, ping2],
    ["8 callback", `PatientRC answers again: DemoDest.pong (Pong ${pong2.detail})`, pong2],
    ["9 callback", `WatchdogRC saw the Pong and closed the case: CaseBoard.closeCase (${/recovery \d+ s/.exec(closed.detail)[0]})`, closed],
  );
}
const stepTable = steps.map(([n, w, x]) => `| ${n} | ${w} | ${t(x)} | ${x.chain} | ${link(x)} |`).join("\n");
const file = path.join(root, "README.md");
let md = fs.readFileSync(file, "utf8");
const put = (name, body) => {
  const re = new RegExp(`(<!-- ${name}:START -->\\n)[\\s\\S]*?(<!-- ${name}:END -->)`);
  if (!re.test(md)) throw new Error("markers not found: " + name);
  md = md.replace(re, (_, a, b) => a + body + "\n" + b);
};
put(marker + "ADDR", "| Contract | Address |\n|---|---|\n" + addr);
put(marker + "STEPS", "| Step | What happened | Time (UTC) | Chain | Transaction |\n|---|---|---|---|---|\n" + stepTable);
fs.writeFileSync(file, md);
console.log(`README tables rewritten for case ${id} (${r.length} rows in the log)`);
