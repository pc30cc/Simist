#!/usr/bin/env bash
# The consenting line's tag is never committed (docs/lab/SIM-CONTROL-1.md section 5). Run this before every commit that
# adds or changes evidence, after the redaction: it fails when a file that `git commit` could take holds the begins
# line's field of a SIM-CONTROL run log with a value in it, that is "consenting line tag (keyed) " or "consenting line
# sha256 " (the older script's unsalted prefix, which trying every number reverses) followed by 4 or more hex digits
# instead of <withheld>.
# Looked at: the index (what is staged) and the working tree's tracked and untracked files (except those .gitignore
# excludes), text files only. Allowed: the fictional value of sim-control-report.py's self-test fixture (0a1b-2c3d).
# Prints only where a value is (file and line, "index:" for a staged copy), never the value itself.
# Not covered: binary or compressed files (tar archives are never committed), a value written without its label, and
# history (a value already committed stays in it: history is never rewritten).
# Usage: scripts/check-line-tag-withheld.sh [REPO_DIR]   (default: this repository)
# Exit (CLAUDE.md): 0 nothing found, 1 a value found (or git failed), 2 usage, 3 BLOCKED (no git).
source "$(dirname "$0")/lib.sh"
set +e
DIR="${1:-$ROOT}"
command -v git >/dev/null 2>&1 || blocked "no git"
DIR=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) ||
  { say "usage: $0 [REPO_DIR] (not a git work tree: ${1:-$ROOT})" >&2; exit "$EXIT_USAGE"; }
PAT='consenting line (sha256|tag \(keyed\)) [0-9A-Fa-f]{4}[-0-9A-Fa-f]*'
FICTIONAL='consenting line tag (keyed) 0a1b-2c3d'
status=0
# where LABEL GIT-GREP-ARGS...: the places of every value but the fictional one, as LABEL:file:line (never the value).
where() {
  local label=$1 out rc
  shift
  out=$(git -C "$DIR" grep -I -n -o -E "$@" -e "$PAT" 2>/dev/null); rc=$?
  if (( rc > 1 )); then say "FAIL: git grep $* failed (exit $rc)"; status=$EXIT_FAIL; return; fi
  while IFS= read -r m; do
    [[ -n "$m" ]] || continue
    [[ "${m#*:*:}" == "$FICTIONAL" ]] && continue
    m=${m%%:consenting line *}
    say "FAIL: a line tag or sha256 prefix is not withheld: $label${m}"
    status=$EXIT_FAIL
  done <<<"$out"
}
where "index:" --cached
where "" --untracked
[[ $status == 0 ]] &&
  say "ok: no consenting line tag or sha256 prefix in the index or the working tree (only <withheld>)"
exit $status
