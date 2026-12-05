#!/usr/bin/env python3
"""Summarise the ADR-0009 background run with the owner (lk1-background-run.sh).

Usage: lk1-background-report.py LOG_DIR STAMP
       lk1-background-report.py --self-test

Reads lt1-ios-STAMP.log and lt1-android-STAMP.log (capture-lt1.sh: iPhone LK1/LT1/DIAG1 lines, gateway SCLinkTest
lines) and lk1-bg-STAMP.log (the run's steps). A state runs from its "Bn start" line to its "Bn end" line (or the next
start). For each state it reports:
  - ble: the iPhone's BLE phases (LK1 BLE …) and restoration lines, the gateway's central connects/disconnects;
  - sessions: authenticated READY lines on each phone (each READY is a new session, i.e. a new epoch), RECONNECT
    handshakes, unauthenticated sessions (must be none), the gateway's "start: after boot" lines, iPhone process starts
    (a relaunch by iOS or a person);
  - events: per trigger, the gateway's "SYNTH sent" line, the iPhone's "SYNTH recv" line (state, authenticated, app
    place), whether the notification was posted and whether the owner saw it, and the delay send -> receive.
The delay compares the gateway's and the iPhone's log clocks (both network time; expect tens of ms of skew): it is an
observation, not a measurement of the radio. A trigger is matched to the first gateway send after it and the first
iPhone receipt after that send, both before the next trigger or the end of the state.

Checks (exit 1 if any fails): no unauthenticated session; every received event came over an authenticated session;
no event received twice. Whether events arrive in a state is reported, not asserted: that is what the run observes.
Prints JSON. Never prints record bytes, keys or identifiers (the logs carry none).
"""
import json
import re
import sys
import tempfile
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")

STATE_START = re.compile(r"^(B\d+) start (.*)$")
STATE_END = re.compile(r"^(B\d+) end$")
TRIGGER = re.compile(r"^(B\d+) trigger after (\d+) s silence")
OWNER_SAW = re.compile(r"^(B\d+) owner: Did a 'Test event' notification show.*-> (\S+)$")

READY = re.compile(r"^LK1 READY v\S+ send_limit=\d+ B (authenticated|UNAUTHENTICATED) session=(\d+)")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
MODE = re.compile(r"^LK1 Noise (PAIRING|RECONNECT) as (initiator|responder)$")
BLE = re.compile(r"^LK1 BLE (.*)$")
DOWN = re.compile(r"^LK1 state (RECONNECTING|DISCONNECTED|DEGRADED)$")
PROBE_MISS = re.compile(r"^LK1 no Pong within (\d+) ms")
LATE = re.compile(r"^LK1 .*ran (\d+) ms late: this side was paused")
APP = re.compile(r"^LK1 app (front|background) ")
PROCESS = re.compile(r"^LK1 process start: app=(\w+) protected_data=(\w+)")
BOOT = re.compile(r"^start: after boot(.*)$")
GW_CENTRAL = re.compile(r"^central (connected|disconnected)")
SENT = re.compile(r"^(?:LK1 )?SYNTH sent seq=(\d+) t=(\d+)")
RECV = re.compile(r"^LK1 SYNTH recv seq=(\d+) state=(\w+) authenticated=(\w+) app=([\w-]+)")
NOTIFIED = re.compile(r"^LK1 SYNTH notification (posted seq=(\d+) ok=(\w+)|not posted seq=(\d+): (.*))$")
REFUSED = re.compile(r"^(?:LK1 )?SYNTH (refused|stopped|not sent)(.*)$")


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def read(path, rx):
    out, seen = [], set()
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:  # a restarted logcat may replay identical lines
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1]))
    return out


def states(act):
    """[(id, title, t0, t1)] in run order."""
    out, open_ = [], None
    for t, x in act:
        if m := STATE_START.match(x):
            if open_:
                out.append((*open_, t))
            open_ = (m.group(1), m.group(2), t)
        elif (m := STATE_END.match(x)) and open_ and m.group(1) == open_[0]:
            out.append((*open_, t))
            open_ = None
    if open_:
        out.append((*open_, float("inf")))
    return out


def within(lines, t0, t1):
    return [(t, x) for t, x in lines if t0 <= t < t1]


def phone(lines):
    s = {"ready_authenticated": 0, "ready_unauthenticated": 0, "sessions": [], "modes": [], "ble": [], "down": [],
         "probe_misses": 0, "late_timers": 0, "app": [], "process_starts": [], "boot_starts": [], "central": []}
    for _, x in lines:
        if m := READY.match(x):
            s["ready_authenticated" if m.group(1) == "authenticated" else "ready_unauthenticated"] += 1
            s["sessions"].append(int(m.group(2)))
        elif UNAUTH.search(x):
            s["ready_unauthenticated"] += 0  # counted by READY; other lines only flag below
        if m := MODE.match(x):
            s["modes"].append(m.group(1))
        if m := BLE.match(x):
            s["ble"].append(m.group(1))
        if m := DOWN.match(x):
            s["down"].append(m.group(1))
        if PROBE_MISS.match(x):
            s["probe_misses"] += 1
        if LATE.match(x):
            s["late_timers"] += 1
        if m := APP.match(x):
            s["app"].append(m.group(1))
        if m := PROCESS.match(x):
            s["process_starts"].append(f"app={m.group(1)} protected_data={m.group(2)}")
        if m := BOOT.match(x):
            s["boot_starts"].append(m.group(0))
        if m := GW_CENTRAL.match(x):
            s["central"].append(m.group(1))
    s["unauthenticated_lines"] = sum(1 for _, x in lines if UNAUTH.search(x))
    return s


def events(state_id, t0, t1, act, gw, io):
    triggers = [(t, int(m.group(2))) for t, x in act if (m := TRIGGER.match(x)) and m.group(1) == state_id and t0 <= t < t1]
    saw = [m.group(2) for t, x in act if (m := OWNER_SAW.match(x)) and m.group(1) == state_id and t0 <= t < t1]
    sends = [(t, int(m.group(1))) for t, x in gw if (m := SENT.match(x))]
    recvs = [(t, m) for t, x in io if (m := RECV.match(x))]
    notes = [(t, m) for t, x in io if (m := NOTIFIED.match(x))]
    refusals = [x for t, x in gw if REFUSED.match(x) and t0 <= t < t1]
    out = []
    for i, (tt, silence) in enumerate(triggers):
        end = triggers[i + 1][0] if i + 1 < len(triggers) else t1
        e = {"silence_s": silence, "sent": False, "received": False, "notification": None,
             "owner_saw_notification": saw[i] if i < len(saw) else None}
        send = next(((t, seq) for t, seq in sends if tt <= t < end), None)
        if send:
            e["sent"] = True
            e["seq"] = send[1]
            recv = next(((t, m) for t, m in recvs if send[0] - 1.0 <= t < end), None)
            if recv:
                t, m = recv
                e |= {"received": True, "link_state": m.group(2), "authenticated": m.group(3) == "true",
                      "app": m.group(4), "delay_send_to_receive_ms": round((t - send[0]) * 1000)}
                note = next((m2 for t2, m2 in notes if t <= t2 < end), None)
                if note:
                    e["notification"] = "posted" if note.group(2) and note.group(3) == "true" else (
                        "post failed" if note.group(2) else f"not posted: {note.group(5)}")
        out.append(e)
    return out, refusals


def report(log_dir, stamp):
    d = Path(log_dir)
    io = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    act = read(d / f"lk1-bg-{stamp}.log", ACT)
    result = {"stamp": stamp, "states": [], "checks": {}}
    unauth = 0
    unauth_events = 0
    dup = 0
    for sid, title, t0, t1 in states(act):
        p_io = phone(within(io, t0, t1))
        p_gw = phone(within(gw, t0, t1))
        ev, refusals = events(sid, t0, t1, act, gw, io)
        unauth += p_io["unauthenticated_lines"] + p_gw["unauthenticated_lines"]
        unauth_events += sum(1 for e in ev if e.get("received") and not e.get("authenticated"))
        seqs = [m.group(1) for t, x in io if t0 <= t < t1 and (m := RECV.match(x))]
        recv_count = len(seqs)
        dup += max(0, recv_count - sum(1 for e in ev if e.get("received")))
        result["states"].append({
            "state": sid, "title": title,
            "iphone": {"ble": p_io["ble"], "down_states": p_io["down"], "authenticated_ready": p_io["ready_authenticated"],
                       "new_sessions_epochs": p_io["sessions"], "handshakes": p_io["modes"], "app": p_io["app"],
                       "process_starts": p_io["process_starts"], "late_timers": p_io["late_timers"]},
            "gateway": {"central": p_gw["central"], "down_states": p_gw["down"], "authenticated_ready": p_gw["ready_authenticated"],
                        "new_sessions_epochs": p_gw["sessions"], "handshakes": p_gw["modes"], "probe_misses": p_gw["probe_misses"],
                        "boot_starts": p_gw["boot_starts"], "synthetic_refusals": refusals},
            "events": ev,
            "events_received": sum(1 for e in ev if e["received"]), "events_sent": sum(1 for e in ev if e["sent"]),
        })
    result["checks"] = {"no_unauthenticated_session": unauth == 0,
                        "events_only_over_authenticated_sessions": unauth_events == 0,
                        "no_event_received_twice": dup == 0}
    return result


# ---------------------------------------------------------------- self test (synthetic log lines only)

def _self_test():
    ios = """\
Dec  5 10:00:00.100 SimCompanion(SimCompanion)[101] <Notice>: LK1 process start: app=front protected_data=yes
Dec  5 10:00:01.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 BLE SCANNING
Dec  5 10:00:02.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 Noise RECONNECT as initiator
Dec  5 10:00:02.500 SimCompanion(SimCompanion)[101] <Notice>: LK1 READY v1.1 send_limit=66560 B authenticated session=1
Dec  5 10:00:10.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 app background state=READY
Dec  5 10:01:10.400 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH recv seq=1 state=READY authenticated=true app=background gw_session_ms=70000
Dec  5 10:01:10.410 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH notification posted seq=1 ok=true
Dec  5 10:06:25.300 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=385000
Dec  5 10:06:25.320 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH notification not posted seq=1: authorization=denied
Dec  5 10:10:00.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 state RECONNECTING
Dec  5 10:12:00.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 BLE CONNECTING (RSSI -60 dBm)
Dec  5 10:12:01.000 SimCompanion(SimCompanion)[101] <Notice>: LK1 Noise RECONNECT as initiator
Dec  5 10:12:01.500 SimCompanion(SimCompanion)[101] <Notice>: LK1 READY v1.1 send_limit=66560 B authenticated session=2
"""
    gw = """\
12-05 10:00:02.600 I/SCLinkTest( 900): LK1 READY v1.1 send_limit=66560 B authenticated session=1
12-05 10:01:10.300 I/SCLinkTest( 900): SYNTH sent seq=1 t=123456 session_ms=70000
12-05 10:06:25.100 I/SCLinkTest( 900): SYNTH sent seq=1 t=438256 session_ms=385000
12-05 10:10:00.000 I/SCLinkTest( 900): central disconnected
12-05 10:10:20.000 I/SCLinkTest( 900): LK1 no Pong within 10000 ms: link quality dropped
12-05 10:11:10.000 I/SCLinkTest( 900): SYNTH refused: no authenticated READY session
12-05 10:12:01.600 I/SCLinkTest( 900): LK1 READY v1.1 send_limit=66560 B authenticated session=2
"""
    act = """\
10:00:05.000 B1 start iPhone app in the background, screen on
10:01:10.000 B1 trigger after 60 s silence rc=0
10:01:25.000 B1 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:02:00.000 B1 end
10:05:00.000 B2 start iPhone locked
10:06:25.000 B2 trigger after 60 s silence rc=0
10:06:40.000 B2 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:07:00.000 B2 end
10:09:00.000 B3 start gateway out of range, then back
10:11:10.000 B3 trigger after 60 s silence rc=0
10:11:25.000 B3 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:13:00.000 B3 end
"""
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        (p / "lt1-ios-T.log").write_text(ios)
        (p / "lt1-android-T.log").write_text(gw)
        (p / "lk1-bg-T.log").write_text(act)
        r = report(d, "T")
    s = {x["state"]: x for x in r["states"]}
    assert list(s) == ["B1", "B2", "B3"], list(s)
    e1 = s["B1"]["events"][0]
    assert e1["sent"] and e1["received"] and e1["app"] == "background" and e1["notification"] == "posted", e1
    assert e1["delay_send_to_receive_ms"] == 100 and e1["owner_saw_notification"] == "y", e1
    e2 = s["B2"]["events"][0]
    assert e2["app"] == "locked-protected-data" and e2["notification"] == "not posted: authorization=denied", e2
    assert e2["delay_send_to_receive_ms"] == 200, e2
    e3 = s["B3"]["events"][0]
    assert not e3["sent"] and not e3["received"], e3
    assert s["B3"]["gateway"]["synthetic_refusals"] == ["SYNTH refused: no authenticated READY session"]
    assert s["B3"]["gateway"]["probe_misses"] == 1 and s["B3"]["gateway"]["central"] == ["disconnected"]
    assert s["B3"]["iphone"]["new_sessions_epochs"] == [2] and s["B3"]["iphone"]["handshakes"] == ["RECONNECT"]
    assert s["B1"]["iphone"]["app"] == ["background"]
    assert all(r["checks"].values()), r["checks"]
    # A received event over an unauthenticated session, and an unauthenticated READY, fail the checks.
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        (p / "lt1-ios-T.log").write_text(ios.replace("authenticated=true app=background", "authenticated=false app=background")
                                         .replace("B authenticated session=2", "B UNAUTHENTICATED session=2"))
        (p / "lt1-android-T.log").write_text(gw)
        (p / "lk1-bg-T.log").write_text(act)
        bad = report(d, "T")
    assert not bad["checks"]["events_only_over_authenticated_sessions"]
    assert not bad["checks"]["no_unauthenticated_session"]
    print("self-test: OK (3 states, 3 triggers, synthetic lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if len(sys.argv) != 3:
        print(__doc__.split("\n\n")[1])
        return 2
    r = report(sys.argv[1], sys.argv[2])
    print(json.dumps(r, indent=1))
    return 0 if all(r["checks"].values()) else 1


if __name__ == "__main__":
    sys.exit(main())
