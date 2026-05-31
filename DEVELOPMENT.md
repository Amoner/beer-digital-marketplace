# Development guide

How to work on the **daily-study-guide** plugin (and the Beer Digital marketplace around it) with Claude Code on your own machine.

> If you're an AI agent: read [`CLAUDE.md`](./CLAUDE.md) first — it has the architecture, the invariants you must not break, and the dev loop. This file is the longer-form human companion.

---

## Prerequisites

- **Claude Code** — the `claude` CLI on your `PATH`.
- **`jq`** — `brew install jq` (macOS) / `apt-get install jq` (Debian/Ubuntu). Hard dependency.
- **git** — only needed if you use the `--push` publishing path.
- macOS/Linux. Scripts are written for **bash 3.2** (macOS's system bash), so they also run anywhere newer.

---

## Getting started

```bash
# 1. Open this repo in Claude Code
cd beer-digital-marketplace
claude

# 2. Load the plugin locally for fast iteration (no install needed)
claude --plugin-dir ./plugins/daily-study-guide
#    after any edit to scripts/commands/hooks:
/reload-plugins
```

`.claude/settings.json` pre-approves the common safe dev commands (syntax checks, `jq`, `zip`, read-only git, local plugin loads), so the inner loop isn't a wall of confirmation prompts. `git push` is set to **ask**; destructive commands and secret files are denied. Machine-specific or experimental overrides go in `.claude/settings.local.json` (git-ignored) — never put secrets in the shared `settings.json`.

---

## Project layout

See the repo map in [`CLAUDE.md`](./CLAUDE.md). The short version:

- **`scripts/capture-session.sh`** — the hook body. Appends one row per session to the index. Must never fail a session.
- **`scripts/generate-guide.sh`** — the heart of the plugin: collect → compact → chunk/merge → summarize → synthesize → (research) → (push) → (wiki).
- **`scripts/build-wiki.sh`** — maintains the per-project Obsidian wiki from stored summaries.
- **`commands/*.md`** — the slash commands that wrap the scripts.
- **`hooks/hooks.json`**, **`.claude-plugin/plugin.json`**, **`../../.claude-plugin/marketplace.json`** — the manifests.

---

## The data model (where state lives)

| Path | What | Lifetime |
| --- | --- | --- |
| `~/.claude/study-guide/sessions.jsonl` | the session index (one row per session) | append-only; the capture hook writes it |
| `~/.claude/study-guide/.captured/` | per-session guard files (Stop-hook dedupe) | auto-pruned after 7 days |
| `~/.claude/study-guide/summaries/<date>/` | persisted per-session summaries | durable; the wiki's source |
| `~/study-guides/study-guide-<date>.md` | generated daily guides | the output |
| `$STUDYGUIDE_GIT_DIR/{guides,transcripts,wiki}/` | published copies (with `--push`/`--wiki`) | your private repo |

---

## Testing

There's no test framework — it's bash. Validate and run real:

```bash
# Syntax + manifest validation
bash -n plugins/daily-study-guide/scripts/*.sh
for f in .claude-plugin/marketplace.json \
         plugins/daily-study-guide/.claude-plugin/plugin.json \
         plugins/daily-study-guide/hooks/hooks.json; do jq empty "$f" && echo "ok $f"; done

# End-to-end on a real day
bash plugins/daily-study-guide/scripts/generate-guide.sh 2026-05-30 --backfill
```

Useful tricks:

- **Force chunking** (so you can exercise the split/merge path on an ordinary session): `STUDYGUIDE_MAX_TOKENS=4000 bash .../generate-guide.sh <date>`. You should see `part X of N` messages and a merged summary that still covers the end of the session.
- **Safe `--push` testing**: `git init /tmp/journal-test`, give it a remote or test locally, then `STUDYGUIDE_GIT_DIR=/tmp/journal-test bash .../generate-guide.sh <date> --push`.
- **Feed the hook by hand**:
  ```bash
  echo '{"hook_event_name":"SessionEnd","session_id":"t","cwd":"'"$PWD"'","transcript_path":"/tmp/x.jsonl"}' \
    | bash plugins/daily-study-guide/scripts/capture-session.sh
  cat ~/.claude/study-guide/sessions.jsonl
  ```

> Heads-up: the chat sessions that originally built this ran in a sandbox with **no `claude` and no `jq`**, so parts of the logic were validated against stand-in stubs. On your machine you have the real binaries — re-run anything important for real, and trust real output over the stub-era notes.

---

## Why it's built this way (design rationale)

- **Summarize from transcripts, not tool logs.** The *why* of a day lives in your prompts and Claude's explanations, which are in the transcript. So the generator compacts and summarizes transcripts rather than logging granular tool calls.
- **Compaction before summarization.** Raw transcripts are huge and mostly `tool_result` payloads (file contents, command output). Dropping those and clipping long strings is what makes a full day fit a model — and, as a bonus, strips the most sensitive content before anything is published.
- **Token budget + chunking.** The default per-session model (Haiku 4.5) is a 200K-token model with no 1M option, so a long session can still overflow after compaction. Chunk-and-merge guarantees full coverage with no silent truncation. This was a real bug (`Prompt is too long`) — see invariant #3/#4 in `CLAUDE.md`.
- **Local-first.** Capture, processing, and (optionally) a scheduled run all happen on your machine; publishing to a private repo is opt-in. Compacted transcripts in the repo outlive Claude Code's ~30-day transcript retention and let you re-process history later with a better prompt or model.

---

## Roadmap & honest tradeoffs

This grew feature-by-feature (research → push → wiki). Each piece is opt-in and the core stays simple, but be disciplined about what you actually use:

- **Core (keep):** capture hook → index, `generate-guide.sh` (with compaction + chunking), `/studyguide`.
- **Validate by use before investing more:** `--research` (slow, link quality varies), the Obsidian `--wiki` (needs the habit of opening the vault, and its quality is bounded by the haiku summaries it's built from).
- **Possible next steps:** prompt-cache the synthesis to cut cost on heavy days; a `--since <date>` range mode; a small Markdown "index" page linking all daily guides; per-project model overrides. Add these only if a real need shows up.

When in doubt, prefer deleting an unused layer over adding another.
