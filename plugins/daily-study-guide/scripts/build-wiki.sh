#!/usr/bin/env bash
# Beer Digital - daily-study-guide
# Maintains a per-project Obsidian wiki from the persisted per-session summaries.
#
#   Usage: build-wiki.sh [YYYY-MM-DD] [--push]
#     The date is informational (used in commit messages); the build folds in
#     ALL persisted summaries newer than each project note's `sessions_through`,
#     so backfilled history gets picked up too.
#
# For each project with new material it rewrites wiki/<project>.md (a living
# Obsidian note), then regenerates wiki/Home.md (a Map of Content). State lives
# in each note's frontmatter, so re-runs with nothing new are no-ops.
#
# Config:
#   STUDYGUIDE_SUMMARY_DIR   per-session summaries (default ~/.claude/study-guide/summaries)
#   STUDYGUIDE_WIKI_DIR      vault dir (default: $STUDYGUIDE_GIT_DIR/wiki if set, else $STUDYGUIDE_DIR/wiki)
#   STUDYGUIDE_GIT_DIR       repo to push to (with --push)
#   STUDYGUIDE_DIR           fallback output root (default ~/study-guides)
#   STUDYGUIDE_MODEL         model for note synthesis (default sonnet)
#   CLAUDE_BIN               Claude Code CLI (default claude)
#
# bash-3.2 friendly.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Shared best-effort secret scanner (defines scan_for_secrets), so the wiki
# --push path applies the SAME checks as generate-guide.sh before committing.
# Degrade gracefully if it is missing — the push path then fails safe (skips
# unless --allow-secrets / STUDYGUIDE_PUSH_ALLOW_SECRETS=1 is set).
[ -f "${SCRIPT_DIR}/lib-secrets.sh" ] && . "${SCRIPT_DIR}/lib-secrets.sh"
# git staging with stale-index.lock self-healing (see lib-git.sh for why)
[ -f "${SCRIPT_DIR}/lib-git.sh" ] && . "${SCRIPT_DIR}/lib-git.sh"

SUMMARY_DIR="${STUDYGUIDE_SUMMARY_DIR:-${HOME}/.claude/study-guide/summaries}"
OUTPUT_DIR="${STUDYGUIDE_DIR:-${HOME}/study-guides}"
GIT_DIR="${STUDYGUIDE_GIT_DIR:-}"
MODEL="${STUDYGUIDE_MODEL:-sonnet}"
CLAUDE_BIN="${CLAUDE_BIN:-claude}"
export STUDYGUIDE_INTERNAL=1

if [ -n "${STUDYGUIDE_WIKI_DIR:-}" ]; then
  WIKI_DIR="${STUDYGUIDE_WIKI_DIR}"
elif [ -n "${GIT_DIR}" ]; then
  WIKI_DIR="${GIT_DIR}/wiki"
else
  WIKI_DIR="${OUTPUT_DIR}/wiki"
fi

DATE=""
PUSH=0
ALLOW_SECRETS="${STUDYGUIDE_PUSH_ALLOW_SECRETS:-0}"
for arg in "$@"; do
  case "${arg}" in
    --push|push) PUSH=1 ;;
    --allow-secrets|allow-secrets) ALLOW_SECRETS=1 ;;
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) DATE="${arg}" ;;
    *) : ;;
  esac
done
[ -z "${DATE}" ] && DATE="$(date +%F)"

if ! command -v "${CLAUDE_BIN}" >/dev/null 2>&1; then
  echo "ERROR: '${CLAUDE_BIN}' not found on PATH." >&2; exit 1
fi
if [ ! -d "${SUMMARY_DIR}" ]; then
  echo "No summaries yet at ${SUMMARY_DIR}. Generate a guide first; the wiki builds from stored session summaries." >&2
  exit 0
fi

mkdir -p "${WIKI_DIR}"

run_claude () {
  if [ -n "${MODEL}" ]; then "${CLAUDE_BIN}" -p --model "${MODEL}"; else "${CLAUDE_BIN}" -p; fi
}
frontmatter_get () {
  awk -v k="$2" 'BEGIN{f=0}
    /^---[ \t]*$/ {f++; next}
    f==1 && index($0, k":")==1 { sub("^"k":[ \t]*",""); print; exit }' "$1" 2>/dev/null
}
strip_frontmatter () {
  awk 'NR==1 && $0 !~ /^---[ \t]*$/ {nofm=1}
       nofm {print; next}
       /^---[ \t]*$/ {d++; next}
       d>=2 {print}' "$1" 2>/dev/null
}

# discover project slugs from summary filenames: <NN>-<safe_proj>.md
PROJECTS="$(find "${SUMMARY_DIR}" -type f -name '*.md' 2>/dev/null \
  | sed -E 's#.*/##; s/^[0-9]+-//; s/\.md$//' | sort -u)"

if [ -z "${PROJECTS}" ]; then
  echo "No project summaries found under ${SUMMARY_DIR}." >&2
  exit 0
fi

WORK="$(mktemp -d)"
[ -n "${WORK}" ] && [ -d "${WORK}" ] || { echo "ERROR: failed to create temp working dir." >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
TODAY="$(date +%F)"
updated_any=0

for safe_proj in ${PROJECTS}; do
  note="${WIKI_DIR}/${safe_proj}.md"
  through=""; created="${TODAY}"
  if [ -f "${note}" ]; then
    through="$(frontmatter_get "${note}" sessions_through)"
    c="$(frontmatter_get "${note}" created)"; [ -n "${c}" ] && created="${c}"
  fi

  # original display name from the latest summary's marker comment
  latest_sum="$(find "${SUMMARY_DIR}" -type f -name "*-${safe_proj}.md" 2>/dev/null | sort | tail -1)"
  display="$(sed -n 's/.*studyguide project="\([^"]*\)".*/\1/p' "${latest_sum}" 2>/dev/null | head -1)"
  [ -z "${display}" ] && display="${safe_proj}"

  # gather new material: date dirs strictly newer than `through`
  newmat="${WORK}/new_${safe_proj}.md"; : > "${newmat}"; maxdate="${through}"
  for d in $(ls "${SUMMARY_DIR}" 2>/dev/null | sort); do
    [ -d "${SUMMARY_DIR}/${d}" ] || continue
    if [ -n "${through}" ] && ! [[ "${d}" > "${through}" ]]; then continue; fi
    files="$(ls "${SUMMARY_DIR}/${d}/"*-"${safe_proj}.md" 2>/dev/null || true)"
    [ -z "${files}" ] && continue
    echo "### ${d}" >> "${newmat}"
    for ff in ${files}; do
      sed '/studyguide project=/d' "${ff}" >> "${newmat}"; echo >> "${newmat}"
    done
    maxdate="${d}"
  done

  if [ ! -s "${newmat}" ]; then
    continue   # nothing new for this project
  fi

  echo "Updating wiki page: ${display} ..." >&2
  existing="${WORK}/body_${safe_proj}.md"
  if [ -f "${note}" ]; then strip_frontmatter "${note}" > "${existing}"; else : > "${existing}"; fi

  pfile="${WORK}/p_${safe_proj}.txt"
  cat > "${pfile}" <<PROMPT
You maintain a living Obsidian wiki page for a software/creative project called "${display}". Below is the CURRENT page body (may be empty) and NEW developments from recent work sessions (grouped by date). Produce the UPDATED page body.

Use this structure (omit a section if there's genuinely nothing for it):

## Overview
What this project is, in 2-4 sentences. Keep it current.
## Architecture & key components
How it's built; the important pieces and how they fit. Update as it evolves.
## Key decisions & tradeoffs
Durable decisions and the reasoning, including WHY this approach was chosen over the alternatives considered. Append new ones; keep old ones unless superseded (note when superseded).
## What didn't work / dead ends
Approaches that were tried and abandoned, and why — so they aren't re-attempted. Accumulate entries; keep them unless later superseded (note when superseded).
## Tech & tools
Languages, frameworks, libraries, services in use.
## Gotchas & tips
Pitfalls hit and how they were resolved; useful tips.
## Timeline
Dated bullets of notable progress (newest at the bottom). Add entries for the new dates; keep existing ones.

Rules:
- This is a REFERENCE that accumulates, not a changelog: merge new info into the right sections, don't just append a blob. But DO keep a dated Timeline.
- Preserve existing detail unless the new material corrects it.
- Use Obsidian conventions: \`[[Wiki Links]]\` for notable concepts or other projects worth their own page, and a few \`#tags\` where natural.
- Do NOT include an H1 title or YAML frontmatter (the file already has them). Start directly with the first \`##\` section.
- Base everything ONLY on the material given - do not invent. Do NOT use any tools; output only the Markdown body.

----- CURRENT PAGE BODY -----
PROMPT
  if [ -s "${existing}" ]; then cat "${existing}" >> "${pfile}"; else echo "(none yet)" >> "${pfile}"; fi
  printf '\n----- NEW DEVELOPMENTS -----\n' >> "${pfile}"
  cat "${newmat}" >> "${pfile}"

  # Guard against an over-budget prompt: if the assembled prompt is too large for
  # the model, rebuild it keeping the full existing body but trimming the OLDEST
  # new-development lines (newest activity + current page matter most).
  wiki_budget=$(( ${STUDYGUIDE_WIKI_MAX_TOKENS:-150000} * 4 ))
  if [ "$(wc -c < "${pfile}")" -gt "${wiki_budget}" ]; then
    echo "  (wiki: ${display} input over budget; trimming oldest new entries)" >&2
    head_part="${WORK}/h_${safe_proj}.txt"
    # everything up to and including the NEW DEVELOPMENTS marker
    awk '{print} /----- NEW DEVELOPMENTS -----/{exit}' "${pfile}" > "${head_part}"
    avail=$(( wiki_budget - $(wc -c < "${head_part}") ))
    [ "${avail}" -lt 4000 ] && avail=4000
    # keep the TAIL of newmat (newest dates are last) within avail bytes
    tail -c "${avail}" "${newmat}" > "${WORK}/kn_${safe_proj}.md"
    cat "${head_part}" "${WORK}/kn_${safe_proj}.md" > "${pfile}.trim" && mv "${pfile}.trim" "${pfile}"
  fi

  body="$(run_claude < "${pfile}" 2> "${WORK}/err_${safe_proj}.txt")"
  if [ -z "${body}" ] && grep -qi "too long\|exceed" "${WORK}/err_${safe_proj}.txt" 2>/dev/null; then
    echo "  (wiki: ${display} still too long; retrying with newest entries only)" >&2
    head_part="${WORK}/h2_${safe_proj}.txt"
    awk '{print} /----- NEW DEVELOPMENTS -----/{exit}' "${pfile}" > "${head_part}"
    tail -c 60000 "${newmat}" >> "${head_part}"
    body="$(run_claude < "${head_part}" 2>/dev/null)"
  fi
  if [ -z "${body}" ]; then
    echo "  (wiki: empty response for ${display}; leaving page unchanged)" >&2
    continue
  fi

  {
    echo "---"
    echo "type: project-wiki"
    echo "project: ${display}"
    echo "aliases:"
    echo "  - ${display}"
    echo "tags:"
    echo "  - project"
    echo "created: ${created}"
    echo "updated: ${TODAY}"
    echo "sessions_through: ${maxdate}"
    echo "---"
    echo
    printf '%s\n' "${body}"
  } > "${note}"
  updated_any=1
done

# ---- regenerate Home.md (Map of Content) ----------------------------------
# The auto-generated project index lives between fence markers so that any
# manual notes/links a user adds OUTSIDE the fences survive a rebuild.
HOME_FILE="${WIKI_DIR}/Home.md"
BEGIN_FENCE="<!-- BEGIN AUTO PROJECT INDEX -->"
END_FENCE="<!-- END AUTO PROJECT INDEX -->"

# Build just the project-index lines (no fences) into a temp file.
INDEX_BODY="${WORK}/home_index.md"
{
  found=0
  for f in "${WIKI_DIR}"/*.md; do
    [ -e "${f}" ] || continue
    b="$(basename "${f}" .md)"
    [ "${b}" = "Home" ] && continue
    disp="$(frontmatter_get "${f}" project)"; [ -z "${disp}" ] && disp="${b}"
    upd="$(frontmatter_get "${f}" updated)"
    if [ -n "${upd}" ]; then
      echo "- [[${b}|${disp}]] — _updated ${upd}_"
    else
      echo "- [[${b}|${disp}]]"
    fi
    found=1
  done
  [ "${found}" = "0" ] && echo "_(No project pages yet.)_"
} > "${INDEX_BODY}"

if [ -f "${HOME_FILE}" ] \
   && grep -qF "${BEGIN_FENCE}" "${HOME_FILE}" \
   && grep -qF "${END_FENCE}" "${HOME_FILE}"; then
  # Splice: keep everything before BEGIN and after END verbatim; replace the
  # content between the fences with the freshly-generated index.
  awk -v begin="${BEGIN_FENCE}" -v end="${END_FENCE}" -v idx="${INDEX_BODY}" '
    $0 == begin {
      print
      while ((getline line < idx) > 0) print line
      close(idx)
      skip = 1
      next
    }
    $0 == end { skip = 0; print; next }
    skip != 1 { print }
  ' "${HOME_FILE}" > "${HOME_FILE}.new" && mv "${HOME_FILE}.new" "${HOME_FILE}"
else
  # No existing fenced Home.md: create a fresh one with frontmatter + intro,
  # then the fenced project-index block so future runs preserve user edits.
  {
    echo "---"
    echo "type: moc"
    echo "updated: ${TODAY}"
    echo "tags:"
    echo "  - moc"
    echo "---"
    echo
    echo "# Project Wiki"
    echo
    echo "_Auto-generated from Claude Code sessions. Each page is a living reference that updates as work continues._"
    echo
    echo "${BEGIN_FENCE}"
    cat "${INDEX_BODY}"
    echo "${END_FENCE}"
  } > "${HOME_FILE}"
fi

echo "Wiki updated at: ${WIKI_DIR}"

# ---- optional push --------------------------------------------------------
if [ "${PUSH}" = "1" ]; then
  if [ -n "${GIT_DIR}" ] && [ -d "${GIT_DIR}/.git" ]; then
    # Surface staging failures — a silenced `git add` here once turned a stale
    # index.lock into a bogus "nothing new to commit" (2026-06-05).
    add_rc=0
    if type git_stage_all >/dev/null 2>&1; then
      git_stage_all "${GIT_DIR}" || add_rc=$?
    else
      git -C "${GIT_DIR}" add -A || add_rc=$?
    fi
    if [ "${add_rc}" -ne 0 ]; then
      echo "  (wiki push: 'git add' failed in ${GIT_DIR} — see error above; skipping push, pages remain in the working tree)" >&2
      return 0 2>/dev/null || exit 0
    fi

    # ---- secret scan (mirror generate-guide.sh) ---------------------------
    # Scan the wiki Markdown pages that would be committed (project pages +
    # Home.md) before the commit. Never prints secret VALUES, only categories.
    if type scan_for_secrets >/dev/null 2>&1; then
      scan_files=""
      for sf in "${WIKI_DIR}"/*.md; do
        [ -e "${sf}" ] && scan_files="${scan_files} ${sf}"
      done
      scan_out=""
      if [ -n "${scan_files}" ]; then
        scan_out="$(scan_for_secrets ${scan_files})"
      fi
      if [ -n "${scan_out}" ] && [ "${ALLOW_SECRETS}" != "1" ]; then
        echo "  (wiki push: secret scan flagged the following in the wiki pages:)" >&2
        printf '%s\n' "${scan_out}" | sed 's/^/    /' >&2
        echo "  Refusing to push to protect credentials. Review the flagged page(s);" >&2
        echo "  if these are false positives, re-run with --allow-secrets (or set" >&2
        echo "  STUDYGUIDE_PUSH_ALLOW_SECRETS=1) to push anyway." >&2
        git -C "${GIT_DIR}" reset -q 2>/dev/null
        return 0 2>/dev/null || exit 0
      elif [ -n "${scan_out}" ] && [ "${ALLOW_SECRETS}" = "1" ]; then
        echo "  (wiki push: secret scan flagged content, but --allow-secrets is set; pushing anyway)" >&2
      fi
    elif [ "${ALLOW_SECRETS}" != "1" ]; then
      echo "  (wiki push: secret scanner unavailable (lib-secrets.sh missing); skipping push to fail safe." >&2
      echo "  Re-run with --allow-secrets / STUDYGUIDE_PUSH_ALLOW_SECRETS=1 to push without scanning.)" >&2
      git -C "${GIT_DIR}" reset -q 2>/dev/null
      return 0 2>/dev/null || exit 0
    fi
    # -----------------------------------------------------------------------

    if git -C "${GIT_DIR}" diff --cached --quiet 2>/dev/null; then
      echo "  (wiki push: nothing new to commit)"
    elif git -C "${GIT_DIR}" commit -q -m "wiki update ${DATE}" 2>/dev/null; then
      if git -C "${GIT_DIR}" push -q 2>/dev/null; then
        echo "Pushed wiki to your repo (${GIT_DIR})."
      else
        echo "  (wiki push: committed locally, but 'git push' failed - check remote/auth)" >&2
      fi
    fi
  else
    echo "  (wiki --push: STUDYGUIDE_GIT_DIR is unset or not a git repo, and the wiki dir isn't in your repo; skipping push)" >&2
  fi
fi
