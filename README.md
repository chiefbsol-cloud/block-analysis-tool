# block-analysis-tool
A tool for analysing Bitcoin block propagation delays and miner information. Overview of findings are sent to Telegram with detailed CSV and JSON available. 
- **Current version (29 Dec 2026): block_delayv10.sh with get_minerv10.sh**, written for Bitcoin Core in Umbrel's Bitcoin Node app. See "what's new in v10" and the v9, v8 and v7 sections below. For Bitcoin Knots 28-1.4 the tested route is still v4 with get_minerv3.sh.
- block_delayv4.sh and get_minerv3.sh are now compatible with Bitcoin Knots v28-1.4. The v4 & 3 are not backwards compatible with previous versions of Bitcoin Knots.
For previous versions of Bitcoin Knots use block_delayv2.sh and get_miner.sh.
# Block Analysis Tool 📊

![GitHub License](https://img.shields.io/github/license/<your-username>/block-analysis-tool?color=blue)
![Language](https://img.shields.io/badge/language-Bash-green)
![Status](https://img.shields.io/badge/status-active-brightgreen)

A Bash-based utility for analyzing **Bitcoin block propagation delays** and extracting **miner information** from coinbase scripts. Tailored for **Bitcoin Knots** on Umbrel (Docker), it supports Bitcoin Core setups and provides detailed CSV/JSON reports, debug logs, and Telegram summaries for real-time monitoring.

This script has been tested on a DIY Raspberry Pi 5 (8GB) running Umbrel, ensuring compatibility with lightweight Linux environments.

**An updated v2, v3, V4  of the script corrects: Average Calculation | Block Delays are now expressed as number of Blocks | Negative times are now excluded from calculations and such blocks are counted.**

**Disclaimer**: Use this script at your own risk. The authors assume no liability for any issues arising from its use. Ensure you understand the script’s functionality and test it thoroughly before deployment.

Block delay script: what's new in v4

Sometimes my report shows a block arriving minutes late. The script measures delay as the time my node saw the block minus the time the miner stamped on it, so an old stamp can look like a slow network.

For example, block 980086 showed 404s on 14 December. My node log suggests it wasn't behind, and the stamp matched the exact second the previous block reached my node.

This update:

Lists blocks delayed 60s or more, with the pool
Tags each as "old-stamp" (stamped within 2s of the previous block arriving) or "check"
Adds a second average without the old-stamp blocks
Keeps a running list in slow_blocks.log
Stops a failed pool lookup reusing the previous pool's name

My working theory is that some stamps record when work was issued, not when the block was found. I only have two examples, so treat it as a theory.

## Block delay script: what's new in v10 (29 Dec 2026)

Files: `block_delayv10.sh` and `get_minerv10.sh`. Keep both in the same folder.

- **Chain split section.** Sometimes two pools find a block at the same height. If your node's log names both, the message shows the height, the pool whose block won, and whether your node had to switch sides:

```
🔀 Chain split
982106 Foundry_USA won
  Node switched:  after 39m14s
```

  `no` means your node was on the winning side from the start. `not settled` means the split is at the newest block, so either side can still win.
- **No false "Slow to connect".** When a node switches sides it steps back one block and logs that block as the tip a second time. v9 read the second line and reported a long wait. v10 uses the first one.
- The time a node spent on the losing side is left out of "Block accepted".
- "Top pools" is now "Top 3 Pools".

Tested: v9 and v10 gave the same tables and the same message, apart from the new heading, on simulated logs without a split. Four kinds of split were replayed. A 180-block run on a Raspberry Pi 5 with Bitcoin Core 32.1 on Umbrel showed the real split at block 982106 on 29 Dec 2026.

`get_minerv10.sh` works the same as get_minerv9.sh; only two comment lines differ.

Setup: follow the v6 steps below, using the v10 file names. The Telegram placeholders are on lines 50 and 51 of block_delayv10.sh. Never commit your real values. About 144 blocks arrive a day, so a daily run needs about 180 to avoid gaps.

To check that your copy matches this repository, run the commands below. Expected: `c544f31364892bb8` for block_delayv10.sh (902 lines) and `33a8e83145e0e24d` for get_minerv10.sh (96 lines).

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv10.sh | sha256sum | cut -c1-16
sha256sum get_minerv10.sh | cut -c1-16
```

## Block delay script: what's new in v9 (26 Dec 2026)

Files: `block_delayv9.sh` and `get_minerv9.sh`. Keep both in the same folder. This version makes the message clearer about miner timestamps. The averages and delay bands are worked out as before.

| On the message | Meaning |
|------|---------|
| early stamp | Slow blocks (60 s or more) stamped close to when your node saw the previous block. The delay is then mostly the time taken to find the block |
| ahead stamp | Blocks stamped later than when your node saw them. They cannot be timed. Called "stamp ahead" before v9 |
| Slowest raw | The slowest timed block, early stamps included |
| Slowest adj | The slowest timed block, early stamps left out |

- In the slow block list, `early` replaces `old-stamp` and `near-stamp`. It means stamped from 2 s before to 30 s after your node saw the previous header (the limit was 20 s). `check` marks any other slow block. To change the limits, edit `STAMP_MATCH_SECS` and `NEAR_STAMP_SECS` near the top of block_delayv9.sh.
- `slow_blocks.log` uses the new labels for new entries. Older entries keep theirs.

"Slowest adj" is a guide, not an exact delivery time. It still relies on the miner's timestamp, and a block that was both stamped early and delivered late is left out of it. That block still shows in "Slowest raw" or in the slow block list.

Tested: v8 and v9 gave the same tables and averages on a simulated node, and the 30 s and 2 s limits were checked there. A 100-block run on a Raspberry Pi 5 with Bitcoin Core 32.1 on Umbrel worked on 26 Dec 2026.

`get_minerv9.sh` works the same as get_minerv8.sh; only two comment lines differ.

Setup: follow the v6 steps below, using the v9 file names. The Telegram placeholders are on lines 48 and 49 of block_delayv9.sh. Never commit your real values.

To check that your copy matches this repository, run the commands below. Expected: `d3abf25d680260a8` for block_delayv9.sh (866 lines) and `173a27252e8345dc` for get_minerv9.sh (96 lines).

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv9.sh | sha256sum | cut -c1-16
sha256sum get_minerv9.sh | cut -c1-16
```

## Block delay script: what's new in v8 (24 Dec 2026)

Files: `block_delayv8.sh` and `get_minerv8.sh`. Keep both in the same folder. This is a maintenance release: the report and its figures are the same as v7.

- If the data for one block cannot be written, that block is skipped and the report is still sent. The message then shows a `Skipped (error)` line with the count. In v7 this ended the run with an error message and no report.
- `error.log` no longer gets a copy of the block data on every run. Once it is larger than about 1 MB it is cut to its newest 5,000 lines. To change this, edit `ERROR_LOG_MAX_BYTES` and `ERROR_LOG_KEEP_LINES` near the top of block_delayv8.sh.
- `Propagation.log`, `Propagation.json` and `Debug.log` are no longer emptied just after being written, which v7 did about every 14 days.

Before the first run: if your `error.log` is already over 1 MB, copy it first if you want to keep the older lines.

Tested: v7 and v8 gave the same message and tables on a simulated node, where the skip and trim steps were also checked. A 100-block run on a Raspberry Pi 5 with Bitcoin Core 32.1 on Umbrel worked. The skip and trim steps have not been seen on a live node.

`get_minerv8.sh` works the same as get_minerv7.sh; only two comment lines differ.

Setup: follow the v6 steps below, using the v8 file names. The Telegram placeholders are on lines 46 and 47 of block_delayv8.sh. Never commit your real values.

To check that your copy matches this repository, run the commands below. Expected: `6dc6869b940bfe5d` for block_delayv8.sh (866 lines) and `cf18a8d70d09696d` for get_minerv8.sh (96 lines).

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv8.sh | sha256sum | cut -c1-16
sha256sum get_minerv8.sh | cut -c1-16
```

## Block delay script: what's new in v7 (23 Dec 2026)

Files: `block_delayv7.sh` and `get_minerv7.sh`. Keep both in the same folder. The aim is that the Telegram message explains a slow block without logging in to the node.

Each slow block (60 s or more) now has four lines under it:

| Line | Meaning |
|------|---------|
| Gap from prev | Time between your node seeing the previous block's header and this one |
| Stamped after | The miner's timestamp, measured from when your node saw the previous header (negative if stamped before) |
| Node connect | Time from header arrival to the block becoming the chain tip (`<1s` if the same second) |
| Pool templates | Number of `getblocktemplate` lines in the Public Pool server log during the gap |

The template count is read from the Public Pool container `public-pool_server_1`. If yours has another name, set `POOL_CONTAINER` near the top of block_delayv7.sh or as an environment variable. It shows `N/A` if the log cannot be read, or if the container was created after the gap began. A line also shows `N/A` if the node log does not hold the time it needs.

A long gap with a normal "Stamped after", a quick connect and a steady run of templates does not point to a fault on your node. The card cannot show when the miner actually found the block, or whether your miners received the new work.

`get_minerv7.sh` works the same as get_minerv6.sh; only two comment lines differ.

Setup: follow the v6 steps below, using the v7 file names. The Telegram placeholders are on lines 44 and 45 of block_delayv7.sh. Never commit your real values.

To check that your copy matches this repository, run the commands below. Expected: `92ff0505b1ff67b2` for block_delayv7.sh (892 lines) and `ef7c469961ac37a9` for get_minerv7.sh (96 lines).

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv7.sh | sha256sum | cut -c1-16
sha256sum get_minerv7.sh | cut -c1-16
```

## Block delay script: what's new in v6 (22 Dec 2026)

Files: `block_delayv6.sh` and `get_minerv6.sh`. Keep both in the same folder (your home folder in the steps below). The v6 script calls get_minerv6.sh to name the pool. The Installation steps further down were written for v2, so for v6 use the setup steps in this section.

What changed since v4:

- Defaults to Bitcoin Core in Umbrel's Bitcoin Node app: container `bitcoin_app_1`, RPC port `8332`. For Bitcoin Knots on Umbrel set `BITCOIN_CONTAINER=bitcoin-knots_app_1` and `RPC_PORT=9332` (near the top of both scripts, or as environment variables).
- New Telegram card with four parts: WHAT WAS COVERED, HOW FAST, HOW THEY ARRIVED (compact blocks and top pools, with counts) and DELAY BANDS, followed by the list of slow blocks.
- Blocks with no arrival time are counted separately instead of being mixed into the averages. A block has an arrival time only if the node first learned its header after the node finished its initial block download. In the compact column such blocks show N/A.
- A "slow to connect" list: blocks whose header arrived but which became the chain tip 10 s or more later. A running list is kept in `stalls.log`.
- Slow blocks (60 s or more) also get a near-stamp label (miner stamp up to 20 s after the previous header arrived), and there is an average that leaves the slow blocks out.
- Pool names come from the list mempool.space maintains (`pools-v2.json`). get_minerv6.sh keeps a copy in `~/logs/block_delay` and refreshes it weekly. Blocks it cannot name are shown as Unknown and logged with their coinbase text in `unknown_pools.log`. Your own additions go in `MY_POOLS` at the top of get_minerv6.sh.
- A dated copy of every run is kept in `~/logs/block_delay/history/` for 90 days.
- If a run fails (node still syncing, node behind, no answer from the node, get_minerv6.sh missing, report not sent), a plain Telegram message says why.

Setup:

1. Create the log folder: `mkdir -p ~/logs/block_delay`
2. Copy `block_delayv6.sh` and `get_minerv6.sh` to your home folder and run `chmod +x block_delayv6.sh get_minerv6.sh`
3. Open block_delayv6.sh and replace `YOUR_CHAT_ID` and `YOUR_BOT_TOKEN` (lines 41 and 42) with your own values. The copy in this repository has placeholders only. Never commit your real values.
4. Test the miner lookup with a recent block your node has validated: `./get_minerv6.sh <block height>`
5. Test the report: `./block_delayv6.sh 5`
6. Add a cron job, for example 100 blocks at 06:00: `0 6 * * * /bin/bash /home/umbrel/block_delayv6.sh 100 >> /home/umbrel/logs/block_delay/cron.log 2>&1`

Needs `jq`, `curl`, `bc`, `awk` and `xxd`, access to Docker for the umbrel user (see step 4 under Installation), and internet access to Telegram and to raw.githubusercontent.com (for the pool list).

What was and was not tested:

- Tested live on Bitcoin Core 32.1.0 (Umbrel Bitcoin Node app 1.6.1) on a Raspberry Pi 5. The Bitcoin Knots log format is handled in the code but was only tested on simulated log lines, not on a live Knots node.
- The external time column (`FETCH_EXTERNAL_TIME`) is switched off, so that column is always N/A.
- Some comments inside the scripts still mention older file names (block_delay.sh, get_miner.sh).
- The node log starts when the container starts, so the first report after a restart covers fewer blocks than requested.

To check that your copy matches this repository, run the two commands below. The first ignores the two Telegram lines, so it still matches after you have added your own values. Expected: `674d336197c092c5` for block_delayv6.sh (859 lines) and `5bd13504e7ebc5f5` for get_minerv6.sh (96 lines).

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv6.sh | sha256sum | cut -c1-16
sha256sum get_minerv6.sh | cut -c1-16
```

---

## ✨ Features

### Block Propagation Analysis (`block_delayvx.sh`)
- ⏱ Measures mined-to-header and mined-to-validation delays for a range of Bitcoin blocks.
- 📄 Outputs:
  - **Propagation.log** (CSV): Block data with timestamps, delays, compact block status, and miner names.
  - **Propagation.json** (JSON): Structured data for programmatic use.
  - **Debug.log** (text): Troubleshooting messages.
- 📨 Sends Telegram summaries with metrics (e.g., average delays, compact block %, top miners).
- ⏰ Supports cronjob scheduling (e.g., 50 blocks overnight, 100 blocks daily).
- ♻️ Recycles logs after a configurable period (default: 336 hours).

### Miner Identification (`get_minerxx.sh`)
- 🕵️‍♂️ Extracts miner names from block coinbase scripts using block height.
- 🏊 Supports major mining pools (e.g., AntPool, Foundry USA Pool, MARA Pool) with manual overrides.
- 🧹 Cleans and normalizes coinbase data for accuracy.

---

## 🛠️ Prerequisites

| Requirement | Description |
|-------------|-------------|
| **System** | Linux with Bash, Bitcoin Knots/Core node (Umbrel Docker recommended), internet access. |
| **Dependencies** | `jq`, `curl`, `bc`, `awk`, `xxd` (Install: `sudo apt-get install jq curl bc gawk xxd`). |
| **Bitcoin Node** | Umbrel: Ensure `bitcoin-knots_bitcoind_1` container runs (`docker ps`). Native: `bitcoind` with `rpcuser`/`rpcpassword` in `~/.bitcoin/bitcoin.conf`. Test: `bitcoin-cli getblockcount`. |
| **Telegram Bot** (Optional) | Create a bot via [BotFather](https://t.me/BotFather) for `TELEGRAM_BOT_TOKEN`. Get `TELEGRAM_CHAT_ID` by messaging the bot. |


## Telegram Setup

The script sends reports to a Telegram chat. Follow these steps to set up your Telegram bot and obtain the necessary credentials.

1. **Create a Telegram Bot**:
   - Open Telegram and message `@BotFather`.
   - Send `/start`, then `/newbot`.
   - Follow prompts to name your bot (e.g., `BitaxeMonitorBot`).
   - Copy the **Bot Token** (e.g., `123456789:ABCDEFGHIJKLMNOPQRSTUVWXYZ`).

2. **Get Your Chat ID**:
   - Message your bot (e.g., `/start`).
   - Forward a message from your bot to `@GetIDsBot` or use an AI assistant with this prompt:
     ```
     I need help getting my Telegram Chat ID for a bot. I’ve created a bot with BotFather and sent it a message. How do I find the Chat ID?
     ```
   - The AI or `@GetIDsBot` will provide your **Chat ID** (e.g., `123456789`).

3. **Test Telegram Connectivity**:
   - Replace `YOUR_BOT_TOKEN` and `YOUR_CHAT_ID` in the command below and run it on your node:
     ```bash
     curl -s -X POST "https://api.telegram.org/botYOUR_BOT_TOKEN/sendMessage" -d chat_id="YOUR_CHAT_ID" -d text="Test from my node"
     ```
   - Check your Telegram chat for the test message. If it fails, verify your token, chat ID, and network connectivity.
---

## 🚀 Installation

1. **Clone the Repository**:
   ```bash
   git clone https://github.com/<your-username>/block-analysis-tool.git
   cd block-analysis-tool

2. **Create Log Directory**:
 ```bash
mkdir -p ~/logs/block_delay
```

3. **Set File Permissions to Executable**:
```bash
chmod +x block_delayv2.sh
chmod +x get_miner.sh
```

4. **Grant Docker Permissions to the Umbrel User**:
```bash
Solution: Grant Docker Permissions to the umbrel User
To resolve this, add the umbrel user to the docker group, which allows non-root access to the Docker daemon.
Add umbrel to the docker Group:
Run the following command to add the umbrel user to the docker group:

sudo usermod -aG docker umbrel

-aG: Appends the docker group to the user’s groups without overwriting existing memberships.

Verify the user is in the docker group:

groups umbrel

You should see docker in the output (e.g., umbrel : umbrel docker).

Apply the Group Change:
For the group change to take effect, you need to log out and log back in via SSH:

exit
ssh umbrel@umbrel.local
```

5. **Configure Environment**:
```bash
Edit block_delayv2.sh:
NUM_BLOCKS: Blocks to analyze (default: 5, recommended: 5–100).

TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID: For notifications.

ATTACH_*_LOG: Set to YES to attach logs to Telegram.

RECYCLE_LOGS_HOURS: Log retention (default: 336 hours).

For Bitcoin Core Users (Untested), update both files:
Replace docker exec bitcoin-knots_bitcoind_1 bitcoin-cli with your container name or bitcoin-cli.
```
6. ** Test the Scripts **:
```bash
Test get_miner.sh
./get_minerxx.sh 895802

Output:
Miner/contact_info: AntPool

Test block_delay.sh
./block_delayvx.sh 5

Check ~/logs/block_delay for:
Propagation.log (CSV)
Propagation.json (JSON)
Debug.log (text)
error.log (errors)
```

7. ** Run as a Cronjob **:
```bash
crontab -e
Add cronjob Overnight (50 blocks, 6 AM):
0 6 * * * /path/to/block_delayvx.sh 50

Daily (100 blocks, 10 PM):
0 22 * * * /path/to/block_delayvx.sh 100
```

