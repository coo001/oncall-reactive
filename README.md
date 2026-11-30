# OnCall: an on-call doctor for stalled reactive contracts

Reactive contracts stop silently: when one runs into debt, or subscribes to the wrong topic, nothing reverts and
nobody is told. OnCall is a watchdog **reactive contract** that notices the silence, an **agent** that asks the
[Reactive MCP](https://mcp.rnk.dev/mcp) diagnostic tools what is wrong and has a **model** choose a treatment, and
the same reactive contract enforcing that treatment inside hard limits. If money fixes it, the watchdog refills the
patient. If money cannot fix it, it spends nothing and pages a human.

Track: Reactive Meets AI. Network: Reactive Lasna (5318007) with Ethereum Sepolia (11155111) as origin and destination.

<!-- LINKS: add the dashboard (GitHub Pages) and demo video URLs here when they are published -->
Dashboard: https://coo001.github.io/oncall-reactive/ (source [`docs/`](docs/index.html)) (static, reads the case files in this repository and checks them against Sepolia from your browser).

## For judges · Two model decisions on testnet

| Run | Reactive MCP diagnosis | Model prescription | Recorded outcome |
|---|---|---|---|
| [Scenario A · Case 2](#scenario-a--case-2-2026-11-28) | `IN_DEBT_BLOCKED` | `TOP_UP`, 0.05 lREACT | `TOPPED_UP`, recovered in 70 s |
| [Scenario C · Case 1](#scenario-c--case-1-2026-11-30) | `FILTER_MISMATCH` | `PAGE_HUMAN`, 0 lREACT | `PAGED_NO_SPEND`, human needed, 0 lREACT spent on treatment |

### Scenario C · Case 1 (2026-11-30)

This deployment has its own CaseBoard and five contracts. The patient was subscribed to the wrong Ping topic.
Reactive MCP returned `HEALTHY` with a `FUNDED` finding, `OK_SUBSCRIBED`, and `FILTER_MISMATCH` (proven).
One call to `gemini-3.5-flash-lite` chose `PAGE_HUMAN` and amount 0. The guard accepted it, the Lasna
watchdog emitted `PAGED_NO_SPEND`, and Sepolia recorded status 3 (human needed) and `spent = 0`.

<!-- C-ADDR:START -->
| Contract | Address |
|---|---|
| WatchdogRC (reactive, Lasna) | [`0xEF51cfCA2f894cf31f3FEaE2298E7623622dDD38`](https://lasna.reactscan.net/address/0xEF51cfCA2f894cf31f3FEaE2298E7623622dDD38) |
| PatientRC (reactive, Lasna, the contract being watched) | [`0x8070Bf610852e3ecC9d3EFc94B04595EFE262D6F`](https://lasna.reactscan.net/address/0x8070Bf610852e3ecC9d3EFc94B04595EFE262D6F) |
| CaseBoard (callback target, Sepolia) | [`0x3b2Bd10c06884897FCfaE60431bd0e4adD74fA7b`](https://sepolia.etherscan.io/address/0x3b2Bd10c06884897FCfaE60431bd0e4adD74fA7b) |
| DemoOrigin (emits Ping, Sepolia) | [`0x4dd2D3f587832E01907b61CB0Af1aCebf25129Df`](https://sepolia.etherscan.io/address/0x4dd2D3f587832E01907b61CB0Af1aCebf25129Df) |
| DemoDest (receives the Pong callback, Sepolia) | [`0xdE355C0717F5402e54869D1e5D4b82EAAaDa9A66`](https://sepolia.etherscan.io/address/0xdE355C0717F5402e54869D1e5D4b82EAAaDa9A66) |
<!-- C-ADDR:END -->

<!-- C-STEPS:START -->
| Step | What happened | Time (UTC) | Chain | Transaction |
|---|---|---|---|---|
| 1 origin event | Ping n=1 on DemoOrigin. The patient's topic filter misses the event | 11:13:12 | Ethereum Sepolia | [`0xe47d1060945ae79a4cf09790c4ee3c03e1438e9d09bfa58c9e38977c40298af4`](https://sepolia.etherscan.io/tx/0xe47d1060945ae79a4cf09790c4ee3c03e1438e9d09bfa58c9e38977c40298af4) |
| 2 reactive tx | WatchdogRC Cron100 tick: a Ping unanswered for 180 s, opens case 1 and requests a callback | 11:17:52 | Reactive Lasna | [`0xc2b4699a12fb1d4aeb1a266b17b4068365ee0cb317861108f6a3057b7eb6ade9`](https://lasna.reactscan.net/tx/0xc2b4699a12fb1d4aeb1a266b17b4068365ee0cb317861108f6a3057b7eb6ade9) |
| 3 callback | CaseBoard.openCase lands on Sepolia (CaseOpened) | 11:18:12 | Ethereum Sepolia | [`0x5001e4c5a76d10e6cc775984ede82be85baf8b38a9b9001e6832736cd5832676`](https://sepolia.etherscan.io/tx/0x5001e4c5a76d10e6cc775984ede82be85baf8b38a9b9001e6832736cd5832676) |
| 4 prescription | The agent posts the prescription the model chose: CaseBoard.submitRx (FILTER_MISMATCH, PAGE_HUMAN, 0 lREACT) | 11:19:12 | Ethereum Sepolia | [`0xd357c29cab14c809489b55641a75617be3071e3623b7c849727a479a8d3d3261`](https://sepolia.etherscan.io/tx/0xd357c29cab14c809489b55641a75617be3071e3623b7c849727a479a8d3d3261) |
| 5 reactive tx | WatchdogRC verifies the prescription and emits PAGED_NO_SPEND, spent 0 | 11:19:12 | Reactive Lasna | [`0xeb0cae85d224aa4ed103d34d5ee081165e1a58c6cdaadf589eeda13a3d0748b9`](https://lasna.reactscan.net/tx/0xeb0cae85d224aa4ed103d34d5ee081165e1a58c6cdaadf589eeda13a3d0748b9) |
| 6 callback | CaseBoard.recordOutcome (status 3 human needed, spent 0) | 11:19:36 | Ethereum Sepolia | [`0x411fed8daa8dc5c981b096cf53aa9e6a9b81f5a144d2a48ef1beb131ae3d980a`](https://sepolia.etherscan.io/tx/0x411fed8daa8dc5c981b096cf53aa9e6a9b81f5a144d2a48ef1beb131ae3d980a) |
| 7 operator cleanup | WatchdogRC.setCron(false) | 11:20:07 | Reactive Lasna | [`0x4a56ffa22551e397daa98a2c9052ed37ac1126bbbaee52494e34e09d272ee6d2`](https://lasna.reactscan.net/tx/0x4a56ffa22551e397daa98a2c9052ed37ac1126bbbaee52494e34e09d272ee6d2) |
<!-- C-STEPS:END -->

Block timestamps put the unanswered Ping 280 s before the Lasna case opened, with another 20 s to the Sepolia
`CaseOpened` callback. The prescription followed 60 s later. Its Lasna reaction shared the same UTC second,
and the Sepolia `Outcome` followed 24 s later.

Before the Ping, the operator [funded the patient with 0.2 lREACT](https://lasna.reactscan.net/tx/0x57132f1d26eab667e02c1e5f089c52e31168c15cfeb2a789a25afc376432b1ae)
as setup. The watchdog's balance fell from 0.4174101 to 0.4009199 lREACT around the prescription, about
0.0165 lREACT in reaction fees. The automated treatment transferred 0 lREACT to the patient.

[Chain event log](contracts/deployments/c/txlog.md) · [Evidence](cases/c/1.json) · [Agent log](cases/c/agent_caseC.log).
The evidence file's keccak256 is `0xf6ed72fc034e47a2823343fc6922d9c32cd3645434c839f7734ee4c157d11d4b`,
which matches `cases(1).evidenceHash` on C's CaseBoard.

### Scenario A · Case 2 (2026-11-28)

In this case the treatment was chosen by `gemini-3.5-flash-lite` from live Reactive MCP output, signed by the agent,
and re-verified and executed by the reactive contract. Nobody typed the prescription.

<!-- ADDR:START -->
| Contract | Address |
|---|---|
| WatchdogRC (reactive, Lasna) | [`0xd2b11Da79959bd70F255f5194ceFeb2BD15373eF`](https://lasna.reactscan.net/address/0xd2b11Da79959bd70F255f5194ceFeb2BD15373eF) |
| PatientRC (reactive, Lasna, the contract being watched) | [`0x3452aD797be89f17111FE080244d1f86315d1921`](https://lasna.reactscan.net/address/0x3452aD797be89f17111FE080244d1f86315d1921) |
| CaseBoard (callback target, Sepolia) | [`0x1b0a09Fc53cE2b8Ae0839191B6435D72454E4eA5`](https://sepolia.etherscan.io/address/0x1b0a09Fc53cE2b8Ae0839191B6435D72454E4eA5) |
| DemoOrigin (emits Ping, Sepolia) | [`0xd2b11Da79959bd70F255f5194ceFeb2BD15373eF`](https://sepolia.etherscan.io/address/0xd2b11Da79959bd70F255f5194ceFeb2BD15373eF) |
| DemoDest (receives the Pong callback, Sepolia) | [`0x55252f174bfA17Bc3e66A80376B358bA88E1e07c`](https://sepolia.etherscan.io/address/0x55252f174bfA17Bc3e66A80376B358bA88E1e07c) |
<!-- ADDR:END -->

WatchdogRC and DemoOrigin share one address because the deployer had the same nonce on both chains. They are
different contracts on different chains.

<!-- STEPS:START -->
| Step | What happened | Time (UTC) | Chain | Transaction |
|---|---|---|---|---|
| 1 origin event | Ping n=8 on DemoOrigin. The patient is in debt, so nobody answers | 12:12:36 | Ethereum Sepolia | [`0x433029badeb8c8859be234220bade1646e31d8570b905f32da4de7403ca95ec8`](https://sepolia.etherscan.io/tx/0x433029badeb8c8859be234220bade1646e31d8570b905f32da4de7403ca95ec8) |
| 2 reactive tx | WatchdogRC Cron100 tick: a Ping unanswered for 180 s, opens case 2 and requests a callback | 12:16:02 | Reactive Lasna | [`0xc73385a6a8f33837ae7a5902da45b5248b14a7e5bcb8d3225f4534fb92ee0065`](https://lasna.reactscan.net/tx/0xc73385a6a8f33837ae7a5902da45b5248b14a7e5bcb8d3225f4534fb92ee0065) |
| 3 callback | CaseBoard.openCase lands on Sepolia (CaseOpened) | 12:16:12 | Ethereum Sepolia | [`0x1a930920280ab61a36615d748410b131327c80347aeb380a909c7e93b6cb2ea8`](https://sepolia.etherscan.io/tx/0x1a930920280ab61a36615d748410b131327c80347aeb380a909c7e93b6cb2ea8) |
| 4 prescription | The agent posts the prescription the model chose: CaseBoard.submitRx (IN_DEBT_BLOCKED, top up 0.05 lREACT) | 12:16:36 | Ethereum Sepolia | [`0x2ee57d8f368d167cf41caaa11ef5b9b7dc512b5789dd10cb624e280c7348ca31`](https://sepolia.etherscan.io/tx/0x2ee57d8f368d167cf41caaa11ef5b9b7dc512b5789dd10cb624e280c7348ca31) |
| 5 reactive tx | WatchdogRC checks signer, caps and cooldown, then pays the patient with SYSTEM.depositTo inside react() | 12:16:37 | Reactive Lasna | [`0x7fe4c8687d1fb24cbb81f1e9374e2a16e144ba51345971fe413fe6b77de33b6c`](https://lasna.reactscan.net/tx/0x7fe4c8687d1fb24cbb81f1e9374e2a16e144ba51345971fe413fe6b77de33b6c) |
| 6 callback | CaseBoard.recordOutcome (status 2 treated, spent 0.05) | 12:17:00 | Ethereum Sepolia | [`0x9bb12320e6190f8b1b3d8be0b3ce66d40872ec2ae05dac7c413f450d4c430c30`](https://sepolia.etherscan.io/tx/0x9bb12320e6190f8b1b3d8be0b3ce66d40872ec2ae05dac7c413f450d4c430c30) |
| 7 origin event | Ping n=9 after the refill | 12:17:00 | Ethereum Sepolia | [`0x31f3aa0e8d0a87eb0a6296fce2db56cfa7585823081bf56542ec7b6280e1b39f`](https://sepolia.etherscan.io/tx/0x31f3aa0e8d0a87eb0a6296fce2db56cfa7585823081bf56542ec7b6280e1b39f) |
| 8 callback | PatientRC answers again: DemoDest.pong (Pong n=9) | 12:17:12 | Ethereum Sepolia | [`0x4c3c2578421d7f62c1f1b97d0b59c10457e60c3e64a8a630cdfdddef60010fe9`](https://sepolia.etherscan.io/tx/0x4c3c2578421d7f62c1f1b97d0b59c10457e60c3e64a8a630cdfdddef60010fe9) |
| 9 callback | WatchdogRC saw the Pong and closed the case: CaseBoard.closeCase (recovery 70 s) | 12:17:36 | Ethereum Sepolia | [`0x82927f6787668ddc141f825c23a091630dd7c3995586be57a9f362df12981ff4`](https://sepolia.etherscan.io/tx/0x82927f6787668ddc141f825c23a091630dd7c3995586be57a9f362df12981ff4) |
<!-- STEPS:END -->

All 46 collected events of both runs in time order, generated from chain logs by `scripts/collect.mjs`:
[contracts/deployments/txlog.md](contracts/deployments/txlog.md). Case 2 is rows 34 to 45.

**What the model saw and what it answered** (from [cases/2.json](cases/2.json), agent log in
[cases/agent_case2.log](cases/agent_case2.log))

| Stage | Result |
|---|---|
| MCP `get_rc_health` | `IN_DEBT_BLOCKED` (proven): debt 0.0127029 REACT, reserves 0 |
| MCP `list_subscriptions` | `SUBSCRIPTION_INACTIVE_DEBT` (proven) |
| MCP `trace_origin_event` for the unanswered Ping | `SEQUENCED_NOT_REACTED` (cannot_prove) |
| Model, 1 call, 1,549 tokens in and 138 out | `TOP_UP`, code `IN_DEBT_BLOCKED`, 0.05 lREACT |
| Guard before signing | `ok`: code is in the MCP output, MCP shows a funding finding, amount is within the per-case cap |
| WatchdogRC on Lasna | `TOPPED_UP`, spent 0.05 lREACT, patient debt back to 0 |
| Evidence hash on CaseBoard | `0x1ed1b99f…a84d` = keccak256 of `cases/2.json` |

**Honest notes about this run**

- The fixed rule table (the fallback that only decides when the model does not answer) was run on the same input
  for comparison and would have paged a human: its pattern for "not a funding problem" matches the word `INACTIVE`
  in `SUBSCRIPTION_INACTIVE_DEBT`. The model read the debt as the cause, and the refill did bring the patient back.
  The file records this as `verdict.ruleTableWouldSay` with `sameAction: false`. It is one case, not a benchmark.
  That was a bug in the fallback and it is fixed after this run (`agent/decide.mjs`: a verdict that names debt
  itself is a symptom of the funding problem, any other mismatch still pages a human). `agent/decide.test.mjs`
  replays this case's input and now gets TOP_UP. The evidence file is left as it was, because its hash is on-chain.
- Step 7, the Ping that proves recovery, was sent by the operator right after the refill. Without a new Ping within
  180 s the watchdog hands the treated case to a human (`ESCALATE_STILL_DOWN`); that happened in case 1.
- The Ping that went unanswered (step 1) was never answered later. A reactive contract in debt does not replay
  the events it missed.
- Case 1 on the scenario A deployment (rows 8 to 22 of the log) was a wiring test with a
  prescription typed by a person, and [cases/1.json](cases/1.json) says so.

### Measured timings (case 2, Ethereum Sepolia with 12 s blocks)

| What | Measured |
|---|---|
| Unanswered Ping to case opened on Lasna | 206 s = 180 s stall timeout + wait for the next Cron100 tick (280 s in case 1) |
| Case opened on Lasna to CaseOpened callback on Sepolia | 10 s |
| CaseOpened on Sepolia to the agent's prescription on Sepolia | 24 s: about 4 s to notice, 12.6 s for three MCP calls, 1.4 s for the model, the rest signing and inclusion |
| Prescription on Sepolia to refill executed on Lasna | 1 s of block time |
| Refill on Lasna to Outcome callback on Sepolia | 23 s |
| Whole case, opened to recovered (as recorded on-chain) | 70 s (344 s in case 1, where a person typed the prescription) |
| Ping on Sepolia to Pong callback on Sepolia, healthy patient | 12 s in 5 of 7 rounds over both runs, 24 s and 48 s in the other two |
| WatchdogRC spent while the cron was on (8 min) | about 0.28 lREACT including the 0.05 refill, from balance readings before and after |

## How it works

```
Sepolia                          Reactive Lasna                         off-chain
DemoOrigin --Ping--------------> PatientRC --callback--> DemoDest (Pong)
     |                           WatchdogRC counts Ping / Pong
     |                           Cron100 tick: unanswered for 180 s
CaseBoard <--openCase callback-- WatchdogRC
     |--CaseOpened------------------------------------------------------> agent
     |                                                                    Reactive MCP: get_rc_health,
     |                                                                    list_subscriptions, trace_origin_event
     |                                                                    evidence file -> model -> signature
CaseBoard <--submitRx(signed prescription, evidence hash)----------------- agent
     |--Prescription-----------> WatchdogRC: signer, case id, deadline,
                                 per-case cap, daily cap, cooldown, own reserve
                                 TOP_UP: SYSTEM.depositTo(patient) inside react()
                                 PAGE_HUMAN: spends nothing
CaseBoard <--recordOutcome------ WatchdogRC
CaseBoard <--closeCase---------- WatchdogRC (next Pong seen)
```

### Who decides what

```
Reactive MCP, 3 read-only tools      get_rc_health, list_subscriptions, trace_origin_event
        |  raw answers, written to the evidence file
        v
model (JSON schema answer)           code: one of the verdict codes that appear in the MCP answers (enum)
        |                            action: TOP_UP or PAGE_HUMAN, amountWei, evidenceSummary
        v
guard in agent/agent.mjs             action allowed? code present in the MCP output? amount > 0 and <= per-case cap?
        |                            top-up only if MCP reported a funding problem. Otherwise: PAGE_HUMAN, amount 0
        v
signature over (board chain, board, case id, patient, code, action, amount, evidence hash, deadline)
        |  CaseBoard.submitRx on Sepolia emits Prescription
        v
WatchdogRC.react() on Lasna          recovers the signer again, then checks case id, deadline, action,
                                     per-case cap, daily cap, cooldown and its own minimum reserve.
                                     Only then SYSTEM.depositTo(patient). Every refusal is a Verdict event.
```

- The reactive contract does the work: it detects the stall, keeps the case state, verifies the prescription and
  moves the money. The agent only signs a request. It holds no funds and cannot exceed 0.1 lREACT per case,
  0.3 lREACT per day, one paid treatment per 600 s, and never the last 0.2 lREACT the watchdog needs for itself.
- The model cannot invent a diagnosis: its answer schema only lists codes that appear in the MCP answers for this
  case, and the guard checks again. Anything else becomes "page a human, spend 0" before signing.
- No MCP answer means no prescription. There is no RPC-only fallback. After 3600 s without a diagnosis the watchdog
  pages a human by itself (`ESCALATE_NO_DIAGNOSIS`).
- If both models fail and `ALLOW_RULES=1` is set, a fixed rule table decides and the evidence file says
  `engine.kind = "rules"`. Without that flag nothing is signed.
- The agent's key can ask, not take. A stolen diagnoser key can spend at most the caps above, only on the patient,
  only while a case is open.

## Checking the evidence yourself

Every prescription carries `evidenceHash`, the keccak256 of the evidence file. The file holds the MCP tool inputs
and outputs, the system prompt, the response schema, the model input and raw output, token usage, and the guard
result. To check case 2 without trusting this README:

```
cast keccak < cases/2.json
# 0x1ed1b99fbdb60c7a2fbad1ea63ccbf462949b452bbf341c2db18a87cf826a84d

cast call 0x1b0a09Fc53cE2b8Ae0839191B6435D72454E4eA5 \
  'cases(uint256)(address,uint8,uint64,uint64,uint64,uint256,uint256,bytes32,uint8,uint256,bytes32,bytes32)' 2 \
  --rpc-url https://ethereum-sepolia-rpc.publicnode.com
# line 2 is the status (4 = recovered), line 5 the recovery seconds, line 11 the evidence hash

jq '.mcp.calls[] | {tool, verdict: .result.verdict, confidence: .result.confidence}' cases/2.json
jq '.engine | {kind, model, promptSha256, attempts, usage, rawOutput}' cases/2.json
jq '.verdict' cases/2.json
```

The dashboard reads the selected case's board and compares the hash with its evidence file.

On the explorers, using the table above:

- Step 4 on Etherscan, Logs tab: the `Prescription` event of CaseBoard. The contracts are not verified on
  Etherscan, so the fields show as raw words: topic 1 is the case id (2), topic 2 the patient, then in the data
  `code` (the bytes of `IN_DEBT_BLOCKED`), `action` (1 = TOP_UP, 3 = PAGE_HUMAN), `amount` in wei,
  `evidenceHash` (`1ed1b99f…a84d`, the file hash) and `deadline`.
- Step 5 on Reactscan: a `trigger(contract_, log_)` transaction to the system contract `0x8888…8888`, where
  `contract_` is WatchdogRC and `log_` is that Sepolia Prescription log. This is the reactive contract's `react()`
  running. Its `Verdict` log carries status 2 and the reason `TOPPED_UP`.
- Steps 3, 6 and 9 on Etherscan are callbacks delivered by the Sepolia callback proxy
  `0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4` (`CaseOpened`, `Outcome`, `CaseClosed`).
- Status values: 1 open, 2 treated, 3 human needed, 4 recovered. Refusal and escalation reasons are listed in
  `contracts/src/OnCallTypes.sol`.

## Run it

Requirements: Foundry, Node 20 or newer. No npm install. Clone with `--recurse-submodules` (forge-std and
reactive-lib-omni are submodules under `contracts/lib`).

```
cd contracts && forge test                                  # 21 tests, mock system contract
DEPLOYER=<any address> scripts/rehearse-fork.sh             # deploy + scenario A on local forks, sends nothing
node --test agent/decide.test.mjs                           # 9 tests of the rule table and the guard (no network)
scripts/rehearse-agent.sh                                   # agent loop on local forks, one real model call
DEPLOYER=<any address> scripts/rehearse-c.sh                # scenario C (wrong topic) on local forks, one model call
node scripts/mcp-check.mjs <rc> [origin tx hash]            # read-only: what Reactive MCP says about a contract
node scripts/build-docs.mjs && (cd docs && python3 -m http.server 8791)   # dashboard at http://127.0.0.1:8791
```

The agent needs an OpenAI-compatible model endpoint. Copy `agent/.env.example` to `agent/.env`; the API key stays
in a separate file and only its path goes into `agent/.env`. The header of `agent/agent.mjs` lists every variable.

```
ORIGIN_RPC=<sepolia rpc> ONCE=1 \
SIGN_ARGS="--account <diagnoser keystore> --password-file <file>" \
SEND_ARGS="--account <sender keystore> --password-file <file>" \
node agent/agent.mjs
```

Deploying your own copy: `contracts/script/Deploy.s.sol` (DeployOrigin on Sepolia, DeployReactive on Lasna,
LinkBoard on Sepolia). Addresses are written to `contracts/deployments/`. After a run,
`ORIGIN_RPC=<sepolia rpc> node scripts/collect.mjs` rebuilds the event log from chain data and
`CASE=<id> node scripts/readme-tables.mjs` rewrites the scenario A tables. For C, set
`DEPLOYMENTS_DIR=contracts/deployments/c` when collecting, then use `SCENARIO=c node scripts/readme-tables.mjs`.

| Path | What it is |
|---|---|
| `contracts/src/WatchdogRC.sol` | the reactive contract: stall detection, case state, prescription checks, payment |
| `contracts/src/CaseBoard.sol` | callback target on Sepolia and the public record of cases |
| `contracts/src/PatientRC.sol`, `DemoOrigin.sol`, `DemoDest.sol` | the demo patient and its Ping/Pong loop |
| `contracts/src/OnCallTypes.sol` | status and reason codes, the prescription digest used on both chains |
| `agent/agent.mjs` | MCP calls, evidence file, model call, signing through `scripts/rx.sh` |
| `agent/decide.mjs`, `agent/decide.test.mjs` | the guard and the fallback rule table as pure functions, with tests |
| `cases/` | evidence files, receipts and the agent log of the testnet cases |
| `docs/` | the dashboard |

## What is verified and what is not

| Claim | How it was checked |
|---|---|
| Contracts behave as specified (caps, cooldown, replay, expiry, wrong signer, wrong chain) | `forge test`, 21 tests with a mock system contract |
| Full loop on real testnets, including depositTo from inside react() | Cases 1 and 2, 2026-11-28, hashes in the log |
| A model making the decision on a live case, executed by the reactive contract | A case 2 and C case 1, one model call per signed prescription |
| Evidence hash on the board equals the published file | `cast keccak` and `cases(2)` on A's board or `cases(1)` on C's board, also in the dashboard |
| Agent refuses to sign without MCP or without a model | `scripts/rehearse-agent.sh` on local forks (steps 2a, 2b) |
| Guard stops an invented code and an over-cap amount | same rehearsal (2c), with a canned reply, not a model |
| Rule table takes over only when the model endpoint is down, and is labelled | same rehearsal (2d) |
| Fallback rule table tops up on a funding finding and pages a human on a filter mismatch | `node --test agent/decide.test.mjs`, 9 tests, including both model-decided testnet inputs |
| Model picks PAGE_HUMAN for a wrong-topic patient and the watchdog spends 0 on treatment | Scenario C above, Lasna `PAGED_NO_SPEND` and Sepolia `Outcome` |
| On-chain refusals (bad signer, over cap, cooldown) on testnet | not done on testnet yet, covered by `forge test` only |

## Known issues and fixes

- The funding check in the decision guard, fallback and MCP checker used to flag `FUNDED` as a payment problem. It now excludes `FUNDED` and still detects `UNDERFUNDED`, with regression tests for both.

## Limits

- Two demo deployments cover three testnet cases and two failure modes, debt and a wrong topic.
- The model runs off-chain. The chain can prove who signed, what was signed and that the limits held; it cannot
  prove that the published evidence file is what the model really saw. The file is public and hashed into the
  signature so anyone can re-run the same input.
- In scenario A case 2, `trace_origin_event` answered `cannot_prove` for the unanswered Ping. The decision rested on
  the two proven debt findings. Scenario C returned a proven `FILTER_MISMATCH`.
- The watchdog pays for its own vigilance: about 0.016 lREACT per Cron100 tick on Lasna at the current base fee.
  The cron is switched off between demo runs.
- Testnets only. Nothing here has been run on Reactive mainnet.
