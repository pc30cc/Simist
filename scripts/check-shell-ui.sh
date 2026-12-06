#!/usr/bin/env bash
# Shell-UI lint (D17, owner decision D21; docs/product/D17-UI-PLAN.md section 5 "RTL", docs/product/COPY-RULES.md
# section 10). Step U6: the gateway's Compose shell (gateway/shell/**, gateway/ui/components/**,
# gateway/ui/theme/Shell*.kt under apps/android/app/src/main/kotlin/com/example/simcompanion). Outside comments it fails
# on:
#   - a literal text in a Text call, `Text("…")` or `Text(text = "…")`: every shell text comes from the string tables;
#   - left/right instead of start/end: `TextAlign.Left|Right`, `AbsoluteAlignment.`, `Arrangement.Absolute.`,
#     `absolutePadding(`, `absoluteOffset(`.
# Allowed: TextAlign.Start/End, Alignment.CenterStart and the other start/end alignments, Arrangement.Start/End,
# padding(start = …), and `LocalLayoutDirection provides LayoutDirection.Ltr` around the QR, numbers and codes.
# Step U7 adds the SwiftUI scope. `--self-test` writes a failing and a passing fixture line for every pattern into a
# temporary tree and requires the check to fail on each failing one and on no passing one, then checks the real tree.
#
# Usage: scripts/check-shell-ui.sh [--root DIR] [--self-test]
# Exit codes (scripts/lib.sh): 0 ok, 1 a check failed (each finding printed as `FAIL [class] file:line: text`), 2 usage.
source "$(dirname "$0")/lib.sh"
root="$ROOT"
self_test=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) [[ $# -ge 2 ]] || { say "usage: $0 [--root DIR] [--self-test]" >&2; exit "$EXIT_USAGE"; }; root="$2"; shift 2 ;;
    --self-test) self_test=true; shift ;;
    -h|--help) say "usage: $0 [--root DIR] [--self-test]"; exit 0 ;;
    *) say "usage: $0 [--root DIR] [--self-test]" >&2; exit "$EXIT_USAGE" ;;
  esac
done
[[ -d "$root" ]] || { say "no such directory: $root" >&2; exit "$EXIT_USAGE"; }

rc=0
python3 -I - "$root" "$self_test" <<'PY' || rc=$?
import pathlib
import re
import sys
import tempfile

KOTLIN = "apps/android/app/src/main/kotlin/com/example/simcompanion/gateway"
SCOPE = [f"{KOTLIN}/shell/**/*.kt", f"{KOTLIN}/ui/components/**/*.kt", f"{KOTLIN}/ui/theme/Shell*.kt"]

PATTERNS = [
    ("literal_text", re.compile(r'\bText\(\s*(?:text\s*=\s*)?"'), "a literal text: use a string resource"),
    ("rtl", re.compile(r"\bTextAlign\.(?:Left|Right)\b"), "TextAlign.Left/Right: use Start/End"),
    ("rtl", re.compile(r"\bAbsoluteAlignment\."), "AbsoluteAlignment: use the start/end alignments"),
    ("rtl", re.compile(r"\bArrangement\.Absolute\."), "Arrangement.Absolute: use Arrangement.Start/End"),
    ("rtl", re.compile(r"\babsolutePadding\("), "absolutePadding: use padding(start = …, end = …)"),
    ("rtl", re.compile(r"\babsoluteOffset\("), "absoluteOffset: use offset"),
]

# One failing and one passing line per pattern (same order as PATTERNS), plus comment and allowed-construct lines.
FAILING = [
    'Text("Linked")',
    "Text(x, textAlign = TextAlign.Left)",
    "Box(contentAlignment = AbsoluteAlignment.TopLeft) {}",
    "Row(horizontalArrangement = Arrangement.Absolute.Right) {}",
    "Modifier.absolutePadding(left = 4.dp)",
    "Modifier.absoluteOffset(x = 4.dp)",
]
PASSING = [
    "Text(stringResource(R.string.shell_status_linked_title))",
    "Text(x, textAlign = TextAlign.Start)",
    "Box(contentAlignment = Alignment.TopStart) {}",
    "Row(horizontalArrangement = Arrangement.End) {}",
    "Modifier.padding(start = 4.dp)",
    "Modifier.offset(x = 4.dp)",
]
EXTRA_PASSING = [
    '// Text("Linked") and TextAlign.Left in a line comment',
    '/* AbsoluteAlignment.TopLeft and Modifier.absolutePadding(left = 4.dp) in a block comment */',
    "/** KDoc: Arrangement.Absolute.Left, Text(\"x\") */",
    "CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {}",
    "Box(contentAlignment = Alignment.CenterStart) {}",
    'val s = "TextAlign.Right is only text here"',
]
assert len(FAILING) == len(PATTERNS) == len(PASSING)


def strip_comments(src):
    """The source with comments blanked (newlines kept, so line numbers stay); string literals are kept."""
    out, i, n, depth = [], 0, len(src), 0
    in_str = None  # '"', '"""' or "'"
    while i < n:
        c = src[i]
        if depth:
            if src.startswith("/*", i):
                depth += 1; out.append("  "); i += 2
            elif src.startswith("*/", i):
                depth -= 1; out.append("  "); i += 2
            else:
                out.append("\n" if c == "\n" else " "); i += 1
            continue
        if in_str:
            if in_str != '"""' and c == "\\":
                out.append(src[i:i + 2]); i += 2
            elif src.startswith(in_str, i):
                out.append(in_str); i += len(in_str); in_str = None
            else:
                out.append(c); i += 1
            continue
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif src.startswith("/*", i):
            depth = 1; out.append("  "); i += 2
        elif src.startswith('"""', i):
            in_str = '"""'; out.append('"""'); i += 3
        elif c in "\"'":
            in_str = c; out.append(c); i += 1
        else:
            out.append(c); i += 1
    return "".join(out)


def strip_strings(code):
    """Blank the contents of string literals in comment-free code (for the RTL tokens, which are code only)."""
    return re.sub(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"', lambda m: re.sub(r"[^\n]", " ", m.group(0)), code)


def findings(root):
    out = []
    files = sorted({p for g in SCOPE for p in root.glob(g)})
    for path in files:
        code = strip_comments(path.read_text(encoding="utf-8"))
        bare = strip_strings(code)
        for number, (line, bare_line) in enumerate(zip(code.split("\n"), bare.split("\n")), 1):
            for cls, pattern, why in PATTERNS:
                text = line if cls == "literal_text" else bare_line
                if pattern.search(text):
                    out.append((cls, f"{path.relative_to(root)}:{number}: {why}: {line.strip()}"))
    return files, out


def self_test(real_root):
    ok = True
    with tempfile.TemporaryDirectory() as tmp:
        base = pathlib.Path(tmp)
        target = base / KOTLIN / "shell" / "Fixture.kt"
        target.parent.mkdir(parents=True)
        for (cls, _, _), bad, good in zip(PATTERNS, FAILING, PASSING):
            target.write_text(f"package x\n\nfun f() {{\n    {bad}\n}}\n", encoding="utf-8")
            got = {c for c, _ in findings(base)[1]}
            if got != {cls}:
                print(f"SELF-TEST FAIL: {bad!r} gave {sorted(got)}, expected [{cls!r}]"); ok = False
            target.write_text(f"package x\n\nfun f() {{\n    {good}\n}}\n", encoding="utf-8")
            got = findings(base)[1]
            if got:
                print(f"SELF-TEST FAIL: {good!r} gave {got}, expected nothing"); ok = False
        for good in EXTRA_PASSING:
            target.write_text(f"package x\n\nfun f() {{\n    {good}\n}}\n", encoding="utf-8")
            got = findings(base)[1]
            if got:
                print(f"SELF-TEST FAIL: {good!r} gave {got}, expected nothing"); ok = False
        # The scope: a file outside it is not read, ui/theme only for Shell*.kt.
        target.write_text('package x\nfun f() { Text("Linked") }\n', encoding="utf-8")
        for rel, read in [("ui/theme/ShellExtra.kt", True), ("ui/theme/Other.kt", False), ("ui/Other.kt", False),
                          ("ui/components/Deep/Pill.kt", True)]:
            p = base / KOTLIN / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text('package x\nfun g() { Text("Linked") }\n', encoding="utf-8")
            hit = any(rel in msg for _, msg in findings(base)[1])
            if hit != read:
                print(f"SELF-TEST FAIL: {rel} {'not ' if read else ''}checked"); ok = False
            p.unlink()
    files, real = findings(real_root)
    if not files:
        print("SELF-TEST FAIL: no shell file found in the real tree"); ok = False
    if real:
        print(f"SELF-TEST FAIL: the real tree has {len(real)} findings"); ok = False
    print(f"self-test: {len(PATTERNS)} patterns, {len(FAILING)} failing and {len(PASSING) + len(EXTRA_PASSING)} passing "
          f"fixture lines, scope, real tree ({len(files)} files): {'pass' if ok else 'FAIL'}")
    return ok


root = pathlib.Path(sys.argv[1]).resolve()
if sys.argv[2] == "true":
    sys.exit(0 if self_test(root) else 1)
files, found = findings(root)
for cls, msg in found:
    print(f"FAIL [{cls}] {msg}")
print(f"shell UI: {len(files)} files, {len(found)} findings")
if not files:
    print("FAIL [scope] no shell file found")
    sys.exit(1)
sys.exit(1 if found else 0)
PY
exit "$rc"
