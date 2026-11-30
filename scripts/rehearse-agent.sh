#!/usr/bin/env bash
# Dry run of the agent loop on two LOCAL forks (anvil) of the already deployed contracts. Nothing is sent to a real
# network. What is real here: the deployed contract code and state (forked), the Reactive MCP answers (the public
# server, read-only; it looks at the LIVE patient, not at the fork), the agent, the evidence file, the signature
# check on both contracts and depositTo() from inside react(). What is played by this script: the relay (it calls
# react() as the system contract and the callbacks as the callback proxy), and the diagnoser key (an ephemeral key
# is patched into the forked contracts because the real keystore password is not available to a rehearsal).
#
#   scripts/rehearse-agent.sh            step 3 uses the model configured in agent/.env (one or two model calls)
#   RULES_ONLY=1 scripts/rehearse-agent.sh   no model call at all, step 3 decides with the rule table
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"
here="$(cd "$(dirname "$0")/.." && pwd)"; cd "$here/contracts"
SEPOLIA_RPC=${SEPOLIA_RPC:-https://ethereum-sepolia-rpc.publicnode.com}
LASNA_RPC=${LASNA_RPC:-https://lasna-rpc.rnk.dev/}
PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4
SYS=0x8888888888888888888888888888888888888888
CRON=0x0000000000000000000000000000000000fffFfF
CRON100=0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70
AS=http://127.0.0.1:18545; AL=http://127.0.0.1:18546
DEP="$here/contracts/deployments"; OUT="$here/contracts/rehearsal/agent"; rm -rf "$OUT"; mkdir -p "$OUT/cases"
j() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1]))[process.argv[2]])' "$DEP/$1" "$2"; }
O=$(j origin.json demoOrigin); DEST=$(j origin.json demoDest); B=$(j origin.json caseBoard); P=$(j reactive.json patientRC); W=$(j reactive.json watchdogRC)
REAL_DIAG=$(j origin.json diagnoser); D=$(cast call $B 'OWNER()(address)' --rpc-url $SEPOLIA_RPC)

anvil --fork-url "$SEPOLIA_RPC" --port 18545 --auto-impersonate --silent & PS=$!
anvil --fork-url "$LASNA_RPC" --port 18546 --auto-impersonate --silent & PL=$!
trap 'kill $PS $PL ${STUB:-} 2>/dev/null || true' EXIT
for i in $(seq 1 30); do cast chain-id --rpc-url $AS >/dev/null 2>&1 && cast chain-id --rpc-url $AL >/dev/null 2>&1 && break; sleep 1; done

# Ephemeral diagnoser for the forks only. The key stays in a shell variable and is never printed.
DK=$(cast wallet new --json | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d);console.log((j.data||j)[0].private_key)})')
EPH=$(cast wallet address --private-key "$DK")
lc() { echo "${1#0x}" | tr 'A-F' 'a-f'; }
code=$(cast code $B --rpc-url $AS); patched=${code//$(lc $REAL_DIAG)/$(lc $EPH)}
[ "$code" != "$patched" ] || { echo "diagnoser immutable not found in board code"; exit 1; }
cast rpc anvil_setCode $B "$patched" --rpc-url $AS >/dev/null
slot=""; for s in $(seq 0 15); do v=$(cast storage $W $s --rpc-url $AL); case "$v" in *$(lc $REAL_DIAG)) slot=$s;; esac; done
[ -n "$slot" ] || { echo "diagnoser slot not found in watchdog storage"; exit 1; }
cast rpc anvil_setStorageAt $W $(cast to-hex $slot) 0x000000000000000000000000$(lc $EPH) --rpc-url $AL >/dev/null
[ "$(cast call $B 'DIAGNOSER()(address)' --rpc-url $AS)" = "$EPH" ] || { echo "board patch failed"; exit 1; }
for a in $SYS $D; do cast rpc anvil_setBalance $a 0x56BC75E2D63100000 --rpc-url $AL >/dev/null; done
for a in $PROXY $D; do cast rpc anvil_setBalance $a 0x56BC75E2D63100000 --rpc-url $AS >/dev/null; done

send() { local rpc=$1 from=$2; shift 2; cast send "$@" --rpc-url $rpc --from $from --unlocked --json > /tmp/oncall_last.json
  node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));if(r.status!=="0x1"&&r.status!==1){console.error("reverted");process.exit(1)}'; }
lastlog() { node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));const l=r.logs[Number(process.argv[1])];const t=i=>l.topics[i]||"0x0";console.log(`(${process.argv[2]},${l.address},${t(0)},${t(1)},${t(2)},${t(3)},${l.data},${Number(l.blockNumber)},${l.topics.length},${l.blockHash},${l.transactionHash},${Number(l.logIndex)})`)' "$1" "$2"; }
REACT='react((uint256,address,uint256,uint256,uint256,uint256,bytes,uint256,uint256,uint256,uint256,uint256))'
cron() { echo "(5318007,$CRON,$CRON100,0x0,0x0,0x0,0x$(printf '%064x' 1),1,1,0x0,0x0,0)"; }
wd() { cast call $W "$1" --rpc-url $AL | awk '{print $1}'; }
CASES='cases(uint256)(address,uint8,uint64,uint64,uint64,uint256,uint256,bytes32,uint8,uint256,bytes32,bytes32)'

# 0) the refill the real run needs first: plain transfer to the watchdog (it must keep 0.2 after paying 0.05)
send $AL $D $W --value ${WATCHDOG_REFILL:-0.4ether}
echo "watchdog balance after refill: $(cast balance $W --rpc-url $AL -e)"
# 1) an unanswered Ping, then the timeout tick opens a case
send $AS $D $O 'ping()'; PING=$(lastlog 0 11155111)
send $AL $SYS $W "$REACT" "$PING"
cast rpc evm_increaseTime 200 --rpc-url $AL >/dev/null; cast rpc evm_mine --rpc-url $AL >/dev/null
send $AL $SYS $W "$REACT" "$(cron)"
ID=$(wd 'caseId()(uint256)'); [ "$(wd 'caseStatus()(uint8)')" = 1 ] || { echo "case did not open"; exit 1; }
send $AS $PROXY $B 'openCase(address,uint256,address,uint256,uint256)' $W $ID $P "$(wd 'pings()(uint256)')" "$(wd 'pongs()(uint256)')"
echo "case $ID opened on the forks"

AG="node $here/agent/agent.mjs"; COMMON="ORIGIN_RPC=$AS REACTIVE_RPC=$AL ONCE=1 POLL_MS=1000"
NOENV="AGENT_ENV_FILE="   # steps 2a-2d must not read agent/.env: no real model call, no real key sent to a stub
# 2a) MCP unreachable -> the agent must sign nothing
set +e; env $COMMON $NOENV CASES_DIR="$OUT/cases-nomcp" MCP_URL=http://127.0.0.1:9/mcp ALLOW_RULES=1 SIGN_ARGS=x SEND_ARGS=x $AG > "$OUT/agent-nomcp.log" 2>&1; rc=$?; set -e
[ $rc = 3 ] && [ "$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 9p)" = 0 ] && echo "2a ok: MCP down -> exit 3, nothing signed" || { echo "2a FAILED (rc $rc)"; exit 1; }
# 2b) no model and no ALLOW_RULES -> the agent must sign nothing
set +e; env $COMMON $NOENV CASES_DIR="$OUT/cases-nomodel" LLM_URL= LLM_MODEL= SIGN_ARGS=x SEND_ARGS=x $AG > "$OUT/agent-nomodel.log" 2>&1; rc=$?; set -e
[ $rc = 3 ] && echo "2b ok: no model -> exit 3, nothing signed" || { echo "2b FAILED (rc $rc)"; exit 1; }
# 2c) the model path against a canned local endpoint. This checks request/response handling and the guard ONLY;
#     the canned reply is not a model.
node -e '
const http=require("http");let n=0;const replies=[
 {code:"MADE_UP_CODE",action:"TOP_UP",amountWei:"50000000000000000",evidenceSummary:"Stub invents a code.",humanNote:"The patient appears to have stopped. Check the evidence before acting."},
 {code:"LOW_RESERVES",action:"TOP_UP",amountWei:"900000000000000000",evidenceSummary:"Stub asks for more than the cap.",humanNote:"The patient appears to be short of funds. Check for recovery after a fresh event."}];
http.createServer((q,s)=>{let b="";q.on("data",c=>b+=c).on("end",()=>{s.setHeader("content-type","application/json");s.end(JSON.stringify({model:"canned-stub-not-a-model",choices:[{message:{content:JSON.stringify(replies[n++%2])}}]}))})}).listen(18547,"127.0.0.1")' & STUB=$!
sleep 1
for k in 1 2; do env $COMMON $NOENV DRY_RUN=1 CASES_DIR="$OUT/cases-stub$k" LLM_URL=http://127.0.0.1:18547 LLM_MODEL=stub $AG > "$OUT/agent-stub$k.log" 2>&1
  node -e 'const e=JSON.parse(require("fs").readFileSync(process.argv[1]));const f=e.verdict.final;if(e.engine.kind!=="llm"||f.action!=="PAGE_HUMAN"||f.amountWei!=="0"||f.guard==="ok"){console.error("guard did not stop it",f);process.exit(1)}console.log("2c ok: canned reply "+process.argv[2]+" stopped by guard ("+f.guard+") -> PAGE_HUMAN 0")' "$OUT/cases-stub$k/$ID.json" $k; done
kill $STUB 2>/dev/null || true; STUB=
# 2d) model endpoint dead + ALLOW_RULES=1 -> rule table decides and the evidence file says so
env $COMMON $NOENV DRY_RUN=1 CASES_DIR="$OUT/cases-modeldown" LLM_URL=http://127.0.0.1:9 LLM_MODEL=dead ALLOW_RULES=1 $AG > "$OUT/agent-modeldown.log" 2>&1
node -e 'const e=JSON.parse(require("fs").readFileSync(process.argv[1]));if(e.engine.kind!=="rules"||e.engine.modelAttempts.length!==1||e.engine.modelAttempts[0].ok||e.humanNoteSource!=="rules"||!e.humanNote){console.error("fallback decision or human note missing");process.exit(1)}console.log("2d ok: model down -> rule table and operator note ("+e.verdict.final.action+")")' "$OUT/cases-modeldown/$ID.json"

# 3) the real path: MCP -> evidence -> decision -> signature -> submitRx
ENGINE_ENV="ALLOW_RULES=1"; [ "${RULES_ONLY:-}" = 1 ] && ENGINE_ENV="ALLOW_RULES=1 AGENT_ENV_FILE="
env $COMMON $ENGINE_ENV CASES_DIR="$OUT/cases" SIGN_ARGS="--private-key $DK" SEND_ARGS="--from $D --unlocked" $AG > "$OUT/agent.log" 2>&1 || { sed "s/$DK/<key>/g" "$OUT/agent.log" | tail -20; exit 1; }
sed "s/$DK/<key>/g" "$OUT/agent.log" | cut -c1-230
node -e 'const e=JSON.parse(require("fs").readFileSync(process.argv[1]));const g=e.engine,v=e.verdict;
if(process.argv[2]!=="1"&&g.kind!=="llm"){console.error("step 3 was NOT decided by the model:",JSON.stringify(g.modelAttempts));process.exit(1)}
console.log("engine "+g.kind+(g.kind==="llm"?" "+g.model+", model calls "+g.attempts.length+", prompt sha256 "+g.promptSha256:"")+"; final "+v.final.action+" "+v.final.code+" "+v.final.amountWei+" (guard: "+v.final.guard+")")' "$OUT/cases/$ID.json" "${RULES_ONLY:-}"
RXTX=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).submitRxTx)' "$OUT/cases/$ID.receipt.json")
cast receipt $RXTX --rpc-url $AS --json > /tmp/oncall_last.json
[ "$(node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));console.log(r.logs[0].topics.length)')" = 3 ] || { echo "prescription was refused on the board"; exit 1; }
RX=$(lastlog 0 11155111)
onchain=$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 11p); file=$(cast keccak 0x$(xxd -p "$OUT/cases/$ID.json" | tr -d '\n'))
[ "$onchain" = "$file" ] && echo "evidence hash on the board == keccak256(evidence file): $file" || { echo "evidence hash mismatch $onchain $file"; exit 1; }
ACTION=$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 9p)
r0=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}')
send $AL $SYS $W "$REACT" "$RX"
r1=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}'); st=$(wd 'caseStatus()(uint8)')
echo "board action $ACTION; watchdog caseStatus $st (2 treated, 3 human needed); patient reserves $r0 -> $r1 wei"
if [ "$ACTION" = 1 ]; then [ "$st" = 2 ] && [ "$r1" != "$r0" ] || { echo "top-up was not executed"; exit 1; }; else [ "$st" = 3 ] && [ "$r1" = "$r0" ] || { echo "page-human spent money or was rejected"; exit 1; }; fi
# 4) recovery closes the case (only meaningful after a top-up)
if [ "$ACTION" = 1 ]; then
  send $AS $PROXY $B 'recordOutcome(address,uint256,uint8,bytes32,uint256)' $W $ID 2 $(cast format-bytes32-string TOPPED_UP) "$(( r1 - r0 ))"
  send $AS $D $O 'ping()'; PING=$(lastlog 0 11155111); send $AL $SYS $W "$REACT" "$PING"
  send $AS $PROXY $DEST 'pong(address,uint256)' $P 99; PONG=$(lastlog 0 11155111); send $AL $SYS $W "$REACT" "$PONG"
  send $AS $PROXY $B 'closeCase(address,uint256,uint256)' $W $ID 200
  echo "after recovery: watchdog caseStatus $(wd 'caseStatus()(uint8)') (0 idle), board case status $(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 2p) (4 recovered)"
fi
echo "REHEARSAL OK (local forks only, 0 transactions sent to a real network). Evidence: $OUT/cases/$ID.json"
