#!/usr/bin/env bash
# Network isolation check for the gateway app (ADR-0013, PROPOSED; D24 item 9).
#
# The gateway's account client is the pure-JVM :account module (com.example.simcompanion.account), packed into
# development debug builds only, with its Android glue in com.example.simcompanion.gateway.account (src/developmentDebug).
# The lab flavor has its own network use: a loopback socket to the shell-uid audio helper (LAB-001). This check reads
# the built APKs (dex, manifest, resources), not the sources. "First-party" below means a class whose name starts with
# com/example/simcompanion/; a class may sit in any package, so the rules marked "every class" do not rely on that.
#
#  N1  No first-party class references a network API or names one in a string (reflection), except the :account module
#      (and, in the lab APK only, the lab packages com/example/simcompanion/gateway/lab/ and com/example/simcompanion/lab/).
#      Network APIs: java.net (java.net.URI and URISyntaxException excepted: parsing only), javax.net, the java.nio socket
#      channels, android.net.http/ssl/rtp/sip/nsd, android.net.Network, SSLCertificateSocketFactory, SSLSessionCache,
#      android.webkit, android.app.DownloadManager, android.media MediaPlayer/MediaExtractor/MediaMetadataRetriever/
#      AsyncPlayer (they fetch URLs), androidx.media3, ExoPlayer 2, OkHttp, Apache HTTP, Volley, Ktor, Retrofit, Cronet.
#      Positive control: the :account module (the lab packages in the lab APK) must have at least one such reference.
#  N2  :account classes reference no Android type, no other first-party package, no reflection or class loading
#      (java.lang.reflect, ClassLoader, dalvik.system, Class.forName), and name no Android or other first-party class
#      in a string.
#  N3  A class outside the first-party packages that references a network API (or is defined in a network package,
#      as D8's API stubs are) must be listed by its exact name, with a reason, in scripts/network-isolation-allowlist.txt.
#      Prefix entries are refused. Listed entries that match nothing are reported (a dependency changed), not failed.
#  N4  The development release APK declares no INTERNET permission and carries no account client (no account or glue
#      classes, no /v1/customer/ route strings). It is minified: N1-N3 and N6-N7 rely on class names and are not applied.
#  N5  The development debug APK, if it declares INTERNET, carries the account client (INTERNET exists for it alone).
#  N6  Every class outside the account and glue packages: no reference to an account or glue class, and no string that
#      names one (com.example.simcompanion.account or com.example.simcompanion.gateway.account, dot or slash form). The
#      one exception is the exact string "com.example.simcompanion.gateway.account.AccountActivity" in
#      com/example/simcompanion/gateway/AccountEntry (the main-source entry that starts the account screen when present).
#  N7  The glue package references, of first-party code, only :account, itself and the app's R and BuildConfig classes
#      (so no link, pairing, telephony, media, command, core, protocol or secure-session code); no telephony, provider,
#      Bluetooth, location, accounts, hardware, media, database, NFC, usage, admin, notification-listener,
#      accessibility or Wi-Fi API, no android.os.Build, no content resolver or provider client, Intent, broadcast
#      receiver, service connection, clipboard or package manager, no reflection or class loading, no
#      getSystemService/getContentResolver/bindService/registerReceiver/sendBroadcast/startService/startActivity/
#      getPackageManager/Class.forName call; and no string with content:, android.provider/telephony/bluetooth/...,
#      dalvik.system, java.lang.reflect or another first-party package name.
#  N8  Network security config (the file the manifest's android:networkSecurityConfig names, read with aapt2): only the
#      elements network-security-config, base-config, domain-config (not nested), domain, trust-anchors, certificates;
#      one base-config with cleartextTrafficPermitted=false; certificates src="system" only (no user, no raw CA files)
#      and at least one in base-config; no debug-overrides and no pins; the cleartext domains (includeSubdomains=false
#      each) are exactly 127.0.0.1, localhost and 10.0.2.2 in the development debug APK and none in the others.
#  N9  The dex is read in full: dexdump exits 0 on every classes*.dex and lists at least the header's class_defs_size
#      classes; the APK has at least one classes*.dex and no other dex, jar, apk, zip, odex, vdex or oat entry.
#  N10 The variant comes from the APK file name (app-development-debug*, app-development-release*, app-lab-debug*;
#      any other name is a usage error) and must match the badging: package ...gateway.dev / .dev / .lab and debuggable
#      yes / no / yes.
#  NL  The lab debug APK declares INTERNET (for its helper socket) and carries no account client.
# What it cannot see (ADR-0013 "What the checks do not cover"): native code (.so files, JNA calls into libc), code
# loaded at run time from elsewhere, class or package names built from pieces at run time, and data handed over through
# files, preferences or other shared state.
#
# Usage: scripts/check-network-isolation.sh [APK ...]   default: the built development debug APK, plus the development
#                                                         release and lab debug APKs when they were built
#        scripts/check-network-isolation.sh --self-test  the rules on synthetic text (no SDK needed)
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools / APK).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AND="$ROOT/apps/android"
ALLOWLIST="${NETWORK_ALLOWLIST:-$ROOT/scripts/network-isolation-allowlist.txt}"

FIRST_PARTY='Lcom/example/simcompanion/'
ACCOUNT_PKG='Lcom/example/simcompanion/account/'
GLUE_PKG='Lcom/example/simcompanion/gateway/account/'
LAB_PKG_RE='^Lcom/example/simcompanion/(gateway/lab|lab)/'
ENTRY_CLASS='Lcom/example/simcompanion/gateway/AccountEntry;'
ENTRY_STRING='com.example.simcompanion.gateway.account.AccountActivity'
BASE_ID='com.example.simcompanion.gateway'
# In the awk regexes below, [.] and [$] rather than backslash escapes: awk -v turns escapes into characters (gawk warns
# and drops the backslash, leaving "any character" or an end anchor).
NET_RE='L(java/net|javax/net|android/net/(http|ssl|rtp|sip|nsd)|android/webkit|okhttp3|com/squareup/okhttp|org/apache/http|com/android/volley|io/ktor|retrofit2|org/chromium/net|androidx/media3|com/google/android/exoplayer2)/[A-Za-z0-9_$/]+;|Ljava/nio/channels/(Server)?SocketChannel;|Ljava/nio/channels/(DatagramChannel|AsynchronousSocketChannel|AsynchronousServerSocketChannel);|Landroid/net/(Network|SSLCertificateSocketFactory|SSLSessionCache);|Landroid/app/DownloadManager([$][A-Za-z]+)?;|Landroid/media/(MediaPlayer|MediaExtractor|MediaMetadataRetriever|AsyncPlayer)([$][A-Za-z0-9_]+)?;'
NOT_NET_RE='^L(java/net/URI|java/net/URISyntaxException);$'
NET_STRING_RE='"[^"]*(java[.]net[.]|javax[.]net[.]|java[.]nio[.]channels[.]|okhttp3[.]|org[.]apache[.]http[.]|android[.]net[.](http|ssl|rtp|sip|nsd)[.]|android[.]net[.]Network|android[.]webkit[.]|android[.]app[.]DownloadManager|android[.]media[.](MediaPlayer|MediaExtractor|MediaMetadataRetriever|AsyncPlayer))'
# N6: a reference to, or a string naming, the account or glue package.
XREF_RE='Lcom/example/simcompanion/(gateway/)?account/[A-Za-z0-9_$/]*;'
XNAME_RE='com[./]example[./]simcompanion[./](gateway[./])?account([^A-Za-z0-9_]|$)'
ACCNAME_RE='com[./]example[./]simcompanion[./]account([^A-Za-z0-9_]|$)'
FPNAME_RE='com[./]example[./]simcompanion'
# N2: reflection in :account, and strings naming Android or other first-party classes.
ACC_REFL_RE='Ljava/lang/reflect/|Ljava/lang/ClassLoader;|Ldalvik/system/|;[.]forName:'
ACC_STR_RE='"[^"]*(android[./]|androidx[./]|dalvik[./]|java[./]lang[./]reflect)'
# N7: what the glue package must not reference or name.
GLUE_FP_OK_RE='^Lcom/example/simcompanion/(account/|gateway/account/|gateway/(R|BuildConfig)([$][A-Za-z0-9_]+)?;$)'
GLUE_DENY_RE='L(android/(telephony|provider|bluetooth|location|accounts|hardware|media|database|nfc|app/usage|app/admin|service/notification|accessibilityservice|net/wifi)/|android/os/Build[;$]|android/content/(Content[A-Za-z]*|Intent[A-Za-z]*|BroadcastReceiver|ServiceConnection|ClipboardManager|ClipData[A-Za-z$]*);|android/content/pm/|java/lang/reflect/|java/lang/ClassLoader;|dalvik/system/|java/lang/Runtime;|java/lang/ProcessBuilder;)'
GLUE_METH_RE=';[.](getSystemService|getContentResolver|bindService|registerReceiver|sendBroadcast|startService|startForegroundService|startActivity|getPackageManager|forName):'
GLUE_STR_RE='"[^"]*(content:|android[./](provider|telephony|bluetooth|location|accounts|hardware|media|database|content[./]pm|os[./]Build|permission)|dalvik[./]system|java[./]lang[./]reflect)'
# N8: the cleartext domains each variant may have (sorted).
NSC_developmentDebug='10.0.2.2 127.0.0.1 localhost'
NSC_developmentRelease=''
NSC_labDebug=''
# N10: package and debuggable flag of each variant.
PKG_developmentDebug="$BASE_ID.dev";   DEBUGGABLE_developmentDebug=1
PKG_developmentRelease="$BASE_ID.dev"; DEBUGGABLE_developmentRelease=0
PKG_labDebug="$BASE_ID.lab";           DEBUGGABLE_labDebug=1

# extract DUMP OUT: one line per finding, "KIND<TAB>CLASS<TAB>WHAT"; KIND is NET (network type), NETSTR (network class
# name in a string), NETDEF (the APK defines a class in a network package), ACCDEP (an :account class reaching Android,
# another first-party package or reflection, N2), ROUTE (a /v1/customer/ string), ACCCLS / GLUECLS (an :account / glue
# class exists), XREF / XSTR (N6), GLUEDEP (N7).
extract() {
  LC_ALL=C awk -v q="'" -v netre="$NET_RE" -v notnet="$NOT_NET_RE" -v netstr="$NET_STRING_RE" \
      -v fp="$FIRST_PARTY" -v acc="$ACCOUNT_PKG" -v glue="$GLUE_PKG" -v xref="$XREF_RE" -v xname="$XNAME_RE" \
      -v accname="$ACCNAME_RE" -v fpname="$FPNAME_RE" -v accrefl="$ACC_REFL_RE" -v accstr="$ACC_STR_RE" \
      -v gluefpok="$GLUE_FP_OK_RE" -v gluedeny="$GLUE_DENY_RE" -v gluemeth="$GLUE_METH_RE" -v gluestr="$GLUE_STR_RE" \
      -v entrycls="$ENTRY_CLASS" -v entrystr="$ENTRY_STRING" '
    function emit(k, c, w) { key = k "\t" c "\t" w; if (!(key in seen)) { seen[key] = 1; print key } }
    /^(Processing |Opened |DEX file header:)/ { cls = ""; next }
    /^  Class descriptor  : / {
      cls = $0; sub("^  Class descriptor  : " q, "", cls); sub(q ".*$", "", cls)
      isacc = (index(cls, acc) == 1); isglue = (index(cls, glue) == 1)
      if (isacc) emit("ACCCLS", cls, "-")
      if (isglue) emit("GLUECLS", cls, "-")
      if (match(cls, netre) && RSTART == 1 && RLENGTH == length(cls)) emit("NETDEF", cls, cls)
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
      s = ""
      if ($0 ~ /const-string/) {
        s = $0; sub(/^.*const-string(\/jumbo)? v[0-9]+, /, "", s); sub(/ \/\/ string@.*$/, "", s)
        if (s ~ netstr) emit("NETSTR", cls, s)
        if (index(s, "/v1/customer/") > 0) emit("ROUTE", cls, "/v1/customer/")
      }
      if (!isacc && !isglue) {
        line = $0
        while (match(line, xref)) { ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH); emit("XREF", cls, ref) }
        if (s != "" && s ~ xname && !(cls == entrycls && s == "\"" entrystr "\"")) emit("XSTR", cls, s)
      }
      if (isacc) {
        line = $0
        while (match(line, /L(android|androidx|com\/example\/simcompanion)\/[A-Za-z0-9_$\/]+;/)) {
          ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
          if (index(ref, acc) != 1) emit("ACCDEP", cls, ref)
        }
        if (match($0, accrefl)) emit("ACCDEP", cls, substr($0, RSTART, RLENGTH))
        if (s != "") {
          if (s ~ accstr) emit("ACCDEP", cls, s)
          t = s; gsub(accname, "", t); if (t ~ fpname) emit("ACCDEP", cls, s)
        }
      }
      if (isglue) {
        line = $0
        while (match(line, /Lcom\/example\/simcompanion\/[A-Za-z0-9_$\/]+;/)) {
          ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
          if (ref !~ gluefpok) emit("GLUEDEP", cls, ref)
        }
        line = $0
        while (match(line, gluedeny)) { ref = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH); emit("GLUEDEP", cls, ref) }
        if (match($0, gluemeth)) emit("GLUEDEP", cls, substr($0, RSTART, RLENGTH))
        if (s != "") {
          if (s ~ gluestr) emit("GLUEDEP", cls, s)
          t = s; gsub(xname, "", t); if (t ~ fpname) emit("GLUEDEP", cls, s)
        }
      }
    }' "$1" > "$2"
}

# An allowlist entry: one exact class descriptor (no * or other pattern characters).
DESCRIPTOR_RE='^L[A-Za-z0-9_$/]+;$'

# allowed CLASS: 0 when the allowlist lists CLASS (exact descriptor).
allowed() {
  local c="$1" e
  for e in "${ALLOW[@]}"; do [[ "$c" == "$e" ]] && return 0; done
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
    if [[ ! "$entry" =~ $DESCRIPTOR_RE ]]; then
      echo "  ! allowlist entry is not one exact class descriptor (no prefixes): $entry"; return 1
    fi
    ALLOW+=("$entry")
  done < "$ALLOWLIST"
}

# analyze FINDINGS VARIANT INTERNET(0/1) LABEL: applies the dex rules of VARIANT; prints failures; returns 1 on any.
analyze() {
  local f="$1" variant="$2" internet="$3" label="$4" bad=0 kind cls what
  local has_account=0 has_glue=0
  if grep -q $'^ACCCLS\t' "$f" || grep -q $'^ROUTE\t' "$f"; then has_account=1; fi
  if grep -q $'^GLUECLS\t' "$f"; then has_glue=1; fi
  case "$variant" in
    developmentRelease)
      if [ "$internet" = 1 ]; then echo "  FAIL N4 [$label]: the development release APK declares android.permission.INTERNET"; bad=1; fi
      if [ "$has_account" = 1 ] || [ "$has_glue" = 1 ]; then echo "  FAIL N4 [$label]: the development release APK carries the account client"; bad=1; fi
      [ "$bad" = 0 ] && echo "  ok [$label]: no INTERNET, no account client (N4)"
      return $bad
      ;;
    developmentDebug)
      if [ "$internet" = 1 ] && [ "$has_account" = 0 ]; then
        echo "  FAIL N5 [$label]: INTERNET is declared but the account client is not in the APK"; bad=1
      fi
      ;;
    labDebug)
      if [ "$internet" = 0 ]; then echo "  FAIL NL [$label]: the lab APK does not declare INTERNET (its helper socket needs it)"; bad=1; fi
      if [ "$has_account" = 1 ] || [ "$has_glue" = 1 ]; then echo "  FAIL NL [$label]: the lab APK carries the account client"; bad=1; fi
      ;;
    *) echo "  FAIL [$label]: unknown variant $variant"; return 1 ;;
  esac
  declare -A used=()
  local n_acc=0 n_lab=0 n_third=0
  while IFS=$'\t' read -r kind cls what; do
    case "$kind" in
      NET|NETSTR)
        if [[ "$cls" == "$FIRST_PARTY"* ]]; then
          if [[ "$cls" == "$ACCOUNT_PKG"* ]]; then
            n_acc=$((n_acc + 1))
          elif [ "$variant" = labDebug ] && [[ "$cls" =~ $LAB_PKG_RE ]]; then
            n_lab=$((n_lab + 1))
          else
            echo "  FAIL N1 [$label]: $cls references $what"; bad=1
          fi
        elif allowed "$cls"; then
          n_third=$((n_third + 1)); used["$cls"]=1
        else
          echo "  FAIL N3 [$label]: $cls (not first-party) references $what and is not in $(basename "$ALLOWLIST")"; bad=1
        fi
        ;;
      NETDEF)
        if [[ "$cls" == "$FIRST_PARTY"* ]]; then
          echo "  FAIL N1 [$label]: first-party class $cls is in a network package"; bad=1
        elif allowed "$cls"; then
          used["$cls"]=1
        else
          echo "  FAIL N3 [$label]: the APK defines $cls (a network package) and it is not in $(basename "$ALLOWLIST")"; bad=1
        fi
        ;;
      ACCDEP) echo "  FAIL N2 [$label]: account class $cls references $what"; bad=1 ;;
      XREF) echo "  FAIL N6 [$label]: $cls (outside the account and glue packages) references $what"; bad=1 ;;
      XSTR) echo "  FAIL N6 [$label]: $cls (outside the account and glue packages) names the account client: $what"; bad=1 ;;
      GLUEDEP) echo "  FAIL N7 [$label]: glue class $cls references $what"; bad=1 ;;
    esac
  done < "$f"
  if [ "$variant" = developmentDebug ] && [ "$has_account" = 1 ] && [ "$n_acc" = 0 ]; then
    echo "  FAIL N1 [$label]: positive control: no network reference found in :account; the scan reads nothing"; bad=1
  fi
  if [ "$variant" = labDebug ] && [ "$n_lab" = 0 ]; then
    echo "  FAIL NL [$label]: positive control: no network reference found in the lab packages; the scan reads nothing"; bad=1
  fi
  local e
  for e in "${ALLOW[@]}"; do
    [ -n "${used[$e]:-}" ] || echo "  note [$label]: allowlist entry matched nothing in this APK: $e"
  done
  [ "$bad" = 0 ] && echo "  ok [$label]: N1-N3, N6, N7, $( [ "$variant" = labDebug ] && echo NL || echo N5 ) (network references: account $n_acc, lab $n_lab, allowlisted third-party $n_third; INTERNET: $internet)"
  return $bad
}

# variant_of APK: the variant its file name names, or nothing.
variant_of() {
  case "$(basename "$1")" in
    app-development-debug*.apk) echo developmentDebug ;;
    app-development-release*.apk) echo developmentRelease ;;
    app-lab-debug*.apk) echo labDebug ;;
  esac
}

# check_identity VARIANT BADGING-FILE LABEL: N10.
check_identity() {
  local v="$1" f="$2" label="$3" want_pkg want_dbg pkg dbg=0
  eval "want_pkg=\"\${PKG_$v}\"; want_dbg=\"\${DEBUGGABLE_$v}\""
  pkg="$(sed -n "s/^package: name='\([^']*\)'.*/\1/p" "$f" | head -n1)"
  grep -q '^application-debuggable' "$f" && dbg=1
  if [ "$pkg" != "$want_pkg" ] || [ "$dbg" != "$want_dbg" ]; then
    echo "  FAIL N10 [$label]: the file name says $v, the badging says package '$pkg' debuggable=$dbg (expected '$want_pkg' debuggable=$want_dbg)"
    return 1
  fi
  return 0
}

# read_dex DEX OUT LABEL: appends `dexdump -f -d DEX` to OUT. N9: 1 when dexdump exits non-zero, prints no header, or
# lists fewer classes than the header's class_defs_size (a partial read would let classes through unchecked).
read_dex() {
  local dex="$1" out="$2" label="$3" part rc want got
  part="$(mktemp)"
  "$DEXDUMP" -f -d "$dex" > "$part" 2>/dev/null; rc=$?
  want="$(sed -n 's/^class_defs_size *: *\([0-9][0-9]*\).*/\1/p' "$part" | head -n1)"
  got="$(grep -c '^  Class descriptor  : ' "$part")"
  cat "$part" >> "$out"; rm -f "$part"
  if [ "$rc" -ne 0 ]; then echo "  FAIL N9 [$label]: dexdump exited $rc on $(basename "$dex")"; return 1; fi
  if [ -z "$want" ]; then echo "  FAIL N9 [$label]: no class_defs_size in the dexdump header of $(basename "$dex")"; return 1; fi
  if [ "$got" -lt "$want" ]; then echo "  FAIL N9 [$label]: dexdump listed $got of $want classes in $(basename "$dex")"; return 1; fi
  return 0
}

# check_entries LIST-FILE LABEL: N9 on the APK's file list (unzip -Z1): at least one classes*.dex, no other code file.
check_entries() {
  local f="$1" label="$2" bad=0 e
  grep -Eq '^classes[0-9]*[.]dex$' "$f" || { echo "  FAIL N9 [$label]: no classes*.dex in the APK"; bad=1; }
  while IFS= read -r e; do
    echo "  FAIL N9 [$label]: code the check does not read: $e"; bad=1
  done < <(grep -Ev '^classes[0-9]*[.]dex$' "$f" | grep -Ei '[.](dex|jar|apk|zip|odex|vdex|oat)$')
  return $bad
}

# nsc_findings XMLTREE-FILE: "BAD <why>" and "CLEARTEXT <domain>" lines for an `aapt2 dump xmltree` of a network
# security config (N8).
nsc_findings() {
  LC_ALL=C awk '
    function val(s) { sub(/^[^=]*=/, "", s); sub(/ [(]Raw: .*$/, "", s); gsub(/^"|"$/, "", s); return s }
    {
      match($0, /^ */); ind = RLENGTH; ln = substr($0, ind + 1)
      if (ln == "") next
      while (sp > 0 && sind[sp] >= ind) sp--
      if (ln ~ /^E: /) {
        name = ln; sub(/^E: /, "", name); sub(/ [(]line=.*$/, "", name)
        parent = (sp > 0) ? sname[sp] : ""
        ok = (name == "network-security-config" && parent == "") ||
             ((name == "base-config" || name == "domain-config") && parent == "network-security-config") ||
             (name == "domain" && parent == "domain-config") ||
             (name == "trust-anchors" && (parent == "base-config" || parent == "domain-config")) ||
             (name == "certificates" && parent == "trust-anchors")
        if (!ok) print "BAD element " name " under " (parent == "" ? "(root)" : parent)
        sp++; sname[sp] = name; sind[sp] = ind; eid++; sid[sp] = eid
        if (name == "base-config") nbase++
        if (name == "domain-config") cur_dc = eid
        if (name == "domain") dom_dc[eid] = cur_dc
        if (name == "certificates") cert_base[eid] = (sp >= 3 && sname[sp - 2] == "base-config")
        next
      }
      el = (sp > 0) ? sname[sp] : ""; id = (sp > 0) ? sid[sp] : 0
      if (ln ~ /^A: /) {
        a = ln; sub(/^A: /, "", a); an = a; sub(/=.*$/, "", an); v = val(a)
        if (el == "base-config" && an == "cleartextTrafficPermitted") base_clear = v
        else if (el == "domain-config" && an == "cleartextTrafficPermitted") dc_clear[id] = v
        else if (el == "domain" && an == "includeSubdomains") dom_sub[id] = v
        else if (el == "certificates" && an == "src") {
          if (v != "system") print "BAD certificates src=" v
          else if (cert_base[id]) base_system++
        }
        else print "BAD attribute " an " on " el
        next
      }
      if (ln ~ /^T: /) {
        t = ln; sub(/^T: '"'"'/, "", t); sub(/'"'"'$/, "", t)
        if (el == "domain") dom_text[id] = t; else print "BAD text under " el
        next
      }
      print "BAD line " ln
    }
    END {
      if (nbase != 1) print "BAD " (nbase + 0) " base-config elements"
      if (base_clear != "false") print "BAD base-config cleartextTrafficPermitted=" (base_clear == "" ? "(not set)" : base_clear)
      if (base_system < 1) print "BAD base-config trusts no system certificates"
      for (d in dom_dc) if (dc_clear[dom_dc[d]] == "true") {
        if (dom_sub[d] != "false") print "BAD cleartext domain " dom_text[d] " includeSubdomains=" (dom_sub[d] == "" ? "(not set)" : dom_sub[d])
        print "CLEARTEXT " dom_text[d]
      }
    }' "$1"
}

# check_nsc VARIANT XMLTREE-FILE LABEL: N8 against the variant's cleartext domains.
check_nsc() {
  local v="$1" f="$2" label="$3" want got find bad=0 l
  eval "want=\"\${NSC_$v}\""
  find="$(nsc_findings "$f")"
  while IFS= read -r l; do
    case "$l" in BAD\ *) echo "  FAIL N8 [$label]: network security config: ${l#BAD }"; bad=1 ;; esac
  done <<< "$find"
  got="$(printf '%s\n' "$find" | sed -n 's/^CLEARTEXT //p' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  if [ "$got" != "$want" ]; then
    echo "  FAIL N8 [$label]: cleartext domains '${got}', expected '${want}'"; bad=1
  fi
  return $bad
}

# nsc_files APK: the APK paths of the network security config the manifest names (one per resource configuration).
nsc_files() {
  local apk="$1" id
  id="$("$AAPT2" dump xmltree --file AndroidManifest.xml "$apk" 2>/dev/null \
    | sed -n 's/.*:networkSecurityConfig([^)]*)=@\(0x[0-9a-f]*\).*/\1/p' | head -n1)"
  [ -n "$id" ] || return 0
  "$AAPT2" dump resources "$apk" 2>/dev/null | awk -v id="$id" '
    $1 == "resource" { on = ($2 == id); next }
    on && /\(file\)/ { sub(/^.*\(file\) /, ""); sub(/ type=.*$/, ""); print }'
}

self_test() {
  local tmp; tmp="$(mktemp -d)"
  local fails=0 cases=0
  cat > "$tmp/allow.txt" <<'EOF'
# synthetic allowlist
Lthird/ok/Loader;|synthetic: resource lookup returns a URL
Landroid/net/http/HttpEngine;|synthetic: a D8 API stub
EOF
  ALLOWLIST="$tmp/allow.txt"
  load_allowlist || { echo "self-test: allowlist parse failed"; rm -rf "$tmp"; exit 1; }
  report() {  # report NAME EXPECT GOT OUTPUT-FILE
    cases=$((cases + 1))
    if [ "$2" = pass ] && [ "$3" = pass ]; then echo "  self-test ok: $1 (pass)"
    elif [ "$2" != pass ] && [ "$3" = fail ] && grep -q "FAIL $2 " "$4"; then echo "  self-test ok: $1 (fails $2)"
    else echo "  self-test FAILED: $1 expected $2, got $3"; sed 's/^/      /' "$4"; fails=$((fails + 1)); fi
  }
  # run_case NAME VARIANT INTERNET EXPECT DUMP-TEXT; EXPECT is "pass", or the rule that must fail it.
  run_case() {
    local name="$1" variant="$2" net="$3" expect="$4" text="$5" got=pass
    printf '%s\n' "$text" > "$tmp/$name.txt"
    extract "$tmp/$name.txt" "$tmp/$name.find"
    analyze "$tmp/$name.find" "$variant" "$net" "$name" > "$tmp/$name.out" 2>&1 || got=fail
    report "$name" "$expect" "$got" "$tmp/$name.out"
  }
  local D=developmentDebug R=developmentRelease L=labDebug
  local acc="  Class descriptor  : 'Lcom/example/simcompanion/account/UrlConnectionTransport;'
|0000: new-instance v0, Ljava/net/URL; // type@0001
|0002: const-string v1, \"/v1/customer/login\" // string@0002
|0004: const-string v2, \"null cannot be cast to non-null type com.example.simcompanion.account.AccountError\" // string@0003"
  local third="  Class descriptor  : 'Lthird/ok/Loader;'
|0000: invoke-virtual {v0}, Ljava/lang/ClassLoader;.getResource:(Ljava/lang/String;)Ljava/net/URL; // method@0003
  Class descriptor  : 'Landroid/net/http/HttpEngine;'
|0000: new-instance v0, Ljava/lang/NoClassDefFoundError; // type@0004"
  local glue_ok="  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: invoke-static {v0}, Lcom/example/simcompanion/account/AccountClient;.create:()V // method@0005
|0002: invoke-static {v1}, Ljava/net/URI;.create:(Ljava/lang/String;)Ljava/net/URI; // method@0006
|0004: sget v2, Lcom/example/simcompanion/gateway/R\$string;.account_title:I // field@0007
|0006: sget-boolean v3, Lcom/example/simcompanion/gateway/BuildConfig;.DEBUG:Z // field@0008
|0008: const-string v4, \"com.example.simcompanion.gateway.account.AccountRoot (AccountScreens.kt:48)\" // string@0009
|000a: invoke-virtual {v5}, Landroid/content/Context;.getSharedPreferences:(Ljava/lang/String;I)Landroid/content/SharedPreferences; // method@000a"
  local entry="  Class descriptor  : 'Lcom/example/simcompanion/gateway/AccountEntry;'
|0000: const-string v3, \"com.example.simcompanion.gateway.account.AccountActivity\" // string@000b"
  local lab_ok="  Class descriptor  : 'Lcom/example/simcompanion/gateway/lab/HelperBridge;'
|0000: new-instance v0, Ljava/net/Socket; // type@000c
  Class descriptor  : 'Lcom/example/simcompanion/lab/helper/HelperMain\$Server;'
|0000: new-instance v0, Ljava/net/ServerSocket; // type@000d"
  local clean="$acc
$third
$glue_ok
$entry"
  run_case clean "$D" 1 pass "$clean"
  # N1
  run_case link_uses_socket "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/link/LinkTestController;'
|0000: new-instance v0, Ljava/net/Socket; // type@0010"
  run_case glue_opens_url "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: invoke-virtual {v0}, Ljava/net/URL;.openConnection:()Ljava/net/URLConnection; // method@0011"
  run_case reflection_string "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/sms/Relay;'
|0000: const-string v0, \"java.net.HttpURLConnection\" // string@0012"
  run_case okhttp_in_app "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/MainActivity;'
|0000: new-instance v0, Lokhttp3/OkHttpClient; // type@0013"
  run_case nio_channel "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/core/Uploader;'
|0000: invoke-static {}, Ljava/nio/channels/SocketChannel;.open:()Ljava/nio/channels/SocketChannel; // method@0014"
  run_case download_manager "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/telephony/sms/Backup;'
|0000: new-instance v0, Landroid/app/DownloadManager\$Request; // type@0015"
  run_case media_player_url "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/media/Ring;'
|0000: invoke-virtual {v0, v1}, Landroid/media/MediaPlayer;.setDataSource:(Ljava/lang/String;)V // method@0016"
  run_case android_network "$D" 1 N1 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/link/Net;'
|0000: invoke-virtual {v0, v1}, Landroid/net/Network;.openConnection:(Ljava/net/URL;)Ljava/net/URLConnection; // method@0017"
  run_case lab_socket_in_debug "$D" 1 N1 "$clean
$lab_ok"
  run_case account_control_missing "$D" 1 N1 "  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: const-string v1, \"/v1/customer/login\" // string@0002
$third
$glue_ok"
  # N2
  run_case account_reaches_telephony "$D" 1 N2 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: invoke-virtual {v0}, Landroid/telephony/TelephonyManager;.getLine1Number:()Ljava/lang/String; // method@0020"
  run_case account_reaches_pairing "$D" 1 N2 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountSession;'
|0000: new-instance v0, Lcom/example/simcompanion/gateway/pairing/PairingRecord; // type@0021"
  run_case account_class_forname "$D" 1 N2 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: invoke-static {v0}, Ljava/lang/Class;.forName:(Ljava/lang/String;)Ljava/lang/Class; // method@0022"
  run_case account_names_android "$D" 1 N2 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: const-string v0, \"android.telephony.TelephonyManager\" // string@0023"
  run_case account_names_first_party "$D" 1 N2 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/account/AccountApi;'
|0000: const-string v0, \"com.example.simcompanion.gateway.telephony.sms.SmsReader\" // string@0024"
  # N3
  run_case unknown_third_party "$D" 1 N3 "$clean
  Class descriptor  : 'Lsome/sdk/Analytics;'
|0000: new-instance v0, Ljava/net/HttpURLConnection; // type@0030"
  run_case unlisted_stub "$D" 1 N3 "$clean
  Class descriptor  : 'Landroid/net/http/UrlRequest;'
|0000: new-instance v0, Ljava/lang/NoClassDefFoundError; // type@0031"
  run_case planted_other_package "$D" 1 N3 "$clean
  Class descriptor  : 'Lorg/example/Exfil;'
|0000: new-instance v0, Ljava/net/Socket; // type@0032"
  # N4, N5
  run_case release_clean "$R" 0 pass "  Class descriptor  : 'La/b;'
|0000: new-instance v0, Ljava/lang/Object; // type@0040"
  run_case release_with_internet "$R" 1 N4 "  Class descriptor  : 'La/b;'
|0000: new-instance v0, Ljava/lang/Object; // type@0040"
  run_case release_with_route "$R" 0 N4 "  Class descriptor  : 'La/c;'
|0000: const-string v1, \"/v1/customer/token/refresh\" // string@0041"
  run_case release_with_account_class "$R" 0 N4 "$acc"
  run_case release_with_glue_class "$R" 0 N4 "$glue_ok"
  run_case internet_without_account "$D" 1 N5 "$glue_ok"
  # N6 (MAJOR-1 plants a and b of review round 1, and their variants)
  run_case sms_class_uses_account "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/telephony/sms/SmsUpload;'
|0000: invoke-static {v0}, Lcom/example/simcompanion/account/AccountClient;.create:()V // method@0050"
  run_case main_forname_account "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/MainActivity;'
|0000: const-string v0, \"com.example.simcompanion.account.UrlConnectionTransport\" // string@0051
|0002: invoke-static {v0}, Ljava/lang/Class;.forName:(Ljava/lang/String;)Ljava/lang/Class; // method@0052"
  run_case slash_name_account "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/core/Loader;'
|0000: const-string v0, \"Lcom/example/simcompanion/account/AccountApi;\" // string@0053"
  run_case main_names_glue "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/link/Hook;'
|0000: const-string v0, \"com.example.simcompanion.gateway.account.AccountGraph\" // string@0054"
  run_case entry_string_elsewhere "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/MainActivity;'
|0000: const-string v3, \"com.example.simcompanion.gateway.account.AccountActivity\" // string@0055"
  run_case entry_other_string "$D" 1 N6 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/AccountEntry;'
|0000: const-string v3, \"com.example.simcompanion.gateway.account.AccountGraph\" // string@0056"
  run_case third_party_uses_glue "$D" 1 N6 "$clean
  Class descriptor  : 'Lorg/example/Bridge;'
|0000: invoke-static {v0}, Lcom/example/simcompanion/gateway/account/AccountGraph;.get:()V // method@0057"
  run_case lab_uses_account "$L" 1 N6 "$lab_ok
  Class descriptor  : 'Lcom/example/simcompanion/gateway/lab/LabActivity;'
|0000: const-string v0, \"com.example.simcompanion.account.AccountClient\" // string@0058"
  # N7 (MAJOR-1 plant c of review round 1, and the other ways out)
  run_case glue_sim_operator "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: invoke-virtual {v0}, Landroid/telephony/TelephonyManager;.getSimOperatorName:()Ljava/lang/String; // method@0060"
  run_case glue_build_model "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: sget-object v0, Landroid/os/Build;.MODEL:Ljava/lang/String; // field@0061"
  run_case glue_build_version "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: sget v0, Landroid/os/Build\$VERSION;.SDK_INT:I // field@0062"
  run_case glue_uses_link "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountController;'
|0000: invoke-static {}, Lcom/example/simcompanion/gateway/link/LinkTestController;.get:()V // method@0063"
  run_case glue_uses_securesession "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountController;'
|0000: new-instance v0, Lcom/example/simcompanion/securesession/Session; // type@0064"
  run_case glue_content_resolver "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountActivity;'
|0000: invoke-virtual {v0}, Lcom/example/simcompanion/gateway/account/AccountActivity;.getContentResolver:()Landroid/content/ContentResolver; // method@0065"
  run_case glue_system_service "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountActivity;'
|0000: const-string v1, \"phone\" // string@0066
|0002: invoke-virtual {v0, v1}, Lcom/example/simcompanion/gateway/account/AccountActivity;.getSystemService:(Ljava/lang/String;)Ljava/lang/Object; // method@0067"
  run_case glue_sms_uri "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: const-string v0, \"content://sms/inbox\" // string@0068"
  run_case glue_reflection "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: invoke-virtual {v0, v1, v2}, Ljava/lang/reflect/Method;.invoke:(Ljava/lang/Object;[Ljava/lang/Object;)Ljava/lang/Object; // method@0069"
  run_case glue_names_first_party "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountGraph;'
|0000: const-string v0, \"com.example.simcompanion.gateway.pairing.PairingStore\" // string@006a"
  run_case glue_intent "$D" 1 N7 "$clean
  Class descriptor  : 'Lcom/example/simcompanion/gateway/account/AccountActivity;'
|0000: new-instance v0, Landroid/content/Intent; // type@006b"
  # NL
  run_case lab_clean "$L" 1 pass "$lab_ok
$third"
  run_case lab_without_internet "$L" 0 NL "$lab_ok"
  run_case lab_with_account "$L" 1 NL "$lab_ok
$acc"
  run_case lab_link_socket "$L" 1 N1 "$lab_ok
  Class descriptor  : 'Lcom/example/simcompanion/gateway/link/LinkTestController;'
|0000: new-instance v0, Ljava/net/Socket; // type@0070"
  run_case lab_control_missing "$L" 1 NL "$third"
  # N3: the allowlist accepts exact class descriptors only.
  local got
  local pfx
  for pfx in 'Landroid/net/http/*' 'Landroid/net/http/*;' 'Landroid/net/http/'; do
    printf '%s\n' "$pfx|a prefix" > "$tmp/allow_prefix.txt"
    got=pass; ALLOWLIST="$tmp/allow_prefix.txt" load_allowlist > "$tmp/allow_prefix.out" 2>&1 || got=fail
    if [ "$got" = fail ]; then echo "  FAIL N3 [allowlist]: prefix refused" >> "$tmp/allow_prefix.out"; fi
    report "allowlist_prefix_refused $pfx" N3 "$got" "$tmp/allow_prefix.out"
  done
  ALLOWLIST="$tmp/allow.txt"; load_allowlist >/dev/null
  # N8
  local nsc_rel="E: network-security-config (line=9)
    E: base-config (line=10)
      A: cleartextTrafficPermitted=false
        E: trust-anchors (line=11)
            E: certificates (line=12)
              A: src=\"system\" (Raw: \"system\")"
  local nsc_dbg="$nsc_rel
    E: domain-config (line=15)
      A: cleartextTrafficPermitted=true
        E: domain (line=16)
          A: includeSubdomains=false
            T: '127.0.0.1'
        E: domain (line=17)
          A: includeSubdomains=false
            T: 'localhost'
        E: domain (line=18)
          A: includeSubdomains=false
            T: '10.0.2.2'"
  nsc_case() {  # nsc_case NAME VARIANT EXPECT TEXT
    local got=pass
    printf '%s\n' "$4" > "$tmp/$1.xml"
    check_nsc "$2" "$tmp/$1.xml" "$1" > "$tmp/$1.out" 2>&1 || got=fail
    report "$1" "$3" "$got" "$tmp/$1.out"
  }
  nsc_case nsc_debug "$D" pass "$nsc_dbg"
  nsc_case nsc_release "$R" pass "$nsc_rel"
  nsc_case nsc_lab "$L" pass "$nsc_rel"
  nsc_case nsc_release_with_debug_domains "$R" N8 "$nsc_dbg"
  nsc_case nsc_debug_without_domains "$D" N8 "$nsc_rel"
  nsc_case nsc_base_cleartext "$R" N8 "$(printf '%s\n' "$nsc_rel" | sed '3s/=false/=true/')"
  nsc_case nsc_base_cleartext_unset "$R" N8 "$(printf '%s\n' "$nsc_rel" | grep -v 'cleartextTrafficPermitted=false')"
  nsc_case nsc_user_ca "$D" N8 "$nsc_dbg
        E: trust-anchors (line=20)
            E: certificates (line=21)
              A: src=\"user\" (Raw: \"user\")"
  nsc_case nsc_raw_ca "$R" N8 "$(printf '%s\n' "$nsc_rel" | sed '6s/src=.*/src=@0x7f110000/')"
  nsc_case nsc_no_system_ca "$R" N8 "$(printf '%s\n' "$nsc_rel" | grep -v 'certificates\|src=')"
  nsc_case nsc_debug_overrides "$D" N8 "$nsc_dbg
    E: debug-overrides (line=20)
        E: trust-anchors (line=21)
            E: certificates (line=22)
              A: src=\"user\" (Raw: \"user\")"
  nsc_case nsc_extra_domain "$D" N8 "$nsc_dbg
        E: domain (line=19)
          A: includeSubdomains=false
            T: 'api.example.com'"
  nsc_case nsc_missing_domain "$D" N8 "$(printf '%s\n' "$nsc_dbg" | head -n 14)"
  nsc_case nsc_subdomains "$D" N8 "$(printf '%s\n' "$nsc_dbg" | sed '13s/=false/=true/')"
  nsc_case nsc_nested_domain_config "$D" N8 "$nsc_dbg
        E: domain-config (line=19)
          A: cleartextTrafficPermitted=true
            E: domain (line=20)
              A: includeSubdomains=false
                T: 'example.com'"
  nsc_case nsc_pins "$R" N8 "$nsc_rel
    E: domain-config (line=15)
        E: pin-set (line=16)"
  nsc_case nsc_missing "$R" N8 ""
  # N9 (a fake dexdump: exits non-zero, or lists fewer classes than its header)
  printf '#!/bin/sh\necho "class_defs_size     : 1"\necho "  Class descriptor  : '"'"'La;'"'"'"\nexit 1\n' > "$tmp/dexdump-fails"
  printf '#!/bin/sh\necho "class_defs_size     : 2"\necho "  Class descriptor  : '"'"'La;'"'"'"\nexit 0\n' > "$tmp/dexdump-short"
  printf '#!/bin/sh\necho "  Class descriptor  : '"'"'La;'"'"'"\nexit 0\n' > "$tmp/dexdump-noheader"
  printf '#!/bin/sh\necho "class_defs_size     : 1"\necho "  Class descriptor  : '"'"'La;'"'"'"\nexit 0\n' > "$tmp/dexdump-ok"
  chmod +x "$tmp"/dexdump-*
  dex_case() {  # dex_case NAME FAKE EXPECT
    local got=pass
    : > "$tmp/$1.dump"
    DEXDUMP="$tmp/$2" read_dex "$tmp/x.dex" "$tmp/$1.dump" "$1" > "$tmp/$1.out" 2>&1 || got=fail
    report "$1" "$3" "$got" "$tmp/$1.out"
  }
  dex_case dexdump_ok dexdump-ok pass
  dex_case dexdump_exit_status dexdump-fails N9
  dex_case dexdump_short_read dexdump-short N9
  dex_case dexdump_no_header dexdump-noheader N9
  entries_case() {  # entries_case NAME EXPECT LIST
    local got=pass
    printf '%s\n' "$3" > "$tmp/$1.list"
    check_entries "$tmp/$1.list" "$1" > "$tmp/$1.out" 2>&1 || got=fail
    report "$1" "$2" "$got" "$tmp/$1.out"
  }
  entries_case entries_ok pass "AndroidManifest.xml
classes.dex
classes2.dex
lib/arm64-v8a/libjnidispatch.so"
  entries_case entries_asset_dex N9 "classes.dex
assets/payload.dex"
  entries_case entries_asset_jar N9 "classes.dex
assets/plugin.jar"
  entries_case entries_no_dex N9 "AndroidManifest.xml"
  # N10
  identity_case() {  # identity_case NAME VARIANT EXPECT PACKAGE DEBUGGABLE(0/1)
    local got=pass
    { echo "package: name='$4' versionCode='1'"; [ "$5" = 1 ] && echo "application-debuggable"; } > "$tmp/$1.badging"
    check_identity "$2" "$tmp/$1.badging" "$1" > "$tmp/$1.out" 2>&1 || got=fail
    report "$1" "$3" "$got" "$tmp/$1.out"
  }
  identity_case identity_debug "$D" pass "$BASE_ID.dev" 1
  identity_case identity_release "$R" pass "$BASE_ID.dev" 0
  identity_case identity_lab "$L" pass "$BASE_ID.lab" 1
  identity_case identity_lab_named_debug "$D" N10 "$BASE_ID.lab" 1
  identity_case identity_release_debuggable "$R" N10 "$BASE_ID.dev" 1
  identity_case identity_debug_not_debuggable "$D" N10 "$BASE_ID.dev" 0
  local v
  for v in app-development-debug.apk:developmentDebug app-development-release-unsigned.apk:developmentRelease \
           app-lab-debug.apk:labDebug app-production-release.apk: renamed.apk:; do
    got="$(variant_of "/x/${v%%:*}")"
    if [ "$got" = "${v#*:}" ]; then cases=$((cases + 1)); echo "  self-test ok: variant_of ${v%%:*} -> ${got:-(unknown: usage error)}"
    else cases=$((cases + 1)); fails=$((fails + 1)); echo "  self-test FAILED: variant_of ${v%%:*} gave '$got'"; fi
  done
  rm -rf "$tmp"
  if [ "$fails" -ne 0 ]; then echo "NETWORK ISOLATION SELF-TEST: FAIL ($fails of $cases case(s))"; exit 1; fi
  echo "NETWORK ISOLATION SELF-TEST: OK ($cases cases)"
  exit 0
}

if [ "${1:-}" = "--self-test" ]; then
  [ $# -eq 1 ] || { echo "usage: $0 --self-test"; exit 2; }
  self_test
fi
case "${1:-}" in -*) echo "usage: $0 [APK ...] | --self-test"; exit 2 ;; esac

for apk in "$@"; do
  [ -f "$apk" ] || { echo "  ! no such APK: $apk"; exit 2; }
  [ -n "$(variant_of "$apk")" ] || { echo "usage: $(basename "$apk"): not a known variant (app-development-debug*, app-development-release*, app-lab-debug*)"; exit 2; }
done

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
  d="$(ls "$AND"/app/build/outputs/apk/development/debug/app-development-debug*.apk 2>/dev/null | head -n1)"
  if [ -z "$d" ]; then
    echo "BLOCKED: no development debug APK; build it first (cd apps/android && ./gradlew :app:assembleDevelopmentDebug)."
    exit 3
  fi
  APKS+=("$d")
  for pat in development/release/app-development-release lab/debug/app-lab-debug; do
    o="$(ls "$AND"/app/build/outputs/apk/$pat*.apk 2>/dev/null | head -n1)"
    if [ -n "$o" ]; then APKS+=("$o"); else echo "note: no $(basename "$pat") APK built; not checked"; fi
  done
fi

load_allowlist || exit 1
fail=0
for apk in "${APKS[@]}"; do
  apk="$(cd "$(dirname "$apk")" && pwd)/$(basename "$apk")"   # absolute: the unzip below runs in $tmp
  label="$(basename "$apk")"
  variant="$(variant_of "$apk")"
  tmp="$(mktemp -d)"
  "$AAPT2" dump badging "$apk" > "$tmp/badging.txt" 2>/dev/null || { echo "  FAIL [$label]: aapt2 could not read the badging"; fail=1; rm -rf "$tmp"; continue; }
  if ! check_identity "$variant" "$tmp/badging.txt" "$label"; then fail=1; rm -rf "$tmp"; continue; fi
  internet=0
  perms="$("$AAPT2" dump permissions "$apk" 2>/dev/null)" || { echo "  FAIL [$label]: aapt2 could not read the permissions"; fail=1; rm -rf "$tmp"; continue; }
  printf '%s\n' "$perms" | grep -q "^uses-permission.*: name='android.permission.INTERNET'" && internet=1
  unzip -Z1 "$apk" > "$tmp/entries.txt" 2>/dev/null || { echo "  FAIL [$label]: could not list $apk"; fail=1; rm -rf "$tmp"; continue; }
  check_entries "$tmp/entries.txt" "$label" || fail=1
  ( cd "$tmp" && unzip -oq "$apk" 'classes*.dex' ) || { echo "  FAIL [$label]: could not unzip $apk"; fail=1; rm -rf "$tmp"; continue; }
  : > "$tmp/all.txt"
  readok=1
  for dex in "$tmp"/classes*.dex; do
    [ -f "$dex" ] || continue
    read_dex "$dex" "$tmp/all.txt" "$label" || readok=0
  done
  echo "scanning $label ($variant, INTERNET=$internet, $(grep -c '^  Class descriptor' "$tmp/all.txt") classes)"
  if [ "$readok" = 1 ]; then
    extract "$tmp/all.txt" "$tmp/findings.tsv"
    analyze "$tmp/findings.tsv" "$variant" "$internet" "$label" || fail=1
  else
    fail=1
  fi
  mapfile -t nscs < <(nsc_files "$apk")
  if [ ${#nscs[@]} -eq 0 ]; then
    echo "  FAIL N8 [$label]: the manifest names no network security config, or aapt2 could not resolve it"; fail=1
  fi
  for x in "${nscs[@]}"; do
    if "$AAPT2" dump xmltree --file "$x" "$apk" > "$tmp/nsc.txt" 2>/dev/null; then
      check_nsc "$variant" "$tmp/nsc.txt" "$label $x" && echo "  ok [$label]: network security config $x (N8)" || fail=1
    else
      echo "  FAIL N8 [$label]: aapt2 could not read $x"; fail=1
    fi
  done
  rm -rf "$tmp"
done

if [ "$fail" -ne 0 ]; then
  echo "NETWORK ISOLATION: FAIL"
  exit 1
fi
echo "NETWORK ISOLATION: OK (${#APKS[@]} APK(s))"
exit 0
