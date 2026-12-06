#!/usr/bin/env python3
"""Localisation helper for the iOS development tables (D17, owner decision D21; step U4).

The development screens (diagnostics, LK1 session, pairing; docs/product/DEV-UI-CONTRACT.md) are English by design
and read Localizable.strings. Only en.lproj and fa.lproj have one, and both stay byte-identical. The product shell adds
ar, zh-Hans, id, tr and ur lproj folders; without a development table there, an iPhone set to one of those languages
would fall back key by key in ways that depend on the bundle's development region. So each of the five gets an
English copy of en.lproj/Localizable.strings under a header that says so. They are not translations: nobody reviews
them (docs/l10n/REVIEW.md) and they must not be edited by hand. The folders still change the app's language: with ar
or ur the development screens now run right to left, and zh-Hans, id or tr can change number and date formats there
(docs/product/DEV-UI-CONTRACT.md section 7).

Commands:
  scripts/l10n.py sync-dev [--root DIR]           write the five copies from en.lproj/Localizable.strings
  scripts/l10n.py sync-dev --check [--root DIR]   change nothing; fail when a copy is missing or differs from
                                                   the header followed by the English bytes

Exit codes: 0 in step (or written); 1 --check found a copy missing or different; 2 usage error or no English table.
Python 3 standard library only; run it as python3 -I.
"""

import argparse
import sys
from pathlib import Path

APP = "apps/ios/App/SimCompanion"
SOURCE = "en.lproj/Localizable.strings"
DEV_LANGS = ("ar", "zh-Hans", "id", "tr", "ur")
HEADER = ("/* development screens, English by design, generated; do not translate "
          "(scripts/l10n.py sync-dev copies en.lproj/Localizable.strings) */\n")


def expected(root):
    src = root / APP / SOURCE
    if not src.is_file():
        raise FileNotFoundError(f"{APP}/{SOURCE} not found under {root}")
    return HEADER.encode("utf-8") + src.read_bytes()


def sync_dev(root, check):
    want = expected(root)
    problems = []
    for lang in DEV_LANGS:
        path = root / APP / f"{lang}.lproj" / "Localizable.strings"
        name = f"{APP}/{lang}.lproj/Localizable.strings"
        have = path.read_bytes() if path.is_file() else None
        if have == want:
            continue
        if check:
            problems.append(f"{name}: {'missing' if have is None else 'differs from the header plus ' + SOURCE}")
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(want)
        print(f"l10n: wrote {name}")
    for p in problems:
        print(f"FAIL [sync-dev] {p}")
    if problems:
        print(f"l10n: sync-dev: {len(problems)} table(s) out of step; run scripts/l10n.py sync-dev")
        return 1
    if check:
        print(f"l10n: sync-dev: OK ({len(DEV_LANGS)} generated development tables equal {SOURCE} after the header)")
    return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    sd = sub.add_parser("sync-dev", help="generate (or --check) the English development tables of ar, zh-Hans, id, "
                                         "tr and ur")
    sd.add_argument("--check", action="store_true", help="change nothing; fail when a table is out of step")
    sd.add_argument("--root", default=str(Path(__file__).resolve().parent.parent), help="repository root")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    try:
        return sync_dev(Path(args.root).resolve(), args.check)
    except FileNotFoundError as e:
        print(f"l10n: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
