#!/usr/bin/env bash
# Network isolation check for the gateway app (ADR-0013, PROPOSED; D24 item 9).
#
# The gateway's first network access is the customer account client: the pure-JVM :account module
# (com.example.simcompanion.account) packed into development debug builds only, with its Android glue in
# com.example.simcompanion.gateway.account (src/developmentDebug). This check reads the built dex, not the sources:
#
#  N1  No first-party class outside com.example.simcompanion.account references a network API (java.net sockets/URL
#      connections, javax.net, java.nio socket channels, android.net.http, android.net.ssl, android.webkit, OkHttp,
#      Apache HTTP, Volley, Ktor, Retrofit, Cronet) or names one in a string (reflection). The glue package is first-
#      party too: it may only call the :account module. java.net.URI (parsing only) is not a network API.
#  N2  :account classes reference no Android type and no other first-party package (telephony, SMS, contacts, call log,
#      link, pairing, secure session and protocol code are out of its reach).
#  N3  A third-party class that references a network API must be listed, with a reason, in
#      scripts/network-isolation-allowlist.txt; a new one fails the check. Listed entries that match nothing are
#      reported (a dependency changed) but do not fail it.
#  N4  An APK that is not debuggable declares no INTERNET permission and carries no account client (its classes or the
#      /v1/customer/ route strings). Release builds are minified, so N1-N3 (class names) apply to debuggable APKs only;
#      without INTERNET the platform refuses every socket of a release build.
#  N5  A debuggable APK that declares INTERNET carries the account client (INTERNET exists for it alone).
#
# Usage: scripts/check-network-isolation.sh [APK ...]   default: the built development debug APK, plus the development
#                                                         release APK when one was built
#        scripts/check-network-isolation.sh --self-test  the rules on synthetic dexdump text (no SDK needed)
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools / APK).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AND="$ROOT/apps/android"
ALLOWLIST="${NETWORK_ALLOWLIST:-$ROOT/scripts/network-isolation-allowlist.txt}"

FIRST_PARTY='Lcom/example/simcompanion/'
ACCOUNT_PKG='Lcom/example/simcompanion/account/'
GLUE_PKG='Lcom/example/simcompanion/gateway/account/'
NET_RE='L(java/net|javax/net|android/net/http|android/net/ssl|android/webkit|okhttp3|org/apache/http|com/android/volley|io/ktor|retrofit2|org/chromium/net)/[A-Za-z0-9_$/]+;|Ljava/nio/channels/(Server)?SocketChannel;|Ljava/nio/channels/(DatagramChannel|AsynchronousSocketChannel|AsynchronousServerSocketChannel);'
NOT_NET_RE='^L(java/net/URI|java/net/URISyntaxException);$'
# [.] rather than \. : awk -v turns escapes into characters (gawk warns and drops the backslash, leaving "any character").
NET_STRING_RE='"[^"]*(java[.]net[.]|javax[.]net[.]|okhttp3[.]|org[.]apache[.]http[.]|android[.]net[.]http[.]|android[.]webkit[.])'

# extract DUMP OUT: one line per finding, "KIND<TAB>CLASS<TAB>WHAT"; KIND is NET (network type), NETSTR (network class
# name in a string), NETDEF (the APK defines a class in a network package), ACCDEP (an :account class reaching Android
# or another first-party package), ROUTE (a /v1/customer/ string), ACCCLS / GLUECLS (an :account / glue class exists).
extract() {
  LC_ALL=C awk -v q="'" -v netre="$NET_RE" -v notnet="$NOT_NET_RE" -v netstr="$NET_STRING_RE" \
      -v fp="$FIRST_PARTY" -v acc="$ACCOUNT_PKG" -v glue="$GLUE_PKG" '
    function emit(k, c, w) { key = k "\t" c "\t" w; if (!(key in seen)) { seen[key] = 1; print key } }
    /^  Class descriptor  : / {
      cls = $0; sub("^  Class descriptor  : " q, "", cls); sub(q ".*$", "", cls)
      isacc = (index(cls, acc) == 1)
      if (isacc) emit("ACCCLS", cls, "-")
      if (index(cls, glue) == 1) emit("GLUECLS", cls, "-")
      next
    }
    cls == "" { next }
    {
      line = $0
      while (match(line, netre)) {
        ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
        if (ref !~ notnet && ref != cls) emit("NET", cls, ref)
        else if (ref == cls) emit("NETDEF", cls, ref)
      }
      if ($0 ~ /const-string/) {
        if ($0 ~ netstr) { s = $0; sub(/^.*const-string(\/jumbo)? v[0-9]+, /, "", s); sub(/ \/\/ string@.*$/, "", s); emit("NETSTR", cls, s) }
        if (index($0, "/v1/customer/") > 0) emit("ROUTE", cls, "/v1/customer/")
      }
      if (isacc) {
        line = $0
        while (match(line, /L(android|androidx|com\/example\/simcompanion)\/[A-Za-z0-9_$\/]+;/)) {
          ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
          if (index(ref, acc) != 1) emit("ACCDEP", cls, ref)
        }
      }
    }' "$1" > "$2"
}

# allowed CLASS: 0 when the allowlist lists CLASS (exact descriptor, or a prefix ending in *).
allowed() {
  local c="$1" e
  for e in "${ALLOW[@]}"; do
    case "$e" in
      *\*) [[ "$c" == "${e%\*}"* ]] && return 0 ;;
      *) [[ "$c" == "$e" ]] && return 0 ;;
    esac
  done
  return 1
}

load_allowlist() {
  ALLOW=()
  [ -f "$ALLOWLIST" ] || { echo "  ! no allowlist at $ALLOWLIST"; return 1; }
  local line entry reason
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    entry="${line%%|*}"; reason="${line#*|}"
    entry="${entry//[[:space:]]/}"
    if [ -z "$entry" ] || [ "$reason" = "$line" ] || [ -z "${reason//[[:space:]]/}" ]; then
      echo "  ! allowlist line without an entry and a reason: $line"; return 1
    fi
    ALLOW+=("$entry")
  done < "$ALLOWLIST"
}

# analyze FINDINGS DEBUGGABLE(0/1) INTERNET(0/1) LABEL: applies N1-N5; prints failures; returns 1 on any.
analyze() {
  local f="$1" debuggable="$2" internet="$3" label="$4" bad=0 kind cls what
  local has_account=0 has_any=0
  if grep -q $'^ACCCLS\t' "$f" || grep -q $'^ROUTE\t' "$f"; then has_account=1; fi
  if [ "$has_account" = 1 ] || grep -q $'^GLUECLS\t' "$f"; then has_any=1; fi
  if [ "$debuggable" = 0 ]; then
    if [ "$internet" = 1 ]; then echo "  FAIL N4 [$label]: a non-debuggable APK declares android.permission.INTERNET"; bad=1; fi
    if [ "$has_any" = 1 ]; then echo "  FAIL N4 [$label]: a non-debuggable APK carries the account client"; bad=1; fi
    [ "$bad" = 0 ] && echo "  ok [$label]: not debuggable, no INTERNET, no account client (N4)"
    return $bad
  fi
  if [ "$internet" = 1 ] && [ "$has_account" = 0 ]; then
    echo "  FAIL N5 [$label]: INTERNET is declared but the account client is not in the APK"; bad=1
  fi
  declare -A used=()
  local n_net=0 n_third=0
  while IFS=$'\t' read -r kind cls what; do
    case "$kind" in
      NET|NETSTR)
        if [[ "$cls" == "$FIRST_PARTY"* ]]; then
          if [[ "$cls" != "$ACCOUNT_PKG"* ]]; then
            echo "  FAIL N1 [$label]: $cls references $what"; bad=1
          else
            n_net=$((n_net + 1))
          fi
        else
          if allowed "$cls"; then
            n_third=$((n_third + 1))
            local e; for e in "${ALLOW[@]}"; do case "$e" in *\*) [[ "$cls" == "${e%\*}"* ]] && used["$e"]=1 ;; *) [[ "$cls" == "$e" ]] && used["$e"]=1 ;; esac; done
          else
            echo "  FAIL N3 [$label]: third-party $cls references $what and is not in $(basename "$ALLOWLIST")"; bad=1
          fi
        fi
        ;;
      NETDEF)
        if [[ "$cls" == "$FIRST_PARTY"* ]]; then
          echo "  FAIL N1 [$label]: first-party class $cls is in a network package"; bad=1
        elif allowed "$cls"; then
          local e; for e in "${ALLOW[@]}"; do case "$e" in *\*) [[ "$cls" == "${e%\*}"* ]] && used["$e"]=1 ;; *) [[ "$cls" == "$e" ]] && used["$e"]=1 ;; esac; done
        else
          echo "  FAIL N3 [$label]: the APK defines $cls (a network package) and it is not in $(basename "$ALLOWLIST")"; bad=1
        fi
        ;;
      ACCDEP)
        echo "  FAIL N2 [$label]: account class $cls references $what"; bad=1
        ;;
    esac
  done < "$f"
  local e
  for e in "${ALLOW[@]}"; do
    [ -n "${used[$e]:-}" ] || echo "  note [$label]: allowlist entry matched nothing in this APK: $e"
  done
  [ "$bad" = 0 ] && echo "  ok [$label]: N1-N3, N5 (account-module network references: $n_net, allowlisted third-party: $n_third, INTERNET: $internet)"
  return $bad
}

self_test() {
  local tmp; tmp="$(mktemp -d)"
  local fails=0
  cat > "$tmp/allow.txt" <<'EOF'
# synthetic allowlist
Lthird/ok/Loader;|synthetic: resource lookup returns a URL
Lthird/stub/*|synthetic: prefix entry
EOF
  ALLOWLIST="$tmp/allow.txt"
  load_allowlist || { echo "self-test: allowlist parse failed"; rm -rf "$tmp"; exit 1; }
  # run_case NAME DEBUGGABLE INTERNET EXPECT DUMP-TEXT; EXPECT is "pass", or the rule (N1..N5) that must fail it.
  run_case() {
    local name="$1" dbg="$2" net="$3" expect="$4" text="$5" got=pass
    printf '%s\n' "$text" > "$tmp/$name.txt"
    extract "$tmp/$name.txt" "$tmp/$name.find"
    analyze "$tmp/$name.find" "$dbg" "$net" "$name" > "$tmp/$name.out" 2>&1 || got=fail
    if [ "$expect" = pass ] && [ "$got" = pass ]; then
      echo "  self-test ok: $name (pass)"
    elif [ "$expect" != pass ] && [ "$got" = fail ] && grep -q "FAIL $expect " "$tmp/$name.out"; then
      echo "  self-test ok: $name (fails $expect)"
    else
      echo "  self-test FAILED: $name expected $expect, got $got"; sed 's/^/      /' "$tmp/$name.out"; fails=$((fails + 1))
    fi
  }
  local acc="  Class descriptor  : 'Lcom/example/simcompanion/account/UrlConnectionTransport;'
|0000: new-instance v0, Ljava/net/URL; // type@0001
|0002: const-string v1, \"/v1/customer/login\" // string@0002"
  local third="  Class descriptor  : 'Lthird/ok/Loader;'
|0000: invoke-virtual {v0}, Ljava/lang/ClassLoader;.getResource:(Ljava/lang/String;)Ljava/net/URL; // method@0003
  Class descriptor  : 'Lthird/stub/HttpThing;'
|0000: new-instance v0, Ljava/net/Socket; // type@0004"
  local glue_ok="  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: new-instance v0, Lcom/example/simcompanion/account/UrlConnectionTransport; // type@0005
|0002: invoke-static {v1}, Ljava/net/URI;.create:(Ljava/lang/String;)Ljava/net/URI; // method@0006"
  run_case clean 1 1 pass "$acc
$third
$glue_ok"
  run_case link_uses_socket 1 1 N1 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/gateway/link/LinkTestController;'
|0000: new-instance v0, Ljava/net/Socket; // type@0007"
  run_case glue_opens_url 1 1 N1 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: invoke-virtual {v0}, Ljava/net/URL;.openConnection:()Ljava/net/URLConnection; // method@0008"
  run_case reflection_string 1 1 N1 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/gateway/sms/Relay;'
|0000: const-string v0, \"java.net.HttpURLConnection\" // string@0009"
  run_case okhttp_in_app 1 1 N1 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/gateway/MainActivity;'
|0000: new-instance v0, Lokhttp3/OkHttpClient; // type@000a"
  run_case nio_channel 1 1 N1 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/core/Uploader;'
|0000: invoke-static {}, Ljava/nio/channels/SocketChannel;.open:()Ljava/nio/channels/SocketChannel; // method@000b"
  run_case account_reaches_telephony 1 1 N2 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: invoke-virtual {v0}, Landroid/telephony/TelephonyManager;.getLine1Number:()Ljava/lang/String; // method@000c"
  run_case account_reaches_pairing 1 1 N2 "$acc
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountSession;'
|0000: new-instance v0, Lcom/example/simcompanion/gateway/pairing/PairingRecord; // type@000d"
  run_case unknown_third_party 1 1 N3 "$acc
  Class descriptor  : 'Lsome/sdk/Analytics;'
|0000: new-instance v0, Ljava/net/HttpURLConnection; // type@000e"
  run_case internet_without_account 1 1 N5 "$glue_ok"
  run_case release_clean 0 0 pass "  Class descriptor  : 'La/b;'
|0000: new-instance v0, Ljava/lang/Object; // type@000f"
  run_case release_with_internet 0 1 N4 "  Class descriptor  : 'La/b;'
|0000: new-instance v0, Ljava/lang/Object; // type@000f"
  run_case release_with_route 0 0 N4 "  Class descriptor  : 'La/c;'
|0000: const-string v1, \"/v1/customer/token/refresh\" // string@0010"
  run_case release_with_account_class 0 0 N4 "$acc"
  rm -rf "$tmp"
  if [ "$fails" -ne 0 ]; then echo "NETWORK ISOLATION SELF-TEST: FAIL ($fails case(s))"; exit 1; fi
  echo "NETWORK ISOLATION SELF-TEST: OK (14 cases)"
  exit 0
}

if [ "${1:-}" = "--self-test" ]; then
  [ $# -eq 1 ] || { echo "usage: $0 --self-test"; exit 2; }
  self_test
fi
case "${1:-}" in -*) echo "usage: $0 [APK ...] | --self-test"; exit 2 ;; esac

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] && [ -f "$AND/local.properties" ]; then
  SDK="$(sed -n 's/^sdk.dir=//p' "$AND/local.properties" | head -n1)"
fi
if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
  echo "BLOCKED: Android SDK not found (set ANDROID_HOME or sdk.dir); cannot inspect the built dex."
  exit 3
fi
DEXDUMP="$(ls "$SDK"/build-tools/*/dexdump 2>/dev/null | sort -V | tail -n1)"
AAPT2="$(ls "$SDK"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -n1)"
if [ -z "$DEXDUMP" ] || [ -z "$AAPT2" ]; then
  echo "BLOCKED: no build-tools dexdump/aapt2 under $SDK."
  exit 3
fi

APKS=("$@")
if [ ${#APKS[@]} -eq 0 ]; then
  d="$(ls "$AND"/app/build/outputs/apk/development/debug/*.apk 2>/dev/null | head -n1)"
  if [ -z "$d" ]; then
    echo "BLOCKED: no development debug APK; build it first (cd apps/android && ./gradlew :app:assembleDevelopmentDebug)."
    exit 3
  fi
  APKS+=("$d")
  r="$(ls "$AND"/app/build/outputs/apk/development/release/*.apk 2>/dev/null | head -n1)"
  if [ -n "$r" ]; then APKS+=("$r"); else echo "note: no development release APK built; only the debug APK is checked"; fi
fi

load_allowlist || exit 1
fail=0
for apk in "${APKS[@]}"; do
  [ -f "$apk" ] || { echo "  ! no such APK: $apk"; exit 2; }
  apk="$(cd "$(dirname "$apk")" && pwd)/$(basename "$apk")"   # absolute: the unzip below runs in $tmp
  label="$(basename "$apk")"
  tmp="$(mktemp -d)"
  ( cd "$tmp" && unzip -oq "$apk" 'classes*.dex' ) || { echo "  ! could not unzip $apk"; rm -rf "$tmp"; exit 1; }
  : > "$tmp/all.txt"
  for dex in "$tmp"/classes*.dex; do
    [ -f "$dex" ] || continue
    "$DEXDUMP" -d "$dex" >> "$tmp/all.txt" 2>/dev/null
  done
  debuggable=0; internet=0
  "$AAPT2" dump badging "$apk" 2>/dev/null | grep -q "^application-debuggable" && debuggable=1
  "$AAPT2" dump permissions "$apk" 2>/dev/null | grep -q "name='android.permission.INTERNET'" && internet=1
  echo "scanning $label (debuggable=$debuggable, INTERNET=$internet, $(grep -c '^  Class descriptor' "$tmp/all.txt") classes)"
  extract "$tmp/all.txt" "$tmp/findings.tsv"
  analyze "$tmp/findings.tsv" "$debuggable" "$internet" "$label" || fail=1
  rm -rf "$tmp"
done

if [ "$fail" -ne 0 ]; then
  echo "NETWORK ISOLATION: FAIL"
  exit 1
fi
echo "NETWORK ISOLATION: OK (${#APKS[@]} APK(s))"
exit 0
