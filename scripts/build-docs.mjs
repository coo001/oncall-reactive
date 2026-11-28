// Copies the data the dashboard reads into docs/data (GitHub Pages serves only docs/), byte for byte,
// and writes docs/data/manifest.json. Run after scripts/collect.mjs or after a new case file appears.
//   node scripts/build-docs.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const out = path.join(root, "docs/data");
fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(path.join(out, "cases"), { recursive: true });
const copy = (from, to) => fs.copyFileSync(path.join(root, from), path.join(out, to));
for (const f of ["origin.json", "reactive.json", "txlog.json"]) copy("contracts/deployments/" + f, f);
const files = fs.readdirSync(path.join(root, "cases")).filter((f) => /^\d+(\.receipt)?\.json$/.test(f) || /\.log$/.test(f));
for (const f of files) copy("cases/" + f, "cases/" + f);
const ids = files.filter((f) => /^\d+\.json$/.test(f)).map((f) => Number(f.split(".")[0])).sort((a, b) => a - b);
const manifest = {
  builtAt: new Date().toISOString(),
  cases: ids.map((id) => ({
    id,
    evidence: `cases/${id}.json`,
    receipt: files.includes(`${id}.receipt.json`) ? `cases/${id}.receipt.json` : null,
    agentLog: files.includes(`agent_case${id}.log`) ? `cases/agent_case${id}.log` : null,
  })),
};
fs.writeFileSync(path.join(out, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log("docs/data:", ids.length, "cases,", files.length, "case files");
