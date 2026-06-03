# CLAUDE.md — Beer Digital marketplace

Context for Claude Code when developing this repo. Read this before changing scripts.

## What this is

A Claude Code **plugin marketplace** (`beer-digital`) containing one plugin, **`daily-study-guide`**: it logs your Claude Code sessions via hooks, then on demand turns a day's work into a study guide (what you did, why, tech, decisions, lessons). It can also enrich the guide with web research, publish the guide + compacted transcripts to a private git repo, and maintain a per-project Obsidian wiki.

Everything is plain **bash + jq + the `claude` CLI**. No build step, no package manager.

## Repo map

```
.claude-plugin/marketplace.json        marketplace manifest (lists the plugin)
README.md                              user-facing: add marketplace, install, usage
CLAUDE.md                              this file
DEVELOPMENT.md                         human dev guide (setup, testing, releasing)
.claude/settings.json                  project settings (pre-approved dev commands)
plugins/daily-study-guide/
  .claude-plugin/plugin.json           plugin manifest — VERSION LIVES HERE
  hooks/hooks.json                     SessionEnd + Stop  -> scripts/capture-session.sh
  commands/studyguide.md               /studyguide  (date, --backfill, --research, --push, --wiki, --dry-run, --allow-secrets)
  commands/studyguide-deep.md          /studyguide-deep  (guide + research)
  commands/studyguide-wiki.md          /studyguide-wiki  (wiki only)
  commands/studyguide-doctor.md        /studyguide-doctor  (read-only setup/config check)
  scripts/capture-session.sh           the hook: append one session row to the index
  scripts/generate-guide.sh            the generator (the heart of the plugin)
  scripts/build-wiki.sh                per-project Obsidian wiki builder
  scripts/lib-secrets.sh               shared secret scanner (scan_for_secrets), sourced by the push paths
  scripts/doctor.sh                    read-only setup/config check (deps, paths, counts, models, env)
  README.md                            full plugin docs + env-var reference
```

## Data flow

1. **Capture** (in-session, automatic): `SessionEnd` and `Stop` hooks run `capture-session.sh`, which appends one JSON row per session — `ts`, `date`, `session_id`, `cwd`, `transcript_path`, `reason` — to `~/.claude/study-guide/sessions.jsonl`. `Stop` records at most once per session via a guard file in `~/.claude/study-guide/.captured/<session_id>`, so a session is still logged even if it dies before `SessionEnd`.
2. **Generate** (on demand): `generate-guide.sh` for a date →
   - collect that day's sessions (index, plus optional `--backfill` scan of `~/.claude/projects`), or a `--since`/`--until` span (range writes `study-guide-<since>_to_<until>.md`),
   - optional include/exclude dir filter, plus optional `--project NAME` (cwd-basename substring, case-insensitive),
   - **compact** each transcript (drop `tool_result` payloads, clip long strings),
   - **chunk + merge** if a compacted transcript exceeds the token budget,
   - summarize each session (fast model) — summaries capture rationale (`### Why this approach`) and negative learnings (`### What didn't work`) — persist each under `~/.claude/study-guide/summaries/<date>/`,
   - **synthesize** one guide (stronger model), steered by optional `--focus`/`--objectives`/`--tech` (all with env-var fallbacks); the guide adds `## Why we chose these approaches` and `## What didn't work` sections (omitted when there's nothing to say),
   - optional `--research` (WebSearch/WebFetch) section (`--focus` also steers it),
   - optional `--push` (git) — first scans the files it would commit via `scan_for_secrets` (from `lib-secrets.sh`) and refuses to push on a hit unless `--allow-secrets`/`STUDYGUIDE_PUSH_ALLOW_SECRETS=1`; fails safe (skips) if the scanner is unavailable. Optional `--wiki`.
   - after a successful run, rebuilds `${STUDYGUIDE_DIR}/INDEX.md` (newest-first list of all guides + TL;DRs; no API call).
   - `--dry-run`/`STUDYGUIDE_DRY_RUN=1` prints the plan and exits before any API call, file write, or push.
3. **Wiki** (on demand): `build-wiki.sh` reads the persisted per-session summaries and maintains one living Obsidian note per project (including a `## What didn't work / dead ends` section) + a `Home.md` map of content.

## INVARIANTS — do not break these

These encode bugs already fixed. Re-introducing any of them is a regression.

1. **The capture hook must NEVER fail a session.** `capture-session.sh` always `exit 0`, degrades silently if `jq` is missing, and no-ops on empty stdin. A hook that errors interrupts the user's real work.
2. **The generator must not log its own `claude -p` calls.** It `export STUDYGUIDE_INTERNAL=1`; the hook checks that var and no-ops. Without this, every generate run records itself as a session and compounds. Keep both halves.
3. **Budget in TOKENS, not bytes.** The per-session model defaults to **Haiku 4.5 = 200K-token context, and it does NOT get the 1M window** Sonnet/Opus have. `STUDYGUIDE_MAX_TOKENS` (default 120000) keeps prompts safely under that. The old byte-based cap caused "Prompt is too long" failures.
4. **No silent data loss.** Oversize sessions are split into chunks, each summarized, then merged — never truncate-and-drop. Do NOT reintroduce middle-dropping/windowing. There is also a half-size retry if a chunk is still rejected. When summarization still fails, the loss is made **visible** (a marker like `_(Summary unavailable for this session.)_`), never silently swallowed.
5. **bash 3.2 compatible** (macOS system bash). No associative arrays, no `mapfile`/`readarray`, no `local -n`. `local` is only valid **inside functions** — code in the main body / loops must use plain vars.
6. **`jq` is a hard dependency.** Keep filters portable. The compaction filters live in `generate-guide.sh` as `JQ_COMPACT` / `JQ_COMPRESS`.
7. **Wiki idempotency.** Each project page stores `sessions_through` in YAML frontmatter; a build only folds in summary dates strictly newer than that, and only rewrites pages for projects with new activity. Don't rewrite unchanged pages or double-count.
8. **Plugin components live at the plugin ROOT** (`hooks/`, `commands/`, `scripts/`), NOT inside `.claude-plugin/`. Only manifests go in `.claude-plugin/`.
9. **Opt-in, graceful features.** `--research`, `--push`, `--wiki` are flags; with nothing configured they warn and the core guide still writes. Keep new features this way. `--dry-run`, `--allow-secrets`, and the push secret-scan follow the same spirit: default behavior is unchanged, the scan only gates `--push` (and fails *safe* — skip, don't push — when it can't run or finds a hit), and `--allow-secrets`/`--dry-run` are opt-in escape hatches.

**Known deferred:** slug-collision disambiguation — distinct project basenames that collide after `tr`-sanitization (e.g. `my.app` and `my-app` both → `my-app`) share one wiki page. Left as-is on purpose: changing the slug scheme would orphan existing wiki `sessions_through` state.

## Dev loop

```bash
# Load the plugin locally (fastest iteration)
claude --plugin-dir ./plugins/daily-study-guide
# then inside the session, after edits:
/reload-plugins

# Validate before committing
bash -n plugins/daily-study-guide/scripts/*.sh          # shell syntax
for f in .claude-plugin/marketplace.json \
         plugins/daily-study-guide/.claude-plugin/plugin.json \
         plugins/daily-study-guide/hooks/hooks.json; do jq empty "$f" && echo "ok $f"; done

# Run the generator directly (bypasses the slash command)
bash plugins/daily-study-guide/scripts/generate-guide.sh 2026-05-30 --backfill
```

## Testing notes

- On this machine you have the **real** `claude` and `jq` — prefer real runs. (The chat sessions that built this stubbed both because the sandbox had neither; that's why some logic was validated against stubs.)
- **Force the chunking path** without a giant real session: set `STUDYGUIDE_MAX_TOKENS=4000` so even a normal session splits into multiple chunks; confirm the merge runs and nothing is dropped.
- **Test `--push`** against a throwaway repo (`git init` a temp dir, point `STUDYGUIDE_GIT_DIR` at it) so you never dirty the real journal.
- The capture hook reads a `SessionEnd`/`Stop` JSON payload on stdin; you can hand-feed one: `echo '{"hook_event_name":"SessionEnd","session_id":"t","cwd":"'$PWD'","transcript_path":"/tmp/x.jsonl"}' | bash plugins/daily-study-guide/scripts/capture-session.sh`.

## Releasing a version

1. Bump `version` in `plugins/daily-study-guide/.claude-plugin/plugin.json` (semver; bugfix → patch, new flag → minor).
2. Note the change in the plugin `README.md` if it's user-facing.
3. Commit. If you publish via a marketplace remote, push; consumers get it on `claude plugin update`.

## Conventions

- Keep the **core path simple**; the daily guide must work with zero configuration. New capability = new opt-in flag + env var, documented in the script header and the plugin README.
- Each script's header comment is the source of truth for its env vars — keep it in sync with behavior.
- Prefer clarity over cleverness in the bash; this is a tool you'll re-read months from now.
