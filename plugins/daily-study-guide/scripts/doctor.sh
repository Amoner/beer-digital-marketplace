#!/usr/bin/env bash
# Beer Digital - daily-study-guide
# Read-only health/config check for the daily-study-guide plugin.
#
#   Usage: doctor.sh [anything]   (args are accepted and ignored)
#
# Prints a sectioned report on dependencies, paths & data, models & budget,
# publishing config, and the currently-set STUDYGUIDE_* env vars, then a
# one-line overall verdict.
#
# This is a DIAGNOSTIC ONLY. It NEVER calls `claude -p`, never writes, moves,
# or deletes anything, and never changes any state. It only inspects the
# environment and the filesystem (and may run `command -v`, `claude --version`,
# `jq --version`, and read-only `git` queries). It always exits 0, and degrades
# gracefully if `jq` is missing (falls back to line counts).
#
# Config (read, never changed) — same names/defaults as generate-guide.sh and
# build-wiki.sh:
#   CLAUDE_BIN (default claude), STUDYGUIDE_INDEX
#   (default ~/.claude/study-guide/sessions.jsonl), STUDYGUIDE_DIR
#   (default ~/study-guides), STUDYGUIDE_SUMMARY_DIR
#   (default ~/.claude/study-guide/summaries), STUDYGUIDE_WIKI_DIR
#   (default $STUDYGUIDE_GIT_DIR/wiki if set, else $STUDYGUIDE_DIR/wiki),
#   STUDYGUIDE_GIT_DIR, STUDYGUIDE_MODEL (default sonnet),
#   STUDYGUIDE_SUMMARY_MODEL (default haiku), STUDYGUIDE_MAX_TOKENS
#   (default 120000), STUDYGUIDE_PUSH_ALLOW_SECRETS.
#
# bash-3.2 friendly. (No associative arrays, no mapfile/readarray, no `local -n`;
# `local` only inside functions.)

set -uo pipefail

# ---- resolve config (mirror generate-guide.sh / build-wiki.sh) -------------
CLAUDE_BIN="${CLAUDE_BIN:-claude}"
INDEX_FILE="${STUDYGUIDE_INDEX:-${HOME}/.claude/study-guide/sessions.jsonl}"
OUTPUT_DIR="${STUDYGUIDE_DIR:-${HOME}/study-guides}"
SUMMARY_DIR="${STUDYGUIDE_SUMMARY_DIR:-${HOME}/.claude/study-guide/summaries}"
GIT_DIR="${STUDYGUIDE_GIT_DIR:-}"
MODEL="${STUDYGUIDE_MODEL:-sonnet}"
SUMMARY_MODEL="${STUDYGUIDE_SUMMARY_MODEL:-haiku}"
MAX_TOKENS="${STUDYGUIDE_MAX_TOKENS:-120000}"
MAX_BYTES="${STUDYGUIDE_MAX_BYTES:-$(( MAX_TOKENS * 4 ))}"
ALLOW_SECRETS="${STUDYGUIDE_PUSH_ALLOW_SECRETS:-0}"

# wiki dir is resolved exactly like build-wiki.sh
if [ -n "${STUDYGUIDE_WIKI_DIR:-}" ]; then
  WIKI_DIR="${STUDYGUIDE_WIKI_DIR}"
elif [ -n "${GIT_DIR}" ]; then
  WIKI_DIR="${GIT_DIR}/wiki"
else
  WIKI_DIR="${OUTPUT_DIR}/wiki"
fi

TODAY="$(date +%F)"
HAVE_JQ=0
command -v jq >/dev/null 2>&1 && HAVE_JQ=1

# ---- helpers ---------------------------------------------------------------
# Count files matching a glob in a dir, without tripping on "no match". $1=dir
# $2=pattern. Echoes an integer.
count_glob () {
  local dir="$1" pat="$2" c=0 f
  [ -d "${dir}" ] || { echo 0; return; }
  for f in "${dir}"/${pat}; do
    [ -e "${f}" ] && c=$((c + 1))
  done
  echo "${c}"
}

# Count immediate subdirectories of a dir. $1=dir
count_subdirs () {
  local dir="$1" c=0 f
  [ -d "${dir}" ] || { echo 0; return; }
  for f in "${dir}"/*; do
    [ -d "${f}" ] && c=$((c + 1))
  done
  echo "${c}"
}

section () { echo; echo "== $1 =="; }

# ---- Dependencies ----------------------------------------------------------
section "Dependencies"
if command -v "${CLAUDE_BIN}" >/dev/null 2>&1; then
  cver="$("${CLAUDE_BIN}" --version 2>/dev/null | head -n1)"
  [ -z "${cver}" ] && cver="(version unknown)"
  echo "[ok]      claude (CLAUDE_BIN='${CLAUDE_BIN}') found — ${cver}"
else
  echo "[MISSING] claude (CLAUDE_BIN='${CLAUDE_BIN}') NOT found on PATH — required for generating guides."
  echo "          Set CLAUDE_BIN to the full path of the Claude Code CLI, or install it."
fi
if [ "${HAVE_JQ}" = "1" ]; then
  jver="$(jq --version 2>/dev/null | head -n1)"
  [ -z "${jver}" ] && jver="(version unknown)"
  echo "[ok]      jq found — ${jver}"
else
  echo "[MISSING] jq NOT found on PATH — required for generating guides (macOS: brew install jq, Debian/Ubuntu: apt-get install jq)."
fi

# ---- Paths & data ----------------------------------------------------------
section "Paths & data"

# session index
if [ -f "${INDEX_FILE}" ]; then
  if [ "${HAVE_JQ}" = "1" ]; then
    total="$(jq -s 'length' "${INDEX_FILE}" 2>/dev/null)"
    [ -z "${total}" ] && total="?"
    todayn="$(jq -s --arg d "${TODAY}" '[.[] | select(.date == $d)] | length' "${INDEX_FILE}" 2>/dev/null)"
    [ -z "${todayn}" ] && todayn="?"
  else
    total="$(wc -l < "${INDEX_FILE}" 2>/dev/null | tr -d ' ')"
    [ -z "${total}" ] && total="?"
    todayn="(needs jq)"
  fi
  echo "[ok]      session index: ${INDEX_FILE}"
  echo "            rows total: ${total}    rows for ${TODAY}: ${todayn}"
else
  echo "[--]      session index: ${INDEX_FILE} (not created yet — runs once a session is captured by the hook)"
fi

# output dir
if [ -d "${OUTPUT_DIR}" ]; then
  guides="$(count_glob "${OUTPUT_DIR}" 'study-guide-*.md')"
  echo "[ok]      output dir: ${OUTPUT_DIR}    guides written: ${guides}"
else
  echo "[--]      output dir: ${OUTPUT_DIR} (not created yet — made on the first guide)"
fi

# summaries dir
if [ -d "${SUMMARY_DIR}" ]; then
  ndates="$(count_subdirs "${SUMMARY_DIR}")"
  echo "[ok]      summaries dir: ${SUMMARY_DIR}    dated subdirs: ${ndates}"
else
  echo "[--]      summaries dir: ${SUMMARY_DIR} (not created yet — made on the first guide)"
fi

# wiki dir
if [ -d "${WIKI_DIR}" ]; then
  pages="$(count_glob "${WIKI_DIR}" '*.md')"
  echo "[ok]      wiki dir: ${WIKI_DIR}    pages: ${pages}"
else
  echo "[--]      wiki dir: ${WIKI_DIR} (not created yet — made by --wiki / studyguide-wiki)"
fi

# ---- Models & budget -------------------------------------------------------
section "Models & budget"
echo "  synthesis model (STUDYGUIDE_MODEL):        ${MODEL}"
echo "  per-session model (STUDYGUIDE_SUMMARY_MODEL): ${SUMMARY_MODEL}"
echo "  token budget (STUDYGUIDE_MAX_TOKENS):       ${MAX_TOKENS}"
echo "  derived byte ceiling (~4 bytes/token):      ${MAX_BYTES}"

# ---- Publishing (--push) ---------------------------------------------------
section "Publishing (--push)"
if [ -z "${GIT_DIR}" ]; then
  echo "[--]      STUDYGUIDE_GIT_DIR is unset — --push has nowhere to go (the core guide still writes locally)."
  echo "          Set it to a local clone of your private repo to enable --push."
else
  echo "          STUDYGUIDE_GIT_DIR: ${GIT_DIR}"
  if [ -d "${GIT_DIR}/.git" ]; then
    echo "[ok]      it is a git repo (.git present)."
    remotes=""
    if command -v git >/dev/null 2>&1; then
      remotes="$(git -C "${GIT_DIR}" remote 2>/dev/null | tr '\n' ' ' | sed 's/[ \t]*$//')"
    fi
    if [ -n "${remotes}" ]; then
      echo "[ok]      remotes: ${remotes}"
    else
      echo "[!!]      no git remote configured — commits would stay local until you add one."
    fi
  else
    echo "[!!]      '${GIT_DIR}' is not a git repo (no .git) — clone your private repo there first."
  fi
fi
if [ "${ALLOW_SECRETS}" = "1" ]; then
  echo "          Secret scan on push: OVERRIDDEN (STUDYGUIDE_PUSH_ALLOW_SECRETS=1 / --allow-secrets) — pushes proceed even if secrets are found."
else
  echo "          Secret scan on push: active — a hit blocks the push (override with STUDYGUIDE_PUSH_ALLOW_SECRETS=1 or --allow-secrets)."
fi

# ---- Active env ------------------------------------------------------------
section "Active env (currently-set STUDYGUIDE_* vars)"
any_env=0
# Portable: list env, keep STUDYGUIDE_* assignments. No associative arrays.
while IFS= read -r line; do
  case "${line}" in
    STUDYGUIDE_*=*) echo "  ${line}"; any_env=1 ;;
  esac
done <<EOF
$(env | sort)
EOF
[ "${any_env}" = "0" ] && echo "  (none set — using defaults)"

# ---- Verdict ---------------------------------------------------------------
section "Verdict"
have_claude=0
command -v "${CLAUDE_BIN}" >/dev/null 2>&1 && have_claude=1
if [ "${have_claude}" = "1" ] && [ "${HAVE_JQ}" = "1" ]; then
  echo "READY — claude and jq are both present; you can generate guides."
else
  missing=""
  [ "${have_claude}" != "1" ] && missing="${missing} claude"
  [ "${HAVE_JQ}" != "1" ] && missing="${missing} jq"
  echo "NOT READY — missing:${missing}."
  if [ "${HAVE_JQ}" != "1" ]; then
    echo "  Install jq:    brew install jq    (or: apt-get install jq)"
  fi
  if [ "${have_claude}" != "1" ]; then
    echo "  Install/locate the Claude Code CLI, or set CLAUDE_BIN to its full path."
  fi
fi

exit 0
