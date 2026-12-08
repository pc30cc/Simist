#!/usr/bin/env python3
"""Development-UI contract check (D17 step U1, owner decision D21; docs/product/DEV-UI-CONTRACT.md).

The D17 product preview is built next to the development screens, which stay byte-identical and the default on every
plain or script launch. The device-run scripts, kb-fa, the lab procedures, DIAG-001, the evidence notes and the host
tests quote those screens' labels, debug texts, log lines, ids, launch keys and layout. tests/dev-ui-contract.json
pins them, and this script checks the tree against it:

  hash             sha256 of each protected file (the files the preview never edits)
  label            each quoted label with its exact English and Persian value, and the file that shows it
  literal          the verbatim Swift debug texts (Text(verbatim:), the debug buttons, the test-event notification)
  anchor           log and refusal texts, the SimCompanionApp.swift root (the scenePhase hook on the WindowGroup
                   content outside #if DEBUG, tabs, no view presented or layered over the root) and other anchors;
                   `count: 0` pins forbid a text
  order            structure anchors that must appear in this order in their file (layout, list positions, tabs)
  project          apps/ios/project.yml ids the scripts use (bundle id, display name, target, background modes)
  manifest         the gateway's activities and their attributes, the only LAUNCHER entry, the foreground service
  qr               the pairing QR's constants (ECC M, 4-module quiet zone, 280 dp, FilterQuality.None, FLAG_SECURE)
  launch_key       the launch extras and arguments the apps read, and the saved-state keys
  script           the launch form of every `am start` and the PKG/ACT ids in scripts/mac/*.sh, and every sc_* token
                   they send (a new or changed form or key fails until it is reviewed and recorded here)
  mutation_target  every scripts/mutation-smoke.sh target text exactly once in its file (as the smoke needs it);
                   contract_suite entries are left out here, so that each of them proves another class bites

A legitimate change to a protected file needs `--update-hash FILE --reason TEXT` in the same commit: a tripwire to
re-check the run texts that quote the file, not a ban. Other pins are edited in the JSON by hand, with the reason in
the commit message.

Usage (python3 -I, no third-party modules):
  scripts/check-dev-ui-contract.py [--root DIR] [--contract FILE]
  scripts/check-dev-ui-contract.py [--root DIR] --self-test
  scripts/check-dev-ui-contract.py [--root DIR] --update-hash FILE --reason TEXT
Exit codes: 0 the contract holds (or the self-test passed); 1 a check failed (each failure printed as
`FAIL [class] ...`) or the self-test found a check that does not bite; 2 usage error or an unreadable contract.
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path

CONTRACT = "tests/dev-ui-contract.json"
FORMAT = "simcompanion-dev-ui-contract"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
TOOLS_NS = "{http://schemas.android.com/tools}"
TEXT_GROUPS = ("literal", "anchor", "project", "qr", "launch_key")


class UsageError(Exception):
    """Exit 2: bad arguments, or a contract or a file the check cannot read as expected."""


# ---------------------------------------------------------------------------------------------------------------------
# Reading files


def read_text(root, rel):
    p = Path(root) / rel
    try:
        return p.read_bytes().decode("utf-8", errors="surrogateescape")
    except FileNotFoundError:
        return None


def sha256(root, rel):
    p = Path(root) / rel
    try:
        return hashlib.sha256(p.read_bytes()).hexdigest()
    except FileNotFoundError:
        return None


def load_contract(path):
    try:
        with open(path, encoding="utf-8") as f:
            c = json.load(f)
    except FileNotFoundError:
        raise UsageError(f"no contract at {path}")
    except (OSError, ValueError) as e:
        raise UsageError(f"cannot read the contract {path}: {e}")
    if not isinstance(c, dict) or c.get("format") != FORMAT or c.get("format_version") != 1:
        raise UsageError(f"{path} is not a {FORMAT} v1 file")
    return c


def write_contract(path, contract):
    with open(path, "w", encoding="utf-8") as f:
        f.write(json.dumps(contract, indent=2, ensure_ascii=False) + "\n")


_STRINGS_LINE = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')


def _unescape_strings(s):
    out, i = [], 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            n = s[i + 1]
            out.append({"n": "\n", "t": "\t", "r": "\r"}.get(n, n))
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def parse_apple_strings(text):
    """`"key" = "value";` lines of an old-style .strings file -> {key: [values]} (a key may wrongly repeat)."""
    table = {}
    for line in text.split("\n"):
        m = _STRINGS_LINE.match(line)
        if m:
            table.setdefault(_unescape_strings(m.group(1)), []).append(_unescape_strings(m.group(2)))
    return table


def parse_android_strings(text):
    """<string name=...> elements of a strings.xml -> {name: [text as ElementTree reads it]}."""
    try:
        root = ET.fromstring(text)
    except ET.ParseError as e:
        raise ValueError(str(e))
    table = {}
    for el in root.iter("string"):
        table.setdefault(el.get("name"), []).append("".join(el.itertext()))
    return table


# ---------------------------------------------------------------------------------------------------------------------
# scripts/mutation-smoke.sh: the MUTATIONS array, read the way bash reads it


def _bash_double_quoted(body, where):
    out, i = [], 0
    while i < len(body):
        ch = body[i]
        if ch == "\\" and i + 1 < len(body) and body[i + 1] in '"$`\\':
            out.append(body[i + 1])
            i += 2
            continue
        if ch in '"$`':
            raise UsageError(f"{where}: unescaped {ch!r} in a MUTATIONS entry (this reader does not expand it)")
        out.append(ch)
        i += 1
    return "".join(out)


def parse_mutations(text, where="scripts/mutation-smoke.sh"):
    """-> list of dicts id, file, from, to, suite; one double-quoted entry per line, comments allowed."""
    lines = text.split("\n")
    try:
        start = lines.index("MUTATIONS=(")
        end = lines.index(")", start)
    except ValueError:
        raise UsageError(f"{where}: no MUTATIONS=( ... ) block")
    entries = []
    for n, raw in enumerate(lines[start + 1:end], start=start + 2):
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        if len(s) < 2 or not (s.startswith('"') and s.endswith('"')):
            raise UsageError(f"{where}:{n}: a MUTATIONS entry that is not one double-quoted string")
        value = _bash_double_quoted(s[1:-1], f"{where}:{n}")
        # `IFS='|' read -r id file from to suite`: the last field takes the rest.
        parts = value.split("|")
        if len(parts) < 5:
            raise UsageError(f"{where}:{n}: fewer than 5 fields")
        entries.append({"id": parts[0], "file": parts[1], "from": parts[2], "to": parts[3],
                        "suite": "|".join(parts[4:]), "line": n})
    return entries


def bash_mutations(path):
    """The same array as bash itself reads it (self-test cross-check); None without bash."""
    bash = shutil.which("bash")
    if not bash:
        return None
    prog = ('eval "$(sed -n \'/^MUTATIONS=($/,/^)$/p\' "$1")"; '
            'for m in "${MUTATIONS[@]}"; do IFS="|" read -r id file from to suite <<<"$m"; '
            'printf "%s\\0%s\\0%s\\0%s\\0%s\\0" "$id" "$file" "$from" "$to" "$suite"; done')
    out = subprocess.run([bash, "-c", prog, "_", str(path)], capture_output=True, check=True).stdout
    f = out.decode("utf-8", errors="surrogateescape").split("\0")[:-1]
    return [dict(zip(("id", "file", "from", "to", "suite"), f[i:i + 5])) for i in range(0, len(f), 5)]


# ---------------------------------------------------------------------------------------------------------------------
# The checks. Each returns a list of (class, message); an empty list means the class holds.


def _count(text, pin):
    if "regex" in pin:
        return len(re.findall(pin["regex"], text, flags=re.MULTILINE))
    return text.count(pin["text"])


def _pin_label(pin):
    return f"regex {pin['regex']!r}" if "regex" in pin else repr(pin["text"])


def check_text_pins(root, contract, group):
    fails = []
    for pin in contract.get(group, []):
        text = read_text(root, pin["file"])
        if text is None:
            fails.append((group, f"{pin['file']}: file missing (pinned {_pin_label(pin)})"))
            continue
        n = _count(text, pin)
        if "count" in pin:
            if n != pin["count"]:
                fails.append((group, f"{pin['file']}: {_pin_label(pin)} found {n} times, expected {pin['count']}"
                              + (f" ({pin['why']})" if pin.get("why") else "")))
        elif n < pin.get("min", 1):
            fails.append((group, f"{pin['file']}: {_pin_label(pin)} not found"
                          + (f" ({pin['why']})" if pin.get("why") else "")))
    return fails


def check_order(root, contract):
    fails = []
    for o in contract.get("order", []):
        text = read_text(root, o["file"])
        if text is None:
            fails.append(("order", f"{o['file']}: file missing"))
            continue
        pos = 0
        for t in o["texts"]:
            i = text.find(t, pos)
            if i < 0:
                where = "anywhere" if text.find(t) < 0 else f"after {o['texts'][o['texts'].index(t) - 1]!r}"
                fails.append(("order", f"{o['file']}: {t!r} not found {where} ({o.get('why', 'order anchor')})"))
                break
            pos = i + len(t)
    return fails


def check_hashes(root, contract):
    fails = []
    for h in contract.get("hashed", []):
        got = sha256(root, h["path"])
        if got is None:
            fails.append(("hash", f"{h['path']}: protected file missing"))
        elif got != h["sha256"]:
            fails.append(("hash", f"{h['path']}: sha256 {got[:16]}… differs from the contract's {h['sha256'][:16]}… "
                                  "(a protected development file changed: re-check the run texts that quote it, then "
                                  "--update-hash FILE --reason TEXT in the same commit)"))
    return fails


def check_labels(root, contract):
    fails = []
    for platform, block in contract.get("labels", {}).items():
        parse = parse_apple_strings if block["format"] == "apple-strings" else parse_android_strings
        tables = {}
        for lang in ("en", "fa"):
            text = read_text(root, block[lang])
            if text is None:
                fails.append(("label", f"{block[lang]}: file missing"))
                continue
            try:
                tables[lang] = parse(text)
            except ValueError as e:
                fails.append(("label", f"{block[lang]}: cannot be parsed: {e}"))
        for e in block["entries"]:
            for lang in ("en", "fa"):
                if lang not in tables:
                    continue
                values = tables[lang].get(e["key"], [])
                if len(values) != 1:
                    fails.append(("label", f"{block[lang]}: {e['key']} defined {len(values)} times, expected once"))
                elif values[0] != e[lang]:
                    fails.append(("label", f"{block[lang]}: {e['key']} is {values[0]!r}, the contract says {e[lang]!r}"
                                  + (f" (quoted by {e['quoted_by']})" if e.get("quoted_by") else "")))
            ref = block["reference"].format(key=e["key"])
            for f in e.get("used_in", []):
                text = read_text(root, f)
                if text is None or ref not in text:
                    fails.append(("label", f"{f}: no {ref} (the screen that shows {e['key']})"))
    return fails


def _norm_name(name, package):
    return package + name if name.startswith(".") else name


def check_manifest(root, contract):
    m = contract.get("manifest")
    if not m:
        return []
    fails, package = [], m["package"]
    parsed = {}
    for rel in sorted(set(m["launcher_manifests"]) | {e["file"] for e in m["elements"]}):
        text = read_text(root, rel)
        if text is None:
            if rel in m.get("optional_manifests", []):
                continue
            fails.append(("manifest", f"{rel}: file missing"))
            continue
        try:
            parsed[rel] = ET.fromstring(text)
        except ET.ParseError as e:
            fails.append(("manifest", f"{rel}: cannot be parsed: {e}"))
    launchers = []
    # launcher_manifests lists the lowest priority first (main ... developmentDebug), as the manifest merger applies
    # them: an <intent-filter tools:node="removeAll"> under an activity in a later manifest drops the intent filters that
    # earlier manifests gave that activity (owner handover 2026-12-08: developmentDebug moves the launcher to the shell).
    for rel in m["launcher_manifests"]:
        doc = parsed.get(rel)
        if doc is None:
            continue
        for tag in ("activity", "activity-alias"):
            for act in doc.iter(tag):
                name = _norm_name(act.get(ANDROID_NS + "name") or "", package)
                if any(f.get(TOOLS_NS + "node") == "removeAll" for f in act.findall("intent-filter")):
                    launchers = [(r, n) for r, n in launchers if n != name]
                cats = {c.get(ANDROID_NS + "name") for f in act.iter("intent-filter")
                        if f.get(TOOLS_NS + "node") not in ("remove", "removeAll") for c in f.iter("category")}
                if "android.intent.category.LAUNCHER" in cats:
                    launchers.append((rel, name))
    if [n for _, n in launchers] != [m["launcher_activity"]]:
        fails.append(("manifest", f"LAUNCHER entries in the development variant's manifests are {launchers}; the only "
                                  f"one must be {m['launcher_activity']} (the app's icon, getLaunchIntentForPackage and "
                                  "the link notification's tap open it; every run script's `am start -n` names "
                                  "MainActivity explicitly)"))
    for e in m["elements"]:
        doc = parsed.get(e["file"])
        if doc is None:
            continue
        want = _norm_name(e["name"], package)
        found = [el for el in doc.iter(e["tag"]) if _norm_name(el.get(ANDROID_NS + "name") or "", package) == want]
        if len(found) != 1:
            fails.append(("manifest", f"{e['file']}: <{e['tag']}> {e['name']} declared {len(found)} times, expected once"))
            continue
        el = found[0]
        for attr, value in e.get("attributes", {}).items():
            got = el.get(ANDROID_NS + attr)
            if got != value:
                fails.append(("manifest", f"{e['file']}: {e['name']} android:{attr} is {got!r}, expected {value!r}"))
        for kind, key in (("action", "actions"), ("category", "categories")):
            want_set = set(e.get(key, []))
            if want_set:
                have = {x.get(ANDROID_NS + "name") for f in el.iter("intent-filter") for x in f.iter(kind)}
                if not want_set <= have:
                    fails.append(("manifest", f"{e['file']}: {e['name']} lacks intent-filter {kind} "
                                              f"{sorted(want_set - have)}"))
    for pin in m.get("pins", []):
        text = read_text(root, pin["file"])
        n = 0 if text is None else _count(text, pin)
        if n != pin.get("count", 1):
            fails.append(("manifest", f"{pin['file']}: {_pin_label(pin)} found {n} times, expected {pin.get('count', 1)}"))
    return fails


_AM_START = re.compile(r"\bam start\b(.*)$")
_ASSIGN = re.compile(r"^\s*(PKG|ACT)=(\S+)")
_SC_TOKEN = re.compile(r"(?<![A-Za-z0-9_])sc_[a-z0-9_]+(?![A-Za-z0-9_])")


def script_forms(text):
    """The launch forms of one script: every `am start` with its flags and component, and the PKG=/ACT= ids."""
    forms = []
    for line in text.split("\n"):
        a = _ASSIGN.match(line)
        if a and a.group(2).startswith(("com.", "$PKG")):
            forms.append(f"{a.group(1)}={a.group(2)}")
        for m in _AM_START.finditer(line):
            tokens = m.group(1).split()
            flags, component = [], None
            for i, t in enumerate(tokens):
                if t == "-n":
                    component = tokens[i + 1].strip("`'\"") if i + 1 < len(tokens) else ""
                    break
                if not t.startswith("-"):
                    break
                flags.append(t)
            forms.append(" ".join(["am start"] + flags + (["-n", component] if component is not None else [])))
    return sorted(forms)


def check_scripts(root, contract):
    s = contract.get("scripts")
    if not s:
        return []
    fails = []
    base = Path(root) / Path(s["glob"]).parent
    names = sorted(p.name for p in base.glob(Path(s["glob"]).name)) if base.is_dir() else []
    if not names:
        return [("script", f"no {s['glob']} found")]
    tokens = set()
    have = {}
    for name in names:
        text = read_text(root, str(Path(s["glob"]).parent / name))
        tokens |= set(_SC_TOKEN.findall(text))
        f = script_forms(text)
        if f:
            have[name] = f
    want_tokens = set(s["sc_tokens"])
    if tokens != want_tokens:
        fails.append(("script", f"sc_* tokens in {s['glob']} changed: new {sorted(tokens - want_tokens)}, gone "
                                f"{sorted(want_tokens - tokens)} (review the launch keys, AppSurface's development-"
                                "forcing list and ShellActivity's ignored extras, then record them here)"))
    want = s["launch_forms"]
    for name in sorted(set(have) | set(want)):
        a, b = Counter(have.get(name, [])), Counter(want.get(name, []))
        if a != b:
            fails.append(("script", f"{s['glob'].rsplit('/', 1)[0]}/{name}: launch forms changed: new "
                                    f"{sorted((a - b).elements())}, gone {sorted((b - a).elements())} (both forms must "
                                    "land on MainActivity in its own task; review, then record here)"))
    return fails


def check_mutation_targets(root, contract):
    ms = contract.get("mutation_smoke")
    if not ms:
        return []
    text = read_text(root, ms["file"])
    if text is None:
        return [("mutation_target", f"{ms['file']}: file missing")]
    fails = []
    entries = parse_mutations(text, ms["file"])
    functions = set(re.findall(r"^([a-z][a-z0-9_]*)\(\)\s*\{", text, flags=re.MULTILINE))
    ids = Counter(e["id"] for e in entries)
    for i, n in ids.items():
        if n > 1:
            fails.append(("mutation_target", f"{ms['file']}: id {i} used {n} times"))
    skip = set(ms.get("skip_suites", []))
    for e in entries:
        if e["suite"] not in functions:
            fails.append(("mutation_target", f"{ms['file']}:{e['line']}: {e['id']}: suite {e['suite']!r} is not a "
                                             "function of the script"))
        if e["suite"] in skip:
            continue
        target = read_text(root, e["file"])
        if target is None:
            fails.append(("mutation_target", f"{e['id']}: {e['file']} missing"))
            continue
        lines = sum(1 for line in target.split("\n") if e["from"] in line)  # grep -cF, as the smoke counts
        occurrences = target.count(e["from"]) if e["from"] else 0
        if lines != 1 or occurrences != 1:
            fails.append(("mutation_target", f"{e['id']}: target text found on {lines} lines ({occurrences} times) "
                                             f"in {e['file']}, the smoke needs exactly one: {e['from']!r}"))
    return fails


def check(root, contract):
    fails = []
    fails += check_hashes(root, contract)
    fails += check_labels(root, contract)
    for g in TEXT_GROUPS:
        fails += check_text_pins(root, contract, g)
    fails += check_order(root, contract)
    fails += check_manifest(root, contract)
    fails += check_scripts(root, contract)
    fails += check_mutation_targets(root, contract)
    return fails


def summary(contract):
    m = contract.get("mutation_smoke", {})
    return (f"{len(contract.get('hashed', []))} hashed files, "
            f"{sum(len(b['entries']) for b in contract.get('labels', {}).values())} labels (en+fa), "
            + ", ".join(f"{len(contract.get(g, []))} {g}" for g in TEXT_GROUPS)
            + f", {len(contract.get('order', []))} order groups, manifest, "
            f"{len(contract.get('scripts', {}).get('launch_forms', {}))} scripts with launch forms, "
            f"mutation targets of {m.get('file', '-')}")


def run_check(root, contract_path):
    contract = load_contract(contract_path)
    fails = check(root, contract)
    for cls, msg in fails:
        print(f"FAIL [{cls}] {msg}")
    if fails:
        print(f"dev-ui contract: {len(fails)} failure(s) in {len({c for c, _ in fails})} class(es): "
              f"{', '.join(sorted({c for c, _ in fails}))}")
        return 1
    print(f"dev-ui contract: OK ({summary(contract)})")
    return 0


# ---------------------------------------------------------------------------------------------------------------------
# --update-hash


def update_hash(root, contract_path, rel, reason):
    if not reason or not reason.strip():
        raise UsageError("--update-hash needs --reason TEXT (why the protected file changed, and that the run texts "
                         "quoting it were re-checked)")
    contract = load_contract(contract_path)
    rel = Path(rel).as_posix()
    if os.path.isabs(rel):
        rel = Path(os.path.relpath(rel, root)).as_posix()
    entry = next((h for h in contract["hashed"] if h["path"] == rel), None)
    if entry is None:
        raise UsageError(f"{rel} is not a hashed file of the contract")
    new = sha256(root, rel)
    if new is None:
        raise UsageError(f"{rel} does not exist under {root}")
    old = entry["sha256"]
    entry["sha256"] = new
    contract.setdefault("hash_log", []).append({
        "path": rel, "from": old, "to": new, "reason": reason.strip(),
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")})
    write_contract(contract_path, contract)
    print(f"updated {rel}: {old[:16]}… -> {new[:16]}… ({reason.strip()})")


# ---------------------------------------------------------------------------------------------------------------------
# --self-test: copy the covered files, break one item of each class, and require the check to fail on that class.


def covered_files(root, contract):
    files = {CONTRACT}
    files |= {h["path"] for h in contract.get("hashed", [])}
    for b in contract.get("labels", {}).values():
        files |= {b["en"], b["fa"]}
        for e in b["entries"]:
            files |= set(e.get("used_in", []))
    for g in TEXT_GROUPS:
        files |= {p["file"] for p in contract.get(g, [])}
    files |= {o["file"] for o in contract.get("order", [])}
    m = contract.get("manifest", {})
    files |= set(m.get("launcher_manifests", [])) | {e["file"] for e in m.get("elements", [])}
    files |= {p["file"] for p in m.get("pins", [])}
    s = contract.get("scripts")
    if s:
        files |= {str(Path(s["glob"]).parent / p.name) for p in (Path(root) / Path(s["glob"]).parent).glob(
            Path(s["glob"]).name)}
    ms = contract.get("mutation_smoke")
    if ms:
        files.add(ms["file"])
        files |= {e["file"] for e in parse_mutations(read_text(root, ms["file"]), ms["file"])}
    return sorted(f for f in files if (Path(root) / f).is_file())


def _replace_once(root, rel, old, new):
    p = Path(root) / rel
    s = p.read_bytes().decode("utf-8", errors="surrogateescape")
    if s.count(old) != 1:
        raise AssertionError(f"self-test mutation not applicable: {old!r} found {s.count(old)} times in {rel}")
    p.write_bytes(s.replace(old, new, 1).encode("utf-8", errors="surrogateescape"))


def _append(root, rel, extra):
    p = Path(root) / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    with open(p, "ab") as f:
        f.write(extra.encode("utf-8"))


def _write(root, rel, text):
    p = Path(root) / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text, encoding="utf-8")


_HOOK = ".onChange(of: scenePhase, initial: true) {"
_RELEASE_ELSE = re.compile(r"\n[ \t]*#else[ \t]*\n[ \t]*DiagnosticsView\(\)")


def _hook_span(s):
    """(start, end) of the scenePhase hook with the comment lines above it, the end after its closing brace."""
    i = s.find(_HOOK)
    if i < 0 or s.count(_HOOK) != 1:
        raise AssertionError(f"self-test mutation not applicable: {_HOOK!r} found {s.count(_HOOK)} times")
    depth, j = 0, i + len(_HOOK) - 1
    while j < len(s):
        depth += {"{": 1, "}": -1}.get(s[j], 0)
        j += 1
        if depth == 0:
            break
    start = s.rfind("\n", 0, i)
    while True:
        prev = s.rfind("\n", 0, start)
        if s[prev + 1:start].strip().startswith("//"):
            start = prev
        else:
            break
    return start, j


def _move_root_hook_into_debug(root, rel):
    """The scenePhase hook taken off the WindowGroup content and put at the end of the DEBUG branch of `content`."""
    p = Path(root) / rel
    s = p.read_text(encoding="utf-8")
    a, b = _hook_span(s)
    hook, s = s[a:b], s[:a] + s[b:]
    m = _RELEASE_ELSE.search(s)
    if not m:
        raise AssertionError(f"self-test mutation not applicable: no '#else DiagnosticsView()' in {rel}")
    p.write_text(s[:m.start()] + hook + s[m.start():], encoding="utf-8")


def _add_to_debug_root(root, rel, modifier):
    """A modifier appended to the DEBUG branch of `content` (an overlay or presentation of the product root)."""
    p = Path(root) / rel
    s = p.read_text(encoding="utf-8")
    m = _RELEASE_ELSE.search(s)
    if not m:
        raise AssertionError(f"self-test mutation not applicable: no '#else DiagnosticsView()' in {rel}")
    p.write_text(s[:m.start()] + "\n        " + modifier + s[m.start():], encoding="utf-8")


def self_test(root, contract_path):
    contract = load_contract(contract_path)
    files = covered_files(root, contract)
    failures = []
    passed = 0
    with tempfile.TemporaryDirectory(prefix="dev-ui-contract-selftest.") as tmp:
        pristine = Path(tmp) / "pristine"
        for rel in files:
            dst = pristine / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(Path(root) / rel, dst)
        if Path(contract_path).resolve() != (Path(root) / CONTRACT).resolve():
            shutil.copyfile(contract_path, pristine / CONTRACT)

        def fresh(name):
            d = Path(tmp) / name
            shutil.copytree(pristine, d)
            return d

        def classes_of(d):
            return {c for c, _ in check(d, load_contract(d / CONTRACT))}

        base = classes_of(pristine)
        if base:
            print(f"self-test: the unmodified copy of the {len(files)} covered files already fails: {sorted(base)}")
            return 1

        ms = contract["mutation_smoke"]
        entries = parse_mutations(read_text(pristine, ms["file"]), ms["file"])
        hashed = {h["path"] for h in contract["hashed"]}
        unhashed_target = next(e for e in entries if e["file"] not in hashed and e["suite"] not in
                               contract["mutation_smoke"].get("skip_suites", []))
        a = "apps/android/app/src"
        ios = "apps/ios/App/SimCompanion"
        script = next(iter(sorted(contract["scripts"]["launch_forms"])))
        script_rel = str(Path(contract["scripts"]["glob"]).parent / script)
        cases = [
            # (name, expected class, exact class set or None, mutate(d))
            ("Android label value", "label", None,
             lambda d: _replace_once(d, f"{a}/main/res/values/strings.xml", ">Start LK1 session<", ">Start session<")),
            ("iOS Persian label value", "label", None,
             lambda d: _replace_once(d, f"{ios}/fa.lproj/Localizable.strings",
                                     '"pairing.unpair.keep" = "' + contract_label(contract, "ios", "pairing.unpair.keep",
                                                                                 "fa") + '";',
                                     '"pairing.unpair.keep" = "بماند";')),
            ("label moved off its screen", "label", None,
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/ui/LinkTestScreen.kt",
                                     "Text(stringResource(R.string.link_session_start))",
                                     'Text("Start LK1 session")')),
            ("Swift debug literal", "literal", None,
             lambda d: _replace_once(d, f"{ios}/Link/CommandDevView.swift", 'Button("DTMF 1")', 'Button("DTMF one")')),
            ("scenePhase hook anchor (unhashed file)", "anchor", None,
             lambda d: _replace_once(d, f"{ios}/SimCompanionApp.swift", 'trigger: "app-active"', 'trigger: "appear"')),
            ("scenePhase hook moved into the development branch", ("anchor", "order"), None,
             lambda d: _move_root_hook_into_debug(d, f"{ios}/SimCompanionApp.swift")),
            ("DIAG1 app-active write moved inside #if DEBUG", "anchor", {"anchor"},
             lambda d: _replace_once(d, f"{ios}/SimCompanionApp.swift",
                                     'DiagnosticsLog.write(PlatformFactsProvider.collect(), trigger: "app-active")\n'
                                     '                        #if DEBUG\n',
                                     '#if DEBUG\n                        DiagnosticsLog.write('
                                     'PlatformFactsProvider.collect(), trigger: "app-active")\n')),
            ("product root presented over the development TabView", "anchor", {"anchor"},
             lambda d: _add_to_debug_root(d, f"{ios}/SimCompanionApp.swift",
                                          '.fullScreenCover(isPresented: .constant(true)) { Text(verbatim: "overlay") }')),
            ("product root layered over the development TabView", "anchor", {"anchor"},
             lambda d: _add_to_debug_root(d, f"{ios}/SimCompanionApp.swift",
                                          '.overlay { Text(verbatim: "overlay") }')),
            ("gateway log anchor (unhashed file)", "anchor", {"anchor"},
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt",
                                     'log("stopped")', 'log("halted")')),
            ("iPhone pairing move line (unhashed file)", "anchor", {"anchor"},
             lambda d: _replace_once(d, f"{ios}/Link/CompanionPairing.swift",
                                     r'log("pairing \(t.from.rawValue) -> \(t.to.rawValue)"',
                                     r'log("pairing \(t.from.rawValue) => \(t.to.rawValue)"')),
            ("gateway pairing move line (unhashed file)", "anchor", {"anchor"},
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/pairing/GatewayPairing.kt",
                                     'log("pairing ${t.from} -> ${t.to}', 'log("pairing ${t.from} => ${t.to}')),
            ("gateway pairing window line (unhashed file)", "anchor", {"anchor"},
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/pairing/GatewayPairing.kt",
                                     'log("pairing window $s")', 'log("pairing window: $s")')),
            ("iPhone 'LK1 CMD status' line (unhashed file)", "anchor", {"anchor"},
             lambda d: _replace_once(d, "apps/ios/Sources/SimCompanionCommands/CommandClient.swift",
                                     'onLog?("CMD status sims=', 'onLog?("CMD state sims=')),
            ("tab order (unhashed file)", "order", {"order"},
             lambda d: [_replace_once(d, f"{ios}/SimCompanionApp.swift", ".tag(1)", ".tag(9)"),
                        _replace_once(d, f"{ios}/SimCompanionApp.swift", ".tag(2)", ".tag(1)"),
                        _replace_once(d, f"{ios}/SimCompanionApp.swift", ".tag(9)", ".tag(2)")]),
            ("structure anchor in a hashed file", "order", None,
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/ui/LinkTestScreen.kt",
                                     "private const val PAIRING_ITEM = 3", "private const val PAIRING_ITEM = 4")),
            ("iPhone bundle id (project.yml)", "project", {"project"},
             lambda d: _replace_once(d, "apps/ios/project.yml", "com.example.simcompanion.companion.dev",
                                     "com.example.simcompanion.companion.preview")),
            ("manifest attribute", "manifest", None,
             lambda d: _replace_once(d, f"{a}/main/AndroidManifest.xml", 'android:screenOrientation="portrait"',
                                     'android:screenOrientation="unspecified"')),
            ("a second LAUNCHER entry in developmentDebug", "manifest", {"manifest"},
             lambda d: _replace_once(d, f"{a}/developmentDebug/AndroidManifest.xml", "    </application>",
                                     '<activity android:name=".ui.shell.OtherActivity">'
                                     '<intent-filter><action android:name="android.intent.action.MAIN" />'
                                     '<category android:name="android.intent.category.LAUNCHER" /></intent-filter>'
                                     '</activity></application>')),
            # Owner handover 2026-12-08: developmentDebug drops MainActivity's LAUNCHER filter for the shell's alias;
            # without that removal the variant has two launcher entries.
            ("MainActivity's LAUNCHER filter kept in developmentDebug", "manifest", None,
             lambda d: _replace_once(d, f"{a}/developmentDebug/AndroidManifest.xml",
                                     '<intent-filter tools:node="removeAll" />', "")),
            ("gateway application id (build.gradle.kts)", "manifest", {"manifest"},
             lambda d: _replace_once(d, "apps/android/app/build.gradle.kts", 'applicationIdSuffix = ".dev"',
                                     'applicationIdSuffix = ".preview"')),
            ("QR constant", "qr", None,
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/ui/PairingCard.kt",
                                     "EncodeHintType.MARGIN to 4", "EncodeHintType.MARGIN to 1")),
            ("gateway launch extra", "launch_key", None,
             lambda d: _replace_once(d, f"{a}/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt",
                                     '"sc_pairing_open"', '"sc_pairing_show"')),
            ("iPhone launch argument (unhashed file)", "launch_key", {"launch_key"},
             lambda d: _replace_once(d, f"{ios}/Link/LinkSessionModel.swift", 'forKey: "sc_session_max_age_ms"',
                                     'forKey: "sc_session_age_ms"')),
            ("new launch form in a script", "script", {"script"},
             lambda d: _append(d, script_rel, "\n# adb shell am start -n $PKG/com.example.simcompanion.gateway."
                                              "ui.shell.ShellActivity\n")),
            ("new launch key in a script", "script", {"script"},
             lambda d: _append(d, script_rel, "\n# --ez sc_open_preview true\n")),
            ("duplicated mutation target", "mutation_target", {"mutation_target"},
             lambda d: _append(d, unhashed_target["file"], "\n" + unhashed_target["from"] + "\n")),
            ("hash only (a blank line in a protected file)", "hash", {"hash"},
             lambda d: _append(d, f"{ios}/Calls/InCallView.swift", "\n")),
        ]
        # Each contract_suite entry of the mutation smoke must be caught by a class other than mutation_target.
        for e in entries:
            if e["suite"] in contract["mutation_smoke"].get("skip_suites", []):
                cases.append((f"mutation-smoke {e['id']}", None, None,
                              lambda d, e=e: _replace_once(d, e["file"], e["from"], e["to"])))

        for i, (name, want, exact, mutate) in enumerate(cases):
            d = fresh(f"case{i}")
            try:
                mutate(d)
            except AssertionError as err:
                failures.append(f"{name}: {err}")
                continue
            got = classes_of(d)
            wanted = {want} if isinstance(want, str) else set(want or ())  # a tuple: any one of these classes
            if not got:
                failures.append(f"{name}: the check passed on the mutated copy")
            elif wanted and not wanted & got:
                failures.append(f"{name}: failed only on {sorted(got)}, not on {' or '.join(sorted(wanted))}")
            elif exact is not None and got != exact:
                failures.append(f"{name}: failed on {sorted(got)}, expected exactly {sorted(exact)}")
            elif want is None and got <= {"mutation_target"}:
                failures.append(f"{name}: caught only by the mutation-target class")
            else:
                passed += 1
                print(f"self-test: {name}: caught by {', '.join(sorted(got))}")

        # --update-hash restores a passing check after a reviewed change, and refuses without a reason.
        d = fresh("update")
        _append(d, f"{ios}/Calls/InCallView.swift", "\n")
        rc_noreason = subprocess.run([sys.executable, "-I", __file__, "--root", str(d), "--update-hash",
                                      f"{ios}/Calls/InCallView.swift"], capture_output=True).returncode
        rc_update = subprocess.run([sys.executable, "-I", __file__, "--root", str(d), "--update-hash",
                                    f"{ios}/Calls/InCallView.swift", "--reason", "self-test"],
                                   capture_output=True).returncode
        rc_after = subprocess.run([sys.executable, "-I", __file__, "--root", str(d)], capture_output=True).returncode
        rc_clean = subprocess.run([sys.executable, "-I", __file__, "--root", str(pristine)],
                                  capture_output=True).returncode
        rc_broken = subprocess.run([sys.executable, "-I", __file__, "--root", str(Path(tmp) / "case0")],
                                   capture_output=True).returncode
        log = load_contract(d / CONTRACT).get("hash_log", [])
        for name, ok in [("exit 2 for --update-hash without --reason", rc_noreason == 2),
                         ("--update-hash then the check passes", rc_update == 0 and rc_after == 0),
                         ("--update-hash records the reason", bool(log) and log[-1]["reason"] == "self-test"),
                         ("exit 0 on the unmodified copy", rc_clean == 0),
                         ("exit 1 on a broken copy", rc_broken == 1)]:
            if ok:
                passed += 1
                print(f"self-test: {name}: ok")
            else:
                failures.append(f"{name}: exit codes noreason={rc_noreason} update={rc_update} after={rc_after} "
                                f"clean={rc_clean} broken={rc_broken}")

        # This reader of the MUTATIONS array agrees with bash's own reading.
        theirs = bash_mutations(pristine / ms["file"])
        if theirs is None:
            print("self-test: bash cross-check of the MUTATIONS reader: SKIPPED (no bash)")
        else:
            ours = [{k: e[k] for k in ("id", "file", "from", "to", "suite")} for e in entries]
            if ours == theirs:
                passed += 1
                print(f"self-test: MUTATIONS reader agrees with bash on {len(ours)} entries")
            else:
                diff = next(((a_, b_) for a_, b_ in zip(ours, theirs) if a_ != b_), (len(ours), len(theirs)))
                failures.append(f"MUTATIONS reader differs from bash: {diff}")

    for f in failures:
        print(f"SELF-TEST FAIL {f}")
    print(f"dev-ui contract self-test: {passed} passed, {len(failures)} failed ({len(files)} covered files copied)")
    return 1 if failures else 0


def contract_label(contract, platform, key, lang):
    return next(e[lang] for e in contract["labels"][platform]["entries"] if e["key"] == key)


# ---------------------------------------------------------------------------------------------------------------------


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent), help="repository root")
    ap.add_argument("--contract", help=f"contract file (default ROOT/{CONTRACT})")
    ap.add_argument("--self-test", action="store_true", help="prove that every check class bites, on a copy")
    ap.add_argument("--update-hash", metavar="FILE", help="record the new sha256 of a protected file")
    ap.add_argument("--reason", metavar="TEXT", help="why --update-hash (required with it)")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    root = Path(args.root).resolve()
    contract_path = Path(args.contract) if args.contract else root / CONTRACT
    try:
        if args.self_test and args.update_hash:
            raise UsageError("--self-test and --update-hash do not go together")
        if args.reason is not None and not args.update_hash:
            raise UsageError("--reason goes with --update-hash")
        if args.self_test:
            return self_test(root, contract_path)
        if args.update_hash:
            update_hash(root, contract_path, args.update_hash, args.reason)
            return run_check(root, contract_path)
        return run_check(root, contract_path)
    except UsageError as e:
        print(f"usage error: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
