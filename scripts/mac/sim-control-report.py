#!/usr/bin/env python3
"""Check a SIM-CONTROL-1 run (sim-control-run.sh; docs/lab/SIM-CONTROL-1.md; WS-C).

Usage: sim-control-report.py LOG_DIR STAMP

Reads sim-control-STAMP.log (the run's actions and the persons' answers), sim-cmd-android-STAMP.log (gateway, tags
SC-CMD and SC-TEL) and lt1-ios-STAMP.log (iPhone, "LK1 CMD" lines). Each case runs from its "Cn start" line to its
"Cn end" line. Prints JSON: per case, what the gateway and the iPhone logged and whether each expectation held, with a
status word (PASS, FAIL, CONDITIONAL, NOT_RUN, HOST_ONLY); then a privacy scan of all three logs and an overall
result. Exit 0 when no case FAILED and the privacy scan is clean, 1 otherwise.

Gateway lines are read as `logcat -v time` writes them: a tag shorter than 8 characters is padded with spaces before
"(" ("I/SC-CMD  ( 7257): ..."); the unpadded form is read too. The SMS and call cases also report, as information only
(never a check), the new operations per command kind in the case window (fresh_commands), the SMS submitted
(sms_submitted) or observed (sms_events), and the distinct calls seen (call_refs), so that a second send or dial within
one case shows in the JSON. The privacy scan does not count the run's own capture STAMP (YYYYMMDD-HHMMSS, named in the
"begins" line) as a phone number; every other digit run on that line is still searched.

With SC_TEST_LINE set (as for the run) the privacy scan also looks for the consenting line's digits. Nothing from the
logs that could be personal is printed: the report quotes only parsed fields (kinds, states, counts, id prefixes).
"""
import json
import os
import re
import sys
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
STAMP_FORM = re.compile(r"\d{8}-\d{6}")  # capture-lt1.sh: date +%Y%m%d-%H%M%S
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
                "iPhone: sms_event received": any(e == "sms_event" for _, _, e, _ in i),
                "owner: shown on the iPhone": persons.get("iphone_shows") == "yes"}, {}, ()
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
            {"call_statuses": st, "hold": hold, "unhold": unhold, "tone_heard": persons.get("heard_tone")}, \
            ("gateway: HOLD completed", "gateway: UNHOLD completed")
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
    fresh_commands: new operations per command kind (COMMAND fresh=true replayed=false); sms_submitted: SMS handed to
    the platform (SMS_SUBMIT SUBMITTED replayed=false); sms_events: incoming SMS events; call_refs: distinct calls."""
    out = {}
    if name in SMS_CASES + CALL_CASES:
        kinds = Counter(f.get("kind", "-") for f in gw(g, "COMMAND", fresh="true", replayed="false"))
        out["fresh_commands"] = dict(sorted(kinds.items()))
    if name in ("S1", "X1", "X2"):
        out["sms_submitted"] = len(gw(g, "SMS_SUBMIT", state="SUBMITTED", replayed="false"))
    if name == "S2":
        out["sms_events"] = len(gw(g, "EVENT"))
    if name in CALL_CASES:
        out["call_refs"] = len({f.get("ref") for f in gw(g, "CALL")})
    return out


def privacy(paths, stamp):
    """Counts, per file, the lines that look like a phone number (or hold SC_TEST_LINE's last 7 digits).

    The run's own capture STAMP (when it has capture-lt1.sh's form YYYYMMDD-HHMMSS) is not a phone number: its exact
    occurrences that are not joined to other digits are taken out of the text searched for a phone-like run. Everything
    else on the line is still searched, and SC_TEST_LINE's digits are looked for in the whole, unmodified line."""
    digits = re.sub(r"[^0-9]", "", os.environ.get("SC_TEST_LINE", ""))
    tail = digits[-7:] if len(digits) >= 7 else None
    own = re.compile(r"(?<![0-9])" + re.escape(stamp) + r"(?![0-9])") if stamp and STAMP_FORM.fullmatch(stamp) else None
    hits = {}
    for p in paths:
        if not p.exists():
            continue
        n = 0
        for line in p.read_text(errors="replace").splitlines():
            relevant = "SC-CMD" in line or "SC-TEL" in line or "LK1 CMD" in line or p.name.startswith("sim-control-")
            if not relevant:
                continue
            text = line.split(": ", 1)[-1] if "SC-" in line else line
            if own:
                text = own.sub(" ", text)
            if PHONE_LIKE.search(text) or (tail and tail in line):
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


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    r = report(sys.argv[1], sys.argv[2])
    print(json.dumps(r, indent=2))
    return 1 if r["result"] == "FAIL" else 0


if __name__ == "__main__":
    sys.exit(main())
