# Copy rules for the D17 product screens

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). These rules apply to every text of the new product screens
(the iOS `Shell` string table, the Android `strings_shell.xml` files, the shell's accessibility labels and the sample
data) in all the app's languages (English, Arabic, Persian and Turkish since owner decision D34; D28 had seven). They
do not change any development string: the en/fa development tables stay
byte-identical (`docs/product/DEV-UI-CONTRACT.md`). Terms are fixed in `docs/l10n/GLOSSARY.md`; per-language writing
rules are in `docs/l10n/STYLE.md`.

The checks that enforce part of this (the deny-list of `scripts/check-l10n.py`, U4) only catch obvious wording. A
person reviews the English source before it is used for anything outside the debug preview, and a native speaker
reviews each translation (`docs/l10n/REVIEW.md`).

## 1. Our own words
- Every text is written by us. Nothing is taken from the reference app the owner sent screenshots of: not its name,
  artwork, icons, sounds, wording or sentence structure (CLAUDE.md; spec §21 "Design an original native interface";
  D17). The reference app's name is never written into the repository, not in copy, comments, tests or deny-lists.
- The phrases that `docs/BACKLOG.md` quotes from the reference screens (section 9 below) are never used word for word,
  in English or in a direct translation. Our replacements are in the glossary.
- The app name comes from one key (`app.name`, "2Tell" since owner decision D36; "SIM Companion" before). The
  home-screen names are the same word in every language: on iOS `CFBundleDisplayName` "2Tell" (project.yml) is not
  localized, and no `InfoPlist.strings` carries it; on Android `app_name` is "2Tell" in `values/strings.xml` and
  `values-fa/strings.xml` (before D36: "SIM Companion (dev)", and "SIM Companion (توسعه)" in Persian). The lab
  activity is "2Tell Lab". Identifiers stay the `com.example.simcompanion.*` placeholders (D01 open). Turkish adds
  its suffix after an apostrophe (2Tell'i, 2Tell'de); right-to-left languages follow the direction rules of
  `docs/l10n/STYLE.md` (a value never starts with the Latin name without a right-to-left mark).
- No impersonation of Apple's Phone or Messages apps (spec §21), and no Apple or Google artwork. iOS uses SF Symbols
  through the system API; Android uses Material Symbols as vector drawables or our own glyphs.

## 2. Forbidden in product copy
| Forbidden | Why | Say instead |
|---|---|---|
| "Full calling", "make calls from your iPhone", "talk on your iPhone", anything that suggests call audio on the iPhone | G2-MEDIA is open (CLAUDE.md, spec §07) | "Calls go out on your Android phone's SIM. For now you talk on the Android phone." |
| "HD", "crystal clear", quality or speed words | No evidence (spec §21 "No 'HD' badge without evidence") | Nothing |
| Comparisons with other apps or with Apple's own apps | Not ours to claim | Nothing |
| "Encrypted", "secure", "private link" as a status or a promise | RA-001 limits secure-link claims to development and internal testing; owner question open | "Linked"; detail "Using your saved pairing" |
| Prices, trials, plans, store text, "download", "buy" | Phase F and store copy are gated (spec §07, BACKLOG E01–E03, C05) | Nothing |
| "Works" for anything that has not run on a phone | spec §21 "If an intended feature is unverified, say so explicitly" | "In testing" |
| "Coming soon" rows for features we have not planned | No promises for unplanned work | Leave the feature out |
| The English text of `CompanionPairing.lastProblem`, `CommandIssue` or any log line | Internal wording; not translated | The localized reason mapped by `IssueKeys` |
| Internal names: LK1, LT1, Noise, GATT, L2CAP, gateway, companion, catalogue, PSK | spec §21 "UI labels explain outcomes, not internal API or helper class names" | "Android phone", "this phone", "the link" |
| Real phone numbers, real names, real messages, real one-time codes | CLAUDE.md: synthetic data only | Numbers in +1 NPA 555-0100…0199; the sample code "123 456" |

Known exceptions, recorded and not changed by the preview (the files are protected, `DEV-UI-CONTRACT.md` section 2):
- **The gateway's ongoing notification says "encrypted".** Its development text "Authenticated, encrypted Bluetooth
  link for the paired iPhone. Tap to open." (`link_notification_text_paired` in `values/strings.xml`, and its Persian
  twin) shows whenever the gateway is paired, also while the gateway shell is open. It is pinned by mutations PG19,
  PG20, PG27, PG28 and `LinkNotificationTextTest`. Its product wording waits for the RA-001 owner question
  (`D17-UI-PLAN.md` section 4, rule 3, and section 14, question 3).
- **The iPhone's microphone prompt suggests voice through the iPhone.** project.yml's
  `NSMicrophoneUsageDescription` ("The microphone carries your voice in calls made through your Android phone.") stays
  the development text in English. It is not copied into any `InfoPlist.strings` and not translated until the E01 copy
  review (section 5), so every language falls back to it. The prompt can appear on the first call in either surface,
  because both use the same media path.

## 3. Status words (pills and badges)
Each pill has a symbol, a word and a colour; never colour alone (spec §21).

| Pill | English | Use for |
|---|---|---|
| success | Works | Only pairing and the link between the phones while the app is open on both phones, today (G1) |
| info | In testing | Built and host-tested, not proven on a phone: the link in the background, with the screen locked or after a restart (G2-LIFECYCLE); messages, call history, contacts, placing, answering and ending calls, sending texts |
| warning | Not yet | Planned but not available: call audio on this iPhone, USSD codes, choosing what to copy, private message previews |
| neutral | Not shared by your Android phone | The gateway does not serve the catalogue feature (missing permission or role) |
| danger | (state word, e.g. "Can't reach your Android phone") | A link problem with one recovery action |

Rules:
- The "What works today" table and these pills are pinned by tests (`ReleaseFacts`, `ShellFeature`, `ShellAvailability`).
  When a gate's state changes (`docs/GATES.md`), the table, the copy and the tests change in the same commit.
- "In testing" is never dropped to make a screen look finished. It goes away only after the device evidence exists and
  is recorded.
- "Not yet" always comes with a short reason or a "for now" sentence, never alone.

## 4. Link status wording
- iPhone: "Linked" only when `CommandClient.connected` is true (an authenticated session of the stored pairing). Detail
  line: "Using your saved pairing". Other states: "Looking for your Android phone", "Can't reach your Android phone",
  "Reconnecting", "Not paired", "Pair again", "Bluetooth isn't allowed". Each has one action (section 7). A READY link
  without the command session reached the Android phone, so it is never "Looking" or "Can't reach": "Your Android
  phone can't take requests from here", with "2Tell on your Android phone may be too old for this iPhone"
  ("may": the cause is not observable on the iPhone) and no action. The 60 s looking window starts when the link
  drops, not at the last time the app happened to check while linked.
- Gateway: "Linked to your iPhone" only for READY plus auth PAIRED. Others: "Waiting for your iPhone", "Link is off",
  "The link didn't start" (a failed start; its action restarts the link), "Pairing" (with the code, or "Your iPhone read
  the code" while it is checked, then no action), "Bluetooth is off", "Not paired", "Permissions needed".
- No distance claims from signal strength ("getting far away" is not offered).
- The word "Connected" is not used as the status word (it is the start of a phrase BACKLOG quotes from the reference
  screens); "Linked" is ours. This holds in every language: a draft does not render "Linked" with the language's usual
  word for "connected" (for example 已连接, متصل, Bağlı, منسلک, Terhubung). Where a language uses one root for both
  "link" and "connection" (Turkish "bağlantı"), the draft uses a phrase that is not the plain status word for
  "connected", and the native reviewer decides (`docs/l10n/GLOSSARY.md`, `docs/l10n/REVIEW.md`).

## 5. Calls, messages and copied data
- Every call screen and keypad note says that the call goes out on the Android phone's SIM and that, for now, you talk
  on the Android phone. Call audio on this iPhone is "Not yet".
- Calls, texts, call history and contacts are "In testing": G2-CONTROL is not decided (`docs/GATES.md`). SIM-CONTROL-1
  (2026-12-06) ran SMS and call commands from the development screens on one gateway phone with one SIM, in one
  configuration only, and an outgoing call has not passed; the product screens have not run on a phone.
- Copying is described as it is today: it starts by itself once linked, the copies stay only in this app's memory, and
  closing the app removes them. No switch is shown until the per-item choice exists (U14).
- That memory wording covers this app's copies, never the whole iPhone: message notifications carry the text
  (`LocalNotifier`) and stay in Notification Center after the app closes, so a text that says what goes when the app
  closes also says that notifications stay (tour step "Copied data", review U4-R3). The development Phone screen's
  switch that adds calls to the iPhone's Recents is off unless the person turns it on.
- While one of main's D22 switches keeps copies outside this app, the memory wording is qualified and those copies are
  named (`CopiesOutsideApp`, reviews SEC-R2-1, HC2-1, HC2-3): switch 2 puts each call that rings here, with the caller's
  name, into the Phone app's Recents, which "Delete copies", "Forget" and deleting the app do not clear (PRIVACY_DATA_MAP
  C16); switch 3 (opt-in contacts build) makes the Android phone's contacts a list in the Contacts app that other apps
  with Contacts access can read (C23). Copied data, the share step and the tour then say "apart from what is listed
  below" (or "apart from what you turned on") and list them, and the delete and forget confirmations say that Recents
  stay and that the Contacts app's list is removed with its switch turned off, which does not come back by itself.
- "Delete copies from this iPhone" says what goes (the copied messages, call history and contacts, and this app's
  notifications in Notification Center) and that they are copied again at the next link, or with pull to refresh once
  the Android phone's status is back. While a call is live or a message or call is still being sent, it is refused
  with that reason (`D17-UI-PLAN.md` section 8, Settings: Copied data). Until the Android phone's status is back, the
  screens say "Checking with your Android phone", never "Not shared by your Android phone" or "reports no SIM card".
- Message notifications today show the text. The General page says so ("Message preview privacy: not yet"); it is not
  hidden.
- Delivery status is shown as a symbol plus text from `DeliveryStatus`; a missing delivery report is never shown as a
  failure (spec §17).
- One-time codes: "Copy code" only on an explicit tap; the accessibility label has no digits; screen readers never read
  the code (spec §22).
- The existing iOS usage strings in `apps/ios/project.yml` (Bluetooth, camera, microphone) stay as they are. The
  `InfoPlist.strings` files (U4) carry only `NSBluetoothAlwaysUsageDescription` and `NSCameraUsageDescription`; the en
  values must equal project.yml. `NSMicrophoneUsageDescription` is left out of every `InfoPlist.strings`, English
  included, until the E01 copy review: its text implies voice through the iPhone while G2-MEDIA is open (section 2), so
  it is neither copied nor translated, and every language falls back to the project.yml text (a known exception,
  section 2). `CFBundleDisplayName` is not in any `InfoPlist.strings` either. `scripts/check-l10n.py --ios` fails if an
  `InfoPlist.strings` has either key. project.yml is a protected development file and is not changed here.

## 6. Sample phone (demo mode)
- Banner on every tab and sheet: "Sample phone · made-up data" with "Exit". It cannot be dismissed while in demo.
  VoiceOver/TalkBack label: "Sample phone with made-up data. Exit sample phone".
- Every action that would send, call, delete or forget shows "Sample phone: nothing was sent" (or the matching verb).
- The link pill in the sample phone says "Sample phone", with no detail line. It is never "Linked" and never says
  "Using your saved pairing": the sample phone cannot see the real link or the saved pairing (`LinkBadge.sample`).
- Names, threads and contacts are fictional and localized per language; numbers only in +1 NPA 555-0100…0199; the only
  code-like text is the documented sample "123 456". No real brand, carrier or person names.
- Screenshots of the sample phone are labelled as sample (the banner is in every frame) and are never presented as
  shipped behaviour (spec §21).
- The banner covers only sample data. The live link keeps running under the sample phone, so real message
  notifications and real incoming calls still arrive; a live call leaves the sample phone, and a real call screen or
  return-to-call banner is never shown under the sample banner (`D17-UI-PLAN.md` section 4, rule 6).

## 7. Unavailable features and recovery
- One reason and one action. Examples: "Not shared by your Android phone. Allow it in 2Tell on that phone." /
  "Bluetooth isn't allowed for 2Tell. Open Settings." / "Can't reach your Android phone. Check that it is
  nearby, Bluetooth is on on both phones and 2Tell is running there."
- Never a disabled switch that looks like a setting; use an unavailable row with an info symbol.
- Avoid repeated permission prompts after a refusal; offer the Settings path (spec §21).
- Destructive actions ("Forget this phone", "Delete copies from this iPhone", "Forget this iPhone") use a destructive
  confirmation with a keep option and say what gets deleted (spec §21).

## 8. Emergency numbers
- A number on the conservative emergency list is never sent to the Android phone. The keypad says: "For emergencies use
  this iPhone's own Phone app", with a button that opens it through `tel:` (iOS asks to confirm). The message stays even
  if iOS refuses.

## 9. Phrases BACKLOG quotes from the reference screens
`docs/BACKLOG.md` ("Product design and features (D17)") quotes these as descriptions of the reference app. They are not
used word for word, in English or translated directly, and they go on the `check-l10n.py` deny-list (U4).

| Quoted in BACKLOG | Our wording |
|---|---|
| "Connected · Encrypted" | "Linked" · "Using your saved pairing" |
| "Trouble pairing? Share log" | "Pairing help" (tips only; no log sharing, no sanitized export exists) |
| "sample data" with "Leave" | "Sample phone · made-up data" with "Exit" |
| "Keep the Android screen off during calls" | Not offered (no protocol message) |
| "Step 1 of 2" | "Setup 1 of 2" |

## 10. Checks
- `scripts/check-l10n.py` (U4, U5): a deny-list over the English source (full calling, HD, unlimited, other product
  names except iPhone, Android and the app's own name as written, "2Tell" (D36; any other spelling is still
  caught), the section 9 phrases), placeholder parity, plural categories, draft headers, and
  no `NSMicrophoneUsageDescription` or `CFBundleDisplayName` in any `InfoPlist.strings` (section 5). Two entries also
  look at the translations (review round 3): the setup chip (`shell_setup_step`, `setup.chip`) carries no 'step' word
  in any language (adım, خطوة, مرحله/گام), and the Turkish drafts never say a call is answered or talked "on" the
  iPhone (iPhone'da / iPhone'unuzda with yanıtla, cevapla, konuş or görüş; section 2). Until owner decision D34 removed
  Simplified Chinese, the same entry read the Chinese drafts (在 iPhone 上 with 接听). The rest of a translation's wording
  is the native reviewer's.
- `scripts/check-shell-ui.sh` (U6 Compose, U7 SwiftUI): no literal `Text("…")` in shell views (every text comes from
  the table) and the RTL token patterns of `D17-UI-PLAN.md` section 5; since S5-d also the call-audio route's screens
  in `app/src/productSelfadb` (section 11). Their strings are outside `scripts/check-l10n.py` (not `shell_` keys); their
  tests check what they say.
- A person's review of the English copy and a native review per language before anything leaves the debug preview.

## 11. The call-audio route's screens (WS-SELFADB S5-d)
The product channels that carry the self-ADB call-audio route (`app/channels.properties` = `selfadb`, owner decisions
D39, D40) show its own row on Welcome and Home and a page behind it, in place of the "Not yet" row that every other build
keeps (`ShellAvailability.callAudio`). Strings: `app/src/productSelfadb/res/values{,-fa}/strings_callaudio.xml`
(English source, Persian draft; Arabic and Turkish fall back to English until drafted, owner D42 asked for fa and en).
Rules, all pinned by `CallAudioSetupPresenterTest` and `CallAudioPageTest`:
- **The pill is "In testing" on every status, never "Works".** G2-MEDIA is open (`docs/GATES.md`): the route is built
  and host-tested, not proven on the owner's phones. The status card always adds "Not yet checked on your phones. For
  important calls, talk on this phone for now." (section 2's "say instead"). The pill changes only with the gate, in
  the same commit as its test.
- **"Ready on this phone" only while the helper serves** (`CallAudioCard.Active`, the lifecycle's ACTIVE after the
  helper's HELLO). A phone where a real call went one way only reads "Only one way so far", never "Ready"; a phone the
  helper reports as unable reads "Not available on this phone" with the reason (no route offered, or Android too old).
  The words come from `CallAudioCard` one to one (CALL-AUDIO-2 §7); no screen derives a status of its own.
- **Every setup step is the person's own** (ADR-0011 R9, D39): a button opens a Settings page (About phone, Developer
  options) and nothing else; no text says the app turned a switch on for the first time. Settings pages are described,
  not quoted in Persian, because their names differ between phones.
- **The disclosure comes first.** Before any pairing, the page shows "How call audio works" with Continue before the
  steps: it uses Wireless debugging, a developer setting, to start a helper on this phone; it pairs only with this phone
  and reaches it from inside the phone; calls are not recorded, stored or sent to any server; the person turns
  Wireless debugging on and can turn it off at any time (call audio then stops), and Android turns it off after a
  restart or a Wi-Fi change; devices paired with the phone before can reach it on the same Wi-Fi while it is on, so pair
  only with your own devices. The same list stays at the bottom of the page afterwards.
- **The re-enable switch says what it does now.** On, with Android's permission: "turns Wireless debugging back on";
  on, before the permission was granted over the route: "gets Android's permission for this the next time it starts
  its helper"; off: "you turn it back on yourself". Default on (owner D39 decision on reboot re-enable, with an off
  switch).
- **Forget pairing asks first** and says that call audio stops until paired again and Wireless debugging stays as it is.
- **The pairing step opens Settings beside 2Tell** ("Open Settings beside 2Tell"; S7 F4): the code is typed into the
  page's own box while Android's "Pair device with pairing code" stays on screen. The step says what to do when
  Settings fills the screen instead (open 2Tell beside it from Recents, as split screen or a pop-up window), and never
  promises that split screen happens.
- **The pairing notification** ("Pairing code for call audio", a reply box "6-digit code") is a fallback, posted only
  when Settings covers the page after that button; its body says to put Settings and 2Tell side by side if the pairing
  screen closes. It is the only notification on its channel; its answers are the page's pairing answers (wrong code, pairing screen not open, not six digits,
  did not finish) and, once paired, "Open 2Tell to finish setting up call audio". It never shows the typed code back.
- Section 2 applies in full: no "full calling", no "talk on your iPhone", no "secure" or "encrypted", no "connected" as
  a status word.
