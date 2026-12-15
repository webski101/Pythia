#!/usr/bin/env bash
# Real per-tx gas-cap check: a local anvil fork of mainnet, a real tx with --gas-limit 16777216 (2^24, EIP-7825).
# Uses anvil's unlocked dev accounts on the LOCAL fork only. Nothing touches mainnet.
set -euo pipefail
: "${ETH_RPC_URL:?set ETH_RPC_URL to a mainnet RPC}"
PORT=${PORT:-8545}; L=http://127.0.0.1:$PORT
CHAT=0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0; POIDH=0xE731dFadBFf20542E10D09D26Fc71445C70d4232
anvil --fork-url "$ETH_RPC_URL" --port $PORT --auto-impersonate --hardfork osaka >/dev/null 2>&1 & AP=$!
trap 'kill $AP 2>/dev/null; pkill -f "anvil.*--port $PORT" 2>/dev/null || true' EXIT  # npm's anvil is a wrapper: kill the child too
for i in $(seq 1 90); do [ "$(cast rpc eth_chainId --rpc-url $L 2>/dev/null)" = '"0x1"' ] && break; sleep 1; done
# fresh addresses (anvil's dev accounts carry EIP-7702 sweeper delegations on real mainnet and reject plain ETH)
ASKER=$(cast keccak pythia-gas-check-asker | cut -c1-42); WAKER=$(cast keccak pythia-gas-check-waker | cut -c1-42)
ASKER=$(cast to-check-sum-address $ASKER); WAKER=$(cast to-check-sum-address $WAKER)
for a in $ASKER $WAKER; do cast rpc anvil_setBalance $a 0x8ac7230489e80000 --rpc-url $L >/dev/null; done
gas() { cast receipt "$1" gasUsed --rpc-url $L; }
st() { cast receipt "$1" status --rpc-url $L; }

PY=$(forge create src/Pythia.sol:Pythia --rpc-url $L --unlocked --from $ASKER --broadcast --json \
  --constructor-args $CHAT $POIDH "https://pythia-1601.vercel.app" | jq -r .deployedTo)
echo "pythia (local fork): $PY"

echo "-- cap is enforced? (a tx asking for 2^24+1 gas must be rejected)"
cast send $PY "sweep()" --rpc-url $L --unlocked --from $WAKER --gas-limit 16777217 >/dev/null 2>&1 && echo "   NOT enforced by this anvil" || echo "   yes: 16777217 rejected"

post() { cast send $POIDH "createSoloBounty(string,string)" "ask chatevm: $1" "gas check" --value $2 --rpc-url $L --unlocked --from $ASKER --json | jq -r .transactionHash >/dev/null; echo $(( $(cast call $POIDH "bountyCounter()(uint256)" --rpc-url $L) - 1 )); }

printf "\n%-52s %12s %12s %8s\n" "case" "replay" "answer()" "status"
for q in "hello" "what should i build next" "should i quit my job and sail around the world alone" "xq zv kj pw rt mn bl qz wx yv jk lp"; do
  id=$(post "$q" 0.002ether)
  tx=$(cast send $PY "answer(uint256)" $id --rpc-url $L --unlocked --from $WAKER --gas-limit 16777216 --json | jq -r .transactionHash)
  cid=$(( $(cast call $POIDH "claimCounter()(uint256)" --rpc-url $L) - 1 ))
  desc=$(cast call $POIDH "claims(uint256)(uint256,address,uint256,address,string,string,uint256,bool)" $cid --rpc-url $L | sed -n 6p)
  asked=$(echo "$desc" | sed -E 's/^"pythia v1 \| asked: (.*) \| read: .*/\1/'); seed=$(echo "$desc" | grep -oE '0x[0-9a-f]{64}')
  rg=$(cast estimate $CHAT "replay(bytes,bytes32)" $(cast from-utf8 "$asked") $seed --rpc-url $L --gas-limit 16777216)
  printf "%-52s %12s %12s %8s\n" "${q:0:52}" "$rg" "$(gas $tx)" "$(st $tx)"
done
# accept the first reading, sweep, and do one refunded wake
first=$(cast call $POIDH "claimCounter()(uint256)" --rpc-url $L); first=$((first-4))
bid=$(cast call $POIDH "claims(uint256)(uint256,address,uint256,address,string,string,uint256,bool)" $first --rpc-url $L | sed -n 3p)
cast send $POIDH "acceptClaim(uint256,uint256)" $bid $first --rpc-url $L --unlocked --from $ASKER >/dev/null
tx=$(cast send $PY "sweep()" --rpc-url $L --unlocked --from $WAKER --gas-limit 200000 --json | jq -r .transactionHash)
printf "%-52s %12s %12s %8s\n" "sweep()" "-" "$(gas $tx)" "$(st $tx)"
echo "treasury after sweep: $(cast balance $PY --rpc-url $L --ether) ETH"
id=$(post "is the sea awake" 0.002ether)
b0=$(cast balance $WAKER --rpc-url $L)
tx=$(cast send $PY "answer(uint256)" $id --rpc-url $L --unlocked --from $WAKER --gas-limit 16777216 --json | jq -r .transactionHash)
b1=$(cast balance $WAKER --rpc-url $L); gp=$(cast receipt $tx effectiveGasPrice --rpc-url $L); bf=$(cast block $(cast receipt $tx blockNumber --rpc-url $L) --field baseFeePerGas --rpc-url $L)
paid=$(( $(gas $tx) * gp )); net=$(( b0 - b1 ))
printf "%-52s %12s %12s %8s\n" "answer() with refund" "-" "$(gas $tx)" "$(st $tx)"
echo "waker paid $paid wei for gas, net cost after refund $net wei (basefee $bf, refund $((paid-net)))"
