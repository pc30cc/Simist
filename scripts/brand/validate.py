#!/usr/bin/env python3
"""Check the brand definitions under brands/ (ADR-0014 sections 3.1, 3.2 and 3.10; step S1).

Usage: validate.py --all [--root DIR]        every brand, and the placeholder against the repository's own files
       validate.py --brand ID [--root DIR]   one brand (the others are read for the rules across brands)
       validate.py --self-test               the synthetic fixtures of tests/fixtures/brands/ (one bad brand per rule)

Standard library only; run it with python3 -I. Nothing reads brands/ yet: every build is today's placeholder build
(-Pbrand and SC_BRAND are later steps). The checks, in order:
- layout and secrets: a brand folder holds only brand.json, the icons and store/<lang>.json (colors.json comes with
  S6); never signing material, a keystore password or alias, a team id, a keychain access group or a token;
- schema: format simcompanion-brand version 1, every key present with its type, no other key;
- formats: brand id, name (2 to 30 characters, no control or direction characters, no "(dev)"), Android application
  id, iOS bundle id, family id and the QR prefix derived from it and constants.json, the four BLE UUIDs (version 4,
  the constants.json scheme, never the Bluetooth SIG base), the account and admin addresses (HTTPS), store languages
  (D34: en, ar, fa, tr), store text files, icon files (PNG, sizes);
- across brands: names (case-folded, neither contains the other), every derived Android and iOS id, family
  consistency and the default family, UUIDs across families, admin domain, account host, icon sha256;
- the placeholder, the one default brand (never store-eligible, the only brand under com.example.), equals today:
  build.gradle.kts (applicationId, the .dev and .lab suffixes), project.yml and project-contacts.yml (bundle ids, the
  display name), every entitlements file (the App Group, no keychain-access-groups), ProvidedContacts.swift (the App
  Group), the Android app and lab names, constants.json (BLE UUIDs, PB1 text prefix) and, once it exists, the account
  module's default address;
- store_eligible: icons, store text for each listed language, privacy and support URLs and the admin domain must be
  there; a missing one is exit 4, because only the brand's owner can supply it.
Exit codes (scripts/lib.sh): 0 ok, 1 a check failed, 2 usage, 3 BLOCKED (brands/ or a repository file the checks
read is missing), 4 needs owner. A failure outranks BLOCKED, which outranks needs owner.
"""
import hashlib
import json
import os
import plistlib
import re
import shutil
import struct
import sys
import tempfile
import unicodedata
import xml.etree.ElementTree as ET
from pathlib import Path

EXIT_OK, EXIT_FAIL, EXIT_USAGE, EXIT_BLOCKED, EXIT_NEEDS_OWNER = 0, 1, 2, 3, 4
REPO = Path(__file__).resolve().parents[2]
FIXTURES = REPO / "tests" / "fixtures" / "brands"

FORMAT, FORMAT_VERSION = "simcompanion-brand", 1
DEFAULT_BRAND = "placeholder"
EXAMPLE_PREFIX = "com.example."
# One rule for every brand (ADR-0014 I2, I5, I6): the ids a build derives from the brand's two ids.
ANDROID_DEV_SUFFIX = ".dev"
ANDROID_LAB_SUFFIX = ".lab"
IOS_DEV_SUFFIX = ".dev"
IOS_CONTACTS_SUFFIX = ".dev.contacts"
APP_GROUP_PREFIX = "group."
# The names the builds show (owner decision D36): the brand's name itself, never translated and with no "(dev)" suffix
# (before D36 the development builds showed "SIM Companion (dev)", in Persian "SIM Companion (توسعه)"), in project.yml,
# project-contacts.yml and the Android app_name of values/ and values-fa/; the lab activity adds " Lab". Since owner
# decision D43 the Android development flavour (src/development) shows " Dev" after the name, in English and Persian
# alike, so that it is not taken for the product app installed beside it (S7 F6).
APP_NAME = "{}"
LAB_NAME = "{} Lab"
DEV_NAME = "{} Dev"
# The apps' languages (owner decision D34, replacing D28's seven), as the iOS .lproj folders name them.
LANGUAGES = ("en", "ar", "fa", "tr")
NAME_MIN, NAME_MAX = 2, 30
BLE_KEYS = ("service_uuid", "characteristic_companion_to_gateway_uuid", "characteristic_gateway_to_companion_uuid",
            "characteristic_discovery_info_uuid")
# The low byte of the first UUID field per key (the scheme of constants.json "ble").
BLE_LOW_BYTE = dict(zip(BLE_KEYS, ("10", "11", "12", "13")))

# Every key is required and no other key is allowed ("$comment", a string, only at the top).
SCHEMA = {
    "format": str, "format_version": int, "brand_id": str, "default": bool, "store_eligible": bool, "name": str,
    "android": {"application_id": str, "lab": bool},
    "ios": {"bundle_id": str},
    "link": {"family_id": str, "qr_prefix": str, "ble": {k: str for k in BLE_KEYS}},
    "account": {"base_url": str},
    "admin": {"public_domain": str, "privacy_url": str, "support_url": str},
    "store": {"languages": [str]},
}

BRAND_ID = re.compile(r"[a-z][a-z0-9]{2,15}")
FAMILY_ID = re.compile(r"[a-z][a-z0-9]{2,15}")
# Android: two or more segments, each starting with a letter, [a-zA-Z0-9_] (developer.android.com, configure the app
# module). iOS: reverse DNS of letters, digits and hyphens, each segment starting with a letter.
ANDROID_ID = re.compile(r"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+")
IOS_ID = re.compile(r"[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z][A-Za-z0-9-]*)+")
UUID_V4 = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
SIG_BASE_TAIL = "-0000-1000-8000-00805f9b34fb"
# ADR-0013's rule for the account address (apps/android/account/build.gradle.kts on claude/android-signin).
HTTPS_ORIGIN = re.compile(r"https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?")
HOST = re.compile(r"(?=.{1,253}\Z)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?")
HTTPS_URL = re.compile(r"https://([a-z0-9.-]+)(:[0-9]{1,5})?(/[A-Za-z0-9._~!$&'()*+,;=:@%/-]*)?")
DIRECTION_CONTROLS = set("‎‏‪‫‬‭‮⁦⁧⁨⁩﻿")

ICON_SIZES = {
    "icons/android/ic_launcher_foreground.png": (432, 432),   # 108 dp adaptive layers at xxxhdpi
    "icons/android/ic_launcher_background.png": (432, 432),
    "icons/android/ic_launcher_monochrome.png": (432, 432),
    "icons/ios/AppIcon-1024.png": (1024, 1024),
}
CALLKIT_ICON = "icons/ios/CallKitTemplate.png"                # optional; square, 40 pt at 1x, 2x or 3x
CALLKIT_SIDES = (40, 80, 120)
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
STORE_FILE = re.compile(r"store/([A-Za-z0-9-]+)\.json")
# Store text per language: field -> most characters (App Store name and subtitle 30, keywords 100; Play title 30,
# short description 80; both descriptions 4000). title and description are required.
STORE_TEXT = {"title": 30, "subtitle": 30, "short_description": 80, "description": 4000, "keywords": 100}
STORE_REQUIRED = ("title", "description")

SIGNING_NAME = re.compile(r"(?i)(\.(jks|keystore|bks|p12|pfx|pem|key|p8|cer|crt|der|csr|certsigningrequest|"
                          r"mobileprovision|provisionprofile|xcconfig)$|^\.env|keystore|signing|provision|secret|"
                          r"passw|credential|token)")
SIGNING_MAGIC = (b"\xfe\xed\xfe\xed", b"\xce\xce\xce\xce")    # JKS, JCEKS
SECRET_TEXT = (
    ("a private key or certificate", re.compile(r"-----BEGIN [A-Z0-9 ]*(PRIVATE KEY|CERTIFICATE)")),
    ("a keystore password or key alias", re.compile(r"(?i)(?<![a-z])(store|key)[_-]?(password|pass|alias)")),
    ("a signing team", re.compile(r"(?i)\b(development[_-]?team|team[_-]?id(entifier)?)\b")),
    ("a Team ID prefixed identifier", re.compile(r"\b(?=[A-Z]*[0-9])(?=[0-9]*[A-Z])[A-Z0-9]{10}\.[A-Za-z]")),
    ("a keychain access group", re.compile(r"(?i)keychain-access-groups")),
    ("an access token or API key", re.compile(r"\b(AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|github_pat_\w{22,}|"
                                              r"AIza[0-9A-Za-z_-]{35}|xox[abprs]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9]{20,})")),
)

# The repository files the placeholder is compared with (relative to the root).
GRADLE = "apps/android/app/build.gradle.kts"
ACCOUNT_GRADLE = "apps/android/account/build.gradle.kts"      # optional: ADR-0013, not on main yet
STRINGS = "apps/android/app/src/main/res/values/strings.xml"
STRINGS_FA = "apps/android/app/src/main/res/values-fa/strings.xml"
STRINGS_LAB = "apps/android/app/src/lab/res/values/strings.xml"
STRINGS_DEV = "apps/android/app/src/development/res/values/strings.xml"
STRINGS_DEV_FA = "apps/android/app/src/development/res/values-fa/strings.xml"
PROJECT = "apps/ios/project.yml"
PROJECT_CONTACTS = "apps/ios/project-contacts.yml"
IOS_DIR = "apps/ios"
APP_GROUP_SWIFT = "apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift"
CONSTANTS = "packages/protocol/constants.json"

# Every issue code, so the self-test can prove each has a fixture that fails for it.
CODES = (
    "layout", "secret", "colors", "json", "schema", "brand_id", "default_brand", "name", "android_id", "android_lab",
    "ios_id", "example_id", "default_not_example", "default_store_eligible", "store_eligible_example", "family_id",
    "qr_prefix", "uuid", "account_url", "admin", "languages", "store_text", "icon",
    "name_overlap", "android_id_dup", "android_suffix_collision", "ios_id_dup", "ios_suffix_collision",
    "family_mismatch", "default_family", "uuid_dup", "domain_dup", "account_dup", "icon_dup",
    "placeholder_drift", "isolation", "blocked",
    "needs_icons", "needs_store_text", "needs_privacy_url", "needs_support_url", "needs_domain",
)


class Usage(Exception):
    pass


class Issues:
    def __init__(self):
        self.items = []   # (code, brands, message)

    def add(self, code, brands, message):
        assert code in CODES, code
        brands = (brands,) if isinstance(brands, str) else tuple(sorted(set(brands)))
        self.items.append((code, brands, message))

    def failed(self, bid):
        return any(kind(c) == "FAIL" and bid in b for c, b, _ in self.items)


def kind(code):
    if code == "blocked":
        return "BLOCKED"
    if code.startswith("needs_"):
        return "NEEDS OWNER"
    return "FAIL"


def exit_code(items):
    kinds = {kind(c) for c, _, _ in items}
    if "FAIL" in kinds:
        return EXIT_FAIL
    if "BLOCKED" in kinds:
        return EXIT_BLOCKED
    if "NEEDS OWNER" in kinds:
        return EXIT_NEEDS_OWNER
    return EXIT_OK


# ---- reading ----

def read_json(path):
    """(value, None) or (None, reason): strict UTF-8, no duplicate keys, no NaN or Infinity."""
    try:
        text = path.read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as e:
        return None, f"not readable as UTF-8 ({e.__class__.__name__})"

    def pairs(kv):
        d = {}
        for k, v in kv:
            if k in d:
                raise ValueError(f"duplicate key {k!r}")
            d[k] = v
        return d

    def constant(c):
        raise ValueError(f"{c} is not JSON")

    try:
        return json.loads(text, object_pairs_hook=pairs, parse_constant=constant), None
    except ValueError as e:
        return None, str(e)


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if len(head) < 24 or head[:8] != PNG_SIGNATURE or head[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", head[16:24])


def code_only(text):
    """Kotlin source without its comments (strings kept), so a comment never counts as a setting."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def block_after(code, start):
    """The text inside the brace block that opens at or after start."""
    i = code.index("{", start)
    depth = 0
    for j in range(i, len(code)):
        if code[j] == "{":
            depth += 1
        elif code[j] == "}":
            depth -= 1
            if depth == 0:
                return code[i + 1:j]
    return code[i + 1:]


def yaml_values(text, key):
    """Every value of `key: value` lines (plain, single- or double-quoted; a trailing comment dropped)."""
    pat = re.compile(r"^[ \t]*" + re.escape(key) + r"[ \t]*:[ \t]*(?:\"([^\"\n]*)\"|'([^'\n]*)'|([^\s#'\"][^#\n]*?))"
                     r"[ \t]*(?:#.*)?$", re.M)
    return [next(g for g in m.groups() if g is not None) for m in pat.finditer(text)]


def android_strings(path, name):
    return [e.text or "" for e in ET.parse(path).getroot().findall("string") if e.get("name") == name]


# ---- one brand ----

def schema_errors(value, spec, path=""):
    if isinstance(spec, dict):
        if type(value) is not dict:
            return [f"{path[:-1] or 'the file'} must be an object"]
        out = []
        allowed = set(spec) | ({"$comment"} if not path else set())
        out += [f"unknown key {path}{k}" for k in value if k not in allowed]
        if not path and "$comment" in value and type(value["$comment"]) is not str:
            out.append("$comment must be a string")
        for k, sub in spec.items():
            if k not in value:
                out.append(f"missing key {path}{k}")
            else:
                out += schema_errors(value[k], sub, f"{path}{k}.")
        return out
    if isinstance(spec, list):
        if type(value) is not list or any(type(x) is not spec[0] for x in value):
            return [f"{path[:-1]} must be a list of {spec[0].__name__}"]
        return []
    if type(value) is not spec:
        return [f"{path[:-1]} must be {spec.__name__}, not {type(value).__name__}"]
    return []


def secret_reason(rel, path):
    for part in rel.split("/"):
        if SIGNING_NAME.search(part):
            return f"a signing or secret file name ({part})"
    data = path.read_bytes()
    if data.startswith(SIGNING_MAGIC):
        return "a Java keystore"
    if rel.endswith(".png"):
        return None
    text = data.decode("utf-8", "replace")
    for what, pat in SECRET_TEXT:
        if pat.search(text):
            return what
    return None


def allowed_file(rel):
    return rel == "brand.json" or rel in ICON_SIZES or rel == CALLKIT_ICON or STORE_FILE.fullmatch(rel) is not None


def scan_folder(folder, bid, issues):
    """Every file of a brand folder: secrets first, then the allowed layout. Returns the allowed files."""
    files = []
    for dirpath, dirnames, filenames in os.walk(folder, followlinks=False):
        here = Path(dirpath)
        for d in sorted(dirnames):
            if (here / d).is_symlink():
                issues.add("layout", bid, f"{(here / d).relative_to(folder).as_posix()}: a symbolic link")
        for name in sorted(filenames):
            p = here / name
            rel = p.relative_to(folder).as_posix()
            if name == ".DS_Store":
                continue
            if p.is_symlink() or not p.is_file():
                issues.add("layout", bid, f"{rel}: not a regular file")
                continue
            why = secret_reason(rel, p)
            if why:
                issues.add("secret", bid, f"{rel}: {why}; signing, team ids and credentials stay the owner's, never "
                                          "in a brand folder (ADR-0014 3.1)")
                if not allowed_file(rel):
                    continue
            if rel == "colors.json":
                issues.add("colors", bid, "colors.json: colour overrides come with ADR-0014 step S6, which checks them "
                                          "against packages/design/tokens.json")
                continue
            if not allowed_file(rel):
                issues.add("layout", bid, f"{rel}: not part of a brand folder (brand.json, icons/..., store/<lang>.json)")
                continue
            files.append(rel)
    return sorted(files)


def name_problems(name):
    out = []
    if not NAME_MIN <= len(name) <= NAME_MAX:
        out.append(f"{len(name)} characters (2 to 30)")
    bad = [c for c in name if unicodedata.category(c) in ("Cc", "Cs", "Co", "Cn", "Zl", "Zp") or c in DIRECTION_CONTROLS]
    if bad:
        out.append("control or direction characters " + ", ".join(f"U+{ord(c):04X}" for c in bad))
    if name != name.strip() or "  " in name:
        out.append("leading, trailing or double spaces")
    if "(dev)" in name.casefold():
        out.append('"(dev)": every build shows the name itself (D36), so a development label never belongs in it')
    return out


def family_prefix(default_prefix, family_id):
    """The PB1 text prefix of a family: today's for the default family, else SCPB-<FAMILY>: (ADR-0014 3.3)."""
    if family_id == "":
        return default_prefix
    return default_prefix.rstrip(":") + "-" + family_id.upper() + ":"


def check_brand(bid, d, files, folder, ctx, issues):
    """Formats and per-brand rules of a brand whose brand.json passed the schema."""
    def fail(code, msg):
        issues.add(code, bid, msg)

    if not BRAND_ID.fullmatch(d["brand_id"]):
        fail("brand_id", f"brand_id {d['brand_id']!r}: 3 to 16 of a-z and 0-9, starting with a letter")
    if d["brand_id"] != bid:
        fail("brand_id", f"brand_id {d['brand_id']!r} differs from the folder name {bid!r}")
    if d["default"] and bid != DEFAULT_BRAND:
        fail("default_brand", f"only brands/{DEFAULT_BRAND} is the default brand")
    if bid == DEFAULT_BRAND and not d["default"]:
        fail("default_brand", f"brands/{DEFAULT_BRAND} must be the default brand")
    for p in name_problems(d["name"]):
        fail("name", f"name {d['name']!r}: {p}")

    app_id, bundle = d["android"]["application_id"], d["ios"]["bundle_id"]
    if not ANDROID_ID.fullmatch(app_id):
        fail("android_id", f"application_id {app_id!r}: two or more segments of [A-Za-z0-9_], each starting with a letter")
    if not IOS_ID.fullmatch(bundle):
        fail("ios_id", f"bundle_id {bundle!r}: reverse DNS of letters, digits and hyphens, each segment starting with a "
                       "letter")
    if d["android"]["lab"] and bid != DEFAULT_BRAND:
        fail("android_lab", "the lab flavour (LAB-001, debug only) exists only for the default brand")
    example = [i for i in (app_id, bundle) if i.lower().startswith(EXAMPLE_PREFIX)]
    if example and bid != DEFAULT_BRAND:
        fail("example_id", f"{', '.join(example)}: only the placeholder may use {EXAMPLE_PREFIX} ids (ADR-0003)")
    if bid == DEFAULT_BRAND and len(example) != 2:
        fail("default_not_example", f"the placeholder keeps its non-registrable {EXAMPLE_PREFIX} ids (ADR-0003)")
    if d["default"] and d["store_eligible"]:
        fail("default_store_eligible", "the default brand is never store-eligible (ADR-0014 5.2)")
    if d["store_eligible"] and example:
        fail("store_eligible_example", f"a store-eligible brand never uses {EXAMPLE_PREFIX} ids: {', '.join(example)}")

    link = d["link"]
    fid = link["family_id"]
    if fid and not FAMILY_ID.fullmatch(fid):
        fail("family_id", f"family_id {fid!r}: empty (the default family) or 3 to 16 of a-z and 0-9")
    elif ctx.default_prefix is not None and link["qr_prefix"] != family_prefix(ctx.default_prefix, fid):
        fail("qr_prefix", f"qr_prefix {link['qr_prefix']!r} is not {family_prefix(ctx.default_prefix, fid)!r}, the PB1 "
                          "prefix of its family")
    ble = link["ble"]
    shaped = True
    for k in BLE_KEYS:
        u = ble[k]
        if u.lower().endswith(SIG_BASE_TAIL):
            fail("uuid", f"ble.{k} {u}: on the Bluetooth SIG base UUID")
            shaped = False
        elif not UUID_V4.fullmatch(u):
            fail("uuid", f"ble.{k} {u!r}: not a lower-case version 4 UUID")
            shaped = False
    if shaped:
        if any(ble[k][6:8] != BLE_LOW_BYTE[k] for k in BLE_KEYS):
            fail("uuid", "ble: the low byte of the first field must be 10, 11, 12, 13 (constants.json scheme)")
        if len({ble[k][:6] + ble[k][8:] for k in BLE_KEYS}) != 1:
            fail("uuid", "ble: the four UUIDs share every byte but the low byte of the first field (one base value)")

    url = d["account"]["base_url"]
    if url and not HTTPS_ORIGIN.fullmatch(url):
        fail("account_url", f"account.base_url {url!r}: empty or an https origin (ADR-0013)")
    admin = d["admin"]
    if admin["public_domain"] and not HOST.fullmatch(admin["public_domain"]):
        fail("admin", f"admin.public_domain {admin['public_domain']!r}: a lower-case host name")
    for k in ("privacy_url", "support_url"):
        if admin[k] and not HTTPS_URL.fullmatch(admin[k]):
            fail("admin", f"admin.{k} {admin[k]!r}: empty or an https URL with a lower-case host")

    langs = d["store"]["languages"]
    for lang in langs:
        if lang not in LANGUAGES:
            fail("languages", f"store.languages {lang!r}: only {', '.join(LANGUAGES)} (D34)")
    if len(set(langs)) != len(langs):
        fail("languages", "store.languages lists a language twice")
    for rel in files:
        m = STORE_FILE.fullmatch(rel)
        if m:
            check_store_text(bid, rel, m.group(1), langs, folder / rel, issues)
    for rel in files:
        if rel in ICON_SIZES or rel == CALLKIT_ICON:
            size = png_size(folder / rel)
            if size is None:
                fail("icon", f"{rel}: not a PNG file")
            elif rel == CALLKIT_ICON and not (size[0] == size[1] and size[0] in CALLKIT_SIDES):
                fail("icon", f"{rel}: {size[0]}x{size[1]}, a square of {', '.join(map(str, CALLKIT_SIDES))} px")
            elif rel in ICON_SIZES and size != ICON_SIZES[rel]:
                fail("icon", f"{rel}: {size[0]}x{size[1]}, expected {ICON_SIZES[rel][0]}x{ICON_SIZES[rel][1]}")


def check_store_text(bid, rel, lang, langs, path, issues):
    if lang not in LANGUAGES:
        issues.add("languages", bid, f"{rel}: only {', '.join(LANGUAGES)} (D34)")
        return
    if lang not in langs:
        issues.add("store_text", bid, f"{rel}: {lang} is not in store.languages")
    v, err = read_json(path)
    if err or type(v) is not dict:
        issues.add("store_text", bid, f"{rel}: {err or 'not an object'}")
        return
    for k in v:
        if k not in STORE_TEXT:
            issues.add("store_text", bid, f"{rel}: unknown field {k} ({', '.join(STORE_TEXT)})")
        elif type(v[k]) is not str:
            issues.add("store_text", bid, f"{rel}: {k} must be a string")
        elif len(v[k]) > STORE_TEXT[k]:
            issues.add("store_text", bid, f"{rel}: {k} has {len(v[k])} characters, at most {STORE_TEXT[k]}")
    for k in STORE_REQUIRED:
        if not (type(v.get(k)) is str and v[k].strip()):
            issues.add("store_text", bid, f"{rel}: {k} is required")


def owner_needs(bid, d, files, issues):
    """What a store-eligible brand still lacks that only its owner can supply (exit 4)."""
    missing = [p for p in ICON_SIZES if p not in files]
    if missing:
        issues.add("needs_icons", bid, f"icons missing: {', '.join(missing)}")
    langs = d["store"]["languages"]
    absent = [lang for lang in langs if f"store/{lang}.json" not in files]
    if not langs or absent:
        issues.add("needs_store_text", bid, "store text missing: " + (", ".join(f"store/{x}.json" for x in absent)
                                                                   if langs else "store.languages is empty"))
    if not d["admin"]["privacy_url"]:
        issues.add("needs_privacy_url", bid, "admin.privacy_url is empty (a public privacy policy of the brand's owner)")
    if not d["admin"]["support_url"]:
        issues.add("needs_support_url", bid, "admin.support_url is empty")
    if not d["admin"]["public_domain"]:
        issues.add("needs_domain", bid, "admin.public_domain is empty (the brand's own panel domain)")


# ---- across brands ----

def collisions(pool, dup_code, suffix_code, what, issues):
    """pool: (id, brand, kind). The same id in two brands: a duplicate if both are the brands' own ids, a collision
    of a derived id otherwise. Two equal derived ids of one kind follow from equal own ids and are not repeated."""
    groups = {}
    for value, bid, k in pool:
        groups.setdefault(value.lower(), []).append((bid, k))
    for value, members in sorted(groups.items()):
        owners = {bid for bid, _ in members}
        if len(owners) < 2:
            continue
        kinds = {k for _, k in members}
        desc = ", ".join(f"{bid}'s {k}" for bid, k in sorted(members))
        if kinds == {"id"}:
            issues.add(dup_code, owners, f"{what} {value} is {desc}")
        elif len(kinds) > 1:
            issues.add(suffix_code, owners, f"{what} {value} is {desc}: a derived id collides with another brand's")


def unique(pool, code, what, issues):
    seen = {}
    for value, bid in pool:
        seen.setdefault(value, set()).add(bid)
    for value, owners in sorted(seen.items()):
        if len(owners) > 1:
            issues.add(code, owners, f"{what} {value} is used by {', '.join(sorted(owners))}")


def norm_name(name):
    return unicodedata.normalize("NFKC", name).casefold()


def cross_checks(brands, ctx, issues):
    """brands: {bid: (d, files, digests)} of every brand that passed the schema."""
    names = sorted((bid, norm_name(v[0]["name"])) for bid, v in brands.items())
    for i, (a, na) in enumerate(names):
        for b, nb in names[i + 1:]:
            if na in nb or nb in na:
                issues.add("name_overlap", (a, b), f"names {brands[a][0]['name']!r} and {brands[b][0]['name']!r}: one "
                                                   "contains the other (case-folded)")
    android, ios = [], []
    for bid, (d, _, _) in brands.items():
        app_id, bundle = d["android"]["application_id"], d["ios"]["bundle_id"]
        android += [(app_id, bid, "id"), (app_id + ANDROID_DEV_SUFFIX, bid, ANDROID_DEV_SUFFIX + " id")]
        if d["android"]["lab"]:
            android.append((app_id + ANDROID_LAB_SUFFIX, bid, ANDROID_LAB_SUFFIX + " id"))
        ios += [(bundle, bid, "id"), (bundle + IOS_DEV_SUFFIX, bid, IOS_DEV_SUFFIX + " id"),
                (bundle + IOS_CONTACTS_SUFFIX, bid, IOS_CONTACTS_SUFFIX + " id")]
    collisions(android, "android_id_dup", "android_suffix_collision", "Android application id", issues)
    collisions(ios, "ios_id_dup", "ios_suffix_collision", "iOS bundle id", issues)

    families = {}
    for bid, (d, _, _) in sorted(brands.items()):
        families.setdefault(d["link"]["family_id"], []).append((bid, d["link"]))
    for fid, members in sorted(families.items()):
        if fid == "":
            for bid, link in members:
                if bid != DEFAULT_BRAND and ctx.default_link is not None and link != ctx.default_link:
                    issues.add("default_family", bid, "family_id is empty (the default family) but the link section is "
                                                      "not constants.json's BLE UUIDs and PB1 prefix")
            continue
        first, first_link = members[0]
        for bid, link in members[1:]:
            if link != first_link:
                issues.add("family_mismatch", (first, bid), f"family {fid}: {first} and {bid} differ in their link "
                                                            "section (one family, one set of UUIDs and one prefix)")
    uuid_families = {}
    for bid, (d, _, _) in brands.items():
        for k in BLE_KEYS:
            uuid_families.setdefault(d["link"]["ble"][k].lower(), {}).setdefault(d["link"]["family_id"], set()).add(bid)
    for uuid, fams in sorted(uuid_families.items()):
        if len(fams) > 1:
            issues.add("uuid_dup", set().union(*fams.values()), f"UUID {uuid} is in more than one link family "
                                                                f"({', '.join(sorted(f or 'default' for f in fams))})")
    domain_pool = [(d["admin"]["public_domain"], bid) for bid, (d, _, _) in brands.items() if d["admin"]["public_domain"]]
    unique(domain_pool, "domain_dup", "admin domain", issues)
    account_pool = [(d["account"]["base_url"].split("/")[2].split(":")[0].lower(), bid)
                    for bid, (d, _, _) in brands.items() if HTTPS_ORIGIN.fullmatch(d["account"]["base_url"])]
    unique(account_pool, "account_dup", "account host", issues)
    icon_pool = [(digest, bid) for bid, (_, _, digests) in brands.items() for digest in digests]
    unique(icon_pool, "icon_dup", "icon sha256", issues)


# ---- the placeholder against the repository ----

class Context:
    def __init__(self, root, issues):
        self.root = root
        self.constants = None
        self.default_prefix = None
        self.default_link = None
        path = root / CONSTANTS
        if not path.is_file():
            issues.add("blocked", (), f"{CONSTANTS} is missing (the default family's UUIDs and PB1 prefix)")
            return
        c, err = read_json(path)
        try:
            if err:
                raise ValueError(err)
            ble = {k: c["ble"][k] for k in BLE_KEYS}
            prefix = c["pairing"]["text_prefix"]
            if type(prefix) is not str or not all(type(v) is str for v in ble.values()):
                raise ValueError("ble and pairing.text_prefix must be strings")
        except (ValueError, KeyError, TypeError) as e:
            issues.add("placeholder_drift", DEFAULT_BRAND, f"{CONSTANTS}: cannot read ble and pairing.text_prefix ({e})")
            return
        self.constants = c
        self.default_prefix = prefix
        self.default_link = {"family_id": "", "qr_prefix": prefix, "ble": ble}


def check_today(d, ctx, issues, notes):
    """The placeholder equals the repository's own files (ADR-0014 3.2 check 4 and 3.10 guard 3)."""
    root = ctx.root
    lab = d["android"]["lab"]
    need = [GRADLE, STRINGS, STRINGS_FA, STRINGS_DEV, STRINGS_DEV_FA, PROJECT, PROJECT_CONTACTS, APP_GROUP_SWIFT,
            CONSTANTS] + ([STRINGS_LAB] if lab else [])
    missing = [p for p in need if not (root / p).is_file()]
    for p in missing:
        issues.add("blocked", DEFAULT_BRAND, f"{p} is missing: the placeholder cannot be compared with today")
    if missing or ctx.constants is None:
        return
    compared = []

    def same(where, got, want):
        compared.append(where.split(" ")[0] if where.startswith(("apps/", "packages/")) else "brand.json")
        if got != want:
            issues.add("placeholder_drift", DEFAULT_BRAND, f"{where}: the repository has {got!r}, brands/{DEFAULT_BRAND}"
                                                           f"/brand.json makes it {want!r}")

    name = d["name"]
    app_id, bundle = d["android"]["application_id"], d["ios"]["bundle_id"]
    group = APP_GROUP_PREFIX + bundle

    gradle = code_only((root / GRADLE).read_text(encoding="utf-8"))
    same(f"{GRADLE} applicationId", re.findall(r'\bapplicationId\s*=\s*"([^"]*)"', gradle), [app_id])
    flavours = {}
    pf = re.search(r"\bproductFlavors\s*(?=\{)", gradle)
    if pf:
        body = block_after(gradle, pf.end())
        for m in re.finditer(r'\bcreate\("(\w+)"\)\s*(?=\{)', body):
            flavours[m.group(1)] = re.findall(r'\bapplicationIdSuffix\s*=\s*"([^"]*)"', block_after(body, m.end()))
    want = {"development": [ANDROID_DEV_SUFFIX]}
    if lab:
        want["lab"] = [ANDROID_LAB_SUFFIX]
    same(f"{GRADLE} flavour applicationIdSuffix", {k: v for k, v in flavours.items() if v}, want)
    same(f"{GRADLE} applicationIdSuffix outside the flavours",
         len(re.findall(r"\bapplicationIdSuffix\b", gradle)) - sum(len(v) for v in flavours.values()), 0)

    try:
        same(f"{STRINGS} app_name", android_strings(root / STRINGS, "app_name"), [APP_NAME.format(name)])
        same(f"{STRINGS_FA} app_name", android_strings(root / STRINGS_FA, "app_name"), [APP_NAME.format(name)])
        same(f"{STRINGS_DEV} app_name", android_strings(root / STRINGS_DEV, "app_name"), [DEV_NAME.format(name)])
        same(f"{STRINGS_DEV_FA} app_name", android_strings(root / STRINGS_DEV_FA, "app_name"), [DEV_NAME.format(name)])
        if lab:
            same(f"{STRINGS_LAB} lab_activity_label", android_strings(root / STRINGS_LAB, "lab_activity_label"),
                 [LAB_NAME.format(name)])
    except ET.ParseError as e:
        issues.add("placeholder_drift", DEFAULT_BRAND, f"an Android strings file is not XML ({e})")

    project = (root / PROJECT).read_text(encoding="utf-8")
    contacts = (root / PROJECT_CONTACTS).read_text(encoding="utf-8")
    prefixes = yaml_values(project, "bundleIdPrefix")
    same(f"{PROJECT} bundleIdPrefix is a prefix of the bundle id",
         [bundle.startswith(p + ".") for p in prefixes], [True])
    same(f"{PROJECT} PRODUCT_BUNDLE_IDENTIFIER", yaml_values(project, "PRODUCT_BUNDLE_IDENTIFIER"),
         [bundle + IOS_DEV_SUFFIX])
    same(f"{PROJECT} display name", yaml_values(project, "INFOPLIST_KEY_CFBundleDisplayName"), [APP_NAME.format(name)])
    same(f"{PROJECT_CONTACTS} PRODUCT_BUNDLE_IDENTIFIER", yaml_values(contacts, "PRODUCT_BUNDLE_IDENTIFIER"),
         [bundle + IOS_CONTACTS_SUFFIX])
    same(f"{PROJECT_CONTACTS} display name", yaml_values(contacts, "INFOPLIST_KEY_CFBundleDisplayName"),
         [APP_NAME.format(name)])

    ents = {f"{IOS_DIR}/{p}" for p in yaml_values(project, "CODE_SIGN_ENTITLEMENTS") +
            yaml_values(contacts, "CODE_SIGN_ENTITLEMENTS")}
    for dirpath, _, filenames in os.walk(root / IOS_DIR):
        ents |= {(Path(dirpath) / f).relative_to(root).as_posix() for f in filenames if f.endswith(".entitlements")}
    for rel in sorted(ents):
        if not (root / rel).is_file():
            issues.add("blocked", DEFAULT_BRAND, f"{rel} is missing (named by CODE_SIGN_ENTITLEMENTS)")
            continue
        try:
            ent = plistlib.loads((root / rel).read_bytes())
        except Exception as e:   # plistlib raises several types on a bad file
            issues.add("placeholder_drift", DEFAULT_BRAND, f"{rel}: not a property list ({e.__class__.__name__})")
            continue
        if not isinstance(ent, dict) or "keychain-access-groups" in ent:
            issues.add("isolation", DEFAULT_BRAND, f"{rel}: keychain-access-groups would share the pairing's Keychain "
                                                   "item across apps (ADR-0014 I7)")
            continue
        same(f"{rel} application-groups", ent.get("com.apple.security.application-groups"), [group])
    same(f"{APP_GROUP_SWIFT} appGroup", re.findall(r'\bstatic\s+let\s+appGroup\s*=\s*"([^"]*)"',
                                                   (root / APP_GROUP_SWIFT).read_text(encoding="utf-8")), [group])

    same(f"{CONSTANTS} ble", ctx.default_link["ble"], d["link"]["ble"])
    same(f"{CONSTANTS} pairing.text_prefix", ctx.default_prefix, d["link"]["qr_prefix"])
    same("the placeholder's family_id (today's prologue binds no family)", d["link"]["family_id"], "")
    if (root / ACCOUNT_GRADLE).is_file():
        same(f"{ACCOUNT_GRADLE} default account address",
             re.findall(r'gradleProperty\("simcompanion\.accountBaseUrl"\)\.orElse\("([^"]*)"\)',
                        code_only((root / ACCOUNT_GRADLE).read_text(encoding="utf-8"))), [d["account"]["base_url"]])
    else:
        same("the account address (no account module: none today)", d["account"]["base_url"], "")
    if not any(c == "placeholder_drift" for c, _, _ in issues.items):
        files = sorted({w for w in compared if w != "brand.json"})
        notes.append(f"placeholder equals today: {len(compared)} values compared in {len(files)} files: "
                     + ", ".join(files))


# ---- the run ----

def validate(root, only=None):
    """(issues, notes). only: one brand id, or None for --all."""
    issues, notes = Issues(), []
    bdir = root / "brands"
    if not bdir.is_dir():
        issues.add("blocked", (), f"{bdir} is missing")
        return issues, notes
    folders = []
    for p in sorted(bdir.iterdir()):
        if p.is_dir() and not p.is_symlink():
            folders.append(p)
        elif p.name not in ("README.md", ".DS_Store"):
            issues.add("layout", (), f"brands/{p.name}: only brand folders and README.md belong in brands/")
    if only is not None and only not in [f.name for f in folders]:
        raise Usage(f"no brand folder brands/{only}")
    ctx = Context(root, issues)
    valid = {}
    for folder in folders:
        bid = folder.name
        files = scan_folder(folder, bid, issues)
        if "brand.json" not in files:
            issues.add("layout", bid, "brand.json is missing")
            continue
        d, err = read_json(folder / "brand.json")
        if err:
            issues.add("json", bid, f"brand.json: {err}")
            continue
        errs = schema_errors(d, SCHEMA)
        if not errs and (d["format"], d["format_version"]) != (FORMAT, FORMAT_VERSION):
            errs.append(f"format must be {FORMAT} version {FORMAT_VERSION}")
        if errs:
            for e in errs:
                issues.add("schema", bid, f"brand.json: {e}")
            continue
        check_brand(bid, d, files, folder, ctx, issues)
        digests = [hashlib.sha256((folder / rel).read_bytes()).hexdigest() for rel in files
                   if rel in ICON_SIZES or rel == CALLKIT_ICON]
        valid[bid] = (d, files, digests)
    if only is None and not any(d["default"] for d, _, _ in valid.values()):
        issues.add("default_brand", (), f"no default brand: brands/{DEFAULT_BRAND} with \"default\": true")
    cross_checks(valid, ctx, issues)
    if DEFAULT_BRAND in valid and only in (None, DEFAULT_BRAND):
        check_today(valid[DEFAULT_BRAND][0], ctx, issues, notes)
    for bid, (d, files, _) in sorted(valid.items()):
        if d["store_eligible"] and not issues.failed(bid):
            owner_needs(bid, d, files, issues)
    if only is not None:
        issues.items = [i for i in issues.items if only in i[1] or (not i[1] and i[0] == "blocked")]
    for bid, (d, _, _) in sorted(valid.items()):
        if only in (None, bid) and not any(bid in b for _, b, _ in issues.items):
            fam = d["link"]["family_id"] or "default"
            notes.append(f"ok {bid}: {d['name']!r}, android {d['android']['application_id']}, ios {d['ios']['bundle_id']}, "
                         f"family {fam} ({d['link']['qr_prefix']}), "
                         f"{'store-eligible' if d['store_eligible'] else 'not store-eligible'}")
    return issues, notes


def parse(argv):
    mode, brand, root = None, None, None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a in ("--all", "--self-test") and mode is None:
            mode = a
        elif a == "--brand" and mode is None and args:
            mode, brand = a, args.pop(0)
        elif a == "--root" and root is None and args:
            root = Path(args.pop(0))
        else:
            raise Usage(f"unexpected argument {a!r}")
    if mode is None or (mode == "--self-test" and root is not None):
        raise Usage("give exactly one of --all, --brand ID, --self-test")
    return mode, brand, root


def run(argv, out):
    """The command line without the self-test: returns (exit code, issues)."""
    try:
        mode, brand, root = parse(argv)
        if mode == "--self-test":
            raise Usage("--self-test is not a validation run")
        root = (root or REPO).resolve()
        issues, notes = validate(root, brand)
    except Usage as e:
        print(f"usage: {e}", *__doc__.splitlines()[2:5], sep="\n", file=sys.stderr if out is sys.stdout else out)
        return EXIT_USAGE, None
    for n in notes:
        print(n, file=out)
    for code, brands, msg in issues.items:
        print(f"{kind(code)} [{code}] {', '.join(brands) or '-'}: {msg}", file=out)
    rc = exit_code(issues.items)
    print(f"result: {['ok', 'FAIL', 'usage', 'BLOCKED', 'NEEDS OWNER'][rc]} (exit {rc}; {len(issues.items)} issues)",
          file=out)
    return rc, issues


# ---- self-test ----

class Sink:
    def write(self, _):
        pass

    def flush(self):
        pass


def build_world(tmp, case_dir, remove):
    """The base fixture repository, the case's files laid over it, minus the case's removals."""
    root = Path(tmp) / "root"
    shutil.copytree(FIXTURES / "base", root, symlinks=True)
    if case_dir is not None:
        for dirpath, _, filenames in os.walk(case_dir):
            for f in filenames:
                src = Path(dirpath) / f
                rel = src.relative_to(case_dir)
                if rel.as_posix() == "expect.json":
                    continue
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, root / rel)
    for r in remove:
        p = root / r
        if p.is_dir():
            shutil.rmtree(p)
        elif p.exists():
            p.unlink()
    return root


def self_test():
    failures, seen, ran = [], set(), 0

    def check(label, root, args, want_exit, want_codes):
        nonlocal ran
        ran += 1
        rc, issues = run(list(args) + ["--root", str(root)], Sink())
        got = sorted({c for c, _, _ in issues.items}) if issues else []
        if rc != want_exit or got != sorted(set(want_codes)):
            failures.append(f"{label} {' '.join(args)}: expected exit {want_exit} {sorted(set(want_codes))}, "
                            f"got exit {rc} {got}")
            return False
        return True

    with tempfile.TemporaryDirectory() as tmp:
        root = build_world(tmp, None, [])
        check("base", root, ["--all"], EXIT_OK, [])
        for bid in sorted(p.name for p in (root / "brands").iterdir() if p.is_dir()):
            check("base", root, ["--brand", bid], EXIT_OK, [])
        for bad in (["--all", "--brand", "lumen"], ["--brand"], ["--brand", "nosuch"], ["--all", "--all"], ["--frob"],
                    []):
            check("usage", root, bad, EXIT_USAGE, [])
    cases = sorted(p for p in (FIXTURES / "cases").iterdir() if p.is_dir())
    for case in cases:
        spec, err = read_json(case / "expect.json")
        if err or not isinstance(spec, dict) or not spec.get("about"):
            failures.append(f"{case.name}: expect.json needs about, exit and codes ({err or 'incomplete'})")
            continue
        runs = [spec] + spec.get("also", [])
        with tempfile.TemporaryDirectory() as tmp:
            root = build_world(tmp, case, spec.get("remove", []))
            ok = all([check(case.name, root, r.get("args", ["--all"]), r["exit"], r["codes"]) for r in runs])
        seen |= set(spec["codes"])
        print(f"{'ok' if ok else 'FAIL'} {case.name}: exit {spec['exit']} {sorted(set(spec['codes']))}: {spec['about']}")
    uncovered = [c for c in CODES if c not in seen]
    if uncovered:
        failures.append(f"codes with no failing fixture: {', '.join(uncovered)}")
    for f in failures:
        print(f"FAIL {f}")
    print(f"self-test: {len(cases)} fixture cases, {ran} runs, {len(CODES)} codes covered by a failing fixture: "
          f"{'ok' if not failures else f'{len(failures)} FAILED'}")
    return EXIT_OK if not failures else EXIT_FAIL


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    rc, _ = run(argv, sys.stdout)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
