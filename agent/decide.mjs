// Pure decision helpers of the OnCall agent: no network, no environment, no files. Tested by decide.test.mjs.

export const ACTIONS = { TOP_UP: 1, PAGE_HUMAN: 3 };
export const HUMAN_NOTE_MAX = 240;
const sentences = new Intl.Segmenter("en", { granularity: "sentence" });

export function readHumanNote(value) {
  if (typeof value !== "string" || /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}<>*`]/u.test(value)) {
    throw new Error("humanNote must be plain text on one line");
  }
  const note = value.trim();
  const parts = Array.from(sentences.segment(note), ({ segment }) => segment.trim());
  if (note.length > HUMAN_NOTE_MAX || parts.length < 2 || parts.length > 3 || parts.some((s) => !/[.!?]$/.test(s))) {
    throw new Error(`humanNote must have two or three sentences within ${HUMAN_NOTE_MAX} characters`);
  }
  return note;
}

// Use the final treatment so the operator never sees advice from a rejected proposal.
export function ruleHumanNote(final) {
  if (final.guard !== "ok") {
    return "The proposed treatment did not pass the safety checks. Review the diagnostic evidence and the guard result before intervening.";
  }
  if (final.action === "TOP_UP") {
    return "The diagnostics found a payment problem. Check that the refill clears the debt or restores reserves, then send a fresh event to confirm recovery.";
  }
  if (/MISMATCH/.test(final.code)) {
    return "The subscription does not match the origin event. Compare the emitter and topic filters with the event, then correct the subscription and send a fresh event.";
  }
  if (/INACTIVE|NO_SUBSCRIPTION|NO_FILTER/.test(final.code)) {
    return "The diagnostics found a subscription problem. Check which filters are active and restore the expected subscription before retrying.";
  }
  if (/REVERT/.test(final.code)) {
    return "The diagnostics reported a revert. Inspect the failing call and its revert reason before retrying the event.";
  }
  return "The diagnostics did not establish a fix that can be applied automatically. Review the subscription and callback evidence before intervening.";
}

/// Verdict codes that literally appear in the MCP answers. The model may only use one of these as its diagnosis,
/// so it cannot invent a cause that the diagnostic tools did not report.
export function mcpCodes(calls) {
  const s = new Set();
  for (const c of calls) {
    if (!c.ok) continue;
    if (c.result.verdict) s.add(c.result.verdict);
    for (const f of c.result.findings || []) if (f.verdict) s.add(f.verdict);
  }
  return [...s];
}


/// True when the MCP output itself shows a payment problem. Money is only ever spent if this holds.
export function fundingSeen(f) {
  const health = f.mcp.find((m) => m.tool === "get_rc_health" && !m.error);
  if (!health) return false;
  const debt = BigInt(health.account?.debt || "0") + BigInt(health.account?.legacyDebt || "0");
  const re = /^(?!FUNDED$).*(DEBT|RESERVE|FUND|BLACKLIST)/;
  return debt > 0n || re.test(health.verdict || "") || (health.findings || []).some((x) => x.stage === "funding" && re.test(x.verdict || ""));
}

/// Fixed rule table. It does not decide when a model answers: it is the stand-in when the model fails (only with
/// ALLOW_RULES=1, always labelled engine.kind = "rules") and its answer is stored next to the model's for comparison.
export function rules(f) {
  const health = f.mcp.find((m) => m.tool === "get_rc_health" && !m.error);
  const debt = BigInt(health.account?.debt || "0") + BigInt(health.account?.legacyDebt || "0");
  const funding = (health.findings || []).find((x) => x.stage === "funding" && /^(?!FUNDED$).*(DEBT|RESERVE|FUND|BLACKLIST)/.test(x.verdict || ""));
  // A verdict that names debt itself (SUBSCRIPTION_INACTIVE_DEBT: filters paused until the debt is paid) is a symptom of
  // the funding problem, not a second cause. Any other mismatch / inactive / revert finding means money will not help,
  // even if the patient is also short of funds.
  const other = f.mcp.flatMap((m) => [{ verdict: m.verdict }, ...(m.findings || [])])
    .find((x) => /MISMATCH|INACTIVE|NO_SUBSCRIPTION|NO_FILTER|REVERT|NOT_A_CONTRACT/.test(x.verdict || "") && !/DEBT/.test(x.verdict || ""));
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
export function guard(v, codes, capWei, funding) {
  const bad = (why) => ({ code: codes[0] || "UNDIAGNOSED", action: "PAGE_HUMAN", amountWei: "0", guard: why });
  if (typeof v?.action !== "string" || !Object.hasOwn(ACTIONS, v.action)) return bad("unknown action");
  if (!codes.includes(v.code)) return bad("code not present in MCP output");
  if (Buffer.byteLength(v.code) > 31) return bad("code longer than 31 bytes");
  let amt;
  try { amt = BigInt(v.amountWei); } catch { return bad("amount is not an integer"); }
  if (v.action === "PAGE_HUMAN" && amt !== 0n) return bad("page-human with a non-zero amount");
  if (v.action === "TOP_UP" && (amt <= 0n || amt > capWei)) return bad("top-up outside (0, per-case cap]");
  if (v.action === "TOP_UP" && !funding) return bad("top-up without a funding finding in the MCP output");
  return { code: v.code, action: v.action, amountWei: amt.toString(), guard: "ok" };
}
