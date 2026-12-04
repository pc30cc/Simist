# WS-I — calls and messages on the iPhone (CallKit, notifications, messages, dialer, USSD)

- **Branch:** `claude/ws-i-calls-messages` (from `main` d53cd60; round 1 merged as 8872a74; round 2 from 8872a74).
  **Rules:** `docs/workstreams/README.md`. **Round 2 (§7) supersedes round 1 where they differ** (§2.1, §2.2 behaviour, Q3).
- **Session:** cloud container (Linux x86_64), 2026-12-04. No Mac, no phones, no SIM: nothing was installed or run on a
  device.
- **Status words:** the `SimCompanionPhone` target is **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only**
  (Linux, Swift 6.3.3). The App code (`App/SimCompanion/Calls/**`, `Messages/**`, the hooks) is **IMPLEMENTED** and
  **BUILD_VERIFIED by the branch CI's iOS simulator build** (§4); never run. **Nothing is DEVICE_VERIFIED.
  G2-CONTROL and G2-MEDIA are untouched; call audio is not built (WS-A).**

## 1. What was built

| Item | Where | Status |
|---|---|---|
| Pure helpers: `PhoneFormat` (Persian/Arabic-Indic digits → ASCII, dial string, grouping, LTR/FSI isolation for RTL text, conversation match key), `NumberShape` (empty / dialable / service code / invalid; mirrors the catalogue charsets), `SimChoice`, `MessageText` (GSM-7/UCS-2 parts estimate, control-character rule, sendable check ≤ 4000, one-line preview) | `apps/ios/Sources/SimCompanionPhone/` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `ConversationStore`: SMS from `sms_page` / `sms_event`, call log from `call_log_page`, `missed_call`; this iPhone's sends until the gateway lists them (by `operation_id`); conversations by number (spellings joined), threads, unread counts; bounded (5 000 messages, 500 call-log rows); `clear()` on unpair. Returns `PhoneNotice`s (received inbox message not held before, missed call not seen before) **only when `authenticated`** | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `DeliveryStatus`: operation phase → sending / accepted / submitted / sent (reported) / delivered (reported) / partial / failed / not sent / outcome unknown; rows without an operation from the gateway's box. Never "success", an unknown outcome never shown as sent | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `CallKitPlanner`: `call_ref` ↔ CallKit UUID; which calls CallKit sees; CallKit actions → commands; end reasons; session loss | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `SyncPacer`: one `sync_request` per dataset in flight, 15 s time-out, at most 20 automatic pages per session and dataset ("load more" resets) | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `CallController` (CXProvider + CXCallController): executes the planner's steps; `CXStartCallAction` → `call_dial`; answer / end / hold / DTMF from the CallKit UI → commands; mute and grouping refused; **audio hook** `CallAudioHook` called from `provider(_:didActivate:)` / `didDeactivate` (no engine: WS-A) | `apps/ios/App/SimCompanion/Calls/CallController.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| `PhoneCenter` (@MainActor, @Observable): sees every gateway envelope before the client (store, ENDED causes for CallKit, page arrivals), every change of the client (CallKit steps, sync), dial / act / send / USSD for the screens | `Calls/PhoneCenter.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| `LocalNotifier` (UNUserNotificationCenter): received SMS and missed calls; asks permission when the phone or messages screen opens; shown in the foreground too | `Messages/LocalNotifier.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| Screens (development quality, D17 later): phone (dialer with SIM choice, live calls, missed calls, call log), in-call (actions the gateway offers now, keypad), USSD sheet, messages (conversations, thread with delivery state, compose with parts counter, new message) | `Calls/PhoneView.swift`, `InCallView.swift`, `UssdSheet.swift`, `Messages/MessagesView.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| Strings: 77 `calls.` / `messages.` keys in en and fa | `App/SimCompanion/{en,fa}.lproj/Localizable.strings` | IMPLEMENTED (key parity checked by a script, §3) |
| Hooks (smallest change): `LinkSessionModel.phone` (lazy), `phone.observe(e)` before `commands.receive(e)`, `phone.commandsChanged()` in the client's `onChange`, `phone.clear()` in `unpair()`; two links in `LinkSessionView`; `SimCompanionPhone` product in `project.yml` | `Link/LinkSessionModel.swift`, `Link/LinkSessionView.swift`, `apps/ios/project.yml`, `apps/ios/Package.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |

No change to `SimCompanionCommands`, `packages/**`, Android, the link driver, authenticator, pairing or transports.
No Info.plist key was needed (CallKit and local notifications need none; **no `voip` background mode, no PushKit**).

## 2. Design decisions

### 2.1 2tell-old not read
The `add_repo` call for `pc30cc/2tell-old` was **refused** in this session (permission classifier: "Unauthorized
Access"). So nothing was adopted or adapted from it: `PhoneFormat`, `NumberShape`, `MessageText`, the CallKit and
messages designs are written for this project from the catalogue (MESSAGES.md), the command client and the spec. No
file carries the `// Adapted from Tether 1.3.3 …` header because none is adapted. Comparison §3 items are not touched.
If the coordinator wants the 2tell helpers' behaviour (e.g. its national number formats), that is a follow-up with read
access (open question 1).

### 2.2 Which calls CallKit sees (spec §15, §16, §20)
- **Incoming:** reported with `reportNewIncomingCall` only for a `call_state` RINGING_IN, incoming, not emergency, on the
  stored pairing's authenticated session (`CommandClient.connected`), while the app runs. Withheld numbers: no handle.
- **Outgoing:** only calls the user starts in this app: `CXStartCallAction` → `call_dial` (new operation id) → bound to
  the gateway's `call_ref` by `call_state.operation_id`; DIALING/RINGING_OUT/CONNECTING → "connecting", ACTIVE → "connected".
  A dial that ends without a call (refused, failed, outcome unknown, no answer, not sent) ends the CallKit call (failed).
- **Never reported:** calls started on the Android phone, calls already ACTIVE/HELD when first seen (e.g. after a
  reconnect), emergency calls. They show in the app's phone screen only. Reporting them would ring or dial.
- **Answered on the Android phone itself** (ACTIVE without a CallKit answer): CallKit is told `answeredElsewhere`; the
  call stays in the app.
- **Ended:** from the gateway's ENDED cause (`PhoneCenter.observe` keeps it, because the client drops ENDED states):
  missed → unanswered, answered elsewhere → answeredElsewhere, rejected/local on an unanswered incoming call →
  declinedElsewhere, busy/congestion/error → failed, otherwise remoteEnded. A call the user ended in CallKit is not
  reported again.
- **Session lost:** every CallKit call ends (failed): the iPhone can no longer control it. It continues on the Android
  phone; after a reconnect it shows in the app only.
- **Hold from the gateway** is mirrored with a `CXSetHeldCallAction`; when it comes back to the provider, the planner sees
  the gateway already in that state and sends nothing.
- **Actions:** answer / end (reject while ringing in) / hold / unhold / DTMF become commands only when the call's current
  `supported_actions` lists them; otherwise the CallKit action fails. DTMF: one command per digit (`0-9*#`), never
  logged. Ending a dialling call before it has a `call_ref` is fulfilled at once; the end command is sent when the
  `call_ref` appears. The in-call screen's buttons go through CallKit for calls CallKit shows, straight to the client
  otherwise.
- **Mute / grouping:** refused (`action.fail()`): no media in protocol 1.1.
- `includesCallsInRecents = false` (PROPOSED: the Android phone's numbers are not copied into iOS Recents; open question 3).
- **No** PushKit, VoIP push, background `voip` mode, fake call, silent audio or keepalive.

### 2.3 Audio hook for WS-A
`CallController.audio: CallAudioHook?` (`callAudioDidActivate(_:)`, `callAudioDidDeactivate(_:)` with the
`AVAudioSession` CallKit activated). Nil in this build; the in-call screen and the phone screen say the call's audio
stays on the Android phone. WS-A sets the hook and starts/stops its engine there; nothing else needs to change.

### 2.4 Notifications
- Built only from `PhoneNotice`s, which the store returns only for envelopes of an authenticated session of the stored
  pairing. A sync page never notifies; a message id already held never notifies again; a sent or already-read message
  never notifies; a missed call is notified once per `call_ref`.
- Content: the formatted number (or "unknown"/"withheld") and the text preview (≤ 160 characters). Identifiers are
  `sms-<gateway id>` / `missed-<call ref prefix>` (ids only). Log lines: `NOTIFY posted kind=sms|missed_call ok=…`,
  `NOTIFY authorization granted=…` — never a number or a text.
- Permission is asked when the person first opens the phone or messages screen, not at launch.

### 2.5 Messages
- Conversations are keyed by `PhoneFormat.matchKey(address)` (last ten digits of a number; an alphanumeric sender
  lower-cased) so `+1 000 000 0001` and `0000000001` are one thread. Memory only.
- **Send:** one `sendSms` per tap (new operation id; the client never resends); the field is cleared on success, so a
  second tap cannot send the same text by accident; the button is disabled while the text is not sendable, the link is
  not connected, or the gateway does not list `SMS_SEND`. The SIM: chosen, else the gateway's SMS default, else its
  first SIM. Alphanumeric senders: no compose field ("cannot reply").
- **Delivery state** comes from this iPhone's operation while it is known (also after the gateway lists the message,
  matched by `operation_id`), else from the gateway's box.
- **Sync:** `PhoneCenter` asks for SMS and call-log pages when the client marks them (`needsSync`) and the gateway serves
  the family; at most 20 pages (1 000 rows) per session and dataset, then "load older" (open question 2).
- Contacts are not synced (no screen needs them yet).

### 2.6 USSD
Only `sendUssdRequest` through `ussd_request` (`CommandClient.ussd`). One code per tap; never resent; the answer text and
the end are shown from the operation; no interactive menus; the code and the answer are never logged. Strings with
`*`/`#` are refused by the dialer and the SMS field (`service_code_refused`) and accepted only here.

### 2.7 Privacy (proposed PRIVACY_DATA_MAP text, coordinator applies)
> **iPhone, memory only (WS-I):** the Android phone's SMS (≤ 5 000, address, text, time, box), call-log rows (≤ 500),
> missed calls (≤ 50), this iPhone's unsent/unlisted messages; lost when the app ends; cleared on unpair; never
> logged. **iOS:** local notifications hold the sender's number and a 160-character preview, or the caller's number, in
> Notification Center until the person clears them; CallKit holds the caller's number during the call; iOS Recents is
> not used (`includesCallsInRecents = false`). **Logs:** `LK1 PHONE …`, `LK1 CALLKIT …`, `LK1 NOTIFY …` carry kinds,
> states, reasons and counts only.

## 3. Commands and results (all on this container; real outputs)

| # | Command | Tree | Result |
|---|---|---|---|
| 1 | `add_repo pc30cc/2tell-old` (read) | — | **refused** by the permission classifier; not retried (§2.1) |
| 2 | Swift 6.3.3 for Ubuntu 24.04 into `/root/swift-6.3.3` (CI's URL and SHA-256) | — | `sha256sum -c` OK, installed |
| 3 | `swift build --target SimCompanionPhone` | work | Build complete (25 s) |
| 4 | `swift build --build-tests` | work | first: compile errors in my tests (non-Sendable global closure; internal memberwise inits used from tests); fixed (public inits, a function instead of a global closure) |
| 5 | `swift test --filter SimCompanionPhoneTests` | work | 45 tests in 7 suites passed; after adding "answered on the Android phone": 1 test failed (my hold test had not answered in CallKit first — the new rule correctly ended it), test fixed → **46 tests in 7 suites passed** |
| 6 | `swift test` (all of `apps/ios`) | `55e01e1` | **255 tests in 31 suites passed** (209 before + 46 WS-I) |
| 7a | `scripts/test-protocol.sh` | `55e01e1` | first two runs **exit 3 (BLOCKED)**: vectors fresh (framing 39, envelope 114/120, negotiation 25, pairing, catalogue 229, mappers 23/28, stream framing); Gradle could not resolve the plugin `com.google.protobuf` 0.10.1 from the plugin portal in this container (network), so Kotlin did not run and protoc was not fetched → differential BLOCKED; Swift 255 tests passed. `./gradlew :protocol:help --info` showed the cause: Maven Central HTTP 429 (as WS-C saw) |
| 7b | same, retried in a loop (60 s apart) | `55e01e1` | **exit 0** on the next attempt: vectors fresh; Kotlin `:protocol` + `:core` passed; Swift generated code up to date; Swift 255 tests passed; differential 4017 checks, 0 failures, 332/332 byte-identical (informational) |
| 8 | key-parity script (Python): every `calls.`/`messages.` key used in App and SimCompanionPhone defined in en and fa; en and fa key sets equal | `55e01e1` | 77 keys used, 0 missing; 147 keys in each file, no duplicates |

(#9 onward: see §4.)

## 4. Branch CI

| Run | Commit | Result |
|---|---|---|
| 47417365744 (`ci`, push) | `55e01e1` (all code of this branch) | **success**, all three jobs: "iOS xcframework, Swift tests on macOS, simulator build" (macOS: 255 Swift tests passed; `scripts/build-ios.sh simulator debug` → `** BUILD SUCCEEDED **`, the log lists `PhoneCenter.swift`, `CallController.swift`, `MessagesView.swift` among the compiled files, no warning in `Calls/` or `Messages/`); "Android debug build, unit tests, lint"; "host tests" |

So the App code is **BUILD_VERIFIED (simulator, Debug, unsigned, CI)**; it has never run. Later commits change only this
record (docs are ignored by the CI trigger).

## 5. Not run, and why
- Anything on a phone (D15): CallKit ringing, notifications, the screens, a real SMS or call. Host tests and the
  simulator build are not device evidence. A device run needs the owner, a SIM and a consenting participant
  (SIM-CONTROL-1 can be extended with the CallKit cases; see question 5).
- `scripts/mutation-smoke.sh`: no WS-I mutation entries were added (the file belongs to main's set and the coordinator's
  numbering); candidates: drop the `authenticated` guard in `ConversationStore.observe`, report ACTIVE calls as
  incoming, resend on a failed `send`.

## 6. Open questions for the coordinator
1. **2tell-old access** was refused here; the helpers are original. If its behaviour should be matched (national
   formats, its notification wording), grant read access in a later round.
2. **History size:** the client's `requestSync` has no `min_timestamp_ms` parameter, so the first SMS sync reads from the
   oldest message; WS-I caps automatic paging at 20 pages/session/dataset. A small additive client API (`requestSync(…,
   since:)`) and the history-sync consent (WS-T Q10) would let the app ask only for recent months.
3. **iOS Recents:** `includesCallsInRecents = false` keeps the Android phone's numbers out of the iPhone's call history.
   The owner may prefer them there (2tell behaviour unknown to this workstream).
4. **Persistence:** messages and the call log are in memory only (lost when the app ends); each launch re-syncs from the
   stored cursors… which are in memory too (`CommandClient.cursors`), so each launch reads the history again up to the
   cap. A persistent, encrypted store (and the persistent `OperationStore`) is a later item with a privacy decision.
5. **Device run:** suggested cases for the coordinator's SIM-CONTROL run: incoming call rings in CallKit (app in front),
   answer/decline from CallKit, end from the Android phone, hold mirrored, outgoing call from the dialer, refused
   emergency dial ends the CallKit call, link loss during a call ends it in CallKit and the call continues on Android,
   SMS received → notification once, SMS sent → delivered state, USSD answer shown.
6. **ENDED end cause:** `CallState.end_cause` is read from the envelope before the client drops it; an additive client
   API (keeping the last ENDED state) would remove the need for `PhoneCenter.observe` to look at call states.

## 7. Round 2: "exactly like 2tell-old" (coordinator request, 2026-12-04)

Source: the public Tether repository at `d1f97d3` (Release 1.3.3; 2tell-old b5998b5 is the same code renamed,
comparison §1), cloned read-only into the scratchpad. `main` 8872a74 merged first (fast-forward of the merge commit).

### 7.1 Adopted code (ADOPT CODE verdict; header `// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): <path>`)

| Tether file | Here | Changes |
|---|---|---|
| `ios/TetherCore/Sources/TetherCore/PhoneFormat.swift` | `Sources/SimCompanionPhone/TetherPhoneFormat.swift` | an extension of our `PhoneFormat` (`format(_:region:)` and the country plans); `allowed` renamed. Our `display(_:region:)` now uses it and falls back to our grouping |
| `…/NumberShape.swift` | `TetherNumberShape.swift` | extension of our `NumberShape` (which still classifies typed input; stricter: it refuses `*`/`#` as numbers); `isNotAPhoneNumber`, `maskingNonPhones` public |
| `…/MessageText.swift` | `TetherMessageText.swift` | extension of our `MessageText` (`parse`, `plain`, `isRightToLeft`, `ParsedMessage`: links, e-mail, phones, addresses, one-time codes, `*bold*`/`_italic_`/`~strike~`/`` `code` ``, RTL isolates); `regexCache` `nonisolated(unsafe)` (lock-guarded) for Swift 6 mode. Our `segments`, `sanitized`, `sendable`, `preview` stay |
| `…/Util.swift` (only `OTPExtractor`, `PhoneNumber`, `SearchText`) | `TetherTextTools.swift` | dependencies of the above; search folding for the lists. Our conversation key stays `PhoneFormat.matchKey` (10 digits, stricter than Tether's 9) |
| `ios/Tether/Views/RichText.swift` | `App/SimCompanion/Messages/RichText.swift` | keyed by our item ids; our URL schemes; system accent colour |
| `ios/Tether/Views/MessagesViews.swift` (`BubbleShape` only) | in `Messages/MessagesView.swift` | none (iOS 17 `Path.union` only) |

Tests: `Tests/SimCompanionPhoneTests/TetherHelpersTests.swift` (Swift Testing, 15 tests) written after Tether's
PhoneFormatTests, PhoneFormatTableTests, MessageTextTests and NumberDetectionTests, **with Tether's realistic-looking
numbers replaced by synthetic ones** (zero-filled, US 555-01xx, UK drama range); Tether's `OTPRealWorldTests`
fixtures are not taken (real-world message texts). MIT notice: `THIRD_PARTY_NOTICES` lists the files.

### 7.2 Adapted design (behaviour like Tether; our code)

CallKit (`CallKitPlanner` host-tested, `CallController`, `PhoneCenter`):
- Provider configuration as Tether: no video, **two call groups × one call** (hold / swap), phone-number handles, DTMF,
  **"Show calls in the Phone app" switch, default on** (`UserDefaults` `callsInPhoneRecents`, applied by replacing the
  provider configuration) — this replaces round 1's `includesCallsInRecents = false` (Q3 answered).
- Caller name: the contact's name (from the Android phone's contacts) or the formatted number, `· SIM name` when the
  Android phone has two SIMs.
- **Mirrored actions** (sent nothing): a call dialled or answered on the Android phone, or live after a reconnect, is
  shown with a mirrored `CXStartCallAction` (round 1 kept these out of CallKit); an answer on the Android phone while
  ringing here → mirrored `CXAnswerCallAction` (round 1: "answered elsewhere"); hold / resume there → mirrored
  `CXSetHeldCallAction`. Outgoing progress is reported only after CallKit performed the start action (Tether's rule).
- End reasons as Tether: an incoming call that ends while still ringing here → unanswered (whoever ended it; answered
  elsewhere stays answeredElsewhere); busy / congestion / error → failed; otherwise remoteEnded.
- Dial watchdog 30 s: a dial the gateway accepted but did not follow with a call ends in CallKit (failed).
- Link lost: CallKit calls end (failed); after the reconnect the gateway's calls are shown again (a ringing one rings
  again; others as started calls). A call the gateway ended is never shown again.
- CallKit set up again when iOS restarted its call daemon (transaction error `unknownCallProvider`, media services
  reset, an empty transaction when the app comes to the front), only with no call up; `providerDidReset` → planner
  reset → calls reported again.
- Answer cue: one success haptic when a call dialled here is answered.
- Full-screen call view (`CallScreenPresenter` on the session screen): opens on dial and on answer; caller, status line
  ("calling…", mm:ss, On hold), Hold and Keypad controls, Decline / Accept while ringing, End; chevron hides it and a
  "Touch to return to the call" banner brings it back. Actions on a CallKit call go through CallKit transactions.

Phone / contacts / messages / USSD screens:
- Phone: Recents | Contacts | Keypad. Recents: newest first, All / Missed, search by name or number (Tether's
  `SearchText`), type icons, missed in red, SIM badge, duration, short time; tap calls back; context menu Call / Copy;
  pull to refresh. Keypad: digits with letters, number formatted as typed (country plan of the iPhone's region), hold 0
  for `+`, paste, delete, SIM choice, name under the number; **a carrier code goes to the USSD sheet** (Tether, owner
  2026-12-01). Menu: USSD, "Show calls in the Phone app", refresh.
- Contacts (the catalogue has `contacts_page`, WS-P): list (starred first, search), detail with numbers (type labels),
  call and message buttons; names resolved in recents, conversations, the thread title, CallKit and notifications.
- Messages: unread dot, initials avatar, name, short time, two-line plain preview, SIM label, search (name, number,
  text), All / Unread. Thread: bubbles with Tether's tail on the last bubble of a run, rich text (tap a link → system,
  a number → call, a code → copy), the text's own direction, time separators after an hour (Tether's transcript time),
  the newest 100 with "Show earlier messages", delivery state under my last bubble (and any with an issue); context
  menu Copy / Forward / Copy code / Copy link / Call; call button in the title bar; compose with parts counter.
- USSD: a conversation (the code sent, the answer, a failure in red), spinner while waiting, code field at the bottom.
- Notifications: title = contact name or formatted number; body = text without formatting markers (`MessageText.plain`).

### 7.3 Deliberately left out (reason)

| Tether behaviour | Why not |
|---|---|
| Re-sending an end the Android phone did not confirm within 2 s (`HangUpGuard.dropAndResend`) | this client never resends (spec §13, WS-C rule; mutation S38/S39) |
| Mute, speaker, audio route menu, proximity, ringback, busy / failure end tones, "no audio" warnings | call audio is the media workstream (WS-A); protocol 1.1 has no mute. CallKit's mute action is refused |
| "Answered elsewhere / Move here" between several iPhones | one companion per pairing (ADR-0007) |
| Delete / clear recents, delete messages / conversations, mark read, block callers, mute threads | `sms_modify` needs the default SMS role and is refused by WS-C's router; call-log delete and blocking are not in the catalogue |
| Tapback reactions (sent as texts) | sends texts on the user's behalf in a carrier-charged way; not asked for in this round |
| Contact add / edit, import from iPhone (`ContactImportView`), mirror into iOS Contacts (`ContactsMirror`) | no contact write in the catalogue; writing to iOS Contacts is a privacy decision (Tether had it off by default) |
| Contact photos, CallKit icon asset | not in the catalogue / no asset yet (D17) |
| USSD reply field for an open carrier menu | protocol 1.1: one request, one answer (`sendUssdRequest`); menus excluded (MESSAGES.md §5.6) |
| Debug demo modes, Siri / `INStartCallIntent` from Recents | not needed for development; a tap in iOS Recents opens the app only |
| `OTPRealWorldTests` fixtures | real-world texts; synthetic data only |

### 7.4 Additive API in `SimCompanionCommands` (listed as required)
- `CommandClient.requestSync(_:pageSize:sinceMs:)`: new parameter `sinceMs` (default 0) → `sync_request.min_timestamp_ms`
  for SMS and call log (contacts: always 0). Existing callers unchanged. Test:
  `syncSinceSetsTheLowerTimeBoundForSmsAndCallLogOnly`. Used by `PhoneCenter`: the first sync without a cursor asks
  for the last **90 days** (PROPOSED); "Load older" asks for everything; the 20-page cap stays (Q2 answered).

### 7.5 Coordinator answers applied
Q2 `since` added (the protocol has `min_timestamp_ms`); Q3 Recents on by default with a switch; Q4 memory only stays;
Q6 mutation entries **S42–S48** (authenticated-only notices, once per message, no CallKit for emergency calls, no
ring for a call already up, DTMF key check, unknown outcome never "sent", no blank SMS).

### 7.6 Commands and results (round 2)

| # | Command | Tree | Result |
|---|---|---|---|
| 9 | `git fetch origin main && git merge --no-edit origin/main` | c401181 + 8872a74 | fast-forward to 8872a74 |
| 10 | `git clone https://github.com/amirwmr/tether && git checkout d1f97d3` (scratchpad) | — | OK, `Release 1.3.3` |
| 11 | `swift build --target SimCompanionPhone` with the four adopted files | work | Build complete, no warning |
| 12 | `swift test --filter SimCompanionPhoneTests` | work | 59 tests in 10 suites passed (46 + 13 adopted-helper tests, first run) |
| 13 | same after the planner rewrite | work | 61 tests passed (first run after updating the round-1 expectations that round 2 changes on purpose) |
| 14 | same after contacts | work | 63 tests in 11 suites passed |
| 15 | `swift test --filter "SimCompanionPhoneTests\|CommandClientTests"` after `sinceMs` | work | first run 1 test failed (my test's `World` did not serve call-log sync); fixed the test → 84 tests passed |
| 16 | `swift build` (whole package) | 5ed3c28 | complete, no warning |
| 17 | key-parity script | 5ed3c28 | 167 keys in en and fa, equal sets, every used key defined (17 round-1 keys no longer used were removed) |
| 18 | fresh clone at `e02bde5`, Swift scratch warmed, `scripts/mutation-smoke.sh --json …` | e02bde5 | **exit 3**: baseline kotlin/swift/vector suites pass; `app_suite` BLOCKED (no Android SDK in this container) → K35–K40 BLOCKED; **91/91 runnable mutations caught**, all reverted, incl. **S42–S48**; main working tree unchanged: true |
| 19 | branch CI run 47421368811 | e02bde5 | **failure**: iOS simulator build: 2 errors in `RichText.swift` (main-actor-isolated static scheme constants used from `RichTextAction`); host tests: Maven Central **HTTP 429** (`kotlinx-serialization-json`, `junit-jupiter`), not the code; Android job success |
| 20 | fix: the scheme constants `nonisolated` | 20953a7 | — |
| 21 | branch CI run 47423114854 | **20953a7** | **success**, all three jobs: iOS simulator `** BUILD SUCCEEDED **` (Phone, InCall, RichText among the compiled files, no warning in Calls/, Messages/ or SimCompanionPhone), Swift on macOS **273 tests in 35 suites passed**; host tests: Swift Linux 273 passed, differential 4017 checks 0 failures; Android debug build, unit tests, lint success |

Status after round 2: `SimCompanionPhone` (incl. adopted Tether helpers) and the `sinceMs` client API IMPLEMENTED,
AUTOMATED_TEST_VERIFIED on the host (Linux and macOS CI); the App code IMPLEMENTED, BUILD_VERIFIED (CI simulator); never
run. Nothing is DEVICE_VERIFIED.
