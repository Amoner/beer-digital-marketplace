#!/usr/bin/env bash
# Beer Digital - daily-study-guide
# Records session metadata for the study guide. Wired to two events:
#   SessionEnd : fires once when a session ends (canonical row; carries the reason).
#   Stop       : fires when Claude finishes a turn. We record ONCE per session as a
#                crash-safe fallback, so a session is still logged even if it is
#                killed before SessionEnd can fire.
# This must never break a Claude Code session, so it always exits 0.

set -u

# Skip when we're inside the generator's own `claude -p` calls, so the generator
# never logs itself as a "session" (that would compound on every run).
[ -n "${STUDYGUIDE_INTERNAL:-}" ] && exit 0

APP_DIR="${HOME}/.claude/study-guide"
INDEX_FILE="${APP_DIR}/sessions.jsonl"
GUARD_DIR="${APP_DIR}/.captured"

mkdir -p "${GUARD_DIR}" 2>/dev/null || exit 0

payload="$(cat 2>/dev/null)"
[ -z "${payload}" ] && exit 0

ts="$(date +%FT%T%z 2>/dev/null)"
day="$(date +%F 2>/dev/null)"

if ! command -v jq >/dev/null 2>&1; then
  printf '{"ts":"%s","date":"%s","error":"jq-not-installed"}\n' "${ts}" "${day}" \
    >> "${INDEX_FILE}" 2>/dev/null
  exit 0
fi

# Event name and session id in a single jq call.
meta="$(printf '%s' "${payload}" | jq -r '[.hook_event_name // "", .session_id // ""] | @tsv' 2>/dev/null)"
event="$(printf '%s' "${meta}" | cut -f1)"
sid="$(printf '%s' "${meta}" | cut -f2)"

# On Stop, record only once per session (avoids one row per turn).
if [ "${event}" = "Stop" ]; then
  [ -z "${sid}" ] && exit 0                  # no id -> leave it for SessionEnd
  [ -e "${GUARD_DIR}/${sid}" ] && exit 0      # already recorded this session
fi

printf '%s' "${payload}" | jq -c \
  --arg ts "${ts}" --arg day "${day}" '
  {
    ts:              $ts,
    date:            $day,
    session_id:      (.session_id // null),
    cwd:             (.cwd // null),
    transcript_path: (.transcript_path // null),
    reason:          (.reason // .hook_event_name // null)
  }' >> "${INDEX_FILE}" 2>/dev/null

# Mark the session recorded so later Stop turns are cheap no-ops.
[ -n "${sid}" ] && : > "${GUARD_DIR}/${sid}" 2>/dev/null

exit 0
