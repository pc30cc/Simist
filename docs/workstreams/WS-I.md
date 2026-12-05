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
| `ConversationStore`: SMS from `sms_page` / `sms_event`, call log from `call_log_page`, `missed_call`; this iPhone's sends until the gateway lists them (by `operation_id`); conversations by number (spellings joined), threads, unread counts; bounded (5 000 messages, 500 call-log rows); `clear()` on unpair. Returns `PhoneNotice`s (received inbox message not held before, missed call not seen before; round 3, §8: also a message recovered by an SMS sync page) **only when `authenticated`** | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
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
  pairing. A sync page never notifies (superseded by round 3, §8: it notifies a message recovered after a lost event); a message id already held never notifies again; a sent or already-read message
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
> **iPhone, memory only (WS-I; round 3 persists one non-content item, §8.6):** the Android phone's SMS (≤ 5 000, address, text, time, box), call-log rows (≤ 500),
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

## 8. Round 3: a notice for SMS recovered by the cursor sync (2026-12-05)

- **Branch:** `ws-i/sync-recovered-notify` from `main` 6ac947b (a worktree of the coordinator's session); cloud
  container, Linux x86_64, Swift 6.3.3. No Mac, no phones, no SIM: nothing was built for iOS, installed or run here.
- **Source:** `evidence/EV-B04-BG-1.json` "corrections" (F2 refined). A real `sms_event` lost at a link drop comes back
  with the cursor sync each new authenticated session runs (MESSAGES.md §5.3; `CommandClient.sessionReady` marks every
  dataset; `SyncPacer` and `PhoneCenter.syncIfDue` ask for the pages), but `ConversationStore.observe` notified only
  `sms_event` RECEIVED: the message appeared in the list and the user was never told. On the phones the links dropped
  and came back within seconds while the iPhone was locked (B3, B5, B6), and in B7 iOS relaunched the app in the
  background as a new process on the gateway's next notification, and the event that woke it was lost.
- **Status words:** `SimCompanionPhone` (store logic, `SmsNoticeMark`, `SmsNoticeMarkFile`) and the additive
  `CommandClient.syncDataset(answering:)` are **IMPLEMENTED, AUTOMATED_TEST_VERIFIED on the host only** (Linux). The App
  changes (`PhoneCenter`, `LocalNotifier`, `LinkSessionModel`, two strings in en and fa) are **IMPLEMENTED, not built**
  in this session (Xcode only; read line by line). **Nothing is DEVICE_VERIFIED.** No wire, protocol or gateway change.

### 8.1 Behaviour (`ConversationStore`)

| Case | Result |
|---|---|
| A page answering the client's own SMS cursor sync request carries a message that is new to the iPhone (not held before the page, not notified before), in the inbox, unread, with a gateway id above the **notice mark** | the same notice as an `sms_event` RECEIVED (`.message`, identifier `sms-<id>`) |
| First full sync of a pairing: no mark (fresh pairing, reinstall, empty store with nothing stored, after `CURSOR_INVALID`) | silent; the mark is set to the sync's highest id when its last page (`has_more` false) arrives, not before, so an interrupted first sync is never taken for a recovery |
| `CURSOR_INVALID` for the SMS sync request (correlated) | the mark is forgotten (file deleted); the client's restart from an empty cursor is a first full sync. Another dataset's `CURSOR_INVALID` leaves it |
| Old history (id at or below the mark), read, sent / outbox / draft / failed / queued, already held, already notified | silent |
| `sms_event` then the page, or the page then the event (also across a relaunch for an event notice) | one notice: the event records its id in the mark until a page covers it; a page notice leaves the message held, so the event is not new |
| More than 3 recovered messages in one sync (its pages up to one without `has_more`) | a notice each for the 3 newest that fit; the others counted in one summary notice per sync (`.messageSummary`, identifier `sms-more-<first counted id>`, "N more new messages"), posted again with the new count; at most 4 entries per sync |
| Not the stored pairing's authenticated session; a page the client did not ask for (no tracked request, or an explicit fetch) | nothing notified, the mark untouched (unchanged guard) |
| Unpair, a new pairing committed, the debug unpair argument | `ConversationStore.clear()`: the stored mark goes with the rest |

### 8.2 Choices and why
1. **Order by gateway id, not time.** The gateway's SMS ids are its provider row ids, assigned in insertion order, and
   the cursor walks them in that order (`CommandRouter.onSync` → `smsAfter`, `_id ASC`). "Above the mark" therefore
   means "inserted after the newest message this iPhone knew", which is what the sync's cursor means too. Timestamps are
   wall-clock values that can move and are not what the cursor follows. Trade-offs: a row restored in
   bulk on the Android phone (new id, old date) that is unread would count as recovered (bounded by the cap); a new
   message that reuses the id of a deleted newest row is skipped by the gateway's own cursor anyway (pre-existing).
2. **The mark moves only with pages of the SMS cursor sync** (to the page's highest id once a first full sync has
   ended), never with events: an event for message N after a drop must not hide an earlier message whose event was
   lost and which the following page brings.
3. **Notified ids in the mark** (≤ 256, oldest dropped): an event notice is remembered until a page covers it, so the
   sync of a relaunched process does not notify it again; the event path also skips an id it finds there.
4. **Where the mark lives.** Today the iPhone persists no message state: `CommandClient.cursors`, the app's
   `OperationStore` (`MemoryOperationStore`) and the conversation store are memory only; the only per-pairing state
   kept across launches is the Keychain trust record, bound to the install id file (`InstallIdFile`: Application
   Support, excluded from backups, complete-until-first-user-authentication). The mark uses that file's mechanism and
   rules: `sc-sms-notice-mark-v1` next to it, written atomically, excluded from backups after every write (the file is
   deleted if that fails), readable by a background relaunch while locked (B7) but not before the first unlock (no
   session runs then: ADR-0009 decision 7). A delete and reinstall removes it with the container; a restore never brings
   it back. Not the Keychain (not a secret; Keychain items can outlive the app, which is why the install binding exists;
   Keychain protection is not changed), not `UserDefaults` (backed up: the old install marker was removed for that). It
   is read at first use, not at launch.
5. **The cursor stays in memory.** Persisting it alone would make a relaunch fetch only the gap into an empty
   in-memory list; the relaunch's sync starts from an empty cursor (the 90-day window) and the mark separates the gap
   from the history. A persistent message store and cursor remain open question 4.
6. **Wipe points** follow the pairing's: unpair (`LinkSessionModel.unpair` → `PhoneCenter.clear`), a new pairing
   committed (the PAIRING session's key confirmation, `linkPairingCode`, just before its READY and first sync, when the
   pairing state becomes PAIRED), the debug `-sc_pairing_unpair` argument, `CURSOR_INVALID` (SMS), and the container
   (reinstall). After a REPAIR_REQUIRED launch the trust is cleared and the mark stays until the next pairing is
   committed; no session can sync in between.
7. **Which request a page answers** comes from the client (`syncDataset(answering:)`, read before `receive` forgets
   the request), so a page or a `CURSOR_INVALID` of another dataset, an explicit fetch or an untracked page never
   moves or clears the SMS mark.

### 8.3 Files
`apps/ios/Sources/SimCompanionPhone/SmsNoticeMark.swift` (new: `SmsNoticeMark`, `SmsNoticeMarkStore`,
`MemorySmsNoticeMarkStore`, `SmsNoticeMarkFile`), `ConversationStore.swift` (`init(noticeMarks:)`,
`observe(_:client:)`, `observe(_:authenticated:answers:)` — the old call keeps its behaviour, pages silent —,
`PhoneNotice.messageSummary`, `clear()` wipes the mark), `SimCompanionCommands/CommandClient.swift`
(`syncDataset(answering:)`), `App/SimCompanion/Calls/PhoneCenter.swift` (the file store, the client entry, log line
`PHONE sms sync notices=N`: a count), `Messages/LocalNotifier.swift` (the summary: title "New messages", body "N more
new messages", log `NOTIFY posted kind=sms_summary`), `Link/LinkSessionModel.swift` (clear at a pairing commit and for
the debug unpair argument), `en.lproj`/`fa.lproj` (`messages.notification.more_title`,
`messages.notification.more %lld`), tests `Tests/SimCompanionPhoneTests/RecoveredNoticeTests.swift` (15 + 5) and one in
`CommandClientTests.swift`, mutation entries SN1–SN7, MESSAGES.md §5.3 (companion behaviour), ADR-0009 decision 6
(amendment).

### 8.4 Commands and results (this container; real outputs)

| # | Command | Tree | Result |
|---|---|---|---|
| 22 | `swift build --build-tests -j 3` | 6ac947b + edits | Build complete (89 s) |
| 23 | `swift test --filter "RecoveredNoticeTests\|SmsNoticeMarkFileTests\|ConversationStoreTests\|CommandClientTests"` | work | 58 tests, **1 failed**: my test expected the recovered sender's conversation first, but the page's sent message was newer; the test now looks for that sender's conversation with one unread |
| 24 | same filter | work | 58 tests in 6 suites passed |
| 25 | `swift build --build-tests` after touching the changed files | work | Build complete, no warning |
| 26 | key-parity script (Python): en and fa key sets, every `calls.`/`messages.` key used defined | work | 169 keys in each, equal sets, no duplicates; the two new keys defined (it also flagged `messages.copy_code %lld`, a false positive of its regex: that key is `%@`) |
| 27 | focused mutation check (a scratchpad helper that applies each entry as `mutation-smoke.sh` does, runs the filter of #23 without `CommandClientTests`, reverts with `git checkout`) | 59928f2 | SN1, SN2, SN3, SN5, SN6, SN7, S42, S43 caught, all reverted; **SN4 not caught** (the notified ids masked the held check) → test `aMessageAlreadyHeldIsNotNotifiedByAPage` added → SN4 caught, reverted |
| 28 | `swift test -j 3` (whole package) | 5a2fffd | **360 tests in 43 suites passed** (21 of them new) |

Not run: the full `scripts/mutation-smoke.sh` (its other suites need Gradle and the Android SDK), `scripts/test-protocol.sh`
(no protocol change), any Xcode or iOS simulator build (the App changes are unbuilt), anything on a phone.

### 8.5 Limits and suggested device cases
- After a relaunch the sync reads the 90-day history oldest first, at most 20 pages (1 000 messages) per session, so
  the gap (the newest ids) is notified only when the walk reaches it, possibly after many pages over BLE in the
  background, or in a later session if the history is larger. Asking for the newest page first, or a persistent store
  with its cursor, would shorten this (open question 4).
- Suggested cases for a real-SIM run (SIM-CONTROL-1 extension, the owner and a consenting sender): (1) link up, app
  in front or locked: one SMS → one notice (event); (2) locked, gateway out of range or Bluetooth off, one SMS, back in
  range → one notice after READY (sync), none for older messages; (3) as B7 (debug process end), then one SMS → the
  relaunched app posts one notice for it and none for the history; (4) five SMS during a drop → 3 notices and "2 more
  new messages"; (5) unpair and pair again → no notices for the history. Log lines to read: `LK1 PHONE sms sync
  notices=N`, `LK1 NOTIFY posted kind=sms|sms_summary ok=…`.

### 8.6 Proposed PRIVACY_DATA_MAP text (coordinator applies)
> **iPhone, persisted (WS-I §8):** the SMS notice mark: one file `sc-sms-notice-mark-v1` in Application Support (JSON:
> a version, the highest gateway SMS row id the sync delivered, up to 256 notified gateway row ids). No number, text,
> name or time. Excluded from backups; file protection complete until first user authentication; deleted on unpair, at
> a new pairing, on the SMS sync's `CURSOR_INVALID`, and by delete and reinstall (container). Never logged (the log
> lines carry counts).
