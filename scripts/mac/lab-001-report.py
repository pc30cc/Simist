#!/usr/bin/env python3
"""Summarise a LAB-001 H2–H5 run (ADR-0006 R9, D04).

Reads the JSON snapshots that lab-001-run.sh wrote into LOG_DIR and prints a PASS/FAIL/UNKNOWN table per hypothesis.
It never reads or writes audio; it only reads the helper's event/score JSON. A PASS here does not establish a
production path (LAB-001). Run only, not by this workstream.

Usage: lab-001-report.py LOG_DIR STAMP
Exit codes (CLAUDE.md): 0 ok, 2 usage.
"""
import json
import pathlib
import sys

THRESHOLD = 0.55  # must match ToneDetector.PRESENT_THRESHOLD


def load(p):
    try:
        return json.loads(pathlib.Path(p).read_text())
    except Exception as e:  # noqa: BLE001 — a missing/garbled snapshot is reported as UNKNOWN, not a crash
        return {"_error": str(e)}


def verdict(ok, *, unknown_if_absent=True):
    if ok is None:
        return "UNKNOWN"
    return "PASS" if ok else "FAIL"


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    d = pathlib.Path(argv[1])
    stamp = argv[2]
    rows = []

    idle = load(d / "h2-idle.json")
    call = load(d / "h2-call.json")
    # H2: interceptable true during the call (and typically false/None while idle).
    icall = call.get("interceptable") if isinstance(call, dict) else None
    rows.append(("H2", verdict(icall is True),
                 f"interceptable idle={idle.get('interceptable')} call={icall} sdk={call.get('sdk')}"))

    st = load(d / "h3h4-selftest.json")
    caps = st.get("capture", []) if isinstance(st, dict) else []
    injs = st.get("inject", []) if isinstance(st, dict) else []
    # H3: some capture method returns the phrase (present flag / score over threshold), not silence.
    best = None
    for c in caps:
        s = c.get("score")
        if s is not None and (best is None or s > best[1]):
            best = (c.get("method"), s)
    h3 = None if not caps else (best is not None and best[1] >= THRESHOLD)
    rows.append(("H3", verdict(h3),
                 (f"best capture {best[0]} score={best[1]:.2f}" if best else "no capture scores") +
                 " (far-end phrase, in-memory; samples discarded)"))

    # H4: an inject method routed to the call's uplink. The authoritative judgement is line C's own detector
    # (recorded by the person); here we report whether injection opened and routed to the call.
    routed = [i for i in injs if i.get("routedToCall")]
    h4 = None if not injs else (len(routed) > 0)
    rows.append(("H4", verdict(h4),
                 "injected & routed to call: " + (", ".join(i.get("method", "?") for i in routed) if routed else "none")
                 + " — confirm on line C's detector"))

    # H5: for each disturbance, whether the helper still responded afterwards (persistence table).
    h5 = []
    for case in ("screen_lock", "process_kill", "wifi_off", "reboot"):
        o = load(d / f"h5-{case}.json")
        alive = isinstance(o, dict) and "sdk" in o
        h5.append(f"{case}={'alive' if alive else 'stopped'}")
    rows.append(("H5", "INFO", "; ".join(h5) if h5 else "not run"))

    print(f"LAB-001 run {stamp}  ({d})")
    print("-" * 72)
    for hid, v, note in rows:
        print(f"  {hid:4} {v:8} {note}")
    print("-" * 72)
    print("Note: results apply only to this device/build. A PASS does not establish a supported production path.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
