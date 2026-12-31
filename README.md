# Block Analysis Tool 📦

![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)
![Language: Bash](https://img.shields.io/badge/language-Bash-green)

Two Bash scripts that show how quickly new Bitcoin blocks reach your own node, and which pools found them. The report goes to Telegram, with the details kept in CSV and JSON.

**Current version: `block_delayv10.sh` with `get_minerv10.sh` (29 Dec 2026).** Written for Bitcoin Core in Umbrel's Bitcoin Node app, and run on a Raspberry Pi 5 (8 GB) with Bitcoin Core 32.1. For Bitcoin Knots, see [Which version to use](#which-version-to-use).

Crafted by [@chiefb_sol on X](https://x.com/chiefb_sol), vibe coding with Claude. The pool lookup script was also made with ChatGPT and Cursor.

**Disclaimer:** use these scripts at your own risk. Read them and test them before you rely on them.

## Contents

- [Example report](#example-report)
- [How to read it](#how-to-read-it)
- [What the delay means](#what-the-delay-means)
- [Which version to use](#which-version-to-use)
- [What you need](#what-you-need)
- [Setup](#setup)
- [Settings](#settings)
- [Files it writes](#files-it-writes)
- [After an umbrelOS update](#after-an-umbrelos-update)
- [Limits](#limits)
- [Check your copy](#check-your-copy)
- [Version history](#version-history)

## Example report

The figures below are made up.

```
📦 Block Summary
Blocks: 900001-900100
📝 82 of 100 blocks could be timed. A typical block
reached us in 16s. 1 slow block pulled the average
up to 19.6s.

🔎 WHAT WAS COVERED
#️⃣ Blocks attempted: 100
✅ Blocks timed:    82
   early stamp:     1
🛑 Not timed:       18
   ahead stamp:     18
   no arrival time: 0
──────────────
⏱ HOW FAST (82 timed)
Typical block: 16s
Average:       19.6s
🧮 Block accepted: 19.9s
🚀 Fastest:     900042 → 1s
🐌 Slowest raw: 900077 → 312s
🐢 Slowest adj: 900013 → 58s
──────────────
🧩 HOW THEY ARRIVED
Compact: 95 of 100 seen
🏗 Top 3 Pools (all 100)
1. Foundry_USA: 27
2. AntPool: 21
3. F2Pool: 14
──────────────
⏳ DELAY BANDS (82 timed)
🚀 ≤1s:            2
⏳ 2-6s:           16
🏃 7-10s:          15
🚶 11-15s:         14
🐢 16-20s:         9
🐌 ≥21s:           26
──────────────
⚠️ Slow blocks (≥60s)
900077 312s Example_Pool early
  Gap from prev:  5m25s
  Stamped after:  13s
  Node connect:   <1s
  Pool templates: 7

🕒 Time: 07:00:55 UTC
📅 Date: Tue Dec 29 2026
```

## How to read it

| On the report | Meaning |
|------|---------|
| Typical block | The average of the timed blocks that took under 60 seconds |
| Average | The average of all the timed blocks |
| Block accepted | The average time until the block became the tip of your node's chain |
| Early stamp | A slow block that was stamped close to when your node saw the previous one. Most of its delay is probably the time taken to find it |
| Ahead stamp | A block stamped later than when your node saw it. It cannot be timed |
| No arrival time | Your node's log does not show when the block arrived |
| Slowest raw | The slowest timed block |
| Slowest adj | The slowest timed block, leaving out early stamps |
| Compact | Blocks that arrived in the short form that uses transactions your node already has |

**Slow blocks** took 60 seconds or more. Each is marked `early` (see above) or `check` (any other slow block), with four details:

| Line | Meaning |
|------|---------|
| Gap from prev | Time between your node seeing the previous block and this one |
| Stamped after | The miner's timestamp, measured from when your node saw the previous block |
| Node connect | Time from arrival until the block became the tip of the chain |
| Pool templates | How many times Public Pool asked your node for new work during the gap. `N/A` if you do not run it |

A long gap with a quick connect and a steady number of templates does not point to a fault on your node.

Two more sections appear only when they are needed:

- **Slow to connect:** blocks that arrived but took 10 seconds or more to become the tip of the chain.
- **Chain split:** two blocks found at the same height. It shows whose block won, and whether your node had to change sides. `no` means it was on the winning side from the start. `not settled` means either side can still win.

## What the delay means

The delay is the time your node saw a block, minus the time the miner stamped on it. The miner chooses that stamp, so the delay is not a pure measure of network speed. Some stamps seem to be set when work starts rather than when the block is found, which makes a block look minutes late. That is a working theory, not a proven cause.

"Slowest adj" is a guide for the same reason. A block that was both stamped early and delivered late is left out of it.

## Which version to use

Keep each pair in your home folder. The report script looks for its partner there.

| Your node | Report script | Pool lookup script |
|------|---------|---------|
| Bitcoin Core on Umbrel | `block_delayv10.sh` | `get_minerv10.sh` |
| Bitcoin Knots on Umbrel, container `bitcoin-knots_app_1` | `block_delayv4.sh` | `get_minerv3.sh` |
| Older Knots app on Umbrel, container `bitcoin-knots_bitcoind_1` | `block_delayv2.sh` | `get_miner.sh` |

v10 can also read the Knots log. Set `BITCOIN_CONTAINER` to `bitcoin-knots_app_1` and `RPC_PORT` to `9332` in **both** scripts. This was tested only on simulated log lines, not on a live Knots node.

`docker ps` shows which container you have.

## What you need

- Bitcoin Core in Docker, fully synced
- `jq`, `curl`, `bc`, `awk`, `xxd` and `cron`
- Access to `docker` without sudo
- Internet access to Telegram, mempool.space (to check that your node is up to date) and raw.githubusercontent.com (for the list of pools)
- A Telegram bot token and chat ID

## Setup

**1. Install the tools and allow Docker access**

```bash
sudo apt update && sudo apt install -y jq curl bc gawk xxd cron
sudo systemctl enable --now cron
sudo usermod -aG docker umbrel
```

If your user is not `umbrel`, use your own name in the last line. Log out and back in so it takes effect.

**2. Download both scripts**

```bash
cd ~ && for f in block_delayv10.sh get_minerv10.sh; do curl -fsSLO https://raw.githubusercontent.com/chiefbsol-cloud/block-analysis-tool/main/$f && chmod 700 $f; done
mkdir -p ~/logs/block_delay
```

**3. Create a Telegram bot**

1. In Telegram, message [@BotFather](https://t.me/BotFather), send `/newbot` and follow the prompts. Copy the bot token.
2. Send your new bot a message, such as `/start`.
3. Forward a message from the bot to `@GetIDsBot` to get your chat ID.

**4. Add your Telegram details**

```bash
nano ~/block_delayv10.sh
```

Replace `YOUR_CHAT_ID` and `YOUR_BOT_TOKEN` (lines 50 and 51).

> 🔒 Never commit your real bot token or chat ID to a public repository.

**5. Test them**

```bash
~/get_minerv10.sh 982000
~/block_delayv10.sh 5
```

The first prints the pool that found that block. Use a more recent block number if your node is pruned. The second sends a five-block report to Telegram.

**6. Run it every day**

Run `crontab -e` and add this line. This one runs at 07:00:

```
0 7 * * * /bin/bash /home/umbrel/block_delayv10.sh 180 >> /home/umbrel/logs/block_delay/cron.log 2>&1
```

About 144 blocks arrive each day, so 180 leaves room for a busy day. If a run fails, a plain Telegram message says why.

## Settings

These are near the top of `block_delayv10.sh`.

| Setting | What it is | Default |
|------|---------|---------|
| `BITCOIN_CONTAINER` | Docker container of your node. Also in `get_minerv10.sh` | `bitcoin_app_1` |
| `RPC_PORT` | RPC port of your node. Also in `get_minerv10.sh` | `8332` |
| `POOL_CONTAINER` | Docker container of Public Pool | `public-pool_server_1` |
| `NUM_BLOCKS` | Blocks to cover if you do not give a number | `5` |
| `SLOW_SECS` | A block at or above this many seconds is slow | `60` |
| `STAMP_MATCH_SECS`, `NEAR_STAMP_SECS` | A stamp from this many seconds before to this many after the previous block is early | `2`, `30` |
| `STALL_SECS` | Seconds before a block counts as slow to connect | `10` |
| `HISTORY_DAYS` | Days to keep the dated copies | `90` |
| `ATTACH_*` | Attach a file to the Telegram message, `YES` or `NO` | `NO` |

Pool names come from the [list that mempool.space maintains](https://github.com/mempool/mining-pools), refreshed weekly. To add your own, edit `MY_POOLS` in `get_minerv10.sh`.

## Files it writes

Everything goes in `~/logs/block_delay/`.

| File | Contents |
|------|---------|
| `Propagation.log` | One row for each block in the latest run |
| `Propagation.json` | The same in JSON |
| `Debug.log` | Notes for finding problems |
| `error.log` | Errors and progress. Trimmed once it passes about 1 MB |
| `slow_blocks.log` | Running list of slow blocks |
| `stalls.log` | Running list of blocks that were slow to connect |
| `unknown_pools.log` | Blocks whose pool could not be named |
| `history/` | A dated copy of each run, kept for 90 days |

## After an umbrelOS update

> ⚠️ An umbrelOS update can remove your cron jobs, the tools you installed and your Docker access. A power cut has done the same. The scripts and logs in your home folder stay.

Repeat setup steps 1 and 6.

## Limits

- The node's log starts when its container starts, so the first report after a restart covers fewer blocks.
- A block has an arrival time only if your node learned of it after its first full sync.
- Runs of 5 to 200 blocks are recommended.

## Check your copy

These commands ignore your Telegram details, so they still match after you have added them:

```bash
sed -E 's/^(TELEGRAM_(CHAT_ID|BOT_TOKEN)=).*/\1/' block_delayv10.sh | sha256sum | cut -c1-16
sha256sum get_minerv10.sh | cut -c1-16
```

| Version | `block_delay` | `get_miner` |
|------|---------|---------|
| v10 | `c544f31364892bb8` | `33a8e83145e0e24d` |
| v9 | `d3abf25d680260a8` | `173a27252e8345dc` |
| v8 | `6dc6869b940bfe5d` | `cf18a8d70d09696d` |
| v7 | `92ff0505b1ff67b2` | `ef7c469961ac37a9` |
| v6 | `674d336197c092c5` | `5bd13504e7ebc5f5` |

## Version history

| Version | Date | Changes |
|------|------|---------|
| v10 | 29 Dec 2026 | Chain splits get their own section and no longer show up as a false "slow to connect". "Top pools" is now "Top 3 Pools" |
| v9 | 26 Dec 2026 | Counts early and ahead stamps. "Slowest" becomes "Slowest raw" and "Slowest adj". One label, `early`, replaces `old-stamp` and `near-stamp` |
| v8 | 24 Dec 2026 | One bad block no longer stops the report. `error.log` is kept small |
| v7 | 23 Dec 2026 | Four details under each slow block |
| v6 | 22 Dec 2026 | Moves to Bitcoin Core. New report layout, pool names from mempool.space, dated copies, and a message when a run fails |
| v5 | — | Not published. Its changes are in v6 |
| v4 | 27 Oct 2026, updated 14 Dec 2026 | No longer stops without a word when a block is missing from the log. Lists slow blocks with their pool |
| v3 | Jul 2025 | Works with the newer Umbrel Knots app |
| v2 | May 2025 | Corrects the averages. Blocks with negative times are left out and counted |
| v1 (`block_delay.sh`) | May 2025 | First release |

## Related tools

- [peer-analysis-tool](https://github.com/chiefbsol-cloud/peer-analysis-tool): who your node is connected to
- [bitaxe-power-analysis](https://github.com/chiefbsol-cloud/bitaxe-power-analysis): report cards for your miners

## Licence and contact

[MIT licence](LICENSE). For questions or ideas, open an issue or message [@chiefb_sol on X](https://x.com/chiefb_sol).
