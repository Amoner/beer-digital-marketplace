# lib-git.sh — shared git staging helper for daily-study-guide scripts.
# Sourced (not executed) by generate-guide.sh and build-wiki.sh, same pattern
# as lib-secrets.sh. bash-3.2 friendly.

# git_stage_all <repo> — `git add -A` with stale-lock self-healing.
#
# A git process that dies mid-write leaves .git/index.lock behind, and every
# later `git add` fails with "Unable to create index.lock: File exists". When
# that error was silenced (2>/dev/null), the empty index made the publish step
# report "nothing new to commit" — a silent, misleading no-op (seen 2026-06-05).
#
# Behavior:
#   * On failure, if index.lock exists, is older than GIT_LOCK_MAX_AGE_S
#     (default 1800s = 30 min, mirroring auto-journal's own lock policy) AND no
#     git process is running, remove it and retry once.
#   * Otherwise print git's real error to stderr and return non-zero.
#     Callers must surface that failure — never re-silence it.
git_stage_all () {
  local repo="$1"
  local lock="${repo}/.git/index.lock"
  local max_age="${GIT_LOCK_MAX_AGE_S:-1800}"
  local err rc now lock_m

  err="$(git -C "${repo}" add -A 2>&1)"; rc=$?
  if [ "${rc}" -ne 0 ] && [ -f "${lock}" ]; then
    now="$(date +%s 2>/dev/null)"
    # mtime: BSD stat first (macOS), then GNU stat (Linux); fall back to "now"
    # so an unreadable mtime is treated as a fresh lock (never stolen).
    lock_m="$(stat -f %m "${lock}" 2>/dev/null || stat -c %Y "${lock}" 2>/dev/null || echo "${now}")"
    if [ "$(( now - lock_m ))" -gt "${max_age}" ] && ! pgrep -x git >/dev/null 2>&1; then
      echo "  (clearing stale ${lock}: $(( (now - lock_m) / 60 )) min old, no git process running)" >&2
      rm -f "${lock}" 2>/dev/null
      err="$(git -C "${repo}" add -A 2>&1)"; rc=$?
    fi
  fi
  if [ "${rc}" -ne 0 ]; then
    printf '%s\n' "${err}" >&2
  fi
  return "${rc}"
}
