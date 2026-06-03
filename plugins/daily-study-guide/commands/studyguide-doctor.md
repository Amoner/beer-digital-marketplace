---
description: Check your daily-study-guide setup — dependencies, paths, models, and publishing config
allowed-tools: Bash, Read
---
The user wants to check that their daily-study-guide plugin is set up correctly.

Run this with the Bash tool:

bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh"

This is a read-only diagnostic — it never calls `claude -p`, never writes or changes anything, and always exits 0. It is safe to run anytime.

It prints a sectioned report:
- **Dependencies** — whether `claude` (CLAUDE_BIN) and `jq` are installed (both are required to generate guides), with versions.
- **Paths & data** — the session index, output dir, summaries dir, and wiki dir: whether each exists and how much is in it (rows, guides, dated subdirs, pages).
- **Models & budget** — the synthesis model, per-session model, token budget, and derived byte ceiling.
- **Publishing (--push)** — whether `STUDYGUIDE_GIT_DIR` is a git repo with a remote, and the push secret-scan status.
- **Active env** — every currently-set `STUDYGUIDE_*` env var.
- **Verdict** — `READY`, or what to install.

When it finishes, present the output to the user and call out anything marked `[MISSING]` or `[!!]`, plus the final verdict line.
