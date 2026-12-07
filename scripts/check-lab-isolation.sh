#!/usr/bin/env bash
# LAB-001 isolation and per-variant permission check (ADR-0006 R9, docs/lab/LAB-001-debugging-assisted-call-audio.md
# "Isolation"; ADR-0013 for the account client, PROPOSED).
#
# It builds developmentDebug, developmentRelease and labDebug (each old APK removed before the build, so it never
# scans a stale APK), reads each APK with aapt2 and dexdump, and FAILS when:
#  P1  a variant's permissions (aapt2 dump permissions) differ in any way from that variant's exact list below: any new
#      permission in any variant fails, and so does a missing one or a new aapt2 line form. developmentDebug: the
#      development list plus INTERNET (the account client, ADR-0013); developmentRelease: the development list, without
#      INTERNET; labDebug: its own list, with INTERNET (the loopback socket to the helper: audio r2 U2, PRIVACY_DATA_MAP
#      G22/RG17) and RECORD_AUDIO.
#  P2  an APK's package name or debuggable flag is not the one its variant produces (a list is never checked against
#      another variant's APK).
#  L1  a development variant carries lab/helper classes (com.example.simcompanion.lab, com.example.simcompanion.gateway
#      .lab), the app_process launch string or the hidden call-audio API names the lab reaches by reflection.
#  L2  :labhelper is on a development variant's runtime classpath.
#  A1  the lab APK or the development release APK carries the account client: com/example/simcompanion/account/ classes,
#      the sign-in glue classes (com/example/simcompanion/gateway/account/), a /v1/customer/ route string, or a glue
#      component in its manifest; or :account is on their runtime classpath. (The release APK is minified: the class
#      names alone would not be enough, hence the route strings, the manifest and the classpath.)
# A positive control for each rule, so none passes by reading nothing:
#  P1  every expected list is non-empty, so an empty or unread list differs from it; `--self-test` runs the comparison
#      on synthetic aapt2 text (an added, a missing and an unknown line each fail).
#  P2  the package is compared, not only looked for.
#  L1  the lab debug APK must carry the lab packages and the three hidden call-audio names through the same scan
#      (app_process and registerAudioPolicy are not in any dex today; `--self-test` shows the scan finds them).
#  L2  :labhelper must be on the labDebug runtime classpath.
#  A1  the development debug APK must carry the account classes, the glue classes, the route strings and the glue
#      component, and :account must be on its runtime classpath.
#
# Usage: scripts/check-lab-isolation.sh             build the three variants and check them
#        scripts/check-lab-isolation.sh --self-test  the comparison and the scans on synthetic text (no SDK needed)
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AND="$ROOT/apps/android"

BASE_ID='com.example.simcompanion.gateway'
# P1: the exact android.permission.* list of each variant (the package's own DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION,
# declared and used by androidx.core, is added by expected_perms). Reviewed 2026-12-07 on the built APKs.
PERMS_developmentDebug='INTERNET FOREGROUND_SERVICE FOREGROUND_SERVICE_CONNECTED_DEVICE POST_NOTIFICATIONS
  RECEIVE_BOOT_COMPLETED BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT READ_PHONE_STATE CALL_PHONE READ_CALL_LOG READ_CONTACTS
  READ_SMS RECEIVE_SMS SEND_SMS USE_FULL_SCREEN_INTENT'
PERMS_developmentRelease='FOREGROUND_SERVICE FOREGROUND_SERVICE_CONNECTED_DEVICE POST_NOTIFICATIONS
  RECEIVE_BOOT_COMPLETED BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT READ_PHONE_STATE CALL_PHONE READ_CALL_LOG READ_CONTACTS
  READ_SMS RECEIVE_SMS SEND_SMS USE_FULL_SCREEN_INTENT'
PERMS_labDebug='RECORD_AUDIO INTERNET FOREGROUND_SERVICE FOREGROUND_SERVICE_CONNECTED_DEVICE POST_NOTIFICATIONS
  BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT READ_PHONE_STATE CALL_PHONE READ_CALL_LOG READ_CONTACTS READ_SMS RECEIVE_SMS
  SEND_SMS USE_FULL_SCREEN_INTENT'
# P2: the package and the debuggable flag of each variant.
PKG_developmentDebug="$BASE_ID.dev";     DEBUGGABLE_developmentDebug=1
PKG_developmentRelease="$BASE_ID.dev";   DEBUGGABLE_developmentRelease=0
PKG_labDebug="$BASE_ID.lab";             DEBUGGABLE_labDebug=1

DEV_VARIANTS=(developmentDebug developmentRelease)   # add future production flavors here
LAB_VARIANT=labDebug
# A1: the variants that must not carry the account client; ACCOUNT_VARIANT is its positive control.
NO_ACCOUNT_VARIANTS=(developmentRelease labDebug)
ACCOUNT_VARIANT=developmentDebug

# L1: forbidden in a development variant's dex.
#  - lab/helper classes, in either package: `:labhelper` (com.example.simcompanion.lab.helper) and the app's own lab
#    sources in src/lab (com.example.simcompanion.gateway.lab);
#  - the app_process launch string;
#  - the hidden call-audio API names (so even a stray reflection string is caught).
LAB_PATTERNS=(
  'Lcom/example/simcompanion/lab/'
  'Lcom/example/simcompanion/gateway/lab/'
  'app_process'
  'getCallDownlinkExtractionAudioRecord'
  'getCallUplinkInjectionAudioTrack'
  'isPstnCallAudioInterceptable'
  'registerAudioPolicy'
)
# L1 positive control: the patterns the lab debug APK's dex carries today.
LAB_CONTROL_PATTERNS=(
  'Lcom/example/simcompanion/lab/'
  'Lcom/example/simcompanion/gateway/lab/'
  'getCallDownlinkExtractionAudioRecord'
  'getCallUplinkInjectionAudioTrack'
  'isPstnCallAudioInterceptable'
)
# A1: the account client in a dex (class descriptors and the route strings) and in a manifest (a glue component).
ACCOUNT_PATTERNS=(
  'Lcom/example/simcompanion/account/'
  'Lcom/example/simcompanion/gateway/account/'
  '/v1/customer/'
)
ACCOUNT_MANIFEST_PATTERN='="com.example.simcompanion.gateway.account.'

# expected_perms VARIANT: the sorted exact list, as perm_set prints it.
expected_perms() {
  local v="$1" list pkg x
  eval "list=\"\${PERMS_$v}\"; pkg=\"\${PKG_$v}\""
  {
    for x in $list; do echo "uses-permission android.permission.$x"; done
    echo "permission $pkg.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
    echo "uses-permission $pkg.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
  } | LC_ALL=C sort
}

# perm_set FILE: aapt2 "dump permissions" text as sorted "<key> <name>[ <attributes>]" lines. Any line of another form
# is kept as "unknown <line>", so a new aapt2 form (or a maxSdkVersion) fails the comparison instead of being skipped.
perm_set() {
  LC_ALL=C awk -v q="'" '
    /^package: / || /^$/ { next }
    /^(uses-permission|uses-permission-sdk-23): name=/ {
      key = $0; sub(/:.*$/, "", key)
      s = $0; sub("^[^=]*=" q, "", s); name = s; sub(q ".*$", "", name)
      rest = s; sub("^[^" q "]*" q, "", rest); sub(/^ +/, "", rest)
      print key " " name (rest == "" ? "" : " " rest); next
    }
    /^permission: / { s = $0; sub(/^permission: /, "", s); print "permission " s; next }
    { print "unknown " $0 }' "$1" | LC_ALL=C sort
}

# compare_perms VARIANT FILE: 0 when FILE (aapt2 dump permissions) is exactly the variant's list; prints each difference.
compare_perms() {
  local v="$1" f="$2" exp got d bad=0
  exp="$(expected_perms "$v")"
  got="$(perm_set "$f")"
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    echo "  FAIL P1 [$v]: not in the APK but in its list: $d"; bad=1
  done < <(LC_ALL=C comm -23 <(printf '%s\n' "$exp") <(printf '%s\n' "$got"))
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    echo "  FAIL P1 [$v]: in the APK but not in its list: $d"; bad=1
  done < <(LC_ALL=C comm -13 <(printf '%s\n' "$exp") <(printf '%s\n' "$got"))
  return $bad
}

# check_identity VARIANT BADGING-FILE: P2.
check_identity() {
  local v="$1" f="$2" want_pkg want_dbg pkg dbg=0
  eval "want_pkg=\"\${PKG_$v}\"; want_dbg=\"\${DEBUGGABLE_$v}\""
  pkg="$(sed -n "s/^package: name='\([^']*\)'.*/\1/p" "$f" | head -n1)"
  grep -q '^application-debuggable' "$f" && dbg=1
  if [ "$pkg" != "$want_pkg" ] || [ "$dbg" != "$want_dbg" ]; then
    echo "  FAIL P2 [$v]: package '$pkg' debuggable=$dbg, expected '$want_pkg' debuggable=$want_dbg"
    return 1
  fi
  return 0
}

# scan RULE LABEL MODE FILE PATTERN...: MODE "absent" fails on each pattern found in FILE, "present" on each missing.
scan() {
  local rule="$1" label="$2" mode="$3" f="$4" bad=0 p; shift 4
  for p in "$@"; do
    if grep -Fq -- "$p" "$f"; then
      [ "$mode" = absent ] && { echo "  FAIL $rule [$label]: found $p"; bad=1; }
    else
      [ "$mode" = present ] && { echo "  FAIL $rule [$label]: positive control: $p not found, the scan reads nothing"; bad=1; }
    fi
  done
  return $bad
}

# classpath_section DEPS-FILE CONFIGURATION: that configuration's tree from `gradlew :app:dependencies`.
classpath_section() {
  awk -v c="$2" 'index($0, c " - ") == 1 { on = 1; print; next } on && /^$/ { exit } on' "$1"
}

# on_classpath DEPS-FILE CONFIGURATION PROJECT: 0 when PROJECT (":labhelper") is in the tree, 2 when the configuration
# is not in the file at all (so a renamed configuration never passes a "not on the classpath" rule by reading nothing).
on_classpath() {
  local sec; sec="$(classpath_section "$1" "$2")"
  [ -n "$sec" ] || return 2
  printf '%s\n' "$sec" | grep -Fq "project '$3'"
}

# absent_from LABEL DEPS CONF PROJECT RULE / present_in ...: the classpath rules with their result printed.
absent_from() {
  on_classpath "$2" "$3" "$4"; case $? in
    0) echo "  FAIL $5 [$1]: $4 is on $3"; return 1 ;;
    2) echo "  FAIL $5 [$1]: $3 not found in the dependency report"; return 1 ;;
  esac
  return 0
}
present_in() {
  on_classpath "$2" "$3" "$4"; case $? in
    0) return 0 ;;
    2) echo "  FAIL $5 [$1]: $3 not found in the dependency report"; return 1 ;;
  esac
  echo "  FAIL $5 [$1]: positive control: $4 is not on $3"; return 1
}

self_test() {
  local tmp; tmp="$(mktemp -d)"
  local fails=0 cases=0
  # t NAME EXPECT(pass|fail) COMMAND...: the command's result must match EXPECT.
  t() {
    local name="$1" expect="$2" got=pass; shift 2
    cases=$((cases + 1)); "$@" > "$tmp/out" 2>&1 || got=fail
    if [ "$got" = "$expect" ]; then echo "  self-test ok: $name ($expect)"
    else echo "  self-test FAILED: $name expected $expect, got $got"; sed 's/^/      /' "$tmp/out"; fails=$((fails + 1)); fi
  }
  # P1: the release list written as aapt2 prints it, then one change at a time.
  {
    echo "package: $BASE_ID.dev"
    local x; for x in $PERMS_developmentRelease; do echo "uses-permission: name='android.permission.$x'"; done
    echo "permission: $BASE_ID.dev.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
    echo "uses-permission: name='$BASE_ID.dev.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'"
  } > "$tmp/rel.txt"
  t release_list_exact pass compare_perms developmentRelease "$tmp/rel.txt"
  { cat "$tmp/rel.txt"; echo "uses-permission: name='android.permission.INTERNET'"; } > "$tmp/rel_internet.txt"
  t release_with_internet fail compare_perms developmentRelease "$tmp/rel_internet.txt"
  t debug_list_without_internet fail compare_perms developmentDebug "$tmp/rel.txt"
  t debug_list_with_internet pass compare_perms developmentDebug "$tmp/rel_internet.txt"
  grep -v READ_SMS "$tmp/rel.txt" > "$tmp/rel_missing.txt"
  t release_missing_one fail compare_perms developmentRelease "$tmp/rel_missing.txt"
  { cat "$tmp/rel.txt"; echo "uses-permission: name='android.permission.ACCESS_FINE_LOCATION'"; } > "$tmp/rel_new.txt"
  t release_new_permission fail compare_perms developmentRelease "$tmp/rel_new.txt"
  { cat "$tmp/rel.txt"; echo "uses-permission-sdk-23: name='android.permission.READ_SMS'"; } > "$tmp/rel_sdk23.txt"
  t release_sdk23_line fail compare_perms developmentRelease "$tmp/rel_sdk23.txt"
  sed "s/name='android.permission.SEND_SMS'/name='android.permission.SEND_SMS' maxSdkVersion='34'/" "$tmp/rel.txt" > "$tmp/rel_max.txt"
  t release_max_sdk fail compare_perms developmentRelease "$tmp/rel_max.txt"
  { cat "$tmp/rel.txt"; echo "uses-feature: name='android.hardware.telephony'"; } > "$tmp/rel_unknown.txt"
  t release_unknown_line fail compare_perms developmentRelease "$tmp/rel_unknown.txt"
  : > "$tmp/empty.txt"
  t release_empty_list fail compare_perms developmentRelease "$tmp/empty.txt"
  # P2
  printf "package: name='%s' versionCode='1'\napplication-debuggable\n" "$BASE_ID.dev" > "$tmp/b_dbg.txt"
  printf "package: name='%s' versionCode='1'\n" "$BASE_ID.dev" > "$tmp/b_rel.txt"
  printf "package: name='%s' versionCode='1'\napplication-debuggable\n" "$BASE_ID.lab" > "$tmp/b_lab.txt"
  t identity_debug pass check_identity developmentDebug "$tmp/b_dbg.txt"
  t identity_release pass check_identity developmentRelease "$tmp/b_rel.txt"
  t identity_release_debuggable fail check_identity developmentRelease "$tmp/b_dbg.txt"
  t identity_lab_as_debug fail check_identity developmentDebug "$tmp/b_lab.txt"
  # L1 and A1 scans.
  printf '%s\n' "|0000: const-string v0, \"app_process\" // string@0001" > "$tmp/d_appproc.txt"
  printf '%s\n' "|0000: const-string v0, \"registerAudioPolicy\" // string@0002" > "$tmp/d_policy.txt"
  printf '%s\n' "  Class descriptor  : 'Lcom/example/simcompanion/gateway/lab/HelperBridge;'" > "$tmp/d_lab.txt"
  printf '%s\n' "  Class descriptor  : 'Lcom/example/simcompanion/gateway/MainActivity;'" > "$tmp/d_clean.txt"
  printf '%s\n' "|0000: const-string v1, \"/v1/customer/login\" // string@0003" > "$tmp/d_route.txt"
  printf '%s\n' "  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'" > "$tmp/d_acc.txt"
  t lab_scan_app_process fail scan L1 synthetic absent "$tmp/d_appproc.txt" "${LAB_PATTERNS[@]}"
  t lab_scan_audio_policy fail scan L1 synthetic absent "$tmp/d_policy.txt" "${LAB_PATTERNS[@]}"
  t lab_scan_lab_class fail scan L1 synthetic absent "$tmp/d_lab.txt" "${LAB_PATTERNS[@]}"
  t lab_scan_clean pass scan L1 synthetic absent "$tmp/d_clean.txt" "${LAB_PATTERNS[@]}"
  t lab_control_empty fail scan L1 synthetic present "$tmp/d_clean.txt" "${LAB_CONTROL_PATTERNS[@]}"
  t account_scan_route fail scan A1 synthetic absent "$tmp/d_route.txt" "${ACCOUNT_PATTERNS[@]}"
  t account_scan_class fail scan A1 synthetic absent "$tmp/d_acc.txt" "${ACCOUNT_PATTERNS[@]}"
  t account_scan_clean pass scan A1 synthetic absent "$tmp/d_clean.txt" "${ACCOUNT_PATTERNS[@]}"
  t account_control_empty fail scan A1 synthetic present "$tmp/d_clean.txt" "${ACCOUNT_PATTERNS[@]}"
  # L2 and A1 classpath rules.
  printf '%s\n' "labDebugRuntimeClasspath - Runtime classpath of '/labDebug'." "+--- project ':labhelper'" "" \
    "developmentDebugRuntimeClasspath - Runtime classpath of '/developmentDebug'." "+--- project ':account'" \
    "\\--- androidx.core:core:1.19.1" "" "developmentReleaseRuntimeClasspath - Runtime classpath of '/developmentRelease'." \
    "\\--- androidx.core:core:1.19.1" "" > "$tmp/deps.txt"
  t classpath_project_present fail absent_from x "$tmp/deps.txt" labDebugRuntimeClasspath :labhelper L2
  t classpath_project_absent pass absent_from x "$tmp/deps.txt" developmentDebugRuntimeClasspath :labhelper L2
  t classpath_account_present fail absent_from x "$tmp/deps.txt" developmentDebugRuntimeClasspath :account A1
  t classpath_account_absent pass absent_from x "$tmp/deps.txt" developmentReleaseRuntimeClasspath :account A1
  t classpath_missing_configuration fail absent_from x "$tmp/deps.txt" productionReleaseRuntimeClasspath :account A1
  t classpath_control pass present_in x "$tmp/deps.txt" labDebugRuntimeClasspath :labhelper L2
  t classpath_control_missing fail present_in x "$tmp/deps.txt" developmentReleaseRuntimeClasspath :account A1
  rm -rf "$tmp"
  if [ "$fails" -ne 0 ]; then echo "LAB ISOLATION SELF-TEST: FAIL ($fails case(s))"; exit 1; fi
  echo "LAB ISOLATION SELF-TEST: OK ($cases cases)"
  exit 0
}

if [ "${1:-}" = "--self-test" ]; then
  [ $# -eq 1 ] || { echo "usage: $0 [--self-test]"; exit 2; }
  self_test
fi
[ $# -eq 0 ] || { echo "usage: $0 [--self-test]"; exit 2; }

cd "$AND" || { echo "no apps/android"; exit 2; }
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] && [ -f local.properties ]; then
  SDK="$(sed -n 's/^sdk.dir=//p' local.properties | head -n1)"
fi
if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
  echo "BLOCKED: Android SDK not found (set ANDROID_HOME or sdk.dir); cannot inspect the built dex."
  exit 3
fi
DEXDUMP="$(ls "$SDK"/build-tools/*/dexdump 2>/dev/null | sort -V | tail -n1)"
AAPT2="$(ls "$SDK"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -n1)"
if [ -z "$DEXDUMP" ] || [ -z "$AAPT2" ]; then
  echo "BLOCKED: no build-tools dexdump/aapt2 under $SDK; cannot read the APKs."
  exit 3
fi

GRADLEW="./gradlew"
fail=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# assembleXxx -> apk path apps/android/app/build/outputs/apk/<flavor>/<buildtype>/... (no ${v^}: bash 3.2 too)
apk_dir_of() { echo "app/build/outputs/apk/$(echo "$1" | sed -E 's/(Debug|Release)$//')/$(echo "$1" | grep -oE '(Debug|Release)$' | tr 'A-Z' 'a-z')"; }
task_of() { echo ":app:assemble$(echo "$1" | cut -c1 | tr 'a-z' 'A-Z')$(echo "$1" | cut -c2-)"; }
apk_of() { ls "$(apk_dir_of "$1")"/*.apk 2>/dev/null | head -n1; }

ALL_VARIANTS=("${DEV_VARIANTS[@]}" "$LAB_VARIANT")
# Always build: an APK left from an older tree would pass or fail for the wrong code.
tasks=()
for v in "${ALL_VARIANTS[@]}"; do
  rm -f "$(apk_dir_of "$v")"/*.apk
  tasks+=("$(task_of "$v")")
done
echo "building ${ALL_VARIANTS[*]} ..."
"$GRADLEW" --no-daemon -q "${tasks[@]}" >/dev/null 2>&1 || { echo "  ! build failed: ${tasks[*]}"; exit 1; }
"$GRADLEW" --no-daemon -q :app:dependencies > "$WORK/deps.txt" 2>/dev/null \
  || { echo "  ! could not read the dependency report (:app:dependencies)"; exit 1; }

# dump_apk VARIANT: $WORK/<v>.{dex,perms,badging,manifest}.txt; 1 when a tool fails on it.
dump_apk() {
  local v="$1" apk d="$WORK/$1"
  apk="$(apk_of "$v")"
  [ -n "$apk" ] || { echo "  FAIL [$v]: no apk at $(apk_dir_of "$v")"; return 1; }
  apk="$AND/$apk"
  mkdir -p "$d"
  ( cd "$d" && unzip -oq "$apk" 'classes*.dex' ) || { echo "  FAIL [$v]: could not unzip $apk"; return 1; }
  : > "$WORK/$v.dex.txt"
  local dex
  for dex in "$d"/classes*.dex; do
    [ -f "$dex" ] || continue
    "$DEXDUMP" -d "$dex" >> "$WORK/$v.dex.txt" 2>/dev/null || { echo "  FAIL [$v]: dexdump failed on $(basename "$dex")"; return 1; }
  done
  "$AAPT2" dump permissions "$apk" > "$WORK/$v.perms.txt" 2>/dev/null || { echo "  FAIL [$v]: aapt2 could not read permissions"; return 1; }
  "$AAPT2" dump badging "$apk" > "$WORK/$v.badging.txt" 2>/dev/null || { echo "  FAIL [$v]: aapt2 could not read badging"; return 1; }
  "$AAPT2" dump xmltree --file AndroidManifest.xml "$apk" > "$WORK/$v.manifest.txt" 2>/dev/null \
    || { echo "  FAIL [$v]: aapt2 could not read the manifest"; return 1; }
  echo "read $v: $(basename "$apk") ($(grep -c '^  Class descriptor' "$WORK/$v.dex.txt") classes)"
}

declare -A READ_OK=()
for v in "${ALL_VARIANTS[@]}"; do
  if dump_apk "$v"; then READ_OK[$v]=1; else fail=1; fi
done

for v in "${ALL_VARIANTS[@]}"; do
  [ -n "${READ_OK[$v]:-}" ] || continue
  # P2 first: a permission list is only meaningful against the right APK.
  if ! check_identity "$v" "$WORK/$v.badging.txt"; then fail=1; continue; fi
  compare_perms "$v" "$WORK/$v.perms.txt" && echo "  ok P1/P2 [$v]: exact permission list ($(perm_set "$WORK/$v.perms.txt" | wc -l | tr -d ' ') lines), package and debuggable flag" || fail=1
done

# L1, L2: the development variants carry nothing of the lab; positive controls on the lab variant.
for v in "${DEV_VARIANTS[@]}"; do
  [ -n "${READ_OK[$v]:-}" ] || continue
  scan L1 "$v" absent "$WORK/$v.dex.txt" "${LAB_PATTERNS[@]}" && echo "  ok L1 [$v]: no lab/helper/app_process/hidden-API symbols" || fail=1
  absent_from "$v" "$WORK/deps.txt" "${v}RuntimeClasspath" :labhelper L2 && echo "  ok L2 [$v]: :labhelper not on ${v}RuntimeClasspath" || fail=1
done
if [ -n "${READ_OK[$LAB_VARIANT]:-}" ]; then
  scan L1 "$LAB_VARIANT" present "$WORK/$LAB_VARIANT.dex.txt" "${LAB_CONTROL_PATTERNS[@]}" \
    && echo "  ok L1 control [$LAB_VARIANT]: the scan finds the lab packages and the hidden call-audio names" || fail=1
fi
present_in "$LAB_VARIANT" "$WORK/deps.txt" "${LAB_VARIANT}RuntimeClasspath" :labhelper L2 \
  && echo "  ok L2 control [$LAB_VARIANT]: :labhelper is on ${LAB_VARIANT}RuntimeClasspath" || fail=1

# A1: no account client in the lab and development release variants; positive control on development debug.
for v in "${NO_ACCOUNT_VARIANTS[@]}"; do
  [ -n "${READ_OK[$v]:-}" ] || continue
  a=0
  scan A1 "$v" absent "$WORK/$v.dex.txt" "${ACCOUNT_PATTERNS[@]}" || a=1
  scan A1 "$v" absent "$WORK/$v.manifest.txt" "$ACCOUNT_MANIFEST_PATTERN" || a=1
  absent_from "$v" "$WORK/deps.txt" "${v}RuntimeClasspath" :account A1 || a=1
  [ "$a" = 0 ] && echo "  ok A1 [$v]: no account classes, glue classes, route strings, glue component or :account" || fail=1
done
if [ -n "${READ_OK[$ACCOUNT_VARIANT]:-}" ]; then
  a=0
  scan A1 "$ACCOUNT_VARIANT" present "$WORK/$ACCOUNT_VARIANT.dex.txt" "${ACCOUNT_PATTERNS[@]}" || a=1
  scan A1 "$ACCOUNT_VARIANT" present "$WORK/$ACCOUNT_VARIANT.manifest.txt" "$ACCOUNT_MANIFEST_PATTERN" || a=1
  present_in "$ACCOUNT_VARIANT" "$WORK/deps.txt" "${ACCOUNT_VARIANT}RuntimeClasspath" :account A1 || a=1
  [ "$a" = 0 ] && echo "  ok A1 control [$ACCOUNT_VARIANT]: the scans find the account client" || fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "LAB ISOLATION: FAIL"
  exit 1
fi
echo "LAB ISOLATION: OK (exact permissions, package and debuggable flag in ${ALL_VARIANTS[*]}; no lab code in ${DEV_VARIANTS[*]}; no account client in ${NO_ACCOUNT_VARIANTS[*]}; every positive control found)"
exit 0
