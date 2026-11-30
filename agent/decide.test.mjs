// Run: node --test agent/     (no dependencies; uses the evidence file of testnet case 2 as a fixture)
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { mcpCodes, fundingSeen, rules, guard } from "./decide.mjs";

const case2 = JSON.parse(fs.readFileSync(new URL("../cases/2.json", import.meta.url), "utf8"));
const debtInput = case2.engine.input; // what the model saw on testnet: a patient blocked by debt
const CAP = BigInt(debtInput.limits.perCaseCapWei);
const clone = (x) => JSON.parse(JSON.stringify(x));
// Shape of the real MCP answers for a subscription that does not match the origin event (read 2026-11-29).
const mismatchInput = {
  limits: debtInput.limits,
  mcp: [
    { tool: "get_rc_health", verdict: "HEALTHY", findings: [], account: { debt: "0", reserves: "100000000000000000", legacyDebt: "0" } },
    { tool: "list_subscriptions", verdict: "OK_SUBSCRIBED", findings: [] },
    { tool: "trace_origin_event", verdict: "FILTER_MISMATCH", findings: [
      { stage: "sequencing", verdict: "SEQUENCED_CARRIED" }, { stage: "filter", verdict: "FILTER_MISMATCH" }] },
  ],
};

test("rule table: the testnet debt case (case 2) is topped up, not paged", () => {
  assert.equal(case2.verdict.ruleTableWouldSay.action, "PAGE_HUMAN"); // what the table said before the fix, kept on record
  const r = rules(debtInput);
  assert.equal(r.action, "TOP_UP");
  assert.equal(r.code, "IN_DEBT_BLOCKED");
  assert.ok(BigInt(r.amountWei) > 0n && BigInt(r.amountWei) <= CAP);
  assert.equal(guard(r, case2.verdict.allowedCodes, CAP, fundingSeen(debtInput)).guard, "ok");
});

test("rule table: the top-up never exceeds the per-case cap, however large the debt", () => {
  const f = clone(debtInput);
  f.mcp.find((m) => m.tool === "get_rc_health").account.debt = (CAP * 10n).toString();
  assert.equal(rules(f).amountWei, CAP.toString());
});

test("rule table: a filter mismatch pages a human and spends nothing", () => {
  const r = rules(mismatchInput);
  assert.deepEqual([r.action, r.amountWei, r.code], ["PAGE_HUMAN", "0", "FILTER_MISMATCH"]);
  assert.equal(fundingSeen(mismatchInput), false);
});

test("rule table: debt AND a filter mismatch still pages a human (money would not fix the filter)", () => {
  const f = clone(debtInput);
  f.mcp.push(mismatchInput.mcp[2]);
  assert.equal(rules(f).action, "PAGE_HUMAN");
});

test("rule table: nothing found means page a human", () => {
  const f = clone(mismatchInput);
  f.mcp.pop();
  assert.equal(rules(f).action, "PAGE_HUMAN");
});

test("FUNDED: the live scenario C finding blocks a top-up and the fallback also pages", () => {
  const caseC = JSON.parse(fs.readFileSync(new URL("../cases/c/1.json", import.meta.url), "utf8"));
  const input = caseC.engine.input;
  const health = input.mcp.find((m) => m.tool === "get_rc_health");
  assert.ok(health.findings.some((f) => f.stage === "funding" && f.verdict === "FUNDED"));
  assert.equal(fundingSeen(input), false);
  const request = { code: "FUNDED", action: "TOP_UP", amountWei: "50000000000000000" };
  const v = guard(request, caseC.verdict.allowedCodes, CAP, fundingSeen(input));
  assert.deepEqual([v.action, v.amountWei, v.guard], ["PAGE_HUMAN", "0", "top-up without a funding finding in the MCP output"]);

  // Isolate the funding finding so a filter mismatch cannot mask a fallback regression.
  const fallback = rules({ ...input, mcp: [health] });
  assert.deepEqual([fallback.action, fallback.amountWei], ["PAGE_HUMAN", "0"]);
});

test("UNDERFUNDED: a funding finding still allows a capped top-up", () => {
  const input = clone(mismatchInput);
  input.mcp.pop();
  input.mcp[0].findings = [{ stage: "funding", verdict: "UNDERFUNDED" }];
  assert.equal(fundingSeen(input), true);
  const r = rules(input);
  assert.deepEqual([r.action, r.code], ["TOP_UP", "UNDERFUNDED"]);
  assert.ok(BigInt(r.amountWei) > 0n && BigInt(r.amountWei) <= CAP);
  const codes = mcpCodes(input.mcp.map((result) => ({ ok: true, result })));
  assert.equal(guard(r, codes, CAP, fundingSeen(input)).guard, "ok");
});

test("guard: a top-up is refused when the MCP output shows no payment problem", () => {
  const codes = mcpCodes(mismatchInput.mcp.map((m) => ({ ok: true, result: m })));
  const v = guard({ code: "FILTER_MISMATCH", action: "TOP_UP", amountWei: "50000000000000000" }, codes, CAP, fundingSeen(mismatchInput));
  assert.deepEqual([v.action, v.amountWei], ["PAGE_HUMAN", "0"]);
  assert.notEqual(v.guard, "ok");
});

test("guard: invented code, amount over the cap and page-with-money all become page-human 0", () => {
  const codes = case2.verdict.allowedCodes;
  for (const p of [
    { code: "MADE_UP", action: "TOP_UP", amountWei: "1" },
    { code: codes[0], action: "TOP_UP", amountWei: (CAP + 1n).toString() },
    { code: codes[0], action: "PAGE_HUMAN", amountWei: "1" },
    { code: codes[0], action: "DRAIN", amountWei: "1" },
  ]) {
    const v = guard(p, codes, CAP, true);
    assert.deepEqual([v.action, v.amountWei], ["PAGE_HUMAN", "0"]);
  }
});
