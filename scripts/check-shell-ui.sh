#!/usr/bin/env bash
# Shell-UI lint (D17, owner decision D21; docs/product/D17-UI-PLAN.md section 5 "RTL", docs/product/COPY-RULES.md
# section 10). Step U6: the gateway's Compose shell (gateway/shell/**, gateway/ui/components/**,
# gateway/ui/theme/Shell*.kt under apps/android/app/src/main/kotlin/com/example/simcompanion). Outside comments it fails
# on:
#   - a literal text passed to a call that shows text: any argument of `Text(`, of the shell's own components
#     (PrimaryGradientButton, SecondaryButton, StatusPill, ShellRow, UnavailableRow, BodyText, SetupStepChip, ShellPage,
#     TopBarIcon, CardTitle, Fact) or a `contentDescription =` that is a string literal, positional or named, on one
#     line or spread over several (`Text(\n    "…",`): every shell text comes from the string tables;
#   - a colour that is not a token: `Color(0x…)`, `Color.White` and the other named colours (Transparent and
#     Unspecified are allowed) or `.copy(alpha = <number>)` outside ui/theme/ShellColors.kt, the mirror of
#     packages/design/tokens.json (ShellColorsTest checks the contrast of the tokens only);
#   - left/right instead of start/end: `TextAlign.Left|Right`, `AbsoluteAlignment.`, `Arrangement.Absolute.`,
#     `absolutePadding(`, `absoluteOffset(`.
# Allowed: TextAlign.Start/End, Alignment.CenterStart and the other start/end alignments, Arrangement.Start/End,
# padding(start = …), and `LocalLayoutDirection provides LayoutDirection.Ltr` around the QR, numbers and codes.
# Step U7 adds the SwiftUI scope. `--self-test` writes a failing and a passing fixture for every pattern (multi-line
# calls and the shell's components included) into a temporary tree and requires the check to fail on each failing one
# and on no passing one, then checks the real tree.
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

# Calls whose arguments are shown or read out as text: Compose's Text and the shell's own components (their String
# parameters are titles, labels, reasons and descriptions). QrCard is left out: its text is the pairing payload.
TEXT_CALLS = ["Text", "PrimaryGradientButton", "SecondaryButton", "StatusPill", "ShellRow", "UnavailableRow", "BodyText",
              "SetupStepChip", "ShellPage", "TopBarIcon", "CardTitle", "Fact"]
TEXT_CALL = re.compile(r"(?<![\w.])(" + "|".join(TEXT_CALLS) + r")\s*\(")
NAMED = re.compile(r"\s*[A-Za-z_]\w*\s*=(?!=)\s*")
LITERAL_DESCRIPTION = re.compile(r"\bcontentDescription\s*=(?!=)")
COLOURS_FILE = "ui/theme/ShellColors.kt"

# Patterns matched line by line on code without comments and strings (the literal-text and colour checks are below).
PATTERNS = [
    ("colour", re.compile(r"\bColor\(\s*0[xX]"), "a colour literal: use a ShellColors token"),
    ("colour", re.compile(r"\bColor\.(?:White|Black|Red|Green|Blue|Gray|Yellow|Cyan|Magenta|DarkGray|LightGray)\b"),
     "a named colour: use a ShellColors token"),
    ("colour", re.compile(r"\.copy\(\s*alpha\s*=\s*[0-9.]"), "a literal opacity: use a ShellDimens token"),
    ("rtl", re.compile(r"\bTextAlign\.(?:Left|Right)\b"), "TextAlign.Left/Right: use Start/End"),
    ("rtl", re.compile(r"\bAbsoluteAlignment\."), "AbsoluteAlignment: use the start/end alignments"),
    ("rtl", re.compile(r"\bArrangement\.Absolute\."), "Arrangement.Absolute: use Arrangement.Start/End"),
    ("rtl", re.compile(r"\babsolutePadding\("), "absolutePadding: use padding(start = …, end = …)"),
    ("rtl", re.compile(r"\babsoluteOffset\("), "absoluteOffset: use offset"),
]

# One failing and one passing fixture per pattern (same order as PATTERNS), plus comment and allowed-construct lines.
FAILING = [
    "Box(Modifier.background(Color(0xFF123456)))",
    "Box(Modifier.background(Color.White))",
    "Box(Modifier.background(ShellColors.CardTint.copy(alpha = 0.12f)))",
    "Text(x, textAlign = TextAlign.Left)",
    "Box(contentAlignment = AbsoluteAlignment.TopLeft) {}",
    "Row(horizontalArrangement = Arrangement.Absolute.Right) {}",
    "Modifier.absolutePadding(left = 4.dp)",
    "Modifier.absoluteOffset(x = 4.dp)",
]
PASSING = [
    "Box(Modifier.background(ShellColors.TonalFill))",
    "Box(Modifier.background(Color.Transparent))",
    'Box(Modifier.background(ShellColors.CardTint.copy(alpha = ShellDimens.of("card.tint_opacity"))))',
    "Text(x, textAlign = TextAlign.Start)",
    "Box(contentAlignment = Alignment.TopStart) {}",
    "Row(horizontalArrangement = Arrangement.End) {}",
    "Modifier.padding(start = 4.dp)",
    "Modifier.offset(x = 4.dp)",
]
# Literal texts: each must give exactly one literal_text finding (every call shape the shell uses).
LITERAL_FAILING = [
    'Text("Linked")',
    'Text(text = "Linked")',
    'Text(\n        "Linked to your iPhone",\n        style = MaterialTheme.typography.titleLarge,\n    )',
    'Text(\n        text =\n            "Linked",\n    )',
    'Text(stringResource(R.string.shell_status_linked_title), Modifier.semantics { contentDescription = "Linked" })',
    'PrimaryGradientButton("Pair an iPhone", onClick)',
    'SecondaryButton(\n        "Forget",\n        onClick,\n        destructive = true,\n    )',
    'StatusPill("Linked", PillTone.SUCCESS)',
    'ShellRow(R.drawable.ic_shell_sim, ShellColors.TileSim, "SIM cards", onClick = {})',
    'UnavailableRow(title = stringResource(R.string.shell_sim_needs_access), reason = "Not yet")',
    'BodyText("Keep this phone charging")',
    'ShellPage(title = "Home", onBack = null) {}',
    'TopBarIcon(R.drawable.ic_shell_settings, "Settings", onSettings)',
    'Icon(painterResource(R.drawable.ic_shell_qr), contentDescription = "Pairing code")',
]
LITERAL_PASSING = [
    "Text(stringResource(R.string.shell_status_linked_title))",
    "Text(\n        stringResource(R.string.shell_feature_testing_note),\n        modifier = Modifier.weight(1f),\n    )",
    'Text(stringResource(R.string.shell_sim_slot, 2), Modifier.testTag("sim"))',
    'val s = "Text(\\"not a call\\") and contentDescription = \\"x\\" inside a string"',
    'PrimaryGradientButton(stringResource(action.label), { onAction(action) })',
    'StatusPill(stringResource(R.string.shell_iphone_paired), PillTone.SUCCESS)',
    'Icon(painterResource(icon), contentDescription = null, tint = tone.color)',
    'fun StatusPill(text: String, tone: PillTone, modifier: Modifier = Modifier) {}',
    'QrCard(ui.qrText)',
    'val description = stringResource(R.string.shell_qr_description)',
    'Text(name, style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary)',
]
EXTRA_PASSING = [
    '// Text("Linked") and TextAlign.Left in a line comment',
    '/* AbsoluteAlignment.TopLeft and Modifier.absolutePadding(left = 4.dp) in a block comment */',
    "/** KDoc: Arrangement.Absolute.Left, Text(\"x\"), Color.White, copy(alpha = 0.1f) */",
    "CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {}",
    "Box(contentAlignment = Alignment.CenterStart) {}",
    'val s = "TextAlign.Right is only text here, and Color.White too"',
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


def call_arguments(code, open_paren):
    """The top-level arguments of the call whose `(` is at [open_paren], as (start offset, text) pairs; strings, nested
    calls, lambdas and brackets are skipped over (code without comments, string literals kept)."""
    args, depth, i, start, n = [], 0, open_paren + 1, open_paren + 1, len(code)
    while i < n:
        if code.startswith('"""', i):
            j = code.find('"""', i + 3)
            i = n if j < 0 else j + 3
            continue
        c = code[i]
        if c == '"' or c == "'":
            i += 1
            while i < n and code[i] != c and code[i] != "\n":
                i += 2 if code[i] == "\\" else 1
            i += 1
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                args.append((start, code[start:i]))
                return args
            depth -= 1
        elif c == "," and depth == 0:
            args.append((start, code[start:i]))
            start = i + 1
        i += 1
    return args


def literal_texts(code, bare):
    """Offsets of the string literals passed as an argument of a text call, or as a contentDescription, in comment-free
    code (the whole file, so a call spread over several lines is read as one). Calls are found in [bare] (the same code
    with string contents blanked, same offsets), so a call written inside a string is not one."""
    hits = set()
    for m in TEXT_CALL.finditer(bare):
        for start, arg in call_arguments(code, m.end() - 1):
            named = NAMED.match(arg)
            value_at = named.end() if named else len(arg) - len(arg.lstrip())
            if arg[value_at:value_at + 1] == '"':
                hits.add(start + value_at)
    for m in LITERAL_DESCRIPTION.finditer(bare):
        at = m.end() + len(code[m.end():]) - len(code[m.end():].lstrip())
        if code[at:at + 1] == '"':
            hits.add(at)
    return sorted(hits)


def findings(root):
    out = []
    files = sorted({p for g in SCOPE for p in root.glob(g)})
    for path in files:
        rel = path.relative_to(root)
        code = strip_comments(path.read_text(encoding="utf-8"))
        bare = strip_strings(code)
        lines = code.split("\n")
        for offset in literal_texts(code, bare):
            number = code.count("\n", 0, offset) + 1
            out.append(("literal_text", f"{rel}:{number}: a literal text: use a string resource: {lines[number - 1].strip()}"))
        colours_file = path.as_posix().endswith(f"{KOTLIN}/{COLOURS_FILE}")
        for number, (line, bare_line) in enumerate(zip(lines, bare.split("\n")), 1):
            for cls, pattern, why in PATTERNS:
                if cls == "colour" and colours_file:
                    continue
                if pattern.search(bare_line):
                    out.append((cls, f"{rel}:{number}: {why}: {line.strip()}"))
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
        for bad in LITERAL_FAILING:
            target.write_text(f"package x\n\nfun f() {{\n    {bad}\n}}\n", encoding="utf-8")
            got = [c for c, _ in findings(base)[1]]
            if got != ["literal_text"]:
                print(f"SELF-TEST FAIL: {bad!r} gave {got}, expected ['literal_text']"); ok = False
        # The line a multi-line literal is reported on is the literal's own line.
        target.write_text('package x\n\nfun f() {\n    Text(\n        "Linked",\n    )\n}\n', encoding="utf-8")
        got = findings(base)[1]
        if len(got) != 1 or ":5: " not in got[0][1]:
            print(f"SELF-TEST FAIL: a multi-line Text gave {got}, expected one finding on line 5"); ok = False
        for good in LITERAL_PASSING + EXTRA_PASSING:
            target.write_text(f"package x\n\nfun f() {{\n    {good}\n}}\n", encoding="utf-8")
            got = findings(base)[1]
            if got:
                print(f"SELF-TEST FAIL: {good!r} gave {got}, expected nothing"); ok = False
        # Colour literals are allowed in the token mirror only.
        colours = base / KOTLIN / COLOURS_FILE
        colours.parent.mkdir(parents=True, exist_ok=True)
        colours.write_text("package x\nobject ShellColors { val TextPrimary = Color(0xFFF4F5FB); val W = Color.White }\n",
                           encoding="utf-8")
        target.write_text("package x\n", encoding="utf-8")
        got = findings(base)[1]
        if got:
            print(f"SELF-TEST FAIL: ShellColors.kt gave {got}, expected nothing"); ok = False
        colours.unlink()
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
    failing = len(FAILING) + len(LITERAL_FAILING) + 1
    passing = len(PASSING) + len(LITERAL_PASSING) + len(EXTRA_PASSING) + 1
    print(f"self-test: {len(PATTERNS) + 1} patterns, {failing} failing and {passing} passing fixtures, scope, real tree "
          f"({len(files)} files): {'pass' if ok else 'FAIL'}")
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
