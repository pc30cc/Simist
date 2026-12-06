#!/usr/bin/env python3
"""Check a SIM-CONTROL-0 pre-flight (sim-control-preflight.sh; docs/lab/SIM-CONTROL-1.md section 7).

Usage: sim-control-preflight-report.py LOG_DIR STAMP

Reads the same three logs as sim-control-report.py (sim-control-STAMP.log, sim-cmd-android-STAMP.log,
lt1-ios-STAMP.log) and judges the no-SIM cases N0-N4: every SMS or call command reaches the gateway over the link and
is refused before any platform send or dial (nothing submitted, no call observed), duplicates and stale commands are
answered as such, and the iPhone shows each answer. A refusal for a missing permission instead of SIM_UNAVAILABLE is
CONDITIONAL (the SIM step was not reached). Also checks the run's own guard line (every SIM slot ABSENT) and runs the
privacy scan with the fictional destination's digits. Exit 0 when no case FAILED, the guard held and the scan is
clean; 1 otherwise. A pre-flight is never evidence for a real SMS or call (SIM-CONTROL-1 is). The parsers and the
privacy scan are sim-control-report.py's (padded and unpadded logcat tags; the run's own capture STAMP is not counted
as a phone number).
"""
import importlib.util
import json
import os
import re
import sys
from pathlib import Path

FICTIONAL_DIGITS = "12025550123"
_spec = importlib.util.spec_from_file_location("simreport", Path(__file__).with_name("sim-control-report.py"))
R = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(R)

GUARD = re.compile(r"^SIM-CONTROL-0 guard: gsm\.sim\.state=(\S+)$")
SIM_STEP = ("SIM_UNAVAILABLE",)
EARLIER = ("PERMISSION_MISSING",)
CODES = {"SIM_UNAVAILABLE": "ERROR_CODE_SIM_UNAVAILABLE", "PERMISSION_MISSING": "ERROR_CODE_PERMISSION_REVOKED"}
ISSUES = {"SIM_UNAVAILABLE": "sim_unavailable", "PERMISSION_MISSING": "permission_missing"}


def ios_op(i, op, kind):
    return [f for _, _, e, f in i if e == "op" and f.get("op") == op and f.get("kind") == kind]


def refused_case(g, i, kind_gw, kind_ios, label):
    cmds = R.gw(g, "COMMAND", kind=kind_gw, fresh="true", replayed="false")
    c = cmds[0] if cmds else {}
    refusal = c.get("refusal", "-")
    op = c.get("op", "-")[:8]
    ups = R.gw(g, "UPDATE", op=op, state="OPERATION_STATE_REFUSED")
    phases = ios_op(i, op, kind_ios)
    checks = {
        f"gateway: one fresh {label} command": len(cmds) == 1,
        "gateway: refused before the platform": c.get("state") == "REFUSED" and refusal in SIM_STEP + EARLIER,
        "gateway: refused at the SIM step (SIM_UNAVAILABLE)": refusal in SIM_STEP,
        "gateway: REFUSED update with the matching code": any(u.get("error") == CODES.get(refusal) for u in ups),
        "iPhone: refused with the matching issue": any(f.get("phase") == "refused" and f.get("issue") == ISSUES.get(refusal)
                                                       for f in phases),
    }
    return checks, {"op": op, "refusal": refusal}, ("gateway: refused at the SIM step (SIM_UNAVAILABLE)",)


def case(name, g, i):
    if name == "N0":
        sims = [int(f.get("sims", "-1")) for f in R.gw(g, "STATUS")]
        isims = [int(f.get("sims", "-1")) for _, _, e, f in i if e == "status"]
        return {"gateway: device_status with 0 SIMs": 0 in sims,
                "iPhone: status with 0 SIMs": 0 in isims}, {"sims": sims, "iphone_sims": isims}, ()
    if name == "N1":
        checks, info, cond = refused_case(g, i, "SMS_SEND", "smsSend", "SMS")
        checks["gateway: nothing submitted (SC-TEL)"] = not R.gw(g, "SMS_SUBMIT", state=("SUBMITTED", "SUBMITTING"))
        return checks, info, cond
    if name == "N2":
        replays = R.gw(g, "COMMAND", kind="SMS_SEND", replayed="true")
        return {"gateway: answered as a replay": len(replays) >= 1,
                "gateway: nothing submitted (SC-TEL)": not R.gw(g, "SMS_SUBMIT", state=("SUBMITTED", "SUBMITTING")),
                "gateway: duplicate update sent": bool(R.gw(g, "UPDATE", dup="true")),
                "iPhone: the debug resend was sent": any(e == "debug" and f.get("sent") == "true" for _, _, e, f in i)}, \
            {"replays": len(replays)}, ()
    if name == "N3":
        refused = R.gw(g, "COMMAND", kind="SMS_SEND", state="REFUSED", refusal="STALE_COMMAND", fresh="false")
        op = refused[0]["op"][:8] if refused else "-"
        return {"gateway: refused as stale": len(refused) >= 1,
                "gateway: nothing submitted (SC-TEL)": not R.gw(g, "SMS_SUBMIT", state=("SUBMITTED", "SUBMITTING")),
                "gateway: REFUSED COMMAND_EXPIRED sent": bool(R.gw(g, "UPDATE", op=op, state="OPERATION_STATE_REFUSED",
                                                                error="ERROR_CODE_COMMAND_EXPIRED")),
                "iPhone: refused, command_expired": any(f.get("op") == op and f.get("phase") == "refused"
                                                        and f.get("issue") == "command_expired" for _, _, _, f in i)}, \
            {"op": op}, ()
    if name == "N4":
        checks, info, cond = refused_case(g, i, "CALL_PLACE", "callDial", "call")
        checks["gateway: no call observed"] = not R.gw(g, "CALL")
        return checks, info, cond
    return None, {}, ()


def report(d, stamp):
    d = Path(d)
    act_path, gw_path, ios_path = d / f"sim-control-{stamp}.log", d / f"sim-cmd-android-{stamp}.log", d / f"lt1-ios-{stamp}.log"
    g_all = R.read(gw_path, R.AND, tagged=True)
    i_all = []
    if ios_path.exists():
        for line in ios_path.read_text(errors="replace").splitlines():
            if m := R.IOS.match(line):
                ev, f = R.fields(m.group(4))
                if "=" in ev:
                    k, v = ev.split("=", 1)
                    f = {k: v, **f}
                    ev = k
                i_all.append((R.secs(*m.groups()[:3]), None, ev, f))
    starts, ends, skipped, guard = {}, {}, set(), None
    for line in act_path.read_text(errors="replace").splitlines() if act_path.exists() else []:
        m = R.ACT.match(line)
        if not m:
            continue
        t, x = R.secs(*m.groups()[:3]), m.group(4)
        if s := GUARD.match(x):
            guard = s.group(1)
        elif s := R.START.match(x):
            starts[s.group(1)] = t
        elif s := R.END.match(x):
            ends[s.group(1)] = t
        elif s := R.SKIPPED.match(x):
            skipped.add(s.group(1))
    slots = [v for v in (guard or "").split(",") if v]
    guard_ok = bool(slots) and all(v == "ABSENT" for v in slots)
    report = {"stamp": stamp, "kind": "SIM-CONTROL-0 pre-flight (no SIM; never evidence for a real SMS or call)",
              "guard": {"gsm.sim.state": guard, "every_slot_absent": guard_ok}, "cases": {}}
    worst_fail = not guard_ok
    for name in ["N0", "N1", "N2", "N3", "N4"]:
        if name not in starts or name in skipped:
            report["cases"][name] = {"status": "NOT_RUN"}
            continue
        t0, t1 = starts[name], ends.get(name, float("inf"))
        g = [x for x in g_all if t0 <= x[0] <= t1]
        i = [x for x in i_all if t0 <= x[0] <= t1]
        checks, info, conditional = case(name, g, i)
        status = R.verdict(checks, conditional)
        worst_fail |= status == "FAIL"
        report["cases"][name] = {"status": status, "checks": checks, **info,
                                 "gateway_lines": len(g), "iphone_lines": len(i)}
    os.environ["SC_TEST_LINE"] = FICTIONAL_DIGITS
    hits, exact = R.privacy([act_path, gw_path, ios_path], stamp)
    clean = not any(hits.values())
    report["privacy"] = {"phone_like_lines": hits, "fictional_destination_checked": exact, "clean": clean}
    failed = worst_fail or not clean
    report["result"] = "FAIL" if failed else "PASS (cases above; NOT_RUN is not evidence)"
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
