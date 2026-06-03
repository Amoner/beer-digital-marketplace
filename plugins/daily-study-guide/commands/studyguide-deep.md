---
description: Study guide PLUS a web-researched "what's new / go deeper" section for the day's topics
argument-hint: '[YYYY-MM-DD] [--backfill]'
allowed-tools: Bash, Read
---
The user wants their study guide generated WITH the research add-on (current docs, recent news, and go-deeper links for the technologies that came up).

This calls the Claude API and runs a **live web pass** (WebSearch/WebFetch), so it may incur cost and take 1-2 minutes — warn the user. `--dry-run` works here too: it prints the plan (including that the research pass would run) and exits without calling the API or writing anything.

Run this with the Bash tool (it can take a couple of minutes - it summarizes each session, then does live web research):

bash "${CLAUDE_PLUGIN_ROOT}/scripts/generate-guide.sh" --research $ARGUMENTS

Pass `$ARGUMENTS` through verbatim. It may include a `YYYY-MM-DD` date and/or `--backfill` (scan `~/.claude/projects` for that day's transcripts, not just hook-recorded ones).

The steer/filter flags from `/studyguide` all pass through here too: `--focus "TEXT"`, `--objectives "TEXT"`, `--project NAME`, `--tech "x,y,z"`, and the `--since YYYY-MM-DD` / `--until YYYY-MM-DD` range (each with an env-var fallback; both `--flag value` and `--flag=value` work). `--focus` also steers the web-research section, so the further reading skews toward the angle you asked for. The guide additionally captures rationale and negative learnings (`## Why we chose these approaches`, `## What didn't work`).

When it finishes:
1. Report the output file path it printed on its last line.
2. Read that file and show me a short preview — the **TL;DR**, the **Highlights worth remembering**, and the **Further reading & what's new** section.

Do not summarize the transcripts or do the research yourself; the script already did. If it reports no sessions for the date, relay that.
