---
description: Update the per-project Obsidian wiki from your stored Claude Code session summaries
argument-hint: '[YYYY-MM-DD] [--push] [--allow-secrets]'
allowed-tools: Bash, Read
---
The user wants their project wiki rebuilt/updated (independent of generating a daily guide).

Run this with the Bash tool (it can take a bit - it rewrites a page per project that has new activity):

bash "${CLAUDE_PLUGIN_ROOT}/scripts/build-wiki.sh" $ARGUMENTS

Pass `$ARGUMENTS` through verbatim. Optional tokens: a `YYYY-MM-DD` date (used in the commit message) and `--push` (commit + push the wiki to STUDYGUIDE_GIT_DIR).

`--push` now scans the wiki pages it would commit for likely credentials before pushing; if anything is flagged it refuses to push (printing only the file + category, never the secret value). Pass `--allow-secrets` (or set `STUDYGUIDE_PUSH_ALLOW_SECRETS=1`) to override the scan and push anyway.

The wiki builds from the per-session summaries the daily generator stores, folding in everything newer than each project page's `sessions_through`. It maintains one living Obsidian note per project plus a `Home.md` Map of Content — point an Obsidian vault at the wiki folder to browse it. Each project page now also includes a **What didn't work / dead ends** section (and records why an approach was chosen over the alternatives considered), so abandoned paths aren't re-attempted.

When it finishes:
1. Report the wiki directory it printed (and whether it pushed).
2. Read `Home.md` in that directory and list the project pages it links to.

If it reports no summaries yet, tell the user to run `/daily-study-guide:studyguide` (optionally with `--backfill`) first so there's material to build from.
