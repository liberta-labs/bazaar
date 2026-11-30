#!/usr/bin/env bash
# Lists the testnet's markets on an Arbitrum Sepolia deployment: for each, approve, propose, and
# force-settle the listing as the mock OOv3's owner, then read the pair back. Safe to re-run: a market
# already listed is skipped, and one already proposed is settled without proposing again.
#
#   bash script/list-testnet-markets.sh
#       live: asks for the keystore password once, signs as SENDER
#   MODE=fork RPC=http://127.0.0.1:8555 bash script/list-testnet-markets.sh
#       against an anvil fork, sending as SENDER unlocked (start anvil with --auto-impersonate)
#
# The factory is the one step 2 of the deploy recorded (broadcast/DeployBazaar.s.sol/421614/
# run-latest.json) unless FACTORY is set; its USDC, oracle and OOv3 are read from it. SENDER, ACCOUNT,
# ARBITRUM_SEPOLIA_RPC_URL and SEPOLIA_PRICE_SIGNER come from the environment, else from .env. Before
# anything is sent the run stops when:
#   - SENDER does not own the mock OOv3, so it could not force-settle;
#   - SEPOLIA_PRICE_SIGNER is set and the deployment's verifier does not trust it;
#   - PRICE_SIGNER_URL is set and that service does not sign as SEPOLIA_PRICE_SIGNER or does not price
#     every market below: a market nobody prices never gets a price.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CAST=${CAST:-$HOME/.foundry/bin/cast}
command -v jq > /dev/null || { echo "jq is required"; exit 1; }
[ -x "$CAST" ] || { echo "cast not found at $CAST (set CAST)"; exit 1; }

# feed id | 24/7 | description (letters, digits, space and . , & / - only). Each feed must be one the
# price signer serves (its --market list).
MARKETS=(
  "1|true|Crypto.BTC/USD Bitcoin"
  "13|true|Crypto.DOGE/USD Dogecoin"
  "1314|false|Equity.US.NVDA/USD NVIDIA Corp"
  "1435|false|Equity.US.TSLA/USD Tesla Inc"
  "1436|false|Equity.US.TSM/USD Taiwan Semiconductor Manufacturing ADR"
  "1294|false|Equity.US.MSTR/USD Strategy Inc"
  "2|true|Crypto.ETH/USD Ethereum"
  "66|true|Crypto.ZEC/USD Zcash"
  "200|true|Crypto.XMR/USD Monero"
  "500|true|Crypto.MOODENG/USD Moodeng"
  "2289|false|Equity.US.HIMS/USD Hims & Hers Health Inc"
  "3314|false|Equity.US.SPCX/USD Space Exploration Technology Corp"
  "3437|false|Equity.US.SKHY/USD SK Hynix Inc"
)

envval() { [ -f "$REPO/.env" ] && grep -E "^$1=" "$REPO/.env" | head -n1 | cut -d= -f2- | tr -d '"\r' || true; }
SENDER=${SENDER:-$(envval SENDER)}
ACCOUNT=${ACCOUNT:-$(envval ACCOUNT)}
PRICE_SIGNER=${SEPOLIA_PRICE_SIGNER:-$(envval SEPOLIA_PRICE_SIGNER)}
MODE=${MODE:-live}
[ -n "$SENDER" ] || { echo "SENDER is not set (in the environment or .env)"; exit 1; }

if [ -z "${FACTORY:-}" ]; then
  RECORD="$REPO/broadcast/DeployBazaar.s.sol/421614/run-latest.json"
  [ -f "$RECORD" ] || { echo "No deploy record at $RECORD: run 'make deploy-arb-sepolia' first, or set FACTORY"; exit 1; }
  FACTORY=$(jq -r '[.transactions[] | select(.contractName == "BazaarFactory") | .contractAddress][0] // empty' "$RECORD")
  [ -n "$FACTORY" ] || { echo "The deploy record names no BazaarFactory"; exit 1; }
fi

if [ "$MODE" = fork ]; then
  RPC=${RPC:?set RPC to the fork URL}
  SIGN=(--unlocked --from "$SENDER")
else
  RPC=${ARBITRUM_SEPOLIA_RPC_URL:-$(envval ARBITRUM_SEPOLIA_RPC_URL)}
  [ -n "$RPC" ] || { echo "ARBITRUM_SEPOLIA_RPC_URL is not set (in the environment or .env)"; exit 1; }
  KEYSTORE="$HOME/.foundry/keystores/$ACCOUNT"
  [ -f "$KEYSTORE" ] || { echo "No keystore at $KEYSTORE"; exit 1; }
  PWFILE=$(mktemp -p /dev/shm)
  chmod 600 "$PWFILE"
  trap 'rm -f "$PWFILE"' EXIT
  read -r -s -p "Keystore password for $ACCOUNT: " PW; echo
  printf '%s' "$PW" > "$PWFILE"; unset PW
  SIGN=(--keystore "$KEYSTORE" --password-file "$PWFILE")
fi

CHAIN=$($CAST chain-id --rpc-url "$RPC")
[ "$CHAIN" = 421614 ] || { echo "RPC serves chain $CHAIN, not Arbitrum Sepolia (421614)"; exit 1; }

lower() { tr 'A-F' 'a-f'; }
call() { $CAST call "$@" --rpc-url "$RPC"; }
send() {  # send <to> <sig> [args...]: sends, waits, and stops the run unless the receipt succeeded
  local out status
  out=$($CAST send "$@" --rpc-url "$RPC" "${SIGN[@]}" --json)
  status=$(echo "$out" | jq -r '.status')
  [ "$status" = "0x1" ] || [ "$status" = "1" ] || { echo "  transaction failed: $(echo "$out" | jq -r '.transactionHash')"; exit 1; }
  echo "  tx $(echo "$out" | jq -r '.transactionHash')"
}
pairOf()    { call "$FACTORY" 'getPairAddress(bytes32)(address)' "$1"; }
pendingOf() { call "$FACTORY" 'pendingDeploymentByPairId(bytes32)(bytes32)' "$1"; }
ZERO_ADDR=0x0000000000000000000000000000000000000000
ZERO_ID=0x0000000000000000000000000000000000000000000000000000000000000000

USDC=$(call "$FACTORY" 'usdc()(address)')
OOV3=$(call "$FACTORY" 'oo()(address)')
ORACLE=$(call "$FACTORY" 'oracle()(address)')
VERIFIER=$(call "$ORACLE" 'pythLazer()(address)')
# The factory's minimum, at 18 decimals, and the same amount in USDC's 6: the 18-decimal figure is past
# what shell arithmetic holds, so the twelve zeros are cut as text.
PER_MARKET_TOTAL=$(call "$FACTORY" 'MIN_DEPLOYMENT_AMOUNT()(uint256)' | cut -d' ' -f1)
PER_MARKET_USDC=${PER_MARKET_TOTAL%000000000000}
[ "$PER_MARKET_USDC" != "$PER_MARKET_TOTAL" ] || { echo "MIN_DEPLOYMENT_AMOUNT is not a whole number of USDC"; exit 1; }

echo "Sender $SENDER on chain $CHAIN ($MODE)"
echo "Factory $FACTORY, USDC $USDC, verifier $VERIFIER"

[ "$(call "$OOV3" 'owner()(address)' | lower)" = "$(echo "$SENDER" | lower)" ] \
  || { echo "SENDER does not own the mock oracle, so it cannot force-settle"; exit 1; }

if [ -n "$PRICE_SIGNER" ]; then
  [ "$(call "$VERIFIER" 'isValidSigner(address)(bool)' "$PRICE_SIGNER")" = true ] \
    || { echo "The deployment's verifier does not trust SEPOLIA_PRICE_SIGNER ($PRICE_SIGNER)"; exit 1; }
  echo "Verifier trusts the price signer $PRICE_SIGNER"
fi

if [ -n "${PRICE_SIGNER_URL:-}" ]; then
  HEALTH=$(curl -fsS --max-time 10 "${PRICE_SIGNER_URL%/}/health") || { echo "The price signer at $PRICE_SIGNER_URL does not answer /health"; exit 1; }
  SIGNS_AS=$(echo "$HEALTH" | jq -r '.signer' | lower)
  if [ -n "$PRICE_SIGNER" ] && [ "$SIGNS_AS" != "$(echo "$PRICE_SIGNER" | lower)" ]; then
    echo "The price signer signs as $SIGNS_AS, not SEPOLIA_PRICE_SIGNER ($PRICE_SIGNER)"; exit 1
  fi
  for m in "${MARKETS[@]}"; do
    ID=${m%%|*}
    echo "$HEALTH" | jq -e --argjson id "$ID" 'any(.feeds[]; .feed == $id)' > /dev/null \
      || { echo "The price signer does not price feed $ID: add it to its --market list first"; exit 1; }
  done
  echo "The price signer prices every market"
fi

# USDC: approve what the proposals still to be made will pull; mint any shortfall (SENDER owns the
# testnet token; Circle's cannot be minted).
TO_PROPOSE=0
for m in "${MARKETS[@]}"; do
  F=$($CAST to-uint256 "${m%%|*}")
  [ "$(pairOf "$F")" = $ZERO_ADDR ] && [ "$(pendingOf "$F")" = $ZERO_ID ] && TO_PROPOSE=$((TO_PROPOSE + 1))
done
NEED=$((TO_PROPOSE * PER_MARKET_USDC))
if [ "$NEED" -gt 0 ]; then
  BAL=$(call "$USDC" 'balanceOf(address)(uint256)' "$SENDER" | cut -d' ' -f1)
  if [ "$BAL" -lt "$NEED" ]; then
    echo "Minting $((NEED - BAL)) test USDC units"
    send "$USDC" 'mint(address,uint256)' "$SENDER" $((NEED - BAL))
  fi
  echo "Approving $((NEED / 1000000)) USDC for the factory ($TO_PROPOSE proposals)"
  send "$USDC" 'approve(address,uint256)' "$FACTORY" "$NEED"
fi

for m in "${MARKETS[@]}"; do
  IFS='|' read -r ID CONT DESC <<< "$m"
  F=$($CAST to-uint256 "$ID")
  echo "=== $DESC (feed $ID, 24/7 $CONT)"
  if [ "$(pairOf "$F")" != $ZERO_ADDR ]; then echo "  already listed at $(pairOf "$F")"; continue; fi
  if [ "$(pendingOf "$F")" = $ZERO_ID ]; then
    echo "  proposing"
    send "$FACTORY" 'proposePairDeployment(bytes32,bool,uint256,string)' "$F" "$CONT" "$PER_MARKET_TOTAL" "$DESC"
  fi
  AID=$(pendingOf "$F")
  echo "  force-settling assertion $AID"
  send "$OOV3" 'mockForceSettle(bytes32,bool)' "$AID" true
  PAIR=$(pairOf "$F")
  [ "$PAIR" != $ZERO_ADDR ] || { echo "  settled, but no pair was deployed"; exit 1; }
  echo "  pair $PAIR"
done

echo
echo "pairsCount: $(call "$FACTORY" 'pairsCount()(uint256)')"
for m in "${MARKETS[@]}"; do
  IFS='|' read -r ID CONT DESC <<< "$m"
  echo "$(pairOf "$($CAST to-uint256 "$ID")")  feed $ID  $DESC"
done
