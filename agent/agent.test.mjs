import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { readHumanNote } from "./decide.mjs";

const agent = new URL("./agent.mjs", import.meta.url);
const deployments = new URL("../contracts/deployments/c/", import.meta.url);
const note = "The patient listens for the wrong Ping topic. Update the subscription to use the topic emitted by DemoOrigin and send a fresh Ping.";
const asModule = (source) => "data:text/javascript," + encodeURIComponent(source);
const hashModule = asModule(readFileSync(new URL("../docs/keccak.js", import.meta.url), "utf8"));
const { keccak256 } = await import(hashModule);

// Preload local stand-ins for the external calls, then run the real agent in dry-run mode.
async function installMocks(mode, note, hashModule) {
  const assert = (await import("node:assert/strict")).default;
  const { readFileSync } = await import("node:fs");
  const { pathToFileURL } = await import("node:url");
  const { syncBuiltinESMExports } = await import("node:module");
  const cp = (await import("node:child_process")).default;
  const root = new URL("../", pathToFileURL(process.argv[1]));
  const { keccak256 } = await import(hashModule);
  const evidence = JSON.parse(readFileSync(new URL("cases/c/1.json", root)));
  const topics = Object.keys(JSON.parse(readFileSync(new URL("scripts/topics.json", root))));
  const word = (n) => n.toString(16).padStart(64, "0");
  cp.execFileSync = (command, args) => {
    assert.equal(command, "cast");
    if (args[0] === "keccak") return keccak256(Buffer.from(args[1].slice(2), "hex"));
    if (args[2].startsWith("cfg()")) return [...Array(11).fill("0"), evidence.engine.input.limits.perCaseCapWei].join("\n");
    assert.match(args[2], /^cases\(/);
    return "0\n1\n0\n0\n0\n0\n0\n0\n0";
  };
  syncBuiltinESMExports();
  globalThis.fetch = async (url, { body }) => {
    const request = JSON.parse(body);
    const { hostname } = new URL(url);
    if (hostname === "origin.invalid") {
      const result = request.method === "eth_blockNumber" ? "0xffffff"
        : request.params[0].address.toLowerCase() === evidence.case.board.toLowerCase()
          ? [{ topics: [topics[0], "0x" + word(1), "0x" + evidence.case.patient.slice(2).padStart(64, "0")],
              data: "0x" + word(1) + word(0) + word(1), transactionHash: evidence.case.openedTx }]
          : [{ transactionHash: evidence.mcp.calls[2].arguments.txHash }];
      return Response.json({ result });
    }
    if (hostname === "mcp.invalid") {
      const call = evidence.mcp.calls.find((c) => c.tool === request.params.name);
      return Response.json({ result: { structuredContent: call.result } });
    }
    assert.equal(hostname, "model.invalid");
    assert.ok(request.response_format.json_schema.schema.required.includes("humanNote"));
    assert.equal(JSON.parse(request.messages[1].content).mcp[2].originLogs.items.length, 1);
    if (mode === "unavailable") return new Response("unavailable", { status: 503 });
    const proposal = { ...evidence.verdict.proposed, humanNote: mode === "malformed" ? "One sentence." : note };
    if (mode === "rejected") Object.assign(proposal, { action: "TOP_UP", amountWei: "1" });
    return Response.json({ choices: [{ message: { content: JSON.stringify(proposal) } }] });
  };
}

function runAgent(t, mode, allowRules = "1") {
  const casesDir = mkdtempSync(join(tmpdir(), "oncall-test-"));
  t.after(() => rmSync(casesDir, { recursive: true, force: true }));
  const args = JSON.stringify([mode, note, hashModule]);
  const preload = asModule(`await (${installMocks.toString()})(...${args});`);
  const result = spawnSync(process.execPath, ["--import", preload, fileURLToPath(agent)], {
    encoding: "utf8", timeout: 5000,
    env: { PATH: process.env.PATH, AGENT_ENV_FILE: "", DRY_RUN: "1", ONCE: "1", ALLOW_RULES: allowRules,
      CASES_DIR: casesDir, DEPLOYMENTS_DIR: fileURLToPath(deployments), ORIGIN_RPC: "http://origin.invalid",
      MCP_URL: "http://mcp.invalid", LLM_URL: "http://model.invalid", LLM_MODEL: "test-model" },
  });
  assert.ifError(result.error);
  assert.equal(result.status, allowRules === "1" ? 0 : 3, result.stdout + result.stderr);
  const bytes = readFileSync(join(casesDir, allowRules === "1" ? "1.json" : "1.undiagnosed.json"));
  if (allowRules === "1") assert.ok(result.stdout.includes(`evidence ${keccak256(bytes)}`));
  return JSON.parse(bytes);
}

test("agent includes the model's operator note in the hashed evidence bytes", (t) => {
  const ev = runAgent(t, "valid");
  assert.equal(ev.engine.kind, "llm");
  assert.equal(ev.humanNoteSource, "model");
  assert.equal(ev.humanNote, note);
  assert.equal(ev.verdict.final.action, "PAGE_HUMAN");
});

test("failed and malformed model replies use the rule diagnosis when enabled", (t) => {
  for (const mode of ["unavailable", "malformed"]) {
    const ev = runAgent(t, mode);
    assert.equal(ev.engine.kind, "rules");
    assert.equal(ev.engine.modelAttempts[0].ok, false);
    assert.equal(ev.humanNoteSource, "rules");
    assert.match(readHumanNote(ev.humanNote), /Compare the emitter and topic filters/);
    assert.deepEqual([ev.verdict.final.action, ev.verdict.final.amountWei], ["PAGE_HUMAN", "0"]);
  }
});

test("model failure without opt-in leaves the case undiagnosed", (t) => {
  const ev = runAgent(t, "unavailable", "0");
  assert.equal(ev.engine.kind, "none");
  assert.equal(ev.verdict, null);
});

test("a rejected proposal is preserved as evidence and its advice is replaced", (t) => {
  const ev = runAgent(t, "rejected");
  assert.equal(ev.verdict.proposed.humanNote, note);
  assert.equal(ev.humanNoteSource, "guard");
  assert.match(readHumanNote(ev.humanNote), /did not pass the safety checks/);
  assert.deepEqual([ev.verdict.final.action, ev.verdict.final.amountWei], ["PAGE_HUMAN", "0"]);
});
