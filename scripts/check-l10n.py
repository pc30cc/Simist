#!/usr/bin/env python3
"""Localisation check for the D17 product screens' string tables (owner decision D21; docs/l10n/STYLE.md section 9,
docs/product/COPY-RULES.md section 10, docs/l10n/REVIEW.md).

Android (step U5): apps/android/app/src/main/res/<folder>/strings_shell.xml in seven languages (en source; ar, zh-Hans,
id, fa, tr, ur drafts). The development strings (values/strings.xml, values-fa/strings.xml) are not checked here:
they stay byte-identical (scripts/check-dev-ui-contract.py). Check classes, each failure printed as
`FAIL [class] file: message`:

  files         exactly the seven folders have a strings_shell.xml; no shell_ key in any other resource file
  syntax        well-formed XML, nothing before the XML declaration, <resources> with only <string> and <plurals>,
                every name starting with shell_, no duplicate names or quantities, no markup inside a value
  keys          every language has every translatable English key and no other; translatable="false" only in English
  placeholders  only positional %n$s / %n$d (and %%); the same placeholders as the English string in every language
                and every plural quantity; English numbers them 1..n
  plurals       exactly the CLDR plural categories of each language (ar six, en/fa/tr/ur one+other, zh-Hans/id other)
  empty         no empty value
  escape        Android escaping: no unescaped ' or ", no unknown backslash escape, no value starting with @ or ?
  header        the draft header `DRAFT <date>, machine-drafted for D17, NEEDS NATIVE REVIEW (<lang>)` in the first
                comment right after the XML declaration exactly when docs/l10n/REVIEW.md says the language is a draft
                (DRAFT_NEEDS_NATIVE_REVIEW or IN_REVIEW), with the ledger's date; none in English or a REVIEWED file
  ledger        the Android table of docs/l10n/REVIEW.md: one row per language, the right folder, a known status that
                matches whether the file exists, a reviewer and a date for REVIEWED
  letters       Arabic-script letter variants: Arabic ي ك ه (no ی ک ہ ھ ے), Persian ی ک ه (no ي ك ى ہ ھ ے),
                Urdu ی ک ہ ھ ے (no ي ك ى ه)
  english       no English left in a translation: in ar, fa, ur and zh-Hans no Latin word outside the allowlist
                (SIM, USSD, iPhone, Android, Bluetooth, QR and the app name SIM Companion); in id and tr no value equal
                to the English one unless it holds only allowlisted words
  denylist      the English source avoids what COPY-RULES rules out: full calling, HD, unlimited, encrypted/secure,
                "connected" (the status says Linked), the phrases BACKLOG quotes from the reference app's screens,
                "Step n of m", internal terms (LK1, LT1, GATT, L2CAP, PSK, Noise, gateway, catalogue), other product
                names, "companion" outside the app name, and test wording for call audio (it is "Not yet", not "In
                testing": G2-MEDIA is open)
  direction     the paragraph direction Android picks from the text (the first strong character; Compose's default
                text direction in an RTL layout and TextView's FIRSTSTRONG_RTL; STYLE.md sections 1 and 3): with
                placeholders filled in, every ar, fa and ur value starts right to left (its first strong character is
                R or AL, e.g. U+200F RIGHT-TO-LEFT MARK, and no isolate or embedding comes before it), and every en,
                zh-Hans, id and tr value starts left to right; in ar, fa and ur a %n$s sits alone in an isolate
                (U+2066 or U+2068 before it, U+2069 after it), a Latin word followed by a number is inside an isolate
                ("SIM 2" stays one left-to-right label), and every isolate is closed

The checks catch obvious mistakes only; a person still reviews the English copy and a native speaker each language.

Usage (python3 -I, no third-party modules):
  scripts/check-l10n.py [--root DIR] [--android]
  scripts/check-l10n.py [--root DIR] [--android] --self-test
Without a platform option every platform this script checks is checked (Android; the iOS tables are U4's).
--self-test breaks one item of each class on a copy of the tables and the ledger and requires the check to fail with
that class (and to pass on the unbroken copy).
Exit codes: 0 the tables pass (or the self-test passed); 1 a check failed or the self-test found a class that does not
bite; 2 usage error or an unreadable ledger.
"""

import argparse
import re
import shutil
import sys
import tempfile
import unicodedata
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path

RES = "apps/android/app/src/main/res"
REVIEW = "docs/l10n/REVIEW.md"
FILE = "strings_shell.xml"
PREFIX = "shell_"

# Language → values folder (Android reads `id` from values-in and zh-CN / zh-SG from b+zh+Hans).
ANDROID = {
    "en": "values",
    "ar": "values-ar",
    "zh-Hans": "values-b+zh+Hans",
    "id": "values-in",
    "fa": "values-fa",
    "tr": "values-tr",
    "ur": "values-ur",
}
# CLDR cardinal plural categories (integers and decimals as CLDR lists them; Android picks with ICU).
PLURALS = {
    "en": {"one", "other"},
    "ar": {"zero", "one", "two", "few", "many", "other"},
    "zh-Hans": {"other"},
    "id": {"other"},
    "fa": {"one", "other"},
    "tr": {"one", "other"},
    "ur": {"one", "other"},
}
STATUSES = {"NOT_WRITTEN", "SOURCE", "DRAFT_NEEDS_NATIVE_REVIEW", "IN_REVIEW", "REVIEWED"}
DRAFT_STATUSES = {"DRAFT_NEEDS_NATIVE_REVIEW", "IN_REVIEW"}
HEADER = re.compile(r"DRAFT (\d{4}-\d{2}-\d{2}), machine-drafted for D17, NEEDS NATIVE REVIEW \(([^)]*)\)")

# Arabic-script letters each language must not use (STYLE.md sections 3, 6 and 8).
FORBIDDEN_LETTERS = {
    "ar": {"\u06CC": "Persian/Urdu yeh ی", "\u06A9": "keheh ک", "\u06C1": "heh goal ہ", "\u06BE": "heh doachashmee ھ",
           "\u06D2": "yeh barree ے"},
    "fa": {"\u064A": "Arabic yeh ي", "\u0643": "Arabic kaf ك", "\u0649": "alef maksura ى", "\u06C1": "heh goal ہ",
           "\u06BE": "heh doachashmee ھ", "\u06D2": "yeh barree ے"},
    "ur": {"\u064A": "Arabic yeh ي", "\u0643": "Arabic kaf ك", "\u0649": "alef maksura ى", "\u0647": "Arabic heh ه"},
}
NON_LATIN = {"ar", "fa", "ur", "zh-Hans"}
RTL = {"ar", "fa", "ur"}
# Bidi classes that decide a paragraph's direction (strong) or hide what follows from that decision (embeddings,
# isolates): the first of them must be strong and of the language's direction.
DIRECTION_DECIDERS = {"L", "R", "AL", "LRE", "LRO", "RLE", "RLO", "LRI", "RLI", "FSI"}
ISOLATE_OPEN = "\u2066\u2067\u2068"   # LRI, RLI, FSI
PDI = "\u2069"
APP_NAME = "SIM Companion"
ALLOWED_WORDS = {"SIM", "USSD", "iPhone", "Android", "Bluetooth", "QR"}

# The English deny-list (COPY-RULES sections 3, 4, 9 and 10).
DENY = [
    (re.compile(r"full[- ]?calling", re.I), "full calling is not offered (G2-MEDIA)"),
    (re.compile(r"\bHD\b"), "HD"),
    (re.compile(r"\bunlimited\b", re.I), "unlimited"),
    (re.compile(r"encrypt", re.I), "'encrypted' is not used in status copy (owner question)"),
    (re.compile(r"\bsecur", re.I), "'secure' claims are not made"),
    (re.compile(r"\bconnected\b", re.I), "the status says 'Linked', not 'connected'"),
    (re.compile(r"trouble pairing", re.I), "a phrase quoted from the reference app"),
    (re.compile(r"share (the |a )?log", re.I), "a phrase quoted from the reference app (no log sharing exists)"),
    (re.compile(r"sample data", re.I), "a phrase quoted from the reference app ('Sample phone · made-up data')"),
    (re.compile(r"screen off during calls", re.I), "a phrase quoted from the reference app (not offered)"),
    (re.compile(r"\bstep \d+ of \d+", re.I), "a phrase quoted from the reference app ('Setup n of m')"),
    (re.compile(r"\b(LK1|LT1|NV1|EV1|GATT|L2CAP|PSK|Noise)\b"), "an internal protocol term"),
    (re.compile(r"\bgateway\b", re.I), "an internal term ('this phone', 'your Android phone')"),
    (re.compile(r"\bcatalogue\b", re.I), "an internal term"),
    (re.compile(r"\b(WhatsApp|Telegram|Google|Samsung|Xiaomi|Huawei|Apple|Phone Link|Unison|2tell)\b", re.I),
     "another product's name"),
]
PLACEHOLDER = re.compile(r"%(?:(\d+)\$([sd])|%)")
ESCAPES = set("'\"\\nt@?u")


class UsageError(Exception):
    """Exit 2: bad arguments or an unreadable ledger."""


class Table:
    def __init__(self, lang, path):
        self.lang = lang
        self.path = path
        self.strings = {}       # name → raw value (XML entities decoded, Android escapes kept)
        self.plurals = {}       # name → {quantity: raw value}
        self.untranslatable = set()
        self.first_comment = None
        self.ok = False


def rel(root, p):
    try:
        return str(Path(p).relative_to(root))
    except ValueError:
        return str(p)


def parse_ledger(root):
    path = root / REVIEW
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        raise UsageError(f"cannot read {REVIEW}: {e}")
    rows = []
    section = None
    for line in text.splitlines():
        if line.startswith("## "):
            section = line
            continue
        if section and section.startswith("## Android") and line.startswith("| Android |"):
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) < 7:
                raise UsageError(f"{REVIEW}: Android row with {len(cells)} cells: {line}")
            rows.append(dict(lang=cells[1], folder=cells[2], status=cells[3], reviewer=cells[4], date=cells[5]))
    if not rows:
        raise UsageError(f"{REVIEW}: no Android table rows")
    return rows


def check_ledger(root, rows, fail):
    seen = Counter(r["lang"] for r in rows)
    ledger = {}
    for lang, n in seen.items():
        if lang not in ANDROID:
            fail("ledger", REVIEW, f"row for unknown language {lang!r}")
        elif n > 1:
            fail("ledger", REVIEW, f"{n} rows for {lang}")
    for r in rows:
        lang = r["lang"]
        if lang not in ANDROID:
            continue
        ledger[lang] = r
        if r["folder"] != ANDROID[lang]:
            fail("ledger", REVIEW, f"{lang}: folder {r['folder']!r}, expected {ANDROID[lang]!r}")
        if r["status"] not in STATUSES:
            fail("ledger", REVIEW, f"{lang}: unknown status {r['status']!r}")
            continue
        exists = (root / RES / ANDROID[lang] / FILE).is_file()
        if r["status"] == "NOT_WRITTEN" and exists:
            fail("ledger", REVIEW, f"{lang}: NOT_WRITTEN but {ANDROID[lang]}/{FILE} exists")
        if r["status"] != "NOT_WRITTEN" and not exists:
            fail("ledger", REVIEW, f"{lang}: {r['status']} but {ANDROID[lang]}/{FILE} is missing")
        if lang == "en" and r["status"] not in {"SOURCE", "NOT_WRITTEN"}:
            fail("ledger", REVIEW, f"en is the source, not {r['status']}")
        if lang != "en" and r["status"] == "SOURCE":
            fail("ledger", REVIEW, f"{lang} is a translation, not SOURCE")
        if r["status"] == "REVIEWED":
            if r["reviewer"] in {"", "—", "-"}:
                fail("ledger", REVIEW, f"{lang}: REVIEWED without a reviewer")
            if not re.match(r"\d{4}-\d{2}-\d{2}", r["date"]):
                fail("ledger", REVIEW, f"{lang}: REVIEWED without a date")
    for lang in ANDROID:
        if lang not in seen:
            fail("ledger", REVIEW, f"no row for {lang}")
    return ledger


def check_files(root, fail):
    res = root / RES
    found = {p.parent.name for p in res.glob(f"values*/{FILE}")}
    for folder in sorted(found - set(ANDROID.values())):
        fail("files", f"{RES}/{folder}/{FILE}", "a strings_shell.xml outside the seven language folders")
    for lang, folder in ANDROID.items():
        if folder not in found:
            fail("files", f"{RES}/{folder}/{FILE}", f"missing ({lang})")
    for p in sorted(res.glob("values*/*.xml")):
        if p.name == FILE:
            continue
        try:
            text = p.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        if re.search(r'name="' + PREFIX, text):
            fail("files", rel(root, p), f"a {PREFIX} key outside {FILE}")


def parse_table(root, lang, fail):
    path = root / RES / ANDROID[lang] / FILE
    t = Table(lang, path)
    name = rel(root, path)
    if not path.is_file():
        return t
    raw = path.read_bytes()
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as e:
        fail("syntax", name, f"not UTF-8: {e}")
        return t
    if not text.startswith("<?xml"):
        fail("syntax", name, "the XML declaration must come first (nothing before it, not even a comment or a BOM)")
    m = re.match(r"<\?xml[^>]*\?>\s*<!--(.*?)-->", text, re.S)
    t.first_comment = m.group(1) if m else None
    try:
        parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True))
        tree = ET.fromstring(text.encode("utf-8"), parser=parser)
    except ET.ParseError as e:
        fail("syntax", name, f"not well-formed: {e}")
        return t
    if tree.tag != "resources":
        fail("syntax", name, f"root <{tree.tag}>, expected <resources>")
        return t
    for e in tree:
        if e.tag is ET.Comment:
            continue
        key = e.get("name") or ""
        if e.tag not in ("string", "plurals"):
            fail("syntax", name, f"<{e.tag}> is not allowed here (only <string> and <plurals>)")
            continue
        if not key.startswith(PREFIX):
            fail("syntax", name, f"{key or '(no name)'}: every key starts with {PREFIX}")
        if key in t.strings or key in t.plurals:
            fail("syntax", name, f"{key}: duplicate")
            continue
        if e.tag == "string":
            if len([c for c in e if c.tag is not ET.Comment]):
                fail("syntax", name, f"{key}: markup inside a value")
            t.strings[key] = e.text or ""
            if e.get("translatable") == "false":
                t.untranslatable.add(key)
        else:
            items = {}
            for item in e:
                if item.tag is ET.Comment:
                    continue
                q = item.get("quantity") or ""
                if item.tag != "item" or not q:
                    fail("syntax", name, f"{key}: <{item.tag}> without a quantity")
                    continue
                if q in items:
                    fail("syntax", name, f"{key}: quantity {q} twice")
                if len([c for c in item if c.tag is not ET.Comment]):
                    fail("syntax", name, f"{key} {q}: markup inside a value")
                items[q] = item.text or ""
            t.plurals[key] = items
    t.ok = True
    return t


def values(t):
    """(label, raw value) for every string and plural item of a table."""
    for k, v in t.strings.items():
        yield k, v
    for k, items in t.plurals.items():
        for q, v in items.items():
            yield f"{k} [{q}]", v


def placeholders(value):
    return Counter(m.group(0) for m in PLACEHOLDER.finditer(value) if m.group(0) != "%%")


def check_value(root, t, label, value, fail):
    name = rel(root, t.path)
    if not value.strip():
        fail("empty", name, f"{label}: empty")
        return
    stripped = value.strip()
    if stripped[0] in "@?":
        fail("escape", name, f"{label}: starts with {stripped[0]!r} (Android reads a reference); escape it")
    i = 0
    while i < len(value):
        c = value[i]
        if c == "\\":
            n = value[i + 1] if i + 1 < len(value) else ""
            if n not in ESCAPES or not n:
                fail("escape", name, f"{label}: unknown escape \\{n}")
            elif n == "u" and not re.match(r"[0-9a-fA-F]{4}", value[i + 2:i + 6]):
                fail("escape", name, f"{label}: \\u needs four hex digits")
            i += 2
            continue
        if c == "'":
            fail("escape", name, f"{label}: unescaped apostrophe (write \\')")
        elif c == '"':
            fail("escape", name, f"{label}: unescaped double quote (write \\\")")
        i += 1
    if "%" in PLACEHOLDER.sub("", value):
        fail("placeholders", name, f"{label}: a % that is not a positional %n$s / %n$d (or %%)")


def sample(value):
    """The value as shown: %n$d as a number, %n$s as a version name (Latin), %% as %."""
    return PLACEHOLDER.sub(lambda m: "%" if m.group(0) == "%%" else ("2" if m.group(2) == "d" else "0.0.1-p00-dev"),
                           value)


def first_decider(text):
    """(bidi class, character) of the first character that decides or hides the paragraph direction, or None."""
    for ch in text:
        b = unicodedata.bidirectional(ch)
        if b in DIRECTION_DECIDERS:
            return b, ch
    return None


def check_direction(name, lang, label, value, fail):
    shown = sample(value)
    first = first_decider(shown)
    if lang in RTL:
        if first is None or first[0] not in ("R", "AL"):
            what = "nothing" if first is None else f"{first[1]!r} (U+{ord(first[1]):04X}, {first[0]})"
            fail("direction", name, f"{label}: starts left to right in a right-to-left language: the first strong "
                                    f"character is {what}; start with &#x200F; or a word in {lang}")
        depth = 0
        for ch in value:
            if ch in ISOLATE_OPEN:
                depth += 1
            elif ch == PDI:
                if depth == 0:
                    fail("direction", name, f"{label}: U+2069 without an isolate to close")
                else:
                    depth -= 1
        if depth:
            fail("direction", name, f"{label}: {depth} isolate(s) not closed with U+2069")
        for m in re.finditer(r"%\d+\$s", value):
            before = value[m.start() - 1] if m.start() else ""
            after = value[m.end()] if m.end() < len(value) else ""
            if before not in ("\u2066", "\u2068") or after != PDI:
                fail("direction", name, f"{label}: {m.group(0)} (Latin text) is not alone in an isolate: write "
                                        f"&#x2066;{m.group(0)}&#x2069;")
        # Outside the isolates, %n$d shown as a number; a %n$s is checked above.
        outside = PLACEHOLDER.sub(lambda m: "%" if m.group(0) == "%%" else ("2" if m.group(2) == "d" else " "),
                                  re.sub("[" + ISOLATE_OPEN + "][^" + PDI + "]*" + PDI, " ", value))
        m = re.search(r"[A-Za-z]+ *[0-9]", outside)
        if m:
            fail("direction", name, f"{label}: {m.group(0)!r}, a Latin word followed by a number, is not inside an "
                                    "isolate (it would show as number, then word)")
    elif first is not None and first[0] != "L":
        fail("direction", name, f"{label}: starts right to left in a left-to-right language (U+{ord(first[1]):04X}, "
                                f"{first[0]})")


def check_tables(root, tables, ledger, fail):
    en = tables["en"]
    if not en.ok:
        return
    en_keys = set(en.strings) - en.untranslatable
    # English: placeholders numbered 1..n, the deny-list.
    for label, value in values(en):
        idx = sorted({int(m.group(1)) for m in PLACEHOLDER.finditer(value) if m.group(1)})
        if idx and idx != list(range(1, len(idx) + 1)):
            fail("placeholders", rel(root, en.path), f"{label}: placeholders {idx} are not numbered 1..{len(idx)}")
        scan = value.replace(APP_NAME, "")
        if re.search(r"companion", scan, re.I):
            fail("denylist", rel(root, en.path), f"{label}: 'companion' outside the app name {APP_NAME!r}")
        for pattern, why in DENY:
            m = pattern.search(value)
            if m:
                fail("denylist", rel(root, en.path), f"{label}: {m.group(0)!r}: {why}")
        if label.startswith("shell_call_audio"):
            m = re.search(r"\btest\w*", value, re.I)
            if m:
                fail("denylist", rel(root, en.path), f"{label}: {m.group(0)!r}: call audio is 'Not yet' (G2-MEDIA open, "
                                                     "COPY-RULES section 3), not in testing")
    for lang, t in tables.items():
        name = rel(root, t.path)
        if not t.ok:
            continue
        for label, value in values(t):
            check_value(root, t, label, value, fail)
        # keys
        if lang != "en":
            for k in sorted(en_keys - set(t.strings)):
                fail("keys", name, f"{k}: missing (in English)")
            for k in sorted(set(t.strings) - en_keys):
                fail("keys", name, f"{k}: not a translatable English key")
            for k in sorted(t.untranslatable):
                fail("keys", name, f"{k}: translatable=\"false\" belongs only in the English file")
            for k in sorted(set(en.plurals) - set(t.plurals)):
                fail("keys", name, f"{k}: plurals missing (in English)")
            for k in sorted(set(t.plurals) - set(en.plurals)):
                fail("keys", name, f"{k}: plurals not in English")
            for k in sorted(set(t.strings) & en_keys):
                if placeholders(t.strings[k]) != placeholders(en.strings[k]):
                    fail("placeholders", name, f"{k}: {sorted(placeholders(t.strings[k]).elements())} "
                                               f"≠ English {sorted(placeholders(en.strings[k]).elements())}")
        # plurals: categories, placeholders per quantity
        for k, items in t.plurals.items():
            want = PLURALS[lang]
            if set(items) != want:
                fail("plurals", name, f"{k}: quantities {sorted(items)}, {lang} needs exactly {sorted(want)}")
            ref = en.plurals.get(k, {}).get("other")
            if ref is not None:
                for q, v in items.items():
                    if placeholders(v) != placeholders(ref):
                        fail("placeholders", name, f"{k} [{q}]: {sorted(placeholders(v).elements())} "
                                                   f"≠ English {sorted(placeholders(ref).elements())}")
        # header
        row = ledger.get(lang)
        status = row["status"] if row else None
        header = HEADER.search(t.first_comment or "")
        anywhere = HEADER.search(t.path.read_text(encoding="utf-8"))
        if lang == "en" or status in {"SOURCE", "REVIEWED"}:
            if anywhere:
                fail("header", name, f"a draft header, but {REVIEW} says {status or 'source'}")
        elif status in DRAFT_STATUSES:
            if not header:
                fail("header", name, "no draft header `DRAFT <date>, machine-drafted for D17, NEEDS NATIVE REVIEW "
                                     f"({lang})` in the first comment right after the XML declaration "
                                     f"({REVIEW} says {status})")
            else:
                if header.group(2) != lang:
                    fail("header", name, f"draft header names {header.group(2)!r}, expected {lang!r}")
                d = re.match(r"\d{4}-\d{2}-\d{2}", row["date"])
                if not d or d.group(0) != header.group(1):
                    fail("header", name, f"draft header date {header.group(1)} ≠ {REVIEW} date {row['date']!r}")
        # letters
        forbidden = FORBIDDEN_LETTERS.get(lang, {})
        for label, value in values(t):
            for ch, what in forbidden.items():
                if ch in value:
                    fail("letters", name, f"{label}: {what} (U+{ord(ch):04X}) is not {lang} spelling")
        # direction
        for label, value in values(t):
            check_direction(name, lang, label, value, fail)
        # english left
        if lang != "en":
            for label, value in values(t):
                rest = PLACEHOLDER.sub(" ", value.replace(APP_NAME, " "))
                words = re.findall(r"[A-Za-z][A-Za-z0-9]*", rest)
                if lang in NON_LATIN:
                    for w in words:
                        if w not in ALLOWED_WORDS:
                            fail("english", name, f"{label}: English word {w!r} left in a translation")
                else:
                    key = label.split(" ")[0]
                    src = en.strings.get(key) if " [" not in label else \
                        en.plurals.get(key, {}).get(label.split("[")[1].rstrip("]"))
                    if src is not None and value == src and any(w not in ALLOWED_WORDS for w in words):
                        fail("english", name, f"{label}: same as the English source")


def run_android(root):
    failures = []

    def fail(cls, where, msg):
        failures.append((cls, where, msg))

    rows = parse_ledger(root)
    ledger = check_ledger(root, rows, fail)
    check_files(root, fail)
    tables = {lang: parse_table(root, lang, fail) for lang in ANDROID}
    check_tables(root, tables, ledger, fail)
    stats = (len(tables["en"].strings), len(tables["en"].plurals))
    return failures, stats


def report(failures, stats, quiet=False):
    if quiet:
        return
    for cls, where, msg in failures:
        print(f"FAIL [{cls}] {where}: {msg}")
    if failures:
        print(f"check-l10n: android: {len(failures)} failure(s)")
    else:
        print(f"check-l10n: android: OK ({len(ANDROID)} languages, {stats[0]} strings and {stats[1]} plurals "
              f"in the English source)")


# ---- self-test ----

def _edit(path, pattern, repl, count=1):
    text = path.read_text(encoding="utf-8")
    new, n = re.subn(pattern, repl, text, count=count, flags=re.M)
    if n == 0:
        raise AssertionError(f"self-test edit found nothing: {path}: {pattern}")
    path.write_text(new, encoding="utf-8")


def _breakers(res, review):
    """(class, description, edit) for each check class; each edit breaks exactly one item on the copy."""
    def p(lang):
        return res / ANDROID[lang] / FILE

    def extra_folder():
        (res / "values-de").mkdir()
        shutil.copy(p("tr"), res / "values-de" / FILE)

    def foreign_key():
        (res / "values" / "strings_extra.xml").write_text(
            '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n    <string name="shell_extra">Extra</string>\n'
            '</resources>\n', encoding="utf-8")

    return [
        ("files", "a values-de/strings_shell.xml", extra_folder),
        ("files", "a shell_ key in another file", foreign_key),
        ("syntax", "a duplicate key in ar", lambda: _edit(p("ar"), r"^(\s*<string name=\"shell_next\">.*\n)", r"\1\1")),
        ("keys", "one string deleted from ur", lambda: _edit(p("ur"), r"^\s*<string name=\"shell_sim_roaming\">.*\n", "")),
        ("placeholders", "%2$d → %3$d in tr", lambda: _edit(p("tr"), r"%2\$d", "%3$d")),
        ("placeholders", "a bare %d in id", lambda: _edit(p("id"), r"%1\$d", "%d")),
        ("plurals", "ar loses its few quantity", lambda: _edit(p("ar"), r"^\s*<item quantity=\"few\">.*\n", "")),
        ("empty", "an empty tr value",
         lambda: _edit(p("tr"), r"(<string name=\"shell_back\">)[^<]*(</string>)", r"\1\2")),
        ("escape", "an unescaped apostrophe in tr", lambda: _edit(p("tr"), r"\\'", "'")),
        ("header", "the fa draft header removed", lambda: _edit(p("fa"), r"DRAFT \d{4}-\d{2}-\d{2}, machine-drafted "
                                                                    r"for D17, NEEDS NATIVE REVIEW \(fa\)", "Draft (fa)")),
        ("header", "a draft header in English",
         lambda: _edit(p("en"), r"<!--", "<!-- DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (en)")),
        ("ledger", "the tr row removed", lambda: _edit(review, r"^\| Android \| tr \|.*\n", "")),
        ("ledger", "zh-Hans with the wrong folder",
         lambda: _edit(review, r"^(\| Android \| zh-Hans \| )values-b\+zh\+Hans", r"\1values-zh-rCN")),
        ("letters", "an Arabic yeh in fa",
         lambda: _edit(p("fa"), r"(<string name=\"[^\"]+\">[^<]*?)\u06CC", "\\1\u064A")),
        ("letters", "an Arabic heh in ur",
         lambda: _edit(p("ur"), r"(<string name=\"[^\"]+\">[^<]*?)\u06C1", "\\1\u0647")),
        ("english", "English left in zh-Hans",
         lambda: _edit(p("zh-Hans"), r"(<string name=\"shell_next\">)[^<]*", r"\1Next")),
        ("english", "an untranslated id value",
         lambda: _edit(p("id"), r"(<string name=\"shell_back\">)[^<]*", r"\1Back")),
        ("denylist", "'Connected' in English",
         lambda: _edit(p("en"), r"(<string name=\"shell_status_linked_title\">)[^<]*", r"\1Connected to your iPhone")),
        ("denylist", "'encrypted' in English",
         lambda: _edit(p("en"), r"(<string name=\"shell_status_linked_detail\">)[^<]*", r"\1Encrypted link")),
        ("denylist", "call audio said to be in testing",
         lambda: _edit(p("en"), r"(<string name=\"shell_call_audio_why\">)[^<]*",
                       r"\1Moving call audio between the phones is still being tested.")),
        ("direction", "the right-to-left mark removed from a fa value that starts with iPhone",
         lambda: _edit(p("fa"), r"(<string name=\"shell_access_messages_body\">)&#x200F;", r"\1")),
        ("direction", "the version name not isolated in ur",
         lambda: _edit(p("ur"), r"&#x2066;(%1\$s)&#x2069;", r"\1")),
        ("direction", "\"SIM n\" not isolated in ar",
         lambda: _edit(p("ar"), r"(<string name=\"shell_sim_slot\">&#x200F;)&#x2066;(SIM %1\$d)&#x2069;", r"\1\2")),
        ("direction", "an isolate left open in fa",
         lambda: _edit(p("fa"), r"(%1\$s)&#x2069;", r"\1")),
        ("direction", "a right-to-left mark in tr",
         lambda: _edit(p("tr"), r"(<string name=\"shell_next\">)", r"\1&#x200F;")),
    ]


def _copy(root, dest):
    for folder in ANDROID.values():
        src = root / RES / folder / FILE
        if src.is_file():
            (dest / RES / folder).mkdir(parents=True, exist_ok=True)
            shutil.copy(src, dest / RES / folder / FILE)
    (dest / REVIEW).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(root / REVIEW, dest / REVIEW)


def self_test(root):
    with tempfile.TemporaryDirectory(prefix="check-l10n-") as tmp:
        base = Path(tmp) / "base"
        _copy(root, base)
        failures, _ = run_android(base)
        if failures:
            print("self-test: the unbroken copy does not pass:")
            report(failures, (0, 0))
            return 1
        n = 0
        bad = 0
        for i, (cls, what, _) in enumerate(_breakers(base / RES, base / REVIEW)):
            work = Path(tmp) / f"case{i}"
            _copy(root, work)
            edit = _breakers(work / RES, work / REVIEW)[i][2]
            edit()
            failures, _ = run_android(work)
            classes = {f[0] for f in failures}
            n += 1
            if cls in classes:
                print(f"self-test: [{cls}] bites ({what}): {len(failures)} failure(s)")
            else:
                bad += 1
                print(f"self-test: FAIL [{cls}] does not bite ({what}); got {sorted(classes) or 'no failure'}")
            shutil.rmtree(work)
        if bad:
            print(f"self-test: {bad} of {n} breakers not caught")
            return 1
        print(f"self-test: OK (all {n} breakers caught, {len({b[0] for b in _breakers(base / RES, base / REVIEW)})} "
              f"classes)")
        return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent), help="repository root")
    ap.add_argument("--android", action="store_true", help="check the Android strings_shell.xml tables")
    ap.add_argument("--self-test", action="store_true", help="prove that every check class bites, on a copy")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    root = Path(args.root).resolve()
    if not (root / RES).is_dir():
        print(f"check-l10n: {root} has no {RES}", file=sys.stderr)
        return 2
    try:
        if args.self_test:
            return self_test(root)
        failures, stats = run_android(root)
    except UsageError as e:
        print(f"check-l10n: {e}", file=sys.stderr)
        return 2
    report(failures, stats)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
