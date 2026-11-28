#!/usr/bin/env bash
# Dry run of the whole deployment and of scenario A on two LOCAL forks (anvil). Nothing is sent to a real network.
# The forks run the real callback proxy / system contract code, so this checks the deploy scripts, the signature
# format, depositTo() from inside react(), and gives gas numbers for the budget. It does NOT prove the relay:
# here the script itself plays the network (it calls react() as the system contract and the callbacks as the proxy).
#
#   DEPLOYER=<address> scripts/rehearse-fork.sh        (DEPLOYER is impersonated on the forks; no key needed)
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"
here="$(cd "$(dirname "$0")/.." && pwd)"; cd "$here/contracts"
D=${DEPLOYER:?set DEPLOYER}
SEPOLIA_RPC=${SEPOLIA_RPC:-https://ethereum-sepolia-rpc.publicnode.com}
LASNA_RPC=${LASNA_RPC:-https://lasna-rpc.rnk.dev/}
FAUCET=0x9b9BB25f1A81078C544C829c5EB7822d747Cf434
PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4
SYS=0x8888888888888888888888888888888888888888
CRON=0x0000000000000000000000000000000000fffFfF
CRON100=0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70
FAUCET_ETH=${FAUCET_ETH:-0.02}
AS=http://127.0.0.1:18545; AL=http://127.0.0.1:18546
export DEPLOYMENTS_DIR="$here/contracts/rehearsal"; mkdir -p "$DEPLOYMENTS_DIR"; rm -f "$DEPLOYMENTS_DIR"/*.json
G="$DEPLOYMENTS_DIR/gas.tsv"; : > "$G"

anvil --fork-url "$SEPOLIA_RPC" --port 18545 --auto-impersonate --silent & PS=$!
anvil --fork-url "$LASNA_RPC" --port 18546 --auto-impersonate --silent & PL=$!
trap 'kill $PS $PL 2>/dev/null || true' EXIT
for i in $(seq 1 30); do cast chain-id --rpc-url $AS >/dev/null 2>&1 && cast chain-id --rpc-url $AL >/dev/null 2>&1 && break; sleep 1; done

# Ephemeral diagnoser key for this run only; it stays in a shell variable and is never printed.
DK=$(cast wallet new --json | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d);console.log((j.data||j)[0].private_key)})')
export DIAGNOSER=$(cast wallet address --private-key "$DK")
lreact=$(node -e "console.log('0x'+(BigInt(Math.round($FAUCET_ETH*1e6))*100n*10n**12n).toString(16))")
cast rpc anvil_setBalance $D "$lreact" --rpc-url $AL >/dev/null            # what the faucet would credit
for a in $SYS; do cast rpc anvil_setBalance $a 0x56BC75E2D63100000 --rpc-url $AL >/dev/null; done
cast rpc anvil_setBalance $PROXY 0x56BC75E2D63100000 --rpc-url $AS >/dev/null

rec() { # label chain  (reads a receipt JSON on stdin)
  node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const r=JSON.parse(d);if(r.status!=="0x1"&&r.status!==1)throw new Error(process.argv[1]+" reverted");console.log([process.argv[1],process.argv[2],Number(r.gasUsed)].join("\t"))})' "$1" "$2" >> "$G"
}
send() { local label=$1 chain=$2 rpc=$3 from=$4; shift 4; cast send "$@" --rpc-url $rpc --from $from --unlocked --json > /tmp/oncall_last.json; rec "$label" "$chain" < /tmp/oncall_last.json; }
lastlog() { # prints the react() tuple for log #$1 of the last receipt, as seen from chain $2
  node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));const l=r.logs[Number(process.argv[1])];const t=i=>l.topics[i]||"0x0";console.log(`(${process.argv[2]},${l.address},${t(0)},${t(1)},${t(2)},${t(3)},${l.data},${Number(l.blockNumber)},${l.topics.length},${l.blockHash},${l.transactionHash},${Number(l.logIndex)})`)' "$1" "$2"
}
REACT='react((uint256,address,uint256,uint256,uint256,uint256,bytes,uint256,uint256,uint256,uint256,uint256))'
j() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1]))[process.argv[2]])' "$DEPLOYMENTS_DIR/$1" "$2"; }
bal0s=$(cast balance $D --rpc-url $AS); bal0l=$(cast balance $D --rpc-url $AL)

send "faucet transfer ($FAUCET_ETH ETH)" sepolia $AS $D $FAUCET --value ${FAUCET_ETH}ether
fs() { forge script "script/Deploy.s.sol:$1" --rpc-url $2 --sender $D --unlocked --broadcast >/tmp/oncall_forge.log 2>&1 || { tail -20 /tmp/oncall_forge.log; exit 1; }
  node -e 'const fs=require("fs");const p=process.argv[1];const r=JSON.parse(fs.readFileSync(p));for(const x of r.receipts){const t=r.transactions.find(t=>t.hash===x.transactionHash);console.log(["deploy "+(t.contractName||t.function||"tx"),process.argv[2],Number(x.gasUsed)].join("\t"))}' "broadcast/Deploy.s.sol/$3/run-latest.json" "$4" >> "$G"; }
fs DeployOrigin $AS 11155111 sepolia
fs DeployReactive $AL 5318007 lasna
fs LinkBoard $AS 11155111 sepolia
O=$(j origin.json demoOrigin); DEST=$(j origin.json demoDest); B=$(j origin.json caseBoard); P=$(j reactive.json patientRC); W=$(j reactive.json watchdogRC)
cron() { echo "(5318007,$CRON,$CRON100,0x0,0x0,0x0,0x$(printf '%064x' 1),1,1,0x0,0x0,0)"; }

# 1) healthy round: Ping -> patient reacts -> pong callback -> watchdog counts both
send "ping()" sepolia $AS $D $O 'ping()'; PING=$(lastlog 0 11155111)
send "PatientRC.react(Ping)" lasna $AL $SYS $P "$REACT" "$PING"
send "WatchdogRC.react(Ping)" lasna $AL $SYS $W "$REACT" "$PING"
send "callback DemoDest.pong" sepolia $AS $PROXY $DEST 'pong(address,uint256)' $P 1; PONG=$(lastlog 0 11155111)
send "WatchdogRC.react(Pong)" lasna $AL $SYS $W "$REACT" "$PONG"
# 2) the patient goes quiet: a second Ping gets no Pong
send "ping()" sepolia $AS $D $O 'ping()'; PING=$(lastlog 0 11155111)
send "WatchdogRC.react(Ping)" lasna $AL $SYS $W "$REACT" "$PING"
send "WatchdogRC.react(Cron100) idle" lasna $AL $SYS $W "$REACT" "$(cron)"
cast rpc evm_increaseTime 200 --rpc-url $AL >/dev/null; cast rpc evm_mine --rpc-url $AL >/dev/null
send "WatchdogRC.react(Cron100) opens case" lasna $AL $SYS $W "$REACT" "$(cron)"
[ "$(cast call $W 'caseStatus()(uint8)' --rpc-url $AL)" = 1 ] || { echo "case did not open"; exit 1; }
send "callback CaseBoard.openCase" sepolia $AS $PROXY $B 'openCase(address,uint256,address,uint256,uint256)' $W 1 $P 2 1
# 3) signed prescription A (top up) through the same script the real run uses
AMOUNT=${TOPUP_WEI:-50000000000000000}
ORIGIN_RPC=$AS SIGN_ARGS="--private-key $DK" SEND_ARGS="--from $D --unlocked" "$here/scripts/rx.sh" 1 LOW_RESERVES 1 $AMOUNT 0x$(printf '%064x' 1) > /tmp/oncall_rx.log
RXTX=$(awk '/submitRx tx/{print $3}' /tmp/oncall_rx.log)
cast receipt $RXTX --rpc-url $AS --json > /tmp/oncall_last.json; rec "submitRx (signed)" sepolia < /tmp/oncall_last.json
[ "$(node -e 'const r=JSON.parse(require("fs").readFileSync("/tmp/oncall_last.json"));console.log(r.logs[0].topics.length)')" = 3 ] || { echo "prescription was refused on the board (signature format?)"; exit 1; }
RX=$(lastlog 0 11155111)
r0=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}')
send "WatchdogRC.react(Prescription) + depositTo" lasna $AL $SYS $W "$REACT" "$RX"
r1=$(cast call $SYS 'reserves(address)(uint256)' $P --rpc-url $AL | awk '{print $1}')
st=$(cast call $W 'caseStatus()(uint8)' --rpc-url $AL)
send "callback CaseBoard.recordOutcome" sepolia $AS $PROXY $B 'recordOutcome(address,uint256,uint8,bytes32,uint256)' $W 1 2 $(cast format-bytes32-string TOPPED_UP) $AMOUNT
# 4) recovery: next Ping is answered, the watchdog closes the case
send "ping()" sepolia $AS $D $O 'ping()'; PING=$(lastlog 0 11155111)
send "PatientRC.react(Ping)" lasna $AL $SYS $P "$REACT" "$PING"
send "WatchdogRC.react(Ping)" lasna $AL $SYS $W "$REACT" "$PING"
send "callback DemoDest.pong" sepolia $AS $PROXY $DEST 'pong(address,uint256)' $P 3; PONG=$(lastlog 0 11155111)
send "WatchdogRC.react(Pong) closes case" lasna $AL $SYS $W "$REACT" "$PONG"
send "callback CaseBoard.closeCase" sepolia $AS $PROXY $B 'closeCase(address,uint256,uint256)' $W 1 200
send "setCron(false)" lasna $AL $D $W 'setCron(bool)' false

echo "watchdog caseStatus after prescription: $st (2 = treated); patient reserves $r0 -> $r1 wei (top-up $AMOUNT)"
echo "board case 1 status: $(cast call $B 'cases(uint256)(address,uint8,uint64,uint64,uint64,uint256,uint256,bytes32,uint8,uint256,bytes32,bytes32)' 1 --rpc-url $AS | sed -n 2p) (4 = recovered)"
echo "deployer spent on forks: sepolia $(node -e "console.log((BigInt('$bal0s')-BigInt('$(cast balance $D --rpc-url $AS)')).toString())") wei, lasna $(node -e "console.log((BigInt('$bal0l')-BigInt('$(cast balance $D --rpc-url $AL)')).toString())") wei (fork gas prices, not the live ones)"
column -t -s $'\t' "$G"
ORIGIN_RPC=$AS REACTIVE_RPC=$AL node "$here/scripts/collect.mjs"
