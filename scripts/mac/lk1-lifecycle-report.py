#!/usr/bin/env python3
"""Summarise the lifecycle run with the owner (lk1-lifecycle-act.sh; G2-LIFECYCLE observation, B04).

Usage: lk1-lifecycle-report.py LOG_DIR STAMP

Reads lt1-ios-STAMP.log, lt1-android-STAMP.log (capture-lt1.sh) and lk1-life-STAMP.log (the steps), with the line
parsers of lk1-qronly-report.py. A step runs from its "Sn start" line to its "Sn end" line (or the next step's start);
its recovery runs from the end to the next step's start. For each step: what each phone logged during the step (READY,
states it went down to, Pongs and the longest gap between them, silence notes, background/front lines, pairing states
and moves, handshake modes and failures) and, after the step, how long each phone took to an authenticated READY.

This is an observation run: the current builds do not implement iPhone background or lock-screen delivery
(capabilities IOS_LOCKED_DELIVERY, IOS_SUSPENDED_DELIVERY) nor a gateway start after boot. The checks are the ones that
hold for every step whatever the platform does (no unauthenticated session, nothing stored or forgotten, RECONNECT
only, no handshake failure), plus, for the gateway-only steps S1 and S2, that the control session stayed READY on
both phones. Prints JSON; exit 0 when every check held, 1 otherwise. Never prints record bytes or keys.
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

_spec = importlib.util.spec_from_file_location("qronly", Path(__file__).with_name("lk1-qronly-report.py"))
q = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(q)

STEP_START = re.compile(r"^(S\d+) start\b(.*)$")
STEP_END = re.compile(r"^(S\d+) end\b(.*)$")
DOWN = re.compile(r"^LK1 state (RECONNECTING|DISCONNECTED|DEGRADED|DISCOVERING|CONNECTING|AUTHENTICATING)$")
UP = re.compile(r"^LK1 state READY$")
SILENCE = re.compile(r"^LK1 no record for (\d+) ms")
APP_PLACE = re.compile(r"^LK1 L2CAP app (in front|in the background)")
LEFT_READY = re.compile(r"^LK1 READY -> (\w+) on (\w+)")
GW_START = re.compile(r"^start: ")
GATEWAY_ONLY = ("S1", "S2")


def phone(lines):
    s = q.summary(lines)
    s.pop("t_consumed"), s.pop("t_stored")
    s.pop("window"), s.pop("codes"), s.pop("autoconfirm"), s.pop("install_check")
    down, silence, place, lost, pongs, starts = [], [], [], [], [], 0
    for t, x, _ in lines:
        if m := DOWN.match(x):
            down.append(m.group(1))
        elif m := SILENCE.match(x):
            silence.append(int(m.group(1)))
        elif m := APP_PLACE.match(x):
            place.append(m.group(1))
        if m := LEFT_READY.match(x):
            lost.append(f"{m.group(1)} on {m.group(2)}")
        if q.PONG.match(x):
            pongs.append(t)
        if GW_START.match(x):
            starts += 1
    gaps = [round(b - a, 1) for a, b in zip(pongs, pongs[1:])]
    s |= {"down_states": down, "silence_notes_ms": silence, "app_place": place, "left_ready_on": lost,
          "longest_pong_gap_s": max(gaps) if gaps else None, "gateway_starts": starts}
    return s


def first_ready_after(lines, t0):
    for t, x, _ in lines:
        if t >= t0 and q.READY.match(x):
            return round(t - t0, 2)
    return None


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = q.read(d / f"lt1-ios-{stamp}.log", q.IOS)
    gw = q.read(d / f"lt1-android-{stamp}.log", q.AND)
    acts = q.read(d / f"lk1-life-{stamp}.log", q.ACT)
    # A step's start is its FIRST "Sn start" line (one action can log several, e.g. gw-reboot, doze-on); its end is
    # its first "Sn end" line.
    starts, ends = [], {}
    for t, x, _ in acts:
        if (m := STEP_START.match(x)) and m.group(1) not in {s[1] for s in starts}:
            starts.append((t, m.group(1), m.group(2).strip(" :;")))
        elif (m := STEP_END.match(x)) and m.group(1) not in ends:
            ends[m.group(1)] = t
    last = max([e[0] for e in acts + ios + gw] + [0]) + 1
    steps = {}
    for i, (t0, name, what) in enumerate(starts):
        nxt = starts[i + 1][0] if i + 1 < len(starts) else last
        t1 = min(ends.get(name, nxt), nxt)
        during_g = [e for e in gw if t0 <= e[0] < t1]
        during_i = [e for e in ios if t0 <= e[0] < t1]
        after_g = [e for e in gw if t1 <= e[0] < nxt]
        after_i = [e for e in ios if t1 <= e[0] < nxt]
        g, o = phone(during_g), phone(during_i)
        # Moments inside the step, from the phones' own lines and the step's actions: the iPhone app back in front
        # (its last "in front" line), a new iPhone process (a pid not seen before the step), the gateway started.
        later_i, later_g = during_i + after_i, during_g + after_g
        front = [t for t, x, _ in during_i if (m := APP_PLACE.match(x)) and m.group(1) == "in front"]
        known, launches = {p for t, _, p in ios if t < t0}, []
        for t, _, p in during_i:
            if p not in known:
                known.add(p)
                launches.append(t)
        launch = launches[-1] if launches else None  # the last new iPhone process of the step
        gw_started = ([t for t, x, _ in acts if t0 <= t < t1 and "gateway session started rc=0" in x] or [None])[-1]
        moments = {
            "ios_back_in_front_ready_after_s": first_ready_after(later_i, front[-1]) if front else None,
            "ios_processes_started": len(launches),
            "ios_new_process_ready_after_s": first_ready_after(later_i, launch) if launch is not None else None,
            "gateway_started_ready_after_s": first_ready_after(later_g, gw_started) if gw_started is not None else None,
        }
        ga, oa = phone(after_g), phone(after_i)
        everything = [g, o, ga, oa]
        checks = {
            "no unauthenticated session": all(s["unauthenticated"] == 0 for s in everything),
            "nothing stored or forgotten": all(not s["moves"] for s in everything),
            "RECONNECT only (no PAIRING handshake)": all(not any(m.startswith("PAIRING") for m in s["modes"])
                                                         for s in everything),
            "no handshake failure": all(not s["failures"] for s in everything),
        }
        if name in GATEWAY_ONLY:
            checks |= {
                "the control session stayed READY on both phones": not g["down_states"] and not o["down_states"]
                and not g["left_ready_on"] and not o["left_ready_on"],
                "Pongs kept arriving (at least one per 15 s)": o["pongs"] >= int((t1 - t0) / 15)
                and (o["longest_pong_gap_s"] or 99) <= 15,
            }
        steps[name] = {
            "what": what, "seconds": round(t1 - t0, 1), "recovery_window_s": round(nxt - t1, 1),
            "result": "PASS" if all(checks.values()) else "FAIL", "checks": checks,
            "during": {"gateway": g, "ios": o}, "moments": moments,
            "after": {"gateway": ga, "ios": oa,
                      "gateway_ready_after_s": first_ready_after(after_g, t1),
                      "ios_ready_after_s": first_ready_after(after_i, t1)},
        }
    ok = bool(steps) and all(s["result"] == "PASS" for s in steps.values())
    print(json.dumps({"stamp": stamp, "steps": steps, "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
