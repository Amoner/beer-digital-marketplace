---
description: Generate a study guide from your recent Claude Code sessions (defaults to today)
argument-hint: '[YYYY-MM-DD] [--backfill] [--research] [--push] [--wiki] [--focus TEXT] [--objectives TEXT] [--project NAME] [--tech "x,y,z"] [--since DATE] [--until DATE]'
allowed-tools: Bash, Read
---
The user wants their Claude Code study guide generated.

Run this with the Bash tool (it can take up to a minute - it summarizes each of the day's sessions):

bash "${CLAUDE_PLUGIN_ROOT}/scripts/generate-guide.sh" $ARGUMENTS

Pass `$ARGUMENTS` through verbatim. Recognized tokens (any order, all optional):
- a date as `YYYY-MM-DD` (default: today)
- `--backfill` — also pull that day's transcripts straight from `~/.claude/projects`, not just hook-recorded sessions (recovers sessions from before the plugin was installed, or earlier today). Auto-enables when nothing was recorded for the date.
- `--research` — also append a web-researched "Further reading & what's new" section.
- `--push` — after writing the guide, commit + push it and the compacted transcripts to the private repo at `STUDYGUIDE_GIT_DIR`.
- `--wiki` — after the guide, update the per-project Obsidian wiki (see `/daily-study-guide:studyguide-wiki`).
- `--focus "TEXT"` — a free-text learning angle/objective to steer the guide (env fallback `STUDYGUIDE_FOCUS`).
- `--objectives "TEXT"` — explicit learning objectives the guide should address (env `STUDYGUIDE_OBJECTIVES`).
- `--project NAME` — only include sessions whose project (cwd basename) contains `NAME`, case-insensitive (env `STUDYGUIDE_PROJECT`).
- `--tech "x,y,z"` — comma-separated technologies to emphasize (the guide still covers everything else) (env `STUDYGUIDE_TECH`).
- `--since YYYY-MM-DD` / `--until YYYY-MM-DD` — fold a span of days into one guide; the output filename becomes `study-guide-<since>_to_<until>.md` (env `STUDYGUIDE_SINCE` / `STUDYGUIDE_UNTIL`).

Each value-taking flag accepts both `--flag value` and `--flag=value`; a flag overrides its env-var fallback. Examples:
- `/studyguide --focus "how the auth flow works"`
- `/studyguide --project marketplace --tech "bash,jq"`
- `/studyguide --since 2026-05-26 --until 2026-05-30` — one guide for the week.

The guide (and the per-session summaries) now also capture rationale and **negative learnings** — `## Why we chose these approaches` and `## What didn't work` sections — omitted automatically when there's genuinely nothing to say.

When it finishes:
1. Report the output file path it printed on its last line (and whether it pushed).
2. Read that file and show me a short preview — just the **TL;DR** and the **Highlights worth remembering** items.

Do not summarize the transcripts yourself; the script already did. If it reports no sessions for the date, relay that.
