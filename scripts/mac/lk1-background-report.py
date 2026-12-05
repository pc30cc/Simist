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
  - events: per trigger, the gateway's "SYNTH queued" line ("SYNTH sent" before device run 20261205-125741; both are
    read), the gateway's acknowledgement line ("SYNTH acked …" or "SYNTH not acknowledged …: reason"; none in older
    logs; "no Pong by the probe deadline (after_ms=M)" gives M, the time that event waited, which in a series can be
    less than probe_reply_ms; the first form "no Pong within N ms" is read too, as a missed Pong whose wait was not
    logged), the iPhone's "SYNTH recv" line (state, authenticated, app place), whether the notification was posted and
    whether the owner saw it, and the delay send -> receive. "Queued" means the gateway's link took the record, not
    that it left the phone; "acked" means the iPhone's link answered the probe after it, not that a notification showed.
Clock basis: the raw delay is the iPhone's syslog time of "SYNTH recv" minus the gateway's logcat time of "SYNTH queued":
two different device clocks (both on network time), so it includes their skew. B0 (the app on screen) is the per-run
baseline: each event's delay is also given minus the median B0 delay ("baseline-corrected"), which removes most of the
skew; both values stay observations, not measurements of the radio. A trigger is matched to the first gateway send
after it and the first iPhone receipt after that send, both before the next trigger or the end of the state.

B10 (gateway restart): the gateway's "start: after boot" time, its first authenticated READY, whether that READY came
before the first trigger reached the gateway (so the trigger's activity launch cannot have started the session), and
the time from sys.boot_completed=1 (the gateway's clock, recorded by the run script) to that READY.

States are named as the run names them; B7 is a process ended from a debug button (TN3115's crash row), never a system
memory termination ("ended by the system (memory)" stays NOT RUN unless it happens on its own).

Checks (exit 1 if any fails): no unauthenticated session; every received event came over an authenticated session;
no event received twice (key: the iPhone's session number and the event's gw_session_ms, unique per send in a
session). Whether events arrive in a state is reported, not asserted: that is what the run observes.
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
SENT = re.compile(r"^(?:LK1 )?SYNTH (?:sent|queued) seq=(\d+) t=(\d+)")
ACKED = re.compile(r"^(?:LK1 )?SYNTH acked seq=(\d+) after_ms=(\d+)")
NOT_ACKED = re.compile(r"^(?:LK1 )?SYNTH not acknowledged seq=(\d+): (.*)$")
# Its reasons: a missed Pong with the time that event waited (the oldest waiting probe's deadline expires every waiting
# probe, so a later event of a series waited less than probe_reply_ms), or the first form, which claimed the full window
# for each event (the wait is then not known), or "session ended before the Pong" (kept as logged).
NO_PONG = re.compile(r"^no Pong by the probe deadline \(after_ms=(\d+)\)$")
NO_PONG_FIRST_FORM = re.compile(r"^no Pong within \d+ ms$")
RECV = re.compile(r"^LK1 SYNTH recv seq=(\d+) state=(\w+) authenticated=(\w+) app=([\w-]+)(?: gw_session_ms=(\d+))?")
BOOT_DONE = re.compile(r"^(B\d+) gateway sys\.boot_completed=1 gateway_clock=(\d\d):(\d\d):(\d\d)")
BASELINE = "B0"
GATEWAY_RESTART = "B10"
CLOCK_BASIS = ("raw delay = iPhone syslog time of 'SYNTH recv' - gateway logcat time of 'SYNTH queued' (two device clocks, "
               "network time); baseline-corrected = raw - median raw delay of B0 (app on screen)")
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


def not_acknowledged(reason):
    if m := NO_PONG.match(reason):
        return f"not acknowledged: no Pong by the probe deadline, after {m.group(1)} ms"
    if NO_PONG_FIRST_FORM.match(reason):
        return "not acknowledged: no Pong by the probe deadline (wait not logged)"
    return f"not acknowledged: {reason}"


def events(state_id, t0, t1, act, gw, io):
    triggers = [(t, int(m.group(2))) for t, x in act if (m := TRIGGER.match(x)) and m.group(1) == state_id and t0 <= t < t1]
    saw = [m.group(2) for t, x in act if (m := OWNER_SAW.match(x)) and m.group(1) == state_id and t0 <= t < t1]
    sends = [(t, int(m.group(1))) for t, x in gw if (m := SENT.match(x))]
    acks = [(t, int(m.group(1)), f"acked after {m.group(2)} ms") for t, x in gw if (m := ACKED.match(x))]
    acks += [(t, int(m.group(1)), not_acknowledged(m.group(2))) for t, x in gw if (m := NOT_ACKED.match(x))]
    acks.sort(key=lambda a: a[0])
    recvs = [(t, m) for t, x in io if (m := RECV.match(x))]
    notes = [(t, m) for t, x in io if (m := NOTIFIED.match(x))]
    refusals = [x for t, x in gw if REFUSED.match(x) and t0 <= t < t1]
    out = []
    for i, (tt, silence) in enumerate(triggers):
        end = triggers[i + 1][0] if i + 1 < len(triggers) else t1
        e = {"silence_s": silence, "sent": False, "gateway_ack": None, "received": False, "notification": None,
             "owner_saw_notification": saw[i] if i < len(saw) else None}
        send = next(((t, seq) for t, seq in sends if tt <= t < end), None)
        if send:
            e["sent"] = True
            e["seq"] = send[1]
            e["gateway_ack"] = next((a for t, seq, a in acks if seq == send[1] and send[0] <= t < end), None)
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


def median(xs):
    xs = sorted(xs)
    if not xs:
        return None
    n = len(xs)
    return xs[n // 2] if n % 2 else (xs[n // 2 - 1] + xs[n // 2]) / 2


def duplicates(io):
    """Receipts keyed by (the iPhone's current session number, gw_session_ms): a key seen twice is a duplicate."""
    session, seen, dup = None, set(), 0
    for _, x in io:
        if m := READY.match(x):
            session = int(m.group(2))
        elif (m := RECV.match(x)) and m.group(5) is not None:
            key = (session, int(m.group(5)))
            dup += key in seen
            seen.add(key)
    return dup


def gateway_restart(sid, t0, t1, act, gw):
    boot = next(((secs(*m.groups()[1:]), t) for t, x in act if (m := BOOT_DONE.match(x)) and m.group(1) == sid), None)
    starts = [t for t, x in gw if t0 - 600 <= t < t1 and BOOT.match(x)]
    readies = [t for t, x in gw if t0 - 600 <= t < t1 and (m := READY.match(x)) and m.group(1) == "authenticated"]
    synth = [t for t, x in gw if t0 <= t < t1 and (SENT.match(x) or REFUSED.match(x))]
    first_ready = next((t for t in readies if not starts or t >= starts[0]), None)
    out = {"after_boot_start_gateway_clock": starts[0] if starts else None,
           "first_authenticated_ready_gateway_clock": first_ready,
           "ready_before_first_trigger": (first_ready is not None and (not synth or first_ready < synth[0])),
           "boot_completed_to_ready_s": None}
    if boot and first_ready is not None:
        out["boot_completed_to_ready_s"] = round(first_ready - boot[0], 1)
    return out


def report(log_dir, stamp):
    d = Path(log_dir)
    io = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    act = read(d / f"lk1-bg-{stamp}.log", ACT)
    result = {"stamp": stamp, "clock_basis": CLOCK_BASIS, "baseline_delay_ms": None, "states": [], "checks": {}}
    unauth = 0
    unauth_events = 0
    rows = []
    for sid, title, t0, t1 in states(act):
        p_io = phone(within(io, t0, t1))
        p_gw = phone(within(gw, t0, t1))
        ev, refusals = events(sid, t0, t1, act, gw, io)
        unauth += p_io["unauthenticated_lines"] + p_gw["unauthenticated_lines"]
        unauth_events += sum(1 for e in ev if e.get("received") and not e.get("authenticated"))
        row = {
            "state": sid, "title": title,
            "iphone": {"ble": p_io["ble"], "down_states": p_io["down"], "authenticated_ready": p_io["ready_authenticated"],
                       "new_sessions_epochs": p_io["sessions"], "handshakes": p_io["modes"], "app": p_io["app"],
                       "process_starts": p_io["process_starts"], "late_timers": p_io["late_timers"]},
            "gateway": {"central": p_gw["central"], "down_states": p_gw["down"], "authenticated_ready": p_gw["ready_authenticated"],
                        "new_sessions_epochs": p_gw["sessions"], "handshakes": p_gw["modes"], "probe_misses": p_gw["probe_misses"],
                        "boot_starts": p_gw["boot_starts"], "synthetic_refusals": refusals},
            "events": ev,
            "events_received": sum(1 for e in ev if e["received"]), "events_sent": sum(1 for e in ev if e["sent"]),
        }
        if sid == GATEWAY_RESTART:
            row["gateway_restart"] = gateway_restart(sid, t0, t1, act, gw)
        rows.append(row)
    base = median([e["delay_send_to_receive_ms"] for r in rows if r["state"] == BASELINE
                   for e in r["events"] if "delay_send_to_receive_ms" in e])
    result["baseline_delay_ms"] = base
    for r in rows:
        for e in r["events"]:
            if "delay_send_to_receive_ms" in e:
                e["delay_raw_ms"] = e.pop("delay_send_to_receive_ms")
                e["delay_baseline_corrected_ms"] = None if base is None else round(e["delay_raw_ms"] - base)
    result["states"] = rows
    dup = duplicates(io)
    result["checks"] = {"no_unauthenticated_session": unauth == 0,
                        "events_only_over_authenticated_sessions": unauth_events == 0,
                        "no_event_received_twice": dup == 0}
    return result


# ---------------------------------------------------------------- self test (synthetic log lines only)

def _write(d, ios, gw, act):
    p = Path(d)
    (p / "lt1-ios-T.log").write_text(ios)
    (p / "lt1-android-T.log").write_text(gw)
    (p / "lk1-bg-T.log").write_text(act)
    return report(d, "T")


def _self_test():
    I = "Dec  5 {} SimCompanion(SimCompanion)[101] <Notice>: {}"
    G = "12-05 {} I/SCLinkTest( 900): {}"
    ios = "\n".join(I.format(t, x) for t, x in [
        ("10:00:00.100", "LK1 process start: app=front protected_data=yes"),
        ("10:00:01.000", "LK1 BLE SCANNING"),
        ("10:00:02.000", "LK1 Noise RECONNECT as initiator"),
        ("10:00:02.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:00:30.150", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=28000"),
        ("10:00:30.160", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("10:00:50.000", "LK1 app background state=READY"),
        ("10:01:10.400", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=background gw_session_ms=68000"),
        ("10:01:10.410", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("10:06:25.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=383000"),
        ("10:06:25.320", "LK1 SYNTH notification not posted seq=1: authorization=denied"),
        ("10:10:00.000", "LK1 state RECONNECTING"),
        ("10:12:00.000", "LK1 BLE CONNECTING (RSSI -60 dBm)"),
        ("10:12:01.000", "LK1 Noise RECONNECT as initiator"),
        ("10:12:01.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("10:21:00.000", "LK1 Noise RECONNECT as initiator"),
        ("10:21:00.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=3"),
        ("10:22:10.250", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=70000"),
    ]) + "\n"
    gw = "\n".join(G.format(t, x) for t, x in [
        ("10:00:02.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:00:30.100", "SYNTH sent seq=1 t=100 session_ms=28000"),  # the line before device run 20261205-125741
        ("10:01:10.300", "SYNTH queued seq=1 t=123456 session_ms=68000"),
        ("10:01:10.420", "SYNTH acked seq=1 after_ms=120"),
        ("10:06:25.100", "SYNTH queued seq=1 t=438256 session_ms=383000"),
        ("10:06:25.400", "SYNTH acked seq=1 after_ms=300"),
        ("10:10:00.000", "central disconnected"),
        ("10:10:20.000", "LK1 no Pong within 10000 ms: link quality dropped"),
        ("10:11:10.000", "SYNTH refused: no authenticated READY session"),
        ("10:12:01.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("10:20:40.000", "start: after boot, pairing stored and Bluetooth permissions granted: starting the LK1 session service"),
        ("10:21:00.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:22:10.100", "SYNTH queued seq=1 t=70000 session_ms=70000"),
        ("10:22:20.100", "SYNTH not acknowledged seq=1: no Pong by the probe deadline (after_ms=10000)"),
    ]) + "\n"
    act = """\
10:00:05.000 B0 start baseline: iPhone app open on screen
10:00:30.000 B0 trigger after 60 s silence rc=0
10:00:45.000 B0 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:00:48.000 B0 end
10:00:49.000 B1 start iPhone app in the background, screen on
10:01:10.000 B1 trigger after 60 s silence rc=0
10:01:25.000 B1 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:02:00.000 B1 end
10:05:00.000 B2 start iPhone locked
10:06:25.000 B2 trigger after 60 s silence rc=0
10:06:40.000 B2 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:07:00.000 B2 end
10:09:00.000 B3 start gateway carried out of range, then back
10:11:10.000 B3 trigger after 60 s silence rc=0
10:11:25.000 B3 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:13:00.000 B3 end
10:20:00.000 B10 start gateway restart
10:20:00.100 B10 gateway adb reboot
10:20:35.000 B10 gateway sys.boot_completed=1 gateway_clock=10:20:30
10:22:10.000 B10 trigger after 60 s silence rc=0
10:22:25.000 B10 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:23:00.000 B10 end
"""
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act)
    s = {x["state"]: x for x in r["states"]}
    assert list(s) == ["B0", "B1", "B2", "B3", "B10"], list(s)
    assert r["baseline_delay_ms"] == 50 and "two device clocks" in r["clock_basis"], r["baseline_delay_ms"]
    e0 = s["B0"]["events"][0]
    assert e0["app"] == "front" and e0["delay_raw_ms"] == 50 and e0["delay_baseline_corrected_ms"] == 0, e0
    assert e0["sent"] and e0["gateway_ack"] is None, e0  # an old "SYNTH sent" line still counts as the send
    e1 = s["B1"]["events"][0]
    assert e1["sent"] and e1["received"] and e1["app"] == "background" and e1["notification"] == "posted", e1
    assert e1["gateway_ack"] == "acked after 120 ms", e1
    assert e1["delay_raw_ms"] == 100 and e1["delay_baseline_corrected_ms"] == 50 and e1["owner_saw_notification"] == "y", e1
    e2 = s["B2"]["events"][0]
    assert e2["app"] == "locked-protected-data" and e2["notification"] == "not posted: authorization=denied", e2
    assert e2["delay_raw_ms"] == 200 and e2["delay_baseline_corrected_ms"] == 150, e2
    e3 = s["B3"]["events"][0]
    assert not e3["sent"] and not e3["received"], e3
    assert s["B3"]["gateway"]["synthetic_refusals"] == ["SYNTH refused: no authenticated READY session"]
    assert s["B3"]["gateway"]["probe_misses"] == 1 and s["B3"]["gateway"]["central"] == ["disconnected"]
    assert s["B3"]["iphone"]["new_sessions_epochs"] == [2] and s["B3"]["iphone"]["handshakes"] == ["RECONNECT"]
    g = s["B10"]["gateway_restart"]
    assert g["after_boot_start_gateway_clock"] is not None and g["ready_before_first_trigger"] is True, g
    assert g["boot_completed_to_ready_s"] == 30.6, g
    assert s["B10"]["events"][0]["received"], s["B10"]["events"]
    assert s["B10"]["events"][0]["gateway_ack"] == "not acknowledged: no Pong by the probe deadline, after 10000 ms", s["B10"]["events"]
    assert s["B3"]["events"][0]["gateway_ack"] is None, s["B3"]["events"]
    assert all(r["checks"].values()), r["checks"]
    # The same gw_session_ms twice in one iPhone session is a duplicate (seq is always 1, so seq cannot tell).
    dup_ios = ios + I.format("10:22:11.000", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=70000") + "\n"
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, dup_ios, gw, act)
    assert not r["checks"]["no_event_received_twice"], r["checks"]
    # The same gw_session_ms in a new session (B10's 70000 vs none before) is not a duplicate: checked above.
    # A READY that comes only after the trigger reached the gateway fails the B10 ordering.
    late_gw = gw.replace("10:21:00.600 I/SCLinkTest( 900): LK1 READY", "10:22:10.200 I/SCLinkTest( 900): LK1 READY")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, late_gw, act)
    assert {x["state"]: x for x in r["states"]}["B10"]["gateway_restart"]["ready_before_first_trigger"] is False
    # An event over an unauthenticated session, and an unauthenticated READY, fail the checks.
    bad_ios = (ios.replace("authenticated=true app=background", "authenticated=false app=background")
               .replace("B authenticated session=2", "B UNAUTHENTICATED session=2"))
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, bad_ios, gw, act)
    assert not r["checks"]["events_only_over_authenticated_sessions"]
    assert not r["checks"]["no_unauthenticated_session"]
    # The other reasons: the first form of the missed-Pong line (wait not known) and a session that ended, as logged.
    for logged, reported in [("no Pong within 10000 ms", "no Pong by the probe deadline (wait not logged)"),
                             ("session ended before the Pong", "session ended before the Pong")]:
        other_gw = gw.replace("no Pong by the probe deadline (after_ms=10000)", logged)
        with tempfile.TemporaryDirectory() as d:
            r = _write(d, ios, other_gw, act)
        b10 = {x["state"]: x for x in r["states"]}["B10"]["events"][0]
        assert b10["gateway_ack"] == f"not acknowledged: {reported}", b10
    # Without a baseline the corrected delays are null, the raw ones stay.
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act.replace(" B0 ", " B9 "))
    assert r["baseline_delay_ms"] is None
    assert all(e.get("delay_baseline_corrected_ms") is None for x in r["states"] for e in x["events"] if e.get("received"))
    print("self-test: OK (B0 baseline, B1-B3, B10 boot ordering, sent/queued and acked/not acknowledged lines (both "
          "missed-Pong forms), duplicate key, unauthenticated cases; synthetic lines only)")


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
