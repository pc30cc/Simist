#!/usr/bin/env python3
"""Check a SIM-CONTROL-0 pre-flight (sim-control-preflight.sh; docs/lab/SIM-CONTROL-1.md section 7).

Usage: sim-control-preflight-report.py LOG_DIR STAMP
       sim-control-preflight-report.py --self-test

Reads the same three logs as sim-control-report.py (sim-control-STAMP.log, sim-cmd-android-STAMP.log,
lt1-ios-STAMP.log) and judges the no-SIM cases N0-N4: every SMS or call command reaches the gateway over the link and
is refused before any platform send or dial (nothing submitted, no call observed), duplicates and stale commands are
answered as such, and the iPhone shows each answer. A refusal for a missing permission instead of SIM_UNAVAILABLE is
CONDITIONAL (the SIM step was not reached). Also checks the run's own guard line (every SIM slot ABSENT) and runs the
privacy scan with the fictional destination's digits. Exit 0 when no case FAILED, the guard held and the scan is
clean; 1 otherwise. A pre-flight is never evidence for a real SMS or call (SIM-CONTROL-1 is). The parsers and the
privacy scan are sim-control-report.py's (padded and unpadded logcat tags; the run's own capture STAMP in the run log's
"begins (capture STAMP," line is not counted as a phone number, every other run of 7+ digits on that line is).
--self-test checks the report on synthetic lines only.
"""
import importlib.util
import json
import os
import re
import sys
import tempfile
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


# ---------------------------------------------------------------- self test (synthetic lines only)
# The line formats and helpers are sim-control-report.py's (R._gw_line, R._ios_line, R._write_run): logcat tags padded
# and unpadded, idevicesyslog lines with and without the image name. The destination is the fictional +1 202 555 0123.

_N_OP = {"N1": "aa01c0debeefbeefbeefbeefbeefbeef", "N3": "aa03c0debeefbeefbeefbeefbeefbeef",
         "N4": "aa04c0debeefbeefbeefbeefbeefbeef"}


def _fixture(refusal="SIM_UNAVAILABLE", guard="ABSENT,ABSENT"):
    """A pre-flight in which every case PASSes (SIM-CONTROL-1.md section 7)."""
    code, issue = CODES[refusal], ISSUES[refusal]
    E = []

    def act(s, x):
        E.append(("A", s, x))

    def gw_(s, tag, x):
        E.append(("G", s, tag, x))

    def io(s, x):
        E.append(("I", s, x))

    if guard is not None:
        act(0, f"SIM-CONTROL-0 guard: gsm.sim.state={guard}")
    act(0.1, f"SIM-CONTROL-0 begins (capture {R._STAMP}, no SIM, fictional destination, cases N0 N1 N2 N3 N4)")
    act(0.2, "gateway holds the dialer role: no")
    act(1, "N0 start")
    gw_(5, "SC-CMD", "STATUS sims=0 features=8 roles=0")
    io(5.1, "status sims=0 features=[1, 2, 3] roles=0")
    act(8, "N0 step done: iPhone: LK1 session tab > Command test (development) > Refresh status.")
    act(13, "N0 end")
    op = _N_OP["N1"]
    act(60, "N1 start")
    io(69.9, f"op={op[:8]} kind=smsSend phase=sending rev=0 dup=false issue=-")
    gw_(70, "SC-TEL", f"SMS_SUBMIT op={op} state=REFUSED refusal={refusal} replayed=false")
    gw_(70.001, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=REFUSED refusal={refusal} replayed=false fresh=true")
    gw_(70.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_REFUSED rev=128 "
                         f"dup=false error={code}")
    io(70.02, f"op={op[:8]} kind=smsSend phase=refused rev=128 dup=false issue={issue}")
    act(75, "N1 step done: iPhone: type the fictional number +1 202 555 0123 and the text 'preflight', tap 'Send SMS once'.")
    act(85, "N1 end")
    act(100, "N2 start")
    io(110, f"debug resend op={op[:8]} sent=true")
    gw_(110.1, "SC-TEL", f"SMS_SUBMIT op={op} state=REFUSED refusal={refusal} replayed=true")
    gw_(110.101, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=REFUSED refusal={refusal} replayed=true fresh=true")
    gw_(110.11, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_REFUSED rev=128 "
                          f"dup=true error={code}")
    io(110.12, f"op={op[:8]} kind=smsSend phase=refused rev=128 dup=true issue={issue}")
    act(125, "N2 end")
    op = _N_OP["N3"]
    act(150, "N3 start")
    io(159.9, f"op={op[:8]} kind=smsSend phase=sending rev=0 dup=false issue=-")
    gw_(160, "SC-TEL", f"SMS_SUBMIT op={op} state=REFUSED refusal=STALE_COMMAND replayed=false")
    gw_(160.001, "SC-CMD", f"COMMAND op={op} kind=SMS_SEND state=REFUSED refusal=STALE_COMMAND replayed=false fresh=false")
    gw_(160.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_REFUSED rev=128 "
                          "dup=false error=ERROR_CODE_COMMAND_EXPIRED")
    io(160.02, f"op={op[:8]} kind=smsSend phase=refused rev=128 dup=false issue=command_expired")
    act(175, "N3 end")
    op = _N_OP["N4"]
    act(200, "N4 start")
    io(209.9, f"op={op[:8]} kind=callDial phase=sending rev=0 dup=false issue=-")
    gw_(210, "SC-TEL", f"CALL_COMMAND op={op} kind=CALL_PLACE state=REFUSED refusal={refusal} replayed=false")
    gw_(210.001, "SC-CMD", f"COMMAND op={op} kind=CALL_PLACE state=REFUSED refusal={refusal} replayed=false fresh=true")
    gw_(210.01, "SC-CMD", f"UPDATE op={op[:8]} kind=OPERATION_KIND_CALL_DIAL state=OPERATION_STATE_REFUSED rev=128 "
                          f"dup=false error={code}")
    io(210.02, f"op={op[:8]} kind=callDial phase=refused rev=128 dup=false issue={issue}")
    act(225, "N4 end")
    act(226, "SIM-CONTROL-0 ends")
    return E


def _run(E, **kw):
    with tempfile.TemporaryDirectory() as d:
        return report(R._write_run(d, E, **kw), R._STAMP)


def _expect(r, name, status, failing=()):
    c = r["cases"][name]
    assert c["status"] == status, (name, status, c)
    got = sorted(k for k, v in c.get("checks", {}).items() if not v)
    assert got == sorted(failing), (name, got, sorted(failing))


def _self_test():
    old = os.environ.get("SC_TEST_LINE")
    try:
        E = _fixture()
        r = _run(E)
        for name in ["N0", "N1", "N2", "N3", "N4"]:
            _expect(r, name, "PASS")
            assert r["cases"][name]["gateway_lines"] > 0 and r["cases"][name]["iphone_lines"] > 0, (name, r["cases"][name])
        assert r["guard"] == {"gsm.sim.state": "ABSENT,ABSENT", "every_slot_absent": True}, r["guard"]
        assert r["result"].startswith("PASS"), r
        # The stamp in the begins line and the fictional number typed with spaces in the N1 step line are not hits.
        assert r["privacy"] == {"phone_like_lines": {f"sim-control-{R._STAMP}.log": 0, f"sim-cmd-android-{R._STAMP}.log": 0,
                                                     f"lt1-ios-{R._STAMP}.log": 0},
                                "fictional_destination_checked": True, "clean": True}, r["privacy"]
        assert _run(E, padded=False, image=False) == r
        fails = [
            ("N0", R._without(E, "STATUS sims=0"), ["gateway: device_status with 0 SIMs"]),
            ("N0", R._without(E, "status sims=0"), ["iPhone: status with 0 SIMs"]),
            ("N1", R._without(E, "op=aa01c0de kind=OPERATION_KIND_SMS_SEND state=OPERATION_STATE_REFUSED", "dup=false"),
             ["gateway: REFUSED update with the matching code"]),
            ("N1", R._without(E, "op=aa01c0de kind=smsSend phase=refused", "dup=false"),
             ["iPhone: refused with the matching issue"]),
            ("N1", E + [("G", 70.2, "SC-TEL", f"SMS_SUBMIT op={_N_OP['N1']} state=SUBMITTING refusal=- replayed=false")],
             ["gateway: nothing submitted (SC-TEL)"]),
            ("N2", R._without(E, "debug resend"), ["iPhone: the debug resend was sent"]),
            ("N2", R._without(E, "dup=true error="), ["gateway: duplicate update sent"]),
            ("N3", R._without(E, "ERROR_CODE_COMMAND_EXPIRED"), ["gateway: REFUSED COMMAND_EXPIRED sent"]),
            ("N4", E + [("G", 211, "SC-CMD", "CALL ref=ca11e0d4 status=CALL_STATUS_CONNECTING rev=1 actions=1")],
             ["gateway: no call observed"]),
            ("N4", R._without(E, "kind=CALL_PLACE", "fresh=true"),
             ["gateway: one fresh call command", "gateway: refused before the platform",
              "gateway: refused at the SIM step (SIM_UNAVAILABLE)", "gateway: REFUSED update with the matching code",
              "iPhone: refused with the matching issue"]),
            # One variant for each check that the variants above do not fail on its own or in a set.
            ("N1", R._without(E, "kind=SMS_SEND state=REFUSED refusal=SIM_UNAVAILABLE replayed=false fresh=true"),
             ["gateway: one fresh SMS command", "gateway: refused before the platform",
              "gateway: refused at the SIM step (SIM_UNAVAILABLE)", "gateway: REFUSED update with the matching code",
              "iPhone: refused with the matching issue"]),
            ("N2", R._without(E, "replayed=true fresh=true"), ["gateway: answered as a replay"]),
            ("N2", E + [("G", 111, "SC-TEL", f"SMS_SUBMIT op={_N_OP['N1']} state=SUBMITTING refusal=- replayed=true")],
             ["gateway: nothing submitted (SC-TEL)"]),
            ("N3", R._without(E, "refusal=STALE_COMMAND replayed=false fresh=false"),
             ["gateway: refused as stale", "gateway: REFUSED COMMAND_EXPIRED sent", "iPhone: refused, command_expired"]),
            ("N3", E + [("G", 161, "SC-TEL", f"SMS_SUBMIT op={_N_OP['N3']} state=SUBMITTED refusal=- replayed=false")],
             ["gateway: nothing submitted (SC-TEL)"]),
            ("N3", R._without(E, "issue=command_expired"), ["iPhone: refused, command_expired"]),
        ]
        for name, variant, failing in fails:
            rv = _run(variant)
            _expect(rv, name, "FAIL", failing)
            assert rv["result"] == "FAIL", (name, failing)
            for other in ["N0", "N1", "N2", "N3", "N4"]:
                if other != name:
                    _expect(rv, other, "PASS")
        # PERMISSION_MISSING instead of SIM_UNAVAILABLE: CONDITIONAL (the SIM step was not reached), not a failed run.
        rv = _run(_fixture(refusal="PERMISSION_MISSING"))
        conds = [(name, ["gateway: refused at the SIM step (SIM_UNAVAILABLE)"]) for name in ["N1", "N4"]]
        for name, failing in conds:
            _expect(rv, name, "CONDITIONAL", failing)
        assert rv["result"].startswith("PASS"), rv["result"]
        # Every check of every case is the failing check of at least one variant (exact failing sets): a check loosened
        # to always hold is caught, and a check added without a variant fails here.
        covered = {(n, k) for n, _, failing in fails for k in failing} | {(n, k) for n, ks in conds for k in ks}
        every = {(n, k) for n, c in r["cases"].items() for k in c.get("checks", {})}
        assert covered == every, ("checks without a variant", sorted(every - covered), sorted(covered - every))
        # The guard: missing or not every slot ABSENT fails the run even when every case passes.
        for guard, ok in [(None, False), ("ABSENT,LOADED", False), ("ABSENT", True), ("unreadable", False)]:
            rv = _run(_fixture(guard=guard))
            assert rv["guard"]["every_slot_absent"] is ok and (rv["result"] == "FAIL") is (not ok), (guard, rv["guard"])
        # Privacy: the fictional destination's digits in any line are a hit (the tail check on the unmodified line, also
        # after "="), and so is a 7+ digit number on the stamp's line.
        rv = _run(E + [("G", 70.3, "SC-TEL", "SMS_RESULT op=aa01c0de dest=12025550123")])
        assert rv["privacy"]["phone_like_lines"][f"sim-cmd-android-{R._STAMP}.log"] == 1 and rv["result"] == "FAIL", rv["privacy"]
        rv = _run(R._swap(E, f"capture {R._STAMP},", f"capture {R._STAMP} 2025550199,"))
        assert rv["privacy"]["phone_like_lines"][f"sim-control-{R._STAMP}.log"] == 1 and rv["result"] == "FAIL", rv["privacy"]
        rv = _run(R._swap(E, "no SIM,", "no SIM, x=5550199,"))  # the stamp out, every 7+ digit run on its line counts
        assert rv["privacy"]["phone_like_lines"][f"sim-control-{R._STAMP}.log"] == 1 and rv["result"] == "FAIL", rv["privacy"]
    finally:
        if old is None:
            os.environ.pop("SC_TEST_LINE", None)
        else:
            os.environ["SC_TEST_LINE"] = old
    print("self-test: OK (N0-N4 PASS with logcat tags padded and unpadded; a FAIL for each case when a line it needs is "
          "missing or a call or submit shows, with every check the failing one of some variant; PERMISSION_MISSING "
          "CONDITIONAL; the guard; the stamp in the begins line not counted, the fictional destination's digits and a "
          "number on the stamp's line counted; synthetic lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    r = report(sys.argv[1], sys.argv[2])
    print(json.dumps(r, indent=2))
    return 1 if r["result"] == "FAIL" else 0


if __name__ == "__main__":
    sys.exit(main())
