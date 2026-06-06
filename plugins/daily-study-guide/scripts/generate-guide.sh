#!/usr/bin/env bash
# Beer Digital - daily-study-guide
# Builds a study guide from a day's Claude Code sessions, can publish it to a
# private git repo, and can update a per-project Obsidian wiki.
#
#   Usage: generate-guide.sh [YYYY-MM-DD] [--research] [--backfill] [--push] [--wiki]
#                            [--focus TEXT] [--objectives TEXT] [--project NAME]
#                            [--tech "x,y,z"] [--since YYYY-MM-DD] [--until YYYY-MM-DD]
#     [YYYY-MM-DD]   target day (default: today, local time)
#     --research     append a web-researched "Further reading & what's new" section
#     --backfill     also scan ~/.claude/projects for that day's transcripts
#     --push         commit/push the guide + compacted transcripts to STUDYGUIDE_GIT_DIR
#     --wiki         after the guide, update the per-project Obsidian wiki (runs build-wiki.sh)
#     --focus TEXT       free-text learning angle/objective steer (env STUDYGUIDE_FOCUS)
#     --objectives TEXT  explicit learning objectives (env STUDYGUIDE_OBJECTIVES)
#     --project NAME     keep only sessions whose cwd basename contains NAME, case-insensitive
#                        (env STUDYGUIDE_PROJECT)
#     --tech "x,y,z"     comma list of technologies to emphasize at synthesis (env STUDYGUIDE_TECH)
#     --since DATE       start of a date range (env STUDYGUIDE_SINCE)
#     --until DATE       end of a date range (env STUDYGUIDE_UNTIL)
#     --dry-run          plan only: no claude calls, no file writes, no push; print the
#                        plan and exit 0 (env STUDYGUIDE_DRY_RUN=1)
#     --allow-secrets    proceed with --push even if the secret scan finds something
#                        (env STUDYGUIDE_PUSH_ALLOW_SECRETS=1)
#   All value-taking flags accept both "--flag value" and "--flag=value" forms; a
#   flag overrides its env-var fallback.
#
# Each per-session summary is persisted under STUDYGUIDE_SUMMARY_DIR so the wiki
# (and any future re-processing) has a durable, per-project source.
#
# Config (all optional): see README. Key vars:
#   STUDYGUIDE_DIR, STUDYGUIDE_INDEX, STUDYGUIDE_PROJECTS_DIR, STUDYGUIDE_GIT_DIR,
#   STUDYGUIDE_SUMMARY_DIR (default ~/.claude/study-guide/summaries),
#   STUDYGUIDE_INCLUDE_DIRS, STUDYGUIDE_EXCLUDE_DIRS, STUDYGUIDE_MODEL,
#   STUDYGUIDE_SUMMARY_MODEL, CLAUDE_BIN,
#   STUDYGUIDE_MAX_TOKENS (primary per-session token budget, default 120000),
#   STUDYGUIDE_MAX_BYTES (byte ceiling; derived from MAX_TOKENS unless set),
#   STUDYGUIDE_FOCUS, STUDYGUIDE_OBJECTIVES, STUDYGUIDE_TECH (study-focus steers),
#   STUDYGUIDE_PROJECT (basename substring filter, case-insensitive),
#   STUDYGUIDE_SINCE / STUDYGUIDE_UNTIL (date range),
#   STUDYGUIDE_DRY_RUN = 1 (plan only), STUDYGUIDE_PUSH_ALLOW_SECRETS = 1 (push past
#   a secret-scan hit), plus
#   STUDYGUIDE_RESEARCH / STUDYGUIDE_BACKFILL / STUDYGUIDE_PUSH / STUDYGUIDE_WIKI = 1 to force.
#
# Discoverability: after a guide is written, ${STUDYGUIDE_DIR}/INDEX.md is rebuilt
# (newest-first list of all guides with their TL;DRs).
#
# bash-3.2 friendly.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Shared best-effort secret scanner (defines scan_for_secrets). Degrade
# gracefully if it is missing — the --push path treats "no scan available" as a
# distinct, fail-safe case below.
[ -f "${SCRIPT_DIR}/lib-secrets.sh" ] && . "${SCRIPT_DIR}/lib-secrets.sh"
# git staging with stale-index.lock self-healing (see lib-git.sh for why)
[ -f "${SCRIPT_DIR}/lib-git.sh" ] && . "${SCRIPT_DIR}/lib-git.sh"

INDEX_FILE="${STUDYGUIDE_INDEX:-${HOME}/.claude/study-guide/sessions.jsonl}"
OUTPUT_DIR="${STUDYGUIDE_DIR:-${HOME}/study-guides}"
PROJ_DIR="${STUDYGUIDE_PROJECTS_DIR:-${HOME}/.claude/projects}"
GUARD_DIR="${HOME}/.claude/study-guide/.captured"
SUMMARY_DIR="${STUDYGUIDE_SUMMARY_DIR:-${HOME}/.claude/study-guide/summaries}"
GIT_DIR="${STUDYGUIDE_GIT_DIR:-}"
INCLUDE_DIRS="${STUDYGUIDE_INCLUDE_DIRS:-}"
EXCLUDE_DIRS="${STUDYGUIDE_EXCLUDE_DIRS:-}"
MODEL="${STUDYGUIDE_MODEL:-sonnet}"
SUMMARY_MODEL="${STUDYGUIDE_SUMMARY_MODEL:-haiku}"
# Token budget per per-session prompt. Haiku 4.5 is a 200K-token model and does
# NOT get the 1M window, so we keep the transcript portion well under that to
# leave room for the instructions and the model's output. ~4 chars/token, so the
# byte ceiling is derived from this unless STUDYGUIDE_MAX_BYTES is set explicitly.
MAX_TOKENS="${STUDYGUIDE_MAX_TOKENS:-120000}"
MAX_BYTES="${STUDYGUIDE_MAX_BYTES:-$(( MAX_TOKENS * 4 ))}"
CHARS_PER_TOKEN="${STUDYGUIDE_CHARS_PER_TOKEN:-4}"
BARE="${STUDYGUIDE_BARE:-0}"
CLAUDE_BIN="${CLAUDE_BIN:-claude}"

export STUDYGUIDE_INTERNAL=1

DATE=""
RESEARCH="${STUDYGUIDE_RESEARCH:-0}"
BACKFILL="${STUDYGUIDE_BACKFILL:-0}"
PUSH="${STUDYGUIDE_PUSH:-0}"
WIKI="${STUDYGUIDE_WIKI:-0}"
# New steers: flag overrides env-var fallback (set below to env, then flags win).
FOCUS="${STUDYGUIDE_FOCUS:-}"
OBJECTIVES="${STUDYGUIDE_OBJECTIVES:-}"
PROJECT="${STUDYGUIDE_PROJECT:-}"
TECH="${STUDYGUIDE_TECH:-}"
SINCE="${STUDYGUIDE_SINCE:-}"
UNTIL="${STUDYGUIDE_UNTIL:-}"
DRY_RUN="${STUDYGUIDE_DRY_RUN:-0}"
ALLOW_SECRETS="${STUDYGUIDE_PUSH_ALLOW_SECRETS:-0}"

# Parse args: a while/shift loop so value-taking flags can consume their value.
# Supports both "--flag value" and "--flag=value". A flag wins over its env var.
while [ "$#" -gt 0 ]; do
  arg="$1"
  case "${arg}" in
    --research|--deep|deep|research) RESEARCH=1 ;;
    --backfill|--full|full|backfill) BACKFILL=1 ;;
    --push|push) PUSH=1 ;;
    --wiki|wiki) WIKI=1 ;;
    --focus=*)      FOCUS="${arg#*=}" ;;
    --focus)        shift; FOCUS="${1:-}" ;;
    --objectives=*) OBJECTIVES="${arg#*=}" ;;
    --objectives)   shift; OBJECTIVES="${1:-}" ;;
    --project=*)    PROJECT="${arg#*=}" ;;
    --project)      shift; PROJECT="${1:-}" ;;
    --tech=*)       TECH="${arg#*=}" ;;
    --tech)         shift; TECH="${1:-}" ;;
    --since=*)      SINCE="${arg#*=}" ;;
    --since)        shift; SINCE="${1:-}" ;;
    --until=*)      UNTIL="${arg#*=}" ;;
    --until)        shift; UNTIL="${1:-}" ;;
    --dry-run|--dry|dry-run) DRY_RUN=1 ;;
    --allow-secrets|allow-secrets) ALLOW_SECRETS=1 ;;
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) DATE="${arg}" ;;
    *) : ;;
  esac
  shift
done
[ -z "${DATE}" ] && DATE="$(date +%F)"

# Resolve the date range. If neither --since nor --until is set, behavior is the
# single-day DATE path exactly as before. If only one bound is given, default the
# other to DATE. RANGE=1 only when the span is wider than a single day.
RANGE=0
GUIDE_DATE_PHRASE="${DATE}"      # used in titles/prompts
GUIDE_FILE_TAG="${DATE}"         # used in the output filename
if [ -n "${SINCE}" ] || [ -n "${UNTIL}" ]; then
  [ -z "${SINCE}" ] && SINCE="${DATE}"
  [ -z "${UNTIL}" ] && UNTIL="${DATE}"
  if [ "${SINCE}" != "${UNTIL}" ]; then
    RANGE=1
    GUIDE_DATE_PHRASE="${SINCE} to ${UNTIL}"
    GUIDE_FILE_TAG="${SINCE}_to_${UNTIL}"
    # Commit/wiki labels key off DATE; point it at the range end.
    DATE="${UNTIL}"
  fi
fi

# Build the STUDY FOCUS directive block once (empty unless a steer is set).
FOCUS_BLOCK=""
if [ -n "${OBJECTIVES}" ] || [ -n "${FOCUS}" ] || [ -n "${TECH}" ]; then
  FOCUS_BLOCK="STUDY FOCUS (user-specified — honor these):"
  [ -n "${OBJECTIVES}" ] && FOCUS_BLOCK="${FOCUS_BLOCK}
- Learning objectives: ${OBJECTIVES}"
  [ -n "${FOCUS}" ] && FOCUS_BLOCK="${FOCUS_BLOCK}
- Focus / angle: ${FOCUS}"
  [ -n "${TECH}" ] && FOCUS_BLOCK="${FOCUS_BLOCK}
- Emphasize these technologies (give them extra depth; still cover everything else briefly): ${TECH}"
fi

run_claude () {
  local m="$1"; local pre=()
  [ "${BARE}" = "1" ] && pre=(--bare)
  if [ -n "${m}" ]; then "${CLAUDE_BIN}" "${pre[@]+"${pre[@]}"}" -p --model "${m}"
  else "${CLAUDE_BIN}" "${pre[@]+"${pre[@]}"}" -p; fi
}
research_claude () {
  local m="$1"
  if [ -n "${m}" ]; then
    "${CLAUDE_BIN}" -p --allowedTools "WebSearch,WebFetch" --permission-mode acceptEdits --max-turns 12 --model "${m}"
  else
    "${CLAUDE_BIN}" -p --allowedTools "WebSearch,WebFetch" --permission-mode acceptEdits --max-turns 12
  fi
}
path_has_prefix () {
  local cwd="$1" list="$2" p oldifs="$IFS"
  IFS=:
  for p in ${list}; do
    [ -z "${p}" ] && continue
    case "${cwd}" in "${p}"*) IFS="${oldifs}"; return 0 ;; esac
  done
  IFS="${oldifs}"; return 1
}
# Rebuild ${OUTPUT_DIR}/INDEX.md from every study-guide-*.md (newest first).
# Full rebuild every call (idempotent); skips unreadable files. Never calls claude.
rebuild_index () {
  local idx="${OUTPUT_DIR}/INDEX.md" tmp f title tldr base
  # Reverse-lexical sort = newest first (ISO dates sort lexically; range files
  # study-guide-<a>_to_<b>.md slot in by their start date, which is fine).
  tmp="$(mktemp "${OUTPUT_DIR}/.index.XXXXXX" 2>/dev/null)" || tmp="${idx}.tmp.$$"
  {
    echo "# Study Guides — Index"
    echo
    echo "_Auto-generated by daily-study-guide. Newest first._"
    echo
  } > "${tmp}"
  for f in $(ls -1 "${OUTPUT_DIR}"/study-guide-*.md 2>/dev/null | sort -r); do
    [ -r "${f}" ] || continue
    base="$(basename "${f}")"
    # First "# " line = H1 title; first "**TL;DR:**" line = summary.
    title="$(grep -m1 '^# ' "${f}" 2>/dev/null | sed 's/^# //')"
    [ -z "${title}" ] && title="${base}"
    tldr="$(grep -m1 '\*\*TL;DR:\*\*' "${f}" 2>/dev/null | sed 's/.*\*\*TL;DR:\*\*[[:space:]]*//')"
    [ -z "${tldr}" ] && tldr="(no summary)"
    printf -- '- [%s](./%s) — %s\n' "${title}" "${base}" "${tldr}" >> "${tmp}"
  done
  mv -f "${tmp}" "${idx}" 2>/dev/null || { cat "${tmp}" > "${idx}" 2>/dev/null; rm -f "${tmp}" 2>/dev/null; }
}
push_to_repo () {
  local repo="${GIT_DIR}"
  if [ -z "${repo}" ]; then
    echo "  (--push: set STUDYGUIDE_GIT_DIR to a local clone of your private repo; skipping push)" >&2; return
  fi
  if [ ! -d "${repo}/.git" ]; then
    echo "  (--push: '${repo}' is not a git repo; clone your private repo there first; skipping push)" >&2; return
  fi
  mkdir -p "${repo}/guides" "${repo}/transcripts/${DATE}"
  cp "${OUT_FILE}" "${repo}/guides/study-guide-${GUIDE_FILE_TAG}.md" 2>/dev/null || true
  cp "${WORK}"/c_*.jsonl "${repo}/transcripts/${DATE}/" 2>/dev/null || true
  # Surface staging failures — a silenced `git add` here once turned a stale
  # index.lock into a bogus "nothing new to commit" (2026-06-05).
  local add_rc=0
  if type git_stage_all >/dev/null 2>&1; then
    git_stage_all "${repo}" || add_rc=$?
  else
    git -C "${repo}" add -A || add_rc=$?
  fi
  if [ "${add_rc}" -ne 0 ]; then
    echo "  (--push: 'git add' failed in ${repo} — see error above; skipping push so the failure is visible, files remain in the working tree)" >&2
    return
  fi

  # Secret scan: gate the commit on the SAME files we just staged for this run.
  local scan_files=() sf
  [ -f "${repo}/guides/study-guide-${GUIDE_FILE_TAG}.md" ] && scan_files+=("${repo}/guides/study-guide-${GUIDE_FILE_TAG}.md")
  for sf in "${repo}/transcripts/${DATE}"/*.jsonl; do
    [ -f "${sf}" ] && scan_files+=("${sf}")
  done
  if command -v scan_for_secrets >/dev/null 2>&1 || type scan_for_secrets >/dev/null 2>&1; then
    local findings=""
    if [ "${#scan_files[@]}" -gt 0 ]; then
      findings="$(scan_for_secrets "${scan_files[@]}")"
    fi
    if [ -n "${findings}" ]; then
      if [ "${ALLOW_SECRETS}" = "1" ]; then
        echo "  (--push: secret scan flagged the following, but --allow-secrets is set — pushing anyway)" >&2
        printf '%s\n' "${findings}" >&2
      else
        echo "  (--push: refusing to push to protect credentials — the secret scan flagged:)" >&2
        printf '%s\n' "${findings}" >&2
        echo "  Review the files above, then re-run with --allow-secrets (or STUDYGUIDE_PUSH_ALLOW_SECRETS=1) to push anyway." >&2
        git -C "${repo}" reset -q 2>/dev/null
        return
      fi
    fi
  else
    # Scanner unavailable: fail safe — only proceed if the user opted in.
    if [ "${ALLOW_SECRETS}" = "1" ]; then
      echo "  (--push: secret scanner unavailable; --allow-secrets is set — pushing without a scan)" >&2
    else
      echo "  (--push: secret scanner unavailable (lib-secrets.sh not found); skipping push as a precaution. Re-run with --allow-secrets to push without a scan.)" >&2
      git -C "${repo}" reset -q 2>/dev/null
      return
    fi
  fi

  if git -C "${repo}" diff --cached --quiet 2>/dev/null; then
    echo "  (--push: nothing new to commit)"; return
  fi
  if ! git -C "${repo}" commit -q -m "study guide ${DATE} (${n} session(s))" 2>/dev/null; then
    echo "  (--push: commit failed)" >&2; return
  fi
  if git -C "${repo}" push -q 2>/dev/null; then
    echo "Pushed guide + compacted transcripts to your repo (${repo})."
  else
    echo "  (--push: committed locally, but 'git push' failed - check the repo's remote/auth)" >&2
  fi
}

# ---- preflight ------------------------------------------------------------
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required. Install it (macOS: brew install jq, Debian/Ubuntu: apt-get install jq)." >&2
  exit 1
fi
if ! command -v "${CLAUDE_BIN}" >/dev/null 2>&1; then
  echo "ERROR: '${CLAUDE_BIN}' not found on PATH. Set CLAUDE_BIN to the full path of the Claude Code CLI." >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}"
find "${GUARD_DIR}" -type f -mtime +7 -delete 2>/dev/null || true

# ---- gather sessions ------------------------------------------------------
ENTRIES=()
if [ -f "${INDEX_FILE}" ]; then
  if [ "${RANGE}" = "1" ]; then
    while IFS= read -r line; do
      [ -n "${line}" ] && ENTRIES+=("${line}")
    done < <(jq -c --arg since "${SINCE}" --arg until "${UNTIL}" \
      'select(.date >= $since and .date <= $until and .transcript_path != null)' "${INDEX_FILE}" 2>/dev/null)
  else
    while IFS= read -r line; do
      [ -n "${line}" ] && ENTRIES+=("${line}")
    done < <(jq -c --arg d "${DATE}" 'select(.date == $d and .transcript_path != null)' "${INDEX_FILE}" 2>/dev/null)
  fi
fi
# Drop indexed sessions whose transcript no longer exists on disk. Resumed or
# compacted sessions leave a dead transcript_path behind; keeping them caused
# the run to fall through to "Nothing to summarize" instead of backfilling.
# SEEN_PATHS doubles as a dedup set so a later --backfill scan won't re-add a
# file the index already contributed.
PRUNED=()
SEEN_PATHS=$'\n'
for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
  etp="$(printf '%s' "${entry}" | jq -r '.transcript_path // ""')"
  [ -n "${etp}" ] && [ -f "${etp}" ] || continue
  # one summary per transcript: a resumed session can be indexed twice (e.g.
  # under both "clear" and "other"); skip a path we've already kept.
  case "${SEEN_PATHS}" in *$'\n'"${etp}"$'\n'*) continue ;; esac
  PRUNED+=("${entry}")
  SEEN_PATHS="${SEEN_PATHS}${etp}"$'\n'
done
ENTRIES=("${PRUNED[@]+"${PRUNED[@]}"}")
# Auto-enable backfill when no indexed session has a live transcript. This now
# covers both "nothing recorded" and "everything recorded points at a dead
# path" (previously only the former triggered the disk scan).
if [ "${#ENTRIES[@]}" -eq 0 ] && [ "${BACKFILL}" != "1" ]; then
  echo "No indexed sessions with on-disk transcripts for ${GUIDE_DATE_PHRASE}; scanning ${PROJ_DIR} ..." >&2
  BACKFILL=1
fi
if [ "${BACKFILL}" = "1" ]; then
  if [ -d "${PROJ_DIR}" ]; then
    if [ "${RANGE}" = "1" ]; then
      bf_files="$(find "${PROJ_DIR}" -type f -name '*.jsonl' -newermt "${SINCE} 00:00:00" ! -newermt "${UNTIL} 23:59:59" 2>/dev/null)"
    else
      bf_files="$(find "${PROJ_DIR}" -type f -name '*.jsonl' -newermt "${DATE} 00:00:00" ! -newermt "${DATE} 23:59:59" 2>/dev/null)"
    fi
    [ -z "${bf_files}" ] && echo "  (backfill found no transcripts dated ${GUIDE_DATE_PHRASE} under ${PROJ_DIR})" >&2
    while IFS= read -r f; do
      [ -z "${f}" ] && continue
      # dedup: skip transcripts the index already contributed (avoids double-
      # counting when --backfill runs alongside live indexed sessions)
      case "${SEEN_PATHS}" in *$'\n'"${f}"$'\n'*) continue ;; esac
      bf_cwd="$(head -n 60 "${f}" 2>/dev/null | jq -r 'select(.cwd!=null) | .cwd' 2>/dev/null | head -n1)"
      [ -z "${bf_cwd}" ] && bf_cwd="$(dirname "${f}")"
      entry="$(jq -nc --arg d "${DATE}" --arg p "${f}" --arg c "${bf_cwd}" '{date:$d,transcript_path:$p,cwd:$c,reason:"backfill"}')"
      ENTRIES+=("${entry}")
      SEEN_PATHS="${SEEN_PATHS}${f}"$'\n'
    done <<< "${bf_files}"
  else
    echo "  (backfill skipped: ${PROJ_DIR} not found)" >&2
  fi
fi
if [ -n "${INCLUDE_DIRS}" ] || [ -n "${EXCLUDE_DIRS}" ]; then
  FILTERED=()
  for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
    ecwd="$(printf '%s' "${entry}" | jq -r '.cwd // ""')"
    keep=1
    if [ -n "${INCLUDE_DIRS}" ]; then
      if path_has_prefix "${ecwd}" "${INCLUDE_DIRS}"; then keep=1; else keep=0; fi
    fi
    if [ "${keep}" = "1" ] && [ -n "${EXCLUDE_DIRS}" ]; then
      if path_has_prefix "${ecwd}" "${EXCLUDE_DIRS}"; then keep=0; fi
    fi
    [ "${keep}" = "1" ] && FILTERED+=("${entry}")
  done
  ENTRIES=("${FILTERED[@]+"${FILTERED[@]}"}")
fi

# --project: keep only entries whose cwd basename contains PROJECT (case-insensitive).
if [ -n "${PROJECT}" ]; then
  proj_needle="$(printf '%s' "${PROJECT}" | tr '[:upper:]' '[:lower:]')"
  PFILTERED=()
  for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
    ecwd="$(printf '%s' "${entry}" | jq -r '.cwd // ""')"
    ebase="$(basename "${ecwd}" 2>/dev/null)"
    ebase_lc="$(printf '%s' "${ebase}" | tr '[:upper:]' '[:lower:]')"
    case "${ebase_lc}" in *"${proj_needle}"*) PFILTERED+=("${entry}") ;; esac
  done
  ENTRIES=("${PFILTERED[@]+"${PFILTERED[@]}"}")
  if [ "${#ENTRIES[@]}" -eq 0 ]; then
    echo "No sessions matching --project '${PROJECT}' for ${GUIDE_DATE_PHRASE}. Nothing to summarize."
    exit 0
  fi
fi

# ---- compaction filters ---------------------------------------------------
JQ_COMPACT='
def clip($n): if type=="string" and (length>$n) then .[0:$n]+"...[clipped]" else . end;
def block:
  if type=="object" then
    if .type=="tool_result" then {tool_result:"<omitted>"}
    elif .type=="tool_use" then {tool:(.name//"tool"), input:((.input|tostring)|clip(300))}
    elif (.text!=null) then {text:(.text|clip(800))}
    elif .type=="thinking" then {thinking:((.thinking//"")|clip(800))}
    elif .type=="image" then {image:"<omitted>"}
    else {} end
  else {text:((.|tostring)|clip(800))} end;
. as $l | (($l.message) // $l) as $m
| {
    t: ($l.type // $m.role // "?"),
    c: ( if (($m.content)|type)=="array"  then [ $m.content[] | block ]
         elif (($m.content)|type)=="string" then [ {text:($m.content|clip(800))} ]
         else [] end )
  }
| select((.c|length)>0)
'
JQ_COMPRESS='
def walk(f): . as $in
  | if type=="object" then reduce keys_unsorted[] as $k ({}; .[$k] |= ($in[$k] | walk(f))) | f
    elif type=="array" then map(walk(f)) | f
    else f end;
walk(if type=="string" and (length>600) then .[0:600]+"...[truncated]" else . end)
'
compact_transcript () {
  local src="$1" out="$2"
  jq -c "${JQ_COMPACT}" "${src}" > "${out}" 2>/dev/null || : > "${out}"
  if [ ! -s "${out}" ]; then
    jq -c "${JQ_COMPRESS}" "${src}" > "${out}" 2>/dev/null || head -c "${MAX_BYTES}" "${src}" > "${out}"
  fi
}

# Split a compacted transcript into <= budget-byte chunks (whole lines), writing
# chunk files ${prefix}.000, .001, ... and echoing the count.
split_into_chunks () {
  local src="$1" prefix="$2" budget="$3"
  # idx = index of the chunk file currently open for the running (whole-line)
  # accumulator. wrote = highest chunk index that has actually received a write,
  # so the END count never includes a phantom empty trailing file.
  awk -v budget="${budget}" -v prefix="${prefix}" '
    BEGIN { idx=0; cur=0; wrote=-1; f=sprintf("%s.%03d", prefix, idx) }
    {
      line=$0
      L=length(line)+1
      # A single line longer than the budget would produce an oversized chunk.
      # Hard-split it into budget-sized fragments, each in its own chunk file.
      if (L>budget) {
        # Flush any in-progress chunk first so fragments start clean.
        if (cur>0) { close(f); idx++; cur=0; f=sprintf("%s.%03d", prefix, idx) }
        # Reserve one byte for the trailing newline print adds.
        frag = (budget>1 ? budget-1 : 1)
        n=length(line)
        pos=1
        while (pos<=n) {
          fragf=sprintf("%s.%03d", prefix, idx)
          print substr(line, pos, frag) > fragf
          close(fragf)
          if (idx>wrote) wrote=idx
          idx++
          pos+=frag
        }
        cur=0
        f=sprintf("%s.%03d", prefix, idx)
        next
      }
      if (cur>0 && cur+L>budget) { close(f); idx++; cur=0; f=sprintf("%s.%03d", prefix, idx) }
      print line >> f; cur+=L
      if (idx>wrote) wrote=idx
    }
    END { print (wrote<0 ? 1 : wrote+1) }
  ' "${src}"
}

# Summarize ONE compacted transcript file. Chunks if needed, summarizes each
# chunk with the summary model, then merges partials into one session summary.
# Retries a chunk at half budget if the model rejects it as too long.
# Args: <compacted_file> <cwd> <workdir> <tag>   -> prints the summary to stdout
summarize_session () {
  local cfile="$1" cwd="$2" wd="$3" tag="$4"
  local budget=$(( MAX_TOKENS * CHARS_PER_TOKEN ))
  local cprefix="${wd}/chunk_${tag}"
  local nchunks
  nchunks="$(split_into_chunks "${cfile}" "${cprefix}" "${budget}" | tail -1)"
  [ -z "${nchunks}" ] && nchunks=1

  local i=0 part partfile partsfile="${wd}/parts_${tag}.md"
  : > "${partsfile}"
  while [ "${i}" -lt "${nchunks}" ]; do
    partfile="$(printf '%s.%03d' "${cprefix}" "${i}")"
    [ -f "${partfile}" ] || { i=$((i+1)); continue; }
    local label=""
    [ "${nchunks}" -gt 1 ] && label=" (part $((i+1)) of ${nchunks})"
    local pf="${wd}/pp_${tag}_${i}.txt"
    {
      cat <<PROMPT
You are reviewing ONE Claude Code session transcript${label} (compacted JSON lines: tool outputs dropped, long strings clipped). The working directory was: ${cwd}

Write a tight summary as Markdown, using exactly these headers:

### Goal
One or two sentences on what the user was trying to accomplish.
### What was done
3-8 bullets of concrete work. If this is a part of a longer session, summarize just what this part shows.
### Why this approach
The reasoning behind the main choices, INCLUDING alternatives considered and why this one was chosen.
### Tech & tools
Languages, frameworks, libraries, CLIs, services actually used.
### What didn't work
Dead ends, failed attempts, bugs hit, and why. OMIT this header if genuinely none.
### Decisions & tradeoffs
Key choices and what was weighed. Omit this header if none.
### Learned / gotchas
Notable lessons or pitfalls. Omit this header if none.
### Open threads
Unfinished work or next steps. Omit this header if none.

Rules: base everything ONLY on the transcript - do not invent. Be concise. Do NOT use any tools; output only the Markdown summary.

----- TRANSCRIPT -----
PROMPT
      cat "${partfile}"
    } > "${pf}"

    # progress per part: big transcripts chunk into several model calls and the
    # log was otherwise silent for the duration (≈10 min/MB observed)
    [ "${nchunks}" -gt 1 ] && echo "    part $((i+1)) of ${nchunks} ..." >&2
    part="$(run_claude "${SUMMARY_MODEL}" < "${pf}" 2> "${wd}/e_${tag}_${i}.txt")"
    # Retry smaller if the model rejected the prompt as too long.
    if [ -z "${part}" ] && grep -qi "too long\|prompt is too long\|exceed" "${wd}/e_${tag}_${i}.txt" 2>/dev/null; then
      echo "    (part $((i+1)) too long; retrying at half size)" >&2
      local half=$(( budget / 2 ))
      local rprefix="${wd}/rechunk_${tag}_${i}"
      local rn; rn="$(split_into_chunks "${partfile}" "${rprefix}" "${half}" | tail -1)"
      [ -z "${rn}" ] && rn=1
      local j=0 rfile rpart
      while [ "${j}" -lt "${rn}" ]; do
        rfile="$(printf '%s.%03d' "${rprefix}" "${j}")"
        [ -f "${rfile}" ] || { j=$((j+1)); continue; }
        {
          printf 'Summarize this PART of a Claude Code session transcript (working dir %s) in a few Markdown bullets under a "### What was done" header; be concise, invent nothing, use no tools.\n\n----- TRANSCRIPT -----\n' "${cwd}"
          cat "${rfile}"
        } > "${wd}/rp_${tag}_${i}_${j}.txt"
        rpart="$(run_claude "${SUMMARY_MODEL}" < "${wd}/rp_${tag}_${i}_${j}.txt" 2>/dev/null)"
        if [ -n "${rpart}" ]; then
          printf '%s\n\n' "${rpart}" >> "${partsfile}"
        else
          # Never drop a piece silently: warn and leave a visible loss marker.
          echo "    WARNING: session ${tag} part $((i+1)) re-chunk piece $((j+1)) of ${rn}: summary failed - content not captured." >&2
          printf '> _[part %s of %s (re-chunk piece %s of %s): summary failed — content not captured]_\n\n' "$((i+1))" "${nchunks}" "$((j+1))" "${rn}" >> "${partsfile}"
        fi
        j=$((j+1))
      done
    elif [ -n "${part}" ]; then
      printf '%s\n\n' "${part}" >> "${partsfile}"
    else
      # Empty output that is NOT a length error (network/rate-limit/auth/timeout).
      # Do not silently drop the chunk: warn and record a visible loss marker.
      echo "    WARNING: session ${tag} part $((i+1)) of ${nchunks}: summary failed (no length error) - content not captured." >&2
      printf '> _[part %s of %s: summary failed — content not captured]_\n\n' "$((i+1))" "${nchunks}" >> "${partsfile}"
    fi
    i=$((i+1))
  done

  if [ ! -s "${partsfile}" ]; then
    echo "_(Summary unavailable for this session.)_"
    return 0
  fi

  # One chunk -> the part IS the summary. Multiple -> merge into one.
  if [ "${nchunks}" -le 1 ]; then
    cat "${partsfile}"
    return 0
  fi

  local mf="${wd}/merge_${tag}.txt"
  {
    cat <<PROMPT
These are summaries of consecutive PARTS of a single Claude Code session (working directory ${cwd}), in order. Merge them into ONE coherent session summary using exactly these headers: ### Goal, ### What was done, ### Why this approach, ### Tech & tools, ### What didn't work (omit if genuinely none), ### Decisions & tradeoffs (omit if none), ### Learned / gotchas (omit if none), ### Open threads (omit if none).

De-duplicate across parts; reflect the WHOLE session including the later parts. Invent nothing. Do NOT use any tools; output only the merged Markdown summary.

----- PART SUMMARIES -----
PROMPT
    cat "${partsfile}"
  } > "${mf}"
  local merged; merged="$(run_claude "${MODEL}" < "${mf}" 2>/dev/null)"
  if [ -n "${merged}" ]; then printf '%s\n' "${merged}"; else cat "${partsfile}"; fi
}
WORK=""
OUT_FILE=""
n=0
generate_guide () {
  WORK="$(mktemp -d)"
  [ -n "${WORK}" ] && [ -d "${WORK}" ] || { echo "ERROR: failed to create temp working dir." >&2; return 1; }
  local SUMMARIES="${WORK}/summaries.md"
  : > "${SUMMARIES}"
  local seen="" entry tpath cwd proj safe_proj cfile pfile summary
  # Cost notice: this command calls the Claude API.
  echo "Summarizing ${n_planned} session(s) with ${SUMMARY_MODEL}, synthesizing with ${MODEL} — this calls the Claude API." >&2
  for entry in "${ENTRIES[@]}"; do
    tpath="$(printf '%s' "${entry}" | jq -r '.transcript_path')"
    cwd="$(printf '%s' "${entry}" | jq -r '.cwd // "unknown"')"
    case ":${seen}:" in *":${tpath}:"*) continue ;; esac
    seen="${seen}:${tpath}"
    if [ ! -f "${tpath}" ]; then echo "  (skipping missing transcript: ${tpath})" >&2; continue; fi
    n=$((n + 1))
    proj="$(basename "${cwd}")"
    safe_proj="$(printf '%s' "${proj}" | tr -c 'A-Za-z0-9._-' '-')"
    echo "Summarizing session ${n}: ${proj} ..." >&2
    cfile="${WORK}/c_$(printf '%02d' "${n}")-${safe_proj}.jsonl"
    compact_transcript "${tpath}" "${cfile}"
    summary="$(summarize_session "${cfile}" "${cwd}" "${WORK}" "$(printf '%02d' "${n}")")"
    [ -z "${summary}" ] && { echo "  (warning: empty summary for session ${n})" >&2; summary="_(Summary unavailable for this session.)_"; }
    # persist the per-session summary (durable per-project source for the wiki)
    mkdir -p "${SUMMARY_DIR}/${DATE}"
    {
      printf '<!-- studyguide project="%s" date="%s" -->\n' "${proj}" "${DATE}"
      printf '%s\n' "${summary}"
    } > "${SUMMARY_DIR}/${DATE}/$(printf '%02d' "${n}")-${safe_proj}.md"
    {
      echo "## Session ${n} - ${proj}"
      echo "_Working directory: \`${cwd}\`_"; echo
      printf '%s\n\n' "${summary}"
      echo "---"; echo
    } >> "${SUMMARIES}"
  done

  if [ "${n}" -eq 0 ]; then
    echo "All transcripts for ${GUIDE_DATE_PHRASE} were missing on disk. Nothing to summarize." >&2
    return 1
  fi

  OUT_FILE="${OUTPUT_DIR}/study-guide-${GUIDE_FILE_TAG}.md"
  local sfile="${WORK}/synth.txt"
  local tech_line=""
  [ -n "${TECH}" ] && tech_line="Give extra depth to these technologies where they appear: ${TECH} - but still cover everything else in the day briefly; do not drop other sessions. "
  : > "${sfile}"
  # Inject the STUDY FOCUS directive near the top (omitted entirely if unset, so
  # the zero-config output is byte-identical to before).
  [ -n "${FOCUS_BLOCK}" ] && printf '%s\n\n' "${FOCUS_BLOCK}" >> "${sfile}"
  cat >> "${sfile}" <<PROMPT
You are creating a single end-of-day STUDY GUIDE from per-session summaries of one developer's Claude Code work on ${GUIDE_DATE_PHRASE}. There are ${n} session(s) below.

Produce polished Markdown with exactly this structure:

# Study Guide - ${GUIDE_DATE_PHRASE}

**TL;DR:** 2-4 sentences on what the day added up to.

## What we worked on
Group by project or theme. For each: what was built/changed, and why it mattered.

## Tech & tools used
Consolidated list across the day, each with a one-line note on how it was used.

## Key decisions & tradeoffs
The choices worth remembering and the reasoning behind them.

## Why we chose these approaches
The reasoning behind the main approaches, including alternatives considered and why they were rejected.

## What didn't work
Dead ends, failed attempts, and bugs - what was tried that didn't pan out, and why. (Omit this section if genuinely none.)

## What I learned / gotchas
Concrete lessons, pitfalls, "next time I'll..." notes.

## Highlights worth remembering
2-5 items worth keeping for a work log, resume, or portfolio.

## Open threads & next steps
What is unfinished and the obvious next moves, grouped by project.

Rules: synthesize and de-duplicate; do not just concatenate. Be specific and faithful - do not invent. ${tech_line}Keep it skimmable. Do NOT use any tools; output only the Markdown document.

----- PER-SESSION SUMMARIES -----
PROMPT
  cat "${SUMMARIES}" >> "${sfile}"
  local guide; guide="$(run_claude "${MODEL}" < "${sfile}" 2> "${WORK}/synth_err.txt")"
  if [ -z "${guide}" ]; then
    echo "ERROR: synthesis returned no output." >&2
    cp "${SUMMARIES}" "${OUT_FILE}"
    echo "Saved raw per-session summaries to: ${OUT_FILE}"
    return 1
  fi
  printf '%s\n' "${guide}" > "${OUT_FILE}"
  echo "Study guide written to: ${OUT_FILE}"

  if [ "${RESEARCH}" = "1" ]; then
    echo "Researching further reading — LIVE web pass (WebSearch/WebFetch, up to 12 turns); may incur cost and take 1-2 min ..." >&2
    local rfile="${WORK}/research.txt"
    : > "${rfile}"
    [ -n "${FOCUS_BLOCK}" ] && printf '%s\n\n' "${FOCUS_BLOCK}" >> "${rfile}"
    cat >> "${rfile}" <<PROMPT
You are extending a developer's daily study guide (below) with a "go deeper" section. Identify the key technologies, tools, libraries, and concepts that appeared today, then use the WebSearch and WebFetch tools to find current, accurate information about them.

Output a single Markdown section titled exactly:

## Further reading & what's new

Group by topic. For each include only the lines you have good sources for:
- **Official docs** - the authoritative reference link.
- **Recent news / releases** - notable items from the last few months, with the date.
- **Go deeper** - 1-2 high-quality tutorials or deep-dives.
- **Worth learning next** - a short pointer to a logical next topic.

Rules: only include resources you actually found via search - never invent URLs. Summarize in your own words; do not paste article text. One line per item. Output ONLY the Markdown section.

----- STUDY GUIDE -----
PROMPT
    printf '%s\n' "${guide}" >> "${rfile}"
    local research; research="$(research_claude "${MODEL}" < "${rfile}" 2> "${WORK}/research_err.txt")"
    if [ -n "${research}" ]; then
      { echo; echo "---"; echo; printf '%s\n' "${research}"; } >> "${OUT_FILE}"
      echo "Added a researched 'Further reading & what's new' section."
    else
      echo "  (research pass returned nothing - left the base guide as-is)" >&2
    fi
  fi

  [ "${PUSH}" = "1" ] && push_to_repo

  # Refresh the discoverability index (full rebuild; never calls claude).
  rebuild_index
  return 0
}

trap 'rm -rf "${WORK:-}"' EXIT

# ---- plan the session set (dedup + existing-on-disk) -----------------------
# Used both for the cost notice / dry-run plan and to know how many sessions are
# real before any claude call. PLAN_LINES holds "basename\tcwd" per kept session.
n_planned=0
PLAN_LINES=""
plan_seen=""
for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
  p_tpath="$(printf '%s' "${entry}" | jq -r '.transcript_path')"
  p_cwd="$(printf '%s' "${entry}" | jq -r '.cwd // "unknown"')"
  case ":${plan_seen}:" in *":${p_tpath}:"*) continue ;; esac
  plan_seen="${plan_seen}:${p_tpath}"
  [ -f "${p_tpath}" ] || continue
  n_planned=$((n_planned + 1))
  p_base="$(basename "${p_cwd}")"
  PLAN_LINES="${PLAN_LINES}  - ${p_base}  (${p_cwd})
"
done

# ---- --dry-run: print the plan and exit before any claude call / file write --
if [ "${DRY_RUN}" = "1" ]; then
  echo "DRY RUN — planning only; no Claude API calls, no files written, no push."
  echo
  if [ "${RANGE}" = "1" ]; then
    echo "Target range: ${SINCE} to ${UNTIL}"
  else
    echo "Target date:  ${DATE}"
  fi
  echo "Sessions:     ${n_planned}"
  if [ "${n_planned}" -gt 0 ]; then
    printf '%s' "${PLAN_LINES}"
  else
    echo "  (no sessions found for ${GUIDE_DATE_PHRASE})"
  fi
  echo
  echo "Summary model:   ${SUMMARY_MODEL}"
  echo "Synthesis model: ${MODEL}"
  echo "Max tokens:      ${MAX_TOKENS}"
  echo
  echo "Optional passes:"
  echo "  research: $( [ "${RESEARCH}" = "1" ] && echo on || echo off )"
  echo "  push:     $( [ "${PUSH}" = "1" ] && echo on || echo off )"
  echo "  wiki:     $( [ "${WIKI}" = "1" ] && echo on || echo off )"
  if [ -n "${OBJECTIVES}" ] || [ -n "${FOCUS}" ] || [ -n "${TECH}" ] || [ -n "${PROJECT}" ]; then
    echo
    echo "Study steers in effect:"
    [ -n "${OBJECTIVES}" ] && echo "  objectives: ${OBJECTIVES}"
    [ -n "${FOCUS}" ]      && echo "  focus:      ${FOCUS}"
    [ -n "${TECH}" ]       && echo "  tech:       ${TECH}"
    [ -n "${PROJECT}" ]    && echo "  project:    ${PROJECT}"
  fi
  echo
  echo "Would write:  ${OUTPUT_DIR}/study-guide-${GUIDE_FILE_TAG}.md"
  if [ "${PUSH}" = "1" ]; then
    if [ -n "${GIT_DIR}" ]; then
      echo "Push target:  ${GIT_DIR}"
    else
      echo "Push target:  (unset — would skip)"
    fi
    echo "  (a secret scan runs on the guide + compacted transcripts before committing)"
  fi
  exit 0
fi

if [ "${#ENTRIES[@]}" -eq 0 ]; then
  if [ "${WIKI}" = "1" ]; then
    echo "No sessions for ${GUIDE_DATE_PHRASE}; updating wiki from stored summaries ..." >&2
  else
    echo "No sessions found for ${GUIDE_DATE_PHRASE}. Nothing to summarize."
    exit 0
  fi
else
  generate_guide || true
fi

# ---- optional wiki update -------------------------------------------------
if [ "${WIKI}" = "1" ]; then
  if [ -x "${SCRIPT_DIR}/build-wiki.sh" ]; then
    WIKI_ARGS=("${DATE}")
    [ "${PUSH}" = "1" ] && WIKI_ARGS+=(--push)
    STUDYGUIDE_SUMMARY_DIR="${SUMMARY_DIR}" \
    STUDYGUIDE_GIT_DIR="${GIT_DIR}" \
    STUDYGUIDE_DIR="${OUTPUT_DIR}" \
    STUDYGUIDE_MODEL="${MODEL}" \
    CLAUDE_BIN="${CLAUDE_BIN}" \
      bash "${SCRIPT_DIR}/build-wiki.sh" "${WIKI_ARGS[@]}" || echo "  (wiki build reported an error)" >&2
  else
    echo "  (--wiki: build-wiki.sh not found next to this script; skipping)" >&2
  fi
fi
