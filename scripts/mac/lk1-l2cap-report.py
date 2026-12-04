#!/usr/bin/env python3
"""Check the ADR-0008 L2CAP device run (lk1-l2cap-run.sh; WS-W).

Usage: lk1-l2cap-report.py LOG_DIR STAMP

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and
lk1-l2cap-STAMP.log (the run's actions), with the line parsers of lk1-qronly-report.py. Each case runs from its
"Ln start" line to the next one. Prints JSON: per case what each phone logged (counts, sizes, timings, the LE CoC
packet sizes; never record bytes or keys) and whether the case's expectation (lk1-l2cap-run.sh header) held, then the
leak count and an overall result. Exit 0 when every case passed, 1 otherwise.
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

_spec = importlib.util.spec_from_file_location("qronly", Path(__file__).with_name("lk1-qronly-report.py"))
q = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(q)

CASE = re.compile(r"^(L\d) start$")
LEAK = re.compile(r"^leak check: (\d+) occurrences")
DOWN = re.compile(r"^LK1 state (RECONNECTING|DISCONNECTED|DEGRADED|DISCOVERING|CONNECTING|AUTHENTICATING)$")
PROTOCOL_FAILURE = re.compile(r"^LK1 protocol failure: ")
OFFER_SENT = re.compile(r"^LK1 L2CAP offer sent purpose=(\w+) psm=(\d+) valid_ms=(\d+)")
OFFER_RECEIVED = re.compile(r"^LK1 L2CAP offer received purpose=(\w+) psm=(\d+)")
DECLINED = re.compile(r"^LK1 L2CAP offer=\w+ declined: (.*) \(l2cap_release NOT_NEEDED sent\)$")
ACCEPTED = re.compile(r"^LK1 L2CAP channel accepted purpose=(\w+) offer=\w+(?: (.*))?$")
OPENED = re.compile(r"^LK1 L2CAP channel open purpose=(\w+)")
HS_DONE_GW = re.compile(r"^LK1 L2CAP channel handshake done purpose=")
HS_DONE_IOS = re.compile(r"^LK1 L2CAP channel handshake done, bind sent purpose=")
BOUND = re.compile(r"^LK1 L2CAP channel bound purpose=(\w+)")
CLOSED = re.compile(r"^LK1 L2CAP channel closed purpose=(\w+) offer=\w+ (\w+)( by peer)? \((.*?)\)( \(l2cap_release sent\))?$")
STALE_NAMED = re.compile(r"^LK1 L2CAP debug probe: this handshake names offer=\w+ \(stale\)")
P_DONE = re.compile(r"^L2CAP probe (bulk|after-refusal) done records=(\d+) bytes_each_way=(\d+) ms=(\d+) kbit_s=(\d+) mismatches=(\d+)$")
P_ECHO = re.compile(r"^L2CAP probe echo n=(\d+) size=(\d+) rtt_ms=(\d+)( MISMATCH)?$")
P_STALE_REFUSED = re.compile(r"^L2CAP probe stale refused: (\w+) \((.*)\)$")
P_STALE_NOT = re.compile(r"^L2CAP probe stale NOT refused")
P_FAILED = re.compile(r"^L2CAP probe (\S+) FAILED: (.*)$")
P_FINISHED = re.compile(r"^L2CAP probe finished pass=(true|false)$")
IOS_ECHO = re.compile(r"^LK1 L2CAP probe echo n=(\d+) size=(\d+)( NOT SENT)?$")
PONG = re.compile(r"^LK1 PONG ")


def channel_lines(lines):
    s = {"offers_sent": [], "offers_received": 0, "declined": [], "accepted": 0, "le_coc": [], "opened": 0,
         "handshakes_done": 0, "bound": 0, "closed": [], "stale_named": 0, "probe_done": [], "echo_rtt_ms": [],
         "echo_sizes": [], "mismatches": 0, "stale_refused": [], "stale_not_refused": 0, "probe_failed": [],
         "probe_finished": [], "ios_echoes": 0, "ios_not_sent": 0, "down_states": [], "protocol_failures": 0,
         "first_ready_t": None, "t_stale_refused": None, "pong_times": []}
    for t, x, _ in lines:
        if q.READY.match(x) and s["first_ready_t"] is None:
            s["first_ready_t"] = t
        if m := DOWN.match(x):
            if s["first_ready_t"] is not None:
                s["down_states"].append(m.group(1))
        elif PROTOCOL_FAILURE.match(x):
            s["protocol_failures"] += 1
        elif m := OFFER_SENT.match(x):
            s["offers_sent"].append(m.group(1))
        elif OFFER_RECEIVED.match(x):
            s["offers_received"] += 1
        elif m := DECLINED.match(x):
            s["declined"].append(m.group(1))
        elif m := ACCEPTED.match(x):
            s["accepted"] += 1
            if m.group(2):
                s["le_coc"].append(m.group(2))
        elif OPENED.match(x):
            s["opened"] += 1
        elif HS_DONE_GW.match(x) or HS_DONE_IOS.match(x):
            s["handshakes_done"] += 1
        elif BOUND.match(x):
            s["bound"] += 1
        elif m := CLOSED.match(x):
            s["closed"].append(m.group(2) + (" by peer" if m.group(3) else "") + (" +release" if m.group(5) else ""))
        elif STALE_NAMED.match(x):
            s["stale_named"] += 1
        elif m := P_DONE.match(x):
            s["probe_done"].append({"step": m.group(1), "records": int(m.group(2)), "bytes_each_way": int(m.group(3)),
                                    "ms": int(m.group(4)), "kbit_s": int(m.group(5)), "mismatches": int(m.group(6))})
        elif m := P_ECHO.match(x):
            s["echo_sizes"].append(int(m.group(2)))
            s["echo_rtt_ms"].append(int(m.group(3)))
            if m.group(4):
                s["mismatches"] += 1
        elif m := P_STALE_REFUSED.match(x):
            s["stale_refused"].append(m.group(1) + ": " + m.group(2))
            if s["t_stale_refused"] is None:
                s["t_stale_refused"] = t
        elif P_STALE_NOT.match(x):
            s["stale_not_refused"] += 1
        elif m := P_FAILED.match(x):
            s["probe_failed"].append(f"{m.group(1)}: {m.group(2)}")
        elif m := P_FINISHED.match(x):
            s["probe_finished"].append(m.group(1))
        elif m := IOS_ECHO.match(x):
            s["ios_echoes"] += 1
            if m.group(3):
                s["ios_not_sent"] += 1
        elif PONG.match(x):
            s["pong_times"].append(t)
    return s


def control_unaffected(gw, io, gx, ix):
    return {
        "one authenticated READY on each phone, RECONNECT only": gw["ready"] == 1 and io["ready"] == 1
        and "RECONNECT initiator" in io["modes"] and not any(m.startswith("PAIRING") for m in gw["modes"] + io["modes"]),
        "the control session never left READY after it was reached": not gx["down_states"] and not ix["down_states"],
        "no protocol failure on control": gx["protocol_failures"] == 0 and ix["protocol_failures"] == 0,
        "no handshake failure on control": not gw["failures"] and not io["failures"],
    }


def expect(name, gw, io, gx, ix):
    common = {
        "no unauthenticated session": gw["unauthenticated"] == 0 and io["unauthenticated"] == 0,
        "nothing stored or forgotten": not gw["moves"] and not io["moves"],
    }
    if name in ("L0", "L3"):
        return common | q.restarted(gw, io) | {
            "no L2CAP offer or channel": not gx["offers_sent"] and ix["offers_received"] == 0 and gx["accepted"] == 0,
            "Pongs on the control session": io["pongs"] >= 3,
        }
    if name == "L1":
        pongs_after = [t for t in ix["pong_times"] if gx["t_stale_refused"] is not None and t > gx["t_stale_refused"]]
        done = {d["step"]: d for d in gx["probe_done"]}
        bulk = done.get("bulk", {})
        return common | control_unaffected(gw, io, gx, ix) | {
            "three BULK offers sent and received": gx["offers_sent"] == ["BULK"] * 3 and ix["offers_received"] == 3,
            "three channels accepted by the gateway's listeners": gx["accepted"] == 3,
            "two channels bound (bulk, after-refusal) on both phones": gx["bound"] == 2 and ix["handshakes_done"] == 2,
            "20 records echoed byte-equal": bulk.get("records") == 20 and bulk.get("mismatches") == 0
            and gx["mismatches"] == 0 and ix["ios_not_sent"] == 0,
            "the stale offer was named by the iPhone and refused at message 1": ix["stale_named"] == 1
            and len(gx["stale_refused"]) == 1 and gx["stale_refused"][0].startswith("OPEN_FAILED")
            and "channel handshake failed" in gx["stale_refused"][0] and gx["stale_not_refused"] == 0,
            "a channel worked again after the refusal": "after-refusal" in done
            and done["after-refusal"]["mismatches"] == 0,
            "the gateway released each bound channel (NOT_NEEDED + l2cap_release)":
            gx["closed"].count("NOT_NEEDED +release") == 2,
            "control answered Pings after the refused channel": len(pongs_after) >= 1,
            "probe finished pass=true": gx["probe_finished"] == ["true"] and not gx["probe_failed"],
        }
    if name == "L2":
        return common | control_unaffected(gw, io, gx, ix) | {
            "one offer, declined by the iPhone (no BULK user)": gx["offers_sent"] == ["BULK"]
            and ix["declined"] == ["no user of this purpose"],
            "no channel opened": gx["accepted"] == 0 and ix["opened"] == 0,
            "the gateway closed the offer on the iPhone's release": gx["closed"] == ["NOT_NEEDED by peer"],
            "the probe reports the refusal": gx["probe_finished"] == ["false"],
        }
    return common


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = q.read(d / f"lt1-ios-{stamp}.log", q.IOS)
    gw = q.read(d / f"lt1-android-{stamp}.log", q.AND)
    acts = q.read(d / f"lk1-l2cap-{stamp}.log", q.ACT)
    starts = [(t, m.group(1)) for t, x, _ in acts if (m := CASE.match(x))]
    end = max([e[0] for e in acts + ios + gw] + [0]) + 1
    leak = next((int(m.group(1)) for _, x, _ in acts if (m := LEAK.match(x))), None)
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        gl = [e for e in gw if t0 <= e[0] < t1]
        il = [e for e in ios if t0 <= e[0] < t1]
        g, o = q.summary(gl), q.summary(il)
        gx, ix = channel_lines(gl), channel_lines(il)
        checks = expect(name, g, o, gx, ix)
        for s in (g, o):
            s.pop("t_consumed"), s.pop("t_stored")
        for s in (gx, ix):
            s.pop("first_ready_t"), s.pop("t_stale_refused")
            s["pongs_logged"] = len(s.pop("pong_times"))
        rtts = sorted(gx["echo_rtt_ms"])
        if rtts:
            gx["echo_rtt_ms"] = {"n": len(rtts), "min": rtts[0], "median": rtts[len(rtts) // 2], "max": rtts[-1]}
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks,
                       "gateway": g | gx, "ios": o | ix}
    wanted = ["L0", "L1", "L2", "L3"]
    missing = [n for n in wanted if n not in cases]
    ok = not missing and all(c["result"] == "PASS" for c in cases.values()) and leak == 0
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "leak_check": leak,
                      "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
