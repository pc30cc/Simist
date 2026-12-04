#!/usr/bin/env python3
"""Check a gateway key-storage device run (lk1-keystore-run.sh; PAIRING.md section 8; ADR-0005 item 6).

Usage: lk1-keystore-report.py LOG_DIR STAMP

Reads lt1-android-STAMP.log (gateway, SCLinkTest tag) and lk1-keystore-STAMP.log (the run's actions). Each case runs
from its "Kn start" line to the next case's, the last one to "keystore run ends". Prints JSON: per case, the action
lines it checks, what the gateway logged (pairing record loads, new keys, unreadable records, pairing states and
transitions, "not started" refusals, unauthenticated-session lines) and whether the case's expectation
(lk1-keystore-run.sh header) held; then the keyguard samples and an overall result. Exit 0 when every case passed,
1 otherwise.
"""
import json
import re
import sys
from pathlib import Path

AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(K\d) start$")
END = "keystore run ends"
KEYGUARD = re.compile(r"^gateway screen: isKeyguardShowing=(\w+)$")
STATE = re.compile(r"^LK1 pairing state (\w+); trust sealed by a Keystore key \((\w+)\)$")
MOVE = re.compile(r"^LK1 pairing (\w+) -> (\w+)(?: \((.*)\))?$")
NEW_KEY = "LK1 pairing: no stored trust: new gateway key"
UNREADABLE = re.compile(r"^LK1 pairing: stored trust unreadable \((.*)\): cleared, new gateway key, pairing required$")
NOT_STARTED = re.compile(r"^LK1 not started: (no pairing|pairing \w+)")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
RECORD = "./no_backup/trust-v1.bin"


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
    s = {"states": [], "moves": [], "new_key": 0, "unreadable": [], "not_started": [], "unauthenticated": 0}
    for _, x in lines:
        if m := STATE.match(x):
            s["states"].append(f"{m.group(1)} ({m.group(2)})")
        elif m := MOVE.match(x):
            s["moves"].append(f"{m.group(1)}->{m.group(2)}" + (f" [{m.group(3)}]" if m.group(3) else ""))
        elif x == NEW_KEY:
            s["new_key"] += 1
        elif m := UNREADABLE.match(x):
            s["unreadable"].append(m.group(1))
        elif m := NOT_STARTED.match(x):
            s["not_started"].append(m.group(1))
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
    return s


def action(acts, prefix):
    """The text after PREFIX in the first action line that starts with it, or None."""
    return next((x[len(prefix):].strip() for x in acts if x.startswith(prefix)), None)


def files(acts, label):
    f = action(acts, f"{label} app files:")
    return [] if f in (None, "none") else f.split()


def cancelled(g):
    return any(m.startswith("PENDING_LOCAL_CONSENT->UNPAIRED [ERASE_ATTEMPT]") for m in g["moves"])


def expect(name, g, acts):
    if name == "K1":
        flags = (action(acts, "K1 package flags:") or "") + " " + (action(acts, "K1 package pkgFlags:") or "")
        manifest = action(acts, "K1 manifest:") or ""
        return {
            "package flags read": flags.startswith("flags=[") and "pkgFlags=[" in flags,
            "no ALLOW_BACKUP in the installed package's flags": flags.startswith("flags=[") and "ALLOW_BACKUP" not in flags,
            "manifest: allowBackup=false": "android:allowBackup=false" in manifest,
            "manifest names the data-extraction rules": "android:dataExtractionRules=" in manifest,
        }
    if name == "K2":
        size = action(acts, "K2 record size:")
        return {
            "the record is no_backup/trust-v1.bin": RECORD in files(acts, "K2"),
            "the record is not empty": (size or "").isdigit() and int(size) > 0,
        }
    if name == "K3":
        return {
            "the record loads after a restart": len(g["states"]) >= 1,
            "no new key, no unreadable record": g["new_key"] == 0 and not g["unreadable"],
            "window opened and cancelled": any(m.endswith("->PENDING_LOCAL_CONSENT") for m in g["moves"]) and cancelled(g),
        }
    if name == "K4":
        copied = action(acts, "K4 record copied on the phone") or ""
        return {
            "old record copied on the phone first": copied.startswith("rc=0") and not copied.endswith("( bytes)"),
            "adb uninstall rc=0": action(acts, "K4 adb uninstall") == "rc=0",
            "package gone after the uninstall": action(acts, "K4 package listed after uninstall:") == "0",
            "adb install rc=0": action(acts, "K4 adb install") == "rc=0",
            "no record after the reinstall": RECORD not in files(acts, "K4"),
            "the session without the opt-in does not start: no pairing": "no pairing" in g["not_started"],
            "Pair an iPhone makes a new gateway key": g["new_key"] == 1 and not g["unreadable"],
            "window opened and cancelled": "UNPAIRED->PENDING_LOCAL_CONSENT" in g["moves"] and cancelled(g),
            "a new record is stored": RECORD in files(acts, "K4-after"),
        }
    if name == "K5":
        return {
            "old record written back rc=0": action(acts, "K5 old record written back") == "rc=0",
            "the old record does not open with the new install's key":
                g["unreadable"] == ["stored trust does not open"],
            "pairing state REPAIR_REQUIRED": any(s.startswith("REPAIR_REQUIRED") for s in g["states"]),
            "no 'no stored trust' line (the record was there)": g["new_key"] == 0,
            "Pair an iPhone from REPAIR_REQUIRED, then Cancel": "REPAIR_REQUIRED->PENDING_LOCAL_CONSENT" in g["moves"]
            and cancelled(g),
            "the copy is deleted from the phone": action(acts, "K5 copy deleted") == "rc=0"
            and action(acts, "K5 copy left on the phone:") == "0",
        }
    return {"known case": False}


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    timed = read(d / f"lk1-keystore-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x in timed if (m := CASE.match(x))]
    end = next((t for t, x in timed if x == END), None)
    keyguard = [m.group(1) for _, x in timed if (m := KEYGUARD.match(x))]
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else (end if end is not None else t0 + 120)
        g = summary([e for e in gw if t0 <= e[0] < t1])
        acts = [x for t, x in timed if t0 <= t < t1]
        checks = expect(name, g, acts)
        checks["no unauthenticated session"] = g["unauthenticated"] == 0
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks, "gateway": g}
    missing = [n for n in ("K1", "K2", "K3", "K4", "K5") if n not in cases]
    screens_on = len(keyguard) == 2 and all(k == "false" for k in keyguard)
    ok = not missing and end is not None and screens_on and all(c["result"] == "PASS" for c in cases.values())
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "run_ended": end is not None,
                      "gateway_keyguard": keyguard, "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
