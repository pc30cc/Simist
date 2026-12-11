#!/usr/bin/env bash
# Shell-UI lint (D17, owner decision D21; docs/product/D17-UI-PLAN.md section 5 "RTL", docs/product/COPY-RULES.md
# section 10). Step U6: the gateway's Compose shell (gateway/shell/**, gateway/ui/components/**,
# gateway/ui/theme/Shell*.kt under apps/android/app/src/main/kotlin/com/example/simcompanion, and the call-audio
# route's screens gateway/callaudio/** under app/src/productSelfadb/kotlin/com/example/simcompanion, WS-SELFADB S5-d).
# Outside comments it fails on:
#   - a literal text passed to a call that shows text: any argument of `Text(`, of the shell's own components
#     (ShellButton, SectionHeader, StatusLabel, ShellRow, UnavailableRow, BodyText, ShellPage, TopBarIcon since D37's
#     Material 3 shell; PrimaryGradientButton, SecondaryButton, StatusPill, SetupStepChip, CardTitle, Fact of the D21
#     preview stay listed) or a `contentDescription =` that is a string literal, positional or named, on one line or
#     spread over several (`Text(\n    "…",`): every shell text comes from the string tables;
#   - a colour that is not a token: `Color(0x…)`, `Color.White` and the other named colours (Transparent and
#     Unspecified are allowed) or `.copy(alpha = <number>)` outside ui/theme/ShellColors.kt, the mirror of
#     packages/design/tokens.json (ShellColorsTest checks the contrast of the tokens only);
#   - left/right instead of start/end: `TextAlign.Left|Right`, `AbsoluteAlignment.`, `Arrangement.Absolute.`,
#     `absolutePadding(`, `absoluteOffset(`;
#   - case: a case change in code (`.uppercase()`, `.lowercase()`, `.titlecase()`, their `Char` forms, `.capitalize()`,
#     `.toUpperCase()`, `.toLowerCase()`, `.replaceFirstChar {`): shell texts keep their table's case (docs/l10n/STYLE.md
#     section 1, Turkish İ/ı; review L10N-R2-2);
#   - stored: `getSharedPreferences`, `getDefaultSharedPreferences`, `PreferenceManager`, `preferencesDataStore`,
#     `openFileOutput`: the shell adds no stored data, its state is memory only (review SEC-R2-2).
# Allowed: TextAlign.Start/End, Alignment.CenterStart and the other start/end alignments, Arrangement.Start/End,
# padding(start = …), and `LocalLayoutDirection provides LayoutDirection.Ltr` around the QR, numbers and codes.
# Step U7: the iPhone's SwiftUI shell (apps/ios/App/SimCompanion/Shell/**). Outside comments it fails on:
#   - literal_text: a string literal shown as text: a positional argument, or a `verbatim:`, `prompt:`, `value:`,
#     `title:`, `message:` or `label:` argument, of Text, Label, Button, Toggle, Section, NavigationLink, Picker,
#     LabeledContent, Menu, TextField, SecureField, ContentUnavailableView, Link, GroupBox, DisclosureGroup, Stepper or
#     the shell's components, or of .navigationTitle, .accessibilityLabel/Hint/Value, .help, .badge, .searchable,
#     .confirmationDialog, .alert (Image(systemName:) and other labels are allowed);
#   - rtl: the members `.left`/`.right` and the labels `left:`/`right:` in code (UIKit alignment, edges, insets; SwiftUI
#     has no left or right), and SF Symbols named "chevron.left/right…" or "arrow.left/right…" (chevron.forward and
#     arrow.backward mirror by themselves; phone.arrow.down.left and phone.arrow.up.right are semantic and allowed);
#   - glass: glassEffect, GlassEffectContainer, .glass/.glassProminent, tabBarMinimizeBehavior or
#     backgroundExtensionEffect outside the then-branch of `if #available(iOS 26…)` or a declaration marked
#     `@available(iOS 26…)` (Liquid Glass on the navigation layer only, never on iOS 17–25);
#   - debug_only: `CompanionLinkService`, `LiveShellSource` or `LiveLinkStatus` outside an `#if DEBUG` region (the live
#     link session exists only in debug builds; the shell views compile into Release);
#   - demo: PhoneCenter, CommandClient, CallController, LocalNotifier, CompanionLinkService, LinkSessionModel or
#     CallScreenPresenter named in the sample phone's code (Shell/Demo/** and Sources/SimCompanionShell/Demo*.swift):
#     the sample phone has no command path; step U11 adds the live call screen (InCallView, ShellCallPresenter), CallKit
#     (CallKit and every CX… type), sound and the audio session (every AV… name: AVFoundation, AVFAudio, AVKit,
#     AVAudioSession, AVAudioPlayer, AVAudioEngine, AVPlayer, …; MediaPlayer and every MP… type; AudioToolbox,
#     AudioServices…, SystemSoundID, playInputClick), notifications (UserNotifications and every UN… type) and log
#     writers (DiagnosticsLog, NSLog, os_log, os_signpost, Logger, OSLog, onLog, standardError, `import os`, print(,
#     debugPrint(, dump(, fputs(): the sample call preview is a picture in the app only, which rings nothing, plays
#     nothing and writes no log line. A name check only: it sees what a file names, not what the types it calls do;
#     the self-test requires every alternative of the pattern to be the only one a failing fixture hits;
#   - case: `.uppercased()` and the other case changes, `.textCase(.uppercase)`, `.lineLimit(1)` (no upper-casing,
#     Turkish İ/ı; texts wrap and never truncate);
#   - colour: named colours (`Color.white`, `.white` as an argument, …), `Color(red:…)` and the other component
#     initialisers, `UIColor`, outside Shell/Design/ShellTheme.swift, the only place that turns tokens into colours;
#   - banner: a view that covers the whole shell above its bars (the guided tour's `TourSpotlight`, whose scrim would
#     dim the sample banner and swallow its Exit) used without `.sheetSampleBanner(` chained right after its call
#     (review HC2-4; COPY-RULES.md section 6: the sample banner is in every frame of the sample phone);
#   - stored: `UserDefaults`, `@AppStorage`, `@SceneStorage`, `NSUbiquitousKeyValueStore`: the shell adds no stored
#     data, its state is memory only (review SEC-R2-2; the app's root reads launch arguments outside this scope);
#   - appearance: a forced light or dark look (`.preferredColorScheme(.dark|.light)`, `.environment(\.colorScheme,
#     .dark|.light)`, `.toolbarColorScheme(.dark|.light…)`): the shell follows the iPhone's appearance setting (owner
#     decision D36), except the sample call picture (Shell/Demo/SampleCallPreview.swift), dark as a call screen is.
# `--self-test` writes a failing and a passing fixture for every pattern of both scopes (multi-line calls and the
# shell's components included) into a temporary tree and requires the check to fail on each failing one and on no
# passing one, then checks the real tree. The real tree needs at least one file in one of the two scopes: each
# platform's branch carries its own shell until the integration merge.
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
# The call-audio route's screens (WS-SELFADB S5-d) live in the product channels' own source set, under the same rules.
PRODUCT = "apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway"
SCOPE = [f"{KOTLIN}/shell/**/*.kt", f"{KOTLIN}/ui/components/**/*.kt", f"{KOTLIN}/ui/theme/Shell*.kt",
         f"{PRODUCT}/callaudio/**/*.kt"]

# Calls whose arguments are shown or read out as text: Compose's Text and the shell's own components (their String
# parameters are titles, labels, reasons and descriptions). QrCard is left out: its text is the pairing payload.
TEXT_CALLS = ["Text", "PrimaryGradientButton", "SecondaryButton", "StatusPill", "ShellRow", "UnavailableRow", "BodyText",
              "SetupStepChip", "ShellPage", "TopBarIcon", "CardTitle", "Fact", "ShellButton", "SectionHeader",
              "StatusLabel"]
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
    ("case", re.compile(r"\.(?:(?:uppercase|lowercase|titlecase)(?:Char)?|capitalize|decapitalize|toUpperCase|toLowerCase"
                        r"|replaceFirstChar)\s*[({]"),
     "a case change in code: write the case in the string (docs/l10n/STYLE.md section 1; Turkish İ/ı)"),
    ("stored", re.compile(r"\b(?:getSharedPreferences|getDefaultSharedPreferences|PreferenceManager|preferencesDataStore"
                          r"|openFileOutput)\b"),
     "stored data: the shell keeps its state in memory only (review SEC-R2-2)"),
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
    "val name = locale.getDisplayName(locale).replaceFirstChar { c -> c.titlecase(locale) }",
    "val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)",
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
    "val name = locale.getDisplayName(locale)",
    "ShellRefusals.value = after",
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
    'ShellButton("Next", onNext)',
    'ShellButton(\n        text = "Forget this iPhone",\n        onClick = forget,\n        style = ShellButtonStyle.DESTRUCTIVE,\n    )',
    'SectionHeader("SIM cards")',
    'StatusLabel("Not yet", StatusTone.ATTENTION)',
    'ShellRow(title = "Battery", shapes = shapes, icon = R.drawable.ic_shell_battery)',
    'UnavailableRow(stringResource(R.string.shell_sim_needs_access), "Allow phone access", shapes)',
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
    'ShellButton(stringResource(R.string.shell_next), onNext, enabled = GatewaySetupFlow.canContinue(step, facts.setup))',
    'StatusLabel(stringResource(row.state.label), StatusTone.of(row.state))',
    'ShellRow(title = name, shapes = shapes, icon = R.drawable.ic_shell_sim, supporting = row.carrier)',
    'fun ShellButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {}',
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


def kotlin_findings(root):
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


def kotlin_self_test():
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
        # The product channels' call-audio screens are read; the rest of that source set is not.
        for rel, read in [("callaudio/Page.kt", True), ("media/Port.kt", False)]:
            p = base / PRODUCT / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text('package x\nfun g() { Text("Linked") }\n', encoding="utf-8")
            hit = any(rel in msg for _, msg in findings(base)[1])
            if hit != read:
                print(f"SELF-TEST FAIL: {PRODUCT}/{rel} {'not ' if read else ''}checked"); ok = False
            p.unlink()
    failing = len(FAILING) + len(LITERAL_FAILING) + 1
    passing = len(PASSING) + len(LITERAL_PASSING) + len(EXTRA_PASSING) + 1
    print(f"self-test (compose): {len(PATTERNS) + 1} patterns, {failing} failing and {passing} passing fixtures, scope: "
          f"{'pass' if ok else 'FAIL'}")
    return ok


# ---- Step U7: the iPhone's SwiftUI shell ----------------------------------------------------------------------------

IOS_SHELL = "apps/ios/App/SimCompanion/Shell"
SWIFT_SCOPE = [f"{IOS_SHELL}/**/*.swift"]
# The sample phone's code: no command path (D17-UI-PLAN.md section 4, rule 6).
DEMO_SCOPE = [f"{IOS_SHELL}/Demo/**/*.swift", "apps/ios/Sources/SimCompanionShell/Demo*.swift"]
THEME_FILE = f"{IOS_SHELL}/Design/ShellTheme.swift"
# The one shell file that may force an appearance: the sample call picture is dark, as the iPhone's call screen is (D36).
APPEARANCE_FILE = f"{IOS_SHELL}/Demo/SampleCallPreview.swift"
# Views drawn over the whole shell, bars included: each use must chain `.sheetSampleBanner(` right after its call.
COVERING_VIEWS = ["TourSpotlight"]
COVERING_CALL = re.compile(r"(?<![\w.])(?:" + "|".join(COVERING_VIEWS) + r")\s*\(")
SAMPLE_BANNER_NEXT = re.compile(r"\s*\.sheetSampleBanner\(")

# Calls whose string arguments are shown or read out: SwiftUI views and modifiers, and the shell's own components.
SWIFT_TEXT_CALLS = ["Text", "Label", "Button", "Toggle", "Section", "NavigationLink", "Picker", "LabeledContent", "Menu",
                    "TextField", "SecureField", "ContentUnavailableView", "Link", "GroupBox", "DisclosureGroup", "Stepper",
                    "PrimaryGradientButton", "SecondaryButton", "StatusPill", "UnavailableRow", "SetupStepChip",
                    "SampleBannerView", "SettingsRow"]
SWIFT_TEXT_MODIFIERS = ["navigationTitle", "accessibilityLabel", "accessibilityHint", "accessibilityValue", "help",
                        "badge", "searchable", "confirmationDialog", "alert"]
SWIFT_TEXT_CALL = re.compile(r"(?<![\w.])(?:" + "|".join(SWIFT_TEXT_CALLS) + r")\s*\(|\.(?:"
                             + "|".join(SWIFT_TEXT_MODIFIERS) + r")\s*\(")
# Argument labels whose string is shown (positional arguments always are).
SHOWN_LABELS = {"verbatim", "prompt", "value", "title", "message", "label"}
SWIFT_NAMED = re.compile(r"\s*([A-Za-z_]\w*)\s*:(?!:)\s*")
NAMED_COLOURS = "white|black|red|green|blue|gray|grey|yellow|orange|pink|purple|cyan|mint|teal|indigo|brown"

# Patterns matched line by line on code without comments and string contents.
SWIFT_PATTERNS = [
    ("rtl", re.compile(r"\.(?:left|right)\b"), ".left/.right: use .leading/.trailing"),
    ("rtl", re.compile(r"\b(?:left|right)\s*:(?!:)"), "a left:/right: argument: use leading/trailing"),
    ("case", re.compile(r"\.(?:uppercased|lowercased|capitalized|localizedUppercase|localizedCapitalized)\b"),
     "a case change: shell texts keep their table's case (Turkish İ/ı)"),
    ("case", re.compile(r"\.textCase\(\s*\.(?:uppercase|lowercase)\s*\)"), "textCase: shell texts keep their table's case"),
    ("case", re.compile(r"\.lineLimit\(\s*1\s*\)"), "lineLimit(1): shell texts wrap, never truncate"),
    ("colour", re.compile(r"\bColor\.(?:" + NAMED_COLOURS + r")\b"), "a named colour: use a ShellTheme token"),
    ("colour", re.compile(r"[(,:]\s*\.(?:" + NAMED_COLOURS + r")\b(?!\s*\()"), "a named colour: use a ShellTheme token"),
    ("colour", re.compile(r"\bColor\(\s*(?:red\s*:|white\s*:|hue\s*:|uiColor\s*:|\.sRGB\b|\.displayP3\b|#colorLiteral)"),
     "a colour from components: use a ShellTheme token"),
    ("colour", re.compile(r"\bUIColor\b"), "UIColor: use a ShellTheme token"),
    ("stored", re.compile(r"\bUserDefaults\b|@(?:AppStorage|SceneStorage)\b|\bNSUbiquitousKeyValueStore\b"),
     "stored data: the shell keeps its state in memory only (review SEC-R2-2)"),
    ("appearance", re.compile(r"\.(?:preferredColorScheme|toolbarColorScheme)\(\s*\.(?:dark|light)\b"
                              r"|\\\.colorScheme\s*,\s*\.(?:dark|light)\b"),
     "a forced light or dark look: the shell follows the iPhone's appearance setting (owner decision D36)"),
]
# On comment-free code with strings kept: SF Symbols that point left or right instead of following the layout.
SF_DIRECTION = re.compile(r"\"(?:chevron|arrow)\.(?:left|right)\b")
GLASS = re.compile(r"\.glassEffect\w*\(|\bGlassEffectContainer\b|\.glass(?:Prominent)?\b|\.tabBarMinimizeBehavior\(|"
                   r"\.backgroundExtensionEffect\(")
AVAILABLE_26 = re.compile(r"(\bif\s+|\belse\s+if\s+|,\s*)#available\(\s*iOS\s+(\d+)|@available\(\s*iOS\s+(\d+)")
DEBUG_ONLY = re.compile(r"\b(?:CompanionLinkService|LiveShellSource|LiveLinkStatus)\b")
# The sample phone's code may name none of these (class demo; see the header). One regular expression per alternative,
# each with its own boundaries; a family (CX…, AV…, MP…, UN…, AudioServices…) is one alternative.
DEMO_ALTERNATIVES = [
    # The live phone and its command path.
    r"\bPhoneCenter\b", r"\bCommandClient\b", r"\bCallController\b", r"\bLocalNotifier\b", r"\bCompanionLinkService\b",
    r"\bLinkSessionModel\b",
    # The live call screens.
    r"\bCallScreenPresenter\b", r"\bInCallView\b", r"\bShellCallPresenter\b",
    # CallKit.
    r"\bCallKit\b", r"\bCX[A-Z][A-Za-z]*\b",
    # Sound and the audio session: AVFoundation, AVFAudio, AVKit and their types; MediaPlayer; AudioToolbox.
    r"\bAV[A-Z][A-Za-z]*\b", r"\bMediaPlayer\b", r"\bMP[A-Z][a-z][A-Za-z]*\b", r"\bAudioToolbox\b",
    r"\bAudioServices[A-Za-z]*\b", r"\bSystemSoundID\b", r"\bplayInputClick\b",
    # Notifications (UN… types; UNRECOGNIZED, a protobuf enum case, is not one).
    r"\bUserNotifications\b", r"\bUN[A-Z][a-z][A-Za-z]*\b",
    # Log writers: the app's diagnostics log, unified logging, the command client's log callback, standard output.
    r"\bDiagnosticsLog\b", r"\bNSLog\b", r"\bos_log\b", r"\bos_signpost\b", r"\bLogger\b", r"\bOSLog\b", r"\bonLog\b",
    r"\bstandardError\b", r"\bimport\s+os\b", r"\bprint\s*\(", r"\bdebugPrint\s*\(", r"\bdump\s*\(", r"\bfputs\s*\(",
]
DEMO_NAMES = re.compile("|".join(DEMO_ALTERNATIVES))

# The sample phone's code naming a live path, the live call screen, CallKit, sound, notifications or a log writer:
# (file, line); each must give one demo finding, and the same file without the line none. Every alternative above
# must be the only one that some line here hits, so dropping any of them from the pattern fails the self-test.
DEMO_FAILING = [
    (f"{IOS_SHELL}/Demo/Fixture.swift", "let p: PhoneCenter? = nil"),
    ("apps/ios/Sources/SimCompanionShell/DemoFixture.swift", "let k = CommandClient.self"),
    (f"{IOS_SHELL}/Demo/Deep/Calls.swift", "let c = CallController()"),
    ("apps/ios/Sources/SimCompanionShell/DemoFixture.swift", "let n = LocalNotifier()"),
    ("apps/ios/Sources/SimCompanionShell/DemoFixture.swift", "let s = CompanionLinkService.shared"),
    (f"{IOS_SHELL}/Demo/Fixture.swift", "@State private var link = LinkSessionModel()"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "content.modifier(CallScreenPresenter(phone: phone))"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "InCallView(phone: phone)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "content.modifier(ShellCallPresenter(phone: phone))"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import CallKit"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let provider = CXProvider(configuration: configuration)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let controller = CXCallController()"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import AVFoundation"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import AVFAudio"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import AVKit"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "try AVAudioSession.sharedInstance().setActive(true)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let player = try AVAudioPlayer(data: ring)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let engine = AVAudioEngine()"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let player = AVPlayer(url: url)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import MediaPlayer"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let volume = MPVolumeView()"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "import AudioToolbox"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "AudioServicesPlaySystemSound(1005)"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "let tone: SystemSoundID = 1005"),
    (f"{IOS_SHELL}/Demo/SampleCall.swift", "UIDevice.current.playInputClick()"),
    ("apps/ios/Sources/SimCompanionShell/DemoCallFixture.swift", "import UserNotifications"),
    ("apps/ios/Sources/SimCompanionShell/DemoCallFixture.swift", "UNUserNotificationCenter.current().add(request)"),
    (f"{IOS_SHELL}/Demo/Log.swift", 'DiagnosticsLog.write(facts, trigger: "demo")'),
    (f"{IOS_SHELL}/Demo/Log.swift", 'NSLog("sample")'),
    (f"{IOS_SHELL}/Demo/Log.swift", 'os_log("sample")'),
    (f"{IOS_SHELL}/Demo/Log.swift", 'os_signpost(.event, log: log, name: "sample")'),
    (f"{IOS_SHELL}/Demo/Log.swift", 'private let log = Logger(subsystem: "s", category: "c")'),
    (f"{IOS_SHELL}/Demo/Log.swift", 'let log = OSLog(subsystem: "s", category: "c")'),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", 'let client = Client(onLog: { _ in })'),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", "FileHandle.standardError.write(data)"),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", "import os"),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", 'print("LK1 CMD sample")'),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", "debugPrint(call)"),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", "dump(call)"),
    ("apps/ios/Sources/SimCompanionShell/DemoLog.swift", 'fputs("sample", stderr)'),
]
# Lines the sample phone may contain: near names that are none of the above.
DEMO_PASSING = [
    "case UNRECOGNIZED(Int)",
    "let level = MPEGLevel.high",
    "let printer = Printer(); printer.printed = true",
    "let shown = model.callLog.isEmpty",
    "let reprint = blueprint(x)",
    "import SwiftUI",
]

# Failing fixtures: (class, code); each must give that class and no other.
SWIFT_FAILING = [
    ("banner", "TourSpotlight(model: model)"),
    ("rtl", "label.textAlignment = .left"),
    ("rtl", "let insets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)"),
    ("rtl", 'Image(systemName: "chevron.left")'),
    ("rtl", 'Label { Text(shell: .actionCall) } icon: { Image(systemName: "arrow.right.circle") }'),
    ("case", "Text(verbatim: title.uppercased())"),
    ("case", "Text(shell: .tabCalls).textCase(.uppercase)"),
    ("case", "Text(shell: .previewNote).lineLimit(1)"),
    ("colour", ".foregroundStyle(Color.white)"),
    ("colour", ".foregroundStyle(.white)"),
    ("colour", ".background(Color(red: 0.1, green: 0.2, blue: 0.3))"),
    ("colour", "let tint = UIColor.systemGreen"),
    ("stored", "UserDefaults.standard.set(true, forKey: key)"),
    ("stored", "@AppStorage(key) private var seen = false"),
    ("appearance", "content.preferredColorScheme(.dark)"),
    ("appearance", "content.environment(\\.colorScheme, .dark)"),
    ("appearance", ".toolbarColorScheme(.light, for: .navigationBar, .tabBar)"),
    ("glass", "content.glassEffect(.regular, in: .capsule)"),
    ("glass", "GlassEffectContainer { content }"),
    ("glass", "button.buttonStyle(.glass)"),
    ("glass", "tabs.tabBarMinimizeBehavior(.onScrollDown)"),
    ("glass", "if #available(iOS 26.0, *) {\n        a\n    } else {\n        b.glassEffect()\n    }"),
    ("glass", "if #available(iOS 18.0, *) {\n        c.buttonStyle(.glassProminent)\n    }"),
    ("debug_only", "let session = CompanionLinkService.shared.session"),
    ("debug_only", "let source = LiveShellSource(session: s)"),
    ("debug_only", "let link = LiveLinkStatus.shared"),
    ("debug_only", "#if DEBUG\n    let a = 1\n    #else\n    let s = CompanionLinkService.shared\n    #endif"),
    ("debug_only", "#if !DEBUG\n    let s = LiveShellSource.self\n    #endif"),
]
SWIFT_PASSING = [
    "TourSpotlight(model: model)\n        .sheetSampleBanner(model) { model.skipTour() } // over the scrim",
    "static var tourSeen = false",
    "private struct TourSpotlight: View {}",
    ".padding(.leading, 8)",
    ".environment(\\.layoutDirection, .leftToRight)",
    "let direction: LayoutDirection = isRTL ? .rightToLeft : .leftToRight",
    'Image(systemName: "chevron.forward")',
    'Image(systemName: "arrow.backward")',
    'Image(systemName: "phone.arrow.down.left")',
    'Image(systemName: "phone.arrow.up.right")',
    ".frame(maxWidth: .infinity, alignment: .trailing)",
    "Text(shell: .previewNote).lineLimit(3)",
    "@Environment(\\.colorScheme) private var scheme",
    ".preferredColorScheme(nil)",
    ".textCase(nil)",
    ".foregroundStyle(ShellTheme.textPrimary)",
    ".background(Color.clear)",
    ".foregroundStyle(.secondary)",
    "let c = Color(shell: ShellTokens.Text.primary)",
    "if #available(iOS 26.0, *) {\n        content.glassEffect(.regular.interactive(), in: .circle)\n    } else {\n"
    "        content.background(.ultraThinMaterial, in: Circle())\n    }",
    "if #available(iOS 26.0, *) {\n        GlassEffectContainer { button.glassEffect(.regular, in: .circle) }\n    }",
    "@available(iOS 26.0, *)\n    func glassy(_ v: some View) -> some View {\n        v.buttonStyle(.glass).tabBarMinimizeBehavior(.onScrollDown)\n    }",
    "#if DEBUG\n    let session = CompanionLinkService.shared.session\n    #endif",
    "#if DEBUG\n    let a = 1\n    #else\n    let b = 2\n    #endif\n    #if DEBUG\n    let s = LiveShellSource(session: x)\n    #endif",
    "// CompanionLinkService, LiveShellSource, .glassEffect(), Color.white, .left and Text(\"x\") in a comment",
    "/* UIColor.red, \"chevron.left\", .uppercased() and .lineLimit(1) in a /* nested */ block comment */",
]
# Literal texts: each must give exactly one literal_text finding (every call shape the shell could use).
SWIFT_LITERAL_FAILING = [
    'Text("Linked")',
    'Text(verbatim: "Linked")',
    'Label("Calls", systemImage: "phone.fill")',
    'Button("Pair now") { pair() }',
    'Text(\n        "Linked to your Android phone"\n    )',
    'Toggle("Previews", isOn: $on)',
    'Section("Developer") { row }',
    'LabeledContent(title, value: "Not yet")',
    'TextField("Number", text: $number)',
    'ContentUnavailableView("No calls", systemImage: "phone")',
    '.navigationTitle("Calls")',
    '.accessibilityLabel("Keypad")',
    '.badge("New")',
    '.searchable(text: $query, prompt: "Search")',
    '.confirmationDialog("Forget this phone?", isPresented: $shown) {}',
    '.alert("Not sent", isPresented: $shown) {}',
    'Text("Hello \\(name ? "a" : "b")")',
    'Text(#"raw "text""#)',
    'Text("""\n        Multi-line\n        """)',
]
SWIFT_LITERAL_PASSING = [
    "Text(shell: .statusLinked)",
    "Text(verbatim: text)",
    'Label { Text(shell: .tabCalls) } icon: { Image(systemName: "phone.fill") }',
    "Text(LocalizedStringKey(key.rawValue), tableName: ShellKey.table)",
    ".navigationTitle(Text(shell: tab.title))",
    "Button { open() } label: { Text(shell: .previewOpenShell) }",
    "LabeledContent { Text(shell: .pillWorks) } label: { Text(shell: .featureCallHistory) }",
    "Text(count, format: .number)",
    '.accessibilityIdentifier("shell.calls")',
    'let s = "Text(\\"not a call\\") and .navigationTitle(\\"x\\") inside a string"',
    'let t = "\\(Text("nested"))"',
    "func StatusPill(word: ShellKey, tone: StatusTone) {}",
    'Image(systemName: "sparkles").accessibilityHidden(true)',
]


def raw_string_start(code, i):
    """The number of #s if a raw string literal (#", ##", …) starts at [i], else 0."""
    m = re.match(r'#+"', code[i:i + 16])
    return len(m.group(0)) - 1 if m else 0


def swift_string_end(code, i):
    """The offset just past the Swift string literal at [i] ("…", \"\"\"…\"\"\" or a #-raw form). Interpolations, with the
    strings nested in them, are skipped over; an unterminated single-line literal ends at the line's end."""
    n = len(code)
    hashes = raw_string_start(code, i)
    j = i + hashes
    multi = code.startswith('"""', j)
    close = ('"""' if multi else '"') + "#" * hashes
    j += 3 if multi else 1
    escape = "\\" + "#" * hashes
    while j < n:
        if code.startswith(escape, j):
            k = j + len(escape)
            if k < n and code[k] == "(":
                j = swift_parens_end(code, k)
            else:
                j = k + 1
            continue
        if code.startswith(close, j):
            return j + len(close)
        if not multi and code[j] == "\n":
            return j
        j += 1
    return n


def swift_parens_end(code, k):
    """The offset just past the `)` that closes the `(` at [k], strings inside skipped."""
    depth, j, n = 0, k, len(code)
    while j < n:
        c = code[j]
        if c == '"' or (c == "#" and raw_string_start(code, j)):
            j = swift_string_end(code, j)
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return n


def swift_strip_comments(src):
    """Swift source with comments blanked (newlines kept; block comments nest); string literals are kept."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c == '"' or (c == "#" and raw_string_start(src, i)):
            j = swift_string_end(src, i)
            out.append(src[i:j]); i = j
        elif src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif src.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith("/*", j):
                    depth += 1; j += 2
                elif src.startswith("*/", j):
                    depth -= 1; j += 2
                else:
                    j += 1
            out.append(re.sub(r"[^\n]", " ", src[i:j])); i = j
        else:
            out.append(c); i += 1
    return "".join(out)


def swift_strip_strings(code):
    """Comment-free Swift code with the contents of string literals blanked (quotes and newlines kept)."""
    out, i, n = [], 0, len(code)
    while i < n:
        c = code[i]
        if c == '"' or (c == "#" and raw_string_start(code, i)):
            j = swift_string_end(code, i)
            out.append(re.sub(r"[^\n]", " ", code[i:j])); i = j
        else:
            out.append(c); i += 1
    return "".join(out)


def swift_call_arguments(code, open_paren):
    """The top-level arguments of the call whose `(` is at [open_paren], as (start offset, text) pairs."""
    args, depth, i, start, n = [], 0, open_paren + 1, open_paren + 1, len(code)
    while i < n:
        c = code[i]
        if c == '"' or (c == "#" and raw_string_start(code, i)):
            i = swift_string_end(code, i)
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


def swift_literal_texts(code, bare):
    """Offsets of string literals shown as text (see the header) in comment-free code; calls are found in [bare]."""
    hits = set()
    for m in SWIFT_TEXT_CALL.finditer(bare):
        for start, arg in swift_call_arguments(code, m.end() - 1):
            named = SWIFT_NAMED.match(arg)
            if named and named.group(1) not in SHOWN_LABELS:
                continue
            value_at = named.end() if named else len(arg) - len(arg.lstrip())
            if arg[value_at:value_at + 1] == '"' or (arg[value_at:value_at + 1] == "#" and raw_string_start(arg, value_at)):
                hits.add(start + value_at)
    return sorted(hits)


def brace_block_end(bare, open_brace):
    """The offset of the `}` that closes the `{` at [open_brace] (comment- and string-free code)."""
    depth = 0
    for j in range(open_brace, len(bare)):
        if bare[j] == "{":
            depth += 1
        elif bare[j] == "}":
            depth -= 1
            if depth == 0:
                return j
    return len(bare)


def glass_regions(bare):
    """(start, end) spans where iOS 26 is available: the then-branch of `if #available(iOS 26…)` (also as a later
    condition of the if) and the body of a declaration marked `@available(iOS 26…)`."""
    spans = []
    for m in AVAILABLE_26.finditer(bare):
        version = int(m.group(2) or m.group(3))
        if version < 26:
            continue
        brace = bare.find("{", m.end())
        if brace < 0:
            continue
        spans.append((brace, brace_block_end(bare, brace)))
    return spans


def debug_lines(bare_lines):
    """For each line, whether it sits inside an `#if DEBUG` (or `#else` of `#if !DEBUG`) region."""
    stack, out = [], []  # stack of [condition, in_else]
    for line in bare_lines:
        s = line.strip()
        if re.match(r"#if\b", s):
            stack.append([s[3:].strip(), False]); out.append(False); continue
        if re.match(r"#elseif\b", s) and stack:
            stack[-1] = [s[7:].strip(), False]; out.append(False); continue
        if re.match(r"#else\b", s) and stack:
            stack[-1][1] = True; out.append(False); continue
        if re.match(r"#endif\b", s) and stack:
            stack.pop(); out.append(False); continue
        out.append(any((cond == "DEBUG" and not in_else) or (cond == "!DEBUG" and in_else) for cond, in_else in stack))
    return out


def swift_findings(root):
    out = []
    shell = {p for g in SWIFT_SCOPE for p in root.glob(g)}
    demo = {p for g in DEMO_SCOPE for p in root.glob(g)}
    files = sorted(shell | demo)
    for path in files:
        rel = path.relative_to(root)
        code = swift_strip_comments(path.read_text(encoding="utf-8"))
        bare = swift_strip_strings(code)
        lines, bare_lines = code.split("\n"), bare.split("\n")

        def at(offset):
            number = bare.count("\n", 0, offset) + 1
            return number, lines[number - 1].strip()

        if path in demo:
            for number, (line, bare_line) in enumerate(zip(lines, bare_lines), 1):
                m = DEMO_NAMES.search(bare_line)
                if m:
                    out.append(("demo", f"{rel}:{number}: {m.group(0)} in the sample phone's code (no command path, "
                                        f"call screen, CallKit, sound, notification or log writer): {line.strip()}"))
        if path not in shell:
            continue
        for offset in swift_literal_texts(code, bare):
            number, line = at(offset)
            out.append(("literal_text", f"{rel}:{number}: a literal text: use a ShellKey (Text(shell:)): {line}"))
        regions = glass_regions(bare)
        for m in GLASS.finditer(bare):
            if not any(a < m.start() < b for a, b in regions):
                number, line = at(m.start())
                out.append(("glass", f"{rel}:{number}: {m.group(0)} outside an iOS 26 availability block: {line}"))
        theme_file = path.as_posix().endswith(THEME_FILE)
        appearance_file = path.as_posix().endswith(APPEARANCE_FILE)
        debug = debug_lines(bare_lines)
        for number, (line, bare_line) in enumerate(zip(lines, bare_lines), 1):
            for cls, pattern, why in SWIFT_PATTERNS:
                if cls == "colour" and theme_file:
                    continue
                if cls == "appearance" and appearance_file:
                    continue
                if pattern.search(bare_line):
                    out.append((cls, f"{rel}:{number}: {why}: {line.strip()}"))
            if SF_DIRECTION.search(line):
                out.append(("rtl", f"{rel}:{number}: a left/right SF Symbol: use chevron.forward/arrow.backward: "
                                   f"{line.strip()}"))
            if not debug[number - 1] and DEBUG_ONLY.search(bare_line):
                out.append(("debug_only", f"{rel}:{number}: the live link session outside #if DEBUG: {line.strip()}"))
        for m in COVERING_CALL.finditer(bare):
            end = swift_parens_end(bare, m.end() - 1)
            if not SAMPLE_BANNER_NEXT.match(bare, end):
                number, line = at(m.start())
                out.append(("banner", f"{rel}:{number}: drawn over the whole shell without .sheetSampleBanner( right "
                                      f"after it (the sample banner in every frame): {line}"))
    return files, out


def swift_self_test():
    ok = True
    wrap = "import SwiftUI\n\nfunc f() {{\n    {}\n}}\n"
    with tempfile.TemporaryDirectory() as tmp:
        base = pathlib.Path(tmp)
        target = base / IOS_SHELL / "Fixture.swift"
        target.parent.mkdir(parents=True)
        for cls, bad in SWIFT_FAILING:
            target.write_text(wrap.format(bad), encoding="utf-8")
            got = {c for c, _ in swift_findings(base)[1]}
            if got != {cls}:
                print(f"SELF-TEST FAIL (swift): {bad!r} gave {sorted(got)}, expected [{cls!r}]"); ok = False
        for bad in SWIFT_LITERAL_FAILING:
            target.write_text(wrap.format(bad), encoding="utf-8")
            got = [c for c, _ in swift_findings(base)[1]]
            if got != ["literal_text"]:
                print(f"SELF-TEST FAIL (swift): {bad!r} gave {got}, expected ['literal_text']"); ok = False
        # The line a multi-line literal is reported on is the literal's own line.
        target.write_text('import SwiftUI\n\nfunc f() {\n    Text(\n        "Linked"\n    )\n}\n', encoding="utf-8")
        got = swift_findings(base)[1]
        if len(got) != 1 or ":5: " not in got[0][1]:
            print(f"SELF-TEST FAIL (swift): a multi-line Text gave {got}, expected one finding on line 5"); ok = False
        for good in SWIFT_PASSING + SWIFT_LITERAL_PASSING:
            target.write_text(wrap.format(good), encoding="utf-8")
            got = swift_findings(base)[1]
            if got:
                print(f"SELF-TEST FAIL (swift): {good!r} gave {got}, expected nothing"); ok = False
        # Colours from components only in the theme file.
        theme = base / THEME_FILE
        theme.parent.mkdir(parents=True, exist_ok=True)
        theme.write_text("import SwiftUI\nlet a = Color(red: 1, green: 1, blue: 1)\nlet b = Color.white\n", encoding="utf-8")
        target.write_text("import SwiftUI\n", encoding="utf-8")
        got = swift_findings(base)[1]
        if got:
            print(f"SELF-TEST FAIL (swift): ShellTheme.swift gave {got}, expected nothing"); ok = False
        theme.unlink()
        # A forced appearance only in the sample call picture.
        picture = base / APPEARANCE_FILE
        picture.parent.mkdir(parents=True, exist_ok=True)
        picture.write_text("import SwiftUI\nfunc f(_ v: some View) -> some View { v.preferredColorScheme(.dark) }\n",
                           encoding="utf-8")
        got = swift_findings(base)[1]
        if got:
            print(f"SELF-TEST FAIL (swift): SampleCallPreview.swift gave {got}, expected nothing"); ok = False
        picture.unlink()
        # The sample phone's code names no live path; the rest of the shell may.
        target.write_text("import SwiftUI\nlet p: PhoneCenter? = nil\n", encoding="utf-8")
        if swift_findings(base)[1]:
            print("SELF-TEST FAIL (swift): PhoneCenter outside the sample phone's code was reported"); ok = False
        for rel, line in DEMO_FAILING:
            p = base / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(f"import Foundation\n// PhoneCenter in a comment is fine\n{line}\n", encoding="utf-8")
            got = [c for c, _ in swift_findings(base)[1]]
            if got != ["demo"]:
                print(f"SELF-TEST FAIL (swift): {rel}: {line!r} gave {got}, expected ['demo']"); ok = False
            p.write_text("import Foundation\n// PhoneCenter, CommandClient in a comment\n"
                         "let s = DemoShellSource(nowMs: 0, text: { $0.rawValue })\n", encoding="utf-8")
            if swift_findings(base)[1]:
                print(f"SELF-TEST FAIL (swift): {rel}: a clean sample-phone file was reported"); ok = False
            p.unlink()
        demo_file = base / IOS_SHELL / "Demo" / "Near.swift"
        demo_file.parent.mkdir(parents=True, exist_ok=True)
        for line in DEMO_PASSING:
            demo_file.write_text(f"import Foundation\n{line}\n", encoding="utf-8")
            got = swift_findings(base)[1]
            if got:
                print(f"SELF-TEST FAIL (swift): {line!r} in the sample phone gave {got}, expected nothing"); ok = False
        demo_file.unlink()
        # Every alternative is needed: some failing line is hit by it and by no other one.
        bare_failing = [swift_strip_strings(swift_strip_comments(line)) for _, line in DEMO_FAILING]
        for i, alternative in enumerate(DEMO_ALTERNATIVES):
            others = re.compile("|".join(a for j, a in enumerate(DEMO_ALTERNATIVES) if j != i))
            if not any(re.search(alternative, b) and not others.search(b) for b in bare_failing):
                print(f"SELF-TEST FAIL (swift): no failing line hits only {alternative!r}"); ok = False
        # The scope: the shell and its subfolders only; outside them nothing but Demo*.swift (demo class only).
        target.write_text("import SwiftUI\n", encoding="utf-8")
        for rel, read in [(f"{IOS_SHELL}/Design/Deep/Pill.swift", True), ("apps/ios/App/SimCompanion/Calls/Other.swift", False),
                          ("apps/ios/Sources/SimCompanionShell/DemoText.swift", False),
                          ("apps/ios/Sources/SimCompanionShell/Other.swift", False)]:
            p = base / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text('import SwiftUI\nfunc g() { Text("Linked").lineLimit(1) }\n', encoding="utf-8")
            hit = any(rel in msg for _, msg in swift_findings(base)[1])
            if hit != read:
                print(f"SELF-TEST FAIL (swift): {rel} {'not ' if read else ''}checked"); ok = False
            p.unlink()
    failing = len(SWIFT_FAILING) + len(SWIFT_LITERAL_FAILING) + 1 + len(DEMO_FAILING)
    passing = len(SWIFT_PASSING) + len(SWIFT_LITERAL_PASSING) + 1 + 1 + 1 + len(DEMO_FAILING) + len(DEMO_PASSING)
    print(f"self-test (swift): {len(SWIFT_PATTERNS) + 5} patterns ({len(DEMO_ALTERNATIVES)} demo alternatives, each "
          f"needed), {failing} failing and {passing} passing fixtures, scope: {'pass' if ok else 'FAIL'}")
    return ok


def findings(root):
    """Both scopes: the gateway's Compose shell and the iPhone's SwiftUI shell."""
    kotlin_files, kotlin_found = kotlin_findings(root)
    swift_files, swift_found = swift_findings(root)
    return kotlin_files + swift_files, kotlin_found + swift_found


def self_test(real_root):
    ok = kotlin_self_test()
    ok = swift_self_test() and ok
    kotlin_files, _ = kotlin_findings(real_root)
    swift_files, _ = swift_findings(real_root)
    files, real = findings(real_root)
    if not files:
        print("SELF-TEST FAIL: no shell file found in the real tree"); ok = False
    for cls, msg in real:
        print(f"SELF-TEST FAIL: the real tree: [{cls}] {msg}"); ok = False
    print(f"self-test: real tree ({len(kotlin_files)} Compose and {len(swift_files)} SwiftUI files, {len(real)} findings): "
          f"{'pass' if ok else 'FAIL'}")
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
