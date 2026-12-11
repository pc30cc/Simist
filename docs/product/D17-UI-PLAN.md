# D17 product UI: development preview plan (D21)

Status: **DOCUMENTED** (step U0, 2026-12-06). This file is the plan. At the commit that adds it, none of the new UI is
implemented: no shell code, no string tables, no tokens file. Work happens on branch `claude/ws-u-ui` and is not merged
to `main`. Progress and real results are recorded by the integration lead in `docs/TEST_RESULTS.md` and
`docs/STATE.md`, not here.

Companion documents:
- `docs/product/COPY-RULES.md`: what the new screens may and may not say.
- `docs/product/DEV-UI-CONTRACT.md`: the development screens, scripts and evidence that must keep working unchanged.
- `docs/l10n/GLOSSARY.md`, `docs/l10n/STYLE.md`, `docs/l10n/REVIEW.md`: our terms, writing rules per language, and
  the translation review ledger.

## 1. Decision and scope (D21)
The owner wrote on 2026-12-06, while the phones stayed connected for the B9 re-run (verbatim, as recorded in
`docs/DECISIONS.md` D21):

> «الان میرم بیرون برگشتم بقیه تست هاشو انجام میدیم . تو میتونی روی UI کار کنی تا من برگردم طبق چیزهایی که بهت داده بودم»

(I am going out; when I am back we do the rest of the tests; you can work on the UI until I return, according to what I
gave you.) "What I gave you" is the D17 request of 2026-12-04: the reference screenshots and the feature and language
list in `docs/BACKLOG.md` ("Product design and features (D17)").

D21 reads this narrowly:

| | What | Where it is recorded |
|---|---|---|
| **Allowed now** | A development-quality product UI per D17 (look, screens, the seven languages with RTL; four since owner decision D34: en, ar, fa, tr) in **debug builds only**, next to the development screens. The development screens stay unchanged and stay the default on every plain or script launch. Host tests and CI builds only. | DECISIONS D21 (1); GATES G1 `forbidden_dependent_tasks` |
| **Since D42 (2026-12-11, branch `claude/selfadb-probe` only)** | In the product channel builds (direct, googleplay, bazaar, myket; debug and release) this shell is the app: its alias is the only launcher and the development screens are not in those builds (WS-SELFADB S6, `src/product/AndroidManifest.xml`). Development builds are unchanged. Host builds, tests and CI only: nothing installed, signed, uploaded or merged into `main`; the shell's preview note stays, and the final UI and store text stay behind their gate. | DECISIONS D42; CALL-AUDIO-2 §6 "S6 as built" |
| **Still behind its gate** | The final or release UI and store text: spec §07 Phase F, BACKLOG E01–E03 and C05. | DECISIONS D21 (2); BACKLOG E01–E03 note |
| **Still forbidden** | Full-calling copy while G2-MEDIA is open. Any secure-link claim to outside users (RA-001 limits the `snow` acceptance to development and internal testing). | DECISIONS D21 (2), D19 (3); CLAUDE.md |
| **Order** | The owner's remaining device tests (B13, the B9 restore, the battery run) come first when he is back. Nothing of this UI is installed on a phone or merged to `main` before those runs and his agreement. | DECISIONS D21 (3) |
| **Honesty** | A feature that does not work yet shows an honest state or is left out. Translations are drafts marked for native review until a person reviews them. | DECISIONS D21 (4) |

## 2. Shape of the work
- **Additive only.** In debug builds the development UI stays the default and stays byte-identical. In app source and
  view code, exactly two changes reach existing content:
  - iOS: `apps/ios/App/SimCompanion/SimCompanionApp.swift` gets an in-memory root switch and one appended tab, tag 3
    "Preview". It is the only existing file under `apps/ios/App/` and `apps/ios/Sources/` that is edited.
  - Android: the merged manifest of the `developmentDebug` variant gains a non-exported `ShellActivity`, a static app
    shortcut and `android:localeConfig`, all declared in a new `src/developmentDebug/AndroidManifest.xml`.
    `src/main/AndroidManifest.xml` is not edited.
- **Existing build, tooling and records files that later steps edit.** These edits only add something (a target, a
  dependency, a resource, a CI step, a check after the build, new mutation entries). None changes what an existing line
  does, and the anchors in `DEV-UI-CONTRACT.md` section 2 stay as they are:

  | File | Step | What is added |
  |---|---|---|
  | `apps/ios/Package.swift` | U2 | library product and target `SimCompanionShell`, test target `SimCompanionShellTests` |
  | `apps/ios/project.yml` | U7, U10 | the `SimCompanionShell` dependency (U7); THIRD_PARTY_NOTICES as a resource (U10) |
  | `.github/workflows/ci.yml` | U1, U7 | `scripts/test-ui.sh` in the host job (U1); the Release compile step and a longer iOS job timeout (U7) |
  | `scripts/mutation-smoke.sh` | U1–U7 | new suite functions and entries; the 446 existing entries stay unchanged |
  | `scripts/build-ios.sh` | U7, U10 | checks after the build: display name, the lproj folders (U7), THIRD_PARTY_NOTICES in the app (U10) |
  | `apps/android/app/build.gradle.kts` | U6 | copy THIRD_PARTY_NOTICES into generated assets |
  | `THIRD_PARTY_NOTICES` | U6 | the Material Symbols Apache-2.0 entry, only if those glyphs are imported |
  | `docs/CI.md` | U12 | the note that CI takes no UI screenshots (owner decision D28, 2026-12-07) |
  | `docs/TEST_RESULTS.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/PRIVACY_DATA_MAP.md`, `docs/kb-fa/` | U13 | records, written by the integration lead |

  Everything else the steps add is a new file. The U14 items edit protected or anchored files and are not started
  without the owner's decision and their own review.
- **iOS.** A new SwiftPM target `SimCompanionShell` holds the logic as pure value types tested on Linux: which surface
  opens, link status, recovery status with an injected clock, feature availability, the "What works today" table, the
  Android phone card, the setup flow, issue keys, emergency routing, list presenters, demo data, the tour and the key
  registry. The SwiftUI views are thin and live in `App/SimCompanion/Shell/`. They use the system `TabView`. The root
  is replaced, never overlaid, so exactly one call presenter is mounted: the development `CallScreenPresenter` (attached
  in `LinkSessionView`) on the development surface, the shell's own `ShellCallPresenter` on the product surface (section
  5, return-to-call banner).
- **Android.** `ShellActivity` is not exported, has its own task affinity, is portrait, reads no `sc_*` extra and has
  no LAUNCHER category. It opens from a static shortcut on the existing launcher icon, so `MainActivity` stays the only
  launcher entry and `getLaunchIntentForPackage` still resolves to it. A new `QrCard` draws the already-internal
  `qrBitmap()` with its own FLAG_SECURE and keep-screen-on. `PairingCard.kt` is not edited.
- **Entry points.** iPhone: the "Preview" tab, or the DEBUG launch argument `-sc_ui product` (or `-sc_ui_demo YES`)
  when no script argument is present. Android: long-press the launcher icon and pick the shortcut. Leaving the shell
  goes back to the LK1 session tab on the iPhone (tab 1) and to `MainActivity` with no extras on Android.
- **Any script launch shows the development surface.** `AppSurface.initial` returns the product surface only for
  `-sc_ui product` or `-sc_ui_demo YES`, and forces the development surface whenever any argument the scripts use is
  present (`sc_link_mode`, `sc_lab_tools`, `sc_pairing_scan`, `sc_pairing_unpair`, `sc_link_unauthenticated`,
  `sc_replay_probe_after_pongs`, `sc_session_max_age_ms`, `sc_l2cap_probe_echo`, `sc_l2cap_probe_stale`,
  `sc_noise_static`, `sc_noise_peer`, `sc_noise_psk`, `sc_pairing_qr`, `sc_pairing_autoconfirm`, and since the merge
  of main's D22 work `sc_lab_media`, the lab media route, and since the merge of main 257be67 `sc_start_delay_probe`,
  the ADR-0009 start-delay probe, which runs no link session). Linux tests (U2) scan `scripts/mac/*.sh` for every `-sc_*`
  token and `apps/ios/App` for every `forKey: "sc_…"` read, and require each in that list. The choice is never
  persisted.
- **No new log lines.** The shell writes no `LK1`, `LT1` or `DIAG1` line of its own. Pairing from the shell goes through
  the same calls as the development screens, so the logged pairing transitions are the same.

## 3. Status ceiling
Only these status words are used for this work, and only after the step that earns them has really run:

| Part | Highest status it can reach without the owner (not reached at this commit) | Earned by |
|---|---|---|
| Docs (U0) | DOCUMENTED | this commit |
| `SimCompanionShell` logic (U2, U3) | AUTOMATED_TEST_VERIFIED (host) | `swift test` on Linux in the container and in the CI host job; `swift test` on the CI macOS job |
| Android shell models and screens (U5, U6) | AUTOMATED_TEST_VERIFIED (host) | Robolectric/JVM tests in the container and the CI Android job |
| String tables (U4, U5) | IMPLEMENTED; translations DRAFT_NEEDS_NATIVE_REVIEW, fa ACCEPTED_BY_OWNER (D28, 2026-12-07; checked in use) | `check-l10n.py`, catalogue tests; a person's review for each language |
| iOS views (U7–U11) | BUILD_VERIFIED (CI) | the CI simulator Debug build plus the new unsigned Release compile, on a pushed commit |

Nothing here is DEVICE_VERIFIED. U15 (with the owner, after his device tests and his go-ahead) is observation only and
is never G1 or G2 evidence. Simulator screenshots (U12) are a design-review set, never evidence of function; CI takes
none (owner decision D28, 2026-12-07), and the script that makes them is a local Mac tool (`docs/CI.md`).

## 4. Honesty rules
1. Every feature shows real data only when the gateway's catalogue serves it (`DeviceStatus.features`, built by
   `CommandRouter.features()` on the gateway). Otherwise it shows one honest reason with one action, or it is left out.
2. "Linked" on the iPhone comes from `CommandClient.connected`, which is true only for an authenticated session of the
   stored pairing (`CommandClient.swift`: `connected = authenticated && minor >= …`; `LinkSessionModel.swift`: commands
   only when the active keyring is the stored pairing's). It does not come from READY plus PAIRED and not from the
   private `sessionAuthenticated`. On the gateway, "Linked" needs READY plus auth PAIRED.
3. The word "encrypted" is not used in status copy until the owner answers (RA-001). The default is "Linked" with
   "Using your saved pairing". One known exception is recorded and not changed here: the gateway's ongoing
   foreground-service notification keeps its development text "Authenticated, encrypted Bluetooth link for the paired
   iPhone. Tap to open." (`link_notification_text_paired` in `values/strings.xml`, and its Persian twin). It shows
   whenever the gateway is paired, also while the shell is open. The file is protected (`DEV-UI-CONTRACT.md` section 2)
   and the text is pinned by mutations PG19, PG20, PG27, PG28 and `LinkNotificationTextTest`. Its product wording waits
   for the RA-001 owner question (section 14, question 3) and is listed as later in section 10.
4. Call audio on the iPhone is always "Not yet" while G2-MEDIA is open, pinned by tests on both platforms
   (`ShellFeature`, `ReleaseFacts`, `ShellAvailability`).
5. Everything that has not run on a phone is labelled "In testing" (spec §21: "If an intended feature is unverified,
   say so explicitly"). When a G2 state changes, the "What works today" table and its pinned tests change in the same
   commit.
6. Demo data and demo actions never reach `CommandClient`, `PhoneCenter`, CallKit, notifications or logs. The sample
   phone has no command path, its data stays in its own memory-only store, and a sample banner is on every tab and
   sheet (spec §21: "Use mock content only in design/test modes with visible labeling").
   The live link keeps running underneath while the sample phone is shown: `CompanionLinkService` starts at process
   start whatever surface is shown; the one `.onChange(of: scenePhase)` hook keeps writing `DIAG1 … trigger=app-active`
   and `LK1 app front …` (`DEV-UI-CONTRACT.md` section 8); real message notifications and real incoming calls (CallKit)
   still arrive. They are live, not sample data.
   On a live call the sample phone gives way: the shell's `ShellCallPresenter` is mounted on the live shell's root
   only and is bound to the live `PhoneCenter`. When a live call is shown (`PhoneCenter.screenCall != nil` or
   `dialingNumber != nil`) while the sample phone is open, the shell leaves the sample phone first, so the real call
   screen and its return banner never sit under the sample banner. The sample call preview is refused while a live call
   exists. This rule is a pure function in `SimCompanionShell` with a Linux test (U3, next to `DemoShellSource`). It
   was planned for U11 and is wired in U7 (review finding R4), because U7 already opens the sample phone.
7. Gaps are stated, not hidden: copying starts by itself once linked (spec §17/§18 want a choice), notification
   previews show the message text (spec §15 wants private previews by default). Both stay as they are on the
   development screens and become owner-gated follow-ups (U14).
8. Copy follows `docs/product/COPY-RULES.md`: our own words, no full-calling copy, no HD or quality claims, no
   comparisons, nothing from the reference app.

## 5. Design tokens ("Nightglass")
> **Android, since owner decision D37:** the gateway shell no longer draws these tokens; it uses standard Material 3
> with the phone's dynamic colours, light or dark (`docs/product/ANDROID-MATERIAL-SHELL.md`). The Android lines of
> this section describe the D21 preview. The iPhone shell and `tokens.json` are unchanged.

Our own token set, used only for the product shells. The development screens keep their current system look.
`packages/design/tokens.json` (U2) becomes the single source, mirrored in `SimCompanionShell/ShellTokens.swift` and
`gateway/ui/theme/ShellColors.kt`; a Linux Swift test and a JVM test check both mirrors against the JSON and enforce
the contrast thresholds. If this table and the JSON ever differ, the JSON wins and this table is corrected.

**Appearance.** Dark only in this round (iOS `.preferredColorScheme(.dark)` on the shell root; Android `ShellTheme`
always dark, no dynamic colour). A light theme is an owner question. **Answered for the iPhone by owner decision D36
(2026-12-07):** the iPhone shell follows the iPhone's light or dark setting with the system's own colours, and its
calls and contacts screens are drawn as the iPhone's own apps draw theirs; the tokens below stay only where a colour
carries its own background (`docs/product/IOS-NATIVE-CALLS-CONTACTS.md`). Android is D37's.

**Colours** (the same hex on both platforms). Contrast ratios below were recomputed in the container for this document
(WCAG 2.x relative luminance) as the minimum over the three background stops, the three card tints, the solid card
fallback #1A1F3D, the flat background #0E1230 and the optional top glow.

| Role | Value | Minimum contrast |
|---|---|---|
| Background | vertical gradient #0B1026 → #151338 (at 0.55) → #261A52; optional glow #7B4FE0 at 18% centred at the top; flat #0E1230 under Reduce Transparency / Increase Contrast | — |
| Card surface | white at 7% over the background (#1C2135, #252446, #352A5E across the stops), 1 pt/dp stroke white at 10%; solid fallback #1A1F3D; stroke 20% under Increase Contrast | — |
| Text primary | #F4F5FB | 11.7:1 |
| Text secondary | #AEB3D1 | 6.2:1 |
| Text tertiary | #9AA2C4 | 5.1:1 |
| Accent text and links | #A99BFF | 5.4:1 |
| Primary button | gradient #4F5BD5 → #7B4FE0, white label; glow #7B4FE0 at 45%, radius 20, y 8 | 5.5:1 and 5.2:1 |
| Primary button, disabled | flat #3A3F66, label white at 60%, no glow | 4.8:1 |
| Status success / warning / danger / info | #3DDC97 / #FFC24B / #FF7A7A / #6CB2FF, always with a symbol and a word | 7.2 / 7.9 / 5.0 / 5.7:1 on cards |
| Sample banner | #FFC24B background, #1F1400 text | 11.3:1 |
| Return-to-call banner (the shell's own `ShellCallPresenter`) | #15803D, white text | 5.0:1 |
| QR | pure #FFFFFF plate, #000000 modules; never tinted, never on glass or the gradient, never mirrored | — |

The development `CallScreenPresenter` draws its return banner as white on `Color.green` (`InCallView.swift`): about
2.2:1 on #34C759 and 2.0:1 on the dark-mode #30D158, below the 4.5:1 text threshold. That file is protected, so the
banner is not restyled, and the product root never mounts that presenter. The shell writes its own
`ShellCallPresenter` (U7): a full-screen cover with the unchanged `InCallView(phone:)` and a #15803D banner with the
shell's own text. Exactly one presenter is mounted per surface (section 2).

Icon tiles (white glyph, at least 3:1): calls #1F9D60 (3.5), messages #3D7BF5 (3.9), contacts #D9741A (3.3), SIM
#12908F (3.9), privacy #8B5CF6 (4.2), help #D93D76 (4.3), alerts #D93B40 (4.5), settings #5B6478 (5.9).

Android Material 3 dark scheme: primary #A99BFF / onPrimary #1A1240 (7.3:1); primaryContainer #3B2F8F /
onPrimaryContainer #ECE8FF (8.8:1); secondary #AEB3D1; background #0B1026 / onBackground #F4F5FB; surface #151338,
surfaceContainer #1C2135, surfaceContainerHigh #252446; onSurface #F4F5FB, onSurfaceVariant #AEB3D1; outline #4A4F7A,
outlineVariant #2A2F55; error #FF7A7A / onError #2A0007 (7.6:1).

Thresholds the token tests enforce: text at least 4.5:1 on every background stop and card; glyphs on tiles at least
3:1; labels on buttons at least 4.5:1.

**Materials.** Liquid Glass only on the navigation layer, inside `if #available(iOS 26.0, *)`: the system tab bar
(floating, `.tabBarMinimizeBehavior(.onScrollDown)`), the round keypad button
(`.glassEffect(.regular.interactive(), in: .circle)` in a `GlassEffectContainer`), secondary buttons and toolbar items (`.buttonStyle(.glass)`) and the setup
step chip. Content cards are never glass; they use the tinted card surface on every iOS version. iOS 17–25: a
`.ultraThinMaterial` tab bar with a dark toolbar colour scheme, a material keypad button, transparent navigation bars.
Reduce Transparency swaps glass and materials for the solid fallbacks. Android: no blur, translucent containers,
tonal elevation 0, `enableEdgeToEdge(SystemBarStyle.dark(...))`, `Theme.SimCompanion.Shell` with windowBackground
#0B1026 so there is no white flash, a capsule primary button drawn with `Brush.horizontalGradient` and a coloured shadow.

**Typography.** System fonts, except Persian: both apps draw Persian in the bundled Vazirmatn 33.0.3 (SIL OFL 1.1; owner, 2026-12-08; Android `ShellType.fontFor`, iPhone `ShellTypeface`/`Font.shell`), at the same styles and sizes. iOS: Dynamic Type styles (largeTitle bold for screen titles,
title3 semibold for card titles, headline for rows, body, subheadline, footnote, caption2 semibold for pills); keypad
digits `.system(.largeTitle, design: .rounded).monospacedDigit()` scaled with `@ScaledMetric`; timers and counts
monospaced digits. Android: an M3 Typography override (headlineMedium 28/36 sp bold, titleLarge 22/28 semibold,
titleMedium 16/24 semibold, bodyLarge 16/24, bodyMedium 14/20, labelLarge 14/20 medium), system Roboto/Noto, line
height × 1.25 for ar/fa, usable up to 200% font scale (D37 replaced the override with Material's own scale; Urdu and
Chinese, with their Nastaliq and CJK notes, left with owner decision D34). Everywhere: no fixed text heights, no
`lineLimit(1)` on titles, no upper-casing (Turkish İ/ı).

**Spacing and shape.** 4-pt/4-dp grid (4, 8, 12, 16, 20, 24, 32). Screen margin 20, card padding 16, gap between cards
12, between sections 24. Rows at least 56. Touch targets at least 44 pt (iOS) and 48 dp (Android). Keypad keys 76
(scaled), keypad button 64. Cards radius 24 (continuous on iOS), inner blocks 16, icon tiles 32 pt square with radius 9,
buttons are capsules at least 52 high, QR plate radius 20 with 16 of white padding outside the QR's own 4-module quiet
zone. Sheets and dialogs use the system shapes.

**Components** (one name per platform; iOS in `App/SimCompanion/Shell/Design`, Android in `gateway/ui/components`):
ShellBackground, ShellCard, PrimaryGradientButton, SecondaryButton (glass on iOS 26, tonal on Android), IconTile,
ShellRow (tile, title, value, `chevron.forward`, which mirrors by itself), StatusPill (symbol and word),
SetupStepChip ("Setup 1 of 2", read as a value), LinkBanner with RecoveryView (one action per state), SampleBanner
("Sample phone · made-up data" with Exit; not dismissible in demo), UnavailableRow (info symbol and reason, never a
disabled toggle), EmptyState (styled `ContentUnavailableView`), Avatar (initials on a tile colour from a name hash),
FloatingKeypadButton, KeypadKey, LinkGraphic (two generic device outlines joined by a dotted line; on iOS animated only
while linked and when Reduce Motion is off; always static on the gateway), QrCard (Android; wraps `qrBitmap()`, at
least 280 dp, `FilterQuality.None`).

**Motion and haptics.** Short cross-fades and springs; Reduce Motion turns them into fades. iOS `.sensoryFeedback` on
pairing success and keypad taps, following the system setting.

**RTL (ar, fa).** Leading/trailing and start/end only. `scripts/check-shell-ui.sh` fails on the tokens below in
shell code, outside comments. Its `--self-test` has a failing and a passing fixture line for every pattern:
- Android, Compose (`gateway/shell/**`, `gateway/ui/components/**`, `gateway/ui/theme/Shell*.kt`; the script starts in
  U6 with this scope): `\bTextAlign\.(Left|Right)\b`, `\bAbsoluteAlignment\.`, `\bArrangement\.Absolute\.`,
  `\babsolutePadding\(`, `\babsoluteOffset\(`. Allowed: `TextAlign.Start` / `End`, `Alignment.CenterStart` and the
  other start/end alignments, `Arrangement.Start` / `End`, `padding(start = …)`, and
  `LocalLayoutDirection provides LayoutDirection.Ltr` around the QR, numbers and codes.
- iOS, SwiftUI and UIKit (`App/SimCompanion/Shell/**`; U7 adds this scope): in code outside string literals, the
  member tokens `\.(left|right)\b` (UIKit `NSTextAlignment`, `UIRectEdge`, content alignment and content mode; SwiftUI
  has no left or right alignment or edge) and the argument labels `\b(left|right)\s*:` (`UIEdgeInsets`); in SF Symbol
  names (`systemImage:` and `Image(systemName:)` literals) `"(chevron|arrow)\.(left|right)\b`, where
  `chevron.forward` and `arrow.backward` mirror by themselves. Allowed: `.leading`, `.trailing`,
  `.environment(\.layoutDirection, .leftToRight)` for numbers, codes and the keypad (the word boundary keeps
  `.leftToRight` and `.rightToLeft` out of the member pattern), the per-text `.rightToLeft : .leftToRight` choice for
  message bubbles (as `MessagesView.swift` does), and the semantic call-direction symbols `phone.arrow.down.left` and
  `phone.arrow.up.right`, which never flip.

The system mirrors navigation, swipe actions, chevrons, progress, the step chip and the order of the LinkGraphic. The
keypad button sits at the trailing corner. Never mirrored: the QR, the keypad grid,
phone numbers, USSD codes, one-time codes and the "To" field (an LTR environment in fields; LRI…PDI isolates, U+2066 /
U+2069, inside sentences, as `PhoneFormat` already does). Call-direction symbols are semantic and never flipped.
Message bubbles keep per-text direction (`MessageText.isRightToLeft`). Counts, times and dates use locale formatting;
phone numbers and codes use ASCII digits.

**Icons.** iOS: SF Symbols through the system API only (tabs `phone.fill`, `person.2.fill`, `message.fill`,
`gearshape.fill`; keypad `circle.grid.3x3.fill`; the Android phone is `smartphone`, never an iPhone glyph). Android:
about 16 Material Symbols Rounded glyphs as vector drawables `res/drawable/ic_shell_*.xml` (directional ones
`android:autoMirrored="true"`, Apache-2.0 notice in THIRD_PARTY_NOTICES and the licences screen, no icon font, no
dependency), or our own glyphs on the 24-dp grid if the source cannot be reached. No app icon, ringtones or sounds yet:
they wait for the brand decision (D01). The launcher icon stays the system default.

**Accessibility.** VoiceOver and TalkBack never read the QR text or one-time-code digits. Copying a code needs an
explicit tap and its accessibility label has no digits. The link status is a polite live region. The tour becomes a
paged sheet when VoiceOver runs.

## 6. Feature availability (what each feature shows)
Catalogue features are `SCv1_CatalogueFeature` / `CatalogueFeature` in `envelope.proto`. Today's gateway phone has one
SIM of carrier 1 in its only slot (`docs/GATES.md`, devices 2026-12-06), so a linked iPhone sees one SIM card. Which
features it serves depends on the permissions and the default phone app role granted on that phone
(`CommandRouter.features()`); no run of these screens has recorded that list yet (they have not run on a phone). With
nothing served (`features=[]`), every live tab shows "Not shared by your Android phone"; the sample phone shows the full
look.

| Feature (iPhone shell) | Shown with real data when | Otherwise | Label while served |
|---|---|---|---|
| Pairing and link | always | recovery state with one action (section 8) | Works while the app is open on both phones; in the background, locked or after a restart: In testing (section 7) |
| Read messages | `SMS_SYNC` served | "Not shared by your Android phone" + how to allow it there; "Not linked" when not linked | In testing |
| Send texts | `SMS_SEND` served | reason; compose button hidden | In testing |
| Call history | `CALL_LOG_SYNC` served | reason (EmptyState) | In testing |
| Contacts | `CONTACTS_SYNC` served | reason (EmptyState) | In testing |
| Place calls | `CALL_DIAL` served and linked | the disabled reason under the call button | In testing |
| Answer and end calls | `CALL_CONTROL` / `CALL_EVENTS` served (needs the gateway's default phone app role) | reason | In testing |
| USSD codes | `USSD` served (never today: no consent screen, `ussdConsent=false`) | "Not offered by your Android phone yet" | Not yet |
| Call audio on this iPhone | never while G2-MEDIA is open | "Not yet: you talk on the Android phone" | Not yet |
| Delete, mark read, edit messages | never (`SMS_MODIFY` is never served) | left out | — |

**No status yet is not "not shared".** Before the first `device_status` of the stored pairing arrives, and right after
"Delete copies from this iPhone" (section 8, Settings: Copied data), `CommandClient.deviceStatus` is nil. The shell
reads nil as a neutral "Checking with your Android phone" state, never as "Not shared by your Android phone" or "Your
Android phone reports no SIM card"; only a received status without the feature (or with no SIM) reads that way.
`PhoneCenter.serves(_:)` and `PhoneCenter.sims` treat nil like an empty status, so `LiveShellSource` reads
`commands.deviceStatus` itself, and `ShellFeature` takes the served features as an optional set so that nil is its own
state (Linux test, U2).

On the gateway, "What your iPhone can use" lists the same families from
`ServedFeatures.from(granted, holdsDialer, ussdConsent)`, a pure mirror of `CommandRouter.features()` with a parity test (U5). Each shows one of: shared, needs
permission (with Fix), needs the default phone app, or not offered yet (USSD).

## 7. "What works today" (Welcome and Ready)
Pinned by `ReleaseFacts` tests (U2), which check both link rows word for word. Changes only together with the gates.

| Item | Pill |
|---|---|
| Pairing and the link between the phones, while the app is open on both phones | Works |
| The link with an app in the background, the screen locked or after a restart | In testing |
| Messages, call history, contacts | In testing |
| Placing, answering and ending calls | In testing |
| Call audio on this iPhone | Not yet (you talk on the Android phone) |
| USSD codes | Not yet |

G1 passed for pairing and the link with the apps open. Its residual limitations leave background, lock screen and
reboot behaviour to G2-LIFECYCLE, which is BLOCKED (`docs/GATES.md`, `docs/STATE.md`). The B9 and B13 runs that D21 (3)
puts first ran on 2026-12-06 in two runs, both PARTIAL (`evidence/EV-B04-BG-3.json`, `evidence/EV-B04-BG-4.json`),
with no per-run B9 verdict; a combined re-run comes next. So the link outside the open app is "In testing", not "Works".
Messages, call history, contacts and calls are "In testing" because G2-CONTROL is not decided: SIM-CONTROL-1
(2026-12-06) ran SMS and call commands from the development screens in one configuration only, without a clean
outgoing call, and these screens have not run on a phone.

## 8. Screen inventory: iPhone (debug builds)
| Screen | Contents (short) | Data source | State |
|---|---|---|---|
| Development surface | Today's `TabView` unchanged (tag 0 LT1 only with lt1soak or lab tools, tag 1 "LK1 session", tag 2 Diagnostics; default tag 1, or 0 for lt1soak) plus tag 3 "Preview", never selected by default | `CompanionLinkService.shared.session`; `AppSurface` | real data |
| Preview (tag 3) | A note that this is a development preview; "Open the new design"; "Open the sample phone" | `AppSurface`, in-memory `@State` | real data |
| Welcome | LinkGraphic; texts and calls go through your Android phone's SIM; the Android phone must be nearby and running SIM Companion; Bluetooth, local; nothing goes through a server; "What works today"; "Set up", "Try the sample phone" | `ReleaseFacts`, `SetupFlow`; a stored pairing skips setup | real data |
| Setup 1 of 2: Pair | Two numbered steps: first one catalogue sentence, "On your Android phone, touch and hold the SIM Companion icon and choose New design (preview). Tap Set up this phone, follow its steps, then tap Pair an iPhone." (a plain launch of the gateway opens its Diagnostics tab, which has no such button; an unpaired gateway opens its shell on Welcome, then the Nearby devices and Bluetooth steps when they are not done, then its pair step; the shortcut and button names are the gateway shell's own labels, and the iPhone shows them in its own language); then scan its code; Scan; seconds left and Cancel while pending; one localized reason and one action per failure (expired, not accepted, already paired, pair again); a step opened while this iPhone still holds a pairing starts at "already paired", and the REVOKED that its own Forget makes is a new attempt (Scan), not "pair again"; a success haptic (`.sensoryFeedback`) when a scanned code is confirmed; "Pairing help" tips; no log sharing; no code comparison (D16/D19) | `LinkSessionModel.pairing` (state, deadline, `lastProblem != nil` after a scan made in this step), `pair(with:)`, `cancelPairing()`, `unpair()`; `PairStepScans` (what the step has seen), `IssueKeys`, `SetupFlow` | real data |
| Scan sheet | Camera with viewfinder and hint; camera denied → Open Settings; Cancel; only `SCPB:` text goes to `pair(with:)`, never shown or logged | new representable over the internal `QRCameraController` (`PairingScannerView.swift` unchanged) | real data |
| Setup 2 of 2: What your Android phone shares | One row each for messages, call history, contacts: shared (with a count received so far) or "Not shared by your Android phone"; the note that copying starts by itself once linked, copies stay only in this app's memory and closing the app removes them; no switches | `CommandClient.deviceStatus.features`; `ConversationStore` counts | honest unavailable |
| Ready | "You are set" card; "Linked" only when `CommandClient.connected`, detail "Using your saved pairing"; SIM list; battery bucket and charging; per-feature list; name, model and OS "Not shared by this version yet"; "Take the tour", "Start"; notification permission asked here once | `LinkBadge`, `GatewayCard`, `ReleaseFacts` | real data |
| Shell root | System `TabView`: Calls, Contacts, Messages, Settings; keypad button in Calls and Contacts; link banner when not linked; sample banner in demo; the shell's own `ShellCallPresenter` (the unchanged `InCallView` in a full-screen cover, return banner #15803D), mounted in the live shell only and bound to the live `PhoneCenter`; a live call leaves the sample phone (section 4, rule 6) | `ShellModel` over `LiveShellSource` (DEBUG) or `DemoShellSource`; `ShellCallPresenter` over the live `PhoneCenter` | real data |
| Link banner and recovery | Bluetooth not allowed → Open Settings; not paired → Pair now; looking for your Android phone (under 60 s since launch or since the link dropped); cannot reach it (60 s or more, with a checklist); reconnecting; a READY link without the command session → "can't take requests from here" (it may be too old there; no checklist, no timer, no action); the session stopped on this iPhone (Stop on the development screens) → "Link stopped on this iPhone" (nothing looks: no checklist, no timer); unpaired on the Android phone or pairing must be renewed → Pair again; linked. No distance guess from signal strength. "Pair now" and "Pair again" open the shell's own pair step in a sheet once setup is over, and go back to setup's own pair step in step 2 and Ready, so a sheet never sits over setup's pair step (U8); a step opened while this iPhone still holds the pairing the Android phone dropped starts at "already paired", whose action forgets it first (with a confirmation). Until a Start exists in the shell, the stopped state says that the link is started on the development screens and offers one "Development screens" button (DEBUG). The banner shows the symbol, the word and the one action; the symbol and word open the recovery view (sentence and checklist) in a sheet; VoiceOver hears the word when the status changes. One reducer per process (`LiveLinkStatus`, made when the shell first opens and kept): reopening the shell never restarts the window; its first window starts at launch when the session has not been READY since it started, else when it is made; its timer sleeps on the clock it reduces with (`ContinuousClock`). | `CompanionStatus` (injected clock) over link state, pairing state, whether the session runs, `CommandClient.connected`, `CBManager.authorization` | real data |
| Calls: Recents | Missed calls in danger colour with symbol and word; SIM badge with more than one SIM; search; All/Missed; call back only when `CALL_DIAL` is served; footnote: calls go out on your Android phone's SIM, in testing, for now you talk on the Android phone. Since D36 drawn as the iPhone's recents: a tap calls back while calling back is offered, an info button opens the details, no swipe actions (`IOS-NATIVE-CALLS-CONTACTS.md`) | `PhoneCenter.store.recents`; `RecentsPresenter` | real data |
| Keypad sheet | Forced LTR number, ASCII digits, Persian/Arabic-Indic digits folded; SIM chooser; call button only when linked and `CALL_DIAL` is served; "In testing" pill; permanent call note; emergency numbers never sent to the gateway (iPhone's own Phone app via `tel:`). Since D36 drawn as the iPhone's keypad (grey round keys, green call button, Delete once something is typed) | `PhoneCenter.dial`, `PhoneFormat`, `EmergencyNumbers` | real data |
| Call screen | The existing `InCallView`, unchanged (already says audio is on the Android phone, hides speaker/mute/route), presented by the shell's own `ShellCallPresenter`; the development `CallScreenPresenter` is not mounted on the product root | `PhoneCenter`, `CommandClient.calls` | real data |
| Contacts and detail | A–Z sections, search, Avatar, favourites first; Message only with `SMS_SEND`, Call only with `CALL_DIAL`, Copy always; no add/edit, no "my card", no photos. Since D36 drawn as the iPhone's Contacts: names only in the list, a grey monogram, round Message and Call buttons and an inset-grouped list of numbers on the details | `PhoneCenter.store.contactList`; `ContactsPresenter` | real data |
| Messages: conversations | Unread dot and count, preview, time, SIM label; All/Unread, search; compose only with `SMS_SEND`; load-older states; no delete, mark read or edit | `PhoneCenter.store`; `ThreadListPresenter` | real data |
| Messages: thread and compose | Bubbles with per-text direction; delivery status as symbol plus text; "Copy code" only on an explicit tap; composer with SIM chooser and segment count, a failure keeps the draft; "You can't reply to this sender" when the sender cannot take replies | `PhoneCenter.store.thread`, `sendMessage`, `MessageText`, `OTPExtractor`, `DeliveryStatus`, `NumberShape` | real data |
| USSD codes | Not reachable: the SIM page says USSD codes are not offered by your Android phone yet | `PhoneCenter.serves(.ussd)` | honest unavailable |
| Settings | Android phone card; rows: SIM cards, Copied data, General, Sample phone (live shell; in the sample phone "Show a sample call" instead), Guided tour, Help, About, Developer (DEBUG); only three "Not yet" rows: call audio on this iPhone, choosing what to copy, message preview privacy | `GatewayCard`, `LinkBadge`, `ShellFeature` | real data |
| Settings: Android phone | Status and explanation; battery bucket; per SIM carrier, signal, roaming, service; call audio not available yet; name/model/OS not shared by this version yet; Pair with another phone; Forget this phone (destructive confirmation, existing `unpair()`) | `CommandClient.deviceStatus`, `LinkSessionModel.unpair()` | real data |
| Settings: SIM cards | One card per SIM: label or carrier (fallback "SIM n"), signal 0–4 or unknown, roaming, service; defaults shown read-only "set on the Android phone"; "Your Android phone reports no SIM card" | `CommandClient.deviceStatus.sims` | real data |
| Settings: Copied data | Counts held now; kept only in this app's memory. "Delete copies from this iPhone": a destructive confirmation says what goes (the copied messages, call history and contacts, and this app's notifications in Notification Center) and that they are copied again at the next link or with pull to refresh. On confirm it runs `PhoneCenter.clear()` and, when linked, `PhoneCenter.refresh()`, which asks the status again at once. `clear()` is the unpair wipe: it also forgets the command client's operations, sync cursors and last `deviceStatus`. So the delete is refused, with the reason shown, while a call is live or being placed (`CommandClient.calls` not empty, or `PhoneCenter.dialingNumber != nil`) or an operation is in flight (phase sending, accepted, submitted or sentReported, the phases `CommandClient.inUse` counts). Until the new status arrives the shell shows "Checking with your Android phone" (section 6). Because the cursors were forgotten, the next sync starts from the beginning, as after a new pairing: at the next link (`sessionReady` asks for all three datasets) or with pull to refresh once the status is back (`PhoneCenter.syncIfDue` asks only for served datasets, so a refresh before the status arrives copies nothing). The decision (refused with which reason, or allowed with which steps) is a pure `SimCompanionShell` type with a Linux test (U10); `PhoneCenter.swift` is not edited. "Choosing what to copy" unavailable until U14 | `PhoneCenter.store`, `clear()`, `refresh()`, `dialingNumber`; `CommandClient.calls`, `operations`, `deviceStatus`, `connected` | real data |
| Settings: General | Language (own name; opens the app's page in iOS Settings, no in-app override); notifications state; message preview privacy stated as not private yet | `Bundle.main.preferredLocalizations`, notification settings | real data |
| Help | Tips per recovery state and per command issue; a connection check; replay the tour; open-source licences (THIRD_PARTY_NOTICES incl. the Tether 1.3.3 MIT notice, D18); version and build; no log export | `LinkSessionModel`, `CompanionStatus`, `TourScript`, `Bundle.main` | real data |
| Developer (DEBUG) | "Development screens" goes back to the development `TabView` on tag 1; build info | `AppSurface` switch | real data |
| Sample phone | The whole shell on synthetic localized data; numbers only in +1 NPA 555-0100…0199; one synthetic code "123 456"; banner on every tab and sheet; actions say "Sample phone: nothing was sent"; the live link keeps running underneath, real notifications and calls still arrive, and a live call leaves the sample phone (section 4, rule 6) | `DemoShellSource` + `DemoDataset` (separate `ConversationStore` with `MemorySmsNoticeMarkStore`) | demo only |
| Sample call preview | From Settings in the sample phone ("Show a sample call"): a full-screen in-app picture of an incoming call with the made-up caller (name, number in its left-to-right isolate, SIM), the sample banner, "A preview with made-up data. Nothing rings, no sound plays and no call is made." and "For now you talk on the Android phone."; Decline and Answer only say "Sample phone: no call was made."; never CallKit, no ringtone, no audio session, no notification, no log line (scripts/check-shell-ui.sh, class demo, a name check: the sample phone's code names none of them); refused while a live call exists, and a live call that starts while it is open leaves the sample phone (U11) | `DemoCallPreview` over `DemoDataset.sampleCall` | demo only |
| Guided tour | About ten steps (tabs, keypad button, link banner, Android phone card, copied data, help); Skip / Next / Done; a paged sheet under VoiceOver | `TourScript` | real data |
| Release build root | `DiagnosticsView` alone, as today; shell views compile into Release but every entry and `LiveShellSource` are `#if DEBUG` | — | real data |

## 9. Screen inventory: Android gateway (`developmentDebug` only)
| Screen | Contents (short) | Data source | State |
|---|---|---|---|
| Development surface | Unchanged: `MainActivity` tabs Diagnostics (default) and BLE link test; `LinkTestScreen` with the pairing card; DialerActivity, InCallActivity, LabActivity, the service notification | existing | real data |
| Entry | The app's icon, through the launcher alias `ShellLauncher` (owner handover 2026-12-08; before: a static shortcut "New design (preview)"); the alias's shortcut "Developer" opens the development screens; `ShellActivity` not exported, portrait, own task affinity, reads no `sc_*` extra; with a stored pairing it turns the link on when it shows and the link is off | `src/developmentDebug/AndroidManifest.xml`, `res/xml/shell_shortcuts.xml` | real data |
| Welcome | This phone's role: stays with the SIM, charged, near the iPhone; Bluetooth, local; nothing goes through a server; "Set up this phone"; a paired phone skips to Home | `GatewaySetupFlow` | real data |
| Nearby devices and notifications | Rationale, one request for BLUETOOTH_ADVERTISE, BLUETOOTH_CONNECT, POST_NOTIFICATIONS; after a permanent denial "Open app settings", never prompting again | `LinkTestController.hasPermissions()` | real data |
| Bluetooth on | "Turn on Bluetooth" (ACTION_REQUEST_ENABLE) when off; live from ACTION_STATE_CHANGED; skipped when on | `BluetoothAdapter` | real data |
| Pair an iPhone (QR) | "Pair an iPhone" runs `PairingLauncher` (the same sequence as `MainActivity.beginPairing`); QrCard on a white plate, at least 280 dp, ECC M, 4-module quiet zone, LTR, no payload in the description, its own FLAG_SECURE always and keep-screen-on while shown; seconds left and Cancel; a hint while verifying | `GatewayPairing.ui`, `PairingLauncher`, `LinkTestService.start(SESSION)` | real data |
| Paired | "Paired with an iPhone" (no device name); live link status | `GatewayPairing.ui.state`, `LinkTestController.state` | real data |
| Phone and messages access (optional) | One row per capability with what it lets the iPhone do; Allow or Open settings; the default phone app role shown, its request waits for the owner (points to the development dial pad) | `telephonyGraph().access`, `PermissionChecklist` | real data |
| Battery and background | Whether the system may restrict the app (read-only); "Open battery settings" (the list only); advice to keep it charging; no exemption request, no keepalive tricks | `PowerManager` | real data |
| Home status board | Hero: linked to your iPhone (READY + auth PAIRED) / waiting for your iPhone / link is off (Turn on link) / the link didn't start (Try again: a restart, since a failed start keeps its link thread) / pairing (Show the code; no action while the iPhone checks the code) / Bluetooth is off / not paired / permissions needed; cards: iPhone, SIM cards, battery, "What your iPhone can use", Call audio; refresh on resume and by button, no polling | `GatewayStatus`, `DeviceCardPresenter`, `ServedFeatures` | real data |
| Call audio card | Call audio through the iPhone is not available yet; calls from the iPhone use this phone's own earpiece or speaker; no toggle | `ShellAvailability` | honest unavailable |
| Forget this iPhone | Dialog driven by the existing `UnpairConfirmation`, shell strings, destructive confirm and a keep option; says the iPhone must forget this phone too | `UnpairConfirmation`, `GatewayPairing.unpair()` | real data |
| Settings | Language (own name with no region; opens the app's own list of the four languages, `LanguageDialog`, which sets `LocaleManager.applicationLocales`: Android's per-app page offered Persian as Iran and Afghanistan, owner 2026-12-08; the tags are `locales_config.xml`'s); Diagnostics (the existing `DiagnosticsScreen` embedded unchanged); Legal notices (THIRD_PARTY_NOTICES; renamed from "Open-source licences", owner 2026-12-08); About; Developer: "Open development screens" brings the running `MainActivity` to the front with no extras (launcher intent plus `FLAG_ACTIVITY_REORDER_TO_FRONT`, so a task a run script started with `am start -n` gets no second `MainActivity`; review R2-AND-1, `ShellLauncherTest`; not seen on a device) | `LocaleManager`, `DiagnosticsScreen`, `BuildConfig` | real data |

## 10. Left out (no screen, no menu item, not shown as "coming")
- Platform limits or unknown feasibility: hotspot control, photos and files, Apple Watch, Live Activity / Dynamic
  Island, the guide to choose a default calling or messaging app.
- Needs core or protocol work first: ring the Android phone, keep its screen off during calls, the device name on cards
  (no label in the authenticated Hello, ADR-0007 decision 8), add/edit contact and "my card", SMS delete and mark read
  (`SMS_MODIFY`), a delivery-report switch (the gateway ignores the flag), app lock, our own tones and sound effects,
  sharing a sanitized log.
- On the gateway, later: the USSD consent screen; a product restyle of DialerActivity and InCallActivity (development
  UIs needed for ROLE_DIALER, unchanged until G2-CONTROL); product wording for the ongoing notification (pinned by
  mutation smoke and `LinkNotificationTextTest`; until then it keeps the development text with "encrypted", the
  exception in section 4, rule 3); device-specific battery guidance; a gateway sample mode; our own app
  icon (D01).

## 11. BACKLOG D17 items mapped to steps
`docs/BACKLOG.md` keeps the owner's list as written; this table is the mapping. "U14" means owner-gated, not started
without a decision and its own review.

| BACKLOG D17 item | Covered by | Not covered now, and why |
|---|---|---|
| Look (both apps): gradient, translucent cards, gradient button, icon tiles, floating tab bar with keypad button, large titles, step indicator, Liquid Glass on iOS 26+, Material 3 on Android, portrait, RTL | tokens U2; Android theme and components U6; iOS design system and shell root U7 | Portrait was done earlier (8dec43f). Light theme: owner question |
| Languages: en, ar (Egypt), fa, tr (owner decision D34; D17 and D28 listed zh-Hans, id and ur too, removed from both apps) | iOS tables U4; Android tables U5; glossary, style, ledger U0 | ar and tr: drafts until a native reviewer signs off; fa accepted by the owner (D28) (REVIEW.md) |
| Setup step 1: pair (instructions, Scan, QR only) | iOS U8; gateway U6 | — |
| Setup step 2: copy data, each item switchable, progress per item | iOS share step U8 (what is shared, counts) | Per-item switches: U14 (SyncConsent). Progress as a percentage: not possible (no totals), counts only |
| Result screen with the Android phone's name, model and OS | Ready U8 shows "Not shared by this version yet" | Needs a device label in the authenticated Hello (U14, protocol change procedure) |
| Pairing trouble help with a log | "Pairing help" tips U8 | Log sharing left out: no sanitized export exists |
| Sample phone with banner and exit | data U3; UI U11 | — |
| Sample incoming call | in-app sample call preview U11 | Never CallKit or sound |
| Sample files | — | Left out (files not built) |
| Guided tour, about ten steps, Skip and Next | script U3; UI U10 | — |
| Calls: recents, missed in red, info, search, filter, call back, swipe, long press | presenter U3; views U9 | Call back only when `CALL_DIAL` is served |
| Keypad with SIM picker, calls on the Android SIM | U9 | Emergency numbers never go to the gateway |
| Contacts: list, A–Z index | presenter U3; views U9 | "My card" and add contact left out (spec §18 read-only) |
| Messages: threads, read, send, unread badge, filter, compose | presenter U3; views U9 | Edit/delete left out (`SMS_MODIFY` never served) |
| Messages: delivery reports | delivery status shown U9 | The switch is left out (the gateway ignores the flag) |
| Messages: one-time code on its notification | "Copy code" on an explicit tap in the thread U9 | On notifications: conflicts with private previews by default (spec §15); owner question with U14 |
| Settings, Android phone: card with name/model/OS | U10 | Name/model/OS: Hello label, U14 |
| Settings, Android phone: link status wording, link animation, battery, carrier | U10 (LinkGraphic U7) | "Linked" with "Using your saved pairing"; "encrypted" waits for the owner (RA-001) |
| Settings, Android phone: connection status and call-audio readiness | U10 | Call audio always "Not yet" while G2-MEDIA is open |
| Settings, Android phone: keep its screen off during calls | — | Left out (no protocol message) |
| Settings, Android phone: ring it to find it | — | Left out (needs core/protocol work) |
| Settings, Android phone: pair with another phone, forget this phone | iOS U10; gateway "Forget this iPhone" U6 | — |
| SIM cards: line name, default SIM for calls and texts | U10 (read-only, "set on the Android phone") | Switching defaults from the iPhone: not offered (spec §16) |
| SIM cards: show the SIM on incoming calls | SIM badge in Recents U9 | On the call screen: waits for the CallKit owner question |
| SIM cards: ringtone per SIM | — | Left out (no own tones; D01 and an owner question) |
| Hotspot | — | Left out (platform limit on recent Android) |
| Photos and files | — | Left out |
| Copied data: turn copying on/off | shown as unavailable U10 | U14 (SyncConsent) |
| Copied data: delete the copies | U10 (`PhoneCenter.clear()`, then `refresh()` when linked; refused during a call or while an operation is in flight; section 8) | A narrower delete that keeps operations and the last status needs a `PhoneCenter` change (with SyncConsent, U14) |
| General: language | iOS U10 (opens iOS Settings); gateway U6 (system app-language page) | No in-app override |
| General: app lock, show caller names, sound effects, text tone, delivery reports | — | Left out for now (needs product decisions or core work; own tones wait for D01) |
| Alerts: phone getting far away | — | Left out (no reliable signal-based distance) |
| Alerts: out of reach a minute after the link drops | in-app "Cannot reach your Android phone" state U2/U8 | As a notification or with sound: later |
| Alerts: low battery, SIM without signal, Apple Watch, Dynamic Island / Live Activity | battery bucket on the card U10 | Alerts later; Watch and Live Activity left out |
| Use for calls and texts (default app guide) | — | Left out (feasibility per iOS version and region unknown) |
| Help: the tour, a guide, connection tests, the app version | Help U10 | A full written guide: later |

## 12. Steps
| Step | Content | Verifiable in the container | Highest status it can reach without the owner (none reached at this commit except U0) |
|---|---|---|---|
| U0 | This document, COPY-RULES, DEV-UI-CONTRACT, GLOSSARY, STYLE, REVIEW (D21 itself is on `main`, 8b6b677) | yes (docs) | DOCUMENTED |
| U1 | Guard rails: `tests/dev-ui-contract.json`, `scripts/check-dev-ui-contract.py`, `scripts/test-ui.sh` in the CI host job, `QrBitmapDecodeTest`, mutation suites `contract_suite` and `ui_suite` | yes | AUTOMATED_TEST_VERIFIED (host) |
| U2 | `SimCompanionShell` part 1: surface choice, link badge, recovery status, feature availability (nil status as its own state), what works today, Android phone card, setup flow, issue keys, emergency routing, key registry, tokens | yes | AUTOMATED_TEST_VERIFIED (host) |
| U3 | `SimCompanionShell` part 2: list presenters, demo dataset and source, the rule that a live call leaves the sample phone, tour script | yes | AUTOMATED_TEST_VERIFIED (host) |
| U4 | iOS string tables in seven languages (four since D34), generated English development tables for the new lproj folders, `scripts/l10n.py`, `scripts/check-l10n.py --ios`, catalogue tests | yes | IMPLEMENTED; drafts |
| U5 | Android shell models and `strings_shell.xml` × 7, lint scope, `ServedFeatures` parity test | yes | AUTOMATED_TEST_VERIFIED (host) |
| U6 | Android `ShellActivity` and its screens, theme, components, QrCard, PairingLauncher, shortcut, localeConfig, licences; `scripts/check-shell-ui.sh` with the Compose RTL patterns | yes | AUTOMATED_TEST_VERIFIED (host) |
| U7 | iOS root switch, Preview tab, design system, shell root, `ShellCallPresenter`, LiveShellSource, the SwiftUI scope of `scripts/check-shell-ui.sh`, Release compile and Info.plist checks in CI | no (macOS CI) | BUILD_VERIFIED (CI) |
| U8 | iOS setup flow and link recovery | no | BUILD_VERIFIED (CI) |
| U9 | iOS Calls, Keypad, Contacts, Messages | no | BUILD_VERIFIED (CI) |
| U10 | iOS Settings (with the copied-data delete decision as a Linux-tested `SimCompanionShell` type), Help, Developer, guided tour UI | no | BUILD_VERIFIED (CI) |
| U11 | iOS sample phone wiring, banner everywhere, sample call preview | no | BUILD_VERIFIED (CI) |
| U12 | Optional screenshot set: `scripts/ci/ios-ui-screenshots.sh`, a local Mac tool; no CI workflow (owner decision D28, 2026-12-07: CI takes no UI screenshots; the manual-dispatch workflow was removed) | no | review material only |
| U13 | Records and the Persian owner note | yes | — |
| U14 | Owner-gated follow-ups (copy choice, private previews, Bluetooth power state, Hello device label, release root, XCUITest, `beginPairing` delegation, CallKit presentation) | — | not started without a decision |
| U15 | With the owner, after his device tests: install the branch builds, prove the development paths unchanged, walk both UIs | no (device) | observation only |

Mutation smoke: about 25 new entries in total across U1–U7 (`contract_suite`, `ui_suite`, `shell_suite`,
`l10n_suite`, `swift_suite`); the existing 446 entries stay unchanged. U0 adds none.

## 13. Main risks
- **Gate conflict.** Without D21 a reviewer would flag the branch against G1's forbidden list and E01–E03. Mitigation:
  D21 recorded first and kept to a debug-only development preview.
- **Pending device runs.** The B9 × 3 / B13 re-run on the ad99a58 build and the battery run use the development UI.
  The branch is not merged or installed before they are done and the owner agrees.
- **Development-UI drift.** Run texts quote exact English labels and layout order; mutation smoke needs each target
  text exactly once. Mitigation: no edits to protected files except `SimCompanionApp.swift`, the U1 contract check
  with sha256 hashes, contract mutation entries, and a full mutation smoke from a clean clone before any merge.
- **iOS root switch.** The single `.onChange(of: scenePhase, initial: true)` with `trigger: "app-active"` and
  `sceneBecameActive()` must stay around both surfaces, or the DIAG1 app-active line and "LK1 app front" are lost
  (`lk1-background-report.py` APP_ACTIVE / APP; PB8, PB19, PB26, PB30, PB32, PB33).
- **Script launches.** A persisted product surface or a missing key in the forcing list would break every "open the
  app on the session tab" text. Mitigation: in-memory state and the `scripts/mac/*.sh` scan test.
- **iOS compile coverage.** SwiftUI views compile only on macOS CI or the Mac; the iOS 17–25 fallback is compile-checked
  only.
- **Android entry.** A second LAUNCHER filter could move `getLaunchIntentForPackage` away from `MainActivity`; a shared
  task affinity would stack `MainActivity` under `am start --activity-single-top`. Mitigation: no launcher icon, own
  affinity, `ShellLauncherTest`. A static shortcut opening a non-exported activity is believed to work but has not been
  seen on the owner's launcher; the fallback is `exported=true` in `developmentDebug` only, still reading no extras.
- **Honesty.** "In testing" must follow the gates; the deny-list catches only obvious wording, so a person still
  reviews the English copy.
- **Translations.** Machine drafts may be wrong (Arabic register and plural forms, Persian vs Arabic letter variants,
  Turkish casing). Never recorded complete before native review (spec §22).
- **CallKit.** The system call screen shows mute and speaker controls while audio stays on the Android phone; copy
  cannot fix system UI. Owner question.
- **Empty live tabs.** With nothing served (`features=[]` until permissions are granted on
  the gateway), every live tab says "not shared"; the kb-fa note (U13) and the sample phone explain it.

## 14. Owner questions for this UI
1. D21 reading: development-quality product screens in debug builds now, next to the unchanged development screens;
   final/release UI, store text, full-calling copy and secure-link claims to outside users stay behind their gates.
2. Entry points: the iPhone "Preview" tab (plus a launch argument) and the Android long-press shortcut, with a plain
   launch staying on the development screens. Or should the new design become the first screen after the device tests
   (which means updating the run texts)?
3. May the new screens say the link is "encrypted" while RA-001 limits secure-link claims? Until then: "Linked" with
   "Using your saved pairing".
4. Arabic (Egypt): Modern Standard Arabic readable in Egypt, or Egyptian colloquial? Arabic-Indic or Western digits for
   counts and times? (Phone numbers and codes always stay in Western digits.)
5. Who reviews the Arabic, Simplified Chinese, Indonesian, Turkish and Urdu drafts, and will the owner review Persian?
   *Persian answered 2026-12-07 (D28): the owner accepts it as is and checks it in use (`docs/l10n/REVIEW.md`,
   ACCEPTED_BY_OWNER); the other five stay DRAFT_NEEDS_NATIVE_REVIEW and their reviewers are still open. The same day
   the owner kept exactly the seven languages of his D17 request, bundled as they are now, Release included: «نه فقط
   همون زبان هایی که قبلا بهت گفتم», "no, only the languages I told you before". Then owner decision D34 (2026-12-07,
   «ترکی انگلیسی فارسی عربی کافیه»): English, Arabic, Persian and Turkish only; Simplified Chinese, Indonesian and Urdu
   were removed from both apps. Arabic and Turkish still need a native reviewer before any store text.*
6. Incoming calls: keep the iPhone's system call screen (CallKit, with mute and speaker buttons that do nothing while
   audio stays on the Android phone), or a notification plus our own in-app call screen?
7. Should the gateway's new setup already ask for the default phone app role (it makes our development in-call screen
   that phone's call screen), or keep that request in the development dial pad until the SIM tests?
8. Later: copy contacts, call history and messages only after a choice on the iPhone, and hide message text in
   notifications by default (the development screens keep today's behaviour for the test runs unless he decides
   otherwise)?
9. Dark only for now, or a light version too? (iPhone: answered by D36, light and dark with the system setting.)
10. Brand (D01): keep "SIM Companion" as the placeholder; a neutral placeholder icon now or the system default; own
    ringtones and sounds now or later?
11. Leave hotspot, photos and files, Apple Watch, Live Activity and "ring the Android phone" out of the screens until
    they are feasible, rather than showing them as coming?
12. May CI run the screenshot set of the new screens in all seven languages (four since D34), on manual start only?
    *Answered 2026-12-07 (D28): no. «عکس صفحه در ci گرفته نشه», "do not take screenshots in CI". The workflow
    was removed before the merge; `scripts/ci/ios-ui-screenshots.sh` stays a local Mac tool (`docs/CI.md`).*
