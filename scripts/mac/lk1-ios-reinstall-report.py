#!/usr/bin/env python3
"""Check an iPhone reinstall run 2 (lk1-ios-reinstall-run.sh, cases J0-J6; ADR-0007 revision 2; DECISIONS D15).

Usage: lk1-ios-reinstall-report.py LOG_DIR STAMP
       lk1-ios-reinstall-report.py --self-test

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and
lk1-iosreinstall-STAMP.log (the run's actions). Each case runs from its "Jn start" line to the next case's. Prints
JSON: per case, the iPhone's install-check lines, pairing states and moves, READY lines, Noise modes, 'not started'
lines, the gateway's moves, and whether the case's expectation (lk1-ios-reinstall-run.sh header) held; then an overall
result. Exit 0 when every case passed, 1 otherwise. --self-test checks J1/J5's pairing by a person (the gateway's old
pairing removed with or without SEND_REVOKE) over synthetic lines only.
"""
import json
import re
import sys
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(J\d) start$")
READY = re.compile(r"^LK1 READY .*authenticated session=\d+")
STATE = re.compile(r"^LK1 pairing state (\w+);")
MOVE = re.compile(r"^LK1 pairing (\w+) -> (\w+)(?: \((.*)\))?$")
MODE = re.compile(r"^LK1 Noise (PAIRING|RECONNECT) as (initiator|responder)$")
INSTALL = re.compile(r"^LK1 pairing: install check: (.*)$")
NOT_STARTED = re.compile(r"^LK1 not started: ")
START = re.compile(r"^LK1 start: ")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
CODE = re.compile(r"^LK1 pairing confirmation code (\d{6})$")
LISTED = re.compile(r"^(J\d) companion app listed: (\S+)$")
RC = re.compile(r"^(J\d) (adb install -r|devicectl install \(update\)|devicectl uninstall|devicectl install) rc=(\d+)$")
WAITED = re.compile(r"^(J\d) both captures show a move to PAIRED$")
STORED = "PENDING_LOCAL_CONSENT->PAIRED [ERASE_ATTEMPT, PERSIST_PEER]"
FORGOTTEN = "PAIRED->REVOKED [FORGET_PEER, CLOSE_SESSION]"
# Builds with the authenticated Revoke (ADR-0007 decision 10 amendment, PROPOSED) list SEND_REVOKE first.
UNPAIRED_REVOKE = "PAIRED->REVOKED [SEND_REVOKE, FORGET_PEER, CLOSE_SESSION]"
KEEP = "the stored trust belongs to this install"
NOTHING = "this install, no stored trust"
NEW_ID = "new install id written (excluded from backups)"
DELETED_NEW = ("stored trust found and deleted by the app: no install id (a new install, restored app data or another "
               "phone) (status 0)")
NONE_NEW = "no stored trust; no install id (a new install, restored app data or another phone)"


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def read(path, rx):
    out, seen = [], set()
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1], g[3] if len(g) == 5 else None))
    return out


def summary(lines):
    s = {"install_check": [], "states": [], "moves": [], "ready": 0, "modes": [], "not_started": 0, "starts": 0,
         "codes": [], "unauthenticated": 0, "pids": []}
    for _, x, pid in lines:
        if pid and pid not in s["pids"]:
            s["pids"].append(pid)
        if m := INSTALL.match(x):
            s["install_check"].append(m.group(1))
        elif m := STATE.match(x):
            s["states"].append(m.group(1))
        elif m := MOVE.match(x):
            s["moves"].append(f"{m.group(1)}->{m.group(2)}" + (f" [{m.group(3)}]" if m.group(3) else ""))
        elif READY.match(x):
            s["ready"] += 1
        elif m := MODE.match(x):
            s["modes"].append(f"{m.group(1)} {m.group(2)}")
        elif NOT_STARTED.match(x):
            s["not_started"] += 1
        elif START.match(x):
            s["starts"] += 1
        elif m := CODE.match(x):
            s["codes"].append(m.group(1))
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
    return s


def by_pid(lines):
    out = {}
    for e in lines:
        out.setdefault(e[2], []).append(e)
    return [summary(v) for v in out.values()]


def reconnected(gw, io):
    return {
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "RECONNECT, no PAIRING": "RECONNECT initiator" in io["modes"] and "RECONNECT responder" in gw["modes"]
        and not any(m.startswith("PAIRING") for m in gw["modes"] + io["modes"]),
        "the install check kept the stored trust": KEEP in io["install_check"],
        "nothing deleted": not any(c.startswith("stored trust found") for c in io["install_check"]),
    }


def paired_by_person(gw, io, waited):
    return {
        "the gateway's old pairing removed by its debug switch": FORGOTTEN in gw["moves"] or UNPAIRED_REVOKE in gw["moves"],
        "the script saw both phones move to PAIRED": waited,
        "PAIRING ran (iPhone initiator)": "PAIRING initiator" in io["modes"],
        "both stored at key confirmation, no button": STORED in gw["moves"] and STORED in io["moves"],
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "one handshake-check code on each phone, equal": len(gw["codes"]) >= 1 and gw["codes"][-1:] == io["codes"][-1:],
    }


def _self_test():
    """J1/J5 (paired_by_person) over synthetic lines: the gateway's Unpair by its debug switch counts on builds without
    the authenticated Revoke (FORGET_PEER, CLOSE_SESSION) and with it (SEND_REVOKE listed first); no Unpair fails."""
    io = summary([(1.0, "LK1 Noise PAIRING as initiator", "101"),
                  (2.0, "LK1 pairing PENDING_LOCAL_CONSENT -> PAIRED (ERASE_ATTEMPT, PERSIST_PEER)", "101"),
                  (2.1, "LK1 READY v1.1 limit 4096 authenticated session=7", "101"),
                  (2.2, "LK1 pairing confirmation code 123456", "101")])
    paired = [(2.0, "LK1 pairing PENDING_LOCAL_CONSENT -> PAIRED (ERASE_ATTEMPT, PERSIST_PEER)", "900"),
              (2.1, "LK1 READY v1.1 limit 4096 authenticated session=7", "900"),
              (2.2, "LK1 pairing confirmation code 123456", "900")]
    for unpair in ("FORGET_PEER, CLOSE_SESSION", "SEND_REVOKE, FORGET_PEER, CLOSE_SESSION"):
        gw = summary([(0.5, f"LK1 pairing PAIRED -> REVOKED ({unpair})", "900")] + paired)
        c = paired_by_person(gw, io, True)
        assert all(c.values()), (unpair, c)
    c = paired_by_person(summary(paired), io, True)
    assert [k for k, v in c.items() if not v] == ["the gateway's old pairing removed by its debug switch"], c
    print("self-test: OK (J1/J5: the gateway's Unpair with and without SEND_REVOKE, and none; synthetic lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    acts = read(d / f"lk1-iosreinstall-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x, _ in acts if (m := CASE.match(x))]
    end = max([e[0] for e in acts + ios + gw] + [0]) + 1
    listed = {m.group(1): m.group(2) for _, x, _ in acts if (m := LISTED.match(x))}
    rcs = {(m.group(1), m.group(2)): int(m.group(3)) for _, x, _ in acts if (m := RC.match(x))}
    waited = {m.group(1) for _, x, _ in acts if (m := WAITED.match(x))}
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        g = summary([e for e in gw if t0 <= e[0] < t1])
        case_ios = [e for e in ios if t0 <= e[0] < t1]
        o = summary(case_ios)
        procs = by_pid(case_ios)
        if name == "J0":
            first = procs[-1] if procs else summary([])
            c = {
                "adb install -r rc=0": rcs.get(("J0", "adb install -r")) == 0,
                "devicectl install (update) rc=0": rcs.get(("J0", "devicectl install (update)")) == 0,
                "the earlier build's record deleted by the app (no install id yet), or none stored":
                    DELETED_NEW in first["install_check"] or NONE_NEW in first["install_check"],
                "an install id written": NEW_ID in first["install_check"],
                "the iPhone starts no session (not started)": first["not_started"] >= 1 and first["starts"] == 0,
                "no READY": o["ready"] == 0,
            }
        elif name in ("J1", "J5"):
            c = paired_by_person(g, o, name in waited)
        elif name in ("J2", "J6"):
            c = reconnected(g, o)
        elif name == "J3":
            c = {"devicectl uninstall rc=0": rcs.get(("J3", "devicectl uninstall")) == 0,
                 "the app is no longer listed": listed.get("J3") == "0"}
        elif name == "J4":
            first = procs[0] if procs else summary([])
            second = procs[1] if len(procs) > 1 else summary([])
            c = {
                "devicectl install rc=0": rcs.get(("J4", "devicectl install")) == 0,
                "the app is listed again": listed.get("J4") == "1",
                "first launch: the old record found and deleted by the app (no install id)":
                    DELETED_NEW in first["install_check"],
                "first launch: a new install id written": NEW_ID in first["install_check"],
                "first launch: no pairing state loaded, not started": not first["states"] and first["not_started"] >= 1
                and first["starts"] == 0,
                "second launch: this install, no stored trust (the item is gone)": NOTHING in second["install_check"],
                "second launch: not started": second["not_started"] >= 1 and second["starts"] == 0,
                "no READY": o["ready"] == 0,
            }
        else:
            c = {}
        c["no unauthenticated session"] = g["unauthenticated"] == 0 and o["unauthenticated"] == 0
        cases[name] = {"result": "PASS" if all(c.values()) else "FAIL", "checks": c, "gateway": g, "ios": o,
                       "ios_processes": len(procs)}
    missing = [f"J{i}" for i in range(7) if f"J{i}" not in cases]
    ok = not missing and all(v["result"] == "PASS" for v in cases.values())
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "listed": listed,
                      "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
