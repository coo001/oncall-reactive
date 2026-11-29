#!/usr/bin/env bash
# Dry run of scenario C on two LOCAL forks (anvil): a patient subscribed with the wrong topic hash never answers,
# the watchdog opens a case, the model has to choose PAGE_HUMAN, and nothing is spent. Nothing is sent to a real
# network. Scenario C needs its OWN set of five contracts: CaseBoard.setWatchdog works once, case ids of a second
# watchdog would collide with the first one's, and the first (healthy) patient would answer Pings on the old origin.
#
# Real here: the deploy scripts, the forked callback proxy / system contract code, the agent, the model call, the
# evidence file, the signature check on both contracts. Played by this script: the relay (react() as the system
# contract, callbacks as the proxy) and the diagnoser key (ephemeral). NOT covered: the Reactive MCP looks at the
# LIVE chain, where this fork-only patient does not exist, so its answers here are NOT_A_CONTRACT / NO_SUBSCRIPTION
# and not the FILTER_MISMATCH a deployed wrong-topic patient is expected to get. The model's PAGE_HUMAN in this
# rehearsal is therefore a decision on different MCP input than the testnet run will have.
#
#   DEPLOYER=<address> scripts/rehearse-c.sh       (DEPLOYER is impersonated on the forks; no key needed)
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"
here="$(cd "$(dirname "$0")/.." && pwd)"; cd "$here/contracts"
D=${DEPLOYER:?set DEPLOYER}
SEPOLIA_RPC=${SEPOLIA_RPC:-https://ethereum-sepolia-rpc.publicnode.com}
LASNA_RPC=${LASNA_RPC:-https://lasna-rpc.rnk.dev/}
PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4
SYS=0x8888888888888888888888888888888888888888
CRON=0x0000000000000000000000000000000000fffFfF
CRON100=0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70
AS=http://127.0.0.1:18545; AL=http://127.0.0.1:18546
OUT="$here/contracts/rehearsal/c"; rm -rf "$OUT"; mkdir -p "$OUT/deployments" "$OUT/cases"
export DEPLOYMENTS_DIR="$OUT/deployments"
# The same values the testnet run uses (see README "Scenario C").
export PATIENT_TOPIC0=$(cast keccak 'Ping(uint256,address)')      # the bug: one parameter missing in the signature
export PATIENT_FUND=${PATIENT_FUND:-0.1ether} WATCHDOG_FUND=${WATCHDOG_FUND:-0.5ether}
export DEST_FUND=${DEST_FUND:-0} BOARD_FUND=${BOARD_FUND:-0.0005ether}
RIGHT=$(cast keccak 'Ping(uint256,address,uint256)')

anvil --fork-url "$SEPOLIA_RPC" --port 18545 --auto-impersonate --silent & PS=$!
anvil --fork-url "$LASNA_RPC" --port 18546 --auto-impersonate --silent & PL=$!
trap 'kill $PS $PL 2>/dev/null || true' EXIT
for i in $(seq 1 30); do cast chain-id --rpc-url $AS >/dev/null 2>&1 && cast chain-id --rpc-url $AL >/dev/null 2>&1 && break; sleep 1; done

DK=$(cast wallet new --json | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d);console.log((j.data||j)[0].private_key)})')
export DIAGNOSER=$(cast wallet address --private-key "$DK")
# The deployer keeps its REAL forked balances, so "is the wallet enough" is part of the rehearsal. FAUCET_LREACT is
# what the faucet is expected to add first (0 = rehearse without the faucet).
add=$(node -e "console.log('0x'+(BigInt('$(cast balance $D --rpc-url $AL)')+BigInt(Math.round(${FAUCET_LREACT:-1}*1e6))*10n**12n).toString(16))")
cast rpc anvil_setBalance $D "$add" --rpc-url $AL >/dev/null
cast rpc anvil_setBalance $SYS 0x56BC75E2D63100000 --rpc-url $AL >/dev/null
cast rpc anvil_setBalance $PROXY 0x56BC75E2D63100000 --rpc-url $AS >/dev/null
s0=$(cast balance $D --rpc-url $AS); l0=$(cast balance $D --rpc-url $AL)
echo "deployer before: Sepolia $(cast from-wei $s0) ETH, Lasna $(cast from-wei $l0) lREACT (includes ${FAUCET_LREACT:-1} assumed from the faucet)"

send() { local rpc=$1 from=$2; shift 2; cast send "$@" --rpc-url $rpc --from $from --unlocked --json > /tmp/oncall_last.json
  node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));if(r.status!=="0x1"&&r.status!==1){console.error("reverted");process.exit(1)}'; }
lastlog() { node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));const l=r.logs[Number(process.argv[1])];const t=i=>l.topics[i]||"0x0";console.log(`(${process.argv[2]},${l.address},${t(0)},${t(1)},${t(2)},${t(3)},${l.data},${Number(l.blockNumber)},${l.topics.length},${l.blockHash},${l.transactionHash},${Number(l.logIndex)})`)' "$1" "$2"; }
fscript() { forge script "script/Deploy.s.sol:$1" --rpc-url $2 --sender $D --unlocked --broadcast >/tmp/oncall_forge.log 2>&1 || { tail -20 /tmp/oncall_forge.log; exit 1; }; }
j() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1]))[process.argv[2]])' "$DEPLOYMENTS_DIR/$1" "$2"; }
REACT='react((uint256,address,uint256,uint256,uint256,uint256,bytes,uint256,uint256,uint256,uint256,uint256))'
cron() { echo "(5318007,$CRON,$CRON100,0x0,0x0,0x0,0x$(printf '%064x' 1),1,1,0x0,0x0,0)"; }
CASES='cases(uint256)(address,uint8,uint64,uint64,uint64,uint256,uint256,bytes32,uint8,uint256,bytes32,bytes32)'

# 1) a separate set of contracts
fscript DeployOrigin $AS; fscript DeployReactive $AL; fscript LinkBoard $AS
O=$(j origin.json demoOrigin); B=$(j origin.json caseBoard); P=$(j reactive.json patientRC); W=$(j reactive.json watchdogRC)
wd() { cast call $W "$1" --rpc-url $AL | awk '{print $1}'; }
s1=$(cast balance $D --rpc-url $AS); l1=$(cast balance $D --rpc-url $AL)
echo "deploy cost: Sepolia $(cast from-wei $((s0 - s1))) ETH, Lasna $(cast from-wei $((l0 - l1))) lREACT (funding included: patient $PATIENT_FUND, watchdog $WATCHDOG_FUND, board $BOARD_FUND)"
sub=$(cast call $P 'SUBSCRIBED_TOPIC0()(uint256)' --rpc-url $AL | awk '{print $1}')
[ "$(cast to-hex $sub)" != "$RIGHT" ] && echo "patient subscribed to a topic that is not Ping's: ok" || { echo "patient has the RIGHT topic, this is not scenario C"; exit 1; }
[ "$(cast call $B 'watchdog()(address)' --rpc-url $AS)" = "$W" ] || { echo "board not linked"; exit 1; }
# 1b) the question from the plan: can a second watchdog share the FIRST board? No: setWatchdog works once.
OLD_B=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).caseBoard)' "$here/contracts/deployments/origin.json")
if cast send $OLD_B 'setWatchdog(address)' $W --rpc-url $AS --from $D --unlocked >/dev/null 2>&1; then echo "UNEXPECTED: the old board accepted a second watchdog"; exit 1; else echo "old board $OLD_B refuses a second watchdog (WatchdogAlreadySet): a new board is required"; fi

# 2) a Ping nobody answers. The relay delivers it to the watchdog only: the patient's filter does not match.
send $AS $D $O 'ping()'; PING=$(lastlog 0 11155111)
send $AL $SYS $W "$REACT" "$PING"
cast rpc evm_increaseTime 200 --rpc-url $AL >/dev/null; cast rpc evm_mine --rpc-url $AL >/dev/null
send $AL $SYS $W "$REACT" "$(cron)"
ID=$(wd 'caseId()(uint256)'); [ "$(wd 'caseStatus()(uint8)')" = 1 ] || { echo "case did not open"; exit 1; }
send $AS $PROXY $B 'openCase(address,uint256,address,uint256,uint256)' $W $ID $P "$(wd 'pings()(uint256)')" "$(wd 'pongs()(uint256)')"
echo "case $ID opened (reactions of the patient: $(cast call $P 'reactions()(uint256)' --rpc-url $AL))"

# 3) the agent with the real model. ALLOW_RULES is NOT set: if the model fails, nothing is signed and this fails.
w0=$(cast balance $W --rpc-url $AL); r0=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}')
env ORIGIN_RPC=$AS REACTIVE_RPC=$AL ONCE=1 POLL_MS=1000 CASES_DIR="$OUT/cases" SIGN_ARGS="--private-key $DK" SEND_ARGS="--from $D --unlocked" \
  node "$here/agent/agent.mjs" > "$OUT/agent.log" 2>&1 || { sed "s/$DK/<key>/g" "$OUT/agent.log" | tail -20; exit 1; }
sed "s/$DK/<key>/g" "$OUT/agent.log" | cut -c1-240
node -e 'const e=JSON.parse(require("fs").readFileSync(process.argv[1]));const g=e.engine,f=e.verdict.final;
if(g.kind!=="llm"){console.error("NOT decided by the model");process.exit(1)}
if(f.action!=="PAGE_HUMAN"||f.amountWei!=="0"){console.error("the model did not choose PAGE_HUMAN 0:",JSON.stringify(e.verdict));process.exit(1)}
console.log("engine llm "+g.model+", calls "+g.attempts.length+"; proposed "+JSON.stringify(e.verdict.proposed).slice(0,400)+"; guard: "+f.guard)' "$OUT/cases/$ID.json"
RXTX=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).submitRxTx)' "$OUT/cases/$ID.receipt.json")
cast receipt $RXTX --rpc-url $AS --json > /tmp/oncall_last.json
[ "$(node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));console.log(r.logs[0].topics.length)')" = 3 ] || { echo "prescription was refused on the board"; exit 1; }
RX=$(lastlog 0 11155111)
onchain=$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 11p); file=$(cast keccak 0x$(xxd -p "$OUT/cases/$ID.json" | tr -d '\n'))
[ "$onchain" = "$file" ] && echo "evidence hash on the board == keccak256(evidence file)" || { echo "evidence hash mismatch"; exit 1; }

# 4) the watchdog judges the prescription: status 3 (human needed), reason PAGED_NO_SPEND, nothing moves
send $AL $SYS $W "$REACT" "$RX"
reason=$(node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));const l=r.logs.find(l=>l.address.toLowerCase()===process.argv[1].toLowerCase());console.log(Buffer.from(l.data.slice(66,130),"hex").toString().replace(/\0/g,"")+" spent "+BigInt("0x"+l.data.slice(130,194)))' $W)
w1=$(cast balance $W --rpc-url $AL); r1=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}'); st=$(wd 'caseStatus()(uint8)')
echo "watchdog Verdict: $reason; caseStatus $st; watchdog balance $w0 -> $w1; patient reserves $r0 -> $r1"
[ "$st" = 3 ] && [ "$w0" = "$w1" ] && [ "$r0" = "$r1" ] && [ "$reason" = "PAGED_NO_SPEND spent 0" ] || { echo "page-human moved money or was rejected"; exit 1; }
send $AS $PROXY $B 'recordOutcome(address,uint256,uint8,bytes32,uint256)' $W $ID 3 $(cast format-bytes32-string PAGED_NO_SPEND) 0
bs=$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 2p); sp=$(cast call $B "$CASES" $ID --rpc-url $AS | sed -n 10p)
[ "$bs" = 3 ] && [ "$sp" = 0 ] && echo "board case $ID: status 3 (human needed), spent 0" || { echo "board state wrong: $bs $sp"; exit 1; }
# 5) later ticks do nothing more, and the owner can stop the cron
cast rpc evm_increaseTime 400 --rpc-url $AL >/dev/null; cast rpc evm_mine --rpc-url $AL >/dev/null
send $AL $SYS $W "$REACT" "$(cron)"; [ "$(wd 'caseStatus()(uint8)')" = 3 ] && [ "$(cast balance $W --rpc-url $AL)" = "$w1" ] || { echo "a later tick changed something"; exit 1; }
send $AL $D $W 'setCron(bool)' false; [ "$(wd 'cronOn()(bool)')" = false ] || { echo "cron still on"; exit 1; }
s2=$(cast balance $D --rpc-url $AS); l2=$(cast balance $D --rpc-url $AL)
echo "deployer total: Sepolia $(cast from-wei $((s0 - s2))) ETH, Lasna $(cast from-wei $((l0 - l2))) lREACT; left: Sepolia $(cast from-wei $s2), Lasna $(cast from-wei $l2)"
echo "REHEARSAL C OK (local forks only, 0 transactions sent to a real network). Evidence: $OUT/cases/$ID.json"
