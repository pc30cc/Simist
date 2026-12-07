#!/usr/bin/env python3
"""BAT-1 battery-run report (docs/lab/BAT-1-design.md section 7): reads both phones' debug histories of typed records
after the run, and the live captures of the clock brackets, and writes lk1-battery-report-STAMP.json.

Usage: lk1-battery-report.py LOG_DIR STAMP [--readback-stamp S2]
       lk1-battery-report.py --merge-ios-dump LOG_DIR STAMP S2
       lk1-battery-report.py --ring-filter < logcat-output > battery-gw-ring-STAMP.log
       lk1-battery-report.py --self-test

Inputs in LOG_DIR (STAMP: the run's capture stamp; S2: the read-back capture's stamp, scripts/mac/lk1-battery-readback.sh):
  battery-gw-STAMP-R1.jsonl, battery-gw-STAMP-R2.jsonl  the gateway history right after replug and after the end bracket
  battery-gw-sha256-STAMP.txt     the phone's own `sha256sum` of the history file (the hash only)
  battery-gw-series-STAMP.json    the series state file (copied for the evidence; absent when no series was ever armed)
  battery-gw-ring-STAMP.log       `adb logcat -d -v epoch -s SCLinkTest:I` through --ring-filter: only the SYNTH lines C5
                                  reads (queued, acked, not acknowledged, not sent), each cut after the part C5 reads
  battery-ios-STAMP.jsonl, battery-ios-delivered-STAMP.json  the iPhone history merged from its dumps (--merge-ios-dump)
  lk1-bat-STAMP.log               the Mac's action log: "YYYY-MM-DD HH:MM:SS.fff <text>" (Mac wall, full date)
  lt1-ios-*.log, lt1-android-*.log of STAMP and S2 (capture-lt1.sh): the brackets' live lines and the iPhone's dump

--merge-ios-dump reads the `LK1 HIST` lines of lt1-ios-S2.log (one or more dumps), merges them by index and writes
battery-ios-STAMP.jsonl and battery-ios-delivered-STAMP.json. Exit 0 when every record 0..N-1 is there, the digest
matches and the last dump's begin line says queued=0 lost=0; 4 when records or delivered lines are missing, or records
still waited in memory or were lost (queued or lost above 0) (the owner taps "Dump test history to log (debug)" again);
1 when two dumps differ at one index, the digest does not match, or a record is cut off (not a whole record) in each of
3 dumps (a torn last line in the iPhone's file, not the relay); 3 BLOCKED when LOG_DIR or lt1-ios-S2.log is missing.

The checks (exit 1 when one fails) judge the tooling and whether the run counts as "on battery, no debugger": C1 schema,
C2 iPhone completeness, C3 gateway integrity, C4 history = live capture, C5 history covers the logcat ring, C6 brackets,
C7 delay bounds, C8 privacy, C9 battery, C10 no debugger, C11 consistency (I1: an acked event without a `recv` reads
"unknown", never "not received"). What happened to each event (the verdict, the delays, the flags) is an observation
and never changes the exit code. Times: gateway `t` elapsedRealtime (counts deep sleep), `up` uptimeMillis; iPhone `m`
CLOCK_MONOTONIC (counts sleep), `u` uptime; `w` each phone's wall. Two-clock delays are intervals through the start and
end brackets, with linear drift assumed and checked (drift_not_linear). Relay and logcat lines carry no year: it is
taken from the histories, and their local time zone is the Mac's (both phones and the Mac in one zone).

The timed series (section 3; owner decision D26: debug gateway builds, one exact allow-while-idle alarm per planned
event, armed by lk1-battery-start.sh) writes `arm`, `fire`, `next`, `end`, `stale`, `guard`, `power`, the refusal
`send{res:"refused", why:"no_session"}` and `proc{why:"alarm"}` (shared fixture tests/fixtures/battery-history/
records.tsv). A history without an `arm` is "not a battery run" (C3 fails). A planned event without its `fire` is
"alarm did not fire (<why>)", why from the series' `end`: restart (gateway_restarted), stopped (stopped, superseded),
exact_not_allowed (the next alarm could not be exact: the series ended, it never sets an inexact one) or unknown (no
`end`: a force stop, or the history was read before the event's time).

A record that does not validate (C1) is left out of everything else. When the gateway history holds a `cap` record,
the events after it are reported as "history capped" and not judged, and C3 says the gateway history was capped.

Exit codes: 0 every check ok, 1 a check failed (or a merge conflict), 2 usage, 3 BLOCKED (LOG_DIR missing, or neither
history of STAMP in it), 4 the owner must dump the history again. Synthetic lines only in the self-test.
"""
import contextlib
import datetime as dt
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FIXTURES = os.path.join(ROOT, "tests", "fixtures", "battery-history")
REPORT = "lk1-battery-report v1"

# ------------------------------------------------------------------------------------------------------------------
# Vocabularies (constants.json link.states/phases; the apps' enums). The self-test pins the link ones to constants.json.
STATES = ["DISCONNECTED", "DISCOVERING", "CONNECTING", "AUTHENTICATING", "NEGOTIATING", "READY", "DEGRADED",
          "RECONNECTING", "REVOKED"]
PHASES = ["DISCOVERY", "CONNECT", "AUTHENTICATE", "NEGOTIATE"]
EVENTS = ["StartDiscovery", "Stop", "Revoked", "PeerFound", "Connected", "Authenticated", "Negotiated", "QualityDropped",
          "QualityRecovered", "LinkLost", "ReconnectSucceeded", "ReconnectExhausted", "Timeout", "Failed"]
BLE_PHASES = ["IDLE", "WAITING_FOR_BLUETOOTH", "BLUETOOTH_OFF", "NOT_ALLOWED", "UNSUPPORTED", "SCANNING", "FOUND",
              "CONNECTING", "DISCOVERING_GATT", "SUBSCRIBING", "READY", "DISCONNECTED", "FAILED"]
GW_PHASES = ["IDLE", "STARTING", "ADVERTISING", "CONNECTED", "SUBSCRIBED", "STOPPED", "FAILED"]
GW_AUTH = ["NONE", "NOISE_FIXTURE_KEYS", "NOISE_PAIRED_KEYS"]
PLUGS = ["none", "usb", "ac", "wireless", "dock", "other"]
POWER_EVS = ["screen_on", "screen_off", "plug_on", "plug_off", "deep_on", "deep_off", "light_on", "light_off",
             "saver_on", "saver_off"]
SEND_WHY = ["release_build", "no_ready_session", "no_session", "link_refused", "count_out_of_range", "other"]
ARM_REFUSED = ["release_build", "plan_invalid", "no_session", "no_ready_session", "exact_not_allowed"]
END_WHY = ["done", "stopped", "superseded", "gateway_restarted", "exact_not_allowed"]
AUTHZ = ["not-determined", "denied", "authorized", "provisional", "ephemeral", "unknown"]
SETTING = ["not-supported", "disabled", "enabled", "unknown"]
THERMAL = ["nominal", "fair", "serious", "critical", "unknown"]
BAT = ["unknown", "unplugged", "charging", "full"]
PLACES = ["front", "background"]
CLOCKS = {"gw": ["t", "up", "w"], "ios": ["m", "u", "w"]}

INT, BOOL, INTS = ("int",), ("bool",), ("ints",)


def W(vocab):
    return ("word", frozenset(vocab))


def WN(vocab):
    return ("word?", frozenset(vocab))


SCHEMA = {
    "gw": {
        "proc": [("why", W(["first", "alarm"]), True), ("vc", INT, True), ("boot_w", INT, True)],
        "begin": [("why", W(["adb"]), True), ("phase", W(GW_PHASES), True), ("state", W(STATES + ["none"]), True),
                  ("ready_n", INT, True), ("auth", W(GW_AUTH), True)],
        "arm": [("series", INT, True), ("settle_s", INT, True), ("gaps_s", INTS, True), ("exact", BOOL, True),
                ("refused", WN(ARM_REFUSED), True), ("phase", W(GW_PHASES), True),
                ("state", W(STATES + ["none"]), True), ("ready_n", INT, True), ("auth", W(GW_AUTH), True)],
        "fire": [("series", INT, True), ("seq", INT, True), ("planned_t", INT, True), ("late_ms", INT, True)],
        "pw": [("seq", INT, True), ("deep", BOOL, True), ("light", BOOL, True), ("screen", BOOL, True),
               ("saver", BOOL, True), ("plug", W(PLUGS), True), ("charging", BOOL, True), ("pct", INT, True),
               ("bucket", INT, True), ("opt_exempt", BOOL, True), ("bg_restricted", BOOL, True), ("dbg", BOOL, True)],
        "next": [("seq", INT, True), ("in_ms", INT, True)],
        "end": [("series", INT, True), ("why", W(END_WHY), True)],
        "stale": [("series", INT, True), ("index", INT, True)],
        "guard": [("seq", INT, True)],
        "power": [("ev", W(POWER_EVS), True)],
        "send": [("seq", INT, False), ("res", W(["queued", "refused"]), True), ("gw_t", INT, False),
                 ("session_ms", INT, False), ("why", W(SEND_WHY), False)],
        "ack": [("seq", INT, True), ("res", W(["acked", "no_pong", "ended"]), True), ("after_ms", INT, False)],
        "adb_series": [("count", INT, True)],
        "cap": [("level", W(["soft", "hard"]), True)],
        "link": None,
    },
    "ios": {
        "begin": [("why", W(["button"]), True), ("state", W(STATES), True), ("auth", BOOL, True), ("ready_n", INT, True),
                  ("place", W(PLACES), True), ("pd", BOOL, True), ("lpm", BOOL, True), ("dbg", BOOL, True)],
        "proc": [("place", W(PLACES), True), ("pd", BOOL, True), ("dbg", BOOL, True)],
        "app": [("place", W(PLACES), True), ("state", W(STATES), True), ("became_active", BOOL, True)],
        "pd": [("available", BOOL, True)],
        "recv": [("seq", INT, True), ("gw_session_ms", INT, True), ("state", W(STATES), True), ("auth", BOOL, True),
                 ("place", W(PLACES + ["locked-protected-data"]), True), ("pd", BOOL, True), ("lpm", BOOL, True),
                 ("thermal", W(THERMAL), True), ("bat", W(BAT), True), ("pct", INT, True), ("bg_left_s", INT, True),
                 ("dbg", BOOL, True)],
        "post": [("seq", INT, True), ("ok", BOOL, True), ("auth", W(AUTHZ), False)],
        "nset": [("seq", INT, True), ("authorization", W(AUTHZ), True)]
        + [(k, W(SETTING), True) for k in ("alert", "lock_screen", "center", "summary", "sound")],
        "gap": [("lost", INT, True)],
        "cap": [("level", W(["soft", "hard"]), True)],
        "link": None,
    },
}
LINK_COMMON = {
    "state": [("state", W(STATES), True)],
    "transition": [("from", W(STATES), True), ("to", W(STATES), True), ("on", W(EVENTS), True),
                   ("phase", W(PHASES), False)],
    "ready": [("auth", W(["authenticated", "unauthenticated"]), True), ("n", INT, True)],
    "handshake": [("mode", W(["PAIRING", "RECONNECT"]), True), ("role", W(["initiator", "responder"]), True),
                  ("confirmed", BOOL, True)],
    "handshake_failed": [],
    "timer_late": [("what", W(STATES + ["refresh", "reconnect"]), True), ("n", INT, False), ("late_ms", INT, True)],
    "limit_late": [("what", W(["CONNECTING", "AUTHENTICATING", "NEGOTIATING", "gatt_setup", "backoff"]), True),
                   ("n", INT, False), ("late_ms", INT, True)],
    "probe_late": [("late_ms", INT, True)],
    "quality_dropped": [],
    "quality_recovered": [],
    "reconnect_attempt": [("n", INT, True), ("ms", INT, True)],
    "session_start": [],
    "session_stop": [],
}
LINK = {
    "gw": dict(LINK_COMMON, idle_pause=[("ms", INT, True), ("n", INT, True)], idle_pause_end=[], central_on=[],
               central_off=[], cccd_on=[("after_ms", INT, False)], cccd_off=[("after_ms", INT, False)], adv_on=[],
               adv_failed=[], adapter_off=[("central", BOOL, True)], adapter_on=[], adapter_failed=[], boot_start=[],
               boot_skip=[]),
    "ios": dict(LINK_COMMON, ready=LINK_COMMON["ready"] + [("after_uptime_ms", INT, False)],
                ble=[("phase", W(BLE_PHASES), True)], link_up=[],
                # EV-B04-BG-5 F17 diagnostics (counts only).
                start_requested=[("running", BOOL, True)],
                ble_manager=[("made", W(["created", "already", "not_created"]), True), ("create_ms", INT, False),
                             ("bg_left_s", INT, True)],
                restored=[("peripherals", INT, True), ("connected", INT, True), ("scan", BOOL, True),
                          ("pending_kept", INT, True)]),
}

LOWER_SLACK_MS = 5      # `t=` is read just after the hand-off (design 6.2)
PPM = 20e-6             # bracket widening per ms of distance to the bracket's time
BRACKET_SPLIT_MS = 120_000
SLEEP_IN_EXCHANGE_MS = 50
WALL_STEP_MS = 50
REBOOT_STEP_MS = 60_000
LATE_FIRE_MS = 1_000
LATE_OUTCOME_MS = 10_000
COINCIDE_MS = 5_000
WINDOW_TAIL_MS = 15 * 60_000
GAP_CLASSES = {60: "1m", 300: "5m", 900: "15m", 1800: "30m", 3600: "60m", 7200: "120m"}
NOT_SHOWN = [
    "that a person saw a notification when it arrived (posted, delivered and present at the look only)",
    "when the iPhone's radio received an event (only when the app's code ran)",
    "exact delays (two-clock delays are intervals; linear drift between the brackets is assumed and checked)",
    "the gateway without wakes (each event's alarm wakes it, as an SMS would)",
    "whether the probe Ping waited in the gateway's queue",
    "Doze, if it did not happen (then 'not exercised')",
    "the link's state between events (nothing is sampled)",
    "records lost in small windows (each becomes a gap or outcome_missing, never 'not received')",
    "why iOS ended or relaunched the app",
    "real SMS or call behaviour, statistics, battery cost",
    "the detail the whitelist drops (BLE error text, reasons, RSSI)",
]
CAPPED = "history capped (the gateway history's %s cap came before this event: not judged)"
NO_ARM_NOTE = "no armed series in the gateway history (no `arm` record: lk1-battery-start.sh arms it)"


# ------------------------------------------------------------------------------------------------------------------
# Records


def _pairs(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        raise ValueError("duplicate key")
    return dict(pairs)


def parse_record(line):
    """One history line as an ordered dict; ValueError for anything that is not one JSON object."""
    rec = json.loads(line, object_pairs_hook=_pairs, parse_float=lambda s: (_ for _ in ()).throw(ValueError("float")))
    if not isinstance(rec, dict):
        raise ValueError("not an object")
    return rec


def _type_ok(spec, v):
    kind = spec[0]
    if kind == "int":
        return type(v) is int
    if kind == "bool":
        return type(v) is bool
    if kind == "ints":
        return isinstance(v, list) and all(type(x) is int for x in v)
    if kind == "word":
        return isinstance(v, str) and v in spec[1]
    if kind == "word?":
        return v is None or (isinstance(v, str) and v in spec[1])
    return False


def validate(rec, side, full=True):
    """Schema errors of one record (C1): head keys, known kind, allowed keys in their fixed order, typed values, words
    only from the vocabularies. full=False for the fixture form {"k":KIND,<fields>}."""
    errs = []
    keys = list(rec.keys())
    head = ["v", "i", "k"] + CLOCKS[side] if full else ["k"]
    if keys[:len(head)] != head:
        return ["head keys %s, not %s" % (",".join(keys[:len(head)]), ",".join(head))]
    if full:
        if rec["v"] != 1 or type(rec["v"]) is not int:
            errs.append("v is not 1")
        if type(rec["i"]) is not int or rec["i"] < 0:
            errs.append("i is not an index")
        for c in CLOCKS[side]:
            if type(rec[c]) is not int:
                errs.append("clock %s is not an integer" % c)
    kind = rec["k"]
    if kind not in SCHEMA[side]:
        return errs + ["unknown kind"]
    spec = SCHEMA[side][kind]
    body = keys[len(head):]
    if kind == "link":
        ev = rec.get("ev")
        if not body or body[0] != "ev" or ev not in LINK[side]:
            return errs + ["link record without a known ev"]
        spec = LINK[side][ev]
        body = body[1:]
    allowed = [k for k, _, _ in spec]
    pos = 0
    for k in body:
        if k not in allowed:
            errs.append("key not in schema: %s" % k)
            continue
        idx = allowed.index(k)
        if idx < pos:
            errs.append("key out of order: %s" % k)
        pos = idx + 1
    for k, sp, req in spec:
        if k not in rec:
            if req:
                errs.append("missing key: %s" % k)
        elif not _type_ok(sp, rec[k]):
            errs.append(("word not in vocabulary: %s" if sp[0].startswith("word") else "bad value type: %s") % k)
    # The keys the tap always writes for these forms (the analysis reads them).
    if kind == "send" and rec.get("res") == "queued":
        errs += ["missing key: %s (a queued send)" % k for k in ("seq", "gw_t", "session_ms") if k not in rec]
    if kind == "ack" and rec.get("res") == "acked" and "after_ms" not in rec:
        errs.append("missing key: after_ms (an acked outcome)")
    return errs


def load_history(path, side):
    """(records, raw lines, errors) of one history copy; records are None when the file is absent."""
    if not os.path.exists(path):
        return None, [], ["missing: %s" % os.path.basename(path)]
    with open(path, "rb") as f:
        data = f.read()
    errs = []
    text = data.decode("utf-8", errors="replace")
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    elif lines:
        errs.append("%s: last line not ended" % os.path.basename(path))
    recs = []
    for n, line in enumerate(lines):
        try:
            rec = parse_record(line)
        except ValueError:
            errs.append("%s line %d: not a record" % (os.path.basename(path), n))
            recs.append(None)
            continue
        e = validate(rec, side)
        errs += ["%s line %d (%s): %s" % (os.path.basename(path), n, rec.get("k"), x) for x in e]
        if e:
            continue  # a record that does not validate fails C1 and is left out of the analysis
        if rec["i"] != n:
            errs.append("%s line %d (%s): i is %d at line %d" % (os.path.basename(path), n, rec["k"], rec["i"], n))
        recs.append(rec)
    return [r for r in recs if r is not None], lines, errs


def fixture_errors():
    """C1's fixture part: every expected record of lines.tsv and every row of records.tsv validates."""
    errs = []
    for name, cols in (("lines.tsv", 4), ("records.tsv", 3)):
        path = os.path.join(FIXTURES, name)
        if not os.path.exists(path):
            errs.append("missing fixture %s" % name)
            continue
        with open(path, encoding="utf-8") as f:
            for n, raw in enumerate(f.read().split("\n"), 1):
                if raw.startswith("#") or not raw.strip():
                    continue
                c = raw.split("\t")
                if len(c) != cols or c[0] not in CLOCKS:
                    errs.append("%s:%d: bad row" % (name, n))
                    continue
                expected = c[3] if cols == 4 else c[2]
                if cols == 4 and c[1] == "drop":
                    if expected != "-":
                        errs.append("%s:%d: a dropped line with a record" % (name, n))
                    continue
                try:
                    rec = parse_record(expected)
                except ValueError:
                    errs.append("%s:%d: not a record" % (name, n))
                    continue
                errs += ["%s:%d: %s" % (name, n, e) for e in validate(rec, c[0], full=False)]
    return errs


# ------------------------------------------------------------------------------------------------------------------
# Privacy (C8)

HEX_RUN = re.compile(r"[0-9A-Fa-f]{12,}")
UUID_FORM = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
MAC_FORM = re.compile(r"(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}")


def privacy_findings(text):
    """Identifier forms in text: a hex run of 12 or more characters with a letter in it (decimal clocks and digests
    have none), a UUID or a MAC address. Returns kinds only, never the text found."""
    out = []
    if any(re.search(r"[A-Fa-f]", m.group(0)) for m in HEX_RUN.finditer(text)):
        out.append("hex run of 12 or more characters")
    if UUID_FORM.search(text):
        out.append("UUID form")
    if MAC_FORM.search(text):
        out.append("MAC address form")
    return out


# ------------------------------------------------------------------------------------------------------------------
# Digest and the iPhone's dump

FNV_OFFSET, FNV_PRIME = 14695981039346656037, 1099511628211


def fnv1a64(data):
    h = FNV_OFFSET
    for b in data:
        h = ((h ^ b) * FNV_PRIME) & 0xFFFFFFFFFFFFFFFF
    return h


def digest_of(records):
    return fnv1a64(b"".join(r.encode("utf-8") + b"\n" for r in records))


HIST_BEGIN = re.compile(r"^LK1 HIST begin n=(\d+) bytes=(\d+) queued=(\d+) lost=(\d+)$")
HIST_REC = re.compile(r"^LK1 HIST (\d+)/(\d+) (.*)$")
HIST_DELIVERED = re.compile(r"^LK1 HIST delivered seq=(\d+) gw_session_ms=(\d+) date_ms=(\d+)$")
HIST_END = re.compile(r"^LK1 HIST end n=(\d+) digest=(\d+) delivered=(\d+) old_form=(\d+)$")


TORN_DUMPS = 3  # the read-back's taps: a record cut off in this many dumps is cut off in the file, not by the relay


def merge_dumps(messages):
    """Merges the `LK1 HIST` dumps in relay messages by index. status: complete, incomplete (records or delivered lines
    missing, no dump, or the last dump's begin line counts records still waiting in memory or lost: queued or lost above
    0), torn (an index whose every line, in TORN_DUMPS dumps or more, is not a whole record: a torn line in the file),
    conflict (two dumps differ at one index, or an end line disagrees) or digest_mismatch."""
    union, conflicts, ends, dumps, current, torn = {}, [], [], 0, None, set()
    for msg in messages:
        m = HIST_BEGIN.match(msg)
        if m:
            dumps += 1
            current = {"delivered": [], "lost": int(m.group(4)), "queued": int(m.group(3))}
            continue
        m = HIST_REC.match(msg)
        if m:
            k, n, payload = int(m.group(1)), int(m.group(2)), m.group(3)
            if not (payload.startswith("{") and payload.endswith("}")):
                torn.add(k)  # cut off: by the relay (a later dump may give it whole) or in the file (every dump)
            elif k >= n:
                conflicts.append("index %d of %d" % (k, n))
            elif k in union and union[k] != payload:
                conflicts.append("index %d differs between dumps" % k)
            else:
                union.setdefault(k, payload)
            continue
        m = HIST_DELIVERED.match(msg)
        if m and current is not None:
            current["delivered"].append({"seq": int(m.group(1)), "gw_session_ms": int(m.group(2)),
                                         "date_ms": int(m.group(3))})
            continue
        m = HIST_END.match(msg)
        if m:
            ends.append({"n": int(m.group(1)), "digest": int(m.group(2)), "delivered_count": int(m.group(3)),
                         "old_form": int(m.group(4)), "begin": current})
            current = None
    out = {"dumps": dumps, "n": None, "digest": None, "records": [], "delivered": [], "old_form": 0, "missing": [],
           "delivered_complete": False, "queued": None, "lost": None, "conflicts": conflicts}
    if not ends:
        out["status"] = "incomplete"
        out["detail"] = "no complete dump (no end line)" if union else "no dump lines"
        return out
    n = max(e["n"] for e in ends)
    last = [e for e in ends if e["n"] == n]
    if len({e["digest"] for e in last}) > 1:
        conflicts.append("two dumps of %d records with different digests" % n)
    # The delivered list of the last dump of those records whose delivered lines all came through.
    full = [e for e in last if e["begin"] is not None and len(e["begin"]["delivered"]) == e["delivered_count"]]
    end = (full or last)[-1]
    for k, payload in union.items():
        try:
            if parse_record(payload).get("i") != k:
                conflicts.append("index %d holds another record's i" % k)
        except ValueError:
            conflicts.append("index %d is not a record" % k)
    out.update(n=n, digest=end["digest"], old_form=end["old_form"])
    out["missing"] = [k for k in range(n) if k not in union]
    torn_left = [k for k in out["missing"] if k in torn]
    begin = end["begin"]
    out["delivered"] = begin["delivered"] if begin else []
    out["delivered_complete"] = begin is not None and len(out["delivered"]) == end["delivered_count"]
    out["queued"], out["lost"] = (begin["queued"], begin["lost"]) if begin else (None, None)
    if conflicts:
        out["status"], out["detail"] = "conflict", "; ".join(conflicts[:5])
    elif torn_left and dumps >= TORN_DUMPS:
        out["status"], out["detail"] = "torn", "record(s) %s cut off in every one of %d dumps (a torn line in the " \
            "iPhone's file)" % (torn_left[:5], dumps)
    elif out["missing"]:
        out["status"], out["detail"] = "incomplete", "%d of %d records missing%s" % (
            len(out["missing"]), n, " (%d cut off)" % len(torn_left) if torn_left else "")
    elif digest_of([union[k] for k in range(n)]) != end["digest"]:
        out["status"], out["detail"] = "digest_mismatch", "the merged records do not give the dump's digest"
    elif not out["delivered_complete"]:
        out["status"], out["detail"] = "incomplete", "delivered lines missing from the last dump"
    elif begin["queued"] or begin["lost"]:
        out["status"], out["detail"] = "incomplete", "the last dump's begin line has queued=%d lost=%d: records " \
            "waited in memory or were lost (before the first unlock), so the file is not the whole history" % (
                begin["queued"], begin["lost"])
    else:
        out["status"], out["detail"] = "complete", "%d records from %d dump(s), digest ok" % (n, dumps)
    out["records"] = [union[k] for k in range(n) if k in union]
    return out


# ------------------------------------------------------------------------------------------------------------------
# Log lines

MONTHS = {m: i + 1 for i, m in enumerate(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov",
                                          "Dec"])}
IOS_LINE = re.compile(r"^(\w{3})\s+(\d{1,2}) (\d\d):(\d\d):(\d\d)(\.\d+)? \S*\[\d+\] <\w+>: (.*)$")
AND_LINE = re.compile(r"^(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)(\.\d+)? +\w/SCLinkTest\(\s*\d+\): (.*)$")
RING_LINE = re.compile(r"^\s*(\d+)\.(\d+)\s+\d+\s+\d+\s+[VDIWEF]\s+SCLinkTest\s*: (.*)$")
ACT_LINE = re.compile(r"^(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)(\.\d+)? (.*)$")
L_QUEUED = re.compile(r"^SYNTH queued seq=(\d+) t=(\d+) session_ms=(-?\d+)$")
L_ACKED = re.compile(r"^SYNTH acked seq=(\d+) after_ms=(\d+)$")
L_NOT_ACKED = re.compile(r"^SYNTH not acknowledged seq=(\d+): (no Pong|session ended)")
L_NOT_SENT = re.compile(r"^SYNTH not sent seq=(\d+): ")
L_RECV = re.compile(r"^LK1 SYNTH recv seq=(\d+) state=\w+ authenticated=\w+ app=[\w-]+ gw_session_ms=(\d+)$")
RING_SYNTH = (L_QUEUED, L_ACKED, L_NOT_ACKED, L_NOT_SENT)  # the SYNTH forms C5 reads


def ring_keep(line):
    """The part of one `logcat -v epoch` line that C5 reads, or None: a SCLinkTest line whose message is one of
    RING_SYNTH, cut after the matched part (a refusal's or an outcome's reason text is dropped). The read-back writes
    the gateway's ring copy through this (--ring-filter), so it holds no other G20 text."""
    m = RING_LINE.match(line)
    if not m:
        return None
    for form in RING_SYNTH:
        s = form.match(m.group(3))
        if s:
            return line[:m.start(3)] + s.group(0)
    return None


def full_ms(month, day, hh, mm, ss, frac, anchor_ms, tz):
    """Epoch ms of a line dated month/day (no year) in zone tz (None: the Mac's), the year taken from anchor_ms (None:
    now); None for a date that does not exist in that year."""
    anchor = dt.datetime.fromtimestamp((time.time() * 1000 if anchor_ms is None else anchor_ms) / 1000, tz)
    anchor_ms = anchor.timestamp() * 1000
    year = anchor.year
    us = min(999_999, int(round(float(frac or "0") * 1e6)))
    try:
        d = dt.datetime(year, month, day, hh, mm, ss, us, tzinfo=tz)
    except ValueError:
        return None
    ms = d.timestamp() * 1000
    if ms - anchor_ms > 183 * 86_400_000:
        ms = d.replace(year=year - 1).timestamp() * 1000
    elif anchor_ms - ms > 183 * 86_400_000:
        ms = d.replace(year=year + 1).timestamp() * 1000
    return ms


def read_lines(path):
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read().splitlines()


def live_lines(path, side, anchor_ms, tz):
    """[(epoch ms, message)] of a capture-lt1.sh log; None when absent."""
    raw = read_lines(path)
    if raw is None:
        return None
    out = []
    for line in raw:
        m = IOS_LINE.match(line) if side == "ios" else AND_LINE.match(line)
        if not m or (side == "ios" and m.group(1) not in MONTHS):
            continue
        month = MONTHS[m.group(1)] if side == "ios" else int(m.group(1))
        ms = full_ms(month, int(m.group(2)), int(m.group(3)), int(m.group(4)), int(m.group(5)), m.group(6), anchor_ms, tz)
        if ms is not None:
            out.append((ms, m.group(7)))
    return out


def match_key(seq, session_ms):
    """Events match on (seq, session_ms): adb seqs repeat in every bracket, so seq alone collides."""
    return (seq, session_ms)


# ------------------------------------------------------------------------------------------------------------------
# Clock brackets (design 6.2)


def bracket(events):
    """(t_S, lo, hi) of one bracket: the intersection of its acked events' theta = m - t intervals
    [m - t - a, m - t + 5], each widened by 20 ppm times its distance to the bracket's time; None without events."""
    if not events:
        return None
    ts = sum(e["t"] for e in events) / len(events)
    lo = hi = None
    for e in events:
        widen = PPM * abs(e["t"] - ts)
        l, h = e["m"] - e["t"] - e["a"] - widen, e["m"] - e["t"] + LOWER_SLACK_MS + widen
        if lo is None:
            lo, hi = l, h
        else:
            lo, hi = max(lo, l), min(hi, h)
    return ts, lo, hi


def theta_at(t, start, end):
    ts, los, his = start
    te, loe, hie = end
    f = (t - ts) / (te - ts) if te != ts else 0.0
    return los * (1 - f) + loe * f, his * (1 - f) + hie * f


def delay_interval(t, m, after_ms, start, end):
    """send-to-receipt [lo, hi]: m - t - theta(t), intersected with [-5, after_ms] when acked; None when empty."""
    th_lo, th_hi = theta_at(t, start, end)
    lo, hi = m - t - th_hi, m - t - th_lo
    if after_ms is not None:
        lo, hi = max(lo, -LOWER_SLACK_MS), min(hi, after_ms)
    return None if lo > hi else (lo, hi)


def r3(x):
    return None if x is None else round(x, 3)


# ------------------------------------------------------------------------------------------------------------------
# The report


def _find(recs, start, pred):
    for idx in range(start, len(recs)):
        if pred(recs[idx]):
            return idx
    return None


def _wall_steps(recs, mono):
    steps = []
    for a, b in zip(recs, recs[1:]):
        if b[mono] < a[mono]:
            continue  # a reboot, not a wall step
        d = (b["w"] - b[mono]) - (a["w"] - a[mono])
        if abs(d) > WALL_STEP_MS:
            steps.append({"at_w": b["w"], "step_ms": d})
    return steps


def _rebooted(recs, mono):
    return any(b[mono] < a[mono] or abs((b["w"] - b[mono]) - (a["w"] - a[mono])) > REBOOT_STEP_MS
               for a, b in zip(recs, recs[1:]))


class Blocked(Exception):
    """Nothing to judge: neither history of the run is in LOG_DIR (exit 3)."""


def report(log_dir, stamp, readback=None, tz=None):
    p = lambda name: os.path.join(log_dir, name)  # noqa: E731
    checks, missing = {}, []

    def check(cid, ok, detail):
        checks[cid] = {"id": cid, "ok": bool(ok), "detail": detail}

    inputs = {}
    for name in sorted(os.listdir(log_dir)):
        if (stamp in name or (readback and readback in name)) and not name.startswith("lk1-battery-report-"):
            with open(p(name), "rb") as f:
                inputs[name] = hashlib.sha256(f.read()).hexdigest()

    # --- histories --------------------------------------------------------------------------------------------------
    r1, r1_lines, r1_errs = load_history(p("battery-gw-%s-R1.jsonl" % stamp), "gw")
    r2, r2_lines, r2_errs = load_history(p("battery-gw-%s-R2.jsonl" % stamp), "gw")
    gw = r2 if r2 is not None else (r1 or [])
    gw_lines = r2_lines if r2 is not None else r1_lines
    gw_errs = r2_errs if r2 is not None else r1_errs
    if r1 is None:
        missing.append("battery-gw-%s-R1.jsonl" % stamp)
    if r2 is None:
        missing.append("battery-gw-%s-R2.jsonl" % stamp)

    merged = None
    if readback:
        dump_lines = live_lines(p("lt1-ios-%s.log" % readback), "ios", None, tz)
        if dump_lines is not None:
            merged = merge_dumps([msg for _, msg in dump_lines])
    ios_path = p("battery-ios-%s.jsonl" % stamp)
    ios, ios_lines, ios_errs = load_history(ios_path, "ios")
    delivered_path = p("battery-ios-delivered-%s.json" % stamp)
    dinfo, dinfo_err = None, None
    if os.path.exists(delivered_path):
        dinfo = read_delivered(delivered_path)
        if dinfo is None:
            dinfo_err = "%s is not the merge's form" % os.path.basename(delivered_path)
    if merged is not None and merged["status"] in ("complete", "incomplete", "torn") and merged["records"]:
        ios_lines = merged["records"]
        ios, ios_errs = [], []
        for n, line in enumerate(ios_lines):
            rec = parse_record(line)
            e = validate(rec, "ios")
            ios_errs += ["iPhone dump record %d: %s" % (n, x) for x in e]
            if not e:
                ios.append(rec)  # a record that does not validate fails C1 and is left out of the analysis
        dinfo = {"n": merged["n"], "digest": merged["digest"], "delivered": merged["delivered"],
                 "old_form": merged["old_form"], "delivered_complete": merged["delivered_complete"],
                 "queued": merged["queued"], "lost": merged["lost"]}
    if r1 is None and r2 is None and not ios_lines:
        raise Blocked("no history of %s in %s (battery-gw-%s-R1.jsonl, -R2.jsonl, battery-ios-%s.jsonl, or a dump in "
                      "lt1-ios-S2.log)" % (stamp, log_dir, stamp, stamp))
    if ios is None:
        missing.append("battery-ios-%s.jsonl" % stamp)
        ios = []
    delivered = (dinfo or {}).get("delivered", [])

    # C1 -------------------------------------------------------------------------------------------------------------
    fx = fixture_errors()
    c1 = gw_errs + ios_errs + fx
    check("C1", not c1 and gw and ios, "; ".join(c1[:6]) if c1 else
          ("%d gateway and %d iPhone records validate; the shared fixtures validate" % (len(gw), len(ios))
           if gw and ios else "a history is missing"))

    # C2 -------------------------------------------------------------------------------------------------------------
    if merged is not None:
        c2_ok = merged["status"] == "complete"
        c2_detail = merged["detail"]
    elif dinfo is not None and ios_lines:
        held = dinfo["queued"] != 0 or dinfo["lost"] != 0
        c2_ok = (len(ios_lines) == dinfo["n"] and digest_of(ios_lines) == dinfo["digest"]
                 and dinfo["delivered_complete"] and not held)
        c2_detail = "merged file: %d records, digest %s" % (len(ios_lines), "ok" if c2_ok else "or count differs") + (
            "; the dump's begin line had queued=%s lost=%s (records waited in memory or were lost)"
            % (dinfo["queued"], dinfo["lost"]) if held else "")
    else:
        c2_ok, c2_detail = False, dinfo_err or "no iPhone dump read back"
    check("C2", c2_ok, c2_detail)

    # Gateway structure ---------------------------------------------------------------------------------------------
    arms = [r for r in gw if r["k"] == "arm" and r.get("refused") is None]
    arm = arms[0] if len(arms) == 1 else None
    fires = [r for r in gw if r["k"] == "fire"]
    sends = [r for r in gw if r["k"] == "send"]
    acks = [r for r in gw if r["k"] == "ack"]
    gw_idx = {id(r): n for n, r in enumerate(gw)}
    # The gateway's first cap record: after it the history no longer holds every record (soft: link, power, app and pd
    # records stop; hard: all stop), so the events after it are reported as "history capped", never judged.
    cap_rec = next((r for r in gw if r["k"] == "cap"), None)
    prefix = None
    c3 = []
    if r1 is not None and r2 is not None:
        with open(p("battery-gw-%s-R1.jsonl" % stamp), "rb") as f1, open(p("battery-gw-%s-R2.jsonl" % stamp), "rb") as f2:
            b1, b2 = f1.read(), f2.read()
        prefix = b2.startswith(b1)
        if not prefix:
            c3.append("R1 is not a prefix of R2")
        sha_raw = read_lines(p("battery-gw-sha256-%s.txt" % stamp))
        phone_sha = sha_raw[0].split()[0].lower() if sha_raw and sha_raw[0].split() else None
        if phone_sha is None:
            c3.append("no phone sha256")
            missing.append("battery-gw-sha256-%s.txt" % stamp)
        elif phone_sha != hashlib.sha256(b2).hexdigest():
            c3.append("R2's sha256 differs from the phone's")
    else:
        c3.append("R1 or R2 missing")
    if arm is None:
        c3.append(NO_ARM_NOTE if not arms else "%d armed series in one history" % len(arms))
    if cap_rec is not None:
        c3.append("the gateway history was capped (%s cap at i=%d): the events after it are not judged"
                  % (cap_rec["level"], cap_rec["i"]))
    seqs = [f["seq"] for f in fires]
    if seqs != sorted(seqs) or len(set(seqs)) != len(seqs) or [f["t"] for f in fires] != sorted(f["t"] for f in fires):
        c3.append("fires out of order")
    for n, f in enumerate(fires):
        nxt = gw_idx[id(fires[n + 1])] if n + 1 < len(fires) else len(gw)
        if _find(gw[:nxt], gw_idx[id(f)], lambda r, s=f["seq"]: r["k"] == "send" and r.get("seq") == s) is None:
            c3.append("fire %d has no send before the next fire" % f["seq"])
    outcome_missing = []
    for s in sends:
        if s["res"] != "queued":
            continue
        mine = [a for a in acks if a["seq"] == s["seq"] and gw_idx[id(a)] > gw_idx[id(s)]]
        nxt_send = _find(gw, gw_idx[id(s)] + 1, lambda r, q=s["seq"]: r["k"] == "send" and r.get("seq") == q)
        if nxt_send is not None:
            mine = [a for a in mine if gw_idx[id(a)] < nxt_send]
        if not mine:
            outcome_missing.append(s["seq"])
        elif len(mine) > 1:
            c3.append("seq %d has %d outcomes" % (s["seq"], len(mine)))
    check("C3", not c3, "; ".join(c3) if c3 else "R1 is a prefix of R2, sha256 matches, one arm, fires in order%s"
          % ("; outcome_missing %s" % outcome_missing if outcome_missing else ""))

    # Live captures and brackets ------------------------------------------------------------------------------------
    anchor = (gw[0]["w"] if gw else (ios[0]["w"] if ios else 0))
    live = {"gw": [], "ios": []}
    have_live = False
    for st in [stamp] + ([readback] if readback else []):
        for side, name in (("gw", "lt1-android-%s.log"), ("ios", "lt1-ios-%s.log")):
            got = live_lines(p(name % st), side, anchor, tz)
            if got is not None:
                have_live = True
                live[side] += got
    gw_cand = {}
    for s in sends:
        if s["res"] == "queued" and s["seq"] < 1000 and "gw_t" in s:
            a = next((x for x in acks if x["seq"] == s["seq"] and gw_idx[id(x)] > gw_idx[id(s)]), None)
            gw_cand[match_key(s["seq"], s["session_ms"])] = {
                "t": s["gw_t"], "gw_w": s["w"], "a": a["after_ms"] if a and a["res"] == "acked" else None}
    last_q = {}
    for ms, msg in live["gw"]:
        m = L_QUEUED.match(msg)
        if m:
            key = match_key(int(m.group(1)), int(m.group(3)))
            last_q[int(m.group(1))] = key
            if int(m.group(1)) < 1000:
                gw_cand.setdefault(key, {"t": int(m.group(2)), "gw_w": ms, "a": None})
            continue
        m = L_ACKED.match(msg)
        if m and int(m.group(1)) in last_q and last_q[int(m.group(1))] in gw_cand:
            c = gw_cand[last_q[int(m.group(1))]]
            if c["a"] is None:
                c["a"] = int(m.group(2))
    recv_by_key = {}
    for r in ios:
        if r["k"] == "recv":
            recv_by_key.setdefault(match_key(r["seq"], r["gw_session_ms"]), []).append(r)
    bevents = []
    for key, c in gw_cand.items():
        rs = recv_by_key.get(key)
        if c["a"] is not None and rs and rs[0]["place"] == "front":
            bevents.append({"t": c["t"], "m": rs[0]["m"], "a": c["a"], "gw_w": c["gw_w"], "ios_w": rs[0]["w"],
                            "seq": key[0]})
    bevents.sort(key=lambda e: e["t"])
    groups = []
    for e in bevents:
        if groups and e["t"] - groups[-1][-1]["t"] <= BRACKET_SPLIT_MS:
            groups[-1].append(e)
        else:
            groups.append([e])
    arm_t = arm["t"] if arm else None
    last_fire_t = fires[-1]["t"] if fires else arm_t
    if arm_t is not None:
        before = [g for g in groups if g[-1]["t"] < arm_t]
        after = [g for g in groups if g[0]["t"] > last_fire_t]
    else:
        before, after = groups[:1], groups[1:][-1:]
    g_s = before[-1] if before else []
    g_e = after[0] if after else []

    gw_reboot = _rebooted(gw, "t") or any(r["k"] == "end" and r["why"] == "gateway_restarted" for r in gw)
    ios_reboot = _rebooted(ios, "m")
    basis = "wall" if (gw_reboot or ios_reboot) else "mono"
    to_wall = lambda g: [{"t": e["gw_w"], "m": e["ios_w"], "a": e["a"]} for e in g]  # noqa: E731
    mono_s, mono_e = bracket(g_s), bracket(g_e)
    wall_s, wall_e = bracket(to_wall(g_s)), bracket(to_wall(g_e))
    use_s, use_e = (wall_s, wall_e) if basis == "wall" else (mono_s, mono_e)
    c6 = []
    for name, g, b in (("start", g_s, use_s), ("end", g_e, use_e)):
        if len(g) < 3:
            c6.append("%s bracket has %d acked front events (3 needed)" % (name, len(g)))
        elif b[1] > b[2]:
            c6.append("%s bracket's theta is empty" % name)
    brackets_ok = not c6
    check("C6", brackets_ok, "; ".join(c6) if c6 else "%d and %d acked front events, theta non-empty (%s clocks)"
          % (len(g_s), len(g_e), basis))

    def bjson(g, mono, wall):
        if not g:
            return None
        return {"events": [e["seq"] for e in g], "theta_mono_ms": [r3(mono[1]), r3(mono[2])],
                "theta_wall_ms": [r3(wall[1]), r3(wall[2])], "at_gw_t": r3(mono[0]),
                "at": dt.datetime.fromtimestamp(sum(e["gw_w"] for e in g) / len(g) / 1000, tz).isoformat(
                    timespec="milliseconds")}

    drift = None
    if brackets_ok and use_e[0] != use_s[0]:
        span = use_e[0] - use_s[0]
        drift = [r3((use_e[1] - use_s[2]) / span * 1e6), r3((use_e[2] - use_s[1]) / span * 1e6)]
    clock_brackets = {
        "start": bjson(g_s, mono_s, wall_s), "end": bjson(g_e, mono_e, wall_e), "drift_ppm": drift,
        "wall_steps": {"gateway": _wall_steps(gw, "t"), "iphone": _wall_steps(ios, "m")},
        "basis": ("gateway elapsedRealtime vs iPhone CLOCK_MONOTONIC, start/end brackets, linear drift assumed"
                  if basis == "mono" else
                  "wall clocks of both phones, start/end brackets, linear drift assumed: the %s rebooted between the "
                  "brackets" % " and the ".join(x for x, y in (("gateway", gw_reboot), ("iPhone", ios_reboot)) if y)),
    }

    def gw_to_ios_mono(t):
        th = theta_at(t, mono_s, mono_e)
        return t + (th[0] + th[1]) / 2

    def ios_to_gw_t(m):
        t = m - (mono_s[1] + mono_s[2]) / 2
        th = theta_at(t, mono_s, mono_e)
        return m - (th[0] + th[1]) / 2

    # C4 --------------------------------------------------------------------------------------------------------------
    c4 = []
    send_by_key = {match_key(s["seq"], s["session_ms"]): s for s in sends if s["res"] == "queued" and "session_ms" in s}
    gw_first_w = gw[0]["w"] if gw else None
    checked = 0
    for ms, msg in live["gw"]:
        m = L_QUEUED.match(msg)
        if not m:
            continue
        key = match_key(int(m.group(1)), int(m.group(3)))
        s = send_by_key.get(key)
        if s is not None:
            checked += 1
            if s["gw_t"] != int(m.group(2)):
                c4.append("seq %s: history gw_t differs from the line's t=" % key[0])
        elif gw_first_w is not None and ms > gw_first_w + 1000 and ms < gw[-1]["w"]:
            c4.append("seq %s: a queued line within the gateway history has no send record" % key[0])
    ios_first_w = ios[0]["w"] if ios else None
    for ms, msg in live["ios"]:
        m = L_RECV.match(msg)
        if not m:
            continue
        rs = recv_by_key.get(match_key(int(m.group(1)), int(m.group(2))))
        if rs:
            checked += 1
            if min(abs(r["w"] - ms) for r in rs) > LOWER_SLACK_MS:
                c4.append("seq %s: recv record more than 5 ms from its relay line" % m.group(1))
        elif ios_first_w is not None and ios_first_w + 1000 < ms < ios[-1]["w"]:
            c4.append("seq %s: a recv line within the iPhone history has no record" % m.group(1))
    if not have_live:
        c4.append("no live capture (lt1-*.log)")
    check("C4", not c4, "; ".join(c4[:5]) if c4 else "%d live lines agree with the histories" % checked)

    # C5 --------------------------------------------------------------------------------------------------------------
    ring = read_lines(p("battery-gw-ring-%s.log" % stamp))
    c5 = []
    if ring is None:
        c5.append("no logcat ring copy")
        missing.append("battery-gw-ring-%s.log" % stamp)
    else:
        have = set()
        for r in gw:
            if r["k"] == "send" and r["res"] == "queued":
                have.add(("queued", r["seq"], r["gw_t"]))
            elif r["k"] == "send" and "seq" in r:
                have.add(("refused", r["seq"], None))
            elif r["k"] == "ack":
                have.add((r["res"] if r["res"] == "acked" else "not_acked", r["seq"], None))
        first_w = gw[0]["w"] if gw else 0
        hard_w = cap_rec["w"] if cap_rec is not None and cap_rec["level"] == "hard" else None
        for line in ring:
            m = RING_LINE.match(line)
            line_ms = int(m.group(1)) * 1000 + int(m.group(2)[:3].ljust(3, "0")) if m else None
            if not m or line_ms < first_w:
                continue  # before this history file (an older file's lines, e.g. the start bracket before the arm)
            if hard_w is not None and line_ms > hard_w:
                continue  # after the hard cap nothing is written (C3 says the history was capped)
            msg = m.group(3)
            q, a, na, ns = L_QUEUED.match(msg), L_ACKED.match(msg), L_NOT_ACKED.match(msg), L_NOT_SENT.match(msg)
            want = (("queued", int(q.group(1)), int(q.group(2))) if q else ("acked", int(a.group(1)), None) if a else
                    ("not_acked", int(na.group(1)), None) if na else ("refused", int(ns.group(1)), None) if ns else None)
            if want and want not in have:
                c5.append("%s seq %d in the ring, not in the history" % (want[0], want[1]))
    check("C5", not c5, "; ".join(c5[:5]) if c5 else "every SYNTH line in the logcat ring is in the history")

    # Window ----------------------------------------------------------------------------------------------------------
    window = None
    if arm is not None:
        plan_end = arm["t"] + 1000 * (arm["settle_s"] + sum(arm["gaps_s"]))
        if fires:
            plan_end = max(plan_end, fires[-1]["t"])
        ends = [(plan_end + WINDOW_TAIL_MS, "plan end + 15 min")]
        unplug = next((r for r in gw if r["k"] == "power" and r["ev"] == "plug_off" and r["t"] > arm["t"]), None)
        after_unplug = unplug["t"] if unplug else arm["t"]
        wake = next((r for r in gw if r["k"] == "power" and r["ev"] in ("plug_on", "screen_on")
                     and r["t"] > after_unplug), None)
        if wake:
            ends.append((wake["t"], "gateway %s" % wake["ev"]))
        if brackets_ok and basis == "mono":
            front = next((r for r in ios if r["k"] == "app" and r["place"] == "front"
                          and ios_to_gw_t(r["m"]) > arm["t"]), None)
            if front:
                ends.append((ios_to_gw_t(front["m"]), "iPhone app front"))
        if g_e:
            ends.append((g_e[0]["t"], "end bracket"))
        end_t, why = min(ends)
        window = {"start_gw_t": arm["t"], "end_gw_t": r3(end_t), "end_reason": why, "start_w": arm["w"]}

    # Events ----------------------------------------------------------------------------------------------------------
    in_window = (lambda t: window is not None and window["start_gw_t"] <= t <= window["end_gw_t"])
    ios_idx = {id(r): n for n, r in enumerate(ios)}
    gw_links = [r for r in gw if r["k"] == "link"]
    hard_cap = any(r["k"] == "cap" and r["level"] == "hard" for r in ios)
    ios_complete = c2_ok and not any(r["k"] == "gap" for r in ios) and not hard_cap
    events, flags_all = [], []
    occurrences = {}
    prev_fire, recovered_after, loss_seen = None, None, False
    planned = []
    if arm is not None:
        series = arm["series"]
        count = 1 + len(arm["gaps_s"])
        planned = [1000 * series + k for k in range(1, count + 1)]
    fire_by_seq = {f["seq"]: f for f in fires}
    end_rec = next((r for r in gw if r["k"] == "end"), None)
    fires_missing = []
    for k, seq in enumerate(planned, 1):
        f = fire_by_seq.get(seq)
        gap = arm["settle_s"] if k == 1 else arm["gaps_s"][k - 2]
        cls = "settle" if k == 1 else GAP_CLASSES.get(gap, "%ds" % gap)
        occurrences[cls] = occurrences.get(cls, 0) + 1
        ev = {"seq": seq, "gap_class": cls, "occurrence": occurrences[cls], "flags": []}
        if f is None and cap_rec is not None and cap_rec["level"] == "hard" and not any(x["seq"] > seq for x in fires):
            ev["verdict"] = CAPPED % "hard"  # no fire after the hard cap could be written
            ev["history_capped"] = {"level": "hard", "cap_t": cap_rec["t"]}
            events.append(ev)
            continue
        if f is None:
            why = ("restart" if end_rec and end_rec["why"] == "gateway_restarted" else
                   "stopped" if end_rec and end_rec["why"] in ("stopped", "superseded") else
                   "exact_not_allowed" if end_rec and end_rec["why"] == "exact_not_allowed" else "unknown")
            fires_missing.append({"seq": seq, "why": why})
            ev["verdict"] = "alarm did not fire (%s)" % why
            events.append(ev)
            continue
        if not in_window(f["t"]):
            continue
        if cap_rec is not None and gw_idx[id(f)] > gw_idx[id(cap_rec)]:
            ev["verdict"] = CAPPED % cap_rec["level"]
            ev["history_capped"] = {"level": cap_rec["level"], "cap_t": cap_rec["t"], "fire_t": f["t"]}
            events.append(ev)
            continue
        fi = gw_idx[id(f)]
        ev.update(planned_t=f["planned_t"], fired_t=f["t"], late_ms=f["late_ms"])
        if prev_fire is not None:
            ev["silence_gw_s"] = r3((f["t"] - prev_fire["t"]) / 1000)
            dt_ = f["t"] - prev_fire["t"]
            ev["gw_slept_share"] = r3(((f["t"] - f["up"]) - (prev_fire["t"] - prev_fire["up"])) / dt_) if dt_ else None
        last_link = next((r for r in reversed(gw[:fi]) if r["k"] == "link"), None)
        ev["silence_gw_link_s"] = r3((f["t"] - last_link["t"]) / 1000) if last_link else None
        si = _find(gw, fi, lambda r: r["k"] == "send" and r.get("seq") == seq)
        send = gw[si] if si is not None else None
        pw = next((r for r in gw if r["k"] == "pw" and r["seq"] == seq), None)
        ack = None
        if send is not None and send["res"] == "queued":
            ai = _find(gw, si, lambda r: r["k"] == "ack" and r["seq"] == seq)
            ack = gw[ai] if ai is not None else None
        before_send = gw[:si if si is not None else fi]
        state = next((r["state"] for r in reversed(before_send) if r["k"] == "link" and r["ev"] == "state"), None)
        ready = next((r for r in reversed(before_send) if r["k"] == "link" and r["ev"] == "ready"), None)
        for r in gw[gw_idx[id(prev_fire)] if prev_fire else 0:si if si is not None else fi]:
            if r["k"] == "link" and (r["ev"] in ("quality_dropped", "central_off", "adapter_off") or
                                     (r["ev"] == "transition" and r["to"] in ("RECONNECTING", "DISCONNECTED"))):
                loss_seen, recovered_after = True, None
            elif r["k"] == "link" and r["ev"] == "ready" and r["auth"] == "authenticated" and loss_seen:
                recovered_after = r
        ev["gateway"] = {"pw": pw, "link_state": state, "ready_n": ready["n"] if ready else None,
                         "auth": ready["auth"] if ready else None}
        ev["send"], ev["ack"] = send, ack
        recvs = recv_by_key.get(match_key(seq, send.get("session_ms"))) if send else None
        recv = recvs[0] if recvs else None
        post = nset = dlv = None
        if recv is not None:
            ri = ios_idx[id(recv)]
            pi = _find(ios, ri, lambda r: r["k"] == "post" and r["seq"] == seq)
            post = ios[pi] if pi is not None else None
            nset = next((r for r in ios[ri:] if r["k"] == "nset" and r["seq"] == seq), None)
            dlv = next((d for d in delivered if match_key(d["seq"], d["gw_session_ms"])
                        == match_key(seq, send.get("session_ms"))), None)
            prev_ios = ios[ri - 1] if ri > 0 else None
            if prev_ios is not None and recv["m"] >= prev_ios["m"]:
                dm = recv["m"] - prev_ios["m"]
                ev_ios_silence = r3(dm / 1000)
                ev_slept = r3(((recv["m"] - recv["u"]) - (prev_ios["m"] - prev_ios["u"])) / dm) if dm else None
            else:
                ev_ios_silence = ev_slept = None
            prev_recv_i = ios_idx[id(events[-1]["_recv"])] if events and events[-1].get("_recv") is not None else 0
            if any(r["k"] == "proc" and r["place"] == "background" for r in ios[prev_recv_i:ri]):
                ev["flags"].append("after_ios_relaunch")
        else:
            ev_ios_silence = ev_slept = None
        ev["iphone"] = {"recv": recv, "post": post, "settings": nset,
                        "delivered": {"date_ms": dlv["date_ms"]} if dlv else None,
                        "silence_ios_s": ev_ios_silence, "slept_share": ev_slept}
        ev["_recv"] = recv
        # delays
        delays = {}
        if ack is not None and ack.get("after_ms") is not None:
            delays["gw_ack_ms"] = {"value": ack["after_ms"], "clocks": "gateway elapsedRealtime"}
        if send is not None and send["res"] == "queued":
            delays["fire_to_send_ms"] = {"value": send["gw_t"] - f["t"], "clocks": "gateway elapsedRealtime"}
            if ack is not None:
                susp = (ack["t"] - ack["up"]) - (send["t"] - send["up"])
                delays["gw_suspended_in_exchange_ms"] = {"value": susp, "clocks": "gateway elapsedRealtime - uptimeMillis"}
                if susp > SLEEP_IN_EXCHANGE_MS:
                    ev["flags"].append("exchange_spanned_gateway_sleep")
        a_ms = ack["after_ms"] if ack is not None and ack["res"] == "acked" else None
        c7_bad = False
        if recv is not None and send is not None and brackets_ok:
            if basis == "mono":
                iv = delay_interval(send["gw_t"], recv["m"], a_ms, use_s, use_e)
                own_t, own_m = send["gw_t"], recv["m"]
            else:
                iv = delay_interval(send["w"], recv["w"], a_ms, use_s, use_e)
                own_t, own_m = send["w"], recv["w"]
            if iv is None:
                c7_bad = a_ms is not None
                delays["send_to_recv_ms"] = {"interval": None, "mid": None,
                                             "reason": "the two-clock interval misses [0, after_ms]"}
            else:
                delays["send_to_recv_ms"] = {
                    "interval": [r3(iv[0]), r3(iv[1])], "mid": r3((iv[0] + iv[1]) / 2),
                    "clocks": "gateway elapsedRealtime -> iPhone CLOCK_MONOTONIC via the brackets (%s, %s), linear drift"
                    % (clock_brackets["start"]["at"], clock_brackets["end"]["at"]) if basis == "mono" else
                    "gateway wall -> iPhone wall via the brackets, linear drift"}
            if a_ms is not None:
                band = theta_at(own_t, use_s, use_e)
                own = (own_m - own_t - a_ms, own_m - own_t + LOWER_SLACK_MS)
                if own[0] > band[1] or own[1] < band[0]:
                    ev["flags"].append("drift_not_linear")
        elif recv is not None and a_ms is not None:
            c7_bad = True
        if recv is not None and post is not None:
            delays["recv_to_post_ms"] = {"value": post["m"] - recv["m"], "clocks": "iPhone CLOCK_MONOTONIC"}
        if recv is not None and dlv is not None:
            rd = dlv["date_ms"] - recv["w"]
            delays["recv_to_delivered_ms"] = {"value": rd, "clocks": "iPhone wall (UNNotification.date)"}
            s2r = delays.get("send_to_recv_ms", {}).get("interval")
            if s2r:
                delays["send_to_delivered_ms"] = {"interval": [r3(s2r[0] + rd), r3(s2r[1] + rd)],
                                                  "clocks": "send_to_recv_ms + recv_to_delivered_ms"}
        ev["delays"] = delays
        ev["_c7_bad"] = c7_bad
        # flags
        if f["late_ms"] > LATE_FIRE_MS:
            ev["flags"].append("late_fire")
        if send is not None and send["res"] == "queued" and (ack is None or (ack.get("after_ms") or 0) > LATE_OUTCOME_MS):
            ev["flags"].append("late_outcome")
        if any(f["t"] <= r["t"] <= f["t"] + COINCIDE_MS for r in gw_links):
            ev["flags"].append("coincides_with_fire")
        if recvs and len(recvs) > 1:
            ev["flags"].append("duplicate")
        if recovered_after is not None:
            ev["flags"].append("first_after_recovery")
            recovered_after = None
            loss_seen = False
        ev["verdict"] = verdict(send, ack, recv, post, state, ios_complete)
        events.append(ev)
        prev_fire = f

    # C7 --------------------------------------------------------------------------------------------------------------
    bad7 = [e["seq"] for e in events if e.get("_c7_bad")]
    acked_in_window = [e for e in events if e.get("ack") and e["ack"]["res"] == "acked"]
    if not brackets_ok and acked_in_window:
        check("C7", False, "no clock brackets: no two-clock interval for %d acked events" % len(acked_in_window))
    else:
        check("C7", not bad7, "events %s: the two-clock interval misses [0, after_ms]" % bad7 if bad7 else
              "every acked event in the window has a two-clock interval within [0, after_ms]")

    # C9, C10 ---------------------------------------------------------------------------------------------------------
    battery_reasons, debugger_reasons = [], []
    if arm is None:
        battery_reasons.append(NO_ARM_NOTE)
        debugger_reasons.append(NO_ARM_NOTE)
    for e in events:
        if "fired_t" not in e:
            continue
        pw = e["gateway"]["pw"]
        if pw is None:
            battery_reasons.append("seq %d: no gateway power record" % e["seq"])
            debugger_reasons.append("seq %d: no gateway power record" % e["seq"])
        else:
            if pw["plug"] != "none":
                battery_reasons.append("seq %d: gateway plug=%s" % (e["seq"], pw["plug"]))
            if pw["dbg"]:
                debugger_reasons.append("seq %d: gateway debugger connected" % e["seq"])
        recv = e["iphone"]["recv"]
        if recv is not None:
            if recv["bat"] != "unplugged":
                battery_reasons.append("seq %d: iPhone battery %s" % (e["seq"], recv["bat"]))
            if recv["dbg"]:
                debugger_reasons.append("seq %d: iPhone debugger attached" % e["seq"])
    if window is not None and brackets_ok and basis == "mono":
        for r in ios:
            if r["k"] == "proc" and r["dbg"] and in_window(ios_to_gw_t(r["m"])):
                debugger_reasons.append("iPhone process started with a debugger attached")
    check("C9", not battery_reasons, "; ".join(battery_reasons[:5]) if battery_reasons else
          "every event in the window: gateway plug=none, iPhone unplugged")
    check("C10", not debugger_reasons, "; ".join(debugger_reasons[:5]) if debugger_reasons else
          "no debugger at any fire, iPhone process or receipt in the window")

    # C11 -------------------------------------------------------------------------------------------------------------
    c11 = []
    gw_keys = {match_key(s["seq"], s["session_ms"]) for s in sends if s["res"] == "queued" and "session_ms" in s}
    for e in events:
        if e.get("ack") and e["ack"]["res"] == "acked" and e["iphone"]["recv"] is None and ios_complete:
            c11.append("seq %d acked without a recv (I1)" % e["seq"])
        if "duplicate" in e["flags"]:
            c11.append("seq %d received twice" % e["seq"])
    for key, rs in recv_by_key.items():
        # A receipt after the gateway history began needs its send there or in a live capture.
        if key not in gw_keys and key not in gw_cand and (not gw or rs[0]["w"] >= gw[0]["w"]):
            c11.append("recv seq %d without a gateway send" % key[0])
    queued_series = [s["seq"] for s in sends if s["res"] == "queued" and s.get("seq", 0) >= 1000]
    if len(queued_series) != len(set(queued_series)):
        c11.append("a series seq queued twice")
    check("C11", not c11, "; ".join(c11[:5]) if c11 else "no acked event without a recv, no orphan or duplicate recv")

    # Sections --------------------------------------------------------------------------------------------------------
    win = [r for r in gw if in_window(r["t"])]
    deep, light = [], []
    for name, on, off in (("deep", "deep_on", "deep_off"), ("light", "light_on", "light_off")):
        start = None
        for r in win:
            if r["k"] == "power" and r["ev"] == on:
                start = r["t"]
            elif r["k"] == "power" and r["ev"] == off and start is not None:
                (deep if name == "deep" else light).append([start, r["t"]])
                start = None
        if start is not None:
            (deep if name == "deep" else light).append([start, None])
    observed = bool(deep) or any(r["k"] == "pw" and r["deep"] for r in win)
    susp = (win[-1]["t"] - win[-1]["up"]) - (win[0]["t"] - win[0]["up"]) if len(win) > 1 else 0
    gateway = {
        "processes": [{"why": r["why"], "t": r["t"]} for r in gw if r["k"] == "proc"],
        "doze": {"observed": observed, "deep": deep, "light": light},
        "suspended_s": r3(susp / 1000), "awake_s": r3(((win[-1]["up"] - win[0]["up"]) / 1000) if len(win) > 1 else 0),
        "screen_on": sum(1 for r in win if r["k"] == "power" and r["ev"] == "screen_on"),
        "plug_in_window": any(r["k"] == "power" and r["ev"] == "plug_on" for r in win),
        "buckets": sorted({r["bucket"] for r in win if r["k"] == "pw"}),
        "late_timers": sum(1 for r in win if r["k"] == "link" and r["ev"] in ("timer_late", "limit_late", "probe_late")),
        "link": [{"t": r["t"], **{k: v for k, v in r.items() if k not in ("v", "i", "k", "t", "up", "w")}}
                 for r in win if r["k"] == "link"],
        "fires_missing": fires_missing,
        "outcome_missing": outcome_missing,
    }
    ios_win = [r for r in ios if window is not None and brackets_ok and basis == "mono" and in_window(ios_to_gw_t(r["m"]))]
    iphone = {
        "processes": [{"place": r["place"], "pd": r["pd"], "m": r["m"]} for r in ios if r["k"] == "proc"],
        "relaunches_in_background": sum(1 for r in ios_win if r["k"] == "proc" and r["place"] == "background"),
        "front_in_window": sum(1 for r in ios_win if r["k"] == "app" and r["place"] == "front"),
        "pd": [{"m": r["m"], "available": r["available"]} for r in ios_win if r["k"] == "pd"],
        "low_power": any(r["k"] == "recv" and r["lpm"] for r in ios_win),
        "slept_s": r3((((ios_win[-1]["m"] - ios_win[-1]["u"]) - (ios_win[0]["m"] - ios_win[0]["u"])) / 1000)
                      if len(ios_win) > 1 else 0),
        "link": [{"m": r["m"], **{k: v for k, v in r.items() if k not in ("v", "i", "k", "m", "u", "w")}}
                 for r in ios_win if r["k"] == "link"],
        "gaps": [r["lost"] for r in ios if r["k"] == "gap"],
        "rebooted": ios_reboot,
    }
    for e in events:
        e.pop("_recv", None)
        e.pop("_c7_bad", None)

    fired = [e for e in events if "fired_t" in e]
    per_state = []
    for e in fired:
        row = {"row": "recovery" if "first_after_recovery" in e["flags"] else "gap",
               "state": "both on battery, iPhone locked, gateway screen off, stationary",
               "gap_class": e["gap_class"], "occurrence": e["occurrence"],
               "sub_conditions": {"gateway_deep_doze": bool(e["gateway"]["pw"] and e["gateway"]["pw"]["deep"]),
                                  "iphone_relaunched": "after_ios_relaunch" in e["flags"],
                                  "iphone_protected_data": e["iphone"]["recv"]["pd"] if e["iphone"]["recv"] else None},
               "ble_state": {"at_send": e["gateway"]["link_state"],
                             "at_receipt": e["iphone"]["recv"]["state"] if e["iphone"]["recv"] else None},
               "authentication": {"at_send": e["gateway"]["auth"],
                                  "at_receipt": e["iphone"]["recv"]["auth"] if e["iphone"]["recv"] else None,
                                  "new_session_since_previous": "first_after_recovery" in e["flags"]},
               "data_arrival": e["verdict"],
               "notification": {"posted": bool(e["iphone"]["post"] and e["iphone"]["post"]["ok"]),
                                "delivered_date_ms": (e["iphone"]["delivered"] or {}).get("date_ms")},
               "delay": {k: e["delays"].get(k) for k in ("send_to_recv_ms", "send_to_delivered_ms", "gw_ack_ms")},
               "silence": {"silence_gw_s": e.get("silence_gw_s"), "late_ms": e.get("late_ms"),
                           "gw_slept_share": e.get("gw_slept_share"), "ios_slept_share": e["iphone"]["slept_share"]}}
        per_state.append(row)

    not_exercised = []
    if not observed:
        not_exercised.append("gateway deep Doze not observed")
    if not any((e.get("gw_slept_share") or 0) > 0 for e in fired):
        not_exercised.append("gateway CPU never suspended between events")
    if not any(e["iphone"]["recv"] and not e["iphone"]["recv"]["pd"] for e in fired):
        not_exercised.append("iPhone never had protected data unavailable at a receipt")
    if not any("first_after_recovery" in e["flags"] for e in fired):
        not_exercised.append("no link loss, so no event after recovery")
    if not any(e["occurrence"] > 1 for e in fired):
        not_exercised.append("only one occurrence per gap class")

    act = read_lines(p("lk1-bat-%s.log" % stamp)) or []
    owner = {"seen_before_replug": None, "touched": None, "bracket_answers": []}
    unplugged = replugged = None
    for line in act:
        m = ACT_LINE.match(line)
        if not m:
            continue
        text = m.group(8)
        when = "%s-%s-%s %s:%s:%s" % m.groups()[:6]
        if text == "unplugged":
            unplugged = when
        elif text == "replugged":
            replugged = when
        elif text.startswith("owner seen_before_replug: "):
            owner["seen_before_replug"] = text.split(": ", 1)[1]
        elif text.startswith("owner touched: "):
            owner["touched"] = text.split(": ", 1)[1]
        elif text.startswith("owner bracket: "):
            owner["bracket_answers"].append(text.split(": ", 1)[1])

    run = {"plan": ("settle=%d;gaps=%s" % (arm["settle_s"], ",".join(str(g) for g in arm["gaps_s"]))) if arm else None,
           "armed": {"gw_w": arm["w"], "gw_t": arm["t"]} if arm else None,
           "unplugged_mac": unplugged, "replugged_mac": replugged, "window": window,
           "battery_run": not battery_reasons and arm is not None, "battery_reasons": battery_reasons,
           "no_debugger": not debugger_reasons and arm is not None, "debugger_reasons": debugger_reasons}
    out = {"report": REPORT, "stamp": stamp, "readback_stamp": readback, "inputs": inputs,
           "gateway_r1_prefix_of_r2": prefix, "run": run, "clock_brackets": clock_brackets, "gateway": gateway,
           "iphone": iphone, "events": events, "per_state": per_state, "owner": owner,
           "checks": [], "missing": missing, "not_exercised": not_exercised, "not_shown": NOT_SHOWN}

    # C8 (last: it scans the report too; the input digests and the owner's typed notes are exempt). Scanned: both
    # gateway copies, the iPhone history, the ring copy and the report; not the live captures (T1), the run log, the
    # delivered list, the phone's sha256 or the ring sizes.
    c8 = []
    for name, lines in (("gateway history R1", r1_lines), ("gateway history R2", r2_lines),
                        ("iPhone history", ios_lines), ("ring copy", ring or [])):
        for kind in sorted({x for line in lines for x in privacy_findings(line)}):
            c8.append("%s: %s" % (name, kind))
    loose = sum(1 for line in (ring or []) if ring_keep(line) != line)
    if loose:
        c8.append("ring copy: %d line(s) not in the form --ring-filter keeps" % loose)
    for e in c1:
        if "key not in schema" in e or "word not in vocabulary" in e:
            c8.append(e)
    scanned = dict(out, inputs={}, owner={})
    scanned["checks"] = list(checks.values())
    for kind in privacy_findings(json.dumps(scanned)):
        c8.append("report: %s" % kind)
    check("C8", not c8, "; ".join(c8[:6]) if c8 else "no identifier form, key or word outside the schema")
    out["checks"] = [checks[c] for c in ("C1", "C2", "C3", "C4", "C5", "C6", "C7", "C8", "C9", "C10", "C11")]
    return out


def verdict(send, ack, recv, post, state, ios_complete):
    """The closed set of design 7.4; never changes the exit code."""
    if send is None:
        return "unknown (the gateway history has no send for this fire)"
    if send["res"] == "refused":
        return "refused at the gateway (%s, link=%s)" % (send.get("why", "other"), state or "unknown")
    if recv is not None:
        if post is None:
            return "delivered, post result unknown"
        if post["ok"]:
            return "delivered, notification posted"
        if "auth" in post:
            return "delivered, not posted (authorization=%s)" % post["auth"]
        return "delivered, post failed"
    if ack is None:
        return "unknown (no outcome in the gateway history)"
    if ack["res"] == "acked":
        return "unknown (acked at the gateway, no recv in the iPhone history)"
    if not ios_complete:
        return "unknown (the iPhone history is not complete over this event)"
    if ack["res"] == "no_pong":
        return "not received (no Pong by the deadline)"
    return "not received (session ended before the Pong)"


def write_merged(log_dir, stamp, merged):
    with open(os.path.join(log_dir, "battery-ios-%s.jsonl" % stamp), "w", encoding="utf-8") as f:
        f.write("".join(r + "\n" for r in merged["records"]))
    with open(os.path.join(log_dir, "battery-ios-delivered-%s.json" % stamp), "w", encoding="utf-8") as f:
        json.dump({"n": merged["n"], "digest": merged["digest"], "dumps": merged["dumps"],
                   "delivered": merged["delivered"], "old_form": merged["old_form"],
                   "delivered_complete": merged["delivered_complete"], "queued": merged["queued"],
                   "lost": merged["lost"], "status": merged["status"]}, f, indent=1)


def read_delivered(path):
    """The merge's battery-ios-delivered-STAMP.json, or None when it is not that form (C2 then fails)."""
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
    except ValueError:
        return None
    ints = lambda x: type(x) is int  # noqa: E731
    if not (isinstance(d, dict) and all(ints(d.get(k)) for k in ("n", "digest", "old_form", "queued", "lost"))
            and type(d.get("delivered_complete")) is bool and isinstance(d.get("delivered"), list)
            and all(isinstance(x, dict) and all(ints(x.get(k)) for k in ("seq", "gw_session_ms", "date_ms"))
                    for x in d["delivered"])):
        return None
    return d


# ------------------------------------------------------------------------------------------------------------------
# Self-test (synthetic records and lines only)

UTC = dt.timezone.utc


class Synth:
    """A synthetic run: start bracket, arm, three fires (settle 120 s, gaps 60 s and 120 s), replug, end bracket."""

    def __init__(self, w0=1_796_546_400_000):
        self.gw, self.ios = [], []
        self.t0, self.up0, self.w0 = 800_000_000, 600_000_000, w0
        self.theta = 5_000_000 - 800_000_000   # iPhone m - gateway t
        self.u_lag = 0                          # iPhone m - u grows when it sleeps
        self.ios_wall = 30                      # iPhone wall - gateway wall
        self.slept = 0                          # gateway t - up grows when it sleeps
        self.live_gw, self.live_ios, self.ring, self.delivered = [], [], [], []
        self.wall_jump = 0

    def g(self, t, kind, **f):
        rec = {"v": 1, "i": len(self.gw), "k": kind, "t": t, "up": t - (self.t0 - self.up0) - self.slept,
               "w": self.w0 + (t - self.t0) + self.wall_jump}
        rec.update(f)
        self.gw.append(rec)
        return rec

    def i(self, m, kind, **f):
        rec = {"v": 1, "i": len(self.ios), "k": kind, "m": m, "u": m - 1_000_000 - self.u_lag,
               "w": self.w0 + (m - self.theta - self.t0) + self.ios_wall}
        rec.update(f)
        self.ios.append(rec)
        return rec

    def adb_event(self, t, seq, session_ms, delta, after=85, place="front", live=True):
        s = self.g(t, "send", seq=seq, res="queued", gw_t=t, session_ms=session_ms)
        self.g(t + after, "ack", seq=seq, res="acked", after_ms=after)
        r = self.recv(t + self.theta + delta, seq, session_ms, place=place)
        if live:
            self.live_gw.append((s["w"], "SYNTH queued seq=%d t=%d session_ms=%d" % (seq, t, session_ms)))
            self.live_gw.append((s["w"] + after, "SYNTH acked seq=%d after_ms=%d" % (seq, after)))
            self.live_ios.append((r["w"], "LK1 SYNTH recv seq=%d state=READY authenticated=true app=%s gw_session_ms=%d"
                                  % (seq, place, session_ms)))
        return r

    def recv(self, m, seq, session_ms, place="locked-protected-data", bat="unplugged", dbg=False, pd=False):
        return self.i(m, "recv", seq=seq, gw_session_ms=session_ms, state="READY", auth=True, place=place, pd=pd,
                      lpm=False, thermal="nominal", bat=bat, pct=80, bg_left_s=-1, dbg=dbg)

    def bracket(self, t, deltas=(40, 10, 70, 25, 55)):
        self.g(t - 50, "adb_series", count=len(deltas))
        for n, d in enumerate(deltas, 1):
            self.adb_event(t + 2000 * (n - 1), n, (t - self.t0) + 100_000 + 2000 * (n - 1), d)

    def build(self, plug="none", dbg=False, deep=True, skip_recv=None, no_outcome=None, exchange_sleep=None,
              clock_error=None, ios_reboot=False, wall_step=False, bracket_events=5, cap_after=None, cap_level="soft"):
        t = self.t0
        self.g(t - 5000, "proc", why="first", vc=1, boot_w=self.w0 - self.t0)
        self.g(t - 4000, "link", ev="state", state="READY")
        self.i(t - 4000 + self.theta, "proc", place="front", pd=True, dbg=False)
        self.i(t - 3990 + self.theta, "link", ev="state", state="READY")
        self.bracket(t, deltas=(40, 10, 70, 25, 55)[:bracket_events])
        arm_t = t + 60_000
        self.g(arm_t, "arm", series=1, settle_s=120, gaps_s=[60, 120], exact=True, refused=None, phase="SUBSCRIBED",
               state="READY", ready_n=1, auth="NOISE_PAIRED_KEYS")
        self.g(arm_t + 20_000, "power", ev="plug_off")
        self.g(arm_t + 25_000, "power", ev="screen_off")
        self.u_lag += 30_000
        if deep:
            self.slept += 20_000
            self.g(arm_t + 90_000, "power", ev="deep_on")
        fire_t = arm_t + 120_000 + 400
        for k, gap in enumerate([60, 120, None], 1):
            seq = 1000 + k
            f = self.g(fire_t, "fire", series=1, seq=seq, planned_t=fire_t - 400, late_ms=400)
            st = fire_t + 15
            session_ms = st - self.t0 + 100_000
            s = self.g(st, "send", seq=seq, res="queued", gw_t=st, session_ms=session_ms)
            self.g(st + 6, "pw", seq=seq, deep=deep, light=False, screen=False, saver=False, plug=plug,
                   charging=plug != "none", pct=90 - k, bucket=10, opt_exempt=False, bg_restricted=False, dbg=dbg)
            if gap:
                self.g(st + 8, "next", seq=seq + 1, in_ms=gap * 1000)
            self.ring.append("  %d.%03d  4321  4400 I SCLinkTest: SYNTH queued seq=%d t=%d session_ms=%d"
                             % (s["w"] // 1000, s["w"] % 1000, seq, st, session_ms))
            if no_outcome == seq:
                self.g(st + 500, "proc", why="alarm", vc=1, boot_w=self.w0 - self.t0)
            else:
                if exchange_sleep == seq:
                    self.slept += 3000
                a = self.g(st + 85, "ack", seq=seq, res="acked", after_ms=85)
                self.ring.append("  %d.%03d  4321  4400 I SCLinkTest: SYNTH acked seq=%d after_ms=85"
                                 % (a["w"] // 1000, a["w"] % 1000, seq))
            if skip_recv != seq:
                m = st + self.theta + 40 + (clock_error if clock_error and k == 2 else 0)
                r = self.recv(m, seq, session_ms)
                self.i(m + 20, "nset", seq=seq, authorization="authorized", alert="enabled", lock_screen="enabled",
                       center="enabled", summary="disabled", sound="enabled")
                self.i(m + 30, "post", seq=seq, ok=True)
                self.delivered.append({"seq": seq, "gw_session_ms": session_ms, "date_ms": r["w"] + 50})
            if cap_after == seq:
                self.g(st + 200, "cap", level=cap_level)
            self.u_lag += 40_000
            if deep:
                self.slept += 30_000
            if gap:
                fire_t = fire_t + gap * 1000 + 300
        if wall_step:
            self.wall_jump = 2000
            self.g(fire_t + 1000, "link", ev="state", state="READY")
        if deep:
            self.g(fire_t + 200_000, "power", ev="deep_off")
        self.g(fire_t + 300_000, "power", ev="plug_on")
        if ios_reboot:
            # The iPhone restarted after the run: a new boot's clocks; its wall goes on.
            self.theta = 20_000 - (fire_t + 320_000)
            self.u_lag = -1_000_000 + 5_000
            self.i(fire_t + 320_000 + self.theta, "proc", place="background", pd=False, dbg=False)
        self.bracket(fire_t + 400_000, deltas=(30, 60, 20, 45, 50)[:bracket_events])
        return self

    def files(self, d, stamp, prefix_ok=True, sha_ok=True, s2="20261207-200000", dump_queued=0, dump_lost=0):
        def jl(recs):
            return "".join(json.dumps(r, separators=(",", ":")) + "\n" for r in recs)
        r2 = jl(self.gw)
        r1 = jl(self.gw[:len(self.gw) - 3]) if prefix_ok else jl(self.gw[:5]) + '{"v":1}\n'
        put = lambda name, text: open(os.path.join(d, name), "w", encoding="utf-8").write(text)  # noqa: E731
        put("battery-gw-%s-R1.jsonl" % stamp, r1)
        put("battery-gw-%s-R2.jsonl" % stamp, r2)
        sha = hashlib.sha256(r2.encode()).hexdigest() if sha_ok else "0" * 64
        put("battery-gw-sha256-%s.txt" % stamp, "%s  no_backup/sc-synth-history-v1.jsonl\n" % sha)
        put("battery-gw-ring-%s.log" % stamp, "\n".join(self.ring) + "\n")
        lines = [json.dumps(r, separators=(",", ":")) for r in self.ios]
        dump = ["LK1 HIST begin n=%d bytes=%d queued=%d lost=%d" % (len(lines), sum(len(x) + 1 for x in lines),
                                                                     dump_queued, dump_lost)]
        dump += ["LK1 HIST %d/%d %s" % (k, len(lines), x) for k, x in enumerate(lines)]
        dump += ["LK1 HIST delivered seq=%d gw_session_ms=%d date_ms=%d" % (x["seq"], x["gw_session_ms"], x["date_ms"])
                 for x in self.delivered]
        dump.append("LK1 HIST end n=%d digest=%d delivered=%d old_form=0" % (len(lines), digest_of(lines),
                                                                              len(self.delivered)))
        last_w = self.ios[-1]["w"] + 600_000
        live_dump = [(last_w + 20 * n, msg) for n, msg in enumerate(dump)]
        put("lt1-android-%s.log" % stamp, "".join(and_line(ms, msg) for ms, msg in self.live_gw))
        put("lt1-ios-%s.log" % stamp, "".join(ios_line(ms, msg) for ms, msg in self.live_ios))
        put("lt1-ios-%s.log" % s2, "".join(ios_line(ms, msg) for ms, msg in live_dump))
        put("lk1-bat-%s.log" % stamp, "2026-12-07 10:01:00.000 unplugged\n2026-12-07 10:20:00.000 replugged\n"
            "2026-12-07 10:20:30.000 owner seen_before_replug: three test events on the lock screen\n")
        return s2


def ios_line(ms, msg):
    d = dt.datetime.fromtimestamp(ms / 1000, UTC)
    return "%s %2d %02d:%02d:%02d.%06d SimCompanion[321] <Notice>: %s\n" % (
        d.strftime("%b"), d.day, d.hour, d.minute, d.second, d.microsecond, msg)


def and_line(ms, msg):
    d = dt.datetime.fromtimestamp(ms / 1000, UTC)
    return "%02d-%02d %02d:%02d:%02d.%03d I/SCLinkTest( 4321): %s\n" % (
        d.month, d.day, d.hour, d.minute, d.second, d.microsecond // 1000, msg)


def _run(synth, stamp="20261207-100000", **kw):
    with tempfile.TemporaryDirectory(prefix="sc-bat1-selftest-") as d:
        s2 = synth.files(d, stamp, **kw)
        return report(d, stamp, readback=s2, tz=UTC)


def _check(r, cid):
    return next(c for c in r["checks"] if c["id"] == cid)


def _self_test():
    n = 0

    def ok(cond, what):
        nonlocal n
        n += 1
        if not cond:
            raise SystemExit("self-test FAILED: %s" % what)

    # Vocabularies against constants.json; the fixtures validate (C1's fixture part).
    with open(os.path.join(ROOT, "packages", "protocol", "constants.json"), encoding="utf-8") as f:
        link = json.load(f)["link"]
    ok(link["states"] == STATES and link["phases"] == PHASES, "link vocabularies match constants.json")
    ok(fixture_errors() == [], "shared fixtures validate: %s" % fixture_errors()[:3])
    rows = [x.split("\t") for x in open(os.path.join(FIXTURES, "records.tsv"), encoding="utf-8").read().split("\n")
            if x and not x.startswith("#")]
    kinds = {parse_record(r[2])["k"] + ("/" + parse_record(r[2]).get("why", "") if parse_record(r[2])["k"] == "proc"
                                        else "") for r in rows if r[1] == "series"}
    ok({"fire", "guard", "proc/alarm", "arm", "next", "end", "stale", "power"} <= kinds, "series records in the fixture")
    ok(validate(parse_record('{"k":"fire","series":2,"seq":2001,"late_ms":4}'), "gw", full=False)
       == ["missing key: planned_t"], "a series record without its key is refused")
    ok(validate(parse_record('{"k":"recv","seq":1,"gw_session_ms":5,"state":"READY","auth":true,"place":"front",'
                             '"pd":false,"lpm":false,"thermal":"nominal","bat":"unplugged","pct":80,"bg_left_s":-1,'
                             '"dbg":false,"note":"x"}'), "ios", full=False) == ["key not in schema: note"],
       "a key outside the schema is refused")
    ok(validate(parse_record('{"k":"post","ok":true,"seq":1}'), "ios", full=False) == ["key out of order: seq"],
       "the key order is fixed")
    ok(validate(parse_record('{"k":"pw","seq":1,"deep":1,"light":false,"screen":false,"saver":false,"plug":"none",'
                             '"charging":false,"pct":1,"bucket":10,"opt_exempt":false,"bg_restricted":false,'
                             '"dbg":false}'), "gw", full=False) == ["bad value type: deep"], "a boolean is not a number")

    # Digest golden vector (shared with the Swift test).
    gold = [x.split("\t", 1) for x in open(os.path.join(FIXTURES, "digest-golden.txt"), encoding="utf-8").read()
            .split("\n") if x and not x.startswith("#")]
    recs = [v for k, v in gold if k == "record"]
    vals = {k: int(v) for k, v in gold if k != "record"}
    ok(digest_of(recs) == vals["digest"] and digest_of([]) == vals["empty"] and digest_of(recs[:1]) == vals["first"],
       "digest golden vector")
    ok(fnv1a64(b"".join(r.encode() for r in recs)) == vals["no_newline"] != vals["digest"], "the newline counts")

    # Dumps: two partial dumps merge; a conflict, a digest mismatch and a missing record are told apart.
    lines = recs
    full = (["LK1 HIST begin n=4 bytes=1 queued=0 lost=0"] + ["LK1 HIST %d/4 %s" % (k, x) for k, x in enumerate(lines)]
            + ["LK1 HIST delivered seq=2001 gw_session_ms=1912003 date_ms=1796546407745",
               "LK1 HIST end n=4 digest=%d delivered=1 old_form=0" % vals["digest"]])
    part1 = [x for x in full if "HIST 1/4" not in x]
    part2 = [x for x in full if "HIST 3/4" not in x and "delivered seq" not in x]
    m = merge_dumps(part1 + part2)
    ok(m["status"] == "complete" and m["records"] == lines and m["dumps"] == 2 and len(m["delivered"]) == 1,
       "two partial dumps merge: %s" % m.get("detail"))
    ok(merge_dumps(part1)["status"] == "incomplete" and merge_dumps(part1)["missing"] == [1], "a missing record")
    bad = [x.replace('"ok":true', '"ok":false') if "HIST 3/4" in x else x for x in full]
    ok(merge_dumps(full + bad)["status"] == "conflict", "two dumps that differ at one index")
    ok(merge_dumps(bad)["status"] == "digest_mismatch", "a digest mismatch")
    ok(merge_dumps(["LK1 state READY"])["status"] == "incomplete", "no dump at all")

    # The base run: every check ok; verdicts; brackets (seq collision: adb seqs 1-5 in both brackets).
    base = _run(Synth().build())
    failed = [c for c in base["checks"] if not c["ok"]]
    ok(not failed, "base run: every check ok: %s" % failed)
    ok([e["verdict"] for e in base["events"]] == ["delivered, notification posted"] * 3, "base verdicts")
    ok(base["run"]["battery_run"] and base["run"]["no_debugger"], "base run counts")
    ok(base["run"]["window"]["end_reason"] == "gateway plug_on", "the window ends at the replug")
    theta = Synth().theta
    st = base["clock_brackets"]["start"]
    # Intersection of [theta + d - 85, theta + d + 5] over d = 40, 10, 70, 25, 55, each widened by 20 ppm x distance.
    ts = 800_000_000 + 4000
    exp_lo = max(theta + d - 85 - PPM * abs(800_000_000 + 2000 * k - ts) for k, d in enumerate((40, 10, 70, 25, 55)))
    exp_hi = min(theta + d + 5 + PPM * abs(800_000_000 + 2000 * k - ts) for k, d in enumerate((40, 10, 70, 25, 55)))
    ok(st["theta_mono_ms"] == [r3(exp_lo), r3(exp_hi)], "start bracket = the intersection: %s" % st["theta_mono_ms"])
    ok(st["events"] == [1, 2, 3, 4, 5] and base["clock_brackets"]["end"]["events"] == [1, 2, 3, 4, 5],
       "both brackets matched by (seq, session_ms)")
    iv = base["events"][0]["delays"]["send_to_recv_ms"]["interval"]
    ok(iv[0] <= 40 <= iv[1] and iv[1] - iv[0] < 40, "the interpolated interval holds the true delay: %s" % iv)
    ok(base["events"][0]["delays"]["recv_to_delivered_ms"]["value"] == 50, "recv to delivered (iPhone wall)")
    ok(base["events"][0]["delays"]["recv_to_post_ms"]["value"] == 30, "recv to post (iPhone monotonic)")
    ok("gateway deep Doze not observed" not in base["not_exercised"] and base["gateway"]["doze"]["observed"],
       "deep Doze observed from its records")
    ok(base["owner"]["seen_before_replug"] == "three test events on the lock screen", "the owner's note, kept apart")
    ok(base["gateway_r1_prefix_of_r2"] is True, "R1 is a prefix of R2")
    ok(base["events"][1]["gap_class"] == "1m" and base["events"][2]["gap_class"] == "120s", "gap classes")

    # A planted clock error (receipt 1 s before the send) is caught by C7.
    r = _run(Synth().build(clock_error=-1000))
    ok(not _check(r, "C7")["ok"] and "drift_not_linear" in r["events"][1]["flags"], "planted clock error: C7")

    # A run across midnight: the lines' dates are kept (the end bracket's lines are dated the next day).
    midnight = dt.datetime(2026, 12, 8, tzinfo=UTC).timestamp() * 1000
    r = _run(Synth(w0=int(midnight) - 30_000).build())
    ok(_check(r, "C4")["ok"] and r["clock_brackets"]["end"]["at"].startswith("2026-12-08")
       and r["clock_brackets"]["start"]["at"].startswith("2026-12-07"), "across midnight: %s" % _check(r, "C4"))

    # A queued event without an outcome before a process start: outcome_missing, never "not received".
    r = _run(Synth().build(no_outcome=1002))
    ok(_check(r, "C3")["ok"] and r["gateway"]["outcome_missing"] == [1002], "outcome_missing")
    ok(r["events"][1]["verdict"] == "delivered, notification posted", "the receipt still counts")
    r = _run(Synth().build(no_outcome=1002, skip_recv=1002))
    ok(r["events"][1]["verdict"] == "unknown (no outcome in the gateway history)", "no outcome, no receipt: unknown")

    # I1: an acked event without a recv is "unknown" and fails C11.
    r = _run(Synth().build(skip_recv=1002))
    ok(r["events"][1]["verdict"] == "unknown (acked at the gateway, no recv in the iPhone history)", "I1 verdict")
    ok(not _check(r, "C11")["ok"], "I1 fails C11")

    # R1 not a prefix of R2; the phone's sha256 differs.
    r = _run(Synth().build(), prefix_ok=False)
    ok(not _check(r, "C3")["ok"] and r["gateway_r1_prefix_of_r2"] is False, "R1 not a prefix of R2")
    r = _run(Synth().build(), sha_ok=False)
    ok(not _check(r, "C3")["ok"], "sha256 mismatch")

    # A planted hex id is caught by C8.
    s = Synth().build()
    s.ios[3]["state"] = "3fa9c2d17be04a55"
    r = _run(s)
    ok(not _check(r, "C8")["ok"] and "hex run" in _check(r, "C8")["detail"], "planted hex id: C8")
    ok(privacy_findings("a0:b1:c2:d3:e4:f5") == ["MAC address form"]
       and privacy_findings("1796546400000 14695981039346656037") == [], "MAC form; decimal clocks are not ids")

    # A plugged fire (C9) and a debugger at a fire (C10).
    r = _run(Synth().build(plug="usb"))
    ok(not _check(r, "C9")["ok"] and not r["run"]["battery_run"], "plugged fire: C9")
    r = _run(Synth().build(dbg=True))
    ok(not _check(r, "C10")["ok"] and not r["run"]["no_debugger"], "debugger at a fire: C10")

    # No idle records: deep Doze not observed.
    r = _run(Synth().build(deep=False))
    ok("gateway deep Doze not observed" in r["not_exercised"] and not r["gateway"]["doze"]["observed"],
       "no idle records: not observed")
    ok("gateway CPU never suspended between events" in r["not_exercised"], "never suspended")

    # An exchange spanning gateway sleep.
    r = _run(Synth().build(exchange_sleep=1002))
    ok("exchange_spanned_gateway_sleep" in r["events"][1]["flags"]
       and "exchange_spanned_gateway_sleep" not in r["events"][0]["flags"], "exchange spanning sleep")

    # A wall step on the gateway.
    r = _run(Synth().build(wall_step=True))
    ok(len(r["clock_brackets"]["wall_steps"]["gateway"]) == 1 and r["clock_brackets"]["wall_steps"]["iphone"] == [],
       "wall step: %s" % r["clock_brackets"]["wall_steps"])

    # An iPhone reboot between the brackets: the wall basis, said so.
    r = _run(Synth().build(ios_reboot=True))
    ok("iPhone rebooted" in r["clock_brackets"]["basis"] and _check(r, "C6")["ok"] and _check(r, "C7")["ok"],
       "iPhone reboot: wall basis: %s" % r["clock_brackets"]["basis"])

    # Too few bracket events: C6.
    r = _run(Synth().build(bracket_events=2))
    ok(not _check(r, "C6")["ok"], "two bracket events: C6")

    # Review fixes. A dump whose begin line counts records waiting in memory or lost is not complete (C2).
    for field, value in (("queued", 2), ("lost", 3)):
        begin = "queued=%d lost=%d" % ((value, 0) if field == "queued" else (0, value))
        m = merge_dumps([x.replace("queued=0 lost=0", begin) for x in full])
        ok(m["status"] == "incomplete" and m["n"] == 4 and "%s=%d" % (field, value) in m["detail"],
           "a dump with %s=%d is incomplete: %s" % (field, value, m.get("detail")))
        r = _run(Synth().build(), **{"dump_%s" % field: value})
        ok(not _check(r, "C2")["ok"] and "%s=%d" % (field, value) in _check(r, "C2")["detail"],
           "C2 fails for %s=%d: %s" % (field, value, _check(r, "C2")))
    # ... also when the report reads the merged files (no --readback-stamp): the merge said so in its file.
    quiet = contextlib.redirect_stdout(io.StringIO())
    with tempfile.TemporaryDirectory(prefix="sc-bat1-selftest-") as d, quiet:
        s2 = Synth().build().files(d, "20261207-100000", dump_lost=1)
        rc = main(["--merge-ios-dump", d, "20261207-100000", s2])
        r = report(d, "20261207-100000", tz=UTC)
    ok(rc == 4 and not _check(r, "C2")["ok"] and "lost=1" in _check(r, "C2")["detail"],
       "merged file with lost=1: exit %s, %s" % (rc, _check(r, "C2")))

    # A record cut off in each of 3 dumps is a torn line in the file (1); fewer dumps: dump again (4).
    cut = [x[:x.index("{") + 20] if x.startswith("LK1 HIST 2/4 ") else x for x in full]
    ok(merge_dumps(cut)["status"] == "incomplete" and "cut off" in merge_dumps(cut)["detail"], "one torn dump: again")
    ok(merge_dumps(cut * 3)["status"] == "torn", "torn in 3 dumps: %s" % merge_dumps(cut * 3).get("detail"))
    ok(merge_dumps(cut + cut + full)["status"] == "complete", "a later whole dump completes the merge")
    for dumps, want in ((1, 4), (3, 1)):
        with tempfile.TemporaryDirectory(prefix="sc-bat1-selftest-") as d, quiet:
            with open(os.path.join(d, "lt1-ios-S2.log"), "w", encoding="utf-8") as f:
                f.write("".join(ios_line(1_796_546_400_000 + 20 * k, x) for k, x in enumerate(cut * dumps)))
            rc = main(["--merge-ios-dump", d, "20261207-100000", "S2"])
        ok(rc == want, "--merge-ios-dump with a record torn in %d dump(s): exit %d, not %d" % (dumps, rc, want))

    # A cap record in the gateway history: the events after it are "history capped", not judged; C3 says so.
    r = _run(Synth().build(cap_after=1001))
    ok(r["events"][0]["verdict"] == "delivered, notification posted"
       and all(e["verdict"].startswith("history capped") and "fired_t" not in e for e in r["events"][1:])
       and not _check(r, "C3")["ok"] and "capped (soft cap" in _check(r, "C3")["detail"],
       "soft cap: %s; %s" % ([e["verdict"] for e in r["events"]], _check(r, "C3")))
    ok(len(r["per_state"]) == 1, "capped events are not in per_state")
    s = Synth().build(cap_after=1001, cap_level="hard")
    s.gw = s.gw[:next(n for n, x in enumerate(s.gw) if x["k"] == "cap") + 1]
    r = _run(s)
    ok([e["verdict"].split(" (")[0] for e in r["events"]] == ["delivered, notification posted", "history capped",
                                                              "history capped"]
       and r["gateway"]["fires_missing"] == [] and "capped (hard cap" in _check(r, "C3")["detail"]
       and _check(r, "C5")["ok"], "hard cap: %s; %s" % ([e["verdict"] for e in r["events"]], _check(r, "C5")))

    # The ring copy: only the SYNTH lines C5 reads, cut after what it reads; C8 fails on any other line.
    raw = ["--------- beginning of main",
           " 1796546400.120  4321  4400 I SCLinkTest: LK1 state READY",
           " 1796546400.124  4321  4400 I SCLinkTest: SYNTH queued seq=1 t=5000 session_ms=1200",
           " 1796546400.200  4321  4400 I SCLinkTest: SYNTH acked seq=1 after_ms=76",
           " 1796546401.000  4321  4400 I SCLinkTest: SYNTH not acknowledged seq=2: no Pong by the probe deadline "
           "(after_ms=10012)",
           " 1796546401.500  4321  4400 I SCLinkTest: SYNTH not acknowledged seq=5: session ended before the Pong",
           " 1796546402.000  4321  4400 I SCLinkTest: SYNTH not sent seq=3: no authenticated READY session",
           " 1796546403.000  4321  4400 I SCLinkTest: SYNTH queued seq=4 t=5000 session_ms=1200 extra",
           " 1796546404.000  4321  4400 W SCLinkTest: error: free text 0a1b2c3d4e5f6a7b",
           " 1796546405.000  4321  4400 I SCLinkTest: SYNTH stopped before seq=6: no LK1 session running"]
    want = [raw[2], raw[3], " 1796546401.000  4321  4400 I SCLinkTest: SYNTH not acknowledged seq=2: no Pong",
            " 1796546401.500  4321  4400 I SCLinkTest: SYNTH not acknowledged seq=5: session ended",
            " 1796546402.000  4321  4400 I SCLinkTest: SYNTH not sent seq=3: "]
    got = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "--ring-filter"], input="\n".join(raw) + "\n",
                         capture_output=True, text=True, check=False)
    ok(got.returncode == 0 and got.stdout == "".join(x + "\n" for x in want), "--ring-filter: %r" % got.stdout)
    ok(all(ring_keep(x) == x for x in want), "a filtered line passes the filter unchanged")
    s = Synth().build()
    s.ring.append(raw[1])
    r = _run(s)
    ok(not _check(r, "C8")["ok"] and "1 line(s) not in the form" in _check(r, "C8")["detail"] and _check(r, "C5")["ok"],
       "an unfiltered ring line fails C8: %s" % _check(r, "C8"))

    # A record that does not validate fails C1 and is left out; the report does not stop.
    s = Synth().build()
    del next(x for x in s.gw if x["k"] == "send" and x["seq"] == 1002)["res"]
    next(x for x in s.ios if x["k"] == "recv" and x["seq"] == 1003)["pct"] = "80"
    r = _run(s)
    ok(not _check(r, "C1")["ok"] and "missing key: res" in _check(r, "C1")["detail"]
       and "bad value type: pct" in _check(r, "C1")["detail"]
       and r["events"][2]["verdict"] == "unknown (acked at the gateway, no recv in the iPhone history)",
       "schema-invalid records: %s" % _check(r, "C1"))
    ok(validate(parse_record('{"k":"send","seq":1,"res":"queued","gw_t":5}'), "gw", full=False)
       == ["missing key: session_ms (a queued send)"], "a queued send carries its session_ms")
    with tempfile.TemporaryDirectory(prefix="sc-bat1-selftest-") as d:
        Synth().build().files(d, "20261207-100000")
        with open(os.path.join(d, "battery-ios-delivered-20261207-100000.json"), "w", encoding="utf-8") as f:
            f.write("[1, 2")
        with open(os.path.join(d, "battery-ios-20261207-100000.jsonl"), "w", encoding="utf-8") as f:
            f.write("".join(json.dumps(x, separators=(",", ":")) + "\n" for x in Synth().build().ios))
        r = report(d, "20261207-100000", tz=UTC)
    ok(not _check(r, "C2")["ok"] and "not the merge's form" in _check(r, "C2")["detail"], "a broken delivered file")

    # Exit codes: nothing to read is BLOCKED (3), for the report and for the merge.
    with tempfile.TemporaryDirectory(prefix="sc-bat1-selftest-") as d, quiet:
        rcs = [main([d, "20261207-100000"]), main([os.path.join(d, "absent"), "20261207-100000"]),
               main(["--merge-ios-dump", d, "20261207-100000", "S2"]),
               main(["--merge-ios-dump", os.path.join(d, "absent"), "20261207-100000", "S2"]),
               main([d, "20261207-100000", "extra"])]
        written = os.listdir(d)
    ok(rcs == [3, 3, 3, 3, 2] and written == [], "BLOCKED exits: %s, files %s" % (rcs, written))

    # No arm (the series was never armed): not a battery run, C3 fails, nothing else invented.
    s = Synth().build()
    s.gw = [x for x in s.gw if x["k"] not in ("arm", "fire", "next", "pw", "power")]
    for k, x in enumerate(s.gw):
        x["i"] = k
    r = _run(s)
    ok(not _check(r, "C3")["ok"] and NO_ARM_NOTE in _check(r, "C3")["detail"] and not r["run"]["battery_run"]
       and r["events"] == [], "no arm: the no-arm note")

    # A series whose next alarm could not be exact ends (it never sets an inexact one): its later events did not fire.
    s = Synth().build()
    at = next(n for n, x in enumerate(s.gw) if x["k"] == "next" and x["seq"] == 1003)
    s.gw[at] = {"v": 1, "i": at, "k": "end", "t": s.gw[at]["t"], "up": s.gw[at]["up"], "w": s.gw[at]["w"],
                "series": 1, "why": "exact_not_allowed"}
    s.gw = [x for x in s.gw if x.get("seq") != 1003]
    s.ios = [x for x in s.ios if x.get("seq") != 1003]
    s.delivered = [x for x in s.delivered if x["seq"] != 1003]
    s.ring = [x for x in s.ring if "seq=1003 " not in x]
    for k, x in enumerate(s.gw):
        x["i"] = k
    for k, x in enumerate(s.ios):
        x["i"] = k
    r = _run(s)
    ok(r["events"][2]["verdict"] == "alarm did not fire (exact_not_allowed)"
       and r["gateway"]["fires_missing"] == [{"seq": 1003, "why": "exact_not_allowed"}]
       and _check(r, "C1")["ok"], "exact alarms lost mid-series: %s, %s" % (r["events"][2], _check(r, "C1")))

    print("self-test: OK (%d checks: schema and both fixtures, digest golden vector, dump merge, base run, brackets, "
          "seq collision, clock error, midnight, outcome_missing, I1, R1 prefix, sha256, hex id, plug, debugger, "
          "no Doze, exchange sleep, wall step, iPhone reboot, few bracket events, no arm, exact alarms lost, "
          "dump queued/lost, torn record, gateway cap, ring filter, schema-invalid records, BLOCKED exits; "
          "synthetic lines only)" % n)


def main(argv):
    if argv == ["--self-test"]:
        _self_test()
        return 0
    if argv == ["--ring-filter"]:
        for line in sys.stdin:
            kept = ring_keep(line.rstrip("\r\n"))
            if kept is not None:
                sys.stdout.write(kept + "\n")
        return 0
    if argv[:1] == ["--merge-ios-dump"]:
        if len(argv) != 4:
            print(__doc__.split("\n\n")[1])
            return 2
        log_dir, stamp, s2 = argv[1:]
        capture = os.path.join(log_dir, "lt1-ios-%s.log" % s2)
        lines = live_lines(capture, "ios", None, None) if os.path.isdir(log_dir) else None
        if lines is None:
            print("BLOCKED: %s missing" % (capture if os.path.isdir(log_dir) else "LOG_DIR %s" % log_dir))
            return 3
        merged = merge_dumps([msg for _, msg in lines])
        if merged["status"] in ("complete", "incomplete", "torn") and merged["records"]:
            write_merged(log_dir, stamp, merged)
        print("ios dump: %s: %s" % (merged["status"], merged["detail"]))
        return {"complete": 0, "incomplete": 4}.get(merged["status"], 1)
    args = list(argv)
    readback = None
    if "--readback-stamp" in args:
        k = args.index("--readback-stamp")
        if k + 1 >= len(args):
            print(__doc__.split("\n\n")[1])
            return 2
        readback = args[k + 1]
        del args[k:k + 2]
    if len(args) != 2:
        print(__doc__.split("\n\n")[1])
        return 2
    if not os.path.isdir(args[0]):
        print("BLOCKED: LOG_DIR %s missing" % args[0])
        return 3
    try:
        r = report(args[0], args[1], readback=readback)
    except Blocked as e:
        print("BLOCKED: %s" % e)
        return 3
    out = os.path.join(args[0], "lk1-battery-report-%s.json" % args[1])
    with open(out, "w", encoding="utf-8") as f:
        json.dump(r, f, indent=1)
    for c in r["checks"]:
        print("%s %s: %s" % (c["id"], "ok" if c["ok"] else "FAIL", c["detail"]))
    print("report: %s" % out)
    return 0 if all(c["ok"] for c in r["checks"]) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
