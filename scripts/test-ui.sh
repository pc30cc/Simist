#!/usr/bin/env bash
# D17 UI guard rails (owner decision D21; docs/product/DEV-UI-CONTRACT.md). Python only, seconds; runs in the CI host
# job and in the container. Step U1: the development-UI contract check (tests/dev-ui-contract.json) and its self-test,
# which breaks one item of each check class on a copy and requires the check to fail on it. Step U5: the l10n check of
# the Android shell's string tables (scripts/check-l10n.py) and its self-test. Later steps add the iOS tables to the
# l10n check (U4) and the shell-UI lint (U7) here.
# Exit codes (scripts/lib.sh): 0 ok, 1 a check failed, 2 usage error or an unreadable contract (and no check failed).
# Every check runs, whatever the earlier ones returned.
source "$(dirname "$0")/lib.sh"
status=0
# Runs one check and records its result; always returns 0, so that `set -e` (lib.sh) never ends the script early.
run() {
  local rc=0
  "$@" || rc=$?
  if [[ $rc -eq $EXIT_USAGE ]]; then
    if [[ $status -eq 0 ]]; then status=$EXIT_USAGE; fi
  elif [[ $rc -ne 0 ]]; then
    status=$EXIT_FAIL
  fi
  return 0
}
say "== Development-UI contract (scripts/check-dev-ui-contract.py, tests/dev-ui-contract.json)"
run python3 -I "$ROOT/scripts/check-dev-ui-contract.py" --root "$ROOT"
say "== Development-UI contract self-test (each check class must bite)"
run python3 -I "$ROOT/scripts/check-dev-ui-contract.py" --root "$ROOT" --self-test
say "== Shell string tables (scripts/check-l10n.py; Android strings_shell.xml, docs/l10n/REVIEW.md)"
run python3 -I "$ROOT/scripts/check-l10n.py" --root "$ROOT" --android
say "== Shell string tables self-test (each check class must bite)"
run python3 -I "$ROOT/scripts/check-l10n.py" --root "$ROOT" --android --self-test
exit $status
