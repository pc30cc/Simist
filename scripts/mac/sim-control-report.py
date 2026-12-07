#!/usr/bin/env python3
"""Check a SIM-CONTROL-1 run (sim-control-run.sh; docs/lab/SIM-CONTROL-1.md; WS-C).

Usage: sim-control-report.py LOG_DIR STAMP
       sim-control-report.py --self-test

Reads sim-control-STAMP.log (the run's actions and the persons' answers), sim-cmd-android-STAMP.log (gateway, tags
SC-CMD and SC-TEL) and lt1-ios-STAMP.log (iPhone, "LK1 CMD" lines). Each case runs from its "Cn start" line to its
"Cn end" line. Prints JSON: per case, what the gateway and the iPhone logged and whether each expectation held, with a
status word (PASS, FAIL, CONDITIONAL, NOT_RUN, HOST_ONLY); then a privacy scan of all three logs and an overall
result. Exit 0 when no case FAILED and the privacy scan is clean, 1 otherwise.

Gateway lines are read as `logcat -v time` writes them: a tag shorter than 8 characters is padded with spaces before
"(" ("I/SC-CMD  ( 7257): ..."); the unpadded form is read too. The SMS and call cases also report, as information only
(never a check), per command kind in the case window the new operations that were not stale (fresh_commands: COMMAND
replayed=false fresh=true) and those that were stale (stale_commands: COMMAND replayed=false fresh=false), the SMS
submitted (sms_submitted) or observed (sms_events), and the distinct calls seen (call_refs), so that a second send, tap
or dial within one case shows in the JSON. C3 is CONDITIONAL only when HOLD/UNHOLD were refused with
ACTION_NOT_SUPPORTED (the case table). C3 also lists the gateway's refusals of the HOLD/UNHOLD commands
(hold_refusals, unhold_refusals: "-" when not refused, ACTION_NOT_SUPPORTED when the call does not offer the action;
the update's error code is then ERROR_CODE_UNSUPPORTED_CAPABILITY) and S2 the kinds of the iPhone's sms_event lines
(iphone_sms_event_kinds), as information.

Privacy scan: in the gateway and iPhone lines and the run log, a run of 7 or more digits that neither directly follows
"=" nor touches a hex letter (PHONE_LIKE) is counted. One exception: the run log's "begins (capture STAMP," line,
written by the run script, names the run's own capture STAMP (YYYYMMDD-HHMMSS); there, and only there, that exact text
is taken out, and the rest of that line is searched more strictly: every run of 7 or more digits counts, also after "="
or a hex letter. --self-test checks the report on synthetic lines only.

With SC_TEST_LINE set (as for the run) the privacy scan also looks for the consenting line's last 7 digits in every
whole, unmodified line (also after "=", a hex letter or inside the stamp); set it for the report. Nothing from the
logs that could be personal is printed: the report quotes only parsed fields (kinds, states, counts, id prefixes).
"""
import json
import os
import re
import sys
import tempfile
from collections import Counter
from pathlib import Path

ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
# logcat -v time pads a tag shorter than 8 characters before "(" ("I/SC-CMD  ( 7257): "): optional whitespace there.
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/(SC-CMD|SC-TEL)\s*\(\s*\d+\): (.*)$")
IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[\d+\] <\w+>: LK1 CMD (.*)$")
START = re.compile(r"^(\w\d) start$")
END = re.compile(r"^(\w\d) end$")
PERSON = re.compile(r"^(\w\d) person (\w+)=(yes|no)$")
SKIPPED = re.compile(r"^(\w\d) skipped by the person$")
PHONE_LIKE = re.compile(r"(?<![0-9a-fA-F=])\+?\d{7,}(?![0-9a-fA-F])")
DIGIT_RUN = re.compile(r"\d{7,}")  # the begins line, once its stamp is out: every run of 7+ digits (any digit script)
STAMP_FORM = re.compile(r"[0-9]{8}-[0-9]{6}")  # capture-lt1.sh: date +%Y%m%d-%H%M%S (ASCII digits only)
SMS_CASES = ("S1", "X1", "X2", "S2")
CALL_CASES = ("C1", "C2", "C3", "C4", "C5")


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def fields(text):
    """'EVENT k=v k=v' -> ('EVENT', {k: v})."""
    parts = text.split()
    if not parts:
        return "", {}
    return parts[0], dict(p.split("=", 1) for p in parts[1:] if "=" in p)


def read(path, rx, tagged=False):
    out = []
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if not m:
            continue
        g = m.groups()
        t = secs(*g[:3])
        if tagged:
            ev, f = fields(g[4])
            out.append((t, g[3], ev, f))
        else:
            ev, f = fields(g[3])
            out.append((t, None, ev, f))
    return out


def gw(lines, event, **want):
    """Gateway lines of one event whose fields contain every wanted value (a value may be a tuple of choices)."""
    res = []
    for _, _, ev, f in lines:
        if ev != event:
            continue
        if all(f.get(k) in (v if isinstance(v, tuple) else (v,)) for k, v in want.items()):
            res.append(f)
    return res


def verdict(checks, conditional=()):
    if all(checks.values()):
        return "PASS"
    failing = [k for k, v in checks.items() if not v]
    if failing and all(k in conditional for k in failing):
        return "CONDITIONAL"
    return "FAIL"


def case_sms_send(g, i, persons):
    cmds = gw(g, "COMMAND", kind="SMS_SEND", replayed="false", fresh="true")
    op = cmds[0]["op"][:8] if cmds else None
    ups = gw(g, "UPDATE", op=op or "-")
    states = [u.get("state", "").removeprefix("OPERATION_STATE_") for u in ups]
    phases = [f.get("phase") for _, _, ev, f in i if f.get("op") == op]
    checks = {
        "gateway: one SMS command, fresh, not a replay": len(cmds) == 1,
        "gateway: submitted once (SC-TEL)": len(gw(g, "SMS_SUBMIT", state="SUBMITTED", replayed="false")) == 1,
        "gateway: SENT_REPORTED sent to the iPhone": "SENT_REPORTED" in states,
        "iPhone: sent_reported or delivery_reported": any(p in ("sent_reported", "delivery_reported") for p in phases),
        "participant: exactly one message": persons.get("received_one") == "yes",
    }
    info = {"op": op, "gateway_states": states, "iphone_phases": phases,
            "delivery_report": "observed" if "DELIVERY_REPORTED" in states else "not reported (not a failure)"}
    return checks, info, ()


def case_duplicate(g, i, persons):
    replays = gw(g, "COMMAND", kind="SMS_SEND", replayed="true")
    checks = {
        "gateway: answered as a replay": len(replays) >= 1,
        "gateway: nothing submitted (SC-TEL)": not gw(g, "SMS_SUBMIT", replayed="false"),
        "gateway: duplicate update sent": bool(gw(g, "UPDATE", dup="true")),
        "iPhone: the debug resend was sent": any(e == "debug" and f.get("sent") == "true" for _, _, e, f in i),
        "participant: still one message": persons.get("still_one") == "yes",
    }
    return checks, {"replays": len(replays)}, ()


def case_stale(g, i, persons):
    refused = gw(g, "COMMAND", kind="SMS_SEND", state="REFUSED", refusal="STALE_COMMAND", fresh="false")
    op = refused[0]["op"][:8] if refused else "-"
    checks = {
        "gateway: refused as stale": len(refused) >= 1,
        "gateway: nothing submitted (SC-TEL)": not gw(g, "SMS_SUBMIT", state="SUBMITTED"),
        "gateway: REFUSED COMMAND_EXPIRED sent": bool(gw(g, "UPDATE", op=op, state="OPERATION_STATE_REFUSED",
                                                      error="ERROR_CODE_COMMAND_EXPIRED")),
        "iPhone: refused, command_expired": any(f.get("op") == op and f.get("phase") == "refused"
                                                and f.get("issue") == "command_expired" for _, _, _, f in i),
        "participant: nothing received": persons.get("none_received") == "yes",
    }
    return checks, {"op": op}, ()


def call_ops(g, kind):
    return [u.get("state", "").removeprefix("OPERATION_STATE_") for u in gw(g, "UPDATE", kind="OPERATION_KIND_" + kind)]


def refusals(g, kind):
    """Information only: the gateway's refusal field of each COMMAND of a kind ("-" when not refused)."""
    return [f.get("refusal") for f in gw(g, "COMMAND", kind=kind)]


def statuses(g):
    return [f.get("status", "").removeprefix("CALL_STATUS_") for f in gw(g, "CALL")]


def case(name, g, i, persons):
    st = statuses(g)
    if name == "C0":
        sims = [int(f.get("sims", "0")) for f in gw(g, "STATUS")]
        isims = [int(f.get("sims", "0")) for _, _, e, f in i if e == "status"]
        return {"gateway: device_status with >= 1 SIM": any(s >= 1 for s in sims),
                "iPhone: status with >= 1 SIM": any(s >= 1 for s in isims)}, {"sims": sims}, ()
    if name == "S1":
        return case_sms_send(g, i, persons)
    if name == "X1":
        return case_duplicate(g, i, persons)
    if name == "X2":
        return case_stale(g, i, persons)
    if name == "S2":
        return {"gateway: sms event sent": bool(gw(g, "EVENT")),
                "iPhone: sms_event received": any(e == "sms_event" and f.get("kind") == "received" for _, _, e, f in i),
                "owner: shown on the iPhone": persons.get("iphone_shows") == "yes"}, \
            {"iphone_sms_event_kinds": [f.get("kind") for _, _, e, f in i if e == "sms_event"]}, ()
    if name in ("C1", "C2"):
        checks = {"gateway: dial completed (call observed)": "COMPLETED" in call_ops(g, "CALL_DIAL"),
                  "gateway: call ACTIVE observed": "ACTIVE" in st,
                  "gateway: call ENDED observed": "ENDED" in st,
                  "persons: connected and ended on both": persons.get("ended_both") == "yes"}
        if name == "C1":
            checks["gateway: END from the iPhone completed"] = "COMPLETED" in call_ops(g, "CALL_END")
        else:
            checks["no END command from the iPhone"] = not call_ops(g, "CALL_END")
        return checks, {"call_statuses": st}, ()
    if name == "C3":
        hold, unhold = call_ops(g, "CALL_HOLD"), call_ops(g, "CALL_UNHOLD")
        return {"gateway: RINGING_IN observed": "RINGING_IN" in st,
                "gateway: ANSWER completed": "COMPLETED" in call_ops(g, "CALL_ANSWER"),
                "gateway: HOLD completed": "COMPLETED" in hold,
                "gateway: UNHOLD completed": "COMPLETED" in unhold,
                "gateway: DTMF completed": "COMPLETED" in call_ops(g, "CALL_DTMF"),
                "gateway: END completed": "COMPLETED" in call_ops(g, "CALL_END")}, \
            {"call_statuses": st, "hold": hold, "unhold": unhold, "hold_refusals": refusals(g, "CALL_HOLD"),
             "unhold_refusals": refusals(g, "CALL_UNHOLD"), "tone_heard": persons.get("heard_tone")}, \
            tuple(k for k, kind in (("gateway: HOLD completed", "CALL_HOLD"), ("gateway: UNHOLD completed", "CALL_UNHOLD"))
                  if "ACTION_NOT_SUPPORTED" in refusals(g, kind))
    if name == "C4":
        return {"gateway: RINGING_IN observed": "RINGING_IN" in st,
                "gateway: REJECT completed": "COMPLETED" in call_ops(g, "CALL_REJECT"),
                "gateway: call ENDED observed": "ENDED" in st,
                "participant: rejected": persons.get("rejected") == "yes"}, {"call_statuses": st}, ()
    if name == "C5":
        return {"gateway: missed call sent": bool(gw(g, "MISSED")),
                "iPhone: missed call received": any(e == "missed" for _, _, e, _ in i)}, {"call_statuses": st}, ()
    return None, {}, ()


def attempts(name, g):
    """Information only, never a check: what a case window holds beyond its expectations (a second tap, a second call).
    Per command kind, the new operations (COMMAND replayed=false) that were not stale (fresh_commands: fresh=true) and
    that were stale (stale_commands: fresh=false; CommandRouter's fresh means "not stale"); sms_submitted: SMS handed to
    the platform (SMS_SUBMIT SUBMITTED replayed=false); sms_events: incoming SMS events; call_refs: distinct calls."""
    out = {}
    if name in SMS_CASES + CALL_CASES:
        kinds = Counter(f.get("kind", "-") for f in gw(g, "COMMAND", fresh="true", replayed="false"))
        out["fresh_commands"] = dict(sorted(kinds.items()))
        kinds = Counter(f.get("kind", "-") for f in gw(g, "COMMAND", fresh="false", replayed="false"))
        out["stale_commands"] = dict(sorted(kinds.items()))
    if name in ("S1", "X1", "X2"):
        out["sms_submitted"] = len(gw(g, "SMS_SUBMIT", state="SUBMITTED", replayed="false"))
    if name == "S2":
        out["sms_events"] = len(gw(g, "EVENT"))
    if name in CALL_CASES:
        out["call_refs"] = len({f.get("ref") for f in gw(g, "CALL")})
    return out


def privacy(paths, stamp):
    """Counts, per file, the lines that look like a phone number (or hold SC_TEST_LINE's last 7 digits).

    A line counts when PHONE_LIKE finds a run of 7+ digits in it. The run's own capture STAMP is not a phone number:
    when STAMP has capture-lt1.sh's form YYYYMMDD-HHMMSS (ASCII digits), the run log's (sim-control-*) "begins (capture
    STAMP," text, as the run scripts write it, is taken out of that line once, and the rest of that line counts on ANY
    run of 7+ digits (DIGIT_RUN: stricter than PHONE_LIKE, also after "=" or a hex letter). The stamp anywhere else, or
    joined to anything but "(capture " and ",", is counted as before. SC_TEST_LINE's last 7 digits are looked for in
    the whole, unmodified line."""
    digits = re.sub(r"[^0-9]", "", os.environ.get("SC_TEST_LINE", ""))
    tail = digits[-7:] if len(digits) >= 7 else None
    own = f" begins (capture {stamp}," if stamp and STAMP_FORM.fullmatch(stamp) else None
    hits = {}
    for p in paths:
        if not p.exists():
            continue
        run_log = p.name.startswith("sim-control-")
        n = 0
        for line in p.read_text(errors="replace").splitlines():
            relevant = "SC-CMD" in line or "SC-TEL" in line or "LK1 CMD" in line or run_log
            if not relevant:
                continue
            text = line.split(": ", 1)[-1] if "SC-" in line else line
            if own and run_log and own in text:
                text = text.replace(own, " begins (capture ,", 1)
                found = DIGIT_RUN.search(text)
            else:
                found = PHONE_LIKE.search(text)
            if found or (tail and tail in line):
                n += 1
        hits[p.name] = n
    return hits, tail is not None


def report(d, stamp):
    d = Path(d)
    act_path, gw_path, ios_path = d / f"sim-control-{stamp}.log", d / f"sim-cmd-android-{stamp}.log", d / f"lt1-ios-{stamp}.log"
    g_all = read(gw_path, AND, tagged=True)
    i_all = []
    if ios_path.exists():
        for line in ios_path.read_text(errors="replace").splitlines():
            if m := IOS.match(line):
                ev, f = fields(m.group(4))
                # "CMD op=… kind=…": the event is the first word after CMD ("op=…" has no event name: "op").
                if "=" in ev:
                    k, v = ev.split("=", 1)
                    f = {k: v, **f}
                    ev = k
                i_all.append((secs(*m.groups()[:3]), None, ev, f))
    starts, ends, persons, skipped = {}, {}, {}, set()
    for line in act_path.read_text(errors="replace").splitlines() if act_path.exists() else []:
        m = ACT.match(line)
        if not m:
            continue
        t, x = secs(*m.groups()[:3]), m.group(4)
        if s := START.match(x):
            starts[s.group(1)] = t
        elif s := END.match(x):
            ends[s.group(1)] = t
        elif s := PERSON.match(x):
            persons.setdefault(s.group(1), {})[s.group(2)] = s.group(3)
        elif s := SKIPPED.match(x):
            skipped.add(s.group(1))
    report = {"stamp": stamp, "cases": {}}
    worst_fail = False
    for name in ["C0", "S1", "X1", "X2", "S2", "C1", "C2", "C3", "C4", "C5", "E1"]:
        if name == "E1":
            report["cases"][name] = {"status": "HOST_ONLY", "note": "never dialled on a phone; host tests only"}
            continue
        if name not in starts or name in skipped:
            report["cases"][name] = {"status": "NOT_RUN"}
            continue
        t0, t1 = starts[name], ends.get(name, float("inf"))
        g = [x for x in g_all if t0 <= x[0] <= t1]
        i = [x for x in i_all if t0 <= x[0] <= t1]
        checks, info, conditional = case(name, g, i, persons.get(name, {}))
        status = verdict(checks, conditional)
        worst_fail |= status == "FAIL"
        report["cases"][name] = {"status": status, "checks": checks, **info, **attempts(name, g),
                                 "gateway_lines": len(g), "iphone_lines": len(i)}
    hits, exact = privacy([act_path, gw_path, ios_path], stamp)
    clean = not any(hits.values())
    report["privacy"] = {"phone_like_lines": hits, "consenting_line_checked": exact, "clean": clean}
    report["result"] = "FAIL" if worst_fail or not clean else "PASS (cases above; NOT_RUN and HOST_ONLY are not evidence)"
    return report


# ---------------------------------------------------------------- self test (synthetic lines only)
# Real formats, fictional values: `logcat -v time` lines with the tag padded to 8 characters (as on the phones) and
# unpadded; idevicesyslog lines with and without the image name; op ids, call refs, the line tag and the stamp are
# made up. The only number is the fictional +1 202 555 0123 (NANP 555-01xx is reserved for fiction).

_STAMP = "20261201-090000"
_FICTIONAL = "+1 202 555 0123"
_OP = {
    "S1": "5e1d0a0bc0dec0dec0dec0dec0dec0de", "S1b": "5e1d0b0bc0dec0dec0dec0dec0dec0de",
    "X2": "57a1e0aabeadbeadbeadbeadbeadbead",
    "C1": "dea1ca11f00df00df00df00df00df00d", "C1e": "e0dca11af00df00df00df00df00df00d",
    "C1b": "dea1ca1bf00df00df00df00df00df00d", "C1f": "e0dca1bff00df00df00df00df00df00d",
    "C2": "dea1ca12beefbeefbeefbeefbeefbeef", "C2e": "e0dca12abeefbeefbeefbeefbeefbeef",
    "C3a": "a05ec0a3cafecafecafecafecafecafe", "C3h": "b01dc0a3cafecafecafecafecafecafe",
    "C3u": "ab01dc03cafecafecafecafecafecafe", "C3d": "d7cfc0a3cafecafecafecafecafecafe",
    "C3e": "e0dc0ca3cafecafecafecafecafecafe", "C4": "4e1ec7c4facefacefacefacefaceface",
}
_IOS_STATUS = {"CONNECTING": "connecting", "DIALING": "dialing", "ACTIVE": "active", "HELD": "held",
               "ENDING": "ending", "ENDED": "ended", "RINGING_IN": "ringingIn"}


def _t(s):
    """Seconds after 09:00:00 -> HH:MM:SS.mmm."""
    s += 9 * 3600
    return "%02d:%02d:%06.3f" % (s // 3600, s % 3600 // 60, s % 60)


def _gw_line(s, tag, text, padded=True):
    return f"12-01 {_t(s)} I/{tag:<8}( 4321): {text}" if padded else f"12-01 {_t(s)} I/{tag}( 4321): {text}"


def _ios_line(s, text, image=True):
    proc = "SimCompanion(SimCompanion.debug.dylib)[101]" if image else "SimCompanion[101]"
    return f"Dec  1 {_t(s)}000 {proc} <Notice>: LK1 CMD {text}"


def _write_run(d, entries, stamp=_STAMP, padded=True, image=True):
    """entries: ("A", s, text) run log, ("G", s, tag, text) gateway, ("I", s, text) iPhone. Writes the three logs."""
    d = Path(d)
    act = [f"{_t(e[1])} {e[2]}" for e in sorted((e for e in entries if e[0] == "A"), key=lambda e: e[1])]
    gwl = ["--------- beginning of main"] + [_gw_line(e[1], e[2], e[3], padded)
                                            for e in sorted((e for e in entries if e[0] == "G"), key=lambda e: e[1])]
    ios = [_ios_line(e[1], e[2], image) for e in sorted((e for e in entries if e[0] == "I"), key=lambda e: e[1])]
    (d / f"sim-control-{stamp}.log").write_text("\n".join(act) + "\n")
    (d / f"sim-cmd-android-{stamp}.log").write_text("\n".join(gwl) + "\n")
    (d / f"lt1-ios-{stamp}.log").write_text("\n".join(ios) + "\n")
    return d


def _op(E, s, op, kind, opkind, ios_kind, state="SUBMITTED", done=True):
    """One command from the iPhone as the gateway and the iPhone log it (COMMAND, UPDATE SUBMITTED, UPDATE COMPLETED)."""
    E.append(("I", s - 0.1, f"op={op[:8]} kind={ios_kind} phase=sending rev=0 dup=false issue=-"))
    E.append(("G", s, "SC-TEL", f"CALL_COMMAND op={op} kind={kind} state={state} refusal=- replayed=false"))
    E.append(("G", s + 0.001, "SC-CMD", f"COMMAND op={op} kind={kind} state={state} refusal=- replayed=false fresh=true"))
    if state == "SUBMITTED":
        E.append(("G", s + 0.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_{opkind} state=OPERATION_STATE_SUBMITTED "
                                           "rev=192 dup=false error=ERROR_CODE_UNSPECIFIED"))
        E.append(("I", s + 0.02, f"op={op[:8]} kind={ios_kind} phase=submitted rev=192 dup=false issue=-"))
    if done:
        E.append(("G", s + 0.5, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_{opkind} state=OPERATION_STATE_COMPLETED "
                                          "rev=320 dup=false error=ERROR_CODE_UNSPECIFIED"))
        E.append(("I", s + 0.51, f"op={op[:8]} kind={ios_kind} phase=completed rev=320 dup=false issue=-"))


def _call(E, s, ref, status, actions=1):
    E.append(("G", s, "SC-CMD", f"CALL ref={ref} status=CALL_STATUS_{status} rev=1 actions={actions}"))
    E.append(("I", s + 0.01, f"call ref={ref} status={_IOS_STATUS[status]} rev=1 actions={actions}"))


def _dial(E, s, op, ref, end_op=None, active=True):
    """An outgoing call: dial, CONNECTING, DIALING, ACTIVE; ended from the iPhone (end_op) or by the other side."""
    _op(E, s, op, "CALL_PLACE", "CALL_DIAL", "callDial")
    _call(E, s + 0.2, ref, "CONNECTING")
    _call(E, s + 0.6, ref, "DIALING")
    if active:
        _call(E, s + 5, ref, "ACTIVE", 3)
    if end_op:
        _op(E, s + 15, end_op, "CALL_END", "CALL_END", "callEnd")
        _call(E, s + 15.02, ref, "ENDING", 0)
    _call(E, s + 16, ref, "ENDED", 0)


def _fixture():
    """A run of every case in which each case PASSes (the case table of SIM-CONTROL-1.md section 4)."""
    E = []

    def act(s, x):
        E.append(("A", s, x))

    def gw_(s, tag, x):
        E.append(("G", s, tag, x))

    def io(s, x):
        E.append(("I", s, x))

    act(0, f"SIM-CONTROL-1 begins (capture {_STAMP}, consenting line tag (keyed) 0a1b-2c3d, "
           "cases C0 S1 X1 X2 S2 C1 C2 C3 C4 C5 E1)")
    act(0.2, "gateway screen: isKeyguardShowing=false")
    act(0.3, "gateway holds the dialer role: yes")
    # C0
    act(1, "C0 start")
    gw_(5, "SC-CMD", "STATUS sims=1 features=8 roles=1")
    io(5.1, "status sims=1 features=[1, 2, 3, 7, 8, 9] roles=1")
    act(8, "C0 step done: iPhone: LK1 session tab > Command test (development) > Refresh status.")
    act(13, "C0 end")
    # S1: one SMS, SUBMITTED, SENT_REPORTED (no delivery report: not a failure)
    op = _OP["S1"]
    act(60, "S1 start")
    io(69.9, f"op={op[:8]} kind=smsSend phase=sending rev=0 dup=false issue=-")
    gw_(70, "SC-TEL", f"SMS_SUBMIT op={op} state=SUBMITTED refusal=- replayed=false")
    gw_(70.001, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=SUBMITTED refusal=- replayed=false fresh=true")
    gw_(70.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_SUBMITTED rev=192 "
                         "dup=false error=ERROR_CODE_UNSPECIFIED")
    io(70.02, f"op={op[:8]} kind=smsSend phase=submitted rev=192 dup=false issue=-")
    gw_(71.3, "SC-TEL", "SMS_OBSERVED count=1")
    gw_(72, "SC-TEL", f"SMS_RESULT op={op} state=SENT_REPORTED")
    gw_(72.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_SENT_REPORTED rev=321 "
                         "dup=false error=ERROR_CODE_UNSPECIFIED")
    io(72.02, f"op={op[:8]} kind=smsSend phase=sent_reported rev=321 dup=false issue=-")
    act(75, "S1 step done: iPhone: type the consenting line's number and a short made-up text (no personal content), "
            "tap 'Send SMS once'.")
    act(75.1, "S1 waiting 60 s for the gateway's answers")
    act(140, "S1 person received_one=yes")
    act(140.1, "S1 end")
    # X1: the same operation again
    act(150, "X1 start")
    io(160, f"debug resend op={op[:8]} sent=true")
    gw_(160.1, "SC-TEL", f"SMS_SUBMIT op={op} state=SENT_REPORTED refusal=- replayed=true")
    gw_(160.101, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=SENT_REPORTED refusal=- replayed=true fresh=true")
    gw_(160.11, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_SENT_REPORTED rev=321 "
                          "dup=true error=ERROR_CODE_UNSPECIFIED")
    io(160.12, f"op={op[:8]} kind=smsSend phase=sent_reported rev=321 dup=true issue=-")
    act(170, "X1 person still_one=yes")
    act(170.1, "X1 end")
    # X2: a stale command
    op = _OP["X2"]
    act(200, "X2 start")
    io(209.9, f"op={op[:8]} kind=smsSend phase=sending rev=0 dup=false issue=-")
    gw_(210, "SC-TEL", f"SMS_SUBMIT op={op} state=REFUSED refusal=STALE_COMMAND replayed=false")
    gw_(210.001, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=REFUSED refusal=STALE_COMMAND replayed=false fresh=false")
    gw_(210.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_REFUSED rev=128 "
                          "dup=false error=ERROR_CODE_COMMAND_EXPIRED")
    io(210.02, f"op={op[:8]} kind=smsSend phase=refused rev=128 dup=false issue=command_expired")
    act(230, "X2 person none_received=yes")
    act(230.1, "X2 end")
    # S2: an incoming SMS
    act(250, "S2 start")
    gw_(260, "SC-TEL", "SMS_OBSERVED count=1")
    gw_(260.001, "SC-CMD", "EVENT seq=2")
    io(260.03, "sms_event seq=2 kind=received")
    act(280, "S2 person iphone_shows=yes")
    act(280.1, "S2 end")
    # C1: dial, answered, END from the iPhone
    act(300, "C1 start")
    _dial(E, 310, _OP["C1"], "ca11e0c1", end_op=_OP["C1e"])
    act(340, "C1 person ended_both=yes")
    act(340.1, "C1 end")
    # C2: dial, answered, ended by the participant (no END command)
    act(400, "C2 start")
    _dial(E, 410, _OP["C2"], "ca11e0c2")
    act(440, "C2 person ended_both=yes")
    act(440.1, "C2 end")
    # C3: incoming, ANSWER, HOLD, UNHOLD, DTMF, END
    act(500, "C3 start")
    gw_(505, "SC-TEL", "CALL_SCREENED reject=false")
    _call(E, 505.2, "ca11e0c3", "RINGING_IN", 3)
    _op(E, 510, _OP["C3a"], "CALL_ANSWER", "CALL_ANSWER", "callAnswer")
    _call(E, 510.4, "ca11e0c3", "ACTIVE", 3)
    _op(E, 520, _OP["C3h"], "CALL_HOLD", "CALL_HOLD", "callHold")
    _call(E, 520.4, "ca11e0c3", "HELD", 2)
    _op(E, 530, _OP["C3u"], "CALL_UNHOLD", "CALL_UNHOLD", "callUnhold")
    _call(E, 530.4, "ca11e0c3", "ACTIVE", 3)
    _op(E, 540, _OP["C3d"], "CALL_DTMF", "CALL_DTMF", "callDtmf", state="COMPLETED")
    _op(E, 550, _OP["C3e"], "CALL_END", "CALL_END", "callEnd")
    _call(E, 550.02, "ca11e0c3", "ENDING", 0)
    _call(E, 551, "ca11e0c3", "ENDED", 0)
    act(560, "C3 step done: Participant: call the gateway's SIM. iPhone: tap ANSWER, then HOLD, UNHOLD, 'DTMF 1', END "
             "(wait a few s between).")
    act(570, "C3 person heard_tone=yes")
    act(570.1, "C3 end")
    # C4: incoming, REJECT
    act(600, "C4 start")
    _call(E, 605, "ca11e0c4", "RINGING_IN", 3)
    _op(E, 607, _OP["C4"], "CALL_REJECT", "CALL_REJECT", "callReject")
    _call(E, 607.3, "ca11e0c4", "ENDED", 0)
    act(620, "C4 person rejected=yes")
    act(620.1, "C4 end")
    # C5: missed
    act(700, "C5 start")
    _call(E, 705, "ca11e0c5", "RINGING_IN", 3)
    _call(E, 720, "ca11e0c5", "ENDED", 0)
    gw_(720.005, "SC-CMD", "MISSED ref=ca11e0c5")
    gw_(720.2, "SC-TEL", "MISSED_CALLS count=1")
    io(720.02, "missed ref=ca11e0c5")
    act(735, "C5 end")
    act(740, "E1 start")
    act(740.05, "E1 HOST_ONLY: never dialled on a phone (CommandRouterTest.anEmergencyNumberIsRefusedWithoutDialing)")
    act(740.1, "E1 end")
    act(741, "SIM-CONTROL-1 ends")
    return E


def _without(E, *subs):
    """E without the entries whose text holds every given substring."""
    return [e for e in E if not all(x in e[-1] for x in subs)]


def _swap(E, old, new):
    return [e[:-1] + (e[-1].replace(old, new),) for e in E]


def _run(E, **kw):
    with tempfile.TemporaryDirectory() as d:
        return report(_write_run(d, E, **kw), kw.get("stamp", _STAMP))


def _env(value):
    """Set (or with None: remove) SC_TEST_LINE; returns the old value for _env(old)."""
    old = os.environ.get("SC_TEST_LINE")
    if value is None:
        os.environ.pop("SC_TEST_LINE", None)
    else:
        os.environ["SC_TEST_LINE"] = value
    return old


def _expect(r, name, status, failing=()):
    c = r["cases"][name]
    assert c["status"] == status, (name, status, c)
    got = sorted(k for k, v in c.get("checks", {}).items() if not v)
    assert got == sorted(failing), (name, got, sorted(failing))


def _self_test_parsing():
    good = [_gw_line(1, "SC-CMD", "STATUS sims=1"), _gw_line(1, "SC-TEL", "SMS_OBSERVED count=1"),
            _gw_line(1, "SC-CMD", "STATUS sims=1", padded=False), "12-01 09:00:01.000 W/SC-TEL (12345): CALL_SCREENED x=1"]
    assert "I/SC-CMD  ( 4321): " in good[0] and "I/SC-CMD( 4321): " in good[2], good  # the two real forms
    for line in good:
        assert AND.match(line), line
    # Nothing looser than the whitespace before "(": the priority letter, the exact tags and the pid digits stay.
    for line in ["12-01 09:00:01.000 I/SC-CMDX ( 4321): STATUS sims=1", "12-01 09:00:01.000 I/SC-CM  ( 4321): STATUS sims=1",
                 "12-01 09:00:01.000 I/SCLinkTest( 4321): STATUS sims=1", "12-01 09:00:01.000 SC-CMD  ( 4321): STATUS sims=1",
                 "12-01 09:00:01.000 I/SC-CMD  (abcd): STATUS sims=1", "12-01 09:00:01.000 I/SC-CMD  ( 4321) STATUS sims=1",
                 "12-01 09:00:01.000 I/SC-CMD  ( 4321: STATUS sims=1", "12-01 09:00:01.000 I/SC-CMD  (): STATUS sims=1",
                 "12-01 09:00:01 I/SC-CMD  ( 4321): STATUS sims=1"]:
        assert not AND.match(line), line
    for line in [_ios_line(1, "status sims=1"), _ios_line(1, "status sims=1", image=False)]:
        assert IOS.match(line), line


def _self_test_cases():
    old = _env(None)
    try:
        E = _fixture()
        n_gw = sum(1 for e in E if e[0] == "G")
        r = _run(E)
        for name in ["C0", "S1", "X1", "X2", "S2", "C1", "C2", "C3", "C4", "C5"]:
            _expect(r, name, "PASS")
            assert r["cases"][name]["gateway_lines"] > 0 and r["cases"][name]["iphone_lines"] > 0, (name, r["cases"][name])
        assert r["cases"]["E1"]["status"] == "HOST_ONLY", r["cases"]["E1"]
        assert r["result"].startswith("PASS") and r["privacy"]["clean"], r
        assert r["privacy"]["consenting_line_checked"] is False, r["privacy"]
        assert r["cases"]["S1"]["delivery_report"].startswith("not reported"), r["cases"]["S1"]
        # Information on attempts (never a check).
        assert r["cases"]["S1"]["fresh_commands"] == {"SMS_SEND": 1} and r["cases"]["S1"]["sms_submitted"] == 1, r["cases"]["S1"]
        assert r["cases"]["X1"]["fresh_commands"] == {} and r["cases"]["X1"]["sms_submitted"] == 0, r["cases"]["X1"]
        assert r["cases"]["X2"]["fresh_commands"] == {} and r["cases"]["X2"]["sms_submitted"] == 0, r["cases"]["X2"]
        # X2's own new operation is stale (fresh=false): it shows in stale_commands, and only there.
        assert r["cases"]["X2"]["stale_commands"] == {"SMS_SEND": 1}, r["cases"]["X2"]
        assert all(r["cases"][n]["stale_commands"] == {} for n in SMS_CASES + CALL_CASES if n != "X2"), r["cases"]
        assert r["cases"]["S2"]["sms_events"] == 1 and r["cases"]["S2"]["fresh_commands"] == {}, r["cases"]["S2"]
        assert r["cases"]["S2"]["iphone_sms_event_kinds"] == ["received"], r["cases"]["S2"]
        assert r["cases"]["C3"]["hold_refusals"] == ["-"] and r["cases"]["C3"]["unhold_refusals"] == ["-"], r["cases"]["C3"]
        assert r["cases"]["C1"]["fresh_commands"] == {"CALL_END": 1, "CALL_PLACE": 1} and r["cases"]["C1"]["call_refs"] == 1
        assert r["cases"]["C3"]["fresh_commands"] == {"CALL_ANSWER": 1, "CALL_DTMF": 1, "CALL_END": 1, "CALL_HOLD": 1,
                                                       "CALL_UNHOLD": 1}, r["cases"]["C3"]
        assert r["cases"]["C5"]["fresh_commands"] == {} and r["cases"]["C5"]["call_refs"] == 1, r["cases"]["C5"]
        assert "fresh_commands" not in r["cases"]["C0"] and "call_refs" not in r["cases"]["S1"], r["cases"]
        # The unpadded tag and the iPhone line without the image name read the same.
        r2 = _run(E, padded=False, image=False)
        assert {k: v for k, v in r2.items()} == r, (r2, r)
        assert sum(c.get("gateway_lines", 0) for c in r["cases"].values()) == n_gw, (n_gw, r)

        # Each case FAILs when a line it needs is missing (or a person says no); the other cases stay PASS.
        fails = [
            ("C0", _without(E, "STATUS sims=1"), ["gateway: device_status with >= 1 SIM"]),
            ("C0", _without(E, "status sims=1 features=[1"), ["iPhone: status with >= 1 SIM"]),
            ("S1", _without(E, "SMS_SUBMIT", "state=SUBMITTED"), ["gateway: submitted once (SC-TEL)"]),
            ("S1", _without(E, "OPERATION_STATE_SENT_REPORTED", "dup=false"), ["gateway: SENT_REPORTED sent to the iPhone"]),
            ("S1", _without(E, "phase=sent_reported", "dup=false"), ["iPhone: sent_reported or delivery_reported"]),
            ("S1", _swap(E, "received_one=yes", "received_one=no"), ["participant: exactly one message"]),
            ("X1", _without(E, "dup=true error="), ["gateway: duplicate update sent"]),
            ("X1", _without(E, "replayed=true fresh=true"), ["gateway: answered as a replay"]),
            ("X1", _without(E, "debug resend"), ["iPhone: the debug resend was sent"]),
            ("X2", _without(E, "refusal=STALE_COMMAND replayed=false fresh=false"),
             ["gateway: refused as stale", "gateway: REFUSED COMMAND_EXPIRED sent", "iPhone: refused, command_expired"]),
            ("X2", _without(E, "issue=command_expired"), ["iPhone: refused, command_expired"]),
            ("S2", _without(E, "EVENT seq=2"), ["gateway: sms event sent"]),
            ("S2", _without(E, "sms_event seq=2"), ["iPhone: sms_event received"]),
            ("C1", _without(E, "op=e0dca11a", "OPERATION_STATE_COMPLETED"), ["gateway: END from the iPhone completed"]),
            ("C1", _without(E, "ref=ca11e0c1 status=CALL_STATUS_ACTIVE"), ["gateway: call ACTIVE observed"]),
            ("C1", _swap(E, "C1 person ended_both=yes", "C1 person ended_both=no"), ["persons: connected and ended on both"]),
            ("C2", _without(E, "ref=ca11e0c2 status=CALL_STATUS_ENDED"), ["gateway: call ENDED observed"]),
            ("C2", _without(E, "op=dea1ca12", "OPERATION_STATE_COMPLETED"), ["gateway: dial completed (call observed)"]),
            ("C3", _without(E, "op=d7cfc0a3", "OPERATION_STATE_COMPLETED"), ["gateway: DTMF completed"]),
            ("C3", _without(E, "ref=ca11e0c3 status=CALL_STATUS_RINGING_IN"), ["gateway: RINGING_IN observed"]),
            ("C4", _without(E, "op=4e1ec7c4", "OPERATION_STATE_COMPLETED"), ["gateway: REJECT completed"]),
            ("C4", _swap(E, "rejected=yes", "rejected=no"), ["participant: rejected"]),
            ("C5", _without(E, "missed ref=ca11e0c5"), ["iPhone: missed call received"]),
            ("C5", _without(E, "MISSED ref="), ["gateway: missed call sent"]),
            # One variant for each check that the variants above do not fail on its own or in a set.
            ("X1", E + [("G", 161, "SC-TEL", f"SMS_SUBMIT op={_OP['S1b']} state=SUBMITTED refusal=- replayed=false")],
             ["gateway: nothing submitted (SC-TEL)"]),
            ("X1", _swap(E, "still_one=yes", "still_one=no"), ["participant: still one message"]),
            ("X2", E + [("G", 211, "SC-TEL", f"SMS_SUBMIT op={_OP['X2']} state=SUBMITTED refusal=- replayed=false")],
             ["gateway: nothing submitted (SC-TEL)"]),
            ("X2", _without(E, "error=ERROR_CODE_COMMAND_EXPIRED"), ["gateway: REFUSED COMMAND_EXPIRED sent"]),
            ("X2", _swap(E, "none_received=yes", "none_received=no"), ["participant: nothing received"]),
            ("S2", _swap(E, "iphone_shows=yes", "iphone_shows=no"), ["owner: shown on the iPhone"]),
            ("C1", _without(E, "op=dea1ca11", "OPERATION_STATE_COMPLETED"), ["gateway: dial completed (call observed)"]),
            ("C1", _without(E, "ref=ca11e0c1 status=CALL_STATUS_ENDED"), ["gateway: call ENDED observed"]),
            ("C2", _without(E, "ref=ca11e0c2 status=CALL_STATUS_ACTIVE"), ["gateway: call ACTIVE observed"]),
            ("C2", _swap(E, "C2 person ended_both=yes", "C2 person ended_both=no"), ["persons: connected and ended on both"]),
            ("C3", _without(E, "op=a05ec0a3", "OPERATION_STATE_COMPLETED"), ["gateway: ANSWER completed"]),
            ("C3", _without(E, "op=e0dc0ca3", "OPERATION_STATE_COMPLETED"), ["gateway: END completed"]),
            ("C4", _without(E, "ref=ca11e0c4 status=CALL_STATUS_RINGING_IN"), ["gateway: RINGING_IN observed"]),
            ("C4", _without(E, "ref=ca11e0c4 status=CALL_STATUS_ENDED"), ["gateway: call ENDED observed"]),
        ]
        # C2 with an END from the iPhone is not C2.
        c2_end = E + [("G", 425, "SC-CMD", f"COMMAND op={_OP['C2e']} kind=CALL_END state=SUBMITTED refusal=- replayed=false "
                                           "fresh=true"),
                      ("G", 425.5, "SC-CMD", f"UPDATE op={_OP['C2e'][:8]} kind=OPERATION_KIND_CALL_END "
                                             "state=OPERATION_STATE_COMPLETED rev=320 dup=false error=ERROR_CODE_UNSPECIFIED")]
        fails.append(("C2", c2_end, ["no END command from the iPhone"]))
        # S1 sent twice (two taps, two operations): one SMS command is required; the info shows two.
        op2 = _OP["S1b"]
        s1_twice = E + [("G", 80, "SC-TEL", f"SMS_SUBMIT op={op2} state=SUBMITTED refusal=- replayed=false"),
                        ("G", 80.001, "SC-CMD", f"COMMAND op={op2} kind=SMS_SEND state=SUBMITTED refusal=- replayed=false "
                                                "fresh=true")]
        fails.append(("S1", s1_twice, ["gateway: one SMS command, fresh, not a replay", "gateway: submitted once (SC-TEL)"]))
        for name, variant, failing in fails:
            rv = _run(variant)
            _expect(rv, name, "FAIL", failing)
            assert rv["result"] == "FAIL", (name, failing, rv["result"])
            for other in ["C0", "S1", "X1", "X2", "S2", "C1", "C2", "C3", "C4", "C5"]:
                if other != name:
                    _expect(rv, other, "PASS")
        rv = _run(s1_twice)
        assert rv["cases"]["S1"]["fresh_commands"] == {"SMS_SEND": 2} and rv["cases"]["S1"]["sms_submitted"] == 2, rv["cases"]["S1"]
        # A second stale X2 tap (a second new operation, refused as stale): the checks are unchanged, stale_commands
        # shows both.
        x2_twice = E + [("G", 215, "SC-CMD", "COMMAND op=57a1e0bbbeadbeadbeadbeadbeadbead kind=SMS_SEND state=REFUSED "
                                             "refusal=STALE_COMMAND replayed=false fresh=false")]
        rv = _run(x2_twice)
        _expect(rv, "X2", "PASS")
        assert rv["cases"]["X2"]["stale_commands"] == {"SMS_SEND": 2} and rv["cases"]["X2"]["fresh_commands"] == {}, rv["cases"]["X2"]

        # C1 dialled twice (the first call not answered, ended from the iPhone; a second dial): the checks are unchanged
        # (PASS), the information shows both attempts.
        c1_twice = [e for e in E if not (300 < e[1] < 340)]
        _dial(c1_twice, 305, _OP["C1b"], "ca11e0b1", end_op=_OP["C1f"], active=False)
        _dial(c1_twice, 322, _OP["C1"], "ca11e0c1", end_op=_OP["C1e"])
        rv = _run(c1_twice)
        _expect(rv, "C1", "PASS")
        c1 = rv["cases"]["C1"]
        assert c1["fresh_commands"] == {"CALL_END": 2, "CALL_PLACE": 2} and c1["call_refs"] == 2, c1

        # C3: HOLD/UNHOLD refused by the gateway with ACTION_NOT_SUPPORTED (the call does not offer the action) is
        # CONDITIONAL, not a failed run; HOLD/UNHOLD not completed for any other reason (never sent, FAILED, refused
        # otherwise), or anything else missing, is a FAIL (the case table, SIM-CONTROL-1.md section 4). The refusal in
        # the gateway's real form: COMMAND state=REFUSED refusal=ACTION_NOT_SUPPORTED, no SUBMITTED update, an update
        # REFUSED with ERROR_CODE_UNSUPPORTED_CAPABILITY (WireMapping.errorFor), the iPhone at refused/unsupported, and
        # for HOLD no HELD state.
        def refused(E2, op):
            kind, ios_kind = ("CALL_HOLD", "callHold") if op == _OP["C3h"] else ("CALL_UNHOLD", "callUnhold")
            out = []
            for e in E2:
                t = e[-1]
                if f"op={op} " in t:  # SC-TEL CALL_COMMAND and SC-CMD COMMAND
                    t = t.replace("state=SUBMITTED refusal=-", "state=REFUSED refusal=ACTION_NOT_SUPPORTED")
                elif t.startswith(f"UPDATE op={op[:8]} ") or t.startswith(f"op={op[:8]} "):
                    if "STATE_SUBMITTED" in t or "phase=submitted" in t:
                        continue
                    if "STATE_COMPLETED" in t:
                        t = (f"UPDATE op={op[:8]} kind=OPERATION_KIND_{kind} state=OPERATION_STATE_REFUSED rev=128 "
                             "dup=false error=ERROR_CODE_UNSUPPORTED_CAPABILITY")
                    elif "phase=completed" in t:
                        t = f"op={op[:8]} kind={ios_kind} phase=refused rev=128 dup=false issue=unsupported"
                elif kind == "CALL_HOLD" and ("CALL_STATUS_HELD" in t or "status=held" in t):
                    continue
                out.append(e[:-1] + (t,))
            assert out != E2, op
            return out
        both = refused(refused(E, _OP["C3h"]), _OP["C3u"])
        rv = _run(both)
        conds = [("C3", ["gateway: HOLD completed", "gateway: UNHOLD completed"]), ("C3", ["gateway: HOLD completed"])]
        _expect(rv, "C3", "CONDITIONAL", conds[0][1])
        c3 = rv["cases"]["C3"]
        assert c3["hold"] == ["REFUSED"] and c3["unhold"] == ["REFUSED"] and "HELD" not in c3["call_statuses"], c3
        assert c3["hold_refusals"] == ["ACTION_NOT_SUPPORTED"] and c3["unhold_refusals"] == ["ACTION_NOT_SUPPORTED"], c3
        assert rv["result"].startswith("PASS"), rv["result"]
        _expect(_run(refused(E, _OP["C3h"])), "C3", "CONDITIONAL", conds[1][1])
        # Not refused with ACTION_NOT_SUPPORTED: never sent, FAILED, or refused for another reason is a FAIL.
        never = [e for e in E if not any(x in e[-1] for x in ("CALL_HOLD", "callHold", "CALL_UNHOLD", "callUnhold",
                                                                "CALL_STATUS_HELD", "status=held"))]
        rv = _run(never)
        _expect(rv, "C3", "FAIL", ["gateway: HOLD completed", "gateway: UNHOLD completed"])
        assert rv["result"] == "FAIL", rv["result"]
        failed = _swap(E, f"UPDATE op={_OP['C3h'][:8]} kind=OPERATION_KIND_CALL_HOLD state=OPERATION_STATE_COMPLETED "
                          "rev=320 dup=false error=ERROR_CODE_UNSPECIFIED",
                       f"UPDATE op={_OP['C3h'][:8]} kind=OPERATION_KIND_CALL_HOLD state=OPERATION_STATE_FAILED "
                       "rev=384 dup=false error=ERROR_CODE_CARRIER_REJECTED")
        _expect(_run(failed), "C3", "FAIL", ["gateway: HOLD completed"])
        other = _swap(refused(E, _OP["C3h"]), "refusal=ACTION_NOT_SUPPORTED", "refusal=CALL_ENDED")
        _expect(_run(other), "C3", "FAIL", ["gateway: HOLD completed"])
        # S2 needs an sms_event of kind received on the iPhone (a changed or removed message is not the incoming SMS).
        for kind in ("changed", "removed"):
            _expect(_run(_swap(E, "sms_event seq=2 kind=received", f"sms_event seq=2 kind={kind}")), "S2", "FAIL",
                    ["iPhone: sms_event received"])
        _expect(_run(_without(both, "op=d7cfc0a3", "OPERATION_STATE_COMPLETED")), "C3", "FAIL",
                ["gateway: HOLD completed", "gateway: UNHOLD completed", "gateway: DTMF completed"])
        _expect(_run(_without(refused(E, _OP["C3h"]), "op=e0dc0ca3", "OPERATION_STATE_COMPLETED")), "C3", "FAIL",
                ["gateway: HOLD completed", "gateway: END completed"])

        # A skipped case and a case without its start line are NOT_RUN (not evidence, not a failure).
        rv = _run(E + [("A", 405, "C2 skipped by the person")])
        assert rv["cases"]["C2"] == {"status": "NOT_RUN"} and rv["result"].startswith("PASS"), rv["cases"]["C2"]
        rv = _run(_without(E, "C4 start"))
        assert rv["cases"]["C4"] == {"status": "NOT_RUN"}, rv["cases"]["C4"]

        # Every check of every case is the failing check of at least one variant above (FAIL, or CONDITIONAL where the
        # report allows it), with the exact failing set: a check loosened to always hold changes that set and is caught.
        # A check added without a variant fails here.
        covered = {(name, k) for name, _, failing in fails for k in failing} | {(n, k) for n, ks in conds for k in ks}
        every = {(name, k) for name, c in r["cases"].items() for k in c.get("checks", {})}
        assert covered == every, ("checks without a variant", sorted(every - covered), sorted(covered - every))
    finally:
        _env(old)


def _self_test_privacy():
    old = _env(None)
    try:
        E = _fixture()
        begins = [e for e in E if e[0] == "A" and "begins" in e[2]][0]
        with tempfile.TemporaryDirectory() as d:
            p = _write_run(d, E)
            act = p / f"sim-control-{_STAMP}.log"
            assert privacy([act], _STAMP)[0] == {act.name: 0}
            assert privacy([act], None)[0] == {act.name: 1}  # without the stamp the begins line's date counts

        def act_hits(line, stamp=_STAMP):
            with tempfile.TemporaryDirectory() as d:
                p = _write_run(d, [e for e in E if e is not begins] + [("A", 0, line)], stamp=_STAMP)
                return privacy([p / f"sim-control-{_STAMP}.log"], stamp)[0][f"sim-control-{_STAMP}.log"]

        b = begins[2]
        assert act_hits(b) == 0
        # The line's tag (sim-control-run.sh line_hash: 8 hex digits in two groups of four) is never a run of 7 digits,
        # also when all its digits are decimal; its withheld form in imported evidence, and the older unsalted "sha256"
        # field's, holds no digit. The same 8 digits in one run would count: the reason for the two groups.
        for tag in ["tag (keyed) 1234-5678", "tag (keyed) <withheld>", "sha256 <withheld>", "sha256 0a1b2c3d"]:
            assert act_hits(b.replace("tag (keyed) 0a1b-2c3d", tag)) == 0, tag
        assert act_hits(b.replace("tag (keyed) 0a1b-2c3d", "tag (keyed) 12345678")) == 1
        # A 7+ digit number on the stamp's line is still a hit: apart, joined to the stamp on either side (also by a
        # dash, or in another digit script), a second stamp-like run that is not the run's own; and, the stamp being
        # out, any run of 7+ digits on that line: also after "=" or a hex letter, and exactly 7 digits.
        for line in [b + " 2025550123", b.replace(_STAMP, _STAMP + " +12025550123"), b.replace(_STAMP, _STAMP + "0123"),
                     b.replace(_STAMP, "55501" + _STAMP), b.replace(_STAMP, _STAMP + ", " + "20261130-235959"),
                     b.replace("consenting line", "line 2025550123 consenting line"),
                     b.replace(_STAMP, _STAMP + "-2025550123"), b.replace(_STAMP, "2025550123-" + _STAMP),
                     b.replace(_STAMP + ",", _STAMP + "\u06f0\u06f1\u06f2\u06f3,"),
                     b.replace(_STAMP + ",", _STAMP + ",\u0662\u0660\u0662\u0665\u0665\u0665\u0660\u0661\u0662\u0663"),
                     b.replace("cases", "x=2025550123 cases"), b.replace("cases", "a2025550123 cases"),
                     b.replace("cases", "x=5550123 cases"), b.replace("cases", "5550123 cases"), b + " tel-2025550123",
                     b + f" begins (capture {_STAMP}, again"]:
            assert act_hits(line) == 1, line
        # Only the run's own stamp, only in capture form (ASCII digits), is taken out.
        assert act_hits(b.replace(_STAMP, "2025550123"), stamp="2025550123") == 1
        other = "".join(chr(0x6f0 + int(c)) if c.isdigit() else c for c in _STAMP)  # the same stamp in other digits
        assert act_hits(b.replace(_STAMP, other), stamp=other) == 1
        assert act_hits(b.replace(_STAMP, "20261130-235959")) == 1  # a capture stamp, not this run's
        # Outside the begins line the scan is the phone-like one: exactly 7 digits and a dash-joined number count, and so
        # does the run's stamp itself (another run-log line, a gateway line, an iPhone line, even in the begins form).
        for line in ["C9 note 5550123", "C9 note tel-2025550123", f"C9 note {_STAMP}", f"C9 note (capture {_STAMP},"]:
            assert act_hits(line) == 1, line
        with tempfile.TemporaryDirectory() as d:
            E2 = E + [("G", 72.5, "SC-TEL", "SMS_RESULT op=5e1d0a0b state=SENT_REPORTED to +12025550123"),
                      ("I", 72.6, "op=5e1d0a0b note 2025550123"),
                      ("G", 72.7, "SC-CMD", f"NOTE begins (capture {_STAMP}, x"), ("I", 72.8, f"note {_STAMP}"),
                      ("G", 72.9, "SC-TEL", "NOTE 5550123"), ("I", 73, "note tel-2025550123")]
            p = _write_run(d, E2)
            r = report(p, _STAMP)
            assert r["privacy"]["phone_like_lines"] == {f"sim-control-{_STAMP}.log": 0, f"sim-cmd-android-{_STAMP}.log": 3,
                                                        f"lt1-ios-{_STAMP}.log": 3}, r["privacy"]
            assert r["privacy"]["clean"] is False and r["result"] == "FAIL", r["privacy"]
        # SC_TEST_LINE: its last 7 digits are looked for in the whole, unmodified line, including where the
        # phone-like search does not look (after "=") and inside the run's own stamp.
        _env(_FICTIONAL)
        with tempfile.TemporaryDirectory() as d:
            p = _write_run(d, E + [("G", 72.5, "SC-CMD", "SYNC dataset=SYNC_DATASET_SMS count=5550123")])
            r = report(p, _STAMP)
            assert r["privacy"]["consenting_line_checked"] is True, r["privacy"]
            assert r["privacy"]["phone_like_lines"][f"sim-cmd-android-{_STAMP}.log"] == 1, r["privacy"]
            assert r["result"] == "FAIL", r["result"]
        tail_stamp = "15550123-090000"  # a capture stamp of the right form that holds the fictional line's last 7 digits
        with tempfile.TemporaryDirectory() as d:
            p = _write_run(d, _swap(E, _STAMP, tail_stamp), stamp=tail_stamp)
            act = p / f"sim-control-{tail_stamp}.log"
            assert privacy([act], tail_stamp) == ({act.name: 1}, True)
            _env(None)
            assert privacy([act], tail_stamp) == ({act.name: 0}, False)
        _env(_FICTIONAL)
        r = _run(E)
        assert r["privacy"]["clean"] and r["privacy"]["consenting_line_checked"], r["privacy"]  # the fixture is clean
    finally:
        _env(old)


def _self_test():
    _self_test_parsing()
    _self_test_cases()
    _self_test_privacy()
    print("self-test: OK (logcat lines with the tag padded and unpadded, nothing looser; idevicesyslog lines with and "
          "without the image name; every case's PASS fixture; a FAIL for each case when a line it needs is missing or a "
          "person says no, with every check the failing one of some variant; S1 sent twice; X2 tapped twice and C1 "
          "dialled twice (PASS, attempts in the information); C3 CONDITIONAL only when HOLD/UNHOLD are refused with "
          "ACTION_NOT_SUPPORTED (the gateway's real form), FAIL when never sent or failed; S2 only kind=received; NOT_RUN; the privacy scan: the run's own "
          "stamp in the begins line not counted, nor the line tag in two groups of four or withheld, any other 7+ digit "
          "run on that line counted, the stamp elsewhere and phone-like runs counted, the SC_TEST_LINE digits found in "
          "the unmodified line; synthetic lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    r = report(sys.argv[1], sys.argv[2])
    print(json.dumps(r, indent=2))
    return 1 if r["result"] == "FAIL" else 0


if __name__ == "__main__":
    sys.exit(main())
