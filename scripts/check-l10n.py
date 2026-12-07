#!/usr/bin/env python3
"""Localisation check for the D17 product screens' string tables (owner decision D21; docs/l10n/STYLE.md section 9,
docs/product/COPY-RULES.md section 10, docs/l10n/REVIEW.md).

Android (step U5): apps/android/app/src/main/res/<folder>/strings_shell.xml in the four languages of owner decision D34
(en source; ar, fa and tr translations; D34 removed D28's zh-Hans, id and ur). The development strings
(values/strings.xml, values-fa/strings.xml) are not checked here: they stay byte-identical
(scripts/check-dev-ui-contract.py). Check classes, each failure printed as `FAIL [class] file: message`:

  files         exactly the four folders have a strings_shell.xml; no shell_ key in any other resource file
  syntax        well-formed XML, nothing before the XML declaration, <resources> with only <string> and <plurals>,
                every name starting with shell_, no duplicate names or quantities, no markup inside a value
  keys          every language has every translatable English key and no other; translatable="false" only in English
  placeholders  only positional %n$s / %n$d (and %%); the same placeholders as the English string in every language
                and every plural quantity; English numbers them 1..n
  plurals       exactly the CLDR plural categories of each language (ar six, en/fa/tr one+other)
  empty         no empty value
  escape        Android escaping: no unescaped ' or ", no unknown backslash escape, no value starting with @ or ?
  header        the draft header `DRAFT <date>, machine-drafted for D17, NEEDS NATIVE REVIEW (<lang>)` in the first
                comment right after the XML declaration exactly when docs/l10n/REVIEW.md says the language is a draft
                (DRAFT_NEEDS_NATIVE_REVIEW, IN_REVIEW, or ACCEPTED_BY_OWNER: accepted as is, still the machine
                draft), with the ledger's (first) date; none in English or a REVIEWED file
  ledger        the Android table of docs/l10n/REVIEW.md: one row per language, the right folder, a known status that
                matches whether the file exists, a reviewer and a date for REVIEWED and ACCEPTED_BY_OWNER
  letters       Arabic-script letter variants: Arabic ي ك ه (no ی ک ہ ھ ے), Persian ی ک ه (no ي ك ى ہ ھ ے)
  english       no English left in a translation: in ar and fa no Latin word outside the allowlist (SIM, USSD,
                iPhone, Android, Bluetooth, QR and the app name 2Tell, owner decision D36); in tr no value equal to the
                English one unless it holds only allowlisted words
  denylist      the English source avoids what COPY-RULES rules out: full calling, HD, unlimited, encrypted/secure,
                "connected" (the status says Linked), the phrases BACKLOG quotes from the reference app's screens,
                "Step n of m", internal terms (LK1, LT1, GATT, L2CAP, PSK, Noise, gateway, catalogue), other product
                names (the app's own name counts only as written, 2Tell; another spelling of it, or 2tell-old, is
                caught), "companion" outside the app name, and test wording for call audio (it is "Not yet", not "In
                testing": G2-MEDIA is open); in translation, a 'step' word in the setup chip (ar, fa, tr) and a call
                answered or talked "on" the iPhone (tr: iPhone'da / iPhone'unuzda with yanıtla, cevapla, konuş, görüş)
  direction     the paragraph direction Android picks from the text (the first strong character; Compose's default
                text direction in an RTL layout and TextView's FIRSTSTRONG_RTL; STYLE.md sections 1 and 3): with
                placeholders filled in, every ar and fa value starts right to left (its first strong character is
                R or AL, e.g. U+200F RIGHT-TO-LEFT MARK, and no isolate or embedding comes before it), and every en
                and tr value starts left to right; in ar and fa a %n$s sits alone in an isolate
                (U+2066 or U+2068 before it, U+2069 after it), a Latin word followed by a number is inside an isolate
                ("SIM 2" stays one left-to-right label), and every isolate is closed

iOS (step U4): apps/ios/App/SimCompanion/<lproj>/Shell.strings, Shell.stringsdict and InfoPlist.strings in the same
four languages (lproj en, ar, fa, tr), against the key registry ShellKey
(apps/ios/Sources/SimCompanionShell/ShellKey.swift), the iOS table of docs/l10n/REVIEW.md and apps/ios/project.yml.
The development tables (Localizable.strings) are not checked here: en and fa stay byte-identical
(scripts/check-dev-ui-contract.py) and the two generated English copies (ar, tr) are checked by `scripts/l10n.py
sync-dev --check`. The same classes, read for iOS:

  files         exactly the four lproj folders in the app, each with Shell.strings, Shell.stringsdict,
                InfoPlist.strings and a development Localizable.strings; no Shell table anywhere else in the app
  syntax        .strings files: UTF-8 without a byte order mark, comments and `"key" = "value";` entries only,
                a backslash only before \\, ", ', n, t, r or U and four hex digits, no duplicate key;
                Shell.stringsdict: nothing before the XML declaration, a plist whose every entry has
                NSStringLocalizedFormatKey and plural-rule variables
  keys          English holds every ShellKey and nothing else, each in exactly one of Shell.strings (text) and
                Shell.stringsdict (counts); every language has the same keys in the same file; app.name is "2Tell" in
                every language (never translated; owner decision D36)
  placeholders  only positional %n$@ / %n$lld (and %%); the same placeholders as English in every language and
                every plural form; English numbers them 1..n; a plural entry's format key is positional (%1$#@name@)
                and its value type matches English
  plurals       exactly the CLDR plural categories of each language in every Shell.stringsdict entry
  empty         no empty value
  header        the draft header in the first comment of each of the three files (a .strings file starts with it; a
                stringsdict carries it right after the XML declaration) exactly when the iOS ledger row is a draft,
                with the ledger's (first) date (also for ACCEPTED_BY_OWNER); none in English or a REVIEWED language
  ledger        the iOS table of docs/l10n/REVIEW.md, as for Android (lproj instead of folder)
  letters       as for Android
  english       as for Android (app.name excepted)
  denylist      as for Android, over English values with and without their numbers filled in (so "Step %1$lld of
                %2$lld" is caught), plus speaking or calling "on this iPhone"
  direction     as for Android, except that a %n$@ argument is isolated by the code that fills it
                (PhoneFormat.lri/pdi, as DemoDataset does), not in the table; app.name excepted
  infoplist     every InfoPlist.strings has exactly NSBluetoothAlwaysUsageDescription and NSCameraUsageDescription;
                English equals apps/ios/project.yml; never CFBundleDisplayName or NSMicrophoneUsageDescription
                (COPY-RULES sections 1, 2 and 5)

The checks catch obvious mistakes only; a person still reviews the English copy and a native speaker each language.

Usage (python3 -I, no third-party modules):
  scripts/check-l10n.py [--root DIR] [--android] [--ios]
  scripts/check-l10n.py [--root DIR] [--android] [--ios] --self-test
Without a platform option every platform whose tables are written is checked: a platform is skipped only while every
row of its table in docs/l10n/REVIEW.md says NOT_WRITTEN and none of its table files exists.
--self-test breaks one item of each class on a copy of the tables and the ledger and requires the check to fail with
that class (and to pass on the unbroken copy).
Exit codes: 0 the tables pass (or the self-test passed); 1 a check failed or the self-test found a class that does not
bite; 2 usage error or an unreadable ledger.
"""

import argparse
import plistlib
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

# Language → values folder: the four languages of owner decision D34 (D28's zh-Hans, id and ur were removed).
ANDROID = {
    "en": "values",
    "ar": "values-ar",
    "fa": "values-fa",
    "tr": "values-tr",
}
# CLDR cardinal plural categories (integers and decimals as CLDR lists them; Android picks with ICU).
PLURALS = {
    "en": {"one", "other"},
    "ar": {"zero", "one", "two", "few", "many", "other"},
    "fa": {"one", "other"},
    "tr": {"one", "other"},
}
STATUSES = {"NOT_WRITTEN", "SOURCE", "DRAFT_NEEDS_NATIVE_REVIEW", "IN_REVIEW", "ACCEPTED_BY_OWNER", "REVIEWED"}
# The statuses whose files keep the draft header. ACCEPTED_BY_OWNER (fa, owner decision D28): the owner accepted the
# machine draft as it is and checks it in use; the text is still the draft, so the header stays until REVIEWED.
DRAFT_STATUSES = {"DRAFT_NEEDS_NATIVE_REVIEW", "IN_REVIEW", "ACCEPTED_BY_OWNER"}
# The statuses that name who accepted the text and when (reviewer and date cells).
SIGNED_STATUSES = {"ACCEPTED_BY_OWNER", "REVIEWED"}
HEADER = re.compile(r"DRAFT (\d{4}-\d{2}-\d{2}), machine-drafted for D17, NEEDS NATIVE REVIEW \(([^)]*)\)")

# Arabic-script letters each language must not use (STYLE.md sections 3 and 6; ہ ھ ے are Urdu letters, which neither
# Arabic nor Persian uses).
FORBIDDEN_LETTERS = {
    "ar": {"\u06CC": "Persian yeh ی", "\u06A9": "keheh ک", "\u06C1": "heh goal ہ", "\u06BE": "heh doachashmee ھ",
           "\u06D2": "yeh barree ے"},
    "fa": {"\u064A": "Arabic yeh ي", "\u0643": "Arabic kaf ك", "\u0649": "alef maksura ى", "\u06C1": "heh goal ہ",
           "\u06BE": "heh doachashmee ھ", "\u06D2": "yeh barree ے"},
}
NON_LATIN = {"ar", "fa"}
RTL = {"ar", "fa"}
# Bidi classes that decide a paragraph's direction (strong) or hide what follows from that decision (embeddings,
# isolates): the first of them must be strong and of the language's direction.
DIRECTION_DECIDERS = {"L", "R", "AL", "LRE", "LRO", "RLE", "RLO", "LRI", "RLI", "FSI"}
ISOLATE_OPEN = "\u2066\u2067\u2068"   # LRI, RLI, FSI
PDI = "\u2069"
# The product name shown in the apps (owner decision D36; it was "SIM Companion" before). Never translated.
APP_NAME = "2Tell"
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
    # The app's own name, APP_NAME exactly as written, is not another product: deny_scan() takes it out first (D36).
    # Any other spelling of 2tell (the owner's earlier project, D18) is still caught, and so is its "-old" form.
    (re.compile(r"\b(WhatsApp|Telegram|Google|Samsung|Xiaomi|Huawei|Apple|Phone Link|Unison|2tell)\b", re.I),
     "another product's name"),
    (re.compile(r"\b2tell[- ]?old\b", re.I), "the owner's earlier project (D18), not the app's name"),
]


def deny_scan(text):
    """The text the English deny-list reads: the app's own name (APP_NAME, exact spelling) taken out (D36)."""
    return re.sub(re.escape(APP_NAME) + r"(?![- ]?old\b)", " ", text)
# The deny-list in translation (review round 3, R3-COPY-1 / L10N-R3-1 / L10N-R3-2): the English list cannot see a
# phrase translated directly. COPY-RULES section 9 maps the reference app's "Step 1 of 2" to "Setup 1 of 2", with no
# 'step' word in any language, so the setup chip (Android shell_setup_step, iPhone setup.chip) carries none of these.
SETUP_CHIP_KEYS = {"shell_setup_step", "setup.chip"}
STEP_WORDS = {
    "ar": re.compile(r"خطو"),                          # خطوة، خطوات
    "fa": re.compile(r"مرحله|گام"),
    "tr": re.compile(r"ad[ıi]m", re.I),
}
# COPY-RULES section 2 in translation: answering or talking "on" the iPhone suggests call audio there (G2-MEDIA open);
# the English source says "from your iPhone". In Turkish the locative iPhone'da / iPhone'unuzda ("on (your) iPhone"),
# or "iPhone üzerinde", with answering or talking in the same sentence reads as taking the call on the iPhone; the
# ablative iPhone'unuzdan ("from your iPhone") does not. Android keeps the apostrophe escaped (\'), iOS decoded.
# (Until owner decision D34 it read Simplified Chinese 在 iPhone 上接听; zh-Hans is no longer an app language.)
TRANSLATED_DENY = {
    "tr": [(re.compile(r"iPhone(?:\\?['’](?:u|un|unuz|nuz)?(?:da|de|ta|te)|\s+üzerinde)(?!\w)[^.!?…]*?"
                       r"(yanıtla|cevapla|konuş|görüş)", re.I),
            "says the call is taken on the iPhone (G2-MEDIA: say iPhone'unuzdan, 'from')")],
}


def check_translated_deny(lang, key, label, value, where, fail):
    """The deny-list entries that apply to a translation (lang ≠ en); `key` is the string's key without a form."""
    if key in SETUP_CHIP_KEYS and lang in STEP_WORDS:
        m = STEP_WORDS[lang].search(value)
        if m:
            fail("denylist", where, f"{label}: {m.group(0)!r}: the setup chip has no 'step' word in any language "
                                    "(COPY-RULES section 9: 'Setup n of m')")
    for pattern, why in TRANSLATED_DENY.get(lang, []):
        m = pattern.search(value)
        if m:
            fail("denylist", where, f"{label}: {m.group(0)!r}: {why}")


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
        if r["status"] in SIGNED_STATUSES:
            if r["reviewer"] in {"", "—", "-"}:
                fail("ledger", REVIEW, f"{lang}: {r['status']} without a reviewer")
            if not re.match(r"\d{4}-\d{2}-\d{2}", r["date"]):
                fail("ledger", REVIEW, f"{lang}: {r['status']} without a date")
    for lang in ANDROID:
        if lang not in seen:
            fail("ledger", REVIEW, f"no row for {lang}")
    return ledger


def check_files(root, fail):
    res = root / RES
    found = {p.parent.name for p in res.glob(f"values*/{FILE}")}
    for folder in sorted(found - set(ANDROID.values())):
        fail("files", f"{RES}/{folder}/{FILE}", f"a strings_shell.xml outside the {len(ANDROID)} language folders "
                                                 "(owner decision D34)")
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
            m = pattern.search(deny_scan(value))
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
            if lang != "en":
                check_translated_deny(lang, label.split(" [")[0], label, value, name, fail)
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
        ("keys", "one string deleted from ar", lambda: _edit(p("ar"), r"^\s*<string name=\"shell_sim_roaming\">.*\n", "")),
        ("placeholders", "%2$d → %3$d in tr", lambda: _edit(p("tr"), r"%2\$d", "%3$d")),
        ("placeholders", "a bare %d in ar", lambda: _edit(p("ar"), r"%1\$d", "%d")),
        ("plurals", "ar loses its few quantity", lambda: _edit(p("ar"), r"^\s*<item quantity=\"few\">.*\n", "")),
        ("empty", "an empty tr value",
         lambda: _edit(p("tr"), r"(<string name=\"shell_back\">)[^<]*(</string>)", r"\1\2")),
        ("escape", "an unescaped apostrophe in tr", lambda: _edit(p("tr"), r"\\'", "'")),
        ("header", "the fa draft header removed", lambda: _edit(p("fa"), r"DRAFT \d{4}-\d{2}-\d{2}, machine-drafted "
                                                                    r"for D17, NEEDS NATIVE REVIEW \(fa\)", "Draft (fa)")),
        ("header", "a draft header in English",
         lambda: _edit(p("en"), r"<!--", "<!-- DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (en)")),
        ("ledger", "the tr row removed", lambda: _edit(review, r"^\| Android \| tr \|.*\n", "")),
        ("ledger", "ar with the wrong folder",
         lambda: _edit(review, r"^(\| Android \| ar \| )values-ar", r"\1values-ar-rEG")),
        ("ledger", "fa accepted by the owner without a reviewer",
         lambda: _edit(review, r"^(\| Android \| fa \| values-fa \| ACCEPTED_BY_OWNER \| )[^|]*", r"\1— ")),
        ("letters", "an Arabic yeh in fa",
         lambda: _edit(p("fa"), r"(<string name=\"[^\"]+\">[^<]*?)\u06CC", "\\1\u064A")),
        ("letters", "an Urdu heh goal in ar",
         lambda: _edit(p("ar"), r"(<string name=\"[^\"]+\">[^<]*?)\u0647", "\\1\u06C1")),
        ("english", "English left in ar",
         lambda: _edit(p("ar"), r"(<string name=\"shell_next\">)[^<]*", r"\1Next")),
        ("english", "an untranslated tr value",
         lambda: _edit(p("tr"), r"(<string name=\"shell_back\">)[^<]*", r"\1Back")),
        ("denylist", "'Connected' in English",
         lambda: _edit(p("en"), r"(<string name=\"shell_status_linked_title\">)[^<]*", r"\1Connected to your iPhone")),
        ("denylist", "'encrypted' in English",
         lambda: _edit(p("en"), r"(<string name=\"shell_status_linked_detail\">)[^<]*", r"\1Encrypted link")),
        ("denylist", "call audio said to be in testing",
         lambda: _edit(p("en"), r"(<string name=\"shell_call_audio_why\">)[^<]*",
                       r"\1Moving call audio between the phones is still being tested.")),
        ("denylist", "the app's name in another spelling",
         lambda: _edit(p("en"), r"(<string name=\"shell_pair_body\">On your iPhone, open )2Tell", r"\g<1>2tell")),
        ("denylist", "a 'step' word in the ar setup chip",
         lambda: _edit(p("ar"), r"(<string name=\"shell_setup_step\">)[^<]*", r"\1الخطوة %1$d من %2$d")),
        ("denylist", "a 'step' word in the tr setup chip",
         lambda: _edit(p("tr"), r"(<string name=\"shell_setup_step\">)[^<]*", r"\1Kurulum adımı %1$d / %2$d")),
        ("denylist", "a tr call answered on the iPhone",
         lambda: _edit(p("tr"), r"(<string name=\"shell_access_dialer_body\">iPhone\\')unuzdan", r"\1unuzda")),
        ("direction", "the right-to-left mark removed from a fa value that starts with iPhone",
         lambda: _edit(p("fa"), r"(<string name=\"shell_access_messages_body\">)&#x200F;", r"\1")),
        ("direction", "the version name not isolated in ar",
         lambda: _edit(p("ar"), r"&#x2066;(%1\$s)&#x2069;", r"\1")),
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


# ---- iOS (step U4) ----

IOS = "apps/ios/App/SimCompanion"
IOS_LANGS = ["en", "ar", "fa", "tr"]   # lproj names, the same languages as ANDROID (owner decision D34)
IOS_STRINGS = "Shell.strings"
IOS_PLURALS = "Shell.stringsdict"
IOS_INFOPLIST = "InfoPlist.strings"
IOS_DEV_TABLE = "Localizable.strings"
SHELL_KEY = "apps/ios/Sources/SimCompanionShell/ShellKey.swift"
PROJECT_YML = "apps/ios/project.yml"
IOS_UNTRANSLATED = {"app.name": APP_NAME}
INFOPLIST_KEYS = ("NSBluetoothAlwaysUsageDescription", "NSCameraUsageDescription")
INFOPLIST_NEVER = {
    "CFBundleDisplayName": "the display name '2Tell' (owner decision D36) is never localized "
                           "(COPY-RULES section 1)",
    "NSMicrophoneUsageDescription": "the microphone text waits for the E01 copy review and is not localized "
                                    "(COPY-RULES sections 2 and 5)",
}
IOS_PLACEHOLDER = re.compile(r"%(?:(\d+)\$(@|lld)|%)")
IOS_VARIABLE = re.compile(r"%(?:(\d+)\$)?#@([A-Za-z_][A-Za-z0-9_]*)@")
IOS_ESCAPES = {"\\": "\\", '"': '"', "'": "'", "n": "\n", "t": "\t", "r": "\r"}
# Speaking or calling "on this iPhone" (COPY-RULES section 2: no call audio through the iPhone while G2-MEDIA is open).
IOS_DENY = [
    (re.compile(r"\b(talk|speak|voice)\w*\b[^.]*\b(on|through|from|with) (your|this) iPhone", re.I),
     "suggests talking on the iPhone (G2-MEDIA is open: you talk on the Android phone)"),
    (re.compile(r"\bcalls? (from|on|with) (your|this) iPhone", re.I), "suggests calls on the iPhone (G2-MEDIA)"),
]


class IosTable:
    def __init__(self, lang):
        self.lang = lang
        self.strings = {}       # key → value (escapes decoded)
        self.plurals = {}       # key → {"format": str, "vars": {name: {"type": str, "forms": {cat: str}}}}
        self.info = {}          # InfoPlist.strings key → value
        self.first_comment = {}  # file name → first comment text or None
        self.ok = {IOS_STRINGS: False, IOS_PLURALS: False, IOS_INFOPLIST: False}


def ios_path(root, lang, file):
    return root / IOS / f"{lang}.lproj" / file


def parse_ios_ledger(root):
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
        if section and section.startswith("## iOS") and line.startswith("| iOS |"):
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) < 7:
                raise UsageError(f"{REVIEW}: iOS row with {len(cells)} cells: {line}")
            rows.append(dict(lang=cells[1], lproj=cells[2], status=cells[3], reviewer=cells[4], date=cells[5]))
    if not rows:
        raise UsageError(f"{REVIEW}: no iOS table rows")
    return rows


def check_ios_ledger(root, rows, fail):
    seen = Counter(r["lang"] for r in rows)
    ledger = {}
    for lang, n in seen.items():
        if lang not in IOS_LANGS:
            fail("ledger", REVIEW, f"iOS row for unknown language {lang!r}")
        elif n > 1:
            fail("ledger", REVIEW, f"{n} iOS rows for {lang}")
    for r in rows:
        lang = r["lang"]
        if lang not in IOS_LANGS:
            continue
        ledger[lang] = r
        if r["lproj"] != lang:
            fail("ledger", REVIEW, f"iOS {lang}: lproj {r['lproj']!r}, expected {lang!r}")
        if r["status"] not in STATUSES:
            fail("ledger", REVIEW, f"iOS {lang}: unknown status {r['status']!r}")
            continue
        files = [ios_path(root, lang, f) for f in (IOS_STRINGS, IOS_PLURALS, IOS_INFOPLIST)]
        present = [f for f in files if f.is_file()]
        if r["status"] == "NOT_WRITTEN" and present:
            fail("ledger", REVIEW, f"iOS {lang}: NOT_WRITTEN but {rel(root, present[0])} exists")
        if r["status"] != "NOT_WRITTEN":
            for f in files:
                if not f.is_file():
                    fail("ledger", REVIEW, f"iOS {lang}: {r['status']} but {rel(root, f)} is missing")
        if lang == "en" and r["status"] not in {"SOURCE", "NOT_WRITTEN"}:
            fail("ledger", REVIEW, f"iOS en is the source, not {r['status']}")
        if lang != "en" and r["status"] == "SOURCE":
            fail("ledger", REVIEW, f"iOS {lang} is a translation, not SOURCE")
        if r["status"] in SIGNED_STATUSES:
            if r["reviewer"] in {"", "—", "-"}:
                fail("ledger", REVIEW, f"iOS {lang}: {r['status']} without a reviewer")
            if not re.match(r"\d{4}-\d{2}-\d{2}", r["date"]):
                fail("ledger", REVIEW, f"iOS {lang}: {r['status']} without a date")
    for lang in IOS_LANGS:
        if lang not in seen:
            fail("ledger", REVIEW, f"no iOS row for {lang}")
    return ledger


def check_ios_files(root, fail):
    app = root / IOS
    found = {p.name[:-len(".lproj")] for p in app.glob("*.lproj") if p.is_dir()}
    for lang in sorted(found - set(IOS_LANGS)):
        fail("files", f"{IOS}/{lang}.lproj", f"an lproj folder outside the {len(IOS_LANGS)} languages of owner "
                                             "decision D34 (XcodeGen makes it a region)")
    for lang in IOS_LANGS:
        for f in (IOS_STRINGS, IOS_PLURALS, IOS_INFOPLIST, IOS_DEV_TABLE):
            if not ios_path(root, lang, f).is_file():
                fail("files", f"{IOS}/{lang}.lproj/{f}", f"missing ({lang})")
    for p in sorted(app.rglob("Shell.*")):
        if p.parent.parent != app or p.parent.name[:-len(".lproj")] not in IOS_LANGS:
            fail("files", rel(root, p), f"a Shell table outside the {len(IOS_LANGS)} lproj folders")


def read_utf8(root, path, fail):
    name = rel(root, path)
    raw = path.read_bytes()
    if raw.startswith(b"\xef\xbb\xbf"):
        fail("syntax", name, "starts with a byte order mark (the draft header must open the file)")
        raw = raw[3:]
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as e:
        fail("syntax", name, f"not UTF-8: {e}")
        return None


def parse_strings_text(text, name, fail):
    """A .strings file: comments and `"key" = "value";` entries. Returns (entries, first comment at offset 0) or
    (None, None) after a syntax failure."""
    entries = {}
    first = None
    i, n = 0, len(text)

    def line():
        return text.count("\n", 0, i) + 1

    def quoted():
        nonlocal i
        if i >= n or text[i] != '"':
            fail("syntax", name, f"line {line()}: expected a double quote")
            return None
        i += 1
        out = []
        while True:
            if i >= n:
                fail("syntax", name, f"line {line()}: unterminated string")
                return None
            c = text[i]
            if c == '"':
                i += 1
                return "".join(out)
            if c == "\n":
                fail("syntax", name, f"line {line()}: a line break inside a string (write \\n)")
                return None
            if c == "\\":
                e = text[i + 1] if i + 1 < n else ""
                if e in IOS_ESCAPES:
                    out.append(IOS_ESCAPES[e])
                    i += 2
                    continue
                if e == "U" and re.match(r"[0-9A-Fa-f]{4}", text[i + 2:i + 6]):
                    out.append(chr(int(text[i + 2:i + 6], 16)))
                    i += 6
                    continue
                fail("syntax", name, f"line {line()}: unknown escape \\{e} (\\U needs four hex digits)")
                return None
            out.append(c)
            i += 1

    def skip_ws():
        nonlocal i
        while i < n and text[i] in " \t\r\n":
            i += 1

    while True:
        skip_ws()
        if i >= n:
            break
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0:
                fail("syntax", name, f"line {line()}: comment not closed")
                return None, None
            if i == 0:
                first = text[2:j]
            i = j + 2
            continue
        if text.startswith("//", i):
            j = text.find("\n", i)
            if i == 0:
                first = text[2:j if j >= 0 else n]
            i = n if j < 0 else j + 1
            continue
        key = quoted()
        if key is None:
            return None, None
        skip_ws()
        if i >= n or text[i] != "=":
            fail("syntax", name, f"line {line()}: {key}: expected =")
            return None, None
        i += 1
        skip_ws()
        value = quoted()
        if value is None:
            return None, None
        skip_ws()
        if i >= n or text[i] != ";":
            fail("syntax", name, f"line {line()}: {key}: missing ; after the value")
            return None, None
        i += 1
        if key in entries:
            fail("syntax", name, f"{key}: duplicate")
        entries[key] = value
    return entries, first


def parse_ios_table(root, lang, fail):
    t = IosTable(lang)
    for file in (IOS_STRINGS, IOS_INFOPLIST):
        path = ios_path(root, lang, file)
        if not path.is_file():
            continue
        text = read_utf8(root, path, fail)
        if text is None:
            continue
        entries, first = parse_strings_text(text, rel(root, path), fail)
        if entries is None:
            continue
        t.first_comment[file] = first
        if file == IOS_STRINGS:
            t.strings = entries
        else:
            t.info = entries
        t.ok[file] = True
    path = ios_path(root, lang, IOS_PLURALS)
    if path.is_file():
        text = read_utf8(root, path, fail)
        if text is not None:
            t.ok[IOS_PLURALS] = parse_ios_plurals(root, path, text, t, fail)
    return t


def parse_ios_plurals(root, path, text, t, fail):
    name = rel(root, path)
    if not text.startswith("<?xml"):
        fail("syntax", name, "the XML declaration must come first (nothing before it, not even a comment)")
    m = re.match(r"<\?xml[^>]*\?>\s*(?:<!DOCTYPE[^>]*>\s*)?<!--(.*?)-->", text, re.S)
    t.first_comment[IOS_PLURALS] = m.group(1) if m else None
    try:
        data = plistlib.loads(text.encode("utf-8"))
    except Exception as e:  # plistlib raises several types for bad XML
        fail("syntax", name, f"not a valid plist: {e}")
        return False
    if not isinstance(data, dict):
        fail("syntax", name, "the plist root is not a dictionary")
        return False
    ok = True
    for key, entry in data.items():
        if not isinstance(entry, dict) or not isinstance(entry.get("NSStringLocalizedFormatKey"), str):
            fail("syntax", name, f"{key}: no NSStringLocalizedFormatKey string")
            ok = False
            continue
        fmt = entry["NSStringLocalizedFormatKey"]
        variables = {}
        for vm in IOS_VARIABLE.finditer(fmt):
            var = entry.get(vm.group(2))
            if not isinstance(var, dict):
                fail("syntax", name, f"{key}: variable {vm.group(2)!r} has no dictionary")
                ok = False
                continue
            if var.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType":
                fail("syntax", name, f"{key}: {vm.group(2)}: NSStringFormatSpecTypeKey is not NSStringPluralRuleType")
                ok = False
            forms = {c: v for c, v in var.items() if not c.startswith("NSString")}
            if any(not isinstance(v, str) for v in forms.values()):
                fail("syntax", name, f"{key}: {vm.group(2)}: a plural form that is not a string")
                ok = False
                continue
            variables[vm.group(2)] = {"type": var.get("NSStringFormatValueTypeKey"), "forms": forms,
                                      "position": vm.group(1)}
        if not variables:
            fail("syntax", name, f"{key}: NSStringLocalizedFormatKey {fmt!r} names no %#@variable@")
            ok = False
        for extra in sorted(set(entry) - {"NSStringLocalizedFormatKey"} - set(variables)):
            if extra not in {vm.group(2) for vm in IOS_VARIABLE.finditer(fmt)}:
                fail("syntax", name, f"{key}: {extra!r} is not a variable of the format key")
                ok = False
        t.plurals[key] = {"format": fmt, "vars": variables}
    return ok


def ios_values(t):
    """(label, value) for every text value of a table: Shell.strings, every plural form, InfoPlist.strings."""
    for k, v in t.strings.items():
        yield k, v
    for k, p in t.plurals.items():
        for var, d in p["vars"].items():
            for c, v in d["forms"].items():
                yield f"{k} [{c}]", v
    for k, v in t.info.items():
        yield f"{IOS_INFOPLIST}: {k}", v


def ios_placeholders(value):
    return Counter(m.group(0) for m in IOS_PLACEHOLDER.finditer(value) if m.group(0) != "%%")


def ios_sample(value):
    """The value as shown: %n$lld as a number, %n$@ as a Latin word, %% as %."""
    return IOS_PLACEHOLDER.sub(lambda m: "%" if m.group(0) == "%%" else ("2" if m.group(2) == "lld" else "Ab"), value)


def check_ios_direction(name, lang, label, value, fail):
    shown = ios_sample(value)
    first = first_decider(shown)
    if lang in RTL:
        if first is None or first[0] not in ("R", "AL"):
            what = "nothing" if first is None else f"{first[1]!r} (U+{ord(first[1]):04X}, {first[0]})"
            fail("direction", name, f"{label}: starts left to right in a right-to-left language: the first strong "
                                    f"character is {what}; start with \\U200F or a word in {lang}")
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
        outside = IOS_PLACEHOLDER.sub(lambda m: "%" if m.group(0) == "%%" else ("2" if m.group(2) == "lld" else " "),
                                      re.sub("[" + ISOLATE_OPEN + "][^" + PDI + "]*" + PDI, " ", value))
        m = re.search(r"[A-Za-z]+ *[0-9]", outside)
        if m:
            fail("direction", name, f"{label}: {m.group(0)!r}, a Latin word followed by a number, is not inside an "
                                    "isolate (it would show as number, then word)")
    elif first is not None and first[0] != "L":
        fail("direction", name, f"{label}: starts right to left in a left-to-right language (U+{ord(first[1]):04X}, "
                                f"{first[0]})")


def shell_keys(root):
    path = root / SHELL_KEY
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        raise UsageError(f"cannot read {SHELL_KEY}: {e}")
    keys = re.findall(r'^\s*case \w+ = "([^"]+)"', text, re.M)
    if not keys:
        raise UsageError(f"{SHELL_KEY}: no `case name = \"key\"` lines")
    return keys


def project_usage_texts(root):
    path = root / PROJECT_YML
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        raise UsageError(f"cannot read {PROJECT_YML}: {e}")
    out = {}
    for m in re.finditer(r'^\s*INFOPLIST_KEY_(\w+):\s*"((?:[^"\\]|\\.)*)"\s*$', text, re.M):
        out[m.group(1)] = m.group(2).replace('\\"', '"').replace("\\\\", "\\")
    return out


def check_ios_tables(root, tables, ledger, registry, project, fail):
    en = tables["en"]
    en_name = rel(root, ios_path(root, "en", IOS_STRINGS))
    # keys: the registry against English, each key in exactly one of the two files.
    if en.ok[IOS_STRINGS] and en.ok[IOS_PLURALS]:
        en_keys = set(en.strings) | set(en.plurals)
        for k in sorted(set(registry) - en_keys):
            fail("keys", en_name, f"{k}: a ShellKey without an English value")
        for k in sorted(en_keys - set(registry)):
            fail("keys", en_name, f"{k}: not a ShellKey ({SHELL_KEY})")
        for k in sorted(set(en.strings) & set(en.plurals)):
            fail("keys", en_name, f"{k}: in both {IOS_STRINGS} and {IOS_PLURALS}")
    # English: placeholders numbered 1..n, the deny-list.
    for label, value in ios_values(en):
        idx = sorted({int(m.group(1)) for m in IOS_PLACEHOLDER.finditer(value) if m.group(1)})
        if idx and idx != list(range(1, len(idx) + 1)):
            fail("placeholders", en_name, f"{label}: placeholders {idx} are not numbered 1..{len(idx)}")
        scan = value.replace(APP_NAME, "")
        if re.search(r"companion", scan, re.I):
            fail("denylist", en_name, f"{label}: 'companion' outside the app name {APP_NAME!r}")
        for text in {value, ios_sample(value)}:
            for pattern, why in DENY + IOS_DENY:
                m = pattern.search(deny_scan(text))
                if m:
                    fail("denylist", en_name, f"{label}: {m.group(0)!r}: {why}")
        if "call_audio" in label:
            m = re.search(r"\btest\w*", value, re.I)
            if m:
                fail("denylist", en_name, f"{label}: {m.group(0)!r}: call audio is 'Not yet' (G2-MEDIA open, "
                                          "COPY-RULES section 3), not in testing")
    for lang, t in tables.items():
        if not any(t.ok.values()):
            continue
        name = rel(root, ios_path(root, lang, IOS_STRINGS))
        pname = rel(root, ios_path(root, lang, IOS_PLURALS))
        iname = rel(root, ios_path(root, lang, IOS_INFOPLIST))
        # empty values, stray %
        for label, value in ios_values(t):
            where = iname if label.startswith(IOS_INFOPLIST) else (pname if " [" in label else name)
            if not value.strip():
                fail("empty", where, f"{label}: empty")
                continue
            if "%" in IOS_PLACEHOLDER.sub("", value):
                fail("placeholders", where, f"{label}: a % that is not a positional %n$@ / %n$lld (or %%)")
        # the untranslated app name
        for k, want in IOS_UNTRANSLATED.items():
            if t.ok[IOS_STRINGS] and k in t.strings and t.strings[k] != want:
                fail("keys", name, f"{k}: {t.strings[k]!r}, must stay {want!r} in every language (D01 placeholder)")
        # keys and placeholders against English
        if lang != "en" and en.ok[IOS_STRINGS] and t.ok[IOS_STRINGS]:
            for k in sorted(set(en.strings) - set(t.strings)):
                fail("keys", name, f"{k}: missing (in English)")
            for k in sorted(set(t.strings) - set(en.strings)):
                fail("keys", name, f"{k}: not an English {IOS_STRINGS} key")
            for k in sorted(set(t.strings) & set(en.strings)):
                if ios_placeholders(t.strings[k]) != ios_placeholders(en.strings[k]):
                    fail("placeholders", name, f"{k}: {sorted(ios_placeholders(t.strings[k]).elements())} "
                                               f"≠ English {sorted(ios_placeholders(en.strings[k]).elements())}")
        if lang != "en" and en.ok[IOS_PLURALS] and t.ok[IOS_PLURALS]:
            for k in sorted(set(en.plurals) - set(t.plurals)):
                fail("keys", pname, f"{k}: plural entry missing (in English)")
            for k in sorted(set(t.plurals) - set(en.plurals)):
                fail("keys", pname, f"{k}: plural entry not in English")
        # plural entries: positional format key, categories, value type and placeholders per form
        for k, p in t.plurals.items():
            ref = en.plurals.get(k) if en.ok[IOS_PLURALS] else None
            for vm in IOS_VARIABLE.finditer(p["format"]):
                if vm.group(1) is None:
                    fail("placeholders", pname, f"{k}: format key {p['format']!r}: write %1$#@{vm.group(2)}@ "
                                                "(positional)")
            outside = IOS_VARIABLE.sub("", p["format"])
            if "%" in IOS_PLACEHOLDER.sub("", outside):
                fail("placeholders", pname, f"{k}: a % in the format key that is not positional")
            if ref is not None and lang != "en":
                if Counter(m.group(0) for m in IOS_VARIABLE.finditer(p["format"])) != \
                        Counter(m.group(0) for m in IOS_VARIABLE.finditer(ref["format"])):
                    fail("placeholders", pname, f"{k}: format key {p['format']!r} ≠ English {ref['format']!r}")
            for var, d in p["vars"].items():
                want = PLURALS[lang]
                if set(d["forms"]) != want:
                    fail("plurals", pname, f"{k}: {var}: categories {sorted(d['forms'])}, {lang} needs exactly "
                                           f"{sorted(want)}")
                rv = (ref or {}).get("vars", {}).get(var)
                if rv is None:
                    continue
                if lang != "en" and d["type"] != rv["type"]:
                    fail("placeholders", pname, f"{k}: {var}: value type {d['type']!r} ≠ English {rv['type']!r}")
                other = rv["forms"].get("other")
                if other is None:
                    continue
                for c, v in d["forms"].items():
                    if ios_placeholders(v) != ios_placeholders(other):
                        fail("placeholders", pname, f"{k} [{c}]: {sorted(ios_placeholders(v).elements())} "
                                                    f"≠ English {sorted(ios_placeholders(other).elements())}")
        # InfoPlist.strings
        if t.ok[IOS_INFOPLIST]:
            for k in sorted(set(t.info) & set(INFOPLIST_NEVER)):
                fail("infoplist", iname, f"{k}: {INFOPLIST_NEVER[k]}")
            for k in sorted(set(t.info) - set(INFOPLIST_KEYS) - set(INFOPLIST_NEVER)):
                fail("infoplist", iname, f"{k}: only {', '.join(INFOPLIST_KEYS)} belong here")
            for k in INFOPLIST_KEYS:
                if k not in t.info:
                    fail("infoplist", iname, f"{k}: missing")
                elif lang == "en" and t.info[k] != project.get(k):
                    fail("infoplist", iname, f"{k}: {t.info[k]!r} ≠ {PROJECT_YML} INFOPLIST_KEY_{k} "
                                             f"{project.get(k)!r}")
        # header, per file
        row = ledger.get(lang)
        status = row["status"] if row else None
        for file, fname in ((IOS_STRINGS, name), (IOS_PLURALS, pname), (IOS_INFOPLIST, iname)):
            path = ios_path(root, lang, file)
            if not path.is_file():
                continue
            header = HEADER.search(t.first_comment.get(file) or "")
            anywhere = HEADER.search(path.read_text(encoding="utf-8", errors="replace"))
            if lang == "en" or status in {"SOURCE", "REVIEWED"}:
                if anywhere:
                    fail("header", fname, f"a draft header, but {REVIEW} says {status or 'source'}")
            elif status in DRAFT_STATUSES:
                if not header:
                    where = "opening the file" if file != IOS_PLURALS else "right after the XML declaration"
                    fail("header", fname, f"no draft header `DRAFT <date>, machine-drafted for D17, NEEDS NATIVE "
                                          f"REVIEW ({lang})` in the first comment, {where} ({REVIEW} says {status})")
                else:
                    if header.group(2) != lang:
                        fail("header", fname, f"draft header names {header.group(2)!r}, expected {lang!r}")
                    d = re.match(r"\d{4}-\d{2}-\d{2}", row["date"])
                    if not d or d.group(0) != header.group(1):
                        fail("header", fname, f"draft header date {header.group(1)} ≠ {REVIEW} date {row['date']!r}")
        # letters, direction, English left
        forbidden = FORBIDDEN_LETTERS.get(lang, {})
        for label, value in ios_values(t):
            where = iname if label.startswith(IOS_INFOPLIST) else (pname if " [" in label else name)
            if lang != "en":
                check_translated_deny(lang, label.split(" [")[0], label, value, where, fail)
            for ch, what in forbidden.items():
                if ch in value:
                    fail("letters", where, f"{label}: {what} (U+{ord(ch):04X}) is not {lang} spelling")
            if label in IOS_UNTRANSLATED:
                continue
            check_ios_direction(where, lang, label, value, fail)
            if lang == "en":
                continue
            rest = IOS_PLACEHOLDER.sub(" ", value.replace(APP_NAME, " "))
            words = re.findall(r"[A-Za-z][A-Za-z0-9]*", rest)
            if lang in NON_LATIN:
                for w in words:
                    if w not in ALLOWED_WORDS:
                        fail("english", where, f"{label}: English word {w!r} left in a translation")
            else:
                src = dict(ios_values(en)).get(label)
                if src is not None and value == src and any(w not in ALLOWED_WORDS for w in words):
                    fail("english", where, f"{label}: same as the English source")


def ios_written(root):
    """Whether the iOS tables are written: a ledger row past NOT_WRITTEN, or any table file present."""
    try:
        rows = parse_ios_ledger(root)
    except UsageError:
        rows = []
    if any(r["status"] != "NOT_WRITTEN" for r in rows):
        return True
    return any(ios_path(root, lang, f).exists() for lang in IOS_LANGS for f in (IOS_STRINGS, IOS_PLURALS))


def android_written(root):
    """Whether the Android tables are written: a ledger row past NOT_WRITTEN, or any strings_shell.xml present."""
    try:
        rows = parse_ledger(root)
    except UsageError:
        rows = []
    if any(r["status"] != "NOT_WRITTEN" for r in rows):
        return True
    return any((root / RES).glob(f"values*/{FILE}"))


def run_ios(root):
    failures = []

    def fail(cls, where, msg):
        failures.append((cls, where, msg))

    rows = parse_ios_ledger(root)
    registry = shell_keys(root)
    project = project_usage_texts(root)
    for k in INFOPLIST_KEYS:
        if k not in project:
            raise UsageError(f"{PROJECT_YML}: no INFOPLIST_KEY_{k}")
    ledger = check_ios_ledger(root, rows, fail)
    check_ios_files(root, fail)
    tables = {lang: parse_ios_table(root, lang, fail) for lang in IOS_LANGS}
    check_ios_tables(root, tables, ledger, registry, project, fail)
    stats = (len(tables["en"].strings), len(tables["en"].plurals), len(registry))
    return failures, stats


def report_ios(failures, stats):
    for cls, where, msg in failures:
        print(f"FAIL [{cls}] {where}: {msg}")
    if failures:
        print(f"check-l10n: ios: {len(failures)} failure(s)")
    else:
        print(f"check-l10n: ios: OK ({len(IOS_LANGS)} languages, {stats[0]} strings and {stats[1]} plural entries in "
              f"the English source, {stats[2]} ShellKey cases)")


# ---- iOS self-test ----

def _ios_breakers(base):
    """(class, description, edit) for each iOS check class; each edit breaks exactly one item on the copy at base."""
    review = base / REVIEW

    def p(lang, file=IOS_STRINGS):
        return base / IOS / f"{lang}.lproj" / file

    def extra_lproj():
        shutil.copytree(base / IOS / "tr.lproj", base / IOS / "de.lproj")

    def no_dev_table():
        p("tr", IOS_DEV_TABLE).unlink()

    def stray_table():
        shutil.copy(p("en"), base / IOS / "Shell.strings")

    return [
        ("files", "a de.lproj folder", extra_lproj),
        ("files", "tr without its development Localizable.strings", no_dev_table),
        ("files", "a Shell.strings outside the lproj folders", stray_table),
        ("syntax", "a missing semicolon in ar", lambda: _edit(p("ar"), r'^("tab\.calls" = "[^"]*");', r"\1")),
        ("syntax", "a duplicate key in ar", lambda: _edit(p("ar"), r'^("tour\.next" = .*\n)', r"\1\1")),
        ("syntax", "an unknown escape in tr", lambda: _edit(p("tr"), r'^("tour\.skip" = ")', r"\1\\q")),
        ("syntax", "a byte order mark before the fa header",
         lambda: p("fa").write_bytes(b"\xef\xbb\xbf" + p("fa").read_bytes())),
        ("syntax", "a broken tr stringsdict", lambda: _edit(p("tr", IOS_PLURALS), r"</plist>", "")),
        ("keys", "one string deleted from ar", lambda: _edit(p("ar"), r'^"sim\.roaming" = .*\n', "")),
        ("keys", "a key in tr that English lacks",
         lambda: _edit(p("tr"), r'^("tour\.done" = .*\n)', '\\1"tour.extra" = "Ekstra";\n')),
        ("keys", "a ShellKey without an English value", lambda: _edit(p("en"), r'^"tour\.done" = .*\n', "")),
        ("keys", "the app name translated in fa",
         lambda: _edit(p("fa"), r'^"app\.name" = "[^"]*";', '"app.name" = "همراه سیم";')),
        ("placeholders", "%2$lld → %3$lld in tr", lambda: _edit(p("tr"), r"%2\$lld", "%3$lld")),
        ("placeholders", "%1$@ → %@ in ar",
         lambda: _edit(p("ar"), r'^("demo\.message\.code" = "[^"]*)%1\$@', r"\1%@")),
        ("placeholders", "a bare %d in an ar plural form", lambda: _edit(p("ar", IOS_PLURALS), r"%1\$lld", "%d")),
        ("placeholders", "a non-positional format key in fa",
         lambda: _edit(p("fa", IOS_PLURALS), r"%1\$#@count@", "%#@count@")),
        ("plurals", "ar loses its few category",
         lambda: _edit(p("ar", IOS_PLURALS), r"^\s*<key>few</key><string>.*</string>\n", "")),
        ("plurals", "tr gains a two category",
         lambda: _edit(p("tr", IOS_PLURALS), r"^(\s*)(<key>other</key>)",
                       r"\1<key>two</key><string>%1$lld iki</string>\n\1\2")),
        ("empty", "an empty tr value", lambda: _edit(p("tr"), r'^("tour\.skip" = ")[^"]*(";)', r"\1\2")),
        ("header", "the fa draft header removed",
         lambda: _edit(p("fa"), r"DRAFT \d{4}-\d{2}-\d{2}, machine-drafted for D17, NEEDS NATIVE REVIEW \(fa\)",
                       "Draft (fa)")),
        ("header", "the ar stringsdict draft header removed",
         lambda: _edit(p("ar", IOS_PLURALS), r"DRAFT \d{4}-\d{2}-\d{2}, machine-drafted for D17, NEEDS NATIVE "
                                             r"REVIEW \(ar\)", "Draft (ar)")),
        ("header", "a draft header in English",
         lambda: _edit(p("en"), r"^/\*", "/* DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (en)")),
        ("header", "the wrong language in the tr InfoPlist.strings header",
         lambda: _edit(p("tr", IOS_INFOPLIST), r"NEEDS NATIVE REVIEW \(tr\)", "NEEDS NATIVE REVIEW (ar)")),
        ("ledger", "the iOS tr row removed", lambda: _edit(review, r"^\| iOS \| tr \|.*\n", "")),
        ("ledger", "ar with the wrong lproj",
         lambda: _edit(review, r"^(\| iOS \| ar \| )ar", r"\1ar-SA")),
        ("ledger", "fa accepted by the owner without a reviewer",
         lambda: _edit(review, r"^(\| iOS \| fa \| fa \| ACCEPTED_BY_OWNER \| )[^|]*", r"\1— ")),
        ("letters", "an Arabic yeh in fa",
         lambda: _edit(p("fa"), r'^("status\.not_linked" = "[^"]*?)\u06CC', "\\1\u064A")),
        ("letters", "an Urdu heh goal in ar",
         lambda: _edit(p("ar"), r'^("demo\.message\.code" = "[^"]*?)\u0647', "\\1\u06C1")),
        ("letters", "a Persian yeh in ar", lambda: _edit(p("ar"), r'^("pill\.sample" = "[^"]*?)\u064A', "\\1\u06CC")),
        ("english", "English left in ar", lambda: _edit(p("ar"), r'^("tour\.next" = ")[^"]*', r"\1Next")),
        ("english", "an untranslated tr value", lambda: _edit(p("tr"), r'^("tour\.done" = ")[^"]*', r"\1Done")),
        ("denylist", "'Connected' in English", lambda: _edit(p("en"), r'^("status\.linked" = ")[^"]*', r"\1Connected")),
        ("denylist", "'encrypted' in English",
         lambda: _edit(p("en"), r'^("status\.linked\.detail" = ")[^"]*', r"\1Encrypted link")),
        ("denylist", "'HD' in an English plural form",
         lambda: _edit(p("en", IOS_PLURALS), r"(<key>other</key><string>)", r"\1HD ")),
        ("denylist", "'Step n of m' in English",
         lambda: _edit(p("en"), r'^("tour\.progress" = ")[^"]*', r"\1Step %1$lld of %2$lld")),
        ("denylist", "call audio said to be in testing",
         lambda: _edit(p("en"), r'^("whatworks\.call_audio\.note" = ")[^"]*', r"\1Call audio is being tested.")),
        ("denylist", "talking on this iPhone",
         lambda: _edit(p("en"), r'^("reason\.call_audio" = ")[^"]*', r"\1You talk on this iPhone.")),
        ("denylist", "the owner's earlier project by name",
         lambda: _edit(p("en"), r'^("recovery\.tip\.running" = ")2Tell', r"\g<1>2Tell-old")),
        ("denylist", "a 'step' word in the tr setup chip",
         lambda: _edit(p("tr"), r'^("setup\.chip" = ")[^"]*', r"\1Kurulum adımı %1$lld / %2$lld")),
        ("denylist", "a 'step' word in the ar setup chip",
         lambda: _edit(p("ar"), r'^("setup\.chip" = ")[^"]*', r"\1الخطوة %1$lld من %2$lld")),
        ("direction", "the right-to-left mark removed from a fa value that starts with Bluetooth",
         lambda: _edit(p("fa"), r'^("recovery\.tip\.bluetooth" = ")\\U200F', r"\1")),
        ("direction", "\"SIM n\" not isolated in ar",
         lambda: _edit(p("ar"), r'^("sim\.numbered" = "\\U200F)\\U2066(SIM %1\$lld)\\U2069', r"\1\2")),
        ("direction", "an isolate left open in ar", lambda: _edit(p("ar"), r"(SIM %1\$lld)\\U2069", r"\1")),
        ("direction", "a right-to-left mark in tr", lambda: _edit(p("tr"), r'^("tour\.next" = ")', r"\1\\U200F")),
        ("infoplist", "CFBundleDisplayName localized in ar",
         lambda: _edit(p("ar", IOS_INFOPLIST), r"\Z", '"CFBundleDisplayName" = "2Tell";\n')),
        ("infoplist", "the microphone text in English",
         lambda: _edit(p("en", IOS_INFOPLIST), r"\Z", '"NSMicrophoneUsageDescription" = "The microphone is used.";\n')),
        ("infoplist", "the English camera text differs from project.yml",
         lambda: _edit(p("en", IOS_INFOPLIST), r'^("NSCameraUsageDescription" = ")The camera', r"\1Your camera")),
        ("infoplist", "the camera text missing in tr",
         lambda: _edit(p("tr", IOS_INFOPLIST), r'^"NSCameraUsageDescription" = .*\n', "")),
    ]


def _copy_ios(root, dest):
    shutil.copytree(root / IOS, dest / IOS, ignore=lambda d, names: [n for n in names if n.endswith(".swift")])
    for f in (REVIEW, SHELL_KEY, PROJECT_YML):
        (dest / f).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(root / f, dest / f)


def self_test_ios(root):
    with tempfile.TemporaryDirectory(prefix="check-l10n-ios-") as tmp:
        base = Path(tmp) / "base"
        _copy_ios(root, base)
        failures, _ = run_ios(base)
        if failures:
            print("self-test: the unbroken iOS copy does not pass:")
            report_ios(failures, (0, 0, 0))
            return 1
        breakers = _ios_breakers(base)
        bad = 0
        for i, (cls, what, _) in enumerate(breakers):
            work = Path(tmp) / f"ios{i}"
            _copy_ios(root, work)
            _ios_breakers(work)[i][2]()
            failures, _ = run_ios(work)
            classes = {f[0] for f in failures}
            if cls in classes:
                print(f"self-test: ios [{cls}] bites ({what}): {len(failures)} failure(s)")
            else:
                bad += 1
                print(f"self-test: FAIL ios [{cls}] does not bite ({what}); got {sorted(classes) or 'no failure'}")
            shutil.rmtree(work)
        if bad:
            print(f"self-test: ios: {bad} of {len(breakers)} breakers not caught")
            return 1
        print(f"self-test: ios: OK (all {len(breakers)} breakers caught, {len({b[0] for b in breakers})} classes)")
        return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent), help="repository root")
    ap.add_argument("--android", action="store_true", help="check the Android strings_shell.xml tables")
    ap.add_argument("--ios", action="store_true", help="check the iOS Shell.strings, Shell.stringsdict and "
                                                      "InfoPlist.strings tables")
    ap.add_argument("--self-test", action="store_true", help="prove that every check class bites, on a copy")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    root = Path(args.root).resolve()
    try:
        if args.android or args.ios:
            platforms = [p for p, on in (("android", args.android), ("ios", args.ios)) if on]
        else:
            platforms = [p for p, written in (("android", android_written(root)), ("ios", ios_written(root)))
                         if written]
            for p in ("android", "ios"):
                if p not in platforms:
                    print(f"check-l10n: {p}: skipped (every {p} row of {REVIEW} says NOT_WRITTEN and no table exists)")
            if not platforms:
                print("check-l10n: no platform has string tables yet", file=sys.stderr)
                return 2
        if "android" in platforms and not (root / RES).is_dir():
            print(f"check-l10n: {root} has no {RES}", file=sys.stderr)
            return 2
        if "ios" in platforms and not (root / IOS).is_dir():
            print(f"check-l10n: {root} has no {IOS}", file=sys.stderr)
            return 2
        status = 0
        for platform in platforms:
            if args.self_test:
                rc = self_test(root) if platform == "android" else self_test_ios(root)
            elif platform == "android":
                failures, stats = run_android(root)
                report(failures, stats)
                rc = 1 if failures else 0
            else:
                failures, stats = run_ios(root)
                report_ios(failures, stats)
                rc = 1 if failures else 0
            status = max(status, rc)
    except UsageError as e:
        print(f"check-l10n: {e}", file=sys.stderr)
        return 2
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
