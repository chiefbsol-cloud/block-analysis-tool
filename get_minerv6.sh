#!/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH

# Crafted by @chieb_sol vibecoding with @grok, @chatgpt, @cursorAI and @claude
# Prints the mining pool name for a block height. Called by block_delayv6.sh. Umbrel (Docker), Bitcoin Core or Knots
# v5 (21 Dec 2026): pool names come from the list mempool.space maintains (github.com/mempool/mining-pools), so new
# pools no longer have to be added by hand. A copy is kept locally and refreshed weekly; if a refresh fails, the
# old copy stays in use. Blocks are matched on payout address or coinbase tag, as mempool.space does.
# Blocks nobody recognises are printed as Unknown and logged with their coinbase text in unknown_pools.log
# Dependencies: jq, xxd, curl
# Test: ./get_minerv6.sh <recent block height>

# Knots on Umbrel: bitcoin-knots_app_1 and 9332
BITCOIN_CONTAINER="${BITCOIN_CONTAINER:-bitcoin_app_1}"
RPC_PORT="${RPC_PORT:-8332}"

POOLS_URL="https://raw.githubusercontent.com/mempool/mining-pools/master/pools-v2.json"
REFRESH_DAYS=7

LOG_DIR="$HOME/logs/block_delay"
mkdir -p "$LOG_DIR"
ERROR_LOG="$LOG_DIR/error.log"
POOLS_FILE="$LOG_DIR/pools-v2.json"
LAST_TRY="$LOG_DIR/pools_last_try"
UNKNOWN_LOG="$LOG_DIR/unknown_pools.log"
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# Your own additions, checked first. One per line: text found in the coinbase|Pool name
MY_POOLS='
'

log() { echo "[$TIMESTAMP] get_miner: $1" >>"$ERROR_LOG"; }

node_cli() {
  docker exec "$BITCOIN_CONTAINER" bitcoin-cli -datadir=/data/bitcoin -rpcport="$RPC_PORT" "$@" 2>>"$ERROR_LOG"
}

# Download the list if the copy is missing or over a week old. At most one try an hour, so a run of 100 blocks
# is not slowed down when GitHub is unreachable. A download that is not a sensible list is thrown away.
refresh_pools() {
  if [ -s "$POOLS_FILE" ] && [ -z "$(find "$POOLS_FILE" -mtime +"$((REFRESH_DAYS - 1))")" ]; then return; fi
  if [ -n "$(find "$LAST_TRY" -mmin -60 2>/dev/null)" ]; then return; fi
  touch "$LAST_TRY"
  local tmp="$LOG_DIR/pools-v2.new"
  if curl -fsS -m 20 "$POOLS_URL" -o "$tmp" 2>>"$ERROR_LOG" &&
     jq -e 'type == "array" and length >= 100 and all(.[]; (.name | type == "string") and (.tags | type == "array") and (.addresses | type == "array"))' "$tmp" >/dev/null 2>&1; then
    mv "$tmp" "$POOLS_FILE"
    log "pool list refreshed ($(jq length "$POOLS_FILE") pools)"
  else
    log "pool list refresh failed, using the existing copy if there is one"
  fi
}

if ! [[ "${1:-}" =~ ^[0-9]+$ ]]; then
  echo "Usage: $0 <block_height>"
  exit 1
fi
height=$1

refresh_pools

# Only the first (coinbase) transaction is fetched in full, not the whole block
block_hash=$(node_cli getblockhash "$height")
txid=$(node_cli getblock "$block_hash" 1 | jq -r '.tx[0] // empty' 2>>"$ERROR_LOG")
coinbase_tx=$(node_cli getrawtransaction "$txid" true "$block_hash")
script=$(jq -r '.vin[0].coinbase // empty' <<<"$coinbase_tx" 2>>"$ERROR_LOG")
if [ -z "$script" ]; then
  log "could not read the coinbase of block $height"
  echo "Miner/contact_info: Unknown"
  exit 1
fi
addresses=$(jq -c '[.vout[].scriptPubKey.address // empty]' <<<"$coinbase_tx")
text=$(xxd -r -p <<<"$script" | LC_ALL=C tr '\000-\037\177' ' ')

name=""
while IFS='|' read -r tag pool; do
  if [ -n "$tag" ] && [ -n "$pool" ] && grep -qiaF -- "$tag" <<<"$text"; then name="$pool"; break; fi
done <<<"$MY_POOLS"

if [ -z "$name" ] && [ -s "$POOLS_FILE" ]; then
  name=$(printf '%s' "$text" | jq -Rrs --argjson addr "$addresses" --slurpfile pools "$POOLS_FILE" '
    ascii_downcase as $t
    | first($pools[0][]
        | select(any(.addresses[]; . as $a | $addr | index($a) != null)
              or any(.tags[]; . as $g | $g != "" and ($t | contains($g | ascii_downcase))))
        | .name) // empty' 2>>"$ERROR_LOG")
fi

if [ -z "$name" ]; then
  name="Unknown"
  if ! grep -q "^$height " "$UNKNOWN_LOG" 2>/dev/null; then
    echo "$height $(LC_ALL=C tr -cd '[:alnum:] ./@#:_-' <<<"$text" | tr -s ' ')" >>"$UNKNOWN_LOG"
  fi
fi

echo "Miner/contact_info: $name"
