// Copies the data the dashboard reads into docs/data (GitHub Pages serves only docs/), byte for byte,
// and writes docs/data/manifest.json. Run after scripts/collect.mjs or after a new case file appears.
//   node scripts/build-docs.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const out = path.join(root, "docs/data");
fs.rmSync(out, { recursive: true, force: true });
const copy = (from, to) => fs.copyFileSync(path.join(root, from), path.join(out, to));
const manifest = { builtAt: new Date().toISOString(), deployments: [], cases: [] };
for (const { scenario, subdir, featuredCase } of [
  { scenario: "a", subdir: "", featuredCase: 2 },
  { scenario: "c", subdir: "c", featuredCase: 1 },
  { scenario: "c-note", subdir: "c-note", featuredCase: 1 },
]) {
  const casesDir = path.posix.join("cases", subdir);
  const deploymentDir = path.posix.join("contracts/deployments", subdir);
  fs.mkdirSync(path.join(out, subdir), { recursive: true });
  fs.mkdirSync(path.join(out, casesDir), { recursive: true });
  for (const f of ["origin.json", "reactive.json", "txlog.json"]) {
    copy(path.posix.join(deploymentDir, f), path.posix.join(subdir, f));
  }
  const files = fs.readdirSync(path.join(root, casesDir)).filter((f) => /^\d+(\.receipt)?\.json$/.test(f) || /\.log$/.test(f));
  for (const f of files) copy(path.posix.join(casesDir, f), path.posix.join(casesDir, f));
  const ids = files.filter((f) => /^\d+\.json$/.test(f)).map((f) => Number(f.split(".")[0])).sort((a, b) => a - b);
  manifest.deployments.push({ scenario, dataDir: subdir, featuredCase });
  manifest.cases.push(...ids.map((id) => {
    const agentLog = scenario === "c" && id === featuredCase ? "agent_caseC.log" : `agent_case${id}.log`;
    return {
      scenario,
      id,
      evidence: `${casesDir}/${id}.json`,
      receipt: files.includes(`${id}.receipt.json`) ? `${casesDir}/${id}.receipt.json` : null,
      agentLog: files.includes(agentLog) ? `${casesDir}/${agentLog}` : null,
    };
  }));
}
fs.writeFileSync(path.join(out, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log("docs/data:", manifest.deployments.length, "deployments,", manifest.cases.length, "cases");
