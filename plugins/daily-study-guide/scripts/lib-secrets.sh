#!/usr/bin/env bash
# Beer Digital - daily-study-guide
# Shared, best-effort secret scanner for the --push paths. Sourced by
# generate-guide.sh and build-wiki.sh so both apply the SAME checks before
# committing anything to your repo.
#
#   scan_for_secrets <file> [<file> ...]
#     Scans each existing file for high-signal secret patterns. For every hit it
#     prints one line to stdout:  "<file>: possible <category>"  (the secret
#     VALUE is never printed). Returns 0 if ANY potential secret was found,
#     1 if the files look clean. Missing files are skipped.
#
# This is intentionally conservative-but-loud: it favors catching obvious
# credentials (keys, tokens, private keys, assigned passwords) over silence.
# It is NOT a guarantee. Callers gate the push on it and allow an explicit
# override (STUDYGUIDE_PUSH_ALLOW_SECRETS=1 / --allow-secrets).
#
# bash-3.2 friendly; uses only POSIX grep -E (works on BSD/macOS and GNU).

# Returns 0 (found something) / 1 (clean). Prints "<file>: possible <category>".
scan_for_secrets () {
  found=1
  for _ss_f in "$@"; do
    [ -f "${_ss_f}" ] || continue
    # Each check: a human category + an extended-regex pattern. Keep patterns
    # high-signal to limit false positives on ordinary prose/code.
    _ss_hit() {
      if LC_ALL=C grep -aEq "$2" "${_ss_f}" 2>/dev/null; then
        echo "${_ss_f}: possible $1"
        found=0
      fi
    }
    _ss_hit "private key block"        '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----'
    _ss_hit "Anthropic API key"        'sk-ant-[A-Za-z0-9_-]{16,}'
    _ss_hit "OpenAI-style API key"     'sk-[A-Za-z0-9]{20,}'
    _ss_hit "AWS access key id"        'AKIA[0-9A-Z]{16}'
    _ss_hit "GitHub token"             'gh[posru]_[A-Za-z0-9]{30,}'
    _ss_hit "Slack token"              'xox[baprs]-[A-Za-z0-9-]{10,}'
    _ss_hit "Google API key"           'AIza[0-9A-Za-z_-]{30,}'
    _ss_hit "JWT"                      'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'
    _ss_hit "assigned credential"      '(api[_-]?key|secret|password|passwd|access[_-]?token|auth[_-]?token|bearer)["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9_/+.=-]{12,}'
    unset -f _ss_hit
  done
  return ${found}
}
