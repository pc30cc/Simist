#!/usr/bin/env python3
"""Summarise a development LK1 session run (LINK.md section 5.1) from capture-lt1.sh logs.

Usage: lk1-session-report.py LOG_DIR STAMP [ACTIONS]

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag)
and, if present, ACTIONS-STAMP.log (default lk1-actions, written by lk1-reconnect-run.sh; lk1-stall
for lk1-stall-run.sh; lk1-gwbg for lk1-gateway-bg-run.sh; lk1-noise for lk1-noise-run.sh). Prints JSON: READY sessions on both sides,
the Ping/Pong round trips, every LK1 state change, error-like lines, and for each disruptive action (relaunch, iPhone app launched,
force-stop, pause, gateway sent home)
how long each side took to notice it and to be READY again, with the iPhone's state changes in
between. A case's recovery is timed from the gateway's restart or resume when there is one. Times are the devices' and the
Mac's wall clocks, which are not synchronised: cross-device intervals are approximate (about
±0.1 s); same-device intervals are exact to the log's resolution.
"""
import json
import re
import statistics
import sys
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
ERRORS = re.compile(r"FAIL|Failed|error|unexpected|refused|Close|giving up|exhausted|send failed|did not subscribe|invalidated|notifications stopped|quality dropped", re.I)


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def hms(t):
    h, rem = divmod(t, 3600)
    m, s = divmod(rem, 60)
    return f"{int(h):02d}:{int(m):02d}:{s:06.3f}"


def read(path, rx):
    out = []
    if not path.exists():
        return out
    # A restarted logcat replays its ring buffer into the same file (capture-lt1.sh before the -T fix; seen
    # 2026-12-04, capture 20261204-163527): an identical line (same time to the millisecond, process id and text)
    # is the same log entry printed again, so only its first copy counts.
    seen = set()
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:
            seen.add(line)
            g = m.groups()
            if len(g) == 5:
                out.append((secs(*g[:3]), int(g[3]), g[4]))
            else:
                out.append((secs(*g[:3]), None, g[3]))
    return out


def stats(xs):
    if not xs:
        return {"n": 0}
    return {"n": len(xs), "min": round(min(xs), 1), "median": round(statistics.median(xs), 1), "max": round(max(xs), 1)}


def side(events):
    lk1 = [(t, p, x) for t, p, x in events if x.startswith("LK1 ") or "did not subscribe" in x]
    ready = [(t, p, x) for t, p, x in lk1 if x.startswith("LK1 READY v")]
    transitions = [(t, x[4:]) for t, p, x in lk1 if " -> " in x]
    rtts = [float(m.group(1)) for _, _, x in lk1 if (m := re.search(r"PONG n=\d+ rtt=([\d.]+) ms", x))]
    errors = [(t, x) for t, p, x in lk1 if ERRORS.search(x) and "UNAUTHENTICATED" not in x]
    return {
        "lk1_lines": len(lk1),
        "ready": [{"at": hms(t), "pid": p, "line": x} for t, p, x in ready],
        "pong_rtt_ms": stats(rtts),
        "transitions": [{"at": hms(t), "change": c} for t, c in transitions],
        "error_like_lines": [{"at": hms(t), "line": x} for t, x in errors],
        "_ready_times": [t for t, _, _ in ready],
        "_lost_times": [t for t, c in transitions if c.startswith("READY -> ")],
        "_transitions": transitions,
    }


def first_after(times, t0, t1=None):
    for t in times:
        if t >= t0 and (t1 is None or t < t1):
            return t
    return None


def main():
    if len(sys.argv) not in (3, 4):
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = side(read(d / f"lt1-ios-{stamp}.log", IOS))
    gw = side(read(d / f"lt1-android-{stamp}.log", AND))
    prefix = sys.argv[3] if len(sys.argv) == 4 else "lk1-actions"
    actions = read(d / f"{prefix}-{stamp}.log", ACT)

    # Each disruptive action, until the next one.
    disruptive = [(t, x) for t, _, x in actions if re.search(r"relaunch$|iPhone launched rc=\d+$|force-stop|pause \d+ s$|gateway home$", x)]
    cases = []
    ends = [t for t, _, x in actions if x.endswith("run ends")]
    for i, (t0, what) in enumerate(disruptive):
        t_end = disruptive[i + 1][0] if i + 1 < len(disruptive) else next((t for t in ends if t > t0), None)
        start = next((t for t, _, x in actions if t >= t0 and (t_end is None or t < t_end) and (re.search(r" gateway start(ed\b|$)", x) or x.endswith(" resumed") or x.endswith(" front"))), None)
        case = {"action": what, "at": hms(t0)}
        case["iphone_changes"] = [f"{hms(t)} {c}" for t, c in ios["_transitions"] if t >= t0 - 0.5 and (t_end is None or t < t_end)]
        for name, s in (("iphone", ios), ("gateway", gw)):
            lost = first_after(s["_lost_times"], t0 - 0.5, t_end)
            back_from = start if start is not None else t0
            ready = first_after(s["_ready_times"], back_from, t_end)
            case[name] = {
                "loss_noticed_after_s": None if lost is None else round(lost - t0, 2),
                "ready_again_at": None if ready is None else hms(ready),
            }
        if start is not None:
            case["gateway_started_at" if what.endswith("force-stop") or "force-stop (" in what else "recovery_from"] = hms(start)
            both = [first_after(s["_ready_times"], start, t_end) for s in (ios, gw)]
            if all(x is not None for x in both):
                case["ready_both_after_start_s"] = round(max(both) - start, 2)
        else:
            both = [first_after(s["_ready_times"], t0, t_end) for s in (ios, gw)]
            if all(x is not None for x in both):
                case["ready_both_after_action_s"] = round(max(both) - t0, 2)
        cases.append(case)

    for s in (ios, gw):
        s.pop("_ready_times")
        s.pop("_lost_times")
        s.pop("_transitions")
    print(json.dumps({"stamp": stamp, "iphone": ios, "gateway": gw, "actions": [{"at": hms(t), "action": x} for t, _, x in actions], "cases": cases}, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main()
