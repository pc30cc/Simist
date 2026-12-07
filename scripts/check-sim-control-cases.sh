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
#
# Also the consenting line's tag (sim-control-run.sh `line_hash`): the run log names the line by an HMAC-SHA256 tag
# under a key kept on the Mac only, never by a plain hash of the number (which trying every number reverses). Only
# that function is taken out of the script and evaluated, in `zsh -f` under `env -i` and `umask 022` with a temporary
# HOME and the fictional number +1 202 555 0123 (NANP 555-01xx, reserved for fiction): never the Mac's key, never a
# real number. Checks: the key file is made with mode 600 when missing (64 hex digits), with no other file left next to
# it; the tag is the HMAC-SHA256 of the number's digits and "+" under that key, 8 hex digits in two groups of four, and
# not the plain sha256 prefix; the same key gives the same tag (also for the number written another way), another key
# another tag; a key file that others can read, a key file of mode 600 that is empty, or a number with fewer than 7
# digits ("", "no digits", "+", 6 digits) gives no tag, and such a number makes no key; nothing of the number or the
# key reaches stdout or stderr. Statically: the run script makes the tag once with `python3 -I`, before its logcat,
# stops with a non-zero exit without it, and logs it as "consenting line tag (keyed)"; SC_TEST_LINE appears (comments
# aside) only in its guard line, in line_hash's read of it and in line_hash's message about it; no plain hash tool in
# the two run scripts, and no line of scripts/mac that feeds SC_TEST_LINE to one.
# And scripts/check-line-tag-withheld.sh (run before every evidence commit, SIM-CONTROL-1.md section 5): it passes on
# this tree, and in a temporary repository it finds a sha256 prefix and a keyed tag left in a run log (untracked,
# staged), never prints the value, and passes on <withheld> and on the self-test's fictional tag.
# Exit (CLAUDE.md): 0 ok, 1 fail, 3 BLOCKED (no zsh or no python3; ZSH_BIN=<path> overrides the zsh on PATH).
source "$(dirname "$0")/lib.sh"
set +e
Z="${ZSH_BIN:-$(command -v zsh 2>/dev/null)}"
[[ -n "$Z" && -f "$Z" && -x "$Z" ]] || blocked "no zsh (the SIM-CONTROL run scripts are zsh scripts)"
command -v python3 >/dev/null 2>&1 || blocked "no python3 (sim-control-run.sh's line tag is made with python3)"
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

FICTIONAL="+1 202 555 0123"
tag_check() {
  local f="$ROOT/scripts/mac/sim-control-run.sh" r="scripts/mac/sim-control-run.sh" code fn tmp before=$status
  [[ -f "$f" ]] || { fail "$r missing"; return; }
  code=$(grep -vE '^[[:space:]]*#' "$f")
  # Static: one definition, made once before the logcat starts, logged under its label; no plain hash in the run scripts.
  [[ $(grep -c '^line_hash() {$' "$f") == 1 ]] || { fail "$r: 'line_hash() {' is not defined once at the line start"; return; }
  [[ $(grep -c 'line_hash' <<<"$code") == 2 ]] || fail "$r: line_hash is not defined once and called once"
  [[ $(grep -cE '^TAG=\$\(line_hash\) \|\| \{ .*exit [1-9]; \}$' <<<"$code") == 1 ]] ||
    fail "$r: no 'TAG=\$(line_hash) || { ... exit N; }' line with N not 0"
  [[ $(grep -cF 'consenting line tag (keyed) $TAG,' <<<"$code") == 1 ]] ||
    fail "$r: the begins line does not log 'consenting line tag (keyed) \$TAG,' once"
  awk '/^TAG=\$\(line_hash\)/ { t = NR } /logcat -v time/ { l = NR } END { exit !(t && l && t < l) }' <<<"$code" ||
    fail "$r: the tag is not made before the logcat starts"
  local g
  for g in scripts/mac/sim-control-run.sh scripts/mac/sim-control-preflight.sh; do
    grep -vE '^[[:space:]]*#' "$ROOT/$g" | grep -qE 'shasum|sha256sum|openssl|hashlib|md5' &&
      fail "$g: a plain hash tool is used"
  done
  # Any Mac script or report (comments aside) with SC_TEST_LINE and a hash tool on one line.
  g=$(cd "$ROOT" && grep -rnIE --include='*.sh' --include='*.py' 'SC_TEST_LINE' scripts/mac |
      grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' |
      grep -E 'shasum|sha256sum|openssl|hashlib|md5|sha1')
  [[ -z "$g" ]] || fail "a script feeds SC_TEST_LINE to a plain hash: ${g%%:*}"
  fn=$(sed -n '/^line_hash() {$/,/^}$/p' "$f")
  # The tag's Python runs isolated (-I: no user site, no PYTHON* variables, no script directory on the path).
  [[ $(grep -c 'python3' <<<"$fn") == 1 &&
     $(grep -cxF "  SC_LINE_KEY=\$HOME/simist-work/.sc-line-key python3 -I -c '" <<<"$fn") == 1 ]] ||
    fail "$r: line_hash does not run its Python once, as 'python3 -I -c'"
  # SC_TEST_LINE (comments aside) only in the guard line, line_hash's one read of it and line_hash's message about it:
  # never in the begins line, a print or anything else.
  local uses; uses=$(grep -F 'SC_TEST_LINE' <<<"$code")
  [[ $(grep -c . <<<"$uses") == 3 &&
     $(grep -cxE '\[\[ -n \$\{SC_TEST_LINE:-\} \]\] \|\| \{ print -u2 "[^"$`]*"; exit 2; \}' <<<"$uses") == 1 &&
     $(grep -cxF 'number = re.sub(r"[^0-9+]", "", os.environ.get("SC_TEST_LINE", ""))' <<<"$uses") == 1 &&
     $(grep -cxE '    sys\.exit\("[^"$`%{}]*"\)' <<<"$uses") == 1 ]] ||
    fail "$r: SC_TEST_LINE is used outside its guard line and line_hash's read and message ($(grep -c . <<<"$uses") lines)"
  # Behaviour: only the function, in zsh -f, with nothing of this environment but PATH (no real SC_TEST_LINE, no HOME).
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/sc-line-tag.XXXXXX") || { fail "mktemp"; return; }
  local h1="$tmp/h1" h2="$tmp/h2" h3="$tmp/h3" h4="$tmp/h4" h5="$tmp/h5" n=0
  mkdir -p "$h1/simist-work" "$h2/simist-work" "$h3/simist-work" "$h4/simist-work" "$h5/simist-work"
  ztag() { # HOME NUMBER: run line_hash alone; its stdout and stderr go to out$n and err$n
    n=$((n + 1))
    ( umask 022; exec env -i PATH="$PATH" HOME="$1" SC_TEST_LINE="$2" "$Z" -f -c "$fn"$'\nline_hash' ) \
      >"$tmp/out$n" 2>"$tmp/err$n"
  }
  out() { cat "$tmp/out$n"; }
  fmode() { python3 -I -c 'import os, stat, sys; print(format(stat.S_IMODE(os.stat(sys.argv[1]).st_mode), "o"))' "$1"; }
  fsha() { python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
  ok_run() { # HOME NUMBER: a tag, alone on stdout, nothing on stderr
    ztag "$1" "$2"; local rc=$?
    [[ $rc == 0 ]] || { fail "line_hash ($3): exit $rc"; return 1; }
    [[ -s "$tmp/err$n" ]] && fail "line_hash ($3): wrote to stderr"
    grep -qxE '[0-9a-f]{4}-[0-9a-f]{4}' "$tmp/out$n" && [[ $(grep -c '' "$tmp/out$n") == 1 ]] ||
      { fail "line_hash ($3): stdout is not one tag of two groups of four hex digits"; return 1; }
  }
  local key1="$h1/simist-work/.sc-line-key" t1 t2
  if ok_run "$h1" "$FICTIONAL" "first run, no key"; then
    t1=$(out)
    [[ -f "$key1" ]] || fail "no key file made at ~/simist-work/.sc-line-key"
    [[ $(fmode "$key1") == 600 ]] || fail "the key file was not made with mode 600 (caller's umask 022)"
    [[ $(ls -A "$h1/simist-work") == .sc-line-key ]] || fail "other files than the key are left in ~/simist-work"
    grep -qxE '[0-9a-f]{64}' "$key1" && [[ $(grep -c '' "$key1") == 1 ]] ||
      fail "the key file does not hold 32 bytes as 64 hex digits"
    # The tag is the keyed one (HMAC-SHA256 of "+12025550123" under the file's key), not the plain sha256 prefix.
    python3 -I - "$key1" "$t1" <<'PY' || fail "the tag is not the HMAC-SHA256 of the number under the key, or is a plain hash"
import hashlib, hmac, sys
key = bytes.fromhex(open(sys.argv[1]).read().strip())
tag = sys.argv[2].replace("-", "")
number = b"+12025550123"
keyed = hmac.new(key, number, "sha256").hexdigest()[:8]
plain = {hashlib.sha256(x).hexdigest()[:8] for x in (number, number[1:], b"+1 202 555 0123")}
sys.exit(0 if tag == keyed and tag not in plain else 1)
PY
    local k1; k1=$(fsha "$key1")
    ok_run "$h1" "$FICTIONAL" "second run, same key" && [[ $(out) == "$t1" ]] || fail "the same key and number gave another tag"
    ok_run "$h1" "+1-202-555-0123" "same key, number written with dashes" && [[ $(out) == "$t1" ]] ||
      fail "the same number written another way gave another tag"
    [[ $(fsha "$key1") == "$k1" ]] || fail "the key file changed between runs"
    ok_run "$h1" "+1 202 555 0199" "same key, another fictional number" && [[ $(out) != "$t1" ]] ||
      fail "another number gave the same tag"
    ok_run "$h2" "$FICTIONAL" "another key" && t2=$(out) && [[ "$t2" != "$t1" ]] || fail "another key gave the same tag"
  fi
  # No tag from a key file that others can read (it is left as it is), nor from a number without digits.
  python3 -I -c 'import secrets, sys; open(sys.argv[1], "w").write(secrets.token_hex(32) + "\n")' \
    "$h3/simist-work/.sc-line-key"
  chmod 644 "$h3/simist-work/.sc-line-key"
  ztag "$h3" "$FICTIONAL" && fail "a key file readable by others (mode 644) gave a tag"
  [[ -s "$tmp/out$n" ]] && fail "a key file readable by others: something on stdout"
  chmod 640 "$h3/simist-work/.sc-line-key"
  ztag "$h3" "$FICTIONAL" && fail "a key file readable by its group (mode 640) gave a tag"
  # A key file of mode 600 that does not hold 32 bytes (a run stopped while making it, before the key was made in a
  # new file and linked): no tag, and the message names the file.
  : >"$h5/simist-work/.sc-line-key"; chmod 600 "$h5/simist-work/.sc-line-key"
  ztag "$h5" "$FICTIONAL" && fail "an empty key file gave a tag"
  grep -qF '~/simist-work/.sc-line-key does not hold 32 bytes' "$tmp/err$n" ||
    fail "an empty key file: the message does not name ~/simist-work/.sc-line-key"
  # Fewer than 7 digits: no tag, and no key made for it.
  local bad
  for bad in "" "no digits" "+" "+1 202 55"; do
    ztag "$h4" "$bad" && fail "the number '$bad' (fewer than 7 digits) gave a tag"
    [[ -s "$tmp/out$n" ]] && fail "the number '$bad': something on stdout"
  done
  [[ -z $(ls -A "$h4/simist-work") ]] || fail "a number with fewer than 7 digits made a key file"
  # Nothing of the number or of any key on stdout or stderr of any run (the error messages included).
  python3 -I - "$tmp" "$n" "$h1" "$h2" "$h3" <<'PY' || fail "the number or a key reached stdout or stderr"
import pathlib, sys
tmp, n = pathlib.Path(sys.argv[1]), int(sys.argv[2])
secrets_ = ["12025550123", "5550123", "5550199", "202 555", "202-555"]
for h in sys.argv[3:]:
    k = pathlib.Path(h, "simist-work", ".sc-line-key")
    if k.exists():
        x = k.read_text().strip()
        secrets_ += [x[i:i + 16] for i in range(0, len(x) - 15)]
text = "".join((tmp / f"{s}{i}").read_text(errors="replace") for i in range(1, n + 1) for s in ("out", "err"))
sys.exit(1 if any(s and s in text for s in secrets_) else 0)
PY
  rm -rf "$tmp"
  [[ $status == "$before" ]] && say "ok: $r: line_hash keyed ($n runs of the function alone, fictional number, umask 022:" \
    "mode 600 key made when missing, HMAC-SHA256 tag, not the plain hash, same key same tag, another key another tag," \
    "a key others can read or an empty key refused, fewer than 7 digits refused, nothing of the number or the key" \
    "printed; SC_TEST_LINE only in its guard and line_hash)"
}
tag_check

# scripts/check-line-tag-withheld.sh: this tree, then a temporary repository with fictional values only. The label is
# put together at run time, so that this file never holds a label followed by a value.
withheld_check() {
  local w="$ROOT/scripts/check-line-tag-withheld.sh" r="scripts/check-line-tag-withheld.sh" tmp out before=$status
  [[ -f "$w" ]] || { fail "$r missing"; return; }
  command -v git >/dev/null 2>&1 || { fail "$r: no git to check it with"; return; }
  out=$("$w" 2>&1) || fail "$r: this tree holds a line tag or sha256 prefix that is not withheld: $out"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/sc-withheld.XXXXXX") || { fail "mktemp"; return; }
  git -C "$tmp" init -q || { fail "git init"; rm -rf "$tmp"; return; }
  local lbl="consenting line" v1="ab12cd34" v2="9f3e-07c1" log="$tmp/sim-control-20990101-000000.log"
  begins() { printf '00:00:00.000 x\n00:00:00.001 SIM-CONTROL-1 begins (capture 20990101-000000, %s %s, cases C0)\n' \
    "$lbl" "$1" >"$log"; }
  wrun() { out=$("$w" "$tmp" 2>&1); }
  begins "sha256 $v1"; wrun && fail "$r: an untracked run log with the sha256 prefix passed"
  [[ "$out" == *"sim-control-20990101-000000.log:2"* ]] || fail "$r: does not name the file and line"
  [[ "$out" == *"$v1"* ]] && fail "$r: printed the value"
  begins "sha256 <withheld>"; wrun || fail "$r: a withheld sha256 field failed: $out"
  begins "tag (keyed) $v2"; git -C "$tmp" add -A
  begins "tag (keyed) <withheld>"; wrun && fail "$r: a keyed tag left in the index (staged) passed"
  [[ "$out" == *"index:sim-control-20990101-000000.log:2"* ]] || fail "$r: does not name the staged copy"
  [[ "$out" == *"$v2"* ]] && fail "$r: printed the value"
  git -C "$tmp" add -A; wrun || fail "$r: a withheld keyed tag, staged, failed: $out"
  begins "tag (keyed) 0a1b-2c3d"; wrun || fail "$r: the self-test's fictional tag failed: $out"
  rm -rf "$tmp"
  [[ $status == "$before" ]] && say "ok: $r: passes on this tree; finds a sha256 prefix (untracked) and a keyed tag" \
    "(staged) in a temporary repository without printing them; passes on <withheld> and the fictional tag"
}
withheld_check
exit $status
