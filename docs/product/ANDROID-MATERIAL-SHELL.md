# Android gateway shell: standard Material 3 (D37)

- **Status:** implemented on branch `claude/d37-android-material`; checked by JVM and Robolectric tests and the CI
  Android job only. No device run: nothing here is DEVICE_VERIFIED, and no statement below is about a real phone.
- **Decision:** owner decision D37, «برای اپ اندروید هم دقیق مثل اندروید باشه» ("for the Android app too, it should be
  exactly like Android"). The gateway's Compose shell (`ShellActivity`, development debug builds at the time; since WS-SELFADB S6,
  owner D42, also every product channel build, where it is the app) drops the D21
  "Nightglass" look and uses standard Material 3, the way Android's own apps and setup screens use it.
- **Scope:** `gateway/shell/**`, `gateway/ui/components/**`, `gateway/ui/theme/Shell{Theme,Type}.kt`, the shell's
  window theme (`res/values/themes.xml`, `res/values-night/themes.xml`) and `ShellActivity`'s edge-to-edge call.
  Unchanged: `MainActivity`, `DiagnosticsScreen`, `DialerActivity`, `InCallActivity` and the launcher entries; every
  string; `packages/design/tokens.json` (still mirrored and tested by `ShellColors.kt`/`ShellColorsTest`, see below);
  the iPhone shell.

## 1. Theme

| Part | What the shell does | Where |
|---|---|---|
| Colours | The phone's own dynamic colours: `dynamicLightColorScheme` or `dynamicDarkColorScheme`. minSdk is 33, so dynamic colour exists on every phone the app installs on; there is no fallback scheme and no colour of our own. | `ShellScheme` in `ShellTheme.kt` |
| Light and dark | Follows the phone's setting (`isSystemInDarkTheme()`); a change recreates the activity. The D21 preview was dark only. | `ShellTheme` |
| Surfaces | The page and its bars on `surfaceContainer`, the rows of a list group on `surfaceBright` (a tone lighter in both themes), the top bar on `surfaceContainerHigh` once the page scrolls under it. No borders, shadows, blur or translucency. | `ShellSurfaces` |
| Type | Material 3's own `Typography()` with the system fonts, nothing bundled; every size in sp, so the font scale applies. Arabic and Persian get 1.25 times the line height on all thirty styles (Naskh needs the room; Urdu had it too until owner decision D34 removed the language); only the line height changes. | `ShellType` |
| Window | `Theme.SimCompanion.Shell` keeps its name (the manifest and `ShellLauncherTest` use it): `Theme.Material.Light.NoActionBar` in light, `Theme.Material.NoActionBar` in `values-night`, the window background the phone's neutral tone closest to the page (`system_neutral1_50`, `system_neutral1_900`), so nothing flashes before Compose draws; transparent bars. | `res/values*/themes.xml` |
| System bars | `enableEdgeToEdge()` with the system's own styles: transparent bars, dark icons on the light page and light icons on the dark one. The D21 call forced light-on-dark icons. | `ShellActivity` |
| Insets | `Scaffold` per page: the top app bar keeps clear of the status bar, the bottom bar of the navigation bar, the content scrolls under both and is padded by them (safe drawing). | `ShellPage` |

Status colours. Material 3 has no success or warning colour, so the shell does not invent one. Each state has a tone
(`StatusTone`, a plain enum tested on the JVM) and each tone is a scheme role (`ui/components/ShellTone.kt`):

| Tone | Role (accent; container pair) | Used for |
|---|---|---|
| POSITIVE | primary; primaryContainer | linked, shared, allowed, works |
| INFO | secondary; secondaryContainer | pairing, verifying, waiting, development test, in testing |
| NEUTRAL | onSurfaceVariant; surfaceContainerHighest | not paired, needs a permission, default phone app not held |
| ATTENTION | tertiary; tertiaryContainer | permissions needed, Bluetooth off, link off, pair again, not offered yet, Not yet |
| ERROR | error; errorContainer | the link did not start |

A tone is never the only signal: every state keeps its symbol and its words (spec section 21).

## 2. Components

| D21 preview | Material 3 now | Why |
|---|---|---|
| `ShellBackground` (gradient and glow behind the page) | `Scaffold` on `surfaceContainer` | Android pages are flat surfaces. |
| `ShellCard` (translucent "glass" card with a stroke) | Grouped list rows: `SegmentedListItem` with `ListItemDefaults.segmentedShapes` in a `ShellGroup`, as Android's own Settings groups its rows; one `Card` only, Home's status | Material uses cards for a distinct item, lists for rows of settings and facts. |
| `IconTile` (white glyph on a coloured rounded square) | The leading icon of a list item, tinted by the list's own colours | Coloured tiles are an iOS Settings convention, not an Android one. |
| `ShellRow` (tile, title, value, chevron) | `ShellRow` over `SegmentedListItem`: leading icon, title, supporting text, anything below; clickable rows are one button with the standard ripple | The title, supporting text and extras are all in the item's main content, so TalkBack and the tests read the title first. |
| `PrimaryGradientButton` (gradient capsule with a coloured glow) | `Button` | The page's main action. |
| `SecondaryButton` (tonal capsule) | `FilledTonalButton` in rows, `OutlinedButton` for lesser page actions, `TextButton` for Skip, an outlined button in the error colour for Forget this iPhone | Material's button emphasis order. All through `ShellButton`, Material's own size: 40 dp drawn inside the 48 dp minimum touch target. |
| `StatusPill` (coloured capsule) | `StatusLabel`: the tone's symbol and a word in the tone's colour | Material's chips are buttons; a status is not. |
| `SetupStepChip` ("Setup 2 of 5" capsule) | A `LinearProgressIndicator` under the top app bar (n of 5 filled, `GatewaySetupFlow.progress`) and the same "Setup 2 of 5" words as a label above the title | Android's setup shows progress as a bar. TalkBack reads the label (a state description); the bar is not read a second time. |
| Large title under a custom top row | A small `TopAppBar` (Back, mirrored in right-to-left languages; Settings as an action), pinned, and the page title as `headlineMedium` at the top of the content | `LargeTopAppBar` draws its title twice (one copy hidden from TalkBack) and has fixed heights that cut a title wrapped at 200% font scale; with the title in the content the page has one heading and the title wraps freely. |
| Bottom buttons in a column | A bottom bar: the main action at the end, the other (Allow, Skip) at the start, each at most half the row so long labels wrap | Android's setup places Next and Skip this way. |
| `UnavailableRow` | The same component over a list row with the info symbol, a reason and at most one action | Unchanged meaning (COPY-RULES section 7). |

Icons are the shell's own drawings in `res/drawable/ic_shell_*.xml` (no Google artwork; the `material-icons` artifact is
not a dependency of this build). Back is `autoMirrored`. The chevron glyph of the D21 rows is removed: Android's own
list rows show none.

## 3. Screens

| Screen | Material 3 pattern |
|---|---|
| Welcome | Top app bar with Settings; preview note; one list group of the four facts (role, local link, what works, what is shared); the call audio row; bottom bar with "Set up this phone". |
| 1 Nearby devices | Progress bar and label; body; list group of the two permissions (Allowed, or the hint and Open app settings); bottom bar: Allow (tonal, start, while something can be asked) and Next (end, enabled once Nearby devices is allowed). |
| 2 Bluetooth | One list row read out politely, with Turn on Bluetooth (tonal) or the needs-Nearby line; Next. |
| 3 Pair an iPhone | Plain page content, no card: body, then Pair an iPhone (filled); with a code the white QR plate, the scan hint, seconds left and Cancel (outlined); verifying line (polite) and Cancel; expired line and New code; pair again. |
| 3 Paired | List group: paired row, and the link status row (title and detail, polite); Next. |
| 4 Phone and messages access | List group of the five capabilities, each with its own Allow (tonal), Allowed, or Open app settings; a separate row for the default phone app with its status and Open dial pad; Skip (text button) until something is allowed, then Next. |
| 5 Battery | One row with Open battery settings (tonal); the advice under it; Next. |
| Home | Top app bar with Settings; preview note; the status `Card` in its tone's container colours (symbol, title and detail in one polite live region, one filled action at most); list group iPhone (paired, Forget this iPhone with the existing `AlertDialog` and `UnpairConfirmation`) and battery; "SIM cards" subheader, the count and a row per SIM (or the phone-access row asking for READ_PHONE_STATE only); "What your iPhone can use" subheader and a row per feature with its status, Fix or Open app settings, the USSD reason, and the in-testing note under the group; call audio row ("Not yet", what happens instead, why; no switch); Refresh (outlined). |
| Settings | List group: Language (supporting: the app's language, named with no region, or Same as the phone; opens a Material single-choice dialog of Same as the phone and the four languages, owner 2026-12-08), Diagnostics, Legal notices (clickable rows), About (version, not a button); "Developer" subheader and one clickable row, Open development screens, with its note. |
| Licences | The notices as monospaced, left-to-right text on the page. |
| Diagnostics | The shell's top app bar with Back over the unchanged `DiagnosticsScreen` (its own title stays the page's heading; the insets the bar keeps are consumed so its own `Scaffold` does not add them again). |

Every honest state of D21 is still shown with the same words (`GatewayStatus`, `ServedFeatures`, `ShellAvailability`,
`PermissionChecklist`, `DeviceCardPresenter`); only their look changed.

## 4. Pairing code

The QR card is unchanged apart from the page around it: the development screen's `qrBitmap` (ECC M, 4-module quiet
zone, one pixel per module, pure black on pure white; the `qr` pins of `tests/dev-ui-contract.json` on `PairingCard.kt`
are untouched), on a pure white plate (`ShellColors.QrPlate`, 16 dp padding, radius 20) at least 280 dp, laid out left
to right in every language, FLAG_SECURE and keep-screen-on only while it is on screen, and an accessibility label that
never holds the payload. In the dark theme the page is dark but the plate stays white, so the code stays dark on light
for the iPhone camera (`ShellQrCardTest.theCodeStaysDarkOnAWhitePlateInTheDarkTheme`). The QR text is never printed or
logged.

## 5. Behaviour kept

- Touch targets: every button's touch target, which is also the node TalkBack reads, is at least 48 dp: Material's
  buttons keep their 40 dp height inside Material's 48 dp minimum interactive size, the top bar's icon buttons are made
  48 dp (`TopBarIcon`), clickable rows get the minimum interactive size and the Button role.
- TalkBack: one heading per page (the title), polite live regions for the Home status, the Bluetooth row, the paired
  status and the verifying line; decorative icons carry no label; the step label is a state description.
- Font scale: no fixed text heights, no line limits, no ellipsis; buttons and the bottom bar wrap.
- Right to left: Material's layouts mirror; the back arrow is auto-mirrored; the QR plate, technology names ("LTE")
  and the licences stay left to right.
- Back: the system Back gesture goes to the previous step and leaves the shell from Welcome and Home (`ShellApp`'s
  `BackHandler`, unchanged, as `ShellNavigationTest` requires). With targetSdk 36 predictive back is on; the shell has
  no in-app predictive animation (that needs a navigation library this build does not use), and because Back on
  Welcome and Home is handled in the app, the system's back-to-home preview is not shown there.

## 6. Left out, and why

- The Nightglass gradient, glow, glass cards, coloured icon tiles, gradient buttons and pills: replaced as in section 2.
- Our own colours on Android: none. `ShellColors.kt` and `ShellColorsTest` stay as the tested mirror of
  `packages/design/tokens.json`, which the iPhone shell uses; on Android only `QrPlate` (and the code's black modules)
  and the `ShellDimens` sizes (touch target, QR size, plate padding and radius) are still drawn. tokens.json is not
  changed.
- `LargeTopAppBar` and collapsing titles: see section 2.
- Material 3 Expressive extras (shape morphing, split buttons, floating toolbars, motion): standard components only.
- Material icons artifact: not a dependency; the shell's own glyphs are used.
- Screenshot or snapshot tests: none, by owner instruction; nothing was photographed.

## 7. Tests

- JVM: `StatusToneTest` (every state of every enum has its tone), `GatewaySetupFlowTest.theProgressBarFollowsTheNumberedSteps`.
- Robolectric: `ShellMaterialThemeTest` (the dynamic light scheme on a light phone and the dark one on a dark phone;
  page and row surfaces; tall lines for ar and fa only, on all thirty styles, and applied by the rendered theme in
  Persian and Arabic, not in English; Urdu until owner decision D34), `ShellSystemBarsTest` (bar icons follow light and dark), and the new dark-theme
  test in `ShellQrCardTest`. The existing shell tests are unchanged and pass: `ShellHomeSemanticsTest`,
  `ShellNavigationTest`, `ShellRtlFontScaleTest`, `ShellQrCardTest`, `ShellActivityActionsTest`,
  `ShellActivityExtrasTest`, `ShellLauncherTest`, `ShellStringsTest`, `ShellColorsTest`.
- `scripts/check-shell-ui.sh` also covers the new components (ShellButton, SectionHeader, StatusLabel) with literal-text
  fixtures; `scripts/mutation-smoke.sh` has entries for the scheme choice, the tall lines, the bar style, the tones,
  the progress bar, the step label, the Button role of clickable rows and the QR plate.

## Persian font and language list (owner, 2026-12-08)

- Persian text is drawn in Vazirmatn 33.0.3 (SIL OFL 1.1; static Regular, Medium, SemiBold and Bold in
  `res/font`; notice and complete licence in THIRD_PARTY_NOTICES), in the shell (`ShellTheme`) and in the dial pad
  and in-call screens (`ShellType.forLanguage`). Only the font family changes; sizes, weights and letter spacing stay
  Material's, and Persian and Arabic keep the 1.25 line height. English, Arabic and Turkish keep the system font.
- The Language row opens the app's own list (`LanguageDialog`): Same as the phone, English, العربية, فارسی, Türkçe,
  each in its own language with no region. Android's own per-app page (Settings > System > Languages > App languages)
  still lists the regions Android knows for a language; the shell no longer sends anyone there.
- The licences row is "Legal notices" («اطلاعیه‌های حقوقی»): the notices stay in the app, as the components' licences
  require, without "open-source" wording.
