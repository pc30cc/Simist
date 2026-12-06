#!/usr/bin/env python3
"""Check a QR-only pairing QA device run (lk1-qronly-run.sh; ADR-0007 revision 2; spec QA-001, QA-002).

Usage: lk1-qronly-report.py LOG_DIR STAMP
       lk1-qronly-report.py --self-test

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and
lk1-qronly-STAMP.log (the run's actions). Each case runs from its "Rn start" line to the next case's; R3 and R8 are
also checked after their iPhone relaunch / gateway Unpair. Prints JSON: per case, what each phone logged (authenticated
READY lines, pairing states at start, pairing transitions, the gateway's window changes, handshake-check codes, Noise
modes, handshake failures, Pongs, Close(SHUTDOWN) from the gateway, session starts, the iPhone's install check, and on
builds with the authenticated Revoke the gateway's Revoke and the iPhone's move on it) and whether the case's
expectation (lk1-qronly-run.sh header) held; R8 is judged on the Revoke path when either phone logged the Revoke, else
as before it. Then the QR reads, the leak count and an overall result. Exit 0 when every case passed, 1 otherwise. The
phones' and the Mac's clocks are not synchronised (about ±0.1 s); the actions checked are seconds apart.
--self-test checks the R2 and R8 verdicts (the Unpair moves with and without SEND_REVOKE, the R8 Revoke path and the
older path) over synthetic log lines only.
"""
import json
import re
import sys
import tempfile
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(R\d) start$")
READY = re.compile(r"^LK1 READY .*authenticated session=\d+")
STATE = re.compile(r"^LK1 pairing state (\w+);")
MOVE = re.compile(r"^LK1 pairing (\w+) -> (\w+)(?: \((.*)\))?$")
WINDOW = re.compile(r"^LK1 pairing window (\w+)$")
CODE = re.compile(r"^LK1 pairing confirmation code (\d{6})$")
MODE = re.compile(r"^LK1 Noise (PAIRING|RECONNECT) as (initiator|responder)$")
FAILED = re.compile(r"^LK1 handshake failed: (.*)$")
INSTALL = re.compile(r"^LK1 pairing: install check: (.*)$")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
AUTOCONFIRM = re.compile(r"auto-?confirm", re.I)
QR_OK = re.compile(r"^(R\d(?:-after)?) QR read from the gateway screen")
QR_NOT = re.compile(r"^(R\d(?:-after)?) QR not read")
LEAK = re.compile(r"^leak check: (\d+) occurrences")
PONG = re.compile(r"^LK1 PONG ")
# The iPhone's driver logs a received Close as "peer closed: shutdown" (Swift enum case name).
CLOSED = re.compile(r"^LK1 peer closed: (shutdown|CLOSE_REASON_SHUTDOWN)$")
START = re.compile(r"^LK1 start: ")
NOT_STARTED = re.compile(r"^LK1 not started: pairing (\w+)")
UNKNOWN_MODE = "unknown mode"
NO_WINDOW = "cannot run PAIRING: no pairing window"
NO_PIN = "cannot run RECONNECT"
STORED = "PENDING_LOCAL_CONSENT->PAIRED [ERASE_ATTEMPT, PERSIST_PEER]"
FORGOTTEN = "PAIRED->REVOKED [FORGET_PEER, CLOSE_SESSION]"
# Builds with the authenticated Revoke (ADR-0007 decision 10 amendment, PROPOSED): a phone's own Unpair from PAIRED
# also lists SEND_REVOKE, and the iPhone's move on the gateway's Revoke is FORGOTTEN followed by PEER_REVOKED.
UNPAIRED_REVOKE = "PAIRED->REVOKED [SEND_REVOKE, FORGET_PEER, CLOSE_SESSION]"
PEER_REVOKED = re.compile(r"^LK1 pairing removed by the gateway \(authenticated Revoke\)")
# The driver's lines (LINK.md 5.1 "Revoke on Unpair"): the Revoke sealed and sent, the Revoke received over an
# authenticated session, and the gateway's own session close (its Close(SHUTDOWN)), which follows the Revoke.
REVOKE_SENT = re.compile(r"^LK1 Revoke sent \(authenticated session\)$")
TOLD_REVOKE = re.compile(r"^LK1 peer revoked the pairing \(authenticated Revoke\)$")
CLOSED_HERE = re.compile(r"^LK1 session closed by this side$")
# A pairing event the flow refused, e.g. the relaunched iPhone's unpair in UNPAIRED once the Revoke forgot its pin.
IGNORED = re.compile(r"^LK1 pairing: (\w+) ignored in (\w+)$")
CANCELLED = "PENDING_LOCAL_CONSENT->UNPAIRED [ERASE_ATTEMPT]"
EXPIRED = "PENDING_LOCAL_CONSENT->EXPIRED_PAIRING_ATTEMPT [ERASE_ATTEMPT]"


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def read(path, rx):
    out = []
    if not path.exists():
        return out
    # A restarted logcat can replay its ring buffer into the same file: an identical line (same time to the
    # millisecond, process id and text) is the same log entry printed again, so only its first copy counts.
    seen = set()
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1], g[3] if len(g) == 5 else None))
    return out


def summary(lines):
    s = {"ready": 0, "states": [], "moves": [], "window": [], "codes": [], "modes": [], "failures": [],
         "install_check": [], "unauthenticated": 0, "autoconfirm": 0, "pongs": 0, "closed_by_peer": 0, "starts": 0,
         "not_started": [], "t_consumed": None, "t_stored": None, "revoked_by_gateway": 0, "revoke_sent": 0,
         "told_revoke": 0, "ignored": [], "sent": []}
    for t, x, _ in lines:
        if READY.match(x):
            s["ready"] += 1
        elif m := STATE.match(x):
            s["states"].append(m.group(1))
        elif m := MOVE.match(x):
            mv = f"{m.group(1)}->{m.group(2)}" + (f" [{m.group(3)}]" if m.group(3) else "")
            s["moves"].append(mv)
            if mv == STORED and s["t_stored"] is None:
                s["t_stored"] = t
        elif m := WINDOW.match(x):
            s["window"].append(m.group(1))
            if m.group(1) == "CONSUMED" and s["t_consumed"] is None:
                s["t_consumed"] = t
        elif m := CODE.match(x):
            s["codes"].append(m.group(1))
        elif m := MODE.match(x):
            s["modes"].append(f"{m.group(1)} {m.group(2)}")
        elif m := FAILED.match(x):
            s["failures"].append(m.group(1))
        elif m := INSTALL.match(x):
            s["install_check"].append(m.group(1))
        elif PONG.match(x):
            s["pongs"] += 1
        elif CLOSED.match(x):
            s["closed_by_peer"] += 1
        elif PEER_REVOKED.match(x):
            s["revoked_by_gateway"] += 1
        elif REVOKE_SENT.match(x):
            s["revoke_sent"] += 1
            s["sent"].append("Revoke")
        elif CLOSED_HERE.match(x):
            s["sent"].append("Close")
        elif TOLD_REVOKE.match(x):
            s["told_revoke"] += 1
        elif m := IGNORED.match(x):
            s["ignored"].append(f"{m.group(1)} {m.group(2)}")
        elif START.match(x):
            s["starts"] += 1
        elif m := NOT_STARTED.match(x):
            s["not_started"].append(m.group(1))
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
        if AUTOCONFIRM.search(x):
            s["autoconfirm"] += 1
    return s


def counted(gw):
    return [f for f in gw["failures"] if f != NO_WINDOW and not f.startswith(NO_PIN)]


def paired(gw, io):
    c = {
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "PAIRING ran (iPhone initiator, gateway responder)": "PAIRING initiator" in io["modes"]
        and "PAIRING responder" in gw["modes"],
        "the gateway's window CONSUMED once": gw["window"].count("CONSUMED") == 1,
        "gateway PENDING_LOCAL_CONSENT -> PAIRED, pin stored, no button": STORED in gw["moves"],
        "iPhone PENDING_LOCAL_CONSENT -> PAIRED, pin stored, no button": STORED in io["moves"],
        "one handshake-check code on each phone, equal": len(gw["codes"]) == 1 and gw["codes"] == io["codes"],
    }
    if gw["t_consumed"] is not None and gw["t_stored"] is not None:
        c["gateway stored within 10 s of the window's consumption"] = 0 <= gw["t_stored"] - gw["t_consumed"] <= 10
    else:
        c["gateway stored within 10 s of the window's consumption"] = False
    return c


def restarted(gw, io):
    return {
        "both start PAIRED from stored trust": "PAIRED" in gw["states"] and "PAIRED" in io["states"],
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "RECONNECT, no PAIRING": "RECONNECT initiator" in io["modes"] and "RECONNECT responder" in gw["modes"]
        and not any(m.startswith("PAIRING") for m in gw["modes"] + io["modes"]),
        "nothing stored or forgotten": not gw["moves"] and not io["moves"],
    }


def unpaired_here(s):
    """The phone's own Unpair from PAIRED, with or without SEND_REVOKE; a move on the gateway's Revoke is not one."""
    return s["moves"].count(UNPAIRED_REVOKE) + s["moves"].count(FORGOTTEN) - s["revoked_by_gateway"] > 0


def revoke_path(gw, io):
    """R8 on builds with the authenticated Revoke: the gateway's Unpair sent one, or the iPhone acted on one. Either
    line puts the case on the Revoke path, so a Revoke sent but not acted on fails it instead of passing as an older
    build."""
    return gw["revoke_sent"] >= 1 or io["revoked_by_gateway"] >= 1


def revoke_before_close(sent):
    """The gateway's Revoke left before its session close (Close(SHUTDOWN)), both from its link thread in that order."""
    return "Revoke" in sent and "Close" in sent[sent.index("Revoke") + 1:]


def no_session(gw, io):
    return {"no READY": gw["ready"] == 0 and io["ready"] == 0, "no handshake-check code": not gw["codes"] and not io["codes"]}


def expect(name, gw, io, after):
    if name == "R0":
        return no_session(gw, io) | {
            "gateway window opened": any(m.split(" ")[0].endswith("->PENDING_LOCAL_CONSENT") for m in gw["moves"]),
            "gateway Cancel: PENDING_LOCAL_CONSENT -> UNPAIRED": CANCELLED in gw["moves"],
        }
    if name in ("R1", "R6"):
        return paired(gw, io)
    if name == "R7":
        return restarted(gw, io)
    if name == "R2":
        return no_session(gw, io) | {
            "iPhone forgot its pairing: PAIRED -> REVOKED": unpaired_here(io),
            "the consumed QR refused: no pairing window": NO_WINDOW in gw["failures"],
            "the gateway stays PAIRED (nothing stored or forgotten)": not gw["moves"],
            "the gateway's window stays CONSUMED (no window change)": not gw["window"],
        }
    if name == "R3":
        g, o, _ = after
        return no_session(gw, io) | {
            "the restarted gateway starts PAIRED from its stored trust": "PAIRED" in gw["states"],
            "the relaunched iPhone starts no session (logged 'not started')": bool(o["not_started"]) and o["starts"] == 0,
            "no handshake after the relaunch": not o["modes"] and not g["modes"],
            "gateway Unpair: PAIRED -> REVOKED, peer forgotten": unpaired_here(gw),
        }
    if name == "R4":
        return no_session(gw, io) | {
            "gateway attempt expired": EXPIRED in gw["moves"],
            "gateway refused: no pairing window": NO_WINDOW in gw["failures"],
            "nothing stored": STORED not in gw["moves"] + io["moves"],
        }
    if name == "R5":
        return no_session(gw, io) | {
            "stale QR refused and counted": len(counted(gw)) >= 1,
            "gateway Cancel: PENDING_LOCAL_CONSENT -> UNPAIRED": CANCELLED in gw["moves"],
            "cancelled window's own QR refused: no pairing window": NO_WINDOW in gw["failures"],
            "nothing stored": STORED not in gw["moves"] + io["moves"],
        }
    if name == "R8":
        g, o, (bg, bo) = after  # (bg, bo): the gateway's and the iPhone's lines from the Unpair to the relaunch
        c = {"gateway PAIRED -> REVOKED, peer forgotten, session closed": unpaired_here(gw)}
        if revoke_path(gw, io):
            # The iPhone forgets its pin on the Revoke and stops: it never reconnects, and its stop can drop the
            # gateway's Close(SHUTDOWN) behind the Revoke. The relaunched iPhone has no pin left (UNPAIRED), so its own
            # unpair finds nothing to forget.
            c |= {
                "the gateway sent Revoke before its Close(SHUTDOWN)": revoke_before_close(gw["sent"]),
                "the iPhone forgot its pairing on the Revoke: PAIRED -> REVOKED, session stopped":
                    io["told_revoke"] >= 1 and io["revoked_by_gateway"] >= 1 and FORGOTTEN in io["moves"],
                "no handshake from the Unpair to the relaunch (the iPhone does not reconnect)":
                    not bo["modes"] and not bg["modes"] and not bg["failures"],
                "the relaunched iPhone starts UNPAIRED, its unpair ignored":
                    o["states"][:1] == ["UNPAIRED"] and "unpair UNPAIRED" in o["ignored"] and not o["moves"],
            }
        else:
            c |= {
                "the iPhone's RECONNECT refused": any(f.startswith(NO_PIN) for f in gw["failures"]),
                "iPhone unpaired: PAIRED -> REVOKED": unpaired_here(io),
            }
        return c | {
            "the relaunched iPhone starts no session (logged 'not started')": bool(o["not_started"]) and o["starts"] == 0,
            "no handshake after the relaunch": not o["modes"] and not g["modes"] and UNKNOWN_MODE not in g["failures"],
            "no READY after the relaunch": g["ready"] == 0 and o["ready"] == 0,
            # What the iPhone was told (Close(SHUTDOWN), or the Revoke) and no Pong after it: checked in main() over the
            # Unpair-to-relaunch span.
        }
    return {}


AFTER = {"R3": "R3-relaunch iPhone launched", "R8": "R8 gateway intent"}
AFTER2 = {"R8": "R8 iPhone launched"}


def report(d, stamp):
    """The run's verdict for the logs in directory [d] with [stamp] (the JSON that main() prints)."""
    d = Path(d)
    ios = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    acts = read(d / f"lk1-qronly-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x, _ in acts if (m := CASE.match(x))]
    end = max([e[0] for e in acts + ios + gw] + [0]) + 1
    leak = next((int(m.group(1)) for _, x, _ in acts if (m := LEAK.match(x))), None)
    qr_reads = sorted({m.group(1) for _, x, _ in acts if (m := QR_OK.match(x))})
    qr_misses = {}
    for _, x, _ in acts:
        if m := QR_NOT.match(x):
            qr_misses[m.group(1)] = qr_misses.get(m.group(1), 0) + 1
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        g = summary([e for e in gw if t0 <= e[0] < t1])
        o = summary([e for e in ios if t0 <= e[0] < t1])
        after = None
        if name in AFTER:
            ta = next((t for t, x, _ in acts if t0 <= t < t1 and x.startswith(AFTER[name])), t0)
            tb = next((t for t, x, _ in acts if t0 <= t < t1 and x.startswith(AFTER2.get(name, "\0"))), t1)
            # The relaunched app is the process that logged last in the case (devicectl ends the earlier one before
            # it starts the new one); its first lines can precede the action's timestamp, written once devicectl
            # returns, so they are picked by process id. The gateway's lines from 1 s after the relaunch.
            case_ios = [e for e in ios if t0 <= e[0] < t1]
            pid = case_ios[-1][2] if case_ios else None
            tr = tb if name == "R8" else ta
            relaunched = summary([e for e in case_ios if e[2] == pid and e[0] >= tr - 10])
            between = None
            if name == "R8":
                # From the Unpair to the relaunch, on both phones: no handshake on the Revoke path.
                between = (summary([e for e in gw if ta <= e[0] < tb]), summary([e for e in ios if ta <= e[0] < tb]))
            after = (summary([e for e in gw if tr + 1 <= e[0] < t1]), relaunched, between)
            if name == "R8":
                # The Close (or the Revoke before it) from the Unpair on (it arrives within ~0.1 s); Pongs from 1 s
                # after the Unpair to the relaunch (a Pong already on its way may arrive just before the Close).
                told = summary([e for e in ios if ta - 0.5 <= e[0] < tb])
                closes, revokes = told["closed_by_peer"], told["told_revoke"]
                pongs_after_close = summary([e for e in ios if ta + 1 <= e[0] < tb])["pongs"]
        checks = expect(name, g, o, after)
        if name == "R8":
            if revoke_path(g, o):
                # Its own stop, queued while the Revoke is handled, ends the link first, so the Close(SHUTDOWN)
                # behind the Revoke is often never read: the Revoke counts as the iPhone being told.
                checks["the iPhone told: Revoke (the Close(SHUTDOWN) behind it may go unread)"] = revokes >= 1
            else:
                checks["the iPhone told: Close(SHUTDOWN)"] = closes >= 1
            checks["no Pong after it"] = pongs_after_close == 0
        if name == "R0":
            checks["QR not readable from a screenshot (FLAG_SECURE): three failed reads"] = (
                "R0" not in qr_reads and qr_misses.get("R0", 0) == 3)
        if name == "R1":
            checks["the QR is gone from the gateway's screen after pairing"] = (
                "R1-after" not in qr_reads and qr_misses.get("R1-after", 0) == 1)
        checks["no unauthenticated session"] = g["unauthenticated"] == 0 and o["unauthenticated"] == 0
        checks["no auto-confirm anywhere"] = g["autoconfirm"] == 0 and o["autoconfirm"] == 0
        for s in (g, o):
            s.pop("t_consumed"), s.pop("t_stored")
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks, "gateway": g, "ios": o}
    wanted = [f"R{i}" for i in range(0, 9)]
    missing = [n for n in wanted if n not in cases]
    qr_ok = qr_reads == ["R1", "R4", "R5", "R6"]
    ok = not missing and all(c["result"] == "PASS" for c in cases.values()) and leak == 0 and qr_ok
    return {"stamp": stamp, "cases": cases, "missing_cases": missing, "qr_reads": qr_reads, "qr_misses": qr_misses,
            "leak_check": leak, "result": "PASS" if ok else "FAIL"}


# ---------------------------------------------------------------- self test (synthetic log lines only)

I = "Dec  6 {} SimCompanion(SimCompanion)[{}] <Notice>: {}"
G = "12-06 {} I/SCLinkTest( 900): {}"
OLD, NEW = 101, 102  # the iPhone app's process before and after its relaunch
TRUST = "trust in the Keychain (this device only, after first unlock, bound to this install)"
SCAN = "scan the Android phone's pairing code (no session without authentication)"


def _case(name, ios_rows, gw_rows, act_rows):
    """The verdict of case [name] for synthetic rows: (time, pid, text) on the iPhone, (time, text) on the gateway and
    in the action log."""
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        (p / "lt1-ios-T.log").write_text("".join(I.format(t, pid, x) + "\n" for t, pid, x in ios_rows))
        (p / "lt1-android-T.log").write_text("".join(G.format(t, x) + "\n" for t, x in gw_rows))
        (p / "lk1-qronly-T.log").write_text("".join(f"{t} {x}\n" for t, x in act_rows))
        return report(d, "T")["cases"][name]


def _failed(c):
    return sorted(k for k, v in c["checks"].items() if not v)


R8_ACTS = [("10:00:00.000", "R8 start"),
           ("10:00:00.200", "R8 gateway intent (--ez sc_pairing_unpair true) rc=0"),
           ("10:00:20.000", "R8 iPhone launched rc=0")]
# A step-7 build: the gateway's Unpair sends Revoke, then its session close (Close(SHUTDOWN)).
R8_GW_REVOKE = [("10:00:00.300", "LK1 pairing PAIRED -> REVOKED (SEND_REVOKE, FORGET_PEER, CLOSE_SESSION)"),
                ("10:00:00.310", "LK1 Revoke sent (authenticated session)"),
                ("10:00:00.320", "LK1 session closed by this side")]
# The iPhone acts on the Revoke and stops; relaunched with its own unpair, it starts UNPAIRED and the unpair is ignored.
R8_IOS_REVOKE = [("10:00:00.350", OLD, "LK1 peer revoked the pairing (authenticated Revoke)"),
                 ("10:00:00.360", OLD, "LK1 pairing PAIRED -> REVOKED (FORGET_PEER, CLOSE_SESSION)"),
                 ("10:00:00.370", OLD, "LK1 pairing removed by the gateway (authenticated Revoke): pin forgotten, "
                                       "session stopped, data kept"),
                 ("10:00:19.500", NEW, f"LK1 pairing state UNPAIRED; {TRUST}"),
                 ("10:00:19.600", NEW, "LK1 pairing: unpair ignored in UNPAIRED"),
                 ("10:00:19.700", NEW, f"LK1 not started: pairing UNPAIRED; {SCAN}")]
# A build without the Revoke: Close(SHUTDOWN), the iPhone's RECONNECT refused, its own unpair at the relaunch.
R8_GW_OLDER = [("10:00:00.300", "LK1 pairing PAIRED -> REVOKED (FORGET_PEER, CLOSE_SESSION)"),
               ("10:00:00.320", "LK1 session closed by this side"),
               ("10:00:05.100", "LK1 handshake failed: cannot run RECONNECT")]
R8_IOS_RECONNECTS = [("10:00:00.350", OLD, "LK1 peer closed: shutdown"),
                     ("10:00:05.000", OLD, "LK1 Noise RECONNECT as initiator"),
                     ("10:00:19.500", NEW, f"LK1 pairing state PAIRED; {TRUST}")]


def _self_test_r8():
    c = _case("R8", R8_IOS_REVOKE, R8_GW_REVOKE, R8_ACTS)
    assert c["result"] == "PASS", _failed(c)
    assert "the gateway sent Revoke before its Close(SHUTDOWN)" in c["checks"], c["checks"]
    assert c["gateway"]["sent"] == ["Revoke", "Close"], c["gateway"]["sent"]

    # The gateway's Close(SHUTDOWN) left before its Revoke: that check alone fails.
    swapped = [R8_GW_REVOKE[0], ("10:00:00.310", R8_GW_REVOKE[2][1]), ("10:00:00.320", R8_GW_REVOKE[1][1])]
    c = _case("R8", R8_IOS_REVOKE, swapped, R8_ACTS)
    assert c["result"] == "FAIL" and _failed(c) == ["the gateway sent Revoke before its Close(SHUTDOWN)"], _failed(c)

    # The older path: no Revoke on either phone.
    own_unpair = [("10:00:19.600", NEW, "LK1 pairing PAIRED -> REVOKED (FORGET_PEER, CLOSE_SESSION)"),
                  ("10:00:19.700", NEW, f"LK1 not started: pairing REVOKED; {SCAN}")]
    c = _case("R8", R8_IOS_RECONNECTS + own_unpair, R8_GW_OLDER, R8_ACTS)
    assert c["result"] == "PASS", _failed(c)
    assert "the iPhone told: Close(SHUTDOWN)" in c["checks"], c["checks"]
    assert "the gateway sent Revoke before its Close(SHUTDOWN)" not in c["checks"], c["checks"]

    # A step-7 gateway sent the Revoke, but the iPhone only read the Close, reconnected and unpaired at the relaunch:
    # judged on the Revoke path (and failed), not passed as an older build.
    gw = R8_GW_REVOKE + [R8_GW_OLDER[2]]
    own_unpair_revoke = [
        ("10:00:19.600", NEW, "LK1 pairing PAIRED -> REVOKED (SEND_REVOKE, FORGET_PEER, CLOSE_SESSION)"),
        ("10:00:19.700", NEW, f"LK1 not started: pairing REVOKED; {SCAN}"),
    ]
    c = _case("R8", R8_IOS_RECONNECTS + own_unpair_revoke, gw, R8_ACTS)
    assert c["result"] == "FAIL", c["checks"]
    assert "the iPhone forgot its pairing on the Revoke: PAIRED -> REVOKED, session stopped" in _failed(c), _failed(c)
    assert "the iPhone's RECONNECT refused" not in c["checks"], c["checks"]


R2_ACTS = [("10:00:00.000", "R2 start"), ("10:00:00.100", "R2 iPhone launched rc=0")]
R2_IOS_SCAN = [("10:00:00.400", OLD, "LK1 Noise PAIRING as initiator")]
R2_GW = [("10:00:00.500", "LK1 handshake failed: cannot run PAIRING: no pairing window")]


def _self_test_r2():
    # The iPhone's own Unpair, on a step-7 build (SEND_REVOKE listed; no session, so nothing is sent) and before it.
    for actions in ("SEND_REVOKE, FORGET_PEER, CLOSE_SESSION", "FORGET_PEER, CLOSE_SESSION"):
        ios = [("10:00:00.200", OLD, f"LK1 pairing state PAIRED; {TRUST}"),
               ("10:00:00.300", OLD, f"LK1 pairing PAIRED -> REVOKED ({actions})")] + R2_IOS_SCAN
        c = _case("R2", ios, R2_GW, R2_ACTS)
        assert c["result"] == "PASS", (actions, _failed(c))
    # The same move made on a gateway's Revoke is not the iPhone's own Unpair.
    ios = [("10:00:00.200", OLD, f"LK1 pairing state PAIRED; {TRUST}"),
           ("10:00:00.300", OLD, "LK1 peer revoked the pairing (authenticated Revoke)"),
           ("10:00:00.310", OLD, "LK1 pairing PAIRED -> REVOKED (FORGET_PEER, CLOSE_SESSION)"),
           ("10:00:00.320", OLD, "LK1 pairing removed by the gateway (authenticated Revoke): pin forgotten, session "
                                 "stopped, data kept")] + R2_IOS_SCAN
    c = _case("R2", ios, R2_GW, R2_ACTS)
    assert c["result"] == "FAIL" and _failed(c) == ["iPhone forgot its pairing: PAIRED -> REVOKED"], _failed(c)


def _self_test():
    _self_test_r8()
    _self_test_r2()
    print("self-test: OK (R8 on the Revoke path, its Close(SHUTDOWN) before the Revoke, the older path, a Revoke sent "
          "but not acted on; R2 with the iPhone's own Unpair with and without SEND_REVOKE, and a move on the gateway's "
          "Revoke that is not one; synthetic lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    r = report(Path(sys.argv[1]), sys.argv[2])
    print(json.dumps(r, indent=2))
    return 0 if r["result"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
