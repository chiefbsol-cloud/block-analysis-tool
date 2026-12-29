#!/bin/bash -l
set -euo pipefail

# Set PATH for cron
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH

# Credit Header
# Crafted by @chiefb_sol vibecoding with Claude
# Script to measure Bitcoin block propagation delays and send a Telegram summary - v2 with corrections to error handling, block delays and average calcs
# v5: Bitcoin Core on Umbrel (Docker). Also reads the Bitcoin Knots log format: set BITCOIN_CONTAINER and RPC_PORT below
# 14 Dec 2026: lists slow blocks with pool name, labels those whose miner stamp matches the moment the
#              previous header reached this node (old-stamp), and keeps a running list in slow_blocks.log
# 21 Dec 2026 (v5): Bitcoin Core container, port and log format; lists blocks that were slow to connect after their
#              header arrived (stalls.log); near-stamp label; average without slow blocks; dated copies in history/;
#              reads only the part of the node log it needs; a failed run now sends a Telegram message
# 22 Dec 2026 (v6): new card layout (what was covered / how fast / how they arrived / delay bands); blocks with no
#              arrival time show N/A in the compact column; top pools counted over every block, with counts
# 23 Dec 2026 (v7): each slow block also shows the gap since the previous block reached this node, how soon after
#              that its miner stamp was set, how long the node took to connect it, and how many templates Public Pool
#              fetched during the gap
# 24 Dec 2026 (v8): a block whose JSON cannot be written is skipped and counted on the card, instead of ending the run;
#              error.log no longer gets a copy of the block data and is trimmed; report files are no longer blanked
# 26 Dec 2026 (v9): the card counts early stamps as well as ahead stamps; "Slowest" is now "Slowest raw" plus "Slowest adj",
#              which leaves early-stamped blocks out; one label, early, replaces old-stamp and near-stamp (limit 20s -> 30s)
# 29 Dec 2026 (v10): two blocks found at the same height (a chain split) get their own section. The step back that a node
#              makes when it changes sides no longer shows as slow to connect. "Top pools" is now "Top 3 Pools"
# Outputs Propagation.log (CSV), Propagation.json (JSON), Debug.log (text)
# Sends a preformatted Telegram message with summary, highlights, and stats
# Dependencies: jq, curl, bc, awk, get_minerv10.sh
# Recommended NUM_BLOCKS: Minimum 5, Maximum 200 for optimal analysis
# Despite log checks, it's advisable to manually create the logs directory before attempting to run the code:  mkdir ~/logs/block_delay.
# If the code fails to run, most likely the logs directory is missing!
# Ensure that file is executable: chmod +x ~/block_delayv10.sh (+ do the same for get_minerv10.sh)
# test: ./block_delayv10.sh <number of blocks> i.e. ./block_delayv10.sh 5
# test: ./get_minerv10.sh <block number> i.e. ./get_minerv10.sh 895802 (or some recent block validated by your node)
# after testing apply block_delayv10.sh as a cronjob. Recommend 50 blocks for overnight analysis run in the morning, and 100 blocks for full day run in late evening


# Ensure log directory exists before anything else
LOG_DIR="$HOME/logs/block_delay"
mkdir -p "$LOG_DIR"
chmod 755 "$LOG_DIR"
ERROR_LOG="$LOG_DIR/error.log"


# Configuration
NUM_BLOCKS=${NUM_BLOCKS:-5}
export BITCOIN_CONTAINER="${BITCOIN_CONTAINER:-bitcoin_app_1}"   # Knots on Umbrel: bitcoin-knots_app_1
export RPC_PORT="${RPC_PORT:-8332}"                              # Knots on Umbrel: 9332
TELEGRAM_CHAT_ID="YOUR_CHAT_ID"
TELEGRAM_BOT_TOKEN="YOUR_BOT_TOKEN"
ATTACH_PROPAGATION_LOG="NO"  # Attach Propagation log in CSV format to telegram (YES/NO)
ATTACH_PROPAGATION_JSON="NO" # Attach Propagation log in JSON format to telegram (YES/NO)
ATTACH_DEBUG_LOG="NO"        # Attach Debug log to telegram (YES/NO)
ERROR_LOG_MAX_BYTES=1000000           # error.log is trimmed once it is larger than this
ERROR_LOG_KEEP_LINES=5000             # newest lines kept when it is trimmed
SLOW_SECS=60                          # header delay (s) at or above this is listed as slow
STAMP_MATCH_SECS=2                    # a slow block's stamp up to this long before the previous header's arrival = early
NEAR_STAMP_SECS=30                    # a slow block's stamp up to this long after the previous header's arrival = early
STALL_SECS=10                         # header-to-tip wait (s) at or above this is listed as slow to connect
POOL_CONTAINER="${POOL_CONTAINER:-public-pool_server_1}"   # Public Pool server, read for the slow block details
MAX_LAG=2                             # blocks this node may be behind mempool.space before the run is abandoned
FETCH_EXTERNAL_TIME="NO"              # YES = also look up each block on blockchain.info (slow; same stamp as the node's)
SLOW_LOG="$LOG_DIR/slow_blocks.log"   # running list, never deleted or recycled by this script
STALL_LOG="$LOG_DIR/stalls.log"       # running list of blocks slow to connect, never deleted by this script
HISTORY_DIR="$LOG_DIR/history"        # dated copies of each run
HISTORY_DAYS=90                       # dated copies older than this are deleted
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

TEMP_LOG=""
NOTIFIED=0
FAILED_LINE="unknown"

# Plain-text message for errors (the report itself uses MarkdownV2, which rejects unescaped . - ! characters)
notify_error() {
  NOTIFIED=1
  echo "[$TIMESTAMP] $1" >>"$ERROR_LOG"
  curl -s -m 20 -o /dev/null -X POST "https://api.telegram.org/bot$TELEGRAM_BOT_TOKEN/sendMessage" \
    -d chat_id="$TELEGRAM_CHAT_ID" --data-urlencode text="Block delay script: $1" 2>>"$ERROR_LOG" || true
}

on_exit() {
  local code=$?
  if [ -n "$TEMP_LOG" ]; then rm -f "$TEMP_LOG"; fi
  if [ "$code" -ne 0 ] && [ "$NOTIFIED" -eq 0 ]; then
    notify_error "stopped early at line $FAILED_LINE (exit code $code). See $ERROR_LOG"
  fi
}
trap 'FAILED_LINE=$LINENO' ERR
trap on_exit EXIT

node_cli() {
  docker exec "$BITCOIN_CONTAINER" bitcoin-cli -datadir=/data/bitcoin -rpcport="$RPC_PORT" "$@"
}

# First timestamp on a log line, to the second, whatever prefix the app puts before it
line_time() {
  local t
  t=$(grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}' <<<"$1" | head -1) || true
  if [ -n "$t" ]; then echo "${t}Z"; else echo "N/A"; fi
}

# Hash of the block at a height: the one that became the tip, else the last header seen at that height
hash_for_height() {
  local l
  l=$(grep -E "UpdateTip: new best=.* height=$1 " "$TEMP_LOG" | tail -1) || true
  if [ -z "$l" ]; then l=$(grep -E "Saw new (cmpctblock )?header hash=.* height=$1( |$)" "$TEMP_LOG" | tail -1) || true; fi
  grep -oE '[0-9a-f]{64}' <<<"$l" | head -1 || true
}

# How many different blocks the node log names at a height. More than one means a chain split
hashes_at_height() {
  { grep -E "UpdateTip: new best=[0-9a-f]{64} height=$1 |Saw new (cmpctblock )?header hash=[0-9a-f]{64} height=$1( |$)" "$TEMP_LOG" || true; } \
    | grep -oE '(best|hash)=[0-9a-f]{64}' | cut -d= -f2 | sort -u | wc -l
}

header_lines() { grep -E "Saw new (cmpctblock )?header hash=$1" "$TEMP_LOG" || true; }

# Seconds as 18s, 16m19s or 1h02m05s
fmt_dur() {
  local s=$1 sign=""
  if [ "$s" -lt 0 ]; then sign="-"; s=$(( -s )); fi
  if [ "$s" -ge 3600 ]; then printf '%s%dh%02dm%02ds' "$sign" $((s/3600)) $((s%3600/60)) $((s%60))
  elif [ "$s" -ge 60 ]; then printf '%s%dm%02ds' "$sign" $((s/60)) $((s%60))
  else printf '%s%ds' "$sign" "$s"; fi
}

# Templates Public Pool fetched between two times. N/A if its log cannot be read or starts after the first time
pool_templates() {
  local created out
  created=$(docker inspect -f '{{.Created}}' "$POOL_CONTAINER" 2>>"$ERROR_LOG") || { echo "N/A"; return 0; }
  created=$(date -u -d "$created" +%s 2>>"$ERROR_LOG") || { echo "N/A"; return 0; }
  if [ "$created" -gt "$(date -u -d "$1" +%s)" ]; then echo "N/A"; return 0; fi
  out=$(docker logs --since "$1" --until "$2" "$POOL_CONTAINER" 2>&1) || { echo "N/A"; return 0; }
  grep -c 'getblocktemplate' <<<"$out" || true
}

check_dependencies() {
  for cmd in jq curl bc awk docker; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "[$TIMESTAMP] Error: $cmd is required but not found." >>"$ERROR_LOG"
      notify_error "$cmd not found"
      exit 1
    fi
  done
}

escape_md() {
  local input="$1"
  echo "$input" | sed 's/[][(){}#+=|!_.*^~`>\\-]/\\&/g' | \
    sed 's/[<]/\\&/g' | \
    sed 's/[[:space:]]\+/ /g' | \
    sed 's/[≤≥]/\\&/g'
}

send_telegram_message() {
  local message="$1"
  local error_log="$2"
  local retries=3
  local attempt=1

  if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; then
    echo "[$TIMESTAMP] Error: TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID is empty" >>"$error_log"
    return 1
  fi

  if [ ${#message} -gt 4096 ]; then
    echo "[$TIMESTAMP] Error: Message length (${#message} chars) exceeds Telegram's 4096-char limit" >>"$error_log"
    return 1
  fi

  echo "[$TIMESTAMP] Preparing to send Telegram message (length: ${#message} chars)" >>"$error_log"
  echo "[$TIMESTAMP] Message content:" >>"$error_log"
  echo "$message" >>"$error_log"

  while [ $attempt -le $retries ]; do
    echo "[$TIMESTAMP] Sending Telegram message (attempt $attempt) at $(date -u)" >>"$error_log"
    local response=$(curl -s -w "\n%{http_code}" -X POST "https://api.telegram.org/bot$TELEGRAM_BOT_TOKEN/sendMessage" \
      -d chat_id="$TELEGRAM_CHAT_ID" \
      -d parse_mode="MarkdownV2" \
      --data-urlencode text="$message" 2>>"$error_log")
    local http_code=$(echo "$response" | tail -n 1)
    local response_body=$(echo "$response" | sed '$d')
    local curl_exit_code=$?

    echo "[$TIMESTAMP] curl exit code: $curl_exit_code, HTTP code: $http_code" >>"$error_log"
    echo "[$TIMESTAMP] curl response body: $response_body" >>"$error_log"

    if [ $curl_exit_code -eq 0 ] && [ "$http_code" -eq 200 ]; then
      echo "[$TIMESTAMP] Telegram message sent successfully" >>"$error_log"
      return 0
    else
      echo "[$TIMESTAMP] Failed to send Telegram message (attempt $attempt)" >>"$error_log"
      attempt=$((attempt + 1))
      sleep 2
    fi
  done

  echo "[$TIMESTAMP] Failed to send Telegram message after $retries attempts" >>"$error_log"
  return 1
}

send_telegram_document() {
  local file="$1"
  local error_log="$2"
  echo "[$TIMESTAMP] Sending Telegram document: $file at $(date -u)" >>"$error_log"
  curl -s -F document=@"$file" \
    "https://api.telegram.org/bot$TELEGRAM_BOT_TOKEN/sendDocument?chat_id=$TELEGRAM_CHAT_ID" >>"$error_log" 2>&1
  local curl_exit_code=$?
  echo "[$TIMESTAMP] curl exit code for sendDocument: $curl_exit_code" >>"$error_log"
  if [ $curl_exit_code -ne 0 ]; then
    echo "[$TIMESTAMP] Failed to send Telegram document $file at $(date -u)" >>"$error_log"
  fi
}

# Keep error.log from growing without limit. The report files need no trimming: they are deleted at the start of each run
trim_error_log() {
  local size tmp
  size=$(stat -c %s "$ERROR_LOG" 2>/dev/null || echo 0)
  if [ "$size" -le "$ERROR_LOG_MAX_BYTES" ]; then return 0; fi
  tmp=$(mktemp) || return 0
  if tail -n "$ERROR_LOG_KEEP_LINES" "$ERROR_LOG" > "$tmp"; then
    cat "$tmp" > "$ERROR_LOG"
    echo "[$TIMESTAMP] Trimmed error.log to its last $ERROR_LOG_KEEP_LINES lines" >>"$ERROR_LOG"
  fi
  rm -f "$tmp"
}

# Ensure log directory exists
check_dependencies
rm -f "$LOG_DIR/Propagation.log" "$LOG_DIR/Propagation.json" "$LOG_DIR/Debug.log"

CHAIN_INFO=$(node_cli getblockchaininfo 2>>"$ERROR_LOG") || true
CURRENT_BLOCK=$(jq -r '.blocks // empty' <<<"$CHAIN_INFO" 2>>"$ERROR_LOG") || true
if ! [[ "$CURRENT_BLOCK" =~ ^[0-9]+$ ]]; then
  notify_error "no answer from the node (container $BITCOIN_CONTAINER, port $RPC_PORT)"
  exit 1
fi
if [ "$(jq -r '.initialblockdownload' <<<"$CHAIN_INFO")" = "true" ]; then
  notify_error "node is still syncing at block $CURRENT_BLOCK ($(jq -r '.verificationprogress * 100 | floor' <<<"$CHAIN_INFO")%), no report"
  exit 1
fi
TIP_BLOCK=$(curl -s -m 20 https://mempool.space/api/blocks/tip/height 2>>"$ERROR_LOG") || true
if [[ "$TIP_BLOCK" =~ ^[0-9]+$ ]] && [ $((TIP_BLOCK - CURRENT_BLOCK)) -gt "$MAX_LAG" ]; then
  notify_error "node is behind (local $CURRENT_BLOCK, network $TIP_BLOCK), no report"
  exit 1
fi

MINER_SCRIPT="$HOME/get_minerv10.sh"
if [ ! -x "$MINER_SCRIPT" ]; then
  echo "[$TIMESTAMP] Error: $MINER_SCRIPT not found or not executable." >>"$ERROR_LOG"
  notify_error "$MINER_SCRIPT not found or not executable"
  exit 1
fi

if [ $# -eq 1 ]; then
  NUM_BLOCKS=$1
  if ! [[ "$NUM_BLOCKS" =~ ^[0-9]+$ ]] || [ "$NUM_BLOCKS" -lt 1 ]; then
    echo "[$TIMESTAMP] Error: NUM_BLOCKS must be a positive integer." >>"$ERROR_LOG"
    notify_error "NUM_BLOCKS must be a positive whole number (got $NUM_BLOCKS)"
    exit 1
  fi
fi

END_BLOCK=$CURRENT_BLOCK
START_BLOCK=$((END_BLOCK - NUM_BLOCKS + 1))
echo "[$TIMESTAMP] Capturing blocks $START_BLOCK to $END_BLOCK..." >>"$ERROR_LOG"

TEMP_LOG=$(mktemp)
# Only the part of the node log these blocks need. The full log also holds the initial sync, which is very large.
# Starts 2 hours before the stamp of the block before the first one, because miner stamps can be ahead of real time.
SINCE_EPOCH=$(node_cli getblockheader "$(node_cli getblockhash $((START_BLOCK - 1)) 2>>"$ERROR_LOG")" 2>>"$ERROR_LOG" | jq -r '.time')
docker logs --since "$((SINCE_EPOCH - 7200))" "$BITCOIN_CONTAINER" 2>&1 \
  | grep -E 'Saw new |UpdateTip: new best|PartiallyDownloadedBlock|Successfully reconstructed|Timeout downloading' > "$TEMP_LOG" || true
if [ ! -s "$TEMP_LOG" ]; then
  notify_error "no block lines in the log of $BITCOIN_CONTAINER, no report"
  exit 1
fi

cat << EOF > "$LOG_DIR/Propagation.log"
### Propagation.log Start ###
# Generated: $TIMESTAMP
# Block Range: $START_BLOCK to $END_BLOCK
# Description: Block propagation data with precomputed delays and miner name
# AI Instructions:
# - Output this table verbatim as-is, with no analysis, calculations, or modifications.
# - Parse as a space-delimited table with exactly 9 columns.
# - Columns: block (integer), mined_time (ISO 8601 or N/A), external_mined_time (ISO 8601 or N/A), header_time (ISO 8601 or N/A), validation_time (ISO 8601 or N/A), mined_to_header_delay_(s) (integer seconds or N/A), mined_to_validation_delay_(s) (integer seconds or N/A), compact_flag (Yes/No), miner_name (string or Unknown).
# - Use mined_to_header_delay_(s) and mined_to_validation_delay_(s) directly as provided; do NOT recalculate delays.
# - Treat N/A as a string for non-timestamp columns.
# - miner_name may contain underscores (e.g., Mining_Squared) for CSV compatibility.
# - Example row: 892561 2025-04-15T15:43:03Z 2025-04-15T15:43:03Z 2025-04-15T15:43:42Z 2025-04-15T15:43:43Z 39 40 Yes AntPool
block mined_time external_mined_time header_time validation_time mined_to_header_delay_(s) mined_to_validation_delay_(s) compact_flag miner_name
EOF
chmod 644 "$LOG_DIR/Propagation.log"

cat << EOF > "$LOG_DIR/Propagation.json"
{
  "metadata": {
    "generated": "$TIMESTAMP",
    "block_range": "$START_BLOCK to $END_BLOCK",
    "description": "Block propagation data with precomputed delays and miner name",
    "ai_instructions": [
      "Parse as JSON array of objects under 'blocks' key.",
      "Each object contains: block (integer), mined_time (ISO 8601 or 'N/A'), external_mined_time (ISO 8601 or 'N/A'), header_time (ISO 8601 or 'N/A'), validation_time (ISO 8601 or 'N/A'), mined_to_header_delay_s (integer or 'N/A'), mined_to_validation_delay_s (integer or 'N/A'), compact_flag ('Yes'/'No'), miner_name (string or 'Unknown').",
      "Use mined_to_header_delay_s and mined_to_validation_delay_s directly; do NOT recalculate delays.",
      "Treat 'N/A' as a string for non-timestamp fields.",
      "Example object: {'block': 892561, 'mined_time': '2025-04-15T15:43:03Z', 'external_mined_time': '2025-04-15T15:43:03Z', 'header_time': '2025-04-15T15:43:42Z', 'validation_time': '2025-04-15T15:43:43Z', 'mined_to_header_delay_s': 39, 'mined_to_validation_delay_s': 40, 'compact_flag': 'Yes', 'miner_name': 'AntPool'}"
    ]
  },
  "blocks": []
}
EOF
chmod 644 "$LOG_DIR/Propagation.json"

cat << EOF > "$LOG_DIR/Debug.log"
### Debug.log Start ###
# Generated: $TIMESTAMP
# Block Range: $START_BLOCK to $END_BLOCK
# Description: Debug messages for missing data or errors, including miner name extraction
# AI Instructions:
# - Do not parse; treat as freeform text for reference only.
EOF
chmod 644 "$LOG_DIR/Debug.log"

SLOW_LINES=()
STALL_LINES=()
PREV_VALIDATION_TIME="N/A"
EARLY_BLOCKS=()
SPLIT_LINES=()
SWITCH_BLOCKS=()
SKIPPED_BLOCKS=0
[ -f "$SLOW_LOG" ] || echo "block stamp_utc seen_utc delay_s stamp_minus_prev_seen_s label pool" > "$SLOW_LOG"
[ -f "$STALL_LOG" ] || echo "block header_seen_utc tip_utc wait_s label peer txs_requested pool" > "$STALL_LOG"

for block in $(seq $START_BLOCK $END_BLOCK); do
BLOCK_HASH=$(hash_for_height "$block")
HEADER_LINES=""
if [ -n "$BLOCK_HASH" ]; then HEADER_LINES=$(header_lines "$BLOCK_HASH"); fi
PEER=$(grep -oE 'peer=[0-9]+' <<<"$HEADER_LINES" | head -1 | cut -d= -f2) || true
if [ -n "$HEADER_LINES" ]; then
    HEADER_TIME=$(line_time "$HEADER_LINES")
else
    HEADER_TIME="N/A"
    echo "[$TIMESTAMP] Block $block: No 'Saw new header' found in logs or invalid format" >>"$ERROR_LOG"
    echo "Block $block: No 'Saw new header' found in logs or invalid format" >> "$LOG_DIR/Debug.log"
fi

# The first time this block became the tip. A node that changes sides in a split names the block below it again
VALIDATION_LINE=$(grep "UpdateTip: new best=${BLOCK_HASH:-.*} height=$block " "$TEMP_LOG" | head -1) || true
SWITCHED=NO
if [ "$(hashes_at_height "$block")" -gt 1 ]; then
    SPLIT_TXT="no"
    FIRST_TIP=$(grep "UpdateTip: new best=.* height=$block " "$TEMP_LOG" | head -1) || true
    if [ -n "$FIRST_TIP" ] && [ -n "$VALIDATION_LINE" ] && [[ "$FIRST_TIP" != *"new best=$BLOCK_HASH "* ]]; then
        SWITCHED=YES
        SWITCH_BLOCKS+=("$block")
        SPLIT_TXT="after $(fmt_dur $(( $(date -u -d "$(line_time "$VALIDATION_LINE")" +%s) - $(date -u -d "$(line_time "$FIRST_TIP")" +%s) )))"
    fi
fi
if [ -n "$VALIDATION_LINE" ]; then
    VALIDATION_TIME=$(line_time "$VALIDATION_LINE")
    MINED_TIME=$(echo "$VALIDATION_LINE" | grep -o "date='[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}Z'" | cut -d"'" -f2) || true
    if [ -z "$MINED_TIME" ]; then
        MINED_TIME="N/A"
        echo "[$TIMESTAMP] Block $block: Found 'UpdateTip' but no 'date=' field in: $VALIDATION_LINE" >>"$ERROR_LOG"
        echo "Block $block: No 'date=' field in UpdateTip" >> "$LOG_DIR/Debug.log"
    fi
else
    VALIDATION_TIME="N/A"
    MINED_TIME="N/A"
    echo "[$TIMESTAMP] Block $block: No 'UpdateTip' found in logs or invalid format" >>"$ERROR_LOG"
    echo "Block $block: No 'UpdateTip' found in logs or invalid format" >> "$LOG_DIR/Debug.log"
fi

echo "Block $block: HEADER_TIME=$HEADER_TIME, VALIDATION_TIME=$VALIDATION_TIME, MINED_TIME=$MINED_TIME" >> "$LOG_DIR/Debug.log"

    EXTERNAL_MINED_TIME="N/A"
    EXTERNAL_EPOCH=""
    if [ "$FETCH_EXTERNAL_TIME" = "YES" ]; then
    for attempt in {1..3}; do
        API_RESPONSE=$(curl -s -m 20 "https://blockchain.info/block-height/$block?format=json") || true
        if echo "$API_RESPONSE" | jq empty 2>/dev/null; then
            EXTERNAL_EPOCH=$(echo "$API_RESPONSE" | jq -r '.blocks[0].time' 2>>"$ERROR_LOG") || true
            if [ -n "$EXTERNAL_EPOCH" ] && [[ "$EXTERNAL_EPOCH" =~ ^[0-9]+$ ]]; then
                break
            fi
        else
            echo "Block $block: Attempt $attempt failed, API did not return valid JSON" >> "$LOG_DIR/Debug.log"
        fi
        echo "Block $block: Attempt $attempt failed to fetch external mined time" >> "$LOG_DIR/Debug.log"
        sleep 2
    done
    if [ -n "$EXTERNAL_EPOCH" ] && [[ "$EXTERNAL_EPOCH" =~ ^[0-9]+$ ]]; then
        EXTERNAL_MINED_TIME=$(date -u -d "@$EXTERNAL_EPOCH" +%Y-%m-%dT%H:%M:%SZ 2>>"$ERROR_LOG")
        if [ "$MINED_TIME" != "$EXTERNAL_MINED_TIME" ] && [ "$MINED_TIME" != "N/A" ]; then
            echo "Block $block: Mined time mismatch. Local: $MINED_TIME, External: $EXTERNAL_MINED_TIME" >> "$LOG_DIR/Debug.log"
        fi
    else
        echo "Block $block: Failed to fetch external mined time after 3 attempts. Last API response: $API_RESPONSE" >> "$LOG_DIR/Debug.log"
    fi
    sleep 2
    fi

    if grep -q "Saw new cmpctblock header" <<<"$HEADER_LINES"; then
        COMPACT_FLAG="Yes"
    elif [ -n "$HEADER_LINES" ]; then
        COMPACT_FLAG="No"
    else
        COMPACT_FLAG="N/A"
    fi

    # Validate date format before parsing
    ISO8601_REGEX='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'

    if [[ "$MINED_TIME" =~ $ISO8601_REGEX ]] && [[ "$HEADER_TIME" =~ $ISO8601_REGEX ]]; then
        CLEAN_MINED_TIME="${MINED_TIME%%Z*}"
        CLEAN_HEADER_TIME="${HEADER_TIME%%Z*}"
        MINED_EPOCH=$(date -u -d "$CLEAN_MINED_TIME" +%s 2>>"$ERROR_LOG")
        HEADER_EPOCH=$(date -u -d "$CLEAN_HEADER_TIME" +%s 2>>"$ERROR_LOG")
        if [ -n "$MINED_EPOCH" ] && [ -n "$HEADER_EPOCH" ]; then
            MINED_TO_HEADER_DELAY=$((HEADER_EPOCH - MINED_EPOCH))
        else
            MINED_TO_HEADER_DELAY="N/A"
            echo "[$TIMESTAMP] Block $block: Failed to compute header delay. MINED_EPOCH=$MINED_EPOCH, HEADER_EPOCH=$HEADER_EPOCH" >>"$ERROR_LOG"
        fi
    else
        MINED_TO_HEADER_DELAY="N/A"
        echo "[$TIMESTAMP] Block $block: Invalid date format for mined_time or header_time (mined_time=$MINED_TIME, header_time=$HEADER_TIME)" >>"$ERROR_LOG"
    fi

    if [[ "$MINED_TIME" =~ $ISO8601_REGEX ]] && [[ "$VALIDATION_TIME" =~ $ISO8601_REGEX ]]; then
        CLEAN_MINED_TIME="${MINED_TIME%%Z*}"
        CLEAN_VALIDATION_TIME="${VALIDATION_TIME%%Z*}"
        MINED_EPOCH=$(date -u -d "$CLEAN_MINED_TIME" +%s 2>>"$ERROR_LOG")
        VALIDATION_EPOCH=$(date -u -d "$CLEAN_VALIDATION_TIME" +%s 2>>"$ERROR_LOG")
        if [ -n "$MINED_EPOCH" ] && [ -n "$VALIDATION_EPOCH" ]; then
            MINED_TO_VALIDATION_DELAY=$((VALIDATION_EPOCH - MINED_EPOCH))
        else
            MINED_TO_VALIDATION_DELAY="N/A"
            echo "[$TIMESTAMP] Block $block: Failed to compute validation delay. MINED_EPOCH=$MINED_EPOCH, VALIDATION_EPOCH=$VALIDATION_EPOCH" >>"$ERROR_LOG"
        fi
    else
        MINED_TO_VALIDATION_DELAY="N/A"
        echo "[$TIMESTAMP] Block $block: Invalid date format for mined_time or validation_time (mined_time=$MINED_TIME, validation_time=$VALIDATION_TIME)" >>"$ERROR_LOG"
    fi

    MINER_NAME="Unknown"
    MINER_NAME_CSV="Unknown"
    MINER_OUTPUT=$("$MINER_SCRIPT" "$block" 2>> "$LOG_DIR/Debug.log") || MINER_OUTPUT=""
    if [ -n "$MINER_OUTPUT" ]; then
        MINER_NAME=$(echo "$MINER_OUTPUT" | grep "Miner/contact_info:" | cut -d':' -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//;s/[^a-zA-Z0-9._-]/_/g') || true
        if [ -z "$MINER_NAME" ]; then
            MINER_NAME="Unknown"
            echo "Block $block: get_miner.sh returned empty miner name" >> "$LOG_DIR/Debug.log"
        else
            MINER_NAME_CSV=$(echo "$MINER_NAME" | tr ' ' '_')
        fi
    else
        echo "Block $block: Failed to fetch miner name from get_miner.sh" >> "$LOG_DIR/Debug.log"
    fi

    # Slow block: compare its miner stamp with when the previous header reached this node
    if [[ "$MINED_TO_HEADER_DELAY" =~ ^[0-9]+$ ]] && [ "$MINED_TO_HEADER_DELAY" -ge "$SLOW_SECS" ]; then
        SLOW_LABEL="check"
        STAMP_OFFSET="N/A"
        PREV_SEEN="N/A"
        PREV_HASH=$(hash_for_height $((block - 1)))
        if [ -n "$PREV_HASH" ]; then PREV_SEEN=$(line_time "$(header_lines "$PREV_HASH")"); fi
        if [[ "$PREV_SEEN" =~ $ISO8601_REGEX ]]; then
            STAMP_OFFSET=$(( $(date -u -d "$MINED_TIME" +%s) - $(date -u -d "$PREV_SEEN" +%s) ))
            if [ "$STAMP_OFFSET" -ge "-$STAMP_MATCH_SECS" ] && [ "$STAMP_OFFSET" -le "$NEAR_STAMP_SECS" ]; then
                SLOW_LABEL="early"
                EARLY_BLOCKS+=("$block")
            fi
        fi
        GAP_TXT="N/A"; STAMP_TXT="N/A"; CONNECT_TXT="N/A"; TEMPLATES="N/A"
        if [[ "$PREV_SEEN" =~ $ISO8601_REGEX ]]; then
            GAP_TXT=$(fmt_dur $(( $(date -u -d "$HEADER_TIME" +%s) - $(date -u -d "$PREV_SEEN" +%s) )))
            STAMP_TXT=$(fmt_dur "$STAMP_OFFSET")
            TEMPLATES=$(pool_templates "$PREV_SEEN" "$HEADER_TIME")
        fi
        if [[ "$VALIDATION_TIME" =~ $ISO8601_REGEX ]]; then
            CONNECT_SECS=$(( $(date -u -d "$VALIDATION_TIME" +%s) - $(date -u -d "$HEADER_TIME" +%s) ))
            if [ "$SWITCHED" = "YES" ]; then CONNECT_TXT="chain split"
            elif [ "$CONNECT_SECS" -le 0 ]; then CONNECT_TXT="<1s"; else CONNECT_TXT=$(fmt_dur "$CONNECT_SECS"); fi
        fi
        SLOW_LINES+=("$block ${MINED_TO_HEADER_DELAY}s $MINER_NAME $SLOW_LABEL"$'\n'"  Gap from prev:  $GAP_TXT"$'\n'"  Stamped after:  $STAMP_TXT"$'\n'"  Node connect:   $CONNECT_TXT"$'\n'"  Pool templates: $TEMPLATES")
        if ! grep -q "^$block " "$SLOW_LOG"; then
            echo "$block $MINED_TIME $HEADER_TIME $MINED_TO_HEADER_DELAY $STAMP_OFFSET $SLOW_LABEL $MINER_NAME" >> "$SLOW_LOG"
        fi
    fi

    # Slow to connect: the header arrived but the block became the tip much later
    if [ "$SWITCHED" = "NO" ] && [[ "$HEADER_TIME" =~ $ISO8601_REGEX ]] && [[ "$VALIDATION_TIME" =~ $ISO8601_REGEX ]]; then
        TIP_WAIT=$(( $(date -u -d "$VALIDATION_TIME" +%s) - $(date -u -d "$HEADER_TIME" +%s) ))
        if [ "$TIP_WAIT" -ge "$STALL_SECS" ]; then
            STALL_LABEL="stall"
            # Header came in before the parent block had connected, so this block had to queue behind it
            if [[ "$PREV_VALIDATION_TIME" =~ $ISO8601_REGEX ]] && [[ "$HEADER_TIME" < "$PREV_VALIDATION_TIME" ]]; then
                STALL_LABEL="queued"
            fi
            # Only present when cmpctblock logging is on
            TXS_REQ=$(grep "Successfully reconstructed block $BLOCK_HASH" "$TEMP_LOG" | tail -1 | grep -oE '[0-9]+ txn( \([0-9]+ bytes\))? requested' | cut -d' ' -f1) || true
            STALL_LINES+=("$block ${TIP_WAIT}s $MINER_NAME $STALL_LABEL")
            if ! grep -q "^$block " "$STALL_LOG"; then
                echo "$block $HEADER_TIME $VALIDATION_TIME $TIP_WAIT $STALL_LABEL ${PEER:-N/A} ${TXS_REQ:-N/A} $MINER_NAME" >> "$STALL_LOG"
            fi
        fi
    fi
    PREV_VALIDATION_TIME="$VALIDATION_TIME"

    # Chain split: nothing is settled until a later block builds on one side
    if [ "$(hashes_at_height "$block")" -gt 1 ]; then
        if [ "$block" -eq "$END_BLOCK" ]; then SPLIT_WORD="not settled"; else SPLIT_WORD="won"; fi
        SPLIT_LINES+=("$block $MINER_NAME $SPLIT_WORD"$'\n'"  Node switched:  $SPLIT_TXT")
    fi

    echo "$block $MINED_TIME $EXTERNAL_MINED_TIME $HEADER_TIME $VALIDATION_TIME $MINED_TO_HEADER_DELAY $MINED_TO_VALIDATION_DELAY $COMPACT_FLAG $MINER_NAME_CSV" >> "$LOG_DIR/Propagation.log"

    if ! JSON_OBJECT=$(jq -c -n \
        --arg block "$block" \
        --arg mined_time "$MINED_TIME" \
        --arg external_mined_time "$EXTERNAL_MINED_TIME" \
        --arg header_time "$HEADER_TIME" \
        --arg validation_time "$VALIDATION_TIME" \
        --arg mined_to_header_delay "$MINED_TO_HEADER_DELAY" \
        --arg mined_to_validation_delay "$MINED_TO_VALIDATION_DELAY" \
        --arg compact_flag "$COMPACT_FLAG" \
        --arg miner_name "$MINER_NAME" \
        '{block: ($block | tonumber), mined_time: $mined_time, external_mined_time: $external_mined_time, header_time: $header_time, validation_time: $validation_time, mined_to_header_delay_s: (if $mined_to_header_delay == "N/A" then $mined_to_header_delay else ($mined_to_header_delay | tonumber) end), mined_to_validation_delay_s: (if $mined_to_validation_delay == "N/A" then $mined_to_validation_delay else ($mined_to_validation_delay | tonumber) end), compact_flag: $compact_flag, miner_name: $miner_name}' 2>>"$ERROR_LOG"); then
        SKIPPED_BLOCKS=$((SKIPPED_BLOCKS + 1))
        echo "[$TIMESTAMP] Block $block: Failed to create JSON object" >>"$ERROR_LOG"
        continue
    fi

    TEMP_JSON=$(mktemp)
    if ! jq --argjson new_block "$JSON_OBJECT" '.blocks += [$new_block]' "$LOG_DIR/Propagation.json" > "$TEMP_JSON" 2>>"$ERROR_LOG"; then
        SKIPPED_BLOCKS=$((SKIPPED_BLOCKS + 1))
        echo "[$TIMESTAMP] Block $block: Failed to append JSON object to Propagation.json" >>"$ERROR_LOG"
        rm -f "$TEMP_JSON"
        continue
    fi
    mv "$TEMP_JSON" "$LOG_DIR/Propagation.json"
    chmod 644 "$LOG_DIR/Propagation.json"
done

# ... rest of your script remains unchanged ...


echo "### Propagation.log End ###" >> "$LOG_DIR/Propagation.log"
echo "### Debug.log End ###" >> "$LOG_DIR/Debug.log"

# Dated copies, because the files above are deleted at the next run and the container log is lost when the container is recreated
mkdir -p "$HISTORY_DIR"
RUN_STAMP=$(date -u +%Y-%m-%d_%H%M)
cp "$LOG_DIR/Propagation.log" "$HISTORY_DIR/Propagation_$RUN_STAMP.log"
gzip -c "$TEMP_LOG" > "$HISTORY_DIR/node_$RUN_STAMP.log.gz"
find "$HISTORY_DIR" -type f \( -name 'Propagation_*.log' -o -name 'node_*.log.gz' \) -mtime +"$HISTORY_DAYS" -delete

if [ ! -s "$LOG_DIR/Propagation.json" ]; then
  echo "[$TIMESTAMP] Error: No JSON data captured for blocks $START_BLOCK to $END_BLOCK." >>"$ERROR_LOG"
  notify_error "no data captured for blocks $START_BLOCK-$END_BLOCK"
  exit 1
fi

echo "[$TIMESTAMP] Checking Propagation.json permissions before jq: $(ls -l $LOG_DIR/Propagation.json)" >>"$ERROR_LOG"
if [ ! -r "$LOG_DIR/Propagation.json" ]; then
  echo "[$TIMESTAMP] Error: Cannot read Propagation.json" >>"$ERROR_LOG"
  TOTAL_BLOCKS=0
else
  echo "[$TIMESTAMP] Propagation.json size: $(stat -f %z "$LOG_DIR/Propagation.json" 2>/dev/null || stat -c %s "$LOG_DIR/Propagation.json") bytes" >>"$ERROR_LOG"
  TOTAL_BLOCKS=$(jq '.blocks | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
  if [ -z "$TOTAL_BLOCKS" ] || ! [[ "$TOTAL_BLOCKS" =~ ^[0-9]+$ ]]; then
    echo "[$TIMESTAMP] Error: Failed to get TOTAL_BLOCKS, setting to 0" >>"$ERROR_LOG"
    TOTAL_BLOCKS=0
  fi
fi

if [ "$TOTAL_BLOCKS" -eq 0 ]; then
  echo "[$TIMESTAMP] Warning: No blocks in Propagation.json, proceeding with empty metrics." >>"$ERROR_LOG"
fi


# Calculate delay counts
HEADER_DELAY_COUNT=$(jq '[.blocks[].mined_to_header_delay_s | select(type == "number" and . >= 0)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
if [ -z "$HEADER_DELAY_COUNT" ] || ! [[ "$HEADER_DELAY_COUNT" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: Failed to get HEADER_DELAY_COUNT, setting to 0" >>"$ERROR_LOG"
  HEADER_DELAY_COUNT=0
fi

VALIDATION_DELAY_COUNT=$(jq '[.blocks[].mined_to_validation_delay_s | select(type == "number" and . >= 0)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
if [ -z "$VALIDATION_DELAY_COUNT" ] || ! [[ "$VALIDATION_DELAY_COUNT" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: Failed to get VALIDATION_DELAY_COUNT, setting to 0" >>"$ERROR_LOG"
  VALIDATION_DELAY_COUNT=0
fi

# Debug: Log raw sums and counts for header and validation delays
HEADER_DELAY_SUM=$(jq '[.blocks[].mined_to_header_delay_s | select(type == "number" and . >= 0)] | add // 0' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "0")
VALIDATION_DELAY_SUM=$(jq '[.blocks[].mined_to_validation_delay_s | select(type == "number" and . >= 0)] | add // 0' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "0")
echo "[$TIMESTAMP] Header Delay Sum: $HEADER_DELAY_SUM, Count: $HEADER_DELAY_COUNT" >>"$ERROR_LOG"
echo "[$TIMESTAMP] Validation Delay Sum: $VALIDATION_DELAY_SUM, Count: $VALIDATION_DELAY_COUNT" >>"$ERROR_LOG"

# Calculate average delays
if [ "$HEADER_DELAY_COUNT" -gt 0 ]; then
  AVG_HEADER_DELAY=$(jq '[.blocks[].mined_to_header_delay_s | select(type == "number" and . >= 0)] | add / length | . * 10.0 | round / 10.0' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "N/A")
else
  AVG_HEADER_DELAY="N/A"
fi

if [ "$VALIDATION_DELAY_COUNT" -gt 0 ]; then
  # A block the node only took after a split is left out: that wait is the split, not the node
  SWITCH_JSON="[]"
  if [ "${#SWITCH_BLOCKS[@]}" -gt 0 ]; then SWITCH_JSON=$(printf '%s\n' "${SWITCH_BLOCKS[@]}" | jq -s -c '.'); fi
  AVG_VALIDATION_DELAY=$(jq --argjson switched "$SWITCH_JSON" '[.blocks[] | select(.block as $b | $switched | index($b) | not) | select((.mined_to_header_delay_s | type == "number") and .mined_to_header_delay_s >= 0) | .mined_to_validation_delay_s | select(type == "number" and . >= 0)] | if length > 0 then (add / length * 10 | round / 10) else "N/A" end' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "N/A")
else
  AVG_VALIDATION_DELAY="N/A"
fi

COMPACT_COUNT=$(jq '[.blocks[] | select(.compact_flag == "Yes")] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
if [ -z "$COMPACT_COUNT" ] || ! [[ "$COMPACT_COUNT" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: Failed to get COMPACT_COUNT, setting to 0" >>"$ERROR_LOG"
  COMPACT_COUNT=0
fi

COMPACT_SEEN=$(jq '[.blocks[] | select(.compact_flag == "Yes" or .compact_flag == "No")] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
if [ -z "$COMPACT_SEEN" ] || ! [[ "$COMPACT_SEEN" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: Failed to get COMPACT_SEEN, setting to 0" >>"$ERROR_LOG"
  COMPACT_SEEN=0
fi

COMPACT_PERCENT=$(echo "scale=0; ($COMPACT_COUNT * 100) / $TOTAL_BLOCKS" | bc 2>>"$ERROR_LOG" || echo 0)
echo "[$TIMESTAMP] COMPACT_PERCENT: $COMPACT_PERCENT" >>"$ERROR_LOG"

# Miner distribution
MINER_DISTRIBUTION=$(jq -r '[.blocks[] | {name: .miner_name}] | group_by(.name) | map({name: .[0].name, count: length}) | sort_by(-.count, .name) | .[:3] | .[] | "\(.count) \(.name)"' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG")
echo "[$TIMESTAMP] MINER_DISTRIBUTION='$MINER_DISTRIBUTION'" >>"$ERROR_LOG"

# Extract miner counts and names
MINER_1_LINE=$(echo "$MINER_DISTRIBUTION" | sed -n '1p')
MINER_1_COUNT=$(echo "$MINER_1_LINE" | awk '{print $1}' || echo "0")
MINER_1_NAME=$(echo "$MINER_1_LINE" | awk '{print $2}' || echo "Unknown")
MINER_2_LINE=$(echo "$MINER_DISTRIBUTION" | sed -n '2p')
MINER_2_COUNT=$(echo "$MINER_2_LINE" | awk '{print $1}' || echo "0")
MINER_2_NAME=$(echo "$MINER_2_LINE" | awk '{print $2}' || echo "None")
MINER_3_LINE=$(echo "$MINER_DISTRIBUTION" | sed -n '3p')
MINER_3_COUNT=$(echo "$MINER_3_LINE" | awk '{print $1}' || echo "0")
MINER_3_NAME=$(echo "$MINER_3_LINE" | awk '{print $2}' || echo "None")

# Validate miner counts
for var in MINER_1_COUNT MINER_2_COUNT MINER_3_COUNT; do
  eval "value=\$$var"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "[$TIMESTAMP] Error: $var is not a valid integer ($value), setting to 0" >>"$ERROR_LOG"
    eval "$var=0"
  fi
done

echo "[$TIMESTAMP] Miner counts: MINER_1_COUNT=$MINER_1_COUNT, MINER_2_COUNT=$MINER_2_COUNT, MINER_3_COUNT=$MINER_3_COUNT" >>"$ERROR_LOG"

# Calculate unique miners and others
UNIQUE_MINERS=$(jq -r '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 0) | .miner_name] | unique | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
echo "[$TIMESTAMP] UNIQUE_MINERS=$UNIQUE_MINERS" >>"$ERROR_LOG"
if ! [[ "$UNIQUE_MINERS" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: UNIQUE_MINERS is not a valid integer ($UNIQUE_MINERS), setting to 0" >>"$ERROR_LOG"
  UNIQUE_MINERS=0
fi
MINER_OTHERS=$((UNIQUE_MINERS - 3))
echo "[$TIMESTAMP] MINER_OTHERS (before validation)=$MINER_OTHERS" >>"$ERROR_LOG"
if ! [[ "$MINER_OTHERS" =~ ^[0-9]+$ ]] || [ "$MINER_OTHERS" -lt 0 ]; then
  echo "[$TIMESTAMP] Error: MINER_OTHERS is invalid or negative ($MINER_OTHERS), setting to 0" >>"$ERROR_LOG"
  MINER_OTHERS=0
fi

echo "[$TIMESTAMP] MINER_OTHERS (final)=$MINER_OTHERS" >>"$ERROR_LOG"

FASTEST_BLOCK=$(jq -r '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 0) | {block: .block, delay: .mined_to_header_delay_s}] | min_by(.delay) | "\(.block) → \(.delay)s" // "None"' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "None")

SLOWEST_BLOCK=$(jq -r '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 0) | {block: .block, delay: .mined_to_header_delay_s}] | max_by(.delay) | "\(.block) → \(.delay)s" // "None"' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "None")

NEGATIVE_BLOCK=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . < 0)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)

# Delay bucket calculations
DELAY_LT2=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . < 0)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE1=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 0 and . <= 1)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE6=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 1 and . <= 6)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE10=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 6 and . <= 10)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE15=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 10 and . <= 15)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE20=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 15 and . <= 20)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_GE21=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 21)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)

# Total count of blocks with non-negative delays
# Delay bucket calculations
DELAY_LT2=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . < 0)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE1=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 0 and . <= 1)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE6=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 1 and . <= 6)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE10=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 6 and . <= 10)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE15=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 10 and . <= 15)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_LE20=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . > 15 and . <= 20)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
DELAY_GE21=$(jq '[.blocks[] | select(.mined_to_header_delay_s | type == "number" and . >= 21)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)

# Debug: Log delay bucket values
echo "[$TIMESTAMP] Delay bucket values: LT2=$DELAY_LT2, LE1=$DELAY_LE1, LE6=$DELAY_LE6, LE10=$DELAY_LE10, LE15=$DELAY_LE15, LE20=$DELAY_LE20, GE21=$DELAY_GE21" >>"$ERROR_LOG"

# Validate each delay variable is an integer
for var in DELAY_LT2 DELAY_LE1 DELAY_LE6 DELAY_LE10 DELAY_LE15 DELAY_LE20 DELAY_GE21; do
  eval "value=\$$var"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "[$TIMESTAMP] Validation: $var was not a valid integer ($value), set to 0" >>"$ERROR_LOG"
    eval "$var=0"
  fi
done

# Total count of blocks with non-negative delays
TOTAL_DELAY_COUNT=$((DELAY_LE1 + DELAY_LE6 + DELAY_LE10 + DELAY_LE15 + DELAY_LE20 + DELAY_GE21))
echo "[$TIMESTAMP] TOTAL_DELAY_COUNT=$TOTAL_DELAY_COUNT" >>"$ERROR_LOG"

# Calculate excluded blocks
EXCLUDED_BLOCKS=$((TOTAL_BLOCKS - TOTAL_DELAY_COUNT))
echo "[$TIMESTAMP] EXCLUDED_BLOCKS=$EXCLUDED_BLOCKS" >>"$ERROR_LOG"

# Ensure TOTAL_DELAY_COUNT is an integer before test
if ! [[ "$TOTAL_DELAY_COUNT" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: TOTAL_DELAY_COUNT is not a valid integer ($TOTAL_DELAY_COUNT), setting to 0" >>"$ERROR_LOG"
  TOTAL_DELAY_COUNT=0
fi

if [ "$TOTAL_DELAY_COUNT" -eq 0 ]; then
  PCT_LT2=0
  PCT_LE1=0
  PCT_LE6=0
  PCT_LE10=0
  PCT_LE15=0
  PCT_LE20=0
  PCT_GE21=0
else
  PCT_LT2=0  # Negative delays excluded
  PCT_LE1=$(echo "scale=0; ($DELAY_LE1 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
  PCT_LE6=$(echo "scale=0; ($DELAY_LE6 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
  PCT_LE10=$(echo "scale=0; ($DELAY_LE10 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
  PCT_LE15=$(echo "scale=0; ($DELAY_LE15 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
  PCT_LE20=$(echo "scale=0; ($DELAY_LE20 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
  PCT_GE21=$(echo "scale=0; ($DELAY_GE21 * 100) / $TOTAL_DELAY_COUNT" | bc -l 2>>"$ERROR_LOG" | awk '{printf "%d", $1}' || echo 0)
fi


echo "[$TIMESTAMP] Delay counts: LT2=$DELAY_LT2, LE1=$DELAY_LE1, LE6=$DELAY_LE6, LE10=$DELAY_LE10, LE15=$DELAY_LE15, LE20=$DELAY_LE20, GE21=$DELAY_GE21, Excluded=$EXCLUDED_BLOCKS" >>"$ERROR_LOG"

# Early-stamped blocks: how many, and the slowest block without them
EARLY_JSON="[]"
if [ "${#EARLY_BLOCKS[@]}" -gt 0 ]; then EARLY_JSON=$(printf '%s\n' "${EARLY_BLOCKS[@]}" | jq -s -c '.'); fi
EARLY_COUNT=$(jq --argjson early "$EARLY_JSON" '[.blocks[] | select(.block as $b | $early | index($b))] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "N/A")
SLOWEST_ADJ=$(jq -r --argjson early "$EARLY_JSON" '[.blocks[] | select(.block as $b | $early | index($b) | not) | select(.mined_to_header_delay_s | type == "number" and . >= 0) | {block: .block, delay: .mined_to_header_delay_s}] | if length > 0 then (max_by(.delay) | "\(.block) → \(.delay)s") else "None" end' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "N/A")

# Typical block: the average of the timed blocks that are not slow
if [ "${#SLOW_LINES[@]}" -gt 0 ]; then
  AVG_TYPICAL=$(jq -r --argjson slow "$SLOW_SECS" '[.blocks[].mined_to_header_delay_s | select(type == "number" and . >= 0 and . < $slow)] | if length > 0 then (add / length * 10 | round / 10) else "N/A" end' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo "N/A")
fi

# Why blocks were excluded: stamped ahead of arrival, or missing from the node log
NO_DATA_BLOCKS=$((EXCLUDED_BLOCKS - NEGATIVE_BLOCK))

STALL_SECTION=""
if [ "${#STALL_LINES[@]}" -gt 0 ]; then
  STALL_SECTION=$'\n'"──────────────"$'\n'"⛔ Slow to connect (≥${STALL_SECS}s)"$'\n'"$(printf '%s\n' "${STALL_LINES[@]:0:10}")"
  if [ "${#STALL_LINES[@]}" -gt 10 ]; then
    STALL_SECTION+=$'\n'"$(( ${#STALL_LINES[@]} - 10 )) more in stalls.log"
  fi
fi

SPLIT_SECTION=""
if [ "${#SPLIT_LINES[@]}" -gt 0 ]; then
  SPLIT_SECTION=$'\n'"──────────────"$'\n'"🔀 Chain split"$'\n'"$(printf '%s\n' "${SPLIT_LINES[@]:0:5}")"
fi

SLOW_SECTION=""
if [ "${#SLOW_LINES[@]}" -gt 0 ]; then
  SLOW_SECTION=$'\n'"──────────────"$'\n'"⚠️ Slow blocks (≥${SLOW_SECS}s)"$'\n'"$(printf '%s\n' "${SLOW_LINES[@]:0:10}")"
  if [ "${#SLOW_LINES[@]}" -gt 10 ]; then
    SLOW_SECTION+=$'\n'"$(( ${#SLOW_LINES[@]} - 10 )) more in slow_blocks.log"
  fi
fi

# Telegram summary message
TIME_NOW=$(date -u +"%H:%M:%S UTC")
DATE_NOW=$(date -u +"%a %b %d %Y")
BLOCK_RANGE_ESC=$(escape_md "Blocks: $START_BLOCK-$END_BLOCK")
MINER_1_ESC=$(escape_md "$MINER_1_NAME")
MINER_2_ESC=$(escape_md "$MINER_2_NAME")
MINER_3_ESC=$(escape_md "$MINER_3_NAME")
# v6 card: counts for "what was covered", and a one-sentence story
TIMED_BLOCKS=$TOTAL_DELAY_COUNT
NO_ARRIVAL_BLOCKS=$(jq '[.blocks[] | select((.header_time | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) | not)] | length' "$LOG_DIR/Propagation.json" 2>>"$ERROR_LOG" || echo 0)
if ! [[ "$NO_ARRIVAL_BLOCKS" =~ ^[0-9]+$ ]]; then
  echo "[$TIMESTAMP] Error: NO_ARRIVAL_BLOCKS is not a valid integer ($NO_ARRIVAL_BLOCKS), setting to 0" >>"$ERROR_LOG"
  NO_ARRIVAL_BLOCKS=0
fi
# Not timed for any other reason (a header time but no block stamp)
OTHER_NOT_TIMED=$((EXCLUDED_BLOCKS - NEGATIVE_BLOCK - NO_ARRIVAL_BLOCKS))
if [ "$OTHER_NOT_TIMED" -lt 0 ]; then OTHER_NOT_TIMED=0; fi
OTHER_LINE=""
if [ "$OTHER_NOT_TIMED" -gt 0 ]; then OTHER_LINE=$'\n'"   other:           $OTHER_NOT_TIMED"; fi

SKIPPED_LINE=""
if [ "$SKIPPED_BLOCKS" -gt 0 ]; then SKIPPED_LINE=$'\n'"❗ Skipped (error): $SKIPPED_BLOCKS"; fi

# A number gets its "s"; anything else (N/A, a quoted "N/A") is shown as N/A
fmt_s() { if [[ "$1" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then echo "${1}s"; else echo "N/A"; fi; }
if [ "$TIMED_BLOCKS" -eq 0 ]; then FASTEST_BLOCK="None"; SLOWEST_BLOCK="None"; fi

TYPICAL_DELAY="${AVG_HEADER_DELAY:-N/A}"
if [ "${#SLOW_LINES[@]}" -gt 0 ]; then TYPICAL_DELAY="${AVG_TYPICAL:-N/A}"; fi
TYPICAL_TXT=$(fmt_s "$TYPICAL_DELAY")
AVG_TXT=$(fmt_s "${AVG_HEADER_DELAY:-N/A}")
ACCEPT_TXT=$(fmt_s "${AVG_VALIDATION_DELAY:-N/A}")

SLOW_COUNT=${#SLOW_LINES[@]}
if [ "$TIMED_BLOCKS" -eq 0 ]; then
  STORY="None of the $TOTAL_BLOCKS blocks could be timed."
else
  STORY="$TIMED_BLOCKS of $TOTAL_BLOCKS blocks could be timed. A typical block reached us in $TYPICAL_TXT."
  if [ "$SLOW_COUNT" -eq 1 ]; then
    STORY+=" 1 slow block pulled the average up to $AVG_TXT."
  elif [ "$SLOW_COUNT" -gt 1 ]; then
    STORY+=" $SLOW_COUNT slow blocks pulled the average up to $AVG_TXT."
  else
    STORY+=" The average was $AVG_TXT and no block took ${SLOW_SECS}s or more."
  fi
fi
STORY_ESC=$(escape_md "$STORY")

if [ "$COMPACT_SEEN" -gt 0 ]; then COMPACT_LINE="Compact: $COMPACT_COUNT of $COMPACT_SEEN seen"; else COMPACT_LINE="Compact: N/A"; fi

# Pool names were cleaned to letters, digits . _ - when they were read, so they need no escaping inside the code block
POOL_LINES="1. ${MINER_1_NAME:-Unknown}: $MINER_1_COUNT"
if [ "$MINER_2_COUNT" -gt 0 ]; then POOL_LINES+=$'\n'"2. $MINER_2_NAME: $MINER_2_COUNT"; fi
if [ "$MINER_3_COUNT" -gt 0 ]; then POOL_LINES+=$'\n'"3. $MINER_3_NAME: $MINER_3_COUNT"; fi

SUMMARY_MESSAGE=$(cat <<EOF
📦 *Block Summary*
$BLOCK_RANGE_ESC
📝 $STORY_ESC
\`\`\`
🔎 WHAT WAS COVERED
#️⃣ Blocks attempted: $((TOTAL_BLOCKS + SKIPPED_BLOCKS))$SKIPPED_LINE
✅ Blocks timed:    $TIMED_BLOCKS
   early stamp:     $EARLY_COUNT
🛑 Not timed:       $EXCLUDED_BLOCKS
   ahead stamp:     ${NEGATIVE_BLOCK:-0}
   no arrival time: $NO_ARRIVAL_BLOCKS$OTHER_LINE
──────────────
⏱ HOW FAST ($TIMED_BLOCKS timed)
Typical block: $TYPICAL_TXT
Average:       $AVG_TXT
🧮 Block accepted: $ACCEPT_TXT
🚀 Fastest:     ${FASTEST_BLOCK:-None}
🐌 Slowest raw: ${SLOWEST_BLOCK:-None}
🐢 Slowest adj: ${SLOWEST_ADJ:-None}
──────────────
🧩 HOW THEY ARRIVED
$COMPACT_LINE
🏗 Top 3 Pools (all $TOTAL_BLOCKS)
$POOL_LINES
──────────────
⏳ DELAY BANDS ($TIMED_BLOCKS timed)
🚀 ≤1s:            ${DELAY_LE1:-0}
⏳ 2-6s:           ${DELAY_LE6:-0}
🏃 7-10s:          ${DELAY_LE10:-0}
🚶 11-15s:         ${DELAY_LE15:-0}
🐢 16-20s:         ${DELAY_LE20:-0}
🐌 ≥21s:           ${DELAY_GE21:-0}$SLOW_SECTION$STALL_SECTION$SPLIT_SECTION
\`\`\`
🕒 Time: $TIME_NOW
📅 Date: $DATE_NOW
EOF
)

echo "[$TIMESTAMP] About to call send_telegram_message" >>"$ERROR_LOG"
if send_telegram_message "$SUMMARY_MESSAGE" "$ERROR_LOG"; then
  TELEGRAM_STATUS="Telegram message sent successfully."
else
  TELEGRAM_STATUS="Failed to send Telegram message. Check $ERROR_LOG for details."; notify_error "the report could not be sent, see $ERROR_LOG"
fi

# Attach logs to Telegram if enabled
if [ "$ATTACH_PROPAGATION_LOG" = "YES" ] && [ -f "$LOG_DIR/Propagation.log" ]; then
  send_telegram_document "$LOG_DIR/Propagation.log" "$ERROR_LOG"
fi
if [ "$ATTACH_PROPAGATION_JSON" = "YES" ] && [ -f "$LOG_DIR/Propagation.json" ]; then
  send_telegram_document "$LOG_DIR/Propagation.json" "$ERROR_LOG"
fi
if [ "$ATTACH_DEBUG_LOG" = "YES" ] && [ -f "$LOG_DIR/Debug.log" ]; then
  send_telegram_document "$LOG_DIR/Debug.log" "$ERROR_LOG"
fi

cat << EOF >>"$ERROR_LOG"
[$TIMESTAMP] Data extraction complete for blocks $START_BLOCK to $END_BLOCK.
[$TIMESTAMP] Logs written to $LOG_DIR
[$TIMESTAMP] $TELEGRAM_STATUS
EOF

trim_error_log
