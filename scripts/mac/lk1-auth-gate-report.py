#!/usr/bin/env python3
"""Check an auth gate device run (lk1-auth-gate-run.sh; PAIRING.md section 8) from capture-lt1.sh logs.

Usage: lk1-auth-gate-report.py LOG_DIR STAMP

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and
lk1-authgate-STAMP.log (the run's actions). Each case runs from its "Un start" line to the next case's, the last one to
"auth gate run ends". Prints JSON: per case, what each phone logged (session starts, "not started" refusals,
advertising, READY lines, pairing transitions, unauthenticated-session lines) and whether the case's expectation
(lk1-auth-gate-run.sh header) held; then the gateway's keyguard samples and an overall result. Exit 0 when every case
passed, 1 otherwise. The phones' and the Mac's clocks are not synchronised (about +-0.1 s); the actions are seconds
apart.
"""
import json
import re
import sys
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(U\d) start$")
END = "auth gate run ends"
KEYGUARD = re.compile(r"^gateway screen: isKeyguardShowing=(\w+)$")
READY = re.compile(r"^LK1 READY")
# The iPhone logs "LK1 start: …", the gateway "start: GATT server, …".
START = re.compile(r"^(?:LK1 )?start: (.*)$")
NOT_STARTED = re.compile(r"^LK1 not started: (no pairing|pairing \w+)")
ADVERTISING = re.compile(r"^advertising service")
MOVE = re.compile(r"^LK1 pairing (\w+) -> (\w+)(?: \((.*)\))?$")
NEW_KEY = "LK1 pairing: no stored trust: new gateway key"
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
GW_UNAUTH_START = "GATT server, unauthenticated LK1 session test"
GW_PAIRING_START = "GATT server, LK1 session, Noise handshake (stored gateway key, pairing PENDING_LOCAL_CONSENT)"


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def read(path, rx):
    out, seen = [], set()
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        # A restarted logcat can replay its buffer into the same file: an identical line is the same entry again.
        if m and line not in seen:
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1]))
    return out


def summary(lines):
    s = {"starts": [], "not_started": [], "advertising": 0, "ready": 0, "moves": [], "new_gateway_key": 0,
         "unauthenticated": 0}
    for _, x in lines:
        if m := START.match(x):
            s["starts"].append(m.group(1))
        elif m := NOT_STARTED.match(x):
            s["not_started"].append(m.group(1))
        elif ADVERTISING.match(x):
            s["advertising"] += 1
        elif READY.match(x):
            s["ready"] += 1
        elif m := MOVE.match(x):
            s["moves"].append(f"{m.group(1)}->{m.group(2)}" + (f" [{m.group(3)}]" if m.group(3) else ""))
        elif x == NEW_KEY:
            s["new_gateway_key"] += 1
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
    return s


def expect(name, gw, io):
    no_ready = {"no READY on either phone": gw["ready"] == 0 and io["ready"] == 0}
    iphone_idle = {"the iPhone starts no session": not io["starts"]}
    if name == "U1":
        return {
            "the iPhone refuses: 'not started: pairing <state>' despite the opt-in":
                any(n.startswith("pairing ") for n in io["not_started"]),
            "the iPhone has no unauthenticated session": io["unauthenticated"] == 0,
        } | iphone_idle | no_ready
    if name == "U2":
        return {
            "the gateway refuses: 'not started: no pairing'": "no pairing" in gw["not_started"],
            "the gateway starts no session": not gw["starts"],
            "the gateway does not advertise": gw["advertising"] == 0,
            "no unauthenticated session": gw["unauthenticated"] == 0 and io["unauthenticated"] == 0,
        } | iphone_idle | no_ready
    if name == "U3":
        return {
            "the gateway starts the unauthenticated development session": GW_UNAUTH_START in gw["starts"],
            "the gateway advertises": gw["advertising"] >= 1,
        } | iphone_idle | no_ready
    if name == "U4":
        return {
            "a new gateway key is made (U2's pm clear removed the stored one)": gw["new_gateway_key"] == 1,
            "pairing window opens: UNPAIRED -> PENDING_LOCAL_CONSENT": "UNPAIRED->PENDING_LOCAL_CONSENT" in gw["moves"],
            "the Noise session starts on the stored gateway key": GW_PAIRING_START in gw["starts"],
            "Cancel: PENDING_LOCAL_CONSENT -> UNPAIRED": "PENDING_LOCAL_CONSENT->UNPAIRED [ERASE_ATTEMPT]" in gw["moves"],
            "no unauthenticated session": gw["unauthenticated"] == 0 and io["unauthenticated"] == 0,
        } | iphone_idle | no_ready
    return {"known case": False}


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    acts = read(d / f"lk1-authgate-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x in acts if (m := CASE.match(x))]
    end = next((t for t, x in acts if x == END), None)
    keyguard = [m.group(1) for _, x in acts if (m := KEYGUARD.match(x))]
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else (end if end is not None else t0 + 60)
        g = summary([e for e in gw if t0 <= e[0] < t1])
        o = summary([e for e in ios if t0 <= e[0] < t1])
        checks = expect(name, g, o)
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks, "gateway": g, "ios": o}
    missing = [n for n in ("U1", "U2", "U3", "U4") if n not in cases]
    screens_on = len(keyguard) == 2 and all(k == "false" for k in keyguard)
    ok = not missing and end is not None and screens_on and all(c["result"] == "PASS" for c in cases.values())
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "run_ended": end is not None,
                      "gateway_keyguard": keyguard, "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
