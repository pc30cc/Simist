#!/usr/bin/env bash
# The SIM-CONTROL run scripts' case lists under zsh (scripts/mac/sim-control-run.sh, scripts/mac/sim-control-preflight.sh).
# Capture 20261206-192916: `CASES=(${@:-C0 S1 ...})` keeps the default as ONE word in zsh (no word splitting of a
# parameter expansion), so a run without arguments logged "<all cases> unknown case: ignored" and ran nothing.
#
# Runs nothing of the scripts themselves (no adb, no phone, no log file): it takes the one CASES line out of each script
# (it must have the exact form `if (( $# )); then CASES=("$@"); else CASES=(<ids>); fi`), evaluates only that line in
# `zsh -f` with no arguments and with arguments, and walks the result with the scripts' own loop form (`for c in $CASES`).
# Checks: the default is the full list, one word per case, equal to the cases the script's `case` statement handles;
# explicit arguments are kept as given; no other CASES assignment and no `${@:-` default remain; both scripts parse
# (`zsh -n`, which executes nothing). A control first shows that this zsh keeps `${@:-a b}` as one word (the defect).
# Exit (CLAUDE.md): 0 ok, 1 fail, 3 BLOCKED (no zsh; ZSH_BIN=<path> overrides the zsh on PATH).
source "$(dirname "$0")/lib.sh"
set +e
Z="${ZSH_BIN:-$(command -v zsh 2>/dev/null)}"
[[ -n "$Z" && -f "$Z" && -x "$Z" ]] || blocked "no zsh (the SIM-CONTROL run scripts are zsh scripts)"
status=0
fail() { say "FAIL: $*"; status=$EXIT_FAIL; }
# zsh -f: no startup files (a script run as `#!/bin/zsh` reads none but /etc/zshenv and ~/.zshenv either).
zrun() { local code=$1; shift; "$Z" -f -c "$code" sim-control-cases-check "$@"; }

ctl=$(zrun 'CASES=(${@:-A B C}); print -r -- ${#CASES}')
[[ "$ctl" == 1 ]] || fail "control: this zsh made $ctl words of \${@:-A B C} (expected 1, the defect); not zsh's default mode"

check() {
  local f="$ROOT/$1" want="$2" line got labels
  [[ -f "$f" ]] || { fail "$1 missing"; return; }
  "$Z" -f -n "$f" || fail "$1: zsh -n (syntax) failed"
  local code; code=$(grep -vE '^[[:space:]]*#' "$f")
  [[ $(grep -cF 'CASES=' <<<"$code") == 1 ]] || fail "$1: expected exactly one line assigning CASES"
  grep -qF '${@:-' <<<"$code" && fail "$1: a \${@:- default is back (one word under zsh)"
  [[ $(grep -cxF 'for c in $CASES; do' <<<"$code") == 1 ]] || fail "$1: the loop 'for c in \$CASES; do' is not there once"
  line=$(grep -xE 'if \(\( \$# \)\); then CASES=\("\$@"\); else CASES=\([A-Z0-9 ]+\); fi' "$f")
  [[ $(grep -c . <<<"$line") == 1 ]] || { fail "$1: no CASES line of the form 'if (( \$# )); then CASES=(\"\$@\"); else CASES=(...); fi'"; return; }
  local walk='; n=0; out=(); for c in $CASES; do (( n++ )); out+=("[$c]"); done; print -r -- "$n ${(j: :)out}"'
  # No arguments: the full default list, one word per case, in the documented order.
  got=$(zrun "$line$walk")
  local n=0 w exp=""; for w in $want; do n=$((n + 1)); exp+="${exp:+ }[$w]"; done
  [[ "$got" == "$n $exp" ]] || fail "$1: default walks as '$got', expected '$n $exp'"
  # Every default case has a branch in the script's case statement, and every branch is in the default.
  labels=$(grep -oE '^[[:space:]]+[A-Z][0-9]\)' "$f" | tr -d ' \t)' | sort | tr '\n' ' ')
  [[ "$labels" == "$(tr ' ' '\n' <<<"$want" | sort | tr '\n' ' ')" ]] || fail "$1: case branches '$labels' differ from the default '$want'"
  # Explicit arguments are kept as given (one case, a subset, an unknown word stays one word).
  got=$(zrun "$line$walk" "${want%% *}"); [[ "$got" == "1 [${want%% *}]" ]] || fail "$1: one argument walks as '$got'"
  got=$(zrun "$line$walk" X9 "${want##* }"); [[ "$got" == "2 [X9] [${want##* }]" ]] || fail "$1: two arguments walk as '$got'"
  got=$(zrun "$line$walk" "A B"); [[ "$got" == "1 [A B]" ]] || fail "$1: a quoted argument walks as '$got'"
  [[ $status == 0 ]] && say "ok: $1: default ($n cases) and explicit arguments under $("$Z" --version | head -1)"
}
check scripts/mac/sim-control-run.sh "C0 S1 X1 X2 S2 C1 C2 C3 C4 C5 E1"
check scripts/mac/sim-control-preflight.sh "N0 N1 N2 N3 N4"
exit $status
