#!/usr/bin/env bash
# Sign a prescription with the diagnoser key and post it to CaseBoard.submitRx on the origin chain.
# The same digest is recomputed on-chain by CaseBoard and by WatchdogRC (OnCallTypes.digest).
#
#   scripts/rx.sh <caseId> <CODE> <action: 1 top-up | 3 page-human> <amountWei> <evidence file | 0x…32-byte hash>
#
# Environment:
#   ORIGIN_RPC       origin chain RPC (Ethereum Sepolia)
#   SIGN_ARGS        how to sign,  e.g. "--account oncall-diagnoser --password-file /path/pw"
#   SEND_ARGS        how to send,  e.g. "--account oncall-deployer  --password-file /path/pw"
#   DEPLOYMENTS_DIR  default contracts/deployments
#   RX_TTL           seconds until the prescription expires (default 1800)
# Never prints a key. Prints the digest, the signer address recovered locally, and the transaction hash.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
dir="${DEPLOYMENTS_DIR:-$here/contracts/deployments}"
[ $# -eq 5 ] || { sed -n 2,13p "$0"; exit 2; }
case_id=$1; code=$2; action=$3; amount=$4; evidence=$5
j() { node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1]));console.log(j[process.argv[2]])' "$1" "$2"; }
board=$(j "$dir/origin.json" caseBoard); chain=$(j "$dir/origin.json" chainId); patient=$(j "$dir/reactive.json" patientRC)
if [[ "$evidence" =~ ^0x[0-9a-fA-F]{64}$ ]]; then ev=$evidence; else ev=$(cast keccak "$(cat "$evidence")"); fi
code32=$(cast format-bytes32-string "$code")
now=$(cast block latest --rpc-url "$ORIGIN_RPC" -f timestamp)
deadline=$(( now + ${RX_TTL:-1800} ))
inner=$(cast keccak "$(cast abi-encode 'f(string,uint256,address,uint256,address,bytes32,uint8,uint256,bytes32,uint64)' \
  'OnCall.Rx.v1' "$chain" "$board" "$case_id" "$patient" "$code32" "$action" "$amount" "$ev" "$deadline")")
# `cast wallet sign` adds the "\x19Ethereum Signed Message:\n32" prefix for a 32-byte hex message.
# shellcheck disable=SC2086
sig=$(cast wallet sign $SIGN_ARGS "$inner")
echo "case $case_id code $code action $action amount $amount deadline $deadline"
echo "inner digest $inner"
echo "evidence     $ev"
# shellcheck disable=SC2086
cast send "$board" 'submitRx((uint256,address,bytes32,uint8,uint256,bytes32,uint64),bytes)' \
  "($case_id,$patient,$code32,$action,$amount,$ev,$deadline)" "$sig" \
  --rpc-url "$ORIGIN_RPC" $SEND_ARGS --json | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const r=JSON.parse(d);console.log("submitRx tx",r.transactionHash,"status",r.status,"logs",r.logs.length)})'
