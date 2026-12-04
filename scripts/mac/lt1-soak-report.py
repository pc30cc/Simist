#!/usr/bin/env python3
"""Summarise an LT1 soak per gateway state.

Inputs (all written by scripts/mac/capture-lt1.sh and lt1-gateway-matrix.sh for one STAMP):
  lt1-ios-STAMP.log             iPhone LT1/DIAG1 lines
  lt1-android-STAMP.log         gateway SCLinkTest lines
  lt1-gateway-states-STAMP.log  gateway state changes and samples
  lt1-gateway-freeze-STAMP.log  optional extra freeze samples

Usage: lt1-soak-report.py LOG_DIR STAMP  -> JSON on stdout. The logs hold no device identifiers.
"""
import json
import re
import statistics
import sys
from pathlib import Path


def tod(hms: str) -> float:
    h, m, s = hms.split(":")
    return int(h) * 3600 + int(m) * 60 + float(s)


def ios_lines(path):
    for line in Path(path).read_text(errors="replace").splitlines():
        m = re.match(r"^\w{3}\s+\d+\s+(\d\d:\d\d:\d\d(?:\.\d+)?)\s.*?(LT1 .*|DIAG1 .*)$", line)
        if m:
            yield tod(m.group(1)), m.group(2)


def android_lines(path):
    # A restarted logcat replays its ring buffer into the same file (capture-lt1.sh before the -T fix; seen
    # 2026-12-04, capture 20261204-163527): an identical line (same time to the millisecond, process id and text)
    # is the same log entry printed again, so only its first copy counts.
    seen = set()
    for line in Path(path).read_text(errors="replace").splitlines():
        m = re.match(r"^\d\d-\d\d (\d\d:\d\d:\d\d\.\d+) I/SCLinkTest\(\s*\d+\): (.*)$", line)
        if m and line not in seen:
            seen.add(line)
            yield tod(m.group(1)), m.group(2)


def state_changes(path):
    changes, samples = [], []
    for line in Path(path).read_text(errors="replace").splitlines():
        m = re.match(r"^\d\d-\d\d (\d\d:\d\d:\d\d) (state|sample) (.*)$", line)
        if not m:
            continue
        if m.group(2) == "state":
            # Number the phases: the schedule visits BACKGROUND_SCREEN_ON more than once.
            changes.append((tod(m.group(1)), f"{len(changes) + 1}:{m.group(3)}"))
        else:
            samples.append((tod(m.group(1)), m.group(3)))
    return changes, samples


def hms(t):
    t = int(t)
    return f"{t // 3600:02d}:{t % 3600 // 60:02d}:{t % 60:02d}"


def state_at(changes, t):
    current = "UNKNOWN"
    for when, name in changes:
        if when <= t:
            current = name
    return current


def observed_at(samples, t):
    """The gateway state actually sampled around t, whatever the schedule said: a person may use the phone
    during a soak, and a lock screen keeps a started activity off the top. Samples are 30 s apart, so when
    the samples before and after t differ the state at t is not known and both are reported."""
    keys = ("procstate", "screen", "on_top", "keyguard")

    def describe(text):
        f = dict(item.partition("=")[::2] for item in text.split())
        return " ".join(f"{k}={f[k]}" for k in keys if k in f)

    before = [s for s in samples if s[0] <= t]
    after = [s for s in samples if s[0] > t]
    if not before or t - before[-1][0] > 31:
        return "UNSAMPLED"
    prev = describe(before[-1][1])
    if after and after[0][0] - t <= 31 and describe(after[0][1]) != prev:
        return f"CHANGED BETWEEN SAMPLES: {prev} -> {describe(after[0][1])}"
    return prev


def stats(values):
    if not values:
        return None
    return {"n": len(values), "min": round(min(values), 1), "median": round(statistics.median(values), 1),
            "max": round(max(values), 1)}


def main():
    log_dir, stamp = Path(sys.argv[1]), sys.argv[2]
    changes, samples = state_changes(log_dir / f"lt1-gateway-states-{stamp}.log")
    cycles, cur, diag = [], None, []
    for t, text in ios_lines(log_dir / f"lt1-ios-{stamp}.log"):
        if text.startswith("DIAG1"):
            diag.append(text)
            continue
        m = re.match(r"LT1 cycle (\d+)/(\d+)$", text)
        if m:
            cur = {"cycle": int(m.group(1)), "start": t, "state": state_at(changes, t)}
            cycles.append(cur)
            continue
        if cur is None:
            continue
        if "result" in cur and not text.startswith(("LT1 next cycle", "LT1 SOAK", "LT1 stopped")):
            # The capture lost this cycle's header line (seen 2026-12-04, TEST_RESULTS #79): start the next
            # cycle anyway; its RESULT line names it.
            cur = {"cycle": cur["cycle"] + 1, "start": t, "state": state_at(changes, t), "header_missing": True}
            cycles.append(cur)
        if (m := re.match(r"LT1 phase SCANNING", text)):
            cur.setdefault("scan_at", t)
        elif (m := re.match(r"LT1 phase CONNECTING \(RSSI (-?\d+) dBm\) after (\d+) ms scanning", text)):
            cur["rssi"] = int(m.group(1))
            cur["scan_ms"] = int(m.group(2))
            cur["connecting_at"] = t
            cur["observed"] = observed_at(samples, t)
        elif text.startswith("LT1 phase READY"):
            cur["ready_ms"] = round((t - cur.get("connecting_at", t)) * 1000, 1)
        elif (m := re.match(r"LT1 step 12 bulk 65536 B passed ([\d.]+) ms", text)):
            cur["rt_65536_ms"] = float(m.group(1))
        elif (m := re.match(r"LT1 RESULT (PASS|FAIL) steps=(\d+)/(\d+) .* seconds=([\d.]+)(?: cycle=(\d+)/\d+)?", text)):
            cur["result"] = m.group(1)
            cur["steps"] = f"{m.group(2)}/{m.group(3)}"
            cur["probe_s"] = float(m.group(4))
            if m.group(5) and int(m.group(5)) != cur["cycle"]:
                cur["numbering_corrected_from"] = cur["cycle"]
                cur["cycle"] = int(m.group(5))
        elif (m := re.match(r"LT1 cycle \d+ failed: (.*)$", text)):
            cur["result"] = "FAIL"
            cur["failure"] = m.group(1)
    soak = [text for _, text in ios_lines(log_dir / f"lt1-ios-{stamp}.log") if "SOAK RESULT" in text]

    # Gateway: delay from each disconnect to advertising again, by state.
    gw, last_disc = [], None
    for t, text in android_lines(log_dir / f"lt1-android-{stamp}.log"):
        if text.startswith("central disconnected"):
            last_disc = t
        elif text == "advertising service" and last_disc is not None:
            gw.append({"at": t, "state": state_at(changes, last_disc), "readvertise_ms": round((t - last_disc) * 1000, 1)})
            last_disc = None

    by_state = {}
    for c in cycles:
        s = by_state.setdefault(c["state"], {"cycles": 0, "passed": 0, "failed": 0, "scan_ms": [], "ready_ms": [],
                                             "probe_s": [], "rt_65536_ms": [], "rssi": [], "failures": []})
        s["cycles"] += 1
        if c.get("result") == "PASS":
            s["passed"] += 1
        elif c.get("result") == "FAIL":
            s["failed"] += 1
            s["failures"].append({"cycle": c["cycle"], "reason": c.get("failure", c.get("steps"))})
        for k in ("scan_ms", "ready_ms", "probe_s", "rt_65536_ms", "rssi"):
            if k in c:
                s[k].append(c[k])
    for s in by_state.values():
        for k in ("scan_ms", "ready_ms", "probe_s", "rt_65536_ms", "rssi"):
            s[k] = stats(s[k])
    by_observed = {}
    for c in cycles:
        o = by_observed.setdefault(c.get("observed", "UNSAMPLED"), {"cycles": 0, "passed": 0, "scan_ms": []})
        o["cycles"] += 1
        o["passed"] += c.get("result") == "PASS"
        if "scan_ms" in c:
            o["scan_ms"].append(c["scan_ms"])
    for o in by_observed.values():
        o["scan_ms"] = stats(o["scan_ms"])
    for g in gw:
        by_state.setdefault(g["state"], {}).setdefault("gateway_readvertise_ms", []).append(g["readvertise_ms"])
    for s in by_state.values():
        if "gateway_readvertise_ms" in s:
            s["gateway_readvertise_ms"] = stats(s["gateway_readvertise_ms"])

    # Gateway samples per state: procState, screen and cgroup freeze (the matrix sample, or the extra sampler).
    for t, text in samples:
        s = by_state.setdefault(state_at(changes, t), {}).setdefault("gateway_samples", {})
        for item in text.split():
            key, _, value = item.partition("=")
            if key in ("procstate", "screen", "on_top", "keyguard") or (key == "freeze" and value != "?"):
                s.setdefault(key, {}).setdefault(value, 0)
                s[key][value] += 1
    freeze_file = log_dir / f"lt1-gateway-freeze-{stamp}.log"
    if freeze_file.exists():
        for line in freeze_file.read_text().splitlines():
            m = re.match(r"^\d\d-\d\d (\d\d:\d\d:\d\d) (freeze=\S+)$", line)
            if m:
                s = by_state.setdefault(state_at(changes, tod(m.group(1))), {}).setdefault("gateway_samples", {})
                s.setdefault("freeze_extra_sampler", {}).setdefault(m.group(2), 0)
                s["freeze_extra_sampler"][m.group(2)] += 1
    report = {
        "stamp": stamp,
        "state_changes": [{"at": hms(t), "state": n} for t, n in changes],
        "by_state": by_state,
        "by_observed_gateway_state": by_observed,
        "soak_result": soak,
        "cycles_seen": len(cycles),
        "cycle_headers_missing_from_capture": [c["cycle"] for c in cycles if c.get("header_missing")],
        "cycles": [dict({k: v for k, v in c.items() if k not in ("start", "scan_at", "connecting_at")},
                        start=hms(c["start"])) for c in cycles],
        "gateway_readvertise": [{"at": hms(g["at"]), "state": g["state"], "ms": g["readvertise_ms"]} for g in gw],
        "diag1": diag,
    }
    json.dump(report, sys.stdout, indent=1, ensure_ascii=False)
    print()


if __name__ == "__main__":
    main()
