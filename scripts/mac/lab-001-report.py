#!/usr/bin/env python3
"""LAB-001 report (ADR-0006 R9, D04): the H2-H5 table, and the media runs of audio r2 U8.

Usage: lab-001-report.py LOG_DIR STAMP
       lab-001-report.py --words N [--lists K] [--lang en|fa]
       lab-001-report.py --scrub
       lab-001-report.py --capture ios|android
       lab-001-report.py --helper-json
       lab-001-report.py --self-test

LOG_DIR STAMP (written by scripts/mac/lab-001-run.sh):
- An H2-H5 run (h2-idle.json, h2-call.json, h3h4-selftest.json, h4-far-end.txt, h5-<case>.txt) gives a table per
  hypothesis: PASS, FAIL, UNKNOWN or INFO. H4 is judged by line C's answer only (A's routing is shown as a note).
- A media run (`media` or `g2media` mode: media-run-STAMP.log, media-ios-STAMP.log, media-android-STAMP.log) gives
  JSON. Per case (M0-M10; in g2media M3-M9 once per call, as M3.out ... M9.in): the owner's verdict, the checks of
  docs/lab/G2-MEDIA-procedure.md on the recorded fields (words heard as counts out of 5, yes/no answers), and the
  phones' lines inside the case's window as counters (line kinds with their count and first time, and per numeric
  key=value field its first, last and largest value). For M6, M8 and M9 also the log facts the procedure asks for
  (log_facts, below). Then the setup record, the state of the two phone logs, the G2-MEDIA criteria, a privacy scan of
  the three files and a result.

The verdicts are the people's. A case without a verdict FAILS; a PASS that its own recorded counts or answers
contradict (fewer than 4 of 5 words heard, a muted list heard, a control that did not act) FAILS; a case that was
never run is NOT_RUN. Counters only support the verdicts, never replace them. Even when every criterion holds the
report says "G2-MEDIA candidate for the lab configuration only": product G2-MEDIA stays BLOCKED (docs/GATES.md), and
the gate's record is the owner's, in TEST_RESULTS.

The label also needs the phones' logs (G2-MEDIA-procedure.md, "Pass and fail"). In a g2media run a missing or empty
phone log (no line of the capture format) makes the run INCOMPLETE. And unless the log facts of M6, M8 and M9 hold in
both calls the report says "needs log review" instead of the label:
- M6 (lock): no MEDIA channel end or port failure, the link never left READY, and both phones' media counters were
  logged throughout (at least 2 lines, never more than 15 s apart);
- M8 (link loss): the gateway logged the loss, then a new MEDIA offer, then the channel bound again; no port failure;
- M9 (long call): no MEDIA channel end or port failure before the hang-up (an end within 3 s before the first call
  end line of either phone, or after it, was asked for); on each phone at least max(12, seconds/10) counter lines;
  jitter depth at most 12 frames and target at most 10 (packages/protocol/constants.json: max target, plus the drift
  slack); neither grew by more than 2 frames (the drift slack) from the median of the first third of the lines to the
  median of the last third; frames lost, and the gateway's channel drops, at most 1 % of the frames counted.
The log facts never fail a case and never make a feasibility record more; a person reviews the logs they flag.

--helper-json copies the helper's probe/selftest output (stdin to stdout) for the H run's files: the device a track
was routed to is kept as its type only (an older helper's "routed": "TYPE:product name" becomes "routedType": TYPE;
a Bluetooth headset's name is the owner's), and number-like tokens are scrubbed.

The run log's lines are "HH:MM:SS text" in the Mac's local time; the phones' lines carry their own clock. The case
windows assume the three clocks agree to about a second (the run logs A's difference). Times are seconds of the day,
so a case across midnight is still cut right.

--words N prints N different random words from a built-in list (macOS has no shuf); --lists K prints K such lists,
one per line, with no word in two of them. --lang fa takes a Persian list. Never logged by the run script.
--scrub copies stdin to stdout line by line with every number-like token replaced by "<n>"; --capture ios|android
does the same for the run's captures, keeping only the lines the run may keep (CAPTURE_KEEP): from the iPhone relay,
SimCompanion lines at Notice or Error level starting "LK1 MEDIA", "LK1 CALLKIT", "LK1 CMD ", "LK1 state " or
"MEDIA1 " (the relay's header, which names the device, and every other line are dropped); from the gateway's logcat,
the tags SC.media, SC.lab, SC-CMD and SC-TEL, and SCLinkTest lines starting "LK1 media", "LK1 state", "LK1 READY" or
"central connected/disconnected". Number-like: 7 or more digits (any script), with up to two of the separators
" ().-/" between digits and an optional leading "+". Kept as they are: times (H:MM:SS[.ffffff]), dates
(YYYY-MM-DD), run stamps (YYYYMMDDTHHMMSSZ) and full 40-hex commit ids. Everything this report prints passes the same
scrubber; numbers it prints are counts, small values and times relative to a case's start.
--self-test checks the report on synthetic lines only.

Exit codes (CLAUDE.md): 0 ok, 1 fail (a media case FAILED or the privacy scan found a number-like token), 2 usage.
"""
import contextlib
import io
import json
import pathlib
import random
import re
import sys
import tempfile

THRESHOLD = 0.55  # must match ToneDetector.PRESENT_THRESHOLD
HEARD_MIN = 4     # words of 5 heard per direction for a PASS (G2-MEDIA-procedure.md)

# --- scrubbing -------------------------------------------------------------------------------------------------------
PROTECT = re.compile(r"\b\d{8}T\d{6}Z\b|\b[0-9a-f]{40}\b|\b\d{4}-\d\d-\d\d\b|\b\d{1,2}:\d\d:\d\d(?:\.\d{1,6})?\b")
NUMBER_LIKE = re.compile(r"\+?\d(?:[ ().\-/]{0,2}\d){6,}")


def _split_protected(text):
    """Yields (is_protected, piece) in order."""
    pos = 0
    for m in PROTECT.finditer(text):
        yield False, text[pos:m.start()]
        yield True, m.group()
        pos = m.end()
    yield False, text[pos:]


def scrub(text):
    return "".join(p if prot else NUMBER_LIKE.sub("<n>", p) for prot, p in _split_protected(text))


def number_like_count(text):
    return sum(len(NUMBER_LIKE.findall(p)) for prot, p in _split_protected(text) if not prot)


CAPTURE_KEEP = {
    "ios": re.compile(r" SimCompanion\(SimCompanion[.)]\S*\[\d+\] <(?:Notice|Error)>: "
                      r"(?:LK1 (?:MEDIA|CALLKIT|CMD) |LK1 state |MEDIA1 )"),
    "android": re.compile(r"^\d\d-\d\d [\d:.]+ [VDIWEF]/(?:(?:SC\.media|SC\.lab|SC-CMD|SC-TEL) *\("
                          r"|SCLinkTest *\(\s*\d+\): (?:LK1 (?:media|state|READY)|central (?:connected|disconnected)))"),
}


def scrub_stream(inp, out, keep=None):
    """Line by line, flushed (a capture runs for the whole call): carriage returns dropped, number-like tokens
    scrubbed; with keep, only the lines it matches."""
    for raw in iter(inp.readline, b""):
        line = raw.decode("utf-8", "replace").rstrip("\r\n")
        if keep is not None and not keep.search(line):
            continue
        out.write((scrub(line) + "\n").encode("utf-8"))
        out.flush()


# An older helper wrote "routed": "TYPE:productName" (AudioDeviceInfo; a headset's name is the owner's): type only.
ROUTED_NAME = re.compile(r'"routed"\s*:\s*"(-?\d+)(?::(?:[^"\\]|\\.)*)?"')
ROUTED_NONE = re.compile(r'"routed"\s*:\s*"(?:[^"\\]|\\.)*"')


# A JSON value with a fraction (org.json prints a score as 0.8734512345678): long enough to read as number-like.
JSON_FRACTION = re.compile(r'(:\s*)(-?\d+\.\d+(?:[eE][-+]?\d+)?)(?=\s*[,}\]])')


def short_fraction(m):
    """A fraction rounded so the scrubber keeps it: 3 places below 1 (a score), 1 place from 1 up (an rms)."""
    v = float(m.group(2))
    return m.group(1) + (f"{v:.3f}" if abs(v) < 1 else f"{v:.1f}")


def clean_helper_json(text):
    """The helper's probe/selftest output as the H run keeps it: routed device as its type only, fractions rounded
    (a score or an rms with many digits would otherwise be scrubbed to "<n>", breaking the JSON: LAB-001 run
    20261208T135843Z lost its H3 scores that way), then numbers scrubbed."""
    for rx, to in ((ROUTED_NAME, r'"routedType": \1'), (ROUTED_NONE, '"routedType": -1')):
        text = rx.sub(to, text)
    return scrub(JSON_FRACTION.sub(short_fraction, text))


# --- word lists ------------------------------------------------------------------------------------------------------
WORDS = {
    "en": (
        "apple anchor arrow badge baker bamboo basket beach bell berry blanket bottle bridge bucket butter cabin "
        "camel candle canoe carpet carrot castle cherry circle cloud cobra coffee copper cotton crayon desert dolphin "
        "donkey dragon drum eagle engine falcon feather fence forest fountain garden garlic giraffe glove guitar "
        "hammer harbor helmet honey island jacket jungle kettle kitten ladder lemon lizard magnet mango marble meadow "
        "melon mirror monkey needle orange oven paddle panda parrot pebble pencil pepper pillow planet pocket potato "
        "pumpkin puzzle rabbit raven ribbon river rocket saddle salmon sandal silver spider spoon squirrel statue "
        "sugar sunset table tiger tomato tractor tulip tunnel turtle valley velvet violin wagon walnut window winter "
        "wizard yogurt zebra"
    ).split(),
    "fa": (
        "سیب کتاب درخت ماشین خانه نان گل ماه ستاره دریا کوه باران برف پنجره صندلی میز قلم کفش چای پرنده ماهی اسب "
        "گربه خرگوش زنبور پروانه انار هندوانه پرتقال لیمو انگور گردو پسته بادام قاشق چنگال بشقاب لیوان کلید چراغ "
        "آینه دوچرخه قطار هواپیما کشتی جنگل بیابان رودخانه باغ مدرسه بازار تابستان زمستان پاییز بهار آفتاب ابر سنگ "
        "طلا نقره مداد کاغذ دفتر چمدان کلاه دستکش چتر بالش پتو فرش دیوار پله کوچه خیابان پل تونل شتر فیل زرافه طوطی "
        "گوجه هویج پیاز سیر عسل شکلات بستنی کیک توپ عروسک قایق جاده دهکده آسمان جزیره صدف"
    ).split(),
}


def words(n, lists=1, lang="en", rng=None):
    pool = WORDS[lang]
    if n < 1 or lists < 1 or n * lists > len(pool):
        raise ValueError("N and K must be at least 1, with N*K at most %d" % len(pool))
    picked = (rng or random.SystemRandom()).sample(pool, n * lists)
    return [picked[i * n:(i + 1) * n] for i in range(lists)]


# --- H2-H5 table ----------------------------------------------------------------------------------------------------
H5_CASES = ("screen_lock", "wifi_off", "process_kill", "reboot")  # the run's order


def load(p):
    """A helper snapshot. A value an older --helper-json scrubbed to <n> (it broke the JSON) is read as null."""
    try:
        text = pathlib.Path(p).read_text()
    except Exception as e:  # noqa: BLE001 - a missing snapshot is reported as UNKNOWN, not a crash
        return {"_error": type(e).__name__}
    try:
        return json.loads(text)
    except ValueError:
        try:
            return json.loads(re.sub(r"(:\s*)<n>(?=\s*[,}\]])", r"\1null", text))
        except ValueError as e:  # a garbled snapshot is reported as UNKNOWN, not a crash
            return {"_error": type(e).__name__}


def read_fields(p):
    """key=value lines of a small text file the run script wrote (h4-far-end.txt, h5-<case>.txt)."""
    try:
        text = pathlib.Path(p).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    out = {}
    for line in text.splitlines():
        k, sep, v = line.partition("=")
        if sep and re.fullmatch(r"[a-z_]+", k):
            out[k] = v.strip()
    return out


def verdict(ok):
    if ok is None:
        return "UNKNOWN"
    return "PASS" if ok else "FAIL"


def h_rows(d):
    rows = []
    idle = load(d / "h2-idle.json")
    call = load(d / "h2-call.json")
    # H2: interceptable true during the call. The idle value is recorded as measured: on AOSP main the API has no
    # call-state condition (LAB-001-procedure.md, note of 2026-12-05), so it is information, not a check.
    icall = call.get("interceptable") if isinstance(call, dict) else None
    rows.append(("H2", verdict(None if icall is None else icall is True),
                 f"interceptable idle={idle.get('interceptable')} (as measured) call={icall} sdk={call.get('sdk')}"))

    st = load(d / "h3h4-selftest.json")
    caps = st.get("capture", []) if isinstance(st, dict) else []
    injs = st.get("inject", []) if isinstance(st, dict) else []
    # H3: some capture method returns the phrase (score over threshold), not silence.
    best = None
    for c in caps:
        s = c.get("score")
        if isinstance(s, (int, float)) and (best is None or s > best[1]):
            best = (c.get("method"), s)
    # No score at all (none kept) is UNKNOWN, never FAIL or PASS; the helper's own flags are shown as a note only.
    h3 = None if best is None else best[1] >= THRESHOLD
    flagged = [str(c.get("method", "?")) for c in caps if isinstance(c, dict) and c.get("present") is True]
    quiet = load(d / "h4-quiet-selftest.json")
    qcaps = quiet.get("capture", []) if isinstance(quiet, dict) else []
    qinjs = quiet.get("inject", []) if isinstance(quiet, dict) else []
    rows.append(("H3", verdict(h3),
                 (f"best capture {best[0]} score={best[1]:.2f}" if best else
                  "no capture scores" + (f" (helper present flag on: {', '.join(flagged)})" if flagged else "")) +
                 " (far-end phrase, in-memory; samples discarded)" +
                 ("; control with line C silent: phrase present on " +
                  (", ".join(str(c.get("method", "?")) for c in qcaps if isinstance(c, dict) and c.get("present"))
                   or "no method") if qcaps else "")))

    # H4: judged on line C only (VOICE_UPLINK on A can be blind to injected audio). A's routing is a note, from the
    # injection line C was asked about: the quiet one when the run has it (C silent, so C hears only A's phrase).
    routed = [i for i in (qinjs or injs) if isinstance(i, dict) and i.get("routedToCall")]
    far = read_fields(d / "h4-far-end.txt") or {}
    present = far.get("present")
    h4 = {"yes": True, "no": False}.get(present)
    rows.append(("H4", verdict(h4),
                 "line C (detector or ear): " + ({"yes": "phrase found", "no": "phrase not found"}.get(present, "not recorded"))
                 + (f" score={far['score']}" if re.fullmatch(r"\d?\.\d{1,3}|[01]", far.get("score", "")) else "")
                 + "; A injected and routed to call: "
                 + (", ".join(str(i.get("method", "?")) for i in routed) if routed else "none")))

    # H5: for each disturbance, whether the serving helper process was still there afterwards.
    h5 = []
    for case in H5_CASES:
        f = read_fields(d / f"h5-{case}.txt")
        state = (f or {}).get("helper")
        lines = (f or {}).get("sc_lab_lines", "?")
        h5.append(f"{case}=" + ({"running": "running", "not_running": "not running",
                                  "unknown": "unknown (A not on adb)"}.get(state, "not recorded"))
                  + (f" (SC.lab lines {lines})" if f else ""))
    rows.append(("H5", "INFO", "; ".join(h5)))
    return rows


def h_table(d):
    out = ["LAB-001 H2-H5 run", "-" * 72]
    for hid, v, note in h_rows(d):
        out.append(f"  {hid:4} {v:8} {note}")
    out += ["-" * 72,
            "Note: results apply only to this device/build. A PASS does not establish a supported production path."]
    return scrub("\n".join(out))


# --- media runs -------------------------------------------------------------------------------------------------------
RUN = re.compile(r"^(\d\d):(\d\d):(\d\d) (.*)$")
CASE_LINE = re.compile(r"^(M\d{1,2}(?:\.(?:out|in))?) (start|end|([A-Za-z_][A-Za-z0-9_]*(?:@[a-z0-9]+)?)=(.*))$")
SETUP = re.compile(r"^setup ([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
MODE = re.compile(r"^run mode=(media|g2media)$")
IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d(?:\.\d+)?) \S+\[\d+\] <(\w+)>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) ([VDIWEF])/([\w.\-]+)\s*\(\s*\d+\): (.*)$")
KV = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(-?\d+(?:\.\d+)?)[,;)]*$")
ROUTE = re.compile(r"\b(in|out)=\[([A-Za-z,]*)\]")
HEARD = re.compile(r"^([0-5])/5$")
VERDICTS = ("PASS", "FAIL", "NOT_RUN")

STEPS = {5: ("speaker", "headset", "receiver"), 9: ("r1", "r2", "r3", "r4", "r5")}
YES_FOR_PASS = {"helper_connected": "yes", "mic_permission": "yes", "echo": "no", "pumping": "no",
                "call_stayed_up": "yes", "audio_returned": "yes", "dtmf_ok": "yes", "hold_ok": "yes", "hangup_ok": "yes"}
BOTH = ("heard_at_B", "heard_at_C")


def required(base):
    """The fields a case must record (G2-MEDIA-procedure.md, the case table)."""
    if base == 0:
        return ("helper_connected", "mic_permission")
    if base in (1, 2):
        return ("consent",) + BOTH
    if base == 3:
        return BOTH + ("echo", "pumping")
    if base == 4:
        return ("heard_at_C_muted", "heard_at_C")
    if base in (5, 9):
        extra = ("dtmf_ok", "hold_ok", "hangup_ok", "minutes") if base == 9 else ()
        return tuple(f"{f}@{s}" for s in STEPS[base] for f in BOTH) + extra
    if base in (6, 7):
        return BOTH
    if base == 8:
        return ("call_stayed_up", "audio_returned", "recovery_s") + BOTH
    return ()


def expected_cases(mode):
    if mode == "g2media":
        return ["M0", "M1", "M2"] + [f"M{b}.{c}" for c in ("out", "in") for b in range(3, 10)]
    return [f"M{b}" for b in range(0, 10)]


def base_of(case):
    return int(case[1:].split(".")[0])


def judge(case, rec):
    """(status, reasons) for one case from its recorded fields; the people's verdict, checked against its record."""
    f = rec["fields"]
    v = f.get("verdict")
    if v is None:
        return "FAIL", ["no verdict recorded"]
    if v not in VERDICTS:
        return "FAIL", ["verdict is not PASS, FAIL or NOT_RUN"]
    if v == "NOT_RUN":
        return "NOT_RUN", []
    reasons = []
    if rec["start"] is None or rec["end"] is None:
        reasons.append("case start or end line missing")
    base = base_of(case)
    for k in required(base):
        if k not in f:
            reasons.append(f"{k} not recorded")
    for k, val in f.items():
        name, _, step = k.partition("@")
        if name.startswith("heard_at_"):
            m = HEARD.match(val)
            if val == "NOT_RUN":
                if not (base == 5 and step == "headset"):  # only the headset step may be left out (and is untested)
                    reasons.append(f"{k} not run")
            elif not m:
                reasons.append(f"{k} is not a count out of 5")
            elif name.endswith("_muted"):
                if int(m.group(1)) != 0:
                    reasons.append(f"{k}: words of the muted list were heard")
            elif int(m.group(1)) < HEARD_MIN:
                reasons.append(f"{k}: fewer than {HEARD_MIN} of 5 words heard")
        elif name in YES_FOR_PASS and val != YES_FOR_PASS[name]:
            reasons.append(f"{k}={val if val in ('yes', 'no') else '?'}")
        elif name == "consent" and not re.fullmatch(r"\d\d:\d\d", val):
            reasons.append("consent time not recorded as HH:MM")
        elif name in ("recovery_s", "minutes") and not re.fullmatch(r"\d{1,4}", val):
            reasons.append(f"{k} is not a whole number")
    if base == 9 and re.fullmatch(r"\d{1,4}", f.get("minutes", "")) and int(f["minutes"]) < 10:
        reasons.append("call shorter than 10 minutes")
    if v == "FAIL":
        return "FAIL", ["the verdict is FAIL"] + reasons
    if reasons:
        return "FAIL", reasons
    return "PASS", []


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


TAG_WORD = re.compile(r"[A-Z]{2,8}\d")  # LK1, MEDIA1: the only words of a line kind that may hold a digit


def kind(msg):
    """The line's leading words up to its first field, number or bracket (at most 6): "MEDIA1 stats rx"."""
    words_ = []
    for tok in msg.replace("|", " | ").split():
        if tok == "|" or "=" in tok or tok[0] in "([<":
            break
        if any(c.isdigit() for c in tok) and not TAG_WORD.fullmatch(tok.rstrip(":")):
            break
        words_.append(tok.rstrip(":,;"))
        if len(words_) == 6:
            break
    return " ".join(w for w in words_ if w) or "?"


def numbers(msg):
    """{key: value} for numeric key=value tokens; a key takes the bare lowercase word before its segment's first
    key=value ("tx", "rx", "jitter:") as prefix."""
    out = {}
    for seg in msg.split(" | "):
        prefix, seen_kv = "", False
        for tok in seg.split():
            m = KV.match(tok)
            if m:
                key = f"{prefix}.{m.group(1)}" if prefix else m.group(1)
                out[key] = float(m.group(2)) if "." in m.group(2) else int(m.group(2))
            elif not seen_kv and re.fullmatch(r"[a-z]{2,10}:?", tok):
                prefix = tok.rstrip(":")
            seen_kv = seen_kv or "=" in tok
    return out


def small(v):
    """A value safe to print: a large one would read as number-like."""
    if isinstance(v, float):
        v = round(v, 1)
    return v if abs(v) < 100000 else "<n>"


def parse_phone_lines(path, rx, source):
    out = []
    try:
        text = pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return out, None
    for line in text.splitlines():
        m = rx.match(line)
        if not m:
            continue
        g = m.groups()
        t = secs(g[0], g[1], g[2])
        if source == "iphone":
            level, msg = g[3], g[4]
        else:
            level, msg = g[3], f"{g[4]}: {g[5]}"
        out.append((t, level, msg))
    return out, text


def in_window(lines, start, end):
    """(seconds after the case's start, level, message) of the phone lines from the case's start to its end (plus
    1 s); times are seconds of the day, so a case across midnight still gets its lines (modulo one day)."""
    dur = (end - start) % 86400
    out = []
    for t, level, msg in lines:
        rel = (t - start) % 86400
        if rel <= dur + 1:
            out.append((rel, level, msg))
    return out


def window_counters(lines, start, end):
    """Counters of the phone lines in the case's window (in_window)."""
    kinds, first, raw, routes, errors = {}, {}, {}, [], 0
    for rel, level, msg in in_window(lines, start, end):
        k = kind(msg)
        kinds[k] = kinds.get(k, 0) + 1
        first.setdefault(k, small(rel))
        if level in ("Error", "Fault", "E", "F"):
            errors += 1
        for r in ROUTE.findall(msg):
            s = f"{r[0]}=[{r[1]}]"
            if s not in routes:
                routes.append(s)
        for key, val in numbers(msg).items():
            st = raw.setdefault(k, {}).setdefault(key, [0, val, val, val])  # n, first, last, max
            st[0] += 1
            st[2] = val
            st[3] = max(st[3], val)
    stats = {k: {key: {"n": v[0], "first": small(v[1]), "last": small(v[2]), "max": small(v[3])}
                 for key, v in per.items()} for k, per in raw.items()}
    return {"lines": sum(kinds.values()), "errors": errors, "kinds": kinds, "first_s": first, "routes": routes,
            "stats": stats}


# --- log facts behind the G2-MEDIA label (G2-MEDIA-procedure.md: M6, M8, M9) ---------------------------------------
MAX_TARGET_FRAMES = 10   # packages/protocol/constants.json media.jitter.max_target_frames (the self-test compares)
DRIFT_SLACK_FRAMES = 2   # media.jitter.drift_slack_frames: above target + slack the buffer drops frames for drift
DEPTH_MAX = MAX_TARGET_FRAMES + DRIFT_SLACK_FRAMES
GROWTH_MAX = DRIFT_SLACK_FRAMES  # frames, median of the first third of a call's counter lines to the last third
LOSS_MAX = 0.01          # frames lost or dropped, as a share of the frames counted
STATS_EVERY_S = 5        # both phones log media counters every 5 s (CallAudioEngine; GatewayMediaPump, 250 frames)
STATS_GAP_MAX_S = 3 * STATS_EVERY_S
CLOCK_SLACK_S = 3        # the two phones' clocks, and which side handles a hang-up first
# (name, pattern) per phone, on the message as parse_phone_lines gives it (the gateway's starts with its tag).
GW_MARKS = (
    ("media_end", re.compile(r"^SCLinkTest: LK1 media: MEDIA channel ended\b")),
    ("port_failed", re.compile(r"^SCLinkTest: LK1 media: (?:call audio port failed|MEDIA channel bound but the call "
                               r"audio port did not start)|^SC\.media: media pump: port (?:failed|refused)")),
    ("call_end", re.compile(r"^SCLinkTest: LK1 media: media stopped \(call ended\)"
                            r"|^SC-TEL: CALL_(?:REMOVED\b|CHANGED\b.*\bstate=(?:ENDING|ENDED|FAILED)\b)")),
    ("link_down", re.compile(r"^SCLinkTest: (?:central disconnected\b|LK1 state (?!READY\b|DEGRADED\b)[A-Z_]+"
                             r"|LK1 media: media stopped \(control session ended\))")),
    ("offer_made", re.compile(r"^SCLinkTest: LK1 media: MEDIA offer \d+ of \d+ made\b")),
    ("bound", re.compile(r"^SCLinkTest: LK1 media: MEDIA channel bound, pump started\b")),
)
IOS_MARKS = (
    ("media_end", re.compile(r"^LK1 MEDIA channel closed\b")),
    ("call_end", re.compile(r"^LK1 MEDIA call up=false\b")),
    ("link_down", re.compile(r"^LK1 state (?!READY\b|DEGRADED\b)[A-Z_]+")),
    ("bound", re.compile(r"^LK1 MEDIA channel bound\b")),
)
STATS_LINE = {"iphone": re.compile(r"^MEDIA1 stats rx "), "gateway": re.compile(r"^SC\.media: media pump: tx ")}


def _marks(wlines, table):
    return [(rel, name) for rel, _level, msg in wlines for name, rx in table if rx.search(msg)]


def _median(xs):
    s = sorted(xs)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def _rise(values):
    """How much a cumulative counter rose; a fall is a restart (a new engine or pump), counted again from 0."""
    total, prev = 0, None
    for v in values:
        if prev is not None:
            total += v - prev if v >= prev else v
        prev = v
    return total


def _counter_facts(side, series, dur, reasons, values):
    """M9: counter lines often enough; jitter depth and target bounded, without steady growth; losses bounded."""
    values[f"{side}_counter_lines"] = len(series)
    need = max(12, int(dur // (2 * STATS_EVERY_S)))
    if len(series) < need:
        reasons.append(f"{side}: {len(series)} media counter lines, fewer than {need}")
        return
    for key, limit in (("rx.depth", DEPTH_MAX), ("rx.target", MAX_TARGET_FRAMES)):
        xs = [n[key] for n in series if key in n]
        if not xs:
            reasons.append(f"{side}: no {key} in the counter lines")
            continue
        third = max(1, len(xs) // 3)
        growth = _median(xs[-third:]) - _median(xs[:third])
        values[f"{side}_{key}_max"] = small(max(xs))
        values[f"{side}_{key}_growth"] = small(growth)
        if max(xs) > limit:
            reasons.append(f"{side}: {key} above {limit} frames")
        if growth > GROWTH_MAX:
            reasons.append(f"{side}: {key} grew through the call")
    pairs = [("rx.lost", "rx.played")] + ([("tx.channel_drops", "tx.sent")] if side == "gateway" else [])
    for bad, good in pairs:
        rows = [n for n in series if bad in n and good in n]
        b, g = _rise([n[bad] for n in rows]), _rise([n[good] for n in rows])
        share = b / max(1, b + g)
        values[f"{side}_{bad}_pct"] = round(100 * share, 1)
        if share > LOSS_MAX:
            reasons.append(f"{side}: {bad} above {LOSS_MAX:.0%} of the frames")


def log_facts(base, ios_w, gw_w, dur):
    """{"holds", "reasons", "values"}: what G2-MEDIA-procedure.md asks of M6, M8 and M9 from the phones' lines in the
    case window (in_window). Supports the label only; never a case's status."""
    reasons, values = [], {}
    w = {"iphone": ios_w, "gateway": gw_w}
    marks = {"iphone": _marks(ios_w, IOS_MARKS), "gateway": _marks(gw_w, GW_MARKS)}
    ends = [rel for side in marks.values() for rel, name in side if name == "call_end"]
    first_end = min(ends) if ends else None
    if base in (6, 9):
        for side in ("iphone", "gateway"):
            unasked = [rel for rel, name in marks[side] if name in ("media_end", "port_failed")
                       and (first_end is None or rel < first_end - CLOCK_SLACK_S)]
            if unasked:
                reasons.append(f"{side}: MEDIA channel ended or port failed without a hang-up ({len(unasked)}x)")
    if base == 6:
        for side in ("iphone", "gateway"):
            if any(name == "link_down" for _, name in marks[side]):
                reasons.append(f"{side}: link left READY")
            times = [rel for rel, _level, msg in w[side] if STATS_LINE[side].search(msg)]
            gaps = [b - a for a, b in zip(times, times[1:])]
            values[f"{side}_counter_lines"] = len(times)
            values[f"{side}_counter_max_gap_s"] = small(max(gaps)) if gaps else None
            if len(times) < 2 or max(gaps) > STATS_GAP_MAX_S:
                reasons.append(f"{side}: media counters not logged throughout (MEDIA not shown flowing)")
    if base == 8:
        gw = marks["gateway"]
        loss = [rel for rel, name in gw if name in ("link_down", "media_end")]
        if not loss:
            reasons.append("gateway: no link loss logged")
        else:
            offers = [rel for rel, name in gw if name == "offer_made" and rel > min(loss)]
            bound = [rel for rel, name in gw if name == "bound" and offers and rel > offers[0]]
            if not offers:
                reasons.append("gateway: MEDIA not offered again after the loss")
            elif not bound:
                reasons.append("gateway: MEDIA channel not bound again after the new offer")
        if any(name == "port_failed" for _, name in gw):
            reasons.append("gateway: call audio port failed")
    if base == 9:
        for side in ("iphone", "gateway"):
            series = [numbers(msg) for _rel, _level, msg in w[side] if STATS_LINE[side].search(msg)]
            _counter_facts(side, series, dur, reasons, values)
    return {"holds": not reasons, "reasons": reasons, "values": values}


def parse_run_log(text):
    mode, setup, cases, order, built = None, {}, {}, [], False
    for line in text.splitlines():
        m = RUN.match(line)
        if not m:
            continue
        t = secs(m.group(1), m.group(2), m.group(3))
        body = m.group(4)
        mm = MODE.match(body)
        if mm:
            mode = mm.group(1)
            continue
        ms = SETUP.match(body)
        if ms:
            setup[ms.group(1)] = ms.group(2).strip()
            continue
        if body.startswith("build "):
            built = True
            continue
        mc = CASE_LINE.match(body)
        if not mc:
            continue
        case = mc.group(1)
        rec = cases.get(case)
        if rec is None:
            rec = cases[case] = {"start": None, "end": None, "fields": {}}
            order.append(case)
        if mc.group(2) == "start":
            rec["start"] = t
        elif mc.group(2) == "end":
            rec["end"] = t
        else:
            rec["fields"][mc.group(3)] = mc.group(4).strip()
    return mode, setup, cases, order, built


def printable_fields(f):
    """Recorded fields safe to print: counts, yes/no, verdicts, whole numbers and HH:MM; free text only as 'recorded'."""
    out = {}
    for k, v in f.items():
        if k == "note":
            out[k] = "recorded" if v else ""
        elif HEARD.match(v) or v in ("yes", "no", "NOT_RUN") or v in VERDICTS:
            out[k] = v
        elif re.fullmatch(r"\d{1,4}(?:\.\d)?", v) or re.fullmatch(r"\d\d:\d\d", v):
            out[k] = v
        else:
            out[k] = "recorded"
    return out


def media_report(d, stamp):
    run_text = (d / f"media-run-{stamp}.log").read_text(encoding="utf-8", errors="replace")
    mode, setup, cases, order, built = parse_run_log(run_text)
    ios, ios_text = parse_phone_lines(d / f"media-ios-{stamp}.log", IOS, "iphone")
    gw, gw_text = parse_phone_lines(d / f"media-android-{stamp}.log", AND, "gateway")
    mode = mode or "media"

    out_cases = {}
    for case in order + [c for c in expected_cases(mode) if c not in cases]:
        rec = cases.get(case)
        if rec is None:
            out_cases[case] = {"status": "NOT_RUN", "reasons": ["not in the run log"]}
            continue
        status, reasons = judge(case, rec)
        entry = {"status": status, "reasons": reasons, "recorded": printable_fields(rec["fields"])}
        base = base_of(case)
        if rec["start"] is not None and rec["end"] is not None:
            dur = (rec["end"] - rec["start"]) % 86400
            entry["seconds"] = small(int(dur))
            entry["iphone"] = window_counters(ios, rec["start"], rec["end"])
            entry["gateway"] = window_counters(gw, rec["start"], rec["end"])
            if base in (6, 8, 9):
                entry["log_facts"] = log_facts(base, in_window(ios, rec["start"], rec["end"]),
                                               in_window(gw, rec["start"], rec["end"]), dur)
        elif base in (6, 8, 9):
            entry["log_facts"] = {"holds": False, "reasons": ["case start or end line missing"], "values": {}}
        out_cases[case] = entry

    statuses = {c: e["status"] for c, e in out_cases.items()}
    privacy = {name: (number_like_count(t) if t is not None else "missing")
               for name, t in (("run_log", run_text), ("iphone", ios_text), ("gateway", gw_text))}
    privacy_ok = all(v == 0 for v in privacy.values() if v != "missing")
    # A phone log with no line of the capture format is empty: nothing shows what the phones did.
    phone_logs = {name: ("missing" if t is None else "empty" if not parsed else "present")
                  for name, t, parsed in (("iphone", ios_text, ios), ("gateway", gw_text, gw))}
    logs_ok = all(v == "present" for v in phone_logs.values())

    def yes(k):
        return setup.get(k) == "yes"

    g2_cases = [c for c in expected_cases("g2media") if c != "M0"]
    criteria = {
        "line_c_independent": setup.get("line_c") in ("independent", "owner_third_line"),
        "consent_recorded_each_call": all(re.fullmatch(r"\d\d:\d\d", cases.get(c, {"fields": {}})["fields"]
                                                       .get("consent", "")) for c in ("M1", "M2")),
        "three_separated_locations": yes("locations_separated"),
        "acoustic_pickup_excluded_method_recorded": bool(setup.get("isolation")),
        "public_data_paths_off": yes("data_off_A") and yes("data_off_B"),
        "every_case_passed_in_both_calls": all(statuses.get(c) == "PASS" for c in g2_cases),
        "mute_honoured_both_calls": all(statuses.get(c) == "PASS" for c in ("M4.out", "M4.in")),
        "phone_logs_present": logs_ok,
        "log_facts_m6_m8_m9_both_calls": all(out_cases.get(c, {}).get("log_facts", {}).get("holds") is True
                                             for c in g2_cases if base_of(c) in (6, 8, 9)),
    }
    # Headsets count as tested only when every M5 of the run PASSED with words counted on the headset step both ways.
    headset_tested = all(
        out_cases[c]["status"] == "PASS"
        and all(HEARD.match(out_cases[c].get("recorded", {}).get(f"{f}@headset", "")) for f in BOTH)
        for c in expected_cases(mode) if base_of(c) == 5)
    if any(s == "FAIL" for s in statuses.values()) or not privacy_ok:
        result = "FAIL"
    elif any(statuses.get(c) != "PASS" for c in expected_cases(mode)) or (mode == "g2media" and not logs_ok):
        result = "INCOMPLETE"
    else:
        result = "PASS"
    # Everything but the log facts: the people's verdicts, the setup record, the phone logs, privacy.
    label_ok = mode == "g2media" and result == "PASS" and all(
        v for k, v in criteria.items() if k != "log_facts_m6_m8_m9_both_calls")
    if label_ok and criteria["log_facts_m6_m8_m9_both_calls"]:
        evidence = "G2-MEDIA candidate for the lab configuration only (the gate record is the owner's, in TEST_RESULTS)"
    elif label_ok:
        evidence = ("needs log review: no G2-MEDIA candidate, the phones' logs do not show what G2-MEDIA-procedure.md "
                    "asks of M6, M8 and M9 (each case's log_facts); LAB-001 feasibility record only")
    else:
        evidence = "LAB-001 feasibility record only (not G2-MEDIA evidence)"
    report = {
        "mode": mode,
        "result": result,
        "cases": out_cases,
        "setup": {k: (v if v in ("yes", "no", "independent", "owner_third_line", "none", "en", "fa") else "recorded")
                  for k, v in setup.items()},
        "builds_recorded": built,
        "phone_logs": phone_logs,
        "g2_media_criteria": criteria,
        "headsets": "tested in M5" if headset_tested else "untested",
        "evidence_class": evidence,
        "product_g2_media": "BLOCKED: no supported production route (ADR-0006 rev 2, D04, D23/ADR-0011)",
        "privacy_number_like": privacy,
        "privacy": "PASS" if privacy_ok else "FAIL",
    }
    return report


def render(report):
    return scrub(json.dumps(report, indent=1, ensure_ascii=False, sort_keys=False))


def main(argv):
    args = argv[1:]
    if args == ["--self-test"]:
        return self_test()
    if args == ["--scrub"]:
        scrub_stream(sys.stdin.buffer, sys.stdout.buffer)
        return 0
    if len(args) == 2 and args[0] == "--capture" and args[1] in CAPTURE_KEEP:
        scrub_stream(sys.stdin.buffer, sys.stdout.buffer, CAPTURE_KEEP[args[1]])
        return 0
    if args == ["--helper-json"]:
        sys.stdout.write(clean_helper_json(sys.stdin.buffer.read().decode("utf-8", "replace").replace("\r", "")))
        return 0
    if args[:1] == ["--words"]:
        try:
            n = int(args[1])
            opts = dict(zip(args[2::2], args[3::2]))
            if len(args) % 2 or set(opts) - {"--lists", "--lang"} or opts.get("--lang", "en") not in WORDS:
                raise ValueError("options")
            lists = words(n, int(opts.get("--lists", "1")), opts.get("--lang", "en"))
        except (IndexError, ValueError) as e:
            print(f"usage: --words N [--lists K] [--lang en|fa] ({e})", file=sys.stderr)
            return 2
        for wl in lists:
            print(" ".join(wl))
        return 0
    if len(args) != 2 or args[0].startswith("-"):
        print(__doc__)
        return 2
    d, stamp = pathlib.Path(args[0]), args[1]
    if (d / f"media-run-{stamp}.log").is_file():
        report = media_report(d, stamp)
        print(render(report))
        return 1 if report["result"] == "FAIL" or report["privacy"] != "PASS" else 0
    print(h_table(d))
    return 0


# --- self-test (synthetic lines only) ---------------------------------------------------------------------------------
SYN_NUMBERS = ("+15550100123", "555-0100-123", "(555) 010 0123", "5550100123", "۵۵۵۰۱۰۰۱۲۳", "tel=5550100123",
               "id5550100123x")


def _syn_case(case, t0, fields, ios_msgs=(), gw_msgs=(), dur=20):
    """Run-log, iPhone and gateway lines for one synthetic case starting at second t0 of the day."""
    def hms(t):
        return "%02d:%02d:%02d" % (t // 3600 % 24, t // 60 % 60, t % 60)
    run = [f"{hms(t0)} {case} start"] + [f"{hms(t0 + 1)} {case} {k}={v}" for k, v in fields.items()]
    run.append(f"{hms(t0 + dur)} {case} end")
    ios = [f"Dec  6 {hms(t0 + 2 + i)}.123456 SimCompanion(SimCompanion.debug.dylib)[812] <Notice>: {m}"
           for i, m in enumerate(ios_msgs)]
    gw = []
    for i, m in enumerate(gw_msgs):  # "TAG: message" for another tag than SC.media
        tag, sep, rest = m.partition(": ")
        tag, rest = (tag, rest) if sep and tag in ("SCLinkTest", "SC-TEL", "SC-CMD", "SC.lab") else ("SC.media", m)
        gw.append(f"12-06 {hms(t0 + 2 + i)}.123 I/{tag}( 4321): {rest}")
    return run, ios, gw


def _ios_stats(depth, lost=0, k=1):
    return (f"MEDIA1 stats rx stream=downlink recv={250 * k} played={250 * k - lost} fec=0 plc=0 lost={lost} (0.0%) "
            f"late=0 (0.0%) dup=0 ovf=0 drift_drop=0 stretch=0 underruns=0 resets=0 depth={depth} target=4 "
            f"jitter_ms=12.5 decode_fail=0 frame_errors=[] | tx stream=uplink sent={250 * k} | ring_overwritten=0")


def _gw_stats(depth, drops=0, k=1):
    """A gateway periodic line in the pump's own format (audio r2 U5): cumulative tx, rx and send-queue counters; the
    encode and capture figures are the interval's own. The send queue's `sent` differs from tx's on purpose."""
    return (f"media pump: tx stream=DOWNLINK sent={250 * k} encode_fail=0 bad_frames=0 next_seq={250 * k} "
            f"channel_drops={drops} encode_us_avg=1100 encode_us_max={4800 if k == 1 else 1900} | capture arrivals=250 "
            f"gap_dev_ms=1.2 gap_worst_ms=40 gaps_over_50ms=0 zero_s=0 | rx stream=UPLINK recv={250 * k} "
            f"played={250 * k} fec=0 plc=0 lost=0 (0.0%) late=0 (0.0%) dup=0 ovf=0 drift_drop=0 stretch=0 underruns=0 "
            f"resets=0 depth={depth} target=4 jitter_ms=10.0 decode_fail=0 frame_errors=[] | sendq sent={250 * k - drops - 1} "
            f"dropped_late=0 dropped_overflow={drops} waits=0 carried_disc=0 refused=0 max_backlog=1 queued=1")


def _good_phone(case):
    """Synthetic phone lines that show what the procedure asks of M6, M8 and M9 (other cases: a few lines)."""
    base = base_of(case)
    if base == 6:  # locked: counters keep coming, nothing ends
        return ([_ios_stats(3, k=k) for k in range(1, 5)] + ["LK1 state READY"],
                ["media pump: started"] + [_gw_stats(3, k=k) for k in range(1, 5)])
    if base == 8:  # link loss, a new offer, bound again
        return (["LK1 state RECONNECTING", "LK1 MEDIA channel closed", "LK1 state READY", "LK1 MEDIA channel bound"],
                ["SCLinkTest: central disconnected", "SCLinkTest: LK1 media: media stopped (control session ended)",
                 "SCLinkTest: central connected (session 3)", "SCLinkTest: LK1 media: MEDIA offer 1 of 2 made",
                 "SCLinkTest: LK1 media: MEDIA channel bound, pump started", "media pump: started"])
    if base == 9:  # 12 counter lines each, steady; the hang-up from B ends the channel
        return ([_ios_stats(3 + k % 2, k=k) for k in range(1, 13)]
                + ["LK1 MEDIA call up=false", "LK1 MEDIA channel closed"],
                [_gw_stats(3 + k % 2, k=k) for k in range(1, 13)]
                + ["SCLinkTest: LK1 media: MEDIA channel ended CLOSED by peer", "SC-TEL: CALL_REMOVED call=c1"])
    return (["LK1 MEDIA channel bound", "MEDIA1 engine started in=[MicrophoneBuiltIn] out=[Receiver] rate=48000",
             "MEDIA1 stats rx stream=downlink recv=250 played=248 depth=3 target=4 jitter_ms=12.5 | tx stream=uplink "
             "sent=250",
             "MEDIA1 stats rx stream=downlink recv=500 played=497 depth=5 target=4 jitter_ms=14.0 | tx stream=uplink "
             "sent=500",
             "LK1 CALLKIT audio session activated", "LK1 state ACTIVE"],
            ["media pump: started",
             "media pump: tx stream=downlink sent=250 channel_drops=0 | rx stream=uplink recv=249"])


def _good_fields(case):
    base = base_of(case)
    f = {}
    for k in required(base):
        name = k.partition("@")[0]
        if name == "heard_at_C_muted":
            f[k] = "0/5"
        elif name.startswith("heard_at_"):
            f[k] = "5/5"
        elif name in YES_FOR_PASS:
            f[k] = YES_FOR_PASS[name]
        elif name == "consent":
            f[k] = "21:05"
        elif name == "minutes":
            f[k] = "11"
        elif name == "recovery_s":
            f[k] = "4"
    f["verdict"] = "PASS"
    return f


def _write_run(d, stamp, mode, cases, setup=None, extra_run=(), extra_ios=(), extra_gw=()):
    run = [f"20:59:58 run mode={mode}", "20:59:58 media run begins (capture 20261206T205958Z)",
           "20:59:58 build commit=" + "0123456789abcdef" * 2 + "01234567",
           "20:59:58 build android_patch=2026-11-01"]
    for k, v in (setup or {}).items():
        run.append(f"20:59:59 setup {k}={v}")
    ios, gw = list(extra_ios), list(extra_gw)
    t = 21 * 3600
    for case, fields, im, gm in cases:
        r, i, g = _syn_case(case, t, fields, im, gm)
        run += r
        ios += i
        gw += g
        t += 30
    run += list(extra_run)
    (d / f"media-run-{stamp}.log").write_text("\n".join(run) + "\n", encoding="utf-8")
    (d / f"media-ios-{stamp}.log").write_text("\n".join(ios) + "\n", encoding="utf-8")
    (d / f"media-android-{stamp}.log").write_text("\n".join(gw) + "\n", encoding="utf-8")


def self_test():
    failures = []

    def check(cond, what):
        if not cond:
            failures.append(what)

    # 1. Scrubber: every synthetic number form goes; protected forms stay.
    for n in SYN_NUMBERS:
        s = scrub(f"LK1 MEDIA x {n} y")
        check(number_like_count(s) == 0 and not re.search(r"0100|۰۱۰۰", s), f"scrub left a number in {n!r}")
    keep = "Dec  6 21:00:01.123456 12-06 21:00:01.123 2026-11-01 20261206T205958Z " + "0123456789abcdef" * 2 + "01234567"
    check(scrub(keep) == keep, "scrub changed a protected time, date, stamp or commit")
    check(scrub("21:00:01.1235550100123") != "21:00:01.1235550100123", "a number glued to a time was kept")
    check(scrub("recv=1500 played=1490 depth=3 target=4 jitter_ms=12.5") ==
          "recv=1500 played=1490 depth=3 target=4 jitter_ms=12.5", "scrub changed ordinary counters")
    buf = io.BytesIO()
    scrub_stream(io.BytesIO(("a 5550100123 b\nc ۵۵۵۰۱۰۰۱۲۳\n").encode("utf-8")), buf)
    check(buf.getvalue().decode("utf-8") == "a <n> b\nc <n>\n", "--scrub stream output")

    # 1a. The gateway's periodic line (audio r2 U5): each segment's keys under its own prefix, so the send queue's
    # `sent` never stands in for tx's, and the scrubber keeps every figure.
    gw = numbers(_gw_stats(3, drops=2, k=2))
    check(gw.get("tx.sent") == 500 and gw.get("tx.channel_drops") == 2 and gw.get("sendq.sent") == 497
          and gw.get("rx.depth") == 3 and gw.get("capture.gap_worst_ms") == 40 and gw.get("tx.encode_us_max") == 1900,
          f"gateway stats line keys {sorted(gw)}")
    check(scrub(_gw_stats(3, k=2)) == _gw_stats(3, k=2), "scrub changed a gateway stats line")

    # 1b. Capture filters: only the run's own lines are kept, scrubbed; the relay header and other lines are dropped.
    ios_in = ["[connected:00008000-STUBUDID] Owners iPhone",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion.debug.dylib)[812] <Notice>: MEDIA1 stats rx recv=5",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Error>: MEDIA1 engine start failed: x",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 MEDIA bound +15550100123",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 CALLKIT ended reason=2",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 state ACTIVE",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 CMD sent kind=DTMF",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 SMS body text",
              "Dec  6 21:00:01.123456 SimCompanion(SimCompanion)[812] <Debug>: MEDIA1 stats rx recv=5",
              "Dec  6 21:00:01.123456 OtherApp(Foundation)[99] <Notice>: MEDIA1 stats rx recv=5",
              "Dec  6 21:00:01.123456 SimCompanion(CoreFoundation)[812] <Notice>: LK1 MEDIA lookup"]
    and_in = ["12-06 21:00:01.123 I/SC.media( 4321): media pump: started\r",
              "12-06 21:00:01.123 W/SC.lab  ( 4321): read loop ended: IOException 5550100123\r",
              "12-06 21:00:01.123 I/SC-CMD  ( 4321): COMMAND kind=DTMF\r",
              "12-06 21:00:01.123 I/SC-TEL  ( 4321): CALL state=ACTIVE\r",
              "12-06 21:00:01.123 I/SCLinkTest( 4321): LK1 media: MEDIA offer 1 of 2 made\r",
              "12-06 21:00:01.123 I/SCLinkTest( 4321): LK1 state ACTIVE\r",
              "12-06 21:00:01.123 I/SCLinkTest( 4321): LK1 READY v1.0 send_limit=244\r",
              "12-06 21:00:01.123 I/SCLinkTest( 4321): central connected (session 2)\r",
              "12-06 21:00:01.123 I/SCLinkTest( 4321): LK1 sms body +15550100123\r",
              "12-06 21:00:01.123 I/OtherTag( 4321): SC.media( lookalike\r",
              "--------- beginning of main\r"]
    for name, lines_in, kept in (("ios", ios_in, (1, 2, 3, 4, 5, 6)), ("android", and_in, (0, 1, 2, 3, 4, 5, 6, 7))):
        buf = io.BytesIO()
        scrub_stream(io.BytesIO(("\n".join(lines_in) + "\n").encode("utf-8")), buf, CAPTURE_KEEP[name])
        want = "".join(scrub(lines_in[i].rstrip("\r")) + "\n" for i in kept)
        check(buf.getvalue().decode("utf-8") == want, f"--capture {name} kept the wrong lines")
        check(number_like_count(buf.getvalue().decode("utf-8")) == 0, f"--capture {name} let a number through")

    # 1c. --helper-json: the routed device's type only, never its product name (also escaped quotes); numbers scrubbed.
    helper_out = json.dumps({"inject": [
        {"method": "intercept", "ok": True, "routed": "18:Owner Synthpods Pro", "routedToCall": False},
        {"method": "telephony_tx", "ok": True, "routed": "7:Owner\"s Synth \\ Headset", "routedToCall": True},
        {"method": "x", "ok": True, "routed": "none", "routedToCall": False},
        {"method": "y", "ok": False, "error": "IllegalStateException: line " + SYN_NUMBERS[3]}]}, indent=1)
    cleaned = clean_helper_json("warning: a stub line\r\n" + helper_out)
    got = json.loads(cleaned.split("\n", 1)[1])["inject"]
    check([i.get("routedType") for i in got] == [18, 7, -1, None] and not any("routed" in i for i in got)
          and "Synth" not in cleaned and "Owner" not in cleaned and number_like_count(cleaned) == 0,
          "--helper-json kept a routed device's name or a number")
    check(json.loads(clean_helper_json(json.dumps({"interceptable": True, "sdk": 35}))) ==
          {"interceptable": True, "sdk": 35}, "--helper-json changed a probe")
    # 1c'. Long fractions (org.json's doubles) are rounded, not scrubbed: the JSON stays valid and keeps the scores.
    long_out = '{"capture": [{"method": "voice_downlink", "rms": 1234.567890123, "score": 0.8734512345678,\n' \
               '"segmentsMatched": 12, "present": true}, {"score": 1.0E-4, "rms": 0}]}'
    try:
        got = json.loads(clean_helper_json(long_out))["capture"]
    except ValueError:  # the scrubbed <n> of run 20261208T135843Z
        got = None
    check(got is not None and got[0]["score"] == 0.873 and got[0]["rms"] == 1234.6 and got[0]["segmentsMatched"] == 12
          and got[1]["score"] == 0.0 and got[1]["rms"] == 0 and number_like_count(clean_helper_json(long_out)) == 0,
          "--helper-json lost a score (invalid JSON) or let a number through")

    # 1d. The jitter limits of the log facts are the protocol's (when the repository's constants.json is there).
    consts = pathlib.Path(__file__).resolve().parents[2] / "packages" / "protocol" / "constants.json"
    if consts.is_file():
        jit = json.loads(consts.read_text(encoding="utf-8"))["media"]["jitter"]
        check((jit["max_target_frames"], jit["drift_slack_frames"]) == (MAX_TARGET_FRAMES, DRIFT_SLACK_FRAMES),
              "the log facts' jitter limits differ from packages/protocol/constants.json")

    # 2. Word lists: only built-in words, distinct, disjoint lists, bounds.
    for lang in WORDS:
        pool = set(WORDS[lang])
        check(len(pool) == len(WORDS[lang]) and len(pool) >= 80, f"{lang} list has duplicates or is short")
        check(not any(any(c.isdigit() for c in w) or "\u200c" in w for w in pool), f"{lang} list has a digit or ZWNJ")
        for _ in range(200):
            ls = words(5, 2, lang)
            flat = [w for wl in ls for w in wl]
            check(all(w in pool for w in flat), f"{lang}: a word not from the list")
            check(len(set(flat)) == 10 and all(len(wl) == 5 for wl in ls), f"{lang}: repeated word or wrong length")
    for bad in ((0, 1), (5, 0), (len(WORDS["en"]) + 1, 1)):
        try:
            words(bad[0], bad[1])
            check(False, f"words{bad} accepted")
        except ValueError:
            pass
    with contextlib.redirect_stderr(io.StringIO()):
        check(main(["x", "--words", "5", "--lists", "3", "--lang", "xx"]) == 2, "--lang xx accepted")

    with tempfile.TemporaryDirectory() as tmp:
        d = pathlib.Path(tmp)
        full_setup = {"line_c": "independent", "locations_separated": "yes", "isolation": "A face down, covered",
                      "data_off_A": "yes", "data_off_B": "yes", "h2_h4_pass": "yes", "words_lang": "en"}
        # 3. Every case of a g2media run is parsed, with its window counters; all good gives PASS and the candidate.
        def g2_good():
            runs = [(c, _good_fields(c)) + _good_phone(c) for c in expected_cases("g2media")]
            runs[expected_cases("g2media").index("M5.in")][1].update(
                {"heard_at_B@headset": "NOT_RUN", "heard_at_C@headset": "NOT_RUN"})
            return runs

        _write_run(d, "S1", "g2media", g2_good(), full_setup)
        r = media_report(d, "S1")
        check(set(r["cases"]) == set(expected_cases("g2media")), "g2media: not every case parsed")
        check(all(e["status"] == "PASS" for e in r["cases"].values()), "g2media: a good case did not PASS")
        check(r["result"] == "PASS" and all(r["g2_media_criteria"].values()), "g2media: result or criteria")
        check(r["evidence_class"].startswith("G2-MEDIA candidate for the lab configuration only"), "g2media: class")
        check(r["phone_logs"] == {"iphone": "present", "gateway": "present"}, "g2media: phone logs")
        for c in ("M6.out", "M6.in", "M8.out", "M8.in", "M9.out", "M9.in"):
            check(r["cases"][c]["log_facts"] == {"holds": True, "reasons": [], "values": r["cases"][c]["log_facts"]
                                                 ["values"]}, f"{c}: good phone lines, log facts do not hold")
        check(r["cases"]["M9.out"]["log_facts"]["values"].get("gateway_rx.depth_growth") == 0,
              "M9: growth not computed")
        check("log_facts" not in r["cases"]["M7.out"], "log facts on a case that has none")
        check(r["setup"] == {"line_c": "independent", "locations_separated": "yes", "isolation": "recorded",
                             "data_off_A": "yes", "data_off_B": "yes", "h2_h4_pass": "yes", "words_lang": "en"},
              "g2media: setup record")
        check(r["headsets"] == "untested", "a NOT_RUN headset step is not reported untested")
        m1 = r["cases"]["M1"]
        check(m1["iphone"]["lines"] == 6 and m1["iphone"]["kinds"].get("MEDIA1 stats rx") == 2
              and m1["gateway"]["kinds"] == {"SC.media media pump started": 1, "SC.media media pump tx": 1},
              "window counters: line kinds")
        check(m1["iphone"]["first_s"]["LK1 MEDIA channel bound"] == 2.1, "window counters: first time")
        st = m1["iphone"]["stats"]["MEDIA1 stats rx"]
        check(st["rx.depth"] == {"n": 2, "first": 3, "last": 5, "max": 5} and st["tx.sent"]["max"] == 500,
              "window counters: numeric fields")
        check(m1["iphone"]["routes"] == ["in=[MicrophoneBuiltIn]", "out=[Receiver]"], "window counters: routes")
        check(r["product_g2_media"].startswith("BLOCKED"), "product G2-MEDIA not BLOCKED")

        # 4. An M-run: every case M0-M10 parsed; it is never more than a feasibility record.
        mr = [(c, _good_fields(c)) + _good_phone(c) for c in expected_cases("media") + ["M10"]]
        _write_run(d, "S2", "media", mr, full_setup)
        r = media_report(d, "S2")
        check(set(r["cases"]) == set(expected_cases("media") + ["M10"]), "media: not every case parsed")
        check(all(e["status"] == "PASS" for e in r["cases"].values()), "media: a good case did not PASS")
        check(r["result"] == "PASS" and r["evidence_class"].startswith("LAB-001 feasibility"), "media: class")
        check(r["headsets"] == "tested in M5", "a counted headset step is not reported tested")

        # 5. A missing verdict fails the case and the run; so do counts or answers that contradict a PASS.
        bad = [(c, dict(_good_fields(c)), (), ()) for c in expected_cases("media")]
        del bad[1][1]["verdict"]                       # M1: no verdict
        bad[3][1]["heard_at_C"] = "3/5"               # M3: too few words
        bad[4][1]["heard_at_C_muted"] = "1/5"         # M4: a muted word heard
        bad[5][1]["heard_at_B@speaker"] = "NOT_RUN"   # M5: only the headset step may be left out
        bad[9][1]["minutes"] = "9"                    # M9: too short
        bad[8][1]["call_stayed_up"] = "no"            # M8: the call dropped
        _write_run(d, "S3", "media", bad, full_setup)
        r = media_report(d, "S3")
        c = r["cases"]
        check(c["M1"]["status"] == "FAIL" and c["M1"]["reasons"] == ["no verdict recorded"], "missing verdict passed")
        for k in ("M3", "M4", "M5", "M8", "M9"):
            check(c[k]["status"] == "FAIL", f"{k}: a contradicted PASS was accepted")
        check(r["result"] == "FAIL", "run with a FAIL case is not FAIL")
        with contextlib.redirect_stdout(io.StringIO()):
            check(main(["x", str(d), "S3"]) == 1, "exit code of a FAIL run is not 1")

        # 6. Missing cases are NOT_RUN and make the run INCOMPLETE, never PASS; missing setup is not G2-MEDIA.
        _write_run(d, "S4", "g2media", [(c, _good_fields(c), (), ()) for c in ("M0", "M1", "M2")], {"line_c": "none"})
        r = media_report(d, "S4")
        check(r["result"] == "INCOMPLETE" and r["cases"]["M9.in"]["status"] == "NOT_RUN", "missing cases")
        check(not r["g2_media_criteria"]["line_c_independent"] and not r["g2_media_criteria"]["public_data_paths_off"]
              and r["evidence_class"].startswith("LAB-001 feasibility"), "missing setup gave G2-MEDIA")

        # 6b. The phones' logs behind the label. A missing or empty phone log: INCOMPLETE, never the candidate.
        for stamp, which, how in (("L1", "ios", "missing"), ("L2", "android", "empty")):
            _write_run(d, stamp, "g2media", g2_good(), full_setup)
            p = d / f"media-{which}-{stamp}.log"
            if how == "missing":
                p.unlink()
            else:
                p.write_text("--------- beginning of main\n", encoding="utf-8")
            r = media_report(d, stamp)
            side = {"ios": "iphone", "android": "gateway"}[which]
            check(r["phone_logs"][side] == how and r["result"] == "INCOMPLETE"
                  and not r["g2_media_criteria"]["phone_logs_present"]
                  and r["evidence_class"].startswith("LAB-001 feasibility"), f"a {how} {side} log gave the candidate")

        def review(stamp, case, side, lines, want):
            """A g2media run, all good but [case]'s [side] lines: the label is withheld for the reason [want]."""
            runs = g2_good()
            i = expected_cases("g2media").index(case)
            runs[i] = runs[i][:2] + ((lines, runs[i][3]) if side == "iphone" else (runs[i][2], lines))
            _write_run(d, stamp, "g2media", runs, full_setup)
            r = media_report(d, stamp)
            facts = r["cases"][case]["log_facts"]
            check(r["result"] == "PASS" and r["cases"][case]["status"] == "PASS",
                  f"{stamp}: log facts changed a verdict or the result")
            check(not facts["holds"] and any(want in x for x in facts["reasons"]), f"{stamp}: {case} log facts: {want}")
            check(not r["g2_media_criteria"]["log_facts_m6_m8_m9_both_calls"]
                  and r["evidence_class"].startswith("needs log review"), f"{stamp}: {case} gave the candidate")

        ios6, gw6 = _good_phone("M6.out")
        ios9, gw9 = _good_phone("M9.out")
        # M6: the MEDIA channel ended while B was locked; the link left READY; counters stopped while locked.
        review("L3", "M6.out", "gateway", gw6[:2] + ["SCLinkTest: LK1 media: MEDIA channel ended LINK_LOST"] + gw6[2:],
               "MEDIA channel ended or port failed without a hang-up")
        review("L4", "M6.in", "iphone", ios6 + ["LK1 state RECONNECTING"], "link left READY")
        review("L5", "M6.in", "iphone", ios6[:1] + ["LK1 MEDIA call up=true"], "media counters not logged throughout")
        # M8: the loss is logged but no new MEDIA offer follows.
        review("L6", "M8.in", "gateway",
               ["SCLinkTest: central disconnected", "SCLinkTest: central connected (session 3)", "media pump: started"],
               "MEDIA not offered again after the loss")
        # M9: the channel ended before the hang-up; depth grew steadily; too few counter lines; losses above 1 %.
        review("L7", "M9.in", "gateway", gw9[:5] + ["SCLinkTest: LK1 media: MEDIA channel ended LINK_LOST"] + gw9[5:],
               "MEDIA channel ended or port failed without a hang-up")
        review("L8", "M9.out", "iphone", [_ios_stats(d_, k=k) for k, d_ in enumerate(
            (3, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 12), 1)] + ios9[12:], "rx.depth grew through the call")
        review("L9", "M9.out", "gateway", gw9[:6] + gw9[12:], "media counter lines, fewer than 12")
        review("L10", "M9.in", "iphone", [_ios_stats(3, lost=5 * k, k=k) for k in range(1, 13)] + ios9[12:],
               "rx.lost above 1% of the frames")

        # 7. No number-like token gets through: numbers in the run log's free text, in the phones' lines and as keys.
        noisy_run = [f"21:30:00 M7 note=called {n} back" for n in SYN_NUMBERS] + \
                    [f"20:59:59 setup isolation=room {SYN_NUMBERS[0]}"]
        noisy_ios = [f"Dec  6 21:00:0{i}.123456 SimCompanion(SimCompanion)[812] <Notice>: LK1 MEDIA peer {n} k{n}=5"
                     for i, n in enumerate(SYN_NUMBERS)]
        noisy_gw = [f"12-06 21:00:0{i}.123 I/SC.lab( 4321): bridge failed: {n} big=123456789 f=0.123456789"
                    for i, n in enumerate(SYN_NUMBERS)]
        _write_run(d, "S5", "media", [(c, _good_fields(c), (), ()) for c in expected_cases("media")], full_setup,
                   noisy_run, noisy_ios, noisy_gw)
        r = media_report(d, "S5")
        text = render(r)
        check(number_like_count(text) == 0 and "0100" not in text and "۰۱۰۰" not in text and "123456789" not in text,
              "a number-like token got into the report")
        check(json.loads(text)["result"] == "FAIL" and r["privacy"] == "FAIL", "privacy scan did not see the numbers")

        # 8. The H2-H5 table reads its files, judges H4 on line C only and prints no number.
        (d / "h2-call.json").write_text(json.dumps({"interceptable": True, "sdk": 35}))
        (d / "h2-idle.json").write_text(json.dumps({"interceptable": True, "sdk": 35}))
        (d / "h3h4-selftest.json").write_text(json.dumps({"capture": [{"method": "voice_downlink", "score": 0.8}],
                                                          "inject": [{"method": "uplink_track", "routedToCall": True}]}))
        (d / "h4-far-end.txt").write_text("present=no\nscore=0.12\nnote=" + SYN_NUMBERS[0] + "\n")
        (d / "h5-screen_lock.txt").write_text("helper=running\nsc_lab_lines=2\n")
        rows = {h: (v, n) for h, v, n in h_rows(d)}
        check(rows["H2"][0] == "PASS" and rows["H3"][0] == "PASS", "H2/H3 table")
        check(h_rows(d / "absent")[0][1] == "UNKNOWN", "H2 without a snapshot is not UNKNOWN")
        check(rows["H4"][0] == "FAIL", "H4 not judged on line C's answer")
        check("screen_lock=running" in rows["H5"][1] and "reboot=not recorded" in rows["H5"][1], "H5 table")
        check(number_like_count(h_table(d)) == 0, "a number-like token in the H table")
        # 8b. A snapshot whose scores an older --helper-json scrubbed to <n>: H3 is UNKNOWN (never FAIL or PASS) and
        # names the helper's flags; the quiet control and its injection are read when the run has them.
        (d / "h3h4-selftest.json").write_text('{"capture": [{"method": "voice_downlink", "rms": <n>, "score": <n>, '
                                              '"present": true}], "inject": [{"method": "a", "routedToCall": true}]}')
        (d / "h4-quiet-selftest.json").write_text(json.dumps({
            "capture": [{"method": "voice_downlink", "score": 0, "present": False}],
            "inject": [{"method": "telephony_tx", "routedToCall": True}]}))
        rows = {h: (v, n) for h, v, n in h_rows(d)}
        check(rows["H3"][0] == "UNKNOWN" and "present flag on: voice_downlink" in rows["H3"][1]
              and "control with line C silent: phrase present on no method" in rows["H3"][1], "H3 without scores")
        check("routed to call: telephony_tx" in rows["H4"][1], "H4 routing not from the quiet injection")
        (d / "h3h4-selftest.json").write_text(json.dumps({"capture": [{"method": "voice_downlink", "score": 0.2}]}))
        check(h_rows(d)[1][1] == "FAIL", "H3 under the threshold is not FAIL")

    if failures:
        for f in failures:
            print("SELF-TEST FAIL:", f)
        return 1
    print("lab-001-report self-test: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
