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
| `ConversationStore`: SMS from `sms_page` / `sms_event`, call log from `call_log_page`, `missed_call`; this iPhone's sends until the gateway lists them (by `operation_id`); conversations by number (spellings joined), threads, unread counts; bounded (5 000 messages, 500 call-log rows); `clear()` on unpair. Returns `PhoneNotice`s (received inbox message not held before, missed call not seen before; round 3, §8: also a message recovered by a page of the SMS sync or its gap fetch) **only when `authenticated`** | same | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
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
- Since the privacy fixes of round 1 (§8.15, repaired in §8.16): an `sms_event` that arrives in its session's opening
  for an SMS received before that session (the gateway's backlog) is listed and left to the sync's recovery (floor,
  mark, at most 3 notices and one summary per session); one whose arrival and date disagree (clock skew) is notified,
  at most 3 per session; Unpair and a new pairing remove this app's notifications.

### 2.5 Messages
- Conversations are keyed by `PhoneFormat.matchKey(address)` (last ten digits of a number; an alphanumeric sender
  lower-cased) so `+1 000 000 0001` and `0000000001` are one thread. Memory only.
- **Names** (since `claude/ios-contact-name`, 2026-12-08) are not found by that key: `ConversationStore.name(for:)`
  asks `ContactNameIndex` (`ContactNumberMatch`), first over the Android phone's contacts, then over this iPhone's own
  Contacts while "Use names from this iPhone's Contacts" is on (shell Settings > General; spec §18, off by default,
  iOS asks for access only then; PRIVACY_DATA_MAP C27). Digits of any script are folded to ASCII and separators
  dropped; a strong match is the same international number (`+`, `00` or the region's own international prefix, a
  national number expanded with the region's country code, the NANP 10-digit form) or the same digits as written; a
  weak match (the national significant number of a trunk-0 region, at least 9 digits) names a number only when one
  name has it and no strong match exists. Never a shared suffix alone: two country codes with the same national
  digits never match, and a short code (6 digits or fewer) matches only exactly. The region is this iPhone's (the
  protocol carries no SIM country yet).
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

**Applied by the coordinator** to `docs/PRIVACY_DATA_MAP.md` (as of 06ab9e8; rows C8–C10, C14, C16, C18) where the code matches; corrected there, because the code differs: Recents is on by default (`callsInPhoneRecents`), notification titles can be contact names, contacts are held, and notifications and Recents outlive Unpair (RC1, RC2, RC13).

**Since the privacy fixes of round 1 (§8.15; not checked on a device):** Recents is used only when the person turns on
"Show calls in the Phone app" (off when nothing is stored, RC1); Unpair and a new pairing remove this app's delivered
and pending notifications (RC2) and the command client's records (RC3); the unlisted sends and the USSD lines are
capped (RC4); the copy buttons write local copies that expire after 120 s (RC5). Recents entries made while the switch
is on still outlive Unpair.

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
  **"Show calls in the Phone app" switch** (`UserDefaults` `callsInPhoneRecents`, applied by replacing the provider
  configuration; default off since 84838ab, PRIVACY_DATA_MAP RC1 and §8.15; round 2 had it on) — this replaces round 1's
  `includesCallsInRecents = false` (Q3 answered).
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
  container, Linux x86_64, Swift 6.3.3 (the second review round, §8.8: Swift 6.4.3). No Mac, no phones, no SIM: nothing
  was built for iOS, installed or run here.
- **Source:** `evidence/EV-B04-BG-1.json` "corrections" (F2 refined). A real `sms_event` lost at a link drop comes back
  with the cursor sync each new authenticated session runs (MESSAGES.md §5.3; `CommandClient.sessionReady` marks every
  dataset; `SyncPacer` and `PhoneCenter.syncIfDue` ask for the pages), but `ConversationStore.observe` notified only
  `sms_event` RECEIVED: the message appeared in the list and the user was never told. On the phones the links dropped
  and came back within seconds while the iPhone was locked (B3, B5, B6), and in B7 iOS relaunched the app in the
  background as a new process on the gateway's next notification, and the event that woke it was lost.
- **Status words:** `SimCompanionPhone` (store logic, `SmsNoticeMark`, `SmsNoticeMarkFile`) and the additive
  `CommandClient` API (`syncDataset(answering:)`, `requestFetch`, `fetchDataset(answering:)`, `sessionNumber`) are
  **IMPLEMENTED, AUTOMATED_TEST_VERIFIED on the host only** (Linux). The App changes (`PhoneCenter`, `LocalNotifier`,
  `LinkSessionModel`, two strings in en and fa) are **IMPLEMENTED, not built** in this session (Xcode only; read line by
  line). **Nothing is DEVICE_VERIFIED.** No wire, protocol or gateway change; a gateway paging defect found in review is
  raised to the coordinator, not changed here (§8.7).

### 8.1 Behaviour (`ConversationStore`)

| Case | Result |
|---|---|
| A page answering the client's own SMS cursor sync request, or the store's gap fetch (below), carries a message that is new to the iPhone (not held before the page, not notified before: same id and timestamp), in the inbox, unread, with a gateway id above the **notice mark** and a timestamp at or after the mark's **time floor** | recovered: the same notice as an `sms_event` RECEIVED (`.message`, identifier `sms-<id>`), posted when the sync or fetch that brought it ends |
| First full sync of a pairing: no mark (fresh pairing, reinstall, empty store with nothing stored, after `CURSOR_INVALID`) | its first page is silent and sets the mark, stored at once: that page's highest id (0 for an empty page), and as time floor the iPhone's clock when it arrived. The rest of that sync (later pages, later sessions, a relaunched process with an empty cursor) is history by the floor: silent; a message that arrives meanwhile and whose event is lost is recovered like any other (§8.8 F2, F7) |
| The first page holds the oldest rows of the 90-day window, or none (no SMS in the window), or (a gateway built before merge 6c3e2c2, §8.7 F1) none or the few in-window rows among the oldest `page_size + 1`, with `has_more` false | the id mark is below history the iPhone never received; that history is older than the floor (silent), and the gap fetch's search (next row) raises the mark to it, usually in the pairing session |
| **Gap fetch**, each authenticated session while a mark exists, first in each round of requests (`PhoneCenter.syncIfDue`) | `sync_request.fetch_ids` [mark + 1, 2^63 − 1] (explicit fetch, no cursor), page after page while `has_more`, one request in flight (only the one sent last is waited for: §8.8 F3), 15 s time-out (a wall clock set back since the request counts as timed out: §8.9 F5), at most 10 pages (500 rows) per session, not renewed by a `CURSOR_INVALID` (§8.9 F7). When it can ask nothing more in the session (a cap, or the mark at 2^63 − 1) and its last request is answered or timed out, it ends and posts what it found (`fetchGapIfDue` returns the notices; `PhoneCenter.syncIfDue` posts them: §8.9 F3). Its pages move neither the client's cursor nor `needsSync`, and the pacer does not count them. After a relaunch (B7) the gap comes first, whatever the windowed cursor sync does. It also runs in the first full sync's session, once the first page has set the mark |
| **Search for the floor** (`Locate`): a gap fetch page with `has_more` whose newest row is older than the floor (the mark is below history) | one-row fetches (`fetch_ids` [y, 2^63 − 1], `page_size` 1): y = mark + 64, doubling while each finds history, then halving between the mark and the lowest y known to have none. A row older than the floor raises the mark to it (stored at once, so a search cut short goes on from there next session); the newest row older than the floor ends the fetch; no row, or one at or after the floor, sets the upper bound. When the bounds meet, the rows above the mark are paged as usual. Probe rows are neither listed nor notified (one after the floor must stay new for that paging), and no gap page with more above it lists its rows older than the floor (§8.9 F8; since §8.13 R3 also a page asked again or answered late); the last page (no `has_more`) also lists its rows inside the 90-day window (§8.14 S1). At most 64 probes per session; a cursor page that brings a row after the floor ends the search. Measured on the host fake gateway: 3 000 rows older than 90 days, 17 probes; 320 rows, 10; the fixed gateway's 1 200 rows in the window, 13 |
| A floor ahead of the iPhone's clock (set while the clock was ahead) | pulled back to the clock, and stored, when a gap fetch page or probe without `has_more` has just put the mark at the gateway's newest row (normally at the end of every session's gap fetch); never while the mark may be below history, so a clock reading before the pairing (set back by hand, reset) never opens it (§8.9 F1, F4). A floor behind the clock never moves (§8.8 F4) |
| `CURSOR_INVALID` for the SMS sync request (correlated) | the mark is forgotten (file deleted), a waiting recovery and the gap fetch are dropped (the answers to its requests in flight are ignored, §8.13 R4; before, they were listed, not notified); the client's restart is a first full sync. Another dataset's `CURSOR_INVALID` leaves it |
| Old history (id at or below the mark, or older than the floor: a bulk restore too), read, sent / outbox / draft / failed / queued, already held, already notified | silent |
| `sms_event` then a page, or a page then the event, for the cursor sync and the gap fetch alike (also across a relaunch for an event notice) | one notice: the event records id and timestamp in the mark until a page covers it; a page leaves the message held, so the event is not new |
| A new SMS that reuses the id of a deleted newest row (different timestamp) after its predecessor was notified from its event | notified, by its event or by a page |
| The recovered messages of one cursor sync or gap fetch | posted once, at its end (a page without `has_more`, the gap fetch's page cap, nothing more it can ask in the session, or an error answering it; a cursor page waits while the gap fetch is under way): the 3 newest by gateway id get a notice each, the others are counted in one summary (`.messageSummary`, identifier `sms-more-<lowest recovered id>`, "Other new messages: N"). At most 4 entries and 4 alerts per recovery; nothing is re-posted. Since §8.16 the bound is per authenticated session: at most 3 notices in the session, and one summary that a later recovery of the same session posts again (same identifier, the session's total) |
| The process ends before a recovery is posted | the stored mark stays below the waiting recovery, so the next process recovers those messages again |
| Not the stored pairing's authenticated session; a page the client did not ask for | nothing notified, no gap fetch, the mark untouched (unchanged guard) |
| Unpair, a new pairing committed, the debug unpair argument | `ConversationStore.clear()`: the stored mark, a waiting recovery and the gap fetch go with the rest |

### 8.2 Choices and why
1. **Gateway id first, a time floor behind it.** The gateway's SMS ids are its provider row ids, assigned in insertion
   order; the cursor and the explicit fetch walk them in that order (`CommandRouter.onSync` → `smsAfter`, `_id ASC`).
   "Above the mark" means "inserted after the newest row this iPhone knew". The id mark alone is only as good as the
   first full sync that set it, and the gateway can end that sync early (§8.7 F1), so the mark also keeps a floor: this
   iPhone's wall clock when the first full sync's first page arrived. Every row the gateway held then is history, and
   history is older than the floor whatever its id; Android stores a received SMS with its receive time. Both are set by
   that first page and stored at once (§8.8 F2, F7): the rest of the sync is history by the floor, so it needs no "first
   sync under way" state, which a process ending would lose. The floor is set once per mark (not moved forward by later
   pages: a page's clock is later than the gap messages it brings); it is pulled back to the iPhone's clock when the
   clock is seen behind it at a moment the gap fetch shows no row above the mark (§8.8 F4, §8.9 F1). Clock skew between
   the phones (both normally on network time) is bounded and only matters near pairing: if the Android clock is behind
   by S, a message whose event is lost in the first S after the first page stays silent (still listed: by the gap fetch's
   last page, §8.14 S1, or by the cursor sync); if it is ahead,
   rows received up to S before the first page that it did not hold could be notified when a later page brings them
   (capped). A bulk restore on the Android phone (new ids, old dates) is now silent (unless the floor was since pulled
   back below its dates: §8.5). Not chosen: never setting the mark after an empty first page (a phone with no SMS would
   then never get one, so never a recovery notice); a floor from the gateway's clock (none on the wire:
   `device_status.revision` happens to be its wall clock in `CommandRouter`, but MESSAGES.md only promises that it
   increases).
2. **The mark moves only with pages** of the SMS cursor sync and of the gap fetch (to the page's highest id once a mark
   exists) and with the search's probes (to a row older than the floor), never with events: an event for message N
   after a drop must not hide an earlier message whose event was lost.
3. **Notified ids in the mark** (≤ 256, oldest dropped), each with its message timestamp: an event notice is remembered
   until a page covers it, so the sync or gap fetch of a relaunched process does not notify it again; the timestamp
   tells it from a later SMS that reuses the id (the Android SMS table can reuse the id of a deleted newest row).
4. **Where the mark lives.** Today the iPhone persists no message state: `CommandClient.cursors`, the app's
   `OperationStore` (`MemoryOperationStore`) and the conversation store are memory only; the only per-pairing state
   kept across launches is the Keychain trust record, bound to the install id file (`InstallIdFile`: Application
   Support, excluded from backups, complete-until-first-user-authentication). The mark uses that file's mechanism and
   rules: `sc-sms-notice-mark-v1` next to it, written atomically, excluded from backups after every write (the file is
   deleted if that fails), readable by a background relaunch while locked (B7) but not before the first unlock (no
   session runs then: ADR-0009 decision 7). A delete and reinstall removes it with the container; a restore never brings
   it back. Not the Keychain (not a secret; Keychain items can outlive the app, which is why the install binding exists;
   Keychain protection is not changed), not `UserDefaults` (backed up: the old install marker was removed for that). It
   is read at first use, not at launch. The format of this branch was never released, so it keeps version 1; a file
   without the new fields reads as no mark (a silent first full sync).
5. **A gap fetch, not a persisted cursor.** Persisting the cursor would make a relaunch fetch only the gap into an empty
   in-memory list. The explicit fetch of [mark + 1, …] (already on the wire, served by `fetchRanges`) brings the gap
   without moving the cursor, which still loads the 90-day window for the list. It runs once per session, not only
   after a relaunch, because a cursor still walking old history (after a relaunch, or after the gateway's early end)
   would also reach a gap left by a later link drop last. Its range ends at 2^63 − 1 because the gateway reads ids as
   signed 64-bit (2^64 − 1 would be −1 there: an empty range over an unbounded query). 10 pages per session: a longer
   absence goes on in the next session. When the cursor is already at the newest row, the gap fetch repeats what the
   cursor page brings (usually nothing or a few messages): one small request per session, for one simple rule. It is
   sent before the cursor requests of the same round (`PhoneCenter.syncIfDue`, §8.8 F5), so the gateway, which answers
   in arrival order, answers it first; it also runs in the first full sync's session once the first page has set the
   mark, so the search below makes the mark precise while the pairing session is up.
6. **One post per recovery.** Posting per page re-posted the summary under the same identifier with sound on every page
   (iOS presents a replaced request again) and gave the individual notices to the first page's messages, while later
   pages carry the newer ones (pages ascend by id). Now the recovered messages of a cursor sync or gap fetch wait in
   memory (the 3 newest kept, the others counted; bodies are held in memory anyway) and are posted at its end. The
   delay only matters for a recovery of more than one page; a relaunch's gap is normally one page. The stored mark is
   held below a waiting recovery so that a process ending first loses nothing.
7. **Wipe points** follow the pairing's: unpair (`LinkSessionModel.unpair` → `PhoneCenter.clear`), a new pairing
   committed (the PAIRING session's key confirmation, `linkPairingCode`, just before its READY and first sync, when the
   pairing state becomes PAIRED), the debug `-sc_pairing_unpair` argument, `CURSOR_INVALID` (SMS), and the container
   (reinstall). After a REPAIR_REQUIRED launch the trust is cleared and the mark stays until the next pairing is
   committed; no session can sync in between.
8. **Which request a page answers** comes from the client (`syncDataset(answering:)` for a cursor request,
   `fetchDataset(answering:)` for an explicit fetch, read before `receive` forgets the request) and from the store's
   own gap fetch correlations, so a page or a `CURSOR_INVALID` of another dataset, or an untracked page, never moves or
   clears the SMS mark.
9. **Search for the floor instead of walking history** (§8.8 F1). When the first page left the mark below history (an
   empty or old windowed first page), the rows above the mark are mostly history, older than the floor. Ids follow
   insertion order and received SMS are dated on arrival, so "older than the floor" holds for every row below the first
   one after the pairing: a search over ids finds that row in about 2·log2(n) one-row requests (each one row of at most
   a few hundred bytes) instead of n/50 pages of up to 60 KB, with its progress stored in the mark at each step. Not
   chosen: leaving history pages out of the 10-page cap (it would walk the whole SMS store over BLE: 20 000 rows are 400
   pages); a `reconcile_request` for the newest id (not in the iPhone client, and its result is capped at 256 id
   ranges); asking the gateway's newest id at pairing (the same search, which would have to end in the pairing session,
   while the floor lets it run in any later session).

### 8.3 Files
`apps/ios/Sources/SimCompanionPhone/SmsNoticeMark.swift` (new: `SmsNoticeMark` with `floorMs` and timestamped
`notified`, `SmsNoticeMarkStore`, `MemorySmsNoticeMarkStore`, `SmsNoticeMarkFile`), `ConversationStore.swift`
(`init(noticeMarks:nowMs:)`, `observe(_:client:)`, `observe(_:authenticated:answers:)` — the old call keeps its
behaviour, pages silent —, `fetchGapIfDue(client:)` with the search for the floor (`Locate`, one-row probes; it returns
the notices of a fetch that ends there), `PhoneNotice.messageSummary`, `clear()` wipes the mark),
`SimCompanionCommands/CommandClient.swift` (`syncDataset(answering:)`, `requestFetch(_:ranges:pageSize:)`,
`fetchDataset(answering:)`, `sessionNumber`; an explicit fetch's page or error no longer touches `cursors` or
`needsSync`), `App/SimCompanion/Calls/PhoneCenter.swift` (the file store, the client entry, `fetchGapIfDue` first in
`syncIfDue`, posting what it returns, the pacer counts only cursor pages, log line `PHONE sms sync notices=N`: a count),
`Messages/LocalNotifier.swift` (the summary: title "New messages", body "Other new messages: N", log `NOTIFY posted
kind=sms_summary`), `Link/LinkSessionModel.swift` (clear at a pairing commit and for the debug unpair argument),
`en.lproj`/`fa.lproj` (`messages.notification.more_title`, `messages.notification.more %lld`), tests
`Tests/SimCompanionPhoneTests/RecoveredNoticeTests.swift` (suites `RecoveredNoticeTests`, `GatewayPagingNoticeTests`
with a fake gateway that pages as `CommandRouter.onSync` does, each test naming the gateway it models: as built before
merge 6c3e2c2 or as on main since, §8.10; `SmsNoticeMarkFileTests`) and two in `CommandClientTests.swift`, mutation entries
SN1–SN24, MESSAGES.md §5.3 (companion behaviour), ADR-0009 decision 6 (amendment). Round 4 (§8.11):
`SimCompanionPhone/SyncWindow.swift` (new), `ConversationStore.swift` (`OlderMessages`, `loadOlder`, `fetchOlderIfDue`,
`olderMessages`), `PhoneCenter.swift`, `MessagesView.swift`, en/fa strings, the tests named there, mutation entries
SW1–SW9 and SO1–SO16, MESSAGES.md §5.3 (a second companion paragraph). Fourth review (§8.12): `SyncWindow.request`,
`CommandClient.requestSyncID` (additive), the row at the mark and `markTopsHistory` in `ConversationStore`, nine tests,
mutation entries SW10–SW15 and SO17–SO22. Fifth review (§8.13): `ConversationStore` (gap pages list no history, stale
gap requests, the row at the mark after an empty cursor page and the ids below a deleted one, `clear()`), `PhoneCenter`
(`clear()`, `observe`, `loadMore`), the test harness, eight tests, mutation entries SN25–SN27 and SW16–SW19. Sixth
review (§8.14): `ConversationStore` (`gapPage`'s last page, `OlderMessages.offersTap`), `MessagesView`, three tests,
mutation entries SN28–SN30 and SO23.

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
| 29 | review of 59928f2: `CommandRouter.onSync`, `fill`, `fetchRanges`, `SyncCursor.decode`, `SmsProvider.after`, Kotlin and Swift `CatalogueValidator` fetch rules, `PhoneCenter.syncIfDue` read | 9396e78 | the gateway paging defect of §8.7 F1 confirmed in the code; `fetch_ids` [n, 2^63 − 1] is valid on both sides and paged with `has_more` by `fetchRanges` |
| 30 | `swift build --build-tests -j 2` | review edits | Build complete, no warning |
| 31 | `swift test --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests\|SmsNoticeMarkFileTests\|ConversationStoreTests\|CommandClientTests"` | review edits | 68 tests in 7 suites passed |
| 32 | focused mutation check (the helper of #27 with that filter, `-j 2`): SN1–SN13, S42, S43 one at a time, reverted with `git checkout` | aa4e185 | **15 of 15 caught, all reverted**; SN2 and SN9 crashed the test process at a force unwrap (caught, but not clean) → tests use `#require` → SN2 and SN9 again: caught with failing tests, no crash |
| 33 | `swift test -j 2` (whole package) | bbbfa96 | **369 tests in 44 suites passed**, no warning |
| 34 | the new tests of f9d72a9 against 4c81c69's `ConversationStore.swift` (`swift build --build-tests -j 2`; `swift test --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests"`), Swift 6.4.3 from here on | f9d72a9 tests, 4c81c69 store | **11 tests failed**, reproducing §8.8 F1 (`aLowMarkIsRaisedToTheFloorWithoutWalkingTheHistory` both cases, `aSearchCutShortGoesOnFromTheRaisedMark`, `probeRowsAfterTheFloorAreStillNotifiedByThePaging`), F2/F7 (`aFirstFullSyncIsSilentAndSetsTheMarkAtItsFirstPage`, `aFirstFullSyncThatSpansALinkDropRecoversWhatArrivedMeanwhile`, `theFixedGatewaysLongFirstSyncKeepsTheFloorAcrossSessionsAndRelaunches`, `noMarkMeansAFirstFullSync`), F3 (`aGapRequestAskedAgainIsTheOneWaitedFor`), F4 (`aFloorAheadOfTheClockIsPulledBackToIt`) and the changed intermediate marks of the two windowed-first-page tests |
| 35 | `swift build --build-tests -j 2`; `swift test -j 2 --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests\|SmsNoticeMarkFileTests\|ConversationStoreTests\|CommandClientTests"` | f9d72a9 | Build complete, no warning; 52 tests in 6 suites and 23 in 1 suite passed |
| 36 | probe counts on the host fake gateway (temporary prints, removed before the commit) | f9d72a9 | today's gateway: 320 old rows, 10 probes (12 requests in the session); 3 000 old rows, relaunch, 17 probes (20 requests); the fixed gateway: 3 000 old rows, relaunch, 7 probes (its windowed cursor page brought the new message and ended the search); 1 200 rows in the window, 13 probes (34 requests with the 20 cursor pages) |
| 37 | focused mutation check (`notify-tools/mutate-check3.sh` in the scratchpad: as #32 with Swift 6.4.3, `-j 2`, the filter of #35): SN1–SN19, S42, S43 one at a time, reverted with `git checkout` | f9d72a9 + b86159b entries | **21 of 21 caught** by failing tests (no compile error, no crash), **all reverted** |
| 38 | `swift test -j 2` (whole package) | b86159b | **376 tests in 44 suites passed**, no warning |
| 39 | the new tests of 053d847 against a2a0f79's `ConversationStore.swift` (an export; the harness patched only for the old `Bool` return of `fetchGapIfDue`): `swift build --build-tests -j 2`; `swift test --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests"`, the overflow test alone | 053d847 tests, a2a0f79 store | **8 tests failed**, reproducing §8.9 F1/F4 (`aClockBehindThePairingNeverOpensTheHistory` all 4 cases, `aWrongClockReadingIsNotStoredWhileTheMarkIsBelowHistory`, and the new cursor-page check of `aFloorAheadOfTheClockIsPulledBackToIt`), F3 (`idsNearTheSigned64BitMaximum`, fixed gateway), F5 (`aGapRequestIsAskedAgainWhenTheClockWentBack`), F7 (`aCursorInvalidDoesNotRenewTheSessionsGapAllowance`), F8 (`aFixedGatewayWithNoSmsInTheWindowListsNothing`, `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices`); F2: `aProbeRowAboveTheSigned64BitRangeDoesNotCrash` killed the test process ("Swift runtime failure: arithmetic overflow", signal 4) |
| 40 | `swift build --build-tests -j 2`; `swift test -j 2 --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests\|SmsNoticeMarkFileTests\|ConversationStoreTests\|CommandClientTests"` | 053d847 | Build complete, no warning; 59 tests in 6 suites and 23 in 1 suite passed |
| 41 | the third review's adversarial probe files (the verifier's `VerifierProbeTests`, `VerifierOverflowTests` enabled, `VerifierOrderTests`, `VerifierFuzzTests` with 400 seeds; the reviewer's `ReviewMarkProbes` P1–P8), harnesses patched only for the new return type, in a scratch copy | 053d847 | all pass but two: P8, whose patched harness asserted that `fetchGapIfDue` returns no notice (it now returns the waiting recovery once the 10-page cap is reached with the last request timed out: the intended end of F3; its own check, "asked again", passes), and `aStaleProbeAnswerDeliveredInTheNextSessionDoesNotHideTheMessage`, which fails the same on a2a0f79 (an answer replayed into a later session, which the link cannot deliver; not among the findings) |
| 42 | `swift test -j 2` (whole package) | 053d847 | **383 tests in 44 suites passed**, no warning |
| 43 | focused mutation check (`notify-tools/mutate-check4.sh` in the scratchpad: as #37, the filter of #40): SN1–SN24, S42, S43 one at a time, reverted with `git checkout` | 053d847 + ea224ff entries | **26 of 26 caught** by failing tests (no compile error, no crash), **all reverted**; each new entry fails the test named for it in §8.9 |

Not run: the full `scripts/mutation-smoke.sh` (its other suites need Gradle and the Android SDK), `scripts/test-protocol.sh`
(no protocol change), any Xcode or iOS simulator build (the App changes are unbuilt), anything on a phone.

### 8.5 Limits and suggested device cases
- **Gateway paging defect (§8.7 F1), on a gateway built before merge 6c3e2c2 (fixed on main, WS-C §4b; a phone not
  rebuilt since still has it):** on an Android phone with more than 51 SMS older than 90 days, the first sync's
  windowed page is empty with `has_more` false, so the messages list shows nothing from that sync (the gap fetch's
  history page and its probe rows are not listed: §8.9 F8; a pull to refresh then pages from the oldest row), and the
  mark starts at 0. The gap fetch's search raises it to the newest row in about 2·log2(n) one-row requests (on the
  host fake gateway: 3 000 rows, 17 probes), normally in the pairing session; until it has, a lost message's notice
  (and the message in the list) waits for it, at most 64 probes per session. The same defect cuts a first sync short
  when only a few of the oldest 51 rows are in the window. With the fixed gateway the first page holds the oldest rows
  of the window (or none, on a phone without SMS in 90 days), and the search does the same for the rest without
  listing anything outside the window.
- A gap of more than 500 rows is fetched over several sessions (a `CURSOR_INVALID` does not renew a session's 10 pages
  and 64 probes); its notices come at the end of each session's fetch.
- Recovered messages are posted when the sync or fetch that brought them ends; in a background wake (B7) that is one
  gap page after READY for a normal gap (after a search the pairing session did not finish: its remaining one-row
  requests first).
- **The search assumes ordered dates:** "older than the floor" must hold for every row below the first one that is not
  (ids in insertion order, received SMS dated on arrival). Rows inserted after the pairing with old dates (a backup
  restored on the Android phone, or its clock set back) while the mark is still below history can make it stop above
  a message that arrived after the pairing; if that message's event was lost it is listed, not notified. History is
  never notified either way (the floor, which a clock reading behind it lowers only once the mark is at the gateway's
  newest row: §8.9 F1).
- **The floor is the iPhone's clock** at the first page (no gateway clock on the wire, §8.2.1). If that clock was ahead
  of the gateway's, the floor is pulled back once the clock is seen behind it at the end of a gap fetch that reached the
  newest row (normally each session); a message whose event is lost before then stays silent (listed). A clock that
  reads behind the floor while the mark may be below history moves nothing. Once the mark is at the newest row the floor
  follows such a reading, so a row inserted later with an old date between that reading and the pairing (a backup
  restored on the Android phone) can be notified (at most 3 notices and a summary per session since §8.16, per recovery
  before); history of the first full sync cannot (every row above the mark was inserted after the pull-back).
- A message that reuses the id of a deleted newest row at or below the mark, and whose event is lost, is not
  recovered (the gateway's own cursor skips it too).
- Suggested cases for a real-SIM run (SIM-CONTROL-1 extension, the owner and a consenting sender): (1) link up, app
  in front or locked: one SMS → one notice (event); (2) locked, gateway out of range or Bluetooth off, one SMS, back in
  range → one notice after READY, none for older messages; (3) as B7 (debug process end), then one SMS → the relaunched
  app posts one notice for it in that wake and none for the history; (4) five SMS during a drop → 3 notices and "Other
  new messages: 2", each once; (5) unpair and pair again → no notices for the history; (6) an Android phone with many
  old unread SMS: pair, then drop and restore the link twice → no notices; (7) the same phone (or one with more than
  1 000 SMS in 90 days): pair, then as B7 (debug process end) one SMS → the relaunched app posts one notice for it in
  that wake, none for the history. Log lines to read: `LK1 PHONE sms sync
  notices=N`, `LK1 NOTIFY posted kind=sms|sms_summary ok=…`, and the gateway's `SYNC dataset=… count=…`.

### 8.6 Proposed PRIVACY_DATA_MAP text (coordinator applies)
> **iPhone, persisted (WS-I §8):** the SMS notice mark: one file `sc-sms-notice-mark-v1` in Application Support (JSON:
> a version, the highest gateway SMS row id the sync delivered, the iPhone's clock when the pairing's first full sync
> began, and up to 256 gateway row ids notified from their event, each with that message's gateway timestamp). No
> number, text or name. Excluded from backups; file protection complete until first user authentication; deleted on
> unpair, at a new pairing, on the SMS sync's `CURSOR_INVALID`, and by delete and reinstall (container). Never logged
> (the log lines carry counts).

**Applied by the coordinator** to `docs/PRIVACY_DATA_MAP.md` (as of 06ab9e8) as row C7; the code matches. Noted there: not deleted when only the gateway unpairs (RC14), and the backup flag is set just after the atomic write (RC16).

### 8.7 Review of 59928f2 (2026-12-05): findings and what was done
Seven findings (two blockers on one cause, one major, four minor), each checked against the code first.

| # | Finding | Verdict | Done |
|---|---|---|---|
| F1 (blocker, two reports) | The first full sync ends on the gateway's windowed first page: `CommandRouter.onSync` reads `smsAfter(last, size + 1)` and only then drops rows older than `min_timestamp_ms`; `fill` takes `has_more` from the filtered rows and `next_cursor` stays at `last` for an empty page; `PhoneCenter.syncIfDue` sends the window only while there is no cursor. The mark ends at 0 or a low id and the next session notifies months-old unread history | **Confirmed** (code read; reproduced by `GatewayPagingNoticeTests` against the old logic: mutation SN8 removes the floor and those tests fail) | Time floor in the mark (§8.2.1). The gateway defect is **not** changed here (task rule: no gateway change): raised to the coordinator with the fix options (apply `date >= ?` in the query, or take `has_more` and `next_cursor` from the rows read). Also not done: keeping the window on every page of a sync (no effect on notices once the floor exists; with today's gateway each windowed page would be cut the same way) |
| F2 (major) | After a relaunch the gap is not fetched in the relaunch session (the windowed page is empty with `has_more` false), and later only after the cursor walk reaches it, 1 000 rows per session | **Confirmed** | Gap fetch with `fetch_ids` (§8.2.5), additive client API; test `aRelaunchNotifiesTheGapInTheRelaunchSession` with the faithful gateway |
| F3 (minor) | The summary is re-posted with sound on every page of one sync | **Confirmed** (the store returned it per page; `LocalNotifier` sets `.default` sound; a re-added request is presented again) | One post per recovery (§8.2.6) |
| F4 (minor) | In a multi-page sync the individual notices go to the first page's newest, not the newest overall | **Confirmed** (the old test encoded it) | Same change: the 3 newest of the whole recovery; tests `aRecoveryIsPostedOnceAtItsEndWithTheNewestEach`, `aLargeRecoveryIsPostedOnceWithTheNewestEach` |
| F5 (blocker) | Same cause as F1, with suggested fixes (a) no mark after an empty first sync, (b) a stored time floor, (c) keep the window on every page | **Confirmed** | (b) done; (a) not done (with the floor it is not needed, and a phone without SMS would never get a mark); (c) not done (see F1) |
| F6 (minor) | Per-page cap, summary re-alerts, and the per-sync counters reset only by a page without `has_more`, so an abandoned sync carries its anchor and count into a later session | **Confirmed** | The per-sync counters are gone: a recovery is posted at its end and its summary is named after its own lowest id; one left waiting when a session ends is posted at the end of the next session's gap fetch (or by the next process, from the held-back mark) |
| F7 (minor) | A persisted notified id suppresses a later SMS that reuses the id of a deleted newest row, by event and by page | **Confirmed** (a regression of this branch for the cross-process case) | Notified entries carry the message timestamp; suppression needs both to match; test `aReusedIdIsNotifiedAgain` |

### 8.8 Second review (aa4e185, bbbfa96, 4c81c69; 2026-12-05): findings and what was done
Eight findings (one major, seven minor), each checked against the code first; F1–F4 reproduced with host tests that
fail on 4c81c69 (§8.4 #34). The gateway fix of `ws-t/sync-window-in-query` (window inside the provider query) was read
(2fe5060, b197bef) and modelled in the host fake gateway; the iPhone logic is tested against both gateways.

| # | Finding | Verdict | Done |
|---|---|---|---|
| F1 (major) | After a first full sync that left the mark at 0 (today's gateway with history older than 90 days; the fixed gateway with no SMS in 90 days), the gap fetch (10 pages per session) and the cursor walk (20) traverse the whole SMS store before a lost message: 3 000 rows took 4 sessions or 7 relaunches | **Confirmed** | The gap fetch searches for the floor's first row with one-row probes when one of its pages is all history, raising and storing the mark at each probe that finds history (§8.1, §8.2.9). Tests `aLowMarkIsRaisedToTheFloorWithoutWalkingTheHistory` (both gateways; the first relaunch notifies it, 17 probes), `aSearchCutShortGoesOnFromTheRaisedMark`, `probeRowsAfterTheFloorAreStillNotifiedByThePaging`; mutations SN14–SN16. The docs no longer promise more than this (F6) |
| F2 (minor) | A first full sync longer than a session never notifies a message that arrives during it (its later pages are first-sync history), and one longer than a process never sets a mark (the first sync's state was memory only) | **Confirmed** | The mark and floor are stored at the first page (§8.2.1); the rest of the sync is history by the floor; later pages recover. Tests `aFirstFullSyncIsSilentAndSetsTheMarkAtItsFirstPage`, `aFirstFullSyncThatSpansALinkDropRecoversWhatArrivedMeanwhile`, `theFixedGatewaysLongFirstSyncKeepsTheFloorAcrossSessionsAndRelaunches`; mutation SN17 |
| F3 (minor) | The gap fetch's in-flight test used the oldest unanswered request: after a timed-out request was asked again and the new one answered, every next page waited 15 s plus an unrelated trigger | **Confirmed** | Only the request sent last is waited for (`lastSent`); a late answer to an older one still counts. Test `aGapRequestAskedAgainIsTheOneWaitedFor`; mutation SN18 |
| F4 (minor) | The floor is one iPhone clock reading, kept for the mark's life: a clock ahead at pairing silences recoveries until the clock reaches it | **Confirmed; mitigated** | A floor ahead of the clock is pulled back to it when seen (stored), so recoveries are silent only until then. A gateway clock is not on the wire (`device_status.revision` is wall time only in today's `CommandRouter`, not in MESSAGES.md), so the residual is documented (§8.5). Test `aFloorAheadOfTheClockIsPulledBackToIt`; mutation SN19 |
| F5 (minor) | `PhoneCenter.syncIfDue` sent the gap fetch after the cursor requests, while the docs say it comes first | **Confirmed** (code read; the App is not built here) | Sent first. The host harness `AppRun.runSync` follows the same order |
| F6 (minor) | ADR-0009's "a background relaunch gets the gap in that wake" and MESSAGES.md's "gets the gap first" promised too much after a low mark; WS-I §8.5 called the cost BLE traffic only | **Confirmed** | With F1 the relaunch gets it in its first session; the ADR-0009 amendment, MESSAGES.md §5.3 and §8.5 now say what holds: within 10 pages of the mark, after a search of about 2·log2(n) one-row requests when the mark is low, and the delay while a search is unfinished |
| F7 (minor) | Same cause as F2: the mark only at a first sync's end, one session per process restarts it | **Confirmed** | As F2 |
| F8 (minor) | "%lld more new messages" reads "1 more new messages" for a recovery of exactly 4 | **Confirmed** (code path read; not run in the App) | English body without inflection: "Other new messages: %lld" (Persian unchanged: correct as is). A `.stringsdict` was not added: it could not be built or checked here |

### 8.9 Third review (f9d72a9, b86159b, a2a0f79; 2026-12-05): findings and what was done
Eight findings (all minor; two describe the same cause), each checked against the code first and reproduced with a
host test that fails on a2a0f79 (§8.4 #39; the overflow test crashes it). The fix is 053d847; the gateway was modelled
both as today (window applied after the row limit) and as fixed on `ws-t/sync-window-in-query`.

| # | Finding | Verdict | Done |
|---|---|---|---|
| F1 (minor, two reports with F4) | The floor pull-back of §8.8 F4 had no lower limit and was stored: one iPhone clock reading before the pairing (set back by hand, a reset), at any page while the mark was still below history, moved the floor to before the pairing; the search then stopped early and the paging notified unread history, also in later processes with a correct clock | **Confirmed** (reproduced on both gateways: clock at t0 − 30 days and at 0) | The floor is pulled back only when a gap fetch page or probe without `has_more` has just put the mark at the gateway's newest row (after that page's recovery is posted): every row above the mark is then inserted later, so none is history whatever the clock reads. The §8.8 F4 mitigation holds, since every session's gap fetch normally ends that way. Not done: a stored "mark reached the top" flag (the reviewer's suggestion), because a pull-back only helps messages that arrive after it, so pulling back at the end of the fetch instead of at its first page loses nothing and needs no file change; a bounded pull-back (it would still open history inside the bound). Tests `aClockBehindThePairingNeverOpensTheHistory` (both gateways, both clocks), `aWrongClockReadingIsNotStoredWhileTheMarkIsBelowHistory`; `aFloorAheadOfTheClockIsPulledBackToIt` now also checks that a cursor page leaves the floor. Mutations SN19 (retargeted), SN20. §8.5 says what remains: a row inserted after the pull-back with an old date (a restore) can be notified |
| F2 (minor) | A probe answer with a history row of id 2^64 − 1 while the search had its upper bound set the mark to `UInt64.max`, and `mark + 1` trapped (only a faulty or hostile paired gateway; Android ids are signed 64-bit) | **Confirmed** (the test process crashed) | Compared without adding (`hi − 1 <= mark`, hi ≥ 1); the gap fetch then has nothing to ask and ends (F3). Test `aProbeRowAboveTheSigned64BitRangeDoesNotCrash`. No mutation entry: a mutant that traps kills the test process |
| F3 (minor) | When nothing more could be sent in the session (the mark raised to 2^63 − 1 by a cursor page while the fetch was under way; the 10th page's answer lost), `fetchGapIfDue` refused but never ended the fetch, so a cursor sync's recovery was held for the rest of the session | **Confirmed** (fixed gateway: both notices only in the next session) | `fetchGapIfDue` returns `[PhoneNotice]` (was `Bool`): when it can ask nothing more (a cap, the mark at 2^63 − 1) and its last request is answered or timed out, the fetch ends and returns what it found; `PhoneCenter.syncIfDue` posts them (one line, App, not built here). A fetch that asked nothing in the session ends without posting (the cursor sync posts its own). Test `idsNearTheSigned64BitMaximum` (both gateways). Mutation SN24 |
| F4 (minor) | As F1, with P1/P2: one wrong reading during a single gap page was stored and opened history to a later process with a correct clock; WS-I §8.5 said "History is never notified either way" | **Confirmed** | As F1; P1 and P2 are the two tests named there; the §8.5 sentence now says how the floor moves |
| F5 (minor) | The gap request's 15 s time-out read the store's wall clock: a lost answer and then the clock set back kept the fetch waiting until the clock caught up, holding a cursor sync's recovery | **Confirmed** (reproduced: nothing asked again within 150 s) | The simpler of the two suggested fixes: a clock set back since the request was sent counts as a time-out. A clock that jumps forward only asks again early (one more request, within the caps). No second clock is injected. Test `aGapRequestIsAskedAgainWhenTheClockWentBack`. Mutation SN22 (and SN18 retargeted to the rewritten line) |
| F6 (minor) | MESSAGES.md §5.3 still promised the gap "in its first session, also after a low first mark" without the 10-page limit, although §8.8 F6 said it had been changed | **Confirmed** (the sentence had not been changed) | MESSAGES.md now says: in its first session when the gap is within 10 pages of the mark (after the search, if the mark was low); a larger gap goes on in later sessions; also "at most 10 pages per session", the floor rule of F1, that the search page and probe rows are not listed, that a `CURSOR_INVALID` does not renew the allowance, and that a fetch that can ask nothing more posts at its end |
| F7 (minor) | `forgetMark()` (SMS `CURSOR_INVALID`) reset the session's gap pages and probes counts: a second full allowance in the same session (24 requests in one session instead of at most 10 pages and 64 probes) | **Confirmed** | The new gap state keeps the session's `pages` and `probes`; its requests, search and end are dropped as before. Test `aCursorInvalidDoesNotRenewTheSessionsGapAllowance`. Mutation SN23 |
| F8 (minor) | A gap page was listed before deciding to search, so the first gap page after a low mark listed up to 50 of the phone's oldest SMS outside the 90-day window, also on the fixed gateway (a phone with no SMS in 90 days showed 50 old ones after pairing) | **Confirmed** | The gap page that starts the search lists only its rows at or after the floor (none with ordered dates), like probe rows; the cursor sync lists the history in its window. Tests `aFixedGatewayWithNoSmsInTheWindowListsNothing`; `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices` now expects an empty list (was 50 rows). Mutation SN21 |

### 8.10 Merge of main 63e54b9 (2026-12-05)
`git merge --no-ff main` (merge 5917213). Main brought the gateway's sync window inside the provider query (merge
6c3e2c2, WS-C §4b/§4c: `has_more` and `next_cursor` count only rows inside the window, a page with none leaves the
cursor, `fetch_ids` exactly the requested ids, not windowed, each range cut to itself), the gateway's Bluetooth off/on
recovery, the background run tooling and the unpair confirmation. One textual conflict: the `MUTATIONS` array of
`scripts/mutation-smoke.sh` (both sides appended after PB1), resolved as the union (SN1–SN24, then KB8–KB20, KS1–KS21,
PB2–PB14: 204 entries, every id unique, every target text once in its file; the baseline keeps `report_suite`,
`link_suite` and `reader_suite`). MESSAGES.md §5.3, ADR-0009 and the en/fa strings merged without overlap; §5.3's
companion paragraph and §8.1/§8.5 here no longer call the window defect today's gateway.

- **Both gateways stay covered**: an Android phone not rebuilt since 6c3e2c2 still pages as before. `FakeGateway` has no
  default model any more: every test states `windowInQuery` (false: before 6c3e2c2; true: main since, now also cutting
  each fetched range to itself as b197bef does). Tests that page from it and hold for both now run against both (the
  gap request asked again, the `CURSOR_INVALID` allowance, a process that ends before posting, a truncated first page,
  a search cut short, probe rows after the floor, the relaunch gap, a wrong clock reading, a probe row above 2^63 − 1,
  a large recovery; with `aLowMarkIsRaisedToTheFloorWithoutWalkingTheHistory`, `aClockBehindThePairingNeverOpensTheHistory`
  and `idsNearTheSigned64BitMaximum` already so). `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices` stays on the
  old gateway only (the fixed one lists that history's in-window rows); its fixed-gateway counterparts are
  `aFixedGatewayWithNoSmsInTheWindowListsNothing` and the new
  `withNoSmsInTheWindowALostMessageIsNotifiedInTheNextSession`.
- **Not changed here (WS-C §4b's iPhone follow-ups; both done in §8.11):** (a) when every SMS on the gateway is older than the
  window, the first windowed page is empty with cursor 0, `CommandClient` stores it and `PhoneCenter.syncIfDue` sends
  the window only without a stored cursor, so each later sync of that process walks the pre-window history from id 1
  (20 pages per session); (b) "Load older" sends `min_timestamp_ms` 0 with the stored cursor and reads only rows above
  it. For notices (a) costs no delay: that walk is history (at or below the mark the gap fetch's search raised, older
  than the floor), so it is silent, and a message whose event is lost is brought and notified by the next session's
  gap fetch, first in each round, not after the walk (`withNoSmsInTheWindowALostMessageIsNotifiedInTheNextSession`: on
  the fixed gateway with 3 000 old rows; with the gap fetch disabled, the SN9 mutation, it is notified only sessions
  later when the walk reaches it, and the test fails). The list still shows the walk's old rows and their cost in BLE
  traffic.
- **Status:** host-tested only, as §8; the App code (now also `LinkSessionView`'s unpair confirmation from main) is not
  built here. Nothing is DEVICE_VERIFIED.

### 8.11 Round 4: the SMS window until a row arrives; "Load older" below the oldest held (2026-12-05)
WS-C §4b's two iPhone follow-ups (§8.10, "Not changed here"). No wire change and no gateway change: both use what
MESSAGES.md §5.3 already defines (`min_timestamp_ms`, `fetch_ids`); §5.3 now has a companion paragraph saying how the
iPhone uses them. The logic is in `SimCompanionPhone` (host-tested); the App changes are a few lines (not built here).
Commits: 79a88dd (code, App, tests), d42c2f1 (one check for the unanswered cap, two tests), 90ee495 (mutation
entries), then these docs.

**(a) The SMS cursor sync keeps the window until a page brings a row** (`SyncWindow.swift`, new).
- *The defect, on the merged tree (3d6c391):* `CommandClient` stores the `next_cursor` of every cursor page, also of an
  empty one, and `PhoneCenter.syncIfDue` sent the window only without a stored cursor. On a phone whose SMS are all
  older than 90 days the fixed gateway answers the first windowed request with an empty page and the cursor at the
  start (its `SyncCursor.decode` reads an empty cursor and an encoded 0 alike); every later sync of that process asked
  from it without the window and paged the whole older history from id 1, 20 pages per session, into the list.
- *Rule:* SMS cursor requests carry `min_timestamp_ms` = the iPhone's clock − 90 days until a cursor page with at
  least one row has arrived since the client's cursor was last absent (a first sync, a relaunch, `CURSOR_INVALID`);
  then 0 for that cursor. Cursors are opaque, so "a page brought a row" is the iPhone's only sign that the cursor left
  the start. With the window in the gateway's read, a page with a row puts the cursor at that row and the sync goes on
  from it without the window (as the old rule did after its first page); an empty one leaves the cursor, so an all-old
  phone costs one empty page per sync. A wall clock before 1970 + 90 days sends no window, as before.
- *A gateway built before 6c3e2c2* (a phone not rebuilt since) reads the `page_size + 1` oldest rows from the cursor
  and only then drops rows outside the window, so its windowed page can be empty with `has_more` false while rows
  inside the window exist further up. With the window kept, its cursor sync would never reach them (the merged suite's
  `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices` failed with the plain rule). It is told apart without a wire
  change: `SyncWindow` keeps the newest SMS timestamp seen on this process's authenticated sessions (rows of every SMS
  page, the gap fetch's and probes' included, and received or changed events). A windowed request sent after such a
  timestamp at or above its `min_timestamp_ms` is *armed*; an armed request answered with an empty page shows that the
  window was not applied in the read (the gateway compares the same row date with the same bound, so the two clocks
  do not matter). The window is then dropped for that cursor and the SMS sync asked again at once (`SyncWindow.due`,
  added to the client's `needsSync` in `syncIfDue`): from there it pages from the start as before this round. On the
  fixed gateway an armed empty answer needs the seen row deleted (or re-dated) before the request; it then costs the
  old walk, nothing else. Only the answer to the armed request itself is judged, by its id (§8.12 F3). In the pairing
  process the gap fetch's search for the floor reads the newest rows; a relaunched process asks the row at the notice
  mark once its gap fetch has found nothing above the mark and its windowed page came back empty (§8.12 F2, §8.13 R6;
  the 50 ids up to the mark when that row was deleted, §8.13 R2). Either way, on an old gateway with SMS inside the
  window the walk starts at the next session's first cursor request, as before
  (`anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices`, `anSmsSeenInsideTheWindowTellsTheTwoGatewaysApart`,
  `aRelaunchStillListsTheSmsInsideTheWindow`).
- *Call log, checked and not changed:* after 6c3e2c2 (c13eb90) a call-log request whose cursor is empty or an encoded 0
  is the recent-calls read (`CommandRouter.onSync`, call-log branch): one page of the newest rows inside the window,
  `has_more` false, the cursor then at the call log's highest id when that page is sent whole and unchanged when it is
  empty (Kotlin `anAllOldCallLogGivesAnEmptyRecentPageAndKeepsTheCursor`). An all-old call log therefore costs the
  windowed empty page and then, from the still-empty cursor without the window, one page of its newest calls with the
  cursor moved to the top: one page once, never a walk. Its rule stays (window only without a stored cursor, none after
  "Load older calls"), now in `SyncWindow` (`theCallLogAndContactsKeepTheirWindowRule`). Contacts: no window.

**(b) "Load older messages" fetches the SMS just below the oldest one held** (`ConversationStore.loadOlder`,
`fetchOlderIfDue`, `olderMessages`, `OlderMessages`).
- *Before:* the button showed only at the session's 20-page cap and lifted it (with `min_timestamp_ms` 0 from the
  stored cursor), so it read rows above the cursor and never an older one.
- *Each tap* sends one explicit fetch: `fetch_ids` one range [lo, hi], no cursor, `min_timestamp_ms` 0, `page_size` 50
  (less when the list has less room), hi = the oldest gateway id held − 1, or below the lowest id earlier taps covered.
  Both gateways read a fetched range upwards from its first id and keep only rows inside it, so a range of page_size
  ids is exactly the next page down where ids are dense. A page with rows ends the tap: one page per tap.
- *Empty range* (deleted rows leave id gaps): the same tap asks one 8 times wider just below it (`fetchOlderIfDue`,
  called by `syncIfDue` after each change of the client), at most 5 times; the 5th reaches id 1 (widths 50, 400, 3 200,
  25 600, 204 800, then down to 1). A range down to id 1 that comes back empty means nothing older: the row says
  so and taps ask nothing; one with rows is the last page.
- *A range wider than a page* that holds more rows comes back with its lowest rows and `has_more`: they are listed and
  the next tap asks the rest of that range (from the last id sent + 1) first, so no row is skipped. Until those taps,
  the list has a hole between that page and the rows held above it (the thread is ordered by date and the hole fills
  from below); not seen with dense ids.
- *Never notified:* these pages go to `olderPage`, never to the notice path. Rows at or below the mark or older than
  the floor are listed; a row above the mark dated at or after the floor (possible after a relaunch when the rows held
  came from events) is not listed there: the gap fetch or the cursor sync lists it and notifies it if it is a lost
  message (`aMessageAboveTheMarkIsLeftForTheSyncToNotify`). The client's cursor and `needsSync`, the mark and its floor
  never move (an explicit fetch, §8.3).
- *No SMS held:* the first range ends at the notice mark once the gap fetch has found nothing above it in this process
  (§8.12 F1; mark 0 then means nothing older). Before that (no first page yet, the gap fetch's answer not in, its
  search under way, or after `CURSOR_INVALID`) nothing is asked; the row says "Older messages can be loaded once the
  sync has finished". Not connected or not served: no row (as before).
- *Bounds:* one request in flight per tap and at most 6 per tap; at most 4 unanswered requests per session (`.loading`
  until one is answered or the session ends); a request without an answer after 15 s ends its tap (its late answer
  still counts; a second answer for the same range is listed only); requests die with the session; a refused request
  (an `ErrorReport`) ends its tap and teaches nothing; a page never asks more rows than the list has room for
  (`maxMessages` 5 000; full: "The list holds as many messages as it can"). What is known below is two numbers (the
  lowest id covered, the rest of a cut range), dropped by `clear()`; the SMS `CURSOR_INVALID` drops the first with the
  mark and keeps the rest of a cut range (§8.12 F5).
- *Cap:* a sync capped in one session (more than 1 000 SMS inside the window; after a relaunch it starts again at the
  window's oldest row) goes on at the next session or with a pull to refresh (`refresh()` resets the pacer); since §8.13
  R7 a "Load older messages" tap at the cap also lifts it (the newer rows first, as the button did before), besides its
  page below; since §8.14 S2 the tap is offered at the cap whatever is older (with every SMS inside the window the row
  said "nothing older" without a button). "Load older calls" is unchanged.

**App (not built here).** `PhoneCenter`: `historyWindowMs`/`fullHistory` replaced by a `SyncWindow` that sees each
envelope first in `observe` and gives each cursor request its `min_timestamp_ms`; `syncIfDue` calls `fetchOlderIfDue`
after the gap fetch and adds `window.due` to `needsSync`; `loadMore(.sms)` calls `store.loadOlder` (at the cursor sync's
cap it also lifts it since §8.13 R7; the call log as before). `MessagesView`: when connected and the gateway serves the
SMS sync, the last row is the button or a footnote for `.loading`, `.unknownOldest`, `.nothingOlder`, `.full` (the
button also at the cursor sync's cap, `OlderMessages.offersTap`, since §8.14 S2). en/fa:
`messages.more.loading`, `.none`, `.unknown`, `.full`.

**Tests** (`RecoveredNoticeTests.swift`; the harness shows each envelope to a `SyncWindow` before the store and the
client, as `PhoneCenter` does, and `runSync` also calls `fetchOlderIfDue` and uses `window.due`/`sinceMs`). In
`GatewayPagingNoticeTests`: `anAllOldSmsHistoryIsNotWalkedAtEverySync` (both gateways),
`anSmsSeenInsideTheWindowTellsTheTwoGatewaysApart` (both), `theSmsWindowStaysUntilACursorPageBringsARow`,
`theCallLogAndContactsKeepTheirWindowRule`; changed: `withNoSmsInTheWindowALostMessageIsNotifiedInTheNextSession` (the
lost message still notified once by the gap fetch; now also: the next cursor request carries the window, then 0, and
the list holds that message only instead of the walk) and `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices`
(the first request after the drop is windowed, the rest are not). New suite `LoadOlderTests`:
`eachTapListsThePageJustBelowTheOldestHeld` (both), `anEmptyRangeWidensBelowItselfAndOnlyIdOneEndsTheSearch` (both),
`aRangeTheGatewayCutShortIsFinishedByTheNextTap`, `aMessageAboveTheMarkIsLeftForTheSyncToNotify`,
`withoutAHeldSmsATapSaysSoAndAsksNothing`, `aRequestWithoutAnswerEndsItsTapAndOnlyOneAnswerMovesWhatIsKnown`,
`unansweredRequestsAreBoundedPerSession`, `aRefusedRequestEndsItsTapAndTeachesNothing`, `aFullListAsksNoOlderRow`.
Mutation entries SW1–SW9 (`SyncWindow`), SO1–SO16 (the older fetch).

**Limits.**
- On a gateway built before 6c3e2c2, the cursor sync stays windowed (empty pages) until an SMS dated inside the window
  has been seen in the process; the walk from id 1 then starts at the next session's first cursor request. In the
  pairing process the gap fetch's search sees the newest rows; a relaunched process asks the row at the mark in its
  first session (§8.12 F2), or the 50 ids up to it when that row was deleted (§8.13 R2), so the recent SMS are listed
  by its second session; a search cut short by its caps delays it by sessions. With those 50 ids all deleted too, the
  recent SMS wait for a new SMS (its event) or a "Load older" tap (both bring a dated row).
- On a phone whose SMS are all older than 90 days the sync lists none of them (before: the walk filled the list with up
  to 1 000 old rows per session); "Load older" lists them from the notice mark down, 50 per tap (§8.12 F1). The list
  holds at most 5 000.
- A range the gateway cuts short (a range wider than a page with more rows, or a page cut by the byte budget) leaves a
  hole until the next tap asks its rest; the rest is kept across an SMS `CURSOR_INVALID` (§8.12 F5).
- The list and the cursors are memory only: after a relaunch "Load older" starts again from the oldest row held in
  that process, or with none held from the mark once that process's gap fetch has found nothing above it.
- `.loading` is computed when the list is drawn: after the 15 s time-out the button comes back at the next redraw
  (any change of the command client redraws it).

**Commands and results** (this container; real outputs; numbering goes on from §8.4).

| # | Command | Tree | Result |
|---|---|---|---|
| 44 | `swift build --build-tests -j 2`; `swift test --skip-build --filter "RecoveredNoticeTests\|GatewayPagingNoticeTests\|LoadOlderTests\|SmsNoticeMarkFileTests\|ConversationStoreTests\|CommandClientTests"` | 79a88dd | first build: one compile error in a new test (`try` inside `&&` in `#expect`), fixed; then 71 tests in 7 suites and 23 in 1 suite passed |
| 45 | `swift test -j 2` (whole package) | 79a88dd | **395 tests passed** (221 / 117 / 23 / 11 / 23 in 45 suites) |
| 46 | fail before, (a): `SyncWindow`'s SMS rule replaced in place by 3d6c391's (`absent ? since : 0`), filter `RecoveredNoticeTests\|GatewayPagingNoticeTests\|LoadOlderTests`, then restored (sha256 checked) | 79a88dd + stand-in | **5 tests failed** (32 issues): `anAllOldSmsHistoryIsNotWalkedAtEverySync` (both gateways), `anSmsSeenInsideTheWindowTellsTheTwoGatewaysApart` (both; on the old gateway only its first-request window check), `theSmsWindowStaysUntilACursorPageBringsARow`, `withNoSmsInTheWindowALostMessageIsNotifiedInTheNextSession` (window and list; its notice check passes), `anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices` (the first request's window); every notice test passed |
| 47 | fail before, (b): `loadOlder` and `fetchOlderIfDue` made no-ops (no older fetch), same filter, then restored (sha256 checked) | 79a88dd, then d42c2f1 | 79a88dd: **6 of 7** `LoadOlderTests` failed (33 issues); d42c2f1: **8 of 9** failed (50 issues). `withoutAHeldSmsATapSaysSoAndAsksNothing` passes both times: it checks that nothing is asked, which a no-op also does; SO11 shows it catches a tap that asks |
| 48 | the filter of #44 | d42c2f1 | 73 tests in 7 suites and 23 in 1 suite passed |
| 49 | focused mutation check (scratchpad `mut/run.sh`: each entry applied alone as `mutation-smoke.sh` does, `swift build --build-tests -j 2`, the filter of #46, the two source files restored from saved copies and sha256 checked): SW1–SW9, SO1–SO16 | d42c2f1 (SO2, SO4, SO12 re-run after their targets were made free of `\|`; the 22 others on the same tree before the `leftForTheSync` helper, which only SO2 touches) | **25 of 25 caught** by failing tests (no build failure, no crash), all restored |
| 50 | the entries checked: `check_mutations.py` (ids, targets once in their files), and each new entry parsed by bash's `IFS='\|' read` compared with the intended texts | 90ee495 | 229 entries, ids unique, nothing bad; 25 of 25 parse as intended |
| 51 | `swift test -j 2` (whole package) | d42c2f1 | **397 tests passed** (221 / 119 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 52 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`) | 90ee495 | **exit 0** in 1 min 31 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 397 tests passed, differential 4 041 checks with 0 failures |
| 53 | en/fa key parity (Python): key sets equal, no duplicate, every `messages.more*` key that `MessagesView` uses defined | 90ee495 | 177 keys in each, equal, the four new ones defined |

**Not checked:** the App changes are not compiled (no Xcode or simulator here; `PhoneCenter`, `MessagesView`, the
strings were read, not built); nothing ran on a phone, so nothing here is device evidence; the full
`scripts/mutation-smoke.sh` was not run (its Gradle suites need the Android SDK; the 25 new entries were run one at a
time with the focused filter, not the whole package); the Android app tests and lint were not re-run (no Kotlin
change). **Status:** host-tested only. Suggested device cases: (1) a phone with no SMS in 90 days: pair, drop and
restore the link twice → each sync one empty SMS page (gateway log `SYNC … count=0`), the list empty;
"Load older" lists 50 old messages per tap, no notice, and after the oldest says there is nothing older; (2) then one
new SMS while linked → one notice, listed; after the next drop the sync goes on without the window; (3) a gateway
not rebuilt since 6c3e2c2 with old and recent SMS: the recent ones appear by the second session, no notice for them,
also when the iPhone app is relaunched first (its first session asks the row at the mark: one `fetch_ids` of one id;
of the 50 ids up to it when the newest SMS was deleted on the Android phone first, §8.13);
(4) case (1) after a relaunch of the iPhone app: "Load older" is offered once the first session's gap fetch has
answered, and its first tap asks the 50 ids up to the mark.

### 8.12 Fourth review (79a88dd, d42c2f1, 90ee495, d31f2c9; 2026-12-05): findings and what was done
Five reports, four causes (two major reports of the same cause, three minor), each checked against the code first and
reproduced with a host test that fails on d31f2c9's sources (#54). The fix is a010b09 (code, App line, strings,
tests); then 9568513 (mutation entries, a test for a deleted row at the mark), then these docs. Both gateway
models as in §8.10.

| # | Finding | Verdict | Done |
|---|---|---|---|
| F1 (major, two reports) | On a phone whose SMS are all older than the window nothing is ever held (the windowed cursor page is empty, the gap fetch's search lists no history, §8.9 F8), and `olderStep` needed a held SMS: "Load older" never started and the row said "Older messages can be loaded once a message is listed" for good, on both gateways, in the pairing process and after every relaunch, against §8.11 Limits and device case (1) | **Confirmed** (both gateways) | With no SMS held the first range ends at the notice mark once the gap fetch has found nothing above the mark in this process (`markTopsHistory`: set where a gap page or probe without `has_more` puts the mark at the newest row, the two places where the floor may be pulled back; false at launch and after `CURSOR_INVALID`). Not the bare mark as suggested: a stored mark can still be below history (a search cut short, then a relaunch), and starting there would leave the history between it and the window unasked for good (`aMarkBelowHistoryIsNoStartForLoadOlder` fails with the suggested line). Mark 0 with nothing above: "nothing older". `withoutAHeldSmsATapSaysSoAndAsksNothing` keeps its stored mark (before the gap fetch's answer it is no start) and says why. en/fa `messages.more.unknown`: "…once the sync has finished". Tests `anAllOldPhoneLoadsOlderMessagesFromTheMark` (both gateways; pairing and relaunch: [251, 300] first, then down to [1, 50], 300 rows, no notice, mark and cursor unchanged), `aMarkBelowHistoryIsNoStartForLoadOlder`, `aGatewayWithoutSmsHasNothingOlder`, `aCursorInvalidForgetsWhereHistoryEnds`. Mutations SO11 (retargeted), SO17, SO20, SO21 |
| F2 (minor) | On a gateway built before 6c3e2c2, after an iPhone relaunch the gap fetch from the stored mark sees no row, so nothing is seen in the process, no windowed request is armed and the recent SMS inside the window are never listed in that process until a new SMS arrives (§8.11's "the pairing session's gap fetch normally sees the newest rows" holds only in the pairing process; device case (3) fails after a relaunch) | **Confirmed** (old gateway: none of the 20 recent SMS held after 4 sessions) | Once the gap fetch has found nothing above the mark and no SMS row has been seen in the process, the store asks the row at the mark: `fetch_ids` [mark, mark], `page_size` 1, once per session until a row is seen (a deleted row comes back empty: asked again in the next session, never twice in one). Never listed (an all-old phone's list stays empty) or notified; moves nothing; a refusal teaches nothing. `SyncWindow` sees its date, so the next session's windowed request is armed and, empty, starts the walk: the recent SMS by the relaunched process's second session, as before §8.11. Sent by the store, not by `SyncWindow` as suggested, so that its row is not listed (the store lists any page it did not ask for). Tests `aRelaunchStillListsTheSmsInsideTheWindow` (both gateways; the fixed one lists them from the first windowed page and asks no row alone), `aDeletedRowAtTheMarkIsAskedOncePerSession`. Mutations SW11–SW15 |
| F3 (minor) | `smsArmed` described the last SMS request sent but was applied to any SMS cursor answer: the empty late answer of an earlier, unarmed request (read before a new SMS) that arrives while a later armed request is in flight dropped the window and set `due`; with the link lost before the armed answer, the next session paged the whole old history from id 1 without the window | **Confirmed** (fixed gateway: 20 unwindowed requests, 1 001 rows held in the next session) | `SyncWindow.request` sends the cursor request (`CommandClient.requestSyncID`, additive; `requestSync` is now its `!= nil`) and keeps the id of an armed one; only the page answering that id is judged; the next SMS request sent replaces it. Not cleared on an error answer (that id never comes again). `PhoneCenter.syncIfDue` sends through `window.request` (App, not built here). Test `anEarlierRequestsEmptyAnswerIsNotTakenForTheArmedOnes`. Mutations SW4, SW5 (retargeted), SW10 |
| F5 (minor) | `top = min(oldest held, below)` took every id between as covered: (1) a late answer of another, wider range with `has_more` was listed, and its rows put the oldest held below the unsent rest of that range, never asked; (2) an SMS `CURSOR_INVALID` dropped `pending`, so the next tap started below the listed rows of a cut range. §8.11's "Holes cannot come from a range of page_size ids" was wrong for (2) | **Confirmed** (1: rows 600–899 never listed; 2: rows 81–100) | (1) Another answer (`range != asked`) that came with `has_more` is not listed (its rows come again with the taps that reach them); a whole one is listed only, as before (its range reaches what is covered). (2) `forgetMark` keeps `pending` (asking it is always safe; `below` is still dropped, as `anEmptyRangeWidensBelowItselfAndOnlyIdOneEndsTheSearch` checks); `clear()` drops both, as before. Not chosen: `top` from `below` alone (rows the old gateway's walk listed would be asked again, and "nothing older" never shown after a walk). Tests `aLateAnswerOfACutWiderRangeLeavesNoRowUnasked`, `aCursorInvalidKeepsTheRestOfACutRange` (also: `clear()` drops it). Mutations SO7, SO8 (retargeted), SO18, SO19, SO22 |

**Commands and results** (this container; real outputs; numbering goes on from §8.11).

| # | Command | Tree | Result |
|---|---|---|---|
| 54 | fail before: d31f2c9 exported (`git archive`), the eight new tests added to its test file with its own harness (`requestSync` with `SyncWindow.sinceMs`, as `PhoneCenter.syncIfDue` sent then), clean build, the filter of #44 | d31f2c9 + new tests | **8 tests failed** (33 issues): `anAllOldPhoneLoadsOlderMessagesFromTheMark` (18: 9 on each gateway; never `.available`, no tap asks), `aRelaunchStillListsTheSmsInsideTheWindow` (3, old gateway: no row asked alone, the 20 recent SMS not listed), `anEarlierRequestsEmptyAnswerIsNotTakenForTheArmedOnes` (3: `due` set, the next request without the window, history listed), `aCursorInvalidForgetsWhereHistoryEnds` (3), `aMarkBelowHistoryIsNoStartForLoadOlder` (2), `aCursorInvalidKeepsTheRestOfACutRange` (2: [81, 100] never asked), `aGatewayWithoutSmsHasNothingOlder` (1), `aLateAnswerOfACutWiderRangeLeavesNoRowUnasked` (1: 600–899 missing); the 73 others passed |
| 55 | `swift build --build-tests -j 2`; the filter of #44 | a010b09 | first build: one compile error in the harness (a mutating call inside `#expect`), fixed; then 81 tests in 7 suites and 23 in 1 suite passed |
| 56 | `swift test -j 2` (whole package) | a010b09 | **405 tests passed** (221 / 127 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 57 | `aDeletedRowAtTheMarkIsAskedOncePerSession`: fail before (added to the export of #54, run alone), then the filter of #44 | d31f2c9 + that test; 9568513 | before: **failed** (5 issues: the row at the mark not asked alone in sessions 1–3, then no "Load older" start); after: 82 tests in 7 suites and 23 in 1 suite passed |
| 58 | the entries checked: `check_mutations.py` (ids, targets once in their files, no no-op), each new or retargeted entry parsed by bash's `IFS='\|' read` and its target counted in its file, the runner's parse of all entries compared with the committed script's; `bash -n` | 9568513 | 241 entries, ids unique, nothing bad; 17 of 17 (SW4, SW5, SO7, SO8, SO11, SW10–SW15, SO17–SO22) parse as intended, each target once; the parses are the same; syntax ok |
| 59 | focused mutation check (scratchpad `r4fix-mut/run.sh`: each entry applied alone as `mutation-smoke.sh` does, `swift build --build-tests -j 2`, the filter of #44, the four source files `ConversationStore`, `SyncWindow`, `SmsNoticeMark`, `CommandClient` restored from saved copies and sha256 checked): SW1–SW15, SO1–SO22, SN1–SN24, S38–S43 | a010b09 sources, 9568513 tests | **65 of 67 caught** by failing tests (no build failure, no crash), all restored. S40 and S41 (`CommandClient.inUse`, not changed here) are not caught by that filter: their tests are in `LinkDriverTests` |
| 60 | S40 and S41 again, same runner with the filter `LinkDriverTests\|CommandClientTests` | same | **2 of 2 caught** (`anActiveCallDefersRenewalForTheWholeCall`, `aPendingCommandDefersRenewalUntilItsResult`), restored |
| 61 | `swift test -j 2` (whole package) | 9568513 | **406 tests passed** (221 / 128 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 62 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`) | 9568513 | **exit 0** in 1 min 32 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 406 tests passed, differential 4 041 checks with 0 failures |
| 63 | en/fa key parity (Python): key sets equal, no duplicate | a010b09 | 177 keys in each, equal; `messages.more.unknown` changed in both |

**Not checked:** the App line (`PhoneCenter.syncIfDue` sends through `window.request`) and the two strings are not
compiled (no Xcode or simulator here: read, not built); nothing ran on a phone, so nothing here is device evidence;
the full `scripts/mutation-smoke.sh` was not run (its Gradle suites need the Android SDK and time; the 67 entries
above ran one at a time with focused filters); the Android app tests were not re-run (no Kotlin change). F3's race
(an earlier request's late empty answer while a later armed one is in flight) is host-tested only and cannot be
forced by hand. **Status:** host-tested only. Device cases: §8.11's (1)–(4); (3) after a relaunch and (4) are the
cases this review adds.

### 8.13 Fifth review (a010b09, 9568513, c18f20c; 2026-12-05): findings and what was done
Eight reports, seven causes (R5 is R1 again; R8 is on main too), each checked against the code first and reproduced
with a host test that fails on c18f20c's sources (#64–#66). The fixes are 9dc8644 (store, three App lines, harness,
tests) and d0efee8 (the deleted-row flag kept across `CURSOR_INVALID`, dropped by `clear()` only; an error answering a
stale request ignored too); then f6deb68 (mutation entries), then these docs. Nothing new grows: the two new flags are
per process, `.stale` requests are the session's bounded requests relabelled and go with the session. The harness now
follows the App more closely (this is what hid R6): `AppRun.runSync` answers the requests one at a time in the order
sent and runs the `syncIfDue` steps after each envelope (as `commandsChanged` does after every `receive`); `deliver`
tells the pacer of a `CURSOR_INVALID` answering a cursor request; `clear()` renews the window; `loadMore` lifts the cap
as `PhoneCenter.loadMore` does. `FakeGateway` has an epoch (a cursor of another epoch is answered `CURSOR_INVALID`, as
`SyncCursor.decode` refuses it) and can delete rows. Both gateway models as in §8.10.

| # | Finding | Verdict | Done |
|---|---|---|---|
| R1 (minor; R5 the same) | `PhoneCenter.clear()` kept the `SyncWindow`: after an unpair and a new pairing in one process the new phone's first windowed request was armed by the earlier phone's dates, an all-old fixed gateway answered it empty, the window was dropped and the sync walked that history from id 1 (the defect of §8.11 (a), back for the rest of the process). `ConversationStore.clear()` kept `seenSms` | **Confirmed** (both gateways) | `PhoneCenter.clear()` renews the window (App, not built here; the call log's "everything" flag goes with it, right for a new pairing); `ConversationStore.clear()` drops `seenSms` and the two new flags below. Test `aNewPairingInTheSameProcessStartsAFreshSyncWindow` (both gateways: phone A with 20 recent SMS, unpair, phone B with 3 000 old ones and another epoch: A's cursor refused, then windowed requests only, nothing listed). The store-side resets are not covered by a test (no case found where they change what is asked or listed today) |
| R2 (minor) | On a gateway built before 6c3e2c2 a deleted row at the mark (the newest SMS deleted on the Android phone) made the one-id request empty in every session: no row seen, no windowed request armed, the recent SMS never listed in a relaunched process until a new SMS or a "Load older" tap; §8.11 said "delays it by sessions" | **Confirmed** (old gateway: rows 301–319 not listed after 8 sessions) | An empty answer to that request is followed in the same session by the 50 ids up to the mark (`fetch_ids` [max(1, mark − 49), mark], `page_size` 50), then that range once per session until a row is seen (`markRowGone`, per pairing). Never listed or notified; `SyncWindow` sees their dates. No further widening as "Load older" does (suggested): the gateway reads a range upwards, so a wider range's page brings its oldest rows, not the newest date. Residual (§8.11 Limits): those 50 ids all deleted too. Tests `aDeletedRowAtTheMarkIsFollowedByTheIdsJustBelowIt` (replaces `aDeletedRowAtTheMarkIsAskedOncePerSession`), `aDeletedRowAtTheMarkStillLetsARelaunchListTheSmsInsideTheWindow` (both gateways: listed by the second session on the old one, the first on the fixed one). Mutations SW12 (retargeted), SW18, SW19 |
| R3 (major) | A gap page answered after the search had started (the second answer of a page asked again after its time-out) or after the gap fetch had ended (a late answer) was listed whole, history included; on an all-old phone "Load older" then started below those rows and said "nothing older" with most of the history never listed | **Confirmed** (both gateways, both orders; and with a low stored mark: 101–150 listed, 151–3 000 never) | `gapPage` lists only the rows at or after the floor, for every page it gets (one `list` call; before, only the in-order page that started the search was filtered). History is listed by the cursor sync (its window) or by "Load older" from the mark down. Side effect: the last in-order page of a gap fetch whose rows are all older than the floor is no longer listed either ("Load older" lists them from the mark); since §8.14 S1 that last page lists its rows inside the window again (a new message dated below the floor was no longer listed by the fetch that brought it). Tests `aGapPageAnsweredTwiceListsNoHistory` (both gateways; the second answer during the search and late after the end), `aSecondAnswerAboveALowMarkListsNoHistory` (both gateways). Mutation SN21 (same target) |
| R4 (minor) | `forgetMark` (SMS `CURSOR_INVALID`) dropped the gap fetch's requests in flight, so a probe's answer was taken for a page nobody asked and listed: one row from the middle of the history, below which "Load older" later started | **Confirmed** | Those requests are kept as `.stale`: their answers (a page or an error) are ignored; the session's allowance is not renewed (as before). Test `aGapRequestInFlightAcrossACursorInvalidIsIgnored` (a row answer: failed before; an error answer: passes before too, it guards that an error of a stale request does not end the new gap fetch). Mutations SN23 (retargeted), SN25, SN26, SN27 |
| R6 (minor) | On the fixed gateway the row at the mark was asked in every relaunch session: in the App `syncIfDue` runs after every envelope, so the empty gap page (answered before the first windowed cursor page) let `askMarkRowIfDue` send while `seenSms` was still false; the harness answered a whole round before the next step and hid it | **Confirmed** (with the harness of #64) | The row at the mark is asked only once an SMS cursor page has come back in the process (`smsCursorPaged`), empty since `seenSms` is false: on the fixed gateway the windowed page brings the recent rows first. Test `aRelaunchStillListsTheSmsInsideTheWindow` (unchanged; it now runs with the App-faithful harness). Mutations SW13, SW14 (retargeted), SW16, SW17 |
| R7 (minor) | The SMS "Load older messages" button no longer lifted the cursor sync's 20-page session cap (§8.11 trade-off): with more than 1 000 SMS inside the window the newest were missing at the pairing and after every relaunch until the next session or a pull to refresh | **Confirmed** (fixed gateway: rows 1 501–2 000 missing at the pairing and after a relaunch) | `PhoneCenter.loadMore(.sms)`: at the cap (`pacer.reachedCap(.sms)`) a tap also lifts it and runs `syncIfDue` (App, not built here), besides its page below. The button shows only while `olderMessages` is `.available` (not while a tap is under way, nor at "nothing older" or a full list): then pull to refresh still lifts the cap (since §8.14 S2 the tap is offered at the cap whatever is older). A separate "load newer" action was not added. Test `atTheCursorSyncsCapLoadOlderAlsoCarriesItOn` (pairing and relaunch: 501–1 500, then 451–2 000 with one tap; below the cap a tap sends no cursor request). App line, no mutation entry (the App is not built here) |
| R8 (minor, on main too) | `PhoneCenter.observe` told the pacer of pages only: an SMS `CURSOR_INVALID` (the old pairing's cursor at a new one) left the dataset in flight for the pacer's 15 s time-out, after which nothing asked again until a later change of the client; on a quiet link the list stayed empty after a re-pairing | **Confirmed** (same phone paired again in one process: nothing listed in the session) | A `CURSOR_INVALID` answering a cursor request now counts as answered (`commands.syncDataset(answering:)`), so the sync is asked again at once from the empty cursor (App, not built here). Other errors keep the time-out (the same request would be refused again, up to the 20-page cap). Not done: forgetting the client's cursors at `clear()` (a `CommandClient` change; the refusal costs one request). Test `aCursorInvalidIsAskedAgainAtOnce` (11 cursor requests in the session: the refused one, then 10 pages; 500 listed) |

**Commands and results** (this container; real outputs; numbering goes on from §8.12).

| # | Command | Tree | Result |
|---|---|---|---|
| 64 | the harness's `runSync` made App-faithful (requests answered one at a time in the order sent, the `syncIfDue` steps after each envelope), c18f20c's sources and tests otherwise unchanged; `swift build --build-tests -j 2`; the filter of #44 | c18f20c + that harness | 82 tests in 7 suites: **1 failed** (1 issue): `aRelaunchStillListsTheSmsInsideTheWindow`, fixed gateway (the row at the mark asked alone: R6); 23 in 1 suite passed |
| 65 | fail before: c18f20c's `ConversationStore.swift` and `SyncWindow.swift` with 9dc8644's tests and harness, the filter of #44 | c18f20c sources, 9dc8644 tests | **6 tests failed** (36 issues): `aGapPageAnsweredTwiceListsNoHistory` (16: both gateways, both orders), `aSecondAnswerAboveALowMarkListsNoHistory` (6), `aDeletedRowAtTheMarkIsFollowedByTheIdsJustBelowIt` (6), `aGapRequestInFlightAcrossACursorInvalidListsNothing` (4; named `…IsIgnored` since d0efee8), `aDeletedRowAtTheMarkStillLetsARelaunchListTheSmsInsideTheWindow` (3), `aRelaunchStillListsTheSmsInsideTheWindow` (1); the 83 others passed |
| 66 | the same with the harness's three App lines of 9dc8644 also removed (`PhoneCenter` as at c18f20c: the window kept by `clear()`, the pacer told of pages only, the cap kept by a tap) | c18f20c sources, 9dc8644 tests | **9 tests failed** (45 issues): the six of #65, `aNewPairingInTheSameProcessStartsAFreshSyncWindow` (4), `atTheCursorSyncsCapLoadOlderAlsoCarriesItOn` (3), `aCursorInvalidIsAskedAgainAtOnce` (2); the 80 others passed |
| 67 | each of those App lines removed alone, on 9dc8644's sources | 9dc8644 | the window: `aNewPairingInTheSameProcessStartsAFreshSyncWindow` failed (4: unwindowed requests, B's history listed); the pacer: `aCursorInvalidIsAskedAgainAtOnce` (2) and `aNewPairing…` (2: fewer cursor requests, A's refused cursor waits for the time-out); the cap: `atTheCursorSyncsCapLoadOlderAlsoCarriesItOn` (3: 1 501–2 000 missing); the others passed in each run (89 tests) |
| 68 | `swift build --build-tests -j 2`; the filter of #44 | 9dc8644 | Build complete; 89 tests in 7 suites and 23 in 1 suite passed |
| 69 | `swift test -j 2` (whole package) | 9dc8644 | **413 tests passed** (221 / 135 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 70 | the App lines type-checked: `PhoneCenter`'s `observe` switch, `clear()` (without its two App-only lines), `loadMore` and `syncIfDue` (notifier lines stubbed) copied verbatim into a temporary test-target class with the same stored members, `swift build --build-tests -j 2`; a deliberate type error in such a file failed the build (so it is compiled); both files removed | 9dc8644 | Build complete, no error or warning; `git status` clean of them afterwards |
| 71 | `swift build --build-tests -j 2`; the filter of #44 | d0efee8 | Build complete; 89 tests in 7 suites and 23 in 1 suite passed |
| 72 | fail before again with d0efee8's tests: as #66 (c18f20c's two source files, the three App lines removed from the harness) | c18f20c sources, d0efee8 tests | **9 tests failed** (45 issues), the same as #66; in `aGapRequestInFlightAcrossACursorInvalidIsIgnored` the row answer failed (4) and the error answer passed (it passes before too: it guards SN27); the 80 others passed |
| 73 | the entries checked: `check_mutations.py` (ids, targets once in their files, no no-op, suites), the runner's parse of every entry by bash's `IFS='\|' read` (the same as the script's), each target of the 68 entries on `ConversationStore.swift` and `SyncWindow.swift` counted in its file; `bash -n` | f6deb68 | 248 entries, 248 unique ids, nothing bad; the 68 (among them the new or retargeted SN23, SN25–SN27, SW12–SW14, SW16–SW19) each target once, none a no-op; syntax ok |
| 74 | focused mutation check (scratchpad `r5mut2/run.sh`: as #59, the two source files restored from saved copies and sha256 checked): every entry on those two files: S42, S43, SN1–SN27 but SN11 and SN13 (other files, unchanged), SW1–SW19, SO1–SO22 | f6deb68 | **68 of 68 caught** by failing tests (no build failure, no crash), all restored; each new entry fails the test named for it in the table above; SN23 fails `aCursorInvalidDoesNotRenewTheSessionsGapAllowance` |
| 75 | `swift test -j 2` (whole package) | f6deb68 | **413 tests passed** (221 / 135 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 76 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`, `ANDROID_HOME` set) | f6deb68 | **exit 0** in 1 min 32 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 413 tests passed, differential 4 041 checks with 0 failures |

**Not checked:** the three App changes (`PhoneCenter.clear()`, `observe`, `loadMore`) are not built with the App (no
Xcode here): they were type-checked in a stand-in class (#70) and are modelled in the harness, so those tests check the
model, not the App; nothing ran on a phone, so nothing here is device evidence; the full `scripts/mutation-smoke.sh` was
not run (its Gradle suites; the 68 entries on the two changed source files ran one at a time with focused filters); no
Kotlin change, so the Android tests were not re-run; the store-side resets in `clear()` (`seenSms`, `smsCursorPaged`,
`markRowGone`) are not covered by a test; errors other than `CURSOR_INVALID` answering a cursor request still wait for the
pacer's 15 s time-out (R8). **Status:** host-tested only. Device cases: §8.11's (1)–(4), and (5) unpair, then pair in the
same app process a phone whose SMS are all older than 90 days: windowed SMS requests only (gateway log), nothing listed
until "Load older"; pairing the first phone again in the same process: its recent SMS listed in the first session;
(6) more than 1 000 SMS in the last 90 days: after a relaunch the newest appear with the first "Load older messages" tap
(or a pull to refresh); (7) case (3) with the newest SMS deleted on the Android phone before the relaunch.

### 8.14 Sixth review (9dc8644, d0efee8, f6deb68, 918ee6d; 2026-12-05): findings and what was done
Two reports (both minor), each checked against the code first and reproduced with a host test that fails on 918ee6d's
store and `MessagesView` condition (#77). The fixes are a1bb875 (store, `MessagesView`, the `loadMore` comment, three
tests, the harness's `offersLoadOlder`) and 33ea91a (mutation entries; `offersTap` written without `||` for SO23), then
these docs. Nothing new is kept: the window start is read from the clock at each gap page; `offersTap` is a pure function.
Both gateway models as in §8.10.

| # | Finding | Verdict | Done |
|---|---|---|---|
| S1 (minor) | §8.13 R3 made every gap page list only its rows at or after the floor. A message that arrived after the pairing but is dated below the floor (the Android clock behind, or the iPhone's clock ahead at the pairing) is silent by design and, §8.2.1 says, "still listed"; the gap fetch that brought it no longer listed it. On a gateway built before 6c3e2c2 the windowed cursor sync comes back empty and then walks from id 1, so it was listed only when that walk reached it, about N/1 000 sessions later (again after every relaunch); the fixed gateway's cursor page lists it in that session | **Confirmed** (old gateway, 3 000 old and 20 recent SMS: not listed in the first session after the drop with either skew, #77; listed in the 4th by the verifier's P1 and P1b) | `gapPage`: a page without `has_more` also lists its rows inside the cursor sync's 90-day window (`listedFrom` = min(floor, clock − 90 days) for such a page). No row lies above such a page, so it cannot leave a listed row above rows never listed (R3's hole), whatever the clocks; rows older than the window are left to "Load older", so an all-old phone's list stays empty. A page with more above it keeps R3's rule. Not chosen: in-window rows from every page (the window is the iPhone's clock at that page; a clock set back within a process could let a middle page list rows below the cursor sync's window start, with rows above them that neither that sync nor "Load older" reaches). Not changed: probe rows (never listed), so a skewed message that the search takes for history (a gap of more than one page right after the pairing) waits for the cursor sync, as before. Tests `aNewMessageDatedBelowTheFloorIsListedByTheGapFetchThatBringsIt` (both gateways, both skews: listed in the first session after the drop, never notified; a floor ahead of the clock pulled back), `aGapPageListsHistoryOnlyInsideTheWindowAndOnlyFromItsLastPage` (both gateways: a last page of 30 rows older than the window lists nothing and "Load older" lists [1, 30]; a page with more above it, inside the window and below the floor, lists nothing). Mutations SN21 (retargeted), SN28, SN29, SN30 |
| S2 (minor) | §8.13 R7's cap lift is reached only through the "Load older messages" button, which `MessagesView` showed only while `olderMessages` is `.available`. With more than 1 000 SMS all inside the window the cursor sync lists ids 1–1 000 (the oldest of the window), the row reads "nothing older" without a button, and the newest rows wait for the next session or a pull to refresh, at the pairing and after every relaunch; §8.13's device case (6) and the `loadMore` comment overstated it | **Confirmed** (harness: `.nothingOlder` at the cap and no tap offered, #77; the verifier's stand-in with `PhoneCenter.swift` compiled verbatim showed the same, and a refresh then listed 2 000) | `OlderMessages.offersTap(syncCapped:)` (SimCompanionPhone, host-tested): the tap is offered when a page below can be asked and whenever the cursor sync is at its session cap (`PhoneCenter.reachedHistoryCap(.sms)`); `MessagesView` uses it (App, not built here; the label stays "Load older messages", as the button at the cap read before §8.11). A tap with nothing older to ask asks nothing below (`loadOlder` asks nothing at `.loading`, `.unknownOldest`, `.nothingOlder`, `.full`) and only lifts the cap. Not chosen: rewording only (the newest SMS are the ones that matter). Residual: a sync that ends on exactly its 20th page still reads as capped, so one tap is offered that only lifts the cap. Test `withEverySmsInsideTheWindowTheTapIsStillOfferedAtTheCap` (both gateways, pairing and relaunch: 1–1 000, tap, 1–2 000, tap, all 2 520; no tap offered once the sync is through). Mutation SO23 |

**Commands and results** (this container; real outputs; numbering goes on from §8.13).

| # | Command | Tree | Result |
|---|---|---|---|
| 77 | fail before: the three new tests with 918ee6d's `gapPage` and `offersTap` returning `self == .available` (`MessagesView`'s condition at 918ee6d); `swift build --build-tests -j 2`; the three tests | 918ee6d + new tests | **2 tests failed** (10 issues): `aNewMessageDatedBelowTheFloorIsListedByTheGapFetchThatBringsIt` (2: old gateway, both skews, the message not listed), `withEverySmsInsideTheWindowTheTapIsStillOfferedAtTheCap` (8: no tap offered at the cap, both gateways, pairing and relaunch); `aGapPageListsHistoryOnlyInsideTheWindowAndOnlyFromItsLastPage` passed (it guards the two limits of the fix) |
| 78 | `swift build --build-tests -j 2`; the filter of #44 | a1bb875, again 33ea91a | Build complete, no error or warning; 92 tests in 7 suites and 23 in 1 suite passed |
| 79 | the verifier's probe and fuzz suites from its export (`R6VerifierProbes`, `R6VerifierSkewProbe`, `R6VerifierFuzz` 300 seeds, `R6VerifierFuzz2` 2 400, `R6VerifierRepairFuzz` 600) appended to the test file for the run, the file then restored (sha256 checked) | a1bb875 sources | P1 and P1b: the message listed in the first session on both gateways, no notice; **3 300 fuzz seeds passed** (notice and listing-completeness checks), 155 s |
| 80 | `MessagesView`'s new `switch` shape (a `case let … where` first, then every case) type-checked with a stand-in result builder (`swiftc -swift-version 6 -typecheck`), and the same with one case removed | a1bb875 | type-check ok; with a case removed it fails ("switch must be exhaustive") |
| 81 | the entries checked: `check_mutations.py`, bash's `IFS='\|' read` parse of every entry, each Swift target counted in its file; `bash -n` | 33ea91a | 252 entries, 252 unique ids, nothing bad; SN21, SN28–SN30, SO23 parse as intended; syntax ok |
| 82 | focused mutation check (scratchpad `r6rep-mut-33ea91a/run.sh`, in an export: each entry applied alone as `mutation-smoke.sh` does, `swift build --build-tests -j 2`, the filter of #44, the two source files restored and sha256 checked): every entry on `ConversationStore.swift` and `SyncWindow.swift` (S42, S43, SN1–SN30 but SN11 and SN13, SW1–SW19, SO1–SO23) | 33ea91a | **72 of 72 caught** by failing tests (no build failure, no crash), all restored; each new entry fails the test named for it in the table above; SN21 fails 14 tests, the two R3 tests among them |
| 83 | `swift test -j 2` (whole package) | 33ea91a | **416 tests passed** (221 / 138 / 23 / 11 / 23 in 45 suites), no error or warning in the output |
| 84 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`, `ANDROID_HOME` set) | 33ea91a | **exit 0** in 1 min 47 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 416 tests passed, differential 4 041 checks with 0 failures |
| 85 | the App's `PhoneCenter.swift` from 33ea91a compiled verbatim into an export's test target with the verifier's stubs and rig (wired as `LinkSessionModel`: `observe`, then `receive`, whose `onChange` runs `commandsChanged`), 3 000 SMS all inside the window, the tap taken only when `offersTap(syncCapped: reachedHistoryCap(.sms))` says so, pairing then relaunch | 33ea91a | listed 1 000, 2 000, 3 000 after two offered taps, in both processes; a third tap offered (the sync ended on its 20th page) only lifts the cap; then none offered (`.nothingOlder`). The verifier's own test, tapping only at `.available`, still stays at 1 000 |

**Not checked:** the App changes (`MessagesView`'s switch, the `PhoneCenter.loadMore` comment) are not built with the App
(no Xcode here): the View's condition is the host-tested `offersTap`, modelled in the harness (`offersLoadOlder`) and
driving the real `PhoneCenter` in a stand-in (#85), and the switch shape was type-checked with a stand-in builder, not
SwiftUI; nothing ran on a phone, so nothing here is
device evidence; the full `scripts/mutation-smoke.sh` was not run (its Gradle suites; the 72 entries on the two store
files ran one at a time with focused filters); no Kotlin change, so the Android tests were not re-run. Left as they are:
a skewed message that the search takes for history is listed only by the cursor sync; a sync that ends on exactly its
20th page offers one tap that only lifts the cap. **Status:** host-tested only. Device cases: §8.13's (6) now also on a
phone whose SMS are all inside the window (the tap is offered at "nothing older"); (8) the Android phone's clock 2 min
behind, pair, drop the link, one SMS within the minute after the pairing: no notice, and listed once the link is back
(in its first session, also on a gateway not rebuilt since 6c3e2c2).

### 8.15 Privacy fixes round 1, iPhone side (RG18, RC1–RC5, RC11; 2026-12-05)
Branch `ws-d/privacy-ios` from main fce884f. The risks are those of PRIVACY_DATA_MAP "Open privacy risks" (confirmed
at 06ab9e8); each entry there now carries its status line. Nothing here ran on a phone: host-tested only where a test
is named; App code (`apps/ios/App/...`) is not built here (no Xcode) and was read line by line.

| Commit | Item | What changed | How tested |
|---|---|---|---|
| 8bd5ebf | RG18 (iPhone) | `ConversationStore`: an `sms_event` RECEIVED for an unread inbox message dated before `liveFrom` = max(session start − `liveEventGraceMs` (120 s), pairing time) is backlog: listed, not notified from the event, kept in `backlog` (id → timestamp, memory only). The next page of the gap fetch or the cursor sync treats such ids as fresh, so `recover` decides (floor, mark, the newest `maxRecoveredNotices` and one summary per sync or fetch). The session start is this iPhone's clock when the store first sees `client.sessionNumber` (`fetchGapIfDue` at READY, `observe(_:client:)`); the pairing time is `min(mark.floorMs, start)`, or the start with no mark | `BacklogEventNoticeTests` (4 tests, two of them for both gateways); three existing tests adjusted (below); mutations PI1–PI5 |
| 9197b29 | RC3 | `CommandClient.maxOperations` (200): before each new command the oldest settled operations (final, or past their final deadline) are dropped from `operations`, `order`, the store (`OperationStore.forget`) and the debug bodies; one in flight never. `forgetPairing()` drops operations, the store's copies (`forgetAll`), debug bodies, `recentMessages`, `missedCalls`. `PhoneCenter.clear()` (Unpair; a new pairing at its commit) calls it | `operationsAreBoundedAndOneInFlightIsNeverDropped`, `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone`; mutations PI6–PI11; the `PhoneCenter` call read only |
| cc53a73 | RC4 | `ConversationStore.maxOutgoing` (100, oldest dropped); `PhoneCenter.maxUssdLines` (100) through `addUssdLine`, and `ussdOps` keeps only operations still waiting (`ussdShown` removed); `UssdSheet` scrolls on the last line's id | `unlistedSendsAreBoundedOldestFirst`; mutation PI12; App part read only |
| c87f883 | RC2 | `LocalNotifier.removeAll()` (pending and delivered requests of this app), called first in `PhoneCenter.clear()`. `pairing.unpair.body` (en, fa) names what goes and says that Recents entries and copies on other devices stay | App code and strings: read; en/fa keys and specifiers compared |
| 7b40dcd | RC5 | `LocalPasteboard` (new): `UIPasteboard.general.setItems` with `.localOnly` and `.expirationDate` 120 s; the four copy actions of `MessagesView` and the two of `PhoneView` use it | App code: read |
| 84838ab | RC1 | `CallController.callsInPhoneRecents` reads false when nothing is stored, so `includesCallsInRecents` is false unless the person turns on the existing switch; no new UI | App code: read |
| 711c3e2 | RC11 | `diagnostics.notice`, `linksession.notice` (en, fa) rewritten to what the app does now | strings: read; en/fa keys and specifiers compared |
| bc28f86 | RC3 | comment: `forgetPairing()` keeps the last `deviceStatus` | none (comment) |

**Choices.**
- *RG18 rule.* A backlog event is handled as a message whose event was lost, so it needs no second bound, no second
  summary and no second bookkeeping: the floor (pairing time from the mark), the notified ids and times in the mark and
  the recovery's bound apply as they are, and a relaunch notifies it at most once (the next process's sync brings it
  back as new). A live SMS (dated at or after `liveFrom`) is notified from its event at once, also between the events of
  a backlog burst. The 120 s grace covers clock skew between the phones and the time from receipt to the session (a
  background relaunch, the handshake); it never reaches before the pairing, so in the pairing's first session nothing
  dated before that session is notified. Not chosen: a per-session count of event notices (a second cap and summary
  beside the recovery's; it would still post backlog one by one up to its cap); the floor alone (a long absence would
  still post every SMS since the pairing one by one). Replaced in §8.16: the date alone failed with clock skew; the
  rule now also asks where the event arrives, and the recovery's bound is per session.
- *The store's API.* `observe(_:client:)` (the app) passes the session start; the overload without a client (store
  tests) knows no session and keeps the old event rule.
- *Tests adjusted, purpose kept.* Three tests sent events dated a day or 90 days before the session, which the new rule
  counts as backlog: `aReusedIdIsNotifiedAgain` (the reused id now dated after the pairing day),
  `theSmsWindowStaysUntilACursorPageBringsARow` (the event dated before the session is now listed and not notified),
  `aMessageAboveTheMarkIsLeftForTheSyncToNotify` (the live event dated in the session; expected mark written out).
- *RC3.* "Settled" is final or past the final deadline: the client ignores a late answer then, so dropping it loses
  nothing a screen can show. The cursors, sync requests and the last `deviceStatus` are kept (no session of the
  earlier pairing runs at these points; the next session's status replaces the last one). Corrected in §8.16: the
  client still applies a late answer past the final deadline, so dropping such an operation could lose a delivery
  report; final operations now go first. The cursors, sync requests and `deviceStatus` now go at `forgetPairing`.
- *RC2.* `removeAll` also removes the debug builds' synthetic test notices: the app posts no kind that must stay.

**Commands and results** (this container; real outputs; numbering goes on from §8.14).

| # | Command | Tree | Result |
|---|---|---|---|
| 86 | fail before: the RG18 tests with the store of fce884f (`liveEventGraceMs` written as a literal in the test copy so it builds), then the files restored | fce884f store + new tests | 7 tests in 4 suites run, **5 failed with 17 issues**: the 4 new tests (16) and `theSmsWindowStaysUntilACursorPageBringsARow` as adjusted (1); the other two adjusted tests passed on the old store. Before the adjustment, the new store failed the three old tests (138 tests in 15 suites, 5 issues) |
| 87 | fail before: the RC3 and RC4 tests against the old sources | fce884f + new tests | do not build (`maxOperations`, `forgetPairing`, `maxOutgoing` missing): fail before only by not building |
| 88 | focused mutation check: each PI entry applied alone in this worktree, the named suite run, the file restored with `git checkout` | 8bd5ebf–cc53a73 | **12 of 12 caught**: PI1–PI5 by `BacklogEventNoticeTests`, PI6–PI9 by `operationsAreBoundedAndOneInFlightIsNeverDropped`, PI10–PI11 by `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone`, PI12 by `unlistedSendsAreBoundedOldestFirst` |
| 89 | entries checked: bash's `IFS='\|' read` parse of every entry, each PI target counted in its file; `bash -n` | bc28f86 | 264 entries, 264 unique ids; PI1–PI12 each found once; syntax ok |
| 90 | en/fa `Localizable.strings`: keys and format specifiers compared; ZWNJ in the new Persian texts checked | 711c3e2 | 177 keys each, same set, no specifier mismatch |
| 91 | `swift test -j 2` (whole package) | bc28f86 | **423 tests passed** (221 / 143 / 23 / 11 / 25 in 46 suites), exit 0, no error or warning in the output |
| 92 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`, `ANDROID_HOME` set, `GRADLE_OPTS=-Dorg.gradle.workers.max=2`) | bc28f86 | **exit 0** in 3 min 22 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 423 tests passed, differential 4 041 checks with 0 failures (334/334 byte-identical, informational), selftests detected |

**Not checked:** the App changes (`PhoneCenter`, `LocalNotifier`, `LocalPasteboard`, `MessagesView`, `PhoneView`,
`UssdSheet`, `CallController`, strings) are not built here; CI builds them. Nothing ran on a phone. The full
`scripts/mutation-smoke.sh` was not run (only the PI entries, #88). **Left open:** the gateway side of RG18 (it still
pushes the backlog over the link); USSD text copied through the system selection menu has no `localOnly` or expiry;
Recents entries made while the switch is on, and the app snapshot (RC6), outlive Unpair; `forgetPairing` keeps the
cursors and the last `deviceStatus`; the recovery's bound is per sync or fetch, not per session (these two: fixed in
§8.16). **Status:** host-tested only. Device cases: (1) gateway out of range for a while, a few SMS arrive, then back:
at most 3 notices and one summary, after the sync; an SMS that arrives during that session: one notice at once. (2)
Unpair the iPhone with SMS and missed-call notifications in Notification Center: they are gone. (3) A new install, a
call: not in the Phone app's Recents unless the switch is on. (4) Copy an SMS code: not offered on a Mac or iPad nearby;
gone from the pasteboard after two minutes.

### 8.16 Privacy repair round, iPhone side (verifier findings on 8bd5ebf–bc28f86; 2026-12-05)
Same branch. Ten findings (all minor), each checked against the code first and reproduced by a host test that fails
on the round-1 code (#93, #94). Nothing here ran on a phone: host-tested only. No App code, protocol, Keychain or link
code changed in this round.

| Finding | Claim | Verdict | Done |
|---|---|---|---|
| F1, F4, F7 | RG18's backlog rule compares the gateway's SMS date with the iPhone's clock. With the gateway's clock more than 2 min behind, a live SMS of the session waits for the next session's sync (no `dataset_changed` for SMS), and in the pairing session it is never notified with any skew (a regression from fce884f); with the gateway's clock ahead, a new pairing's backlog is notified one by one with no cap | **Confirmed** (the probes' shapes written as tests; they fail on 9e8880b, #93; the pairing-session part had been documented as intended) | 2430dc5: arrival and date (below) |
| F3, F6, F8 | The recovery's bound is per sync or fetch: one session with more than the gap fetch's 10 pages × 50 rows posts two recoveries (6 notices and 2 summaries); the task asks for 3 and one summary per session | **Confirmed** (pre-existing since round 3 for lost events, disclosed in §8.15; RG18 sends backlog events through it) | 2430dc5: one bound per session |
| F2 | `forgetPairing()` keeps `cursors` and `deviceStatus`: the next pairing's first `sync_request` carries the earlier gateway's cursor (its epoch prefix and its last SMS, call-log and contacts row ids); SIM labels stay on screen after Unpair | **Confirmed** (the old `aNewPairingInTheSameProcessStartsAFreshSyncWindow` even asserted the old cursor was sent) | 4ab3be5 |
| F5, F9 | "Settled" includes an operation past its final deadline, and the comment and §8.15 say a late answer is then ignored; `apply` has no deadline check (`.noAnswer`: "a later gateway update still applies"), so at the cap a late delivery report is lost | **Confirmed** (comment and §8.15 wrong; loss reproduced, #94) | 4ab3be5: final operations go first; comment and §8.15 corrected |
| F10 | §7.2 calls the Recents switch "default on"; since 84838ab it is off when nothing is stored | **Confirmed** | §7.2 corrected (docs commit) |

| Commit | What changed | How tested |
|---|---|---|
| 2430dc5 | `ConversationStore`, RG18 by arrival and date. Per authenticated session the store keeps a `NoticeSession` (number, start, answered, counts). The session's *opening* lasts until the first answer to one of its sync or fetch requests, at most `openingMaxMs` (15 s) after the store first saw the session. A RECEIVED event in the opening dated before `liveFrom` is backlog; in the pairing session (no mark, or a floor at or after the session start) every event of the opening is. After the opening an event dated at or after `liveFrom` is live (one notice, at once). An event whose two signals disagree is *doubtful*: notified at once while the session has posted fewer than `maxDoubtfulEventNotices` (3) of them, else backlog. Recovery: `postRecovery` gives a notice each only while the session has posted fewer than `maxRecoveredNotices`; the rest go into the session's one summary (anchored at its first lowest id, posted again with the session's total). The store without a client (tests) knows no session and keeps the earlier rules | `BacklogEventNoticeTests` (9 tests, 5 new: `aLiveSmsIsNotifiedAtOnceWhenTheGatewayClockIsBehind` for both gateways, `aLiveSmsInThePairingSessionIsNotifiedWhenTheGatewayClockIsBehind`, `aBacklogDatedAheadByTheGatewayClockIsNotNotifiedOneByOne`, `eventsDatedBeforeTheSessionAfterItsOpeningAreBounded`, `aBigBacklogGetsOneRecoveryBoundPerSession`); two tests adjusted (below); mutations PI1–PI5 (PI1 retargeted), PI13, PI14, PI16–PI21 |
| 4ab3be5 | `CommandClient`: `dropSettled` drops, oldest first, final operations, then (only while still above the cap) those past their final deadline; one in flight never (`isSettled` removed). `forgetPairing()` also clears `cursors`, `syncRequests` (a late answer of the earlier pairing sets no cursor), `lastEventSeq`, `deviceStatus` and `lastStatusRevision` | `operationsAreBoundedAndOneInFlightIsNeverDropped` (extended), new `aLateDeliveryReportStillAppliesAfterManyLaterSends`, `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone` (extended: the next `requestSync` sends an empty cursor, a late page sets none); two `GatewayPagingNoticeTests` adjusted (below); mutations PI6–PI11 (PI7 retargeted), PI15, PI22–PI24 |
| 8f9ca7f | test only: `withoutAClientEachRecoveryKeepsItsOwnBound` (the store's API without a client posts each recovery with its own bound). 2430dc5's `postRecovery` recomputes the bound from the recovery's newest messages, so SN6 (no cap in `Recovery.add`) posted the same in a known session and was no longer caught (#97) | SN6 caught by it (#97) |
| b25310a | `scripts/mutation-smoke.sh`: SN4 retargeted (its target, changed by 8bd5ebf, was found 0 times since; #89 counted only the PI targets), PI1 and PI7 retargeted to the new code, PI13–PI24 added | #95, #96 |
| docs | PRIVACY_DATA_MAP C11, C14, RG18 and RC3 status; MESSAGES.md §5.3; PAIRING.md (what Unpair drops); this file §2.4, §7.2, §8.1, §8.5, §8.15 notes, §8.16 | read |

**Choices.**
- *RG18 by arrival.* At activation the gateway's `subscribe` polls its observer and posts up to 200 `sms_event`s to the
  router thread, after `device_status` and `call_snapshot`; envelopes received before activation are dropped without an
  answer, and the router answers in order. So the backlog arrives before the answer to the iPhone's first sync or fetch
  request of the session: "before the first answer" is a position on the iPhone's own clock, not a comparison of two
  clocks. The date stays as the second signal, so neither alone decides: an event in a later session's opening dated in
  the session (an SMS received during a short link drop, or a live one) is doubtful, not backlog; in the pairing session
  every event of the opening is backlog (the first full sync's history must never be notified, and the gateway's clock
  may run ahead). The 15 s cap keeps a session whose requests are never answered from staying in the opening. Doubtful
  events cost at most 3 one-by-one notices per session, so a gateway clock behind still gives a live SMS its notice at
  once while the session has room. Not chosen: an SMS sync after each backlog event (one more request, and still late);
  the 2 min grace before the pairing as well (it would notify pre-pairing SMS whenever the gateway's clock is ahead);
  ids at or below the newest row known at the session's start (the iPhone knows no such row before the first answer).
  **Correction (repair round after the merge, §8.17):** the premise was read wrongly. The gateway posted those events
  to its link thread, so a request the link handled right after the Ready (same drain, or queued before the posted
  tasks) was answered first and the backlog could arrive after the opening (up to 3 of it then notified). Since 89da8ca
  the gateway sends the activation's rows at once, before `device_status`, `call_snapshot` and any later answer.
- *One recovery bound per session.* A later recovery in the same session adds to one summary only once 3 notices were
  posted. The summary keeps the identifier of its first post, so iOS replaces it; a replaced request alerts again
  (§8.2.6), so a session can alert for the summary once per later recovery: in practice twice (the gap fetch's at its
  page cap, then the cursor sync's), with at most 3 + 1 entries in Notification Center.
- *RC3 order.* Final operations first; one past its final deadline only when nothing final is left to drop, so a
  delivery report that comes late still applies while the client holds it. Clearing the cursors and status at
  `forgetPairing` is safe: no session of the stored pairing runs then, and a new pairing does a first full sync anyway.
- *Tests adjusted, purpose kept.* `theSmsWindowStaysUntilACursorPageBringsARow`: the event, after the opening and dated
  before the session, is doubtful and notified (fce884f's expectation again).
  `anEventJustBeforeTheSessionIsLiveButNothingBeforeThePairingIs` renamed
  `…IsNotifiedButNothingInThePairingSessionsOpeningIs`: in the pairing session's opening an event is silent; after the
  first answer one dated in the session or 60 s before it is notified; a session a minute later is checked too.
  `aNewPairingInTheSameProcessStartsAFreshSyncWindow` asserted that the earlier pairing's cursor was sent (F2's defect);
  it now asserts an empty first cursor and no cursor of the earlier epoch. `aCursorInvalidIsAskedAgainAtOnce` called
  `run.clear()` between epochs, which now drops the cursor it tests; the gateway's epoch now changes under the same
  pairing (still 11 cursor requests).

**Commands and results** (this container; real outputs; numbering goes on from §8.15).

| # | Command | Tree | Result |
|---|---|---|---|
| 93 | fail before: `BacklogEventNoticeTests` of 2430dc5 with the store of 9e8880b (files restored after) | 9e8880b store + new tests | 9 tests in 1 suite, **5 failed with 15 issues**: `aLiveSmsIsNotifiedAtOnceWhenTheGatewayClockIsBehind` (both gateways, 4), `aLiveSmsInThePairingSessionIsNotifiedWhenTheGatewayClockIsBehind` (2), `aBacklogDatedAheadByTheGatewayClockIsNotNotifiedOneByOne` (3), `eventsDatedBeforeTheSessionAfterItsOpeningAreBounded` (2), `aBigBacklogGetsOneRecoveryBoundPerSession` (4). The new store with the two adjusted tests in their 9e8880b form: 148 tests in 16 suites, 3 issues (`theSmsWindowStaysUntilACursorPageBringsARow` 1, `anEventJustBeforeTheSessionIsLiveButNothingBeforeThePairingIs` 2) |
| 94 | fail before: `CommandClientTests` of 4ab3be5 with the client of 9e8880b | 9e8880b client + new tests | 26 tests in 1 suite, **3 failed with 6 issues**: `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone` (3), `aLateDeliveryReportStillAppliesAfterManyLaterSends` (1), `operationsAreBoundedAndOneInFlightIsNeverDropped` (2). The new client with the two `GatewayPagingNoticeTests` in their 9e8880b form: 148 tests in 16 suites, 3 issues (`aNewPairingInTheSameProcessStartsAFreshSyncWindow` both gateways, 2; `aCursorInvalidIsAskedAgainAtOnce` 1) |
| 95 | focused mutation check: SN4 and PI1–PI24 each applied alone in this worktree as `mutation-smoke.sh` does (literal replace), `swift test -j 2` (whole package), the file restored with `git checkout` and the tree checked clean | b25310a | **25 of 25 caught** by failing tests, all restored. SN4 by `aMessageAlreadyHeldIsNotNotifiedByAPage` (re-run alone with the output kept: builds, 1 issue; the loop's first SN4 run had counted 19 lines matching `error:`, which are vector names such as `acc-error-full`, not build errors); PI1–PI5, PI13, PI14, PI16–PI21 by `BacklogEventNoticeTests` (and others); PI6–PI9, PI22 by `operationsAreBoundedAndOneInFlightIsNeverDropped` (PI6, PI22 also `aLateDeliveryReportStillAppliesAfterManyLaterSends`); PI10, PI11, PI15, PI23, PI24 by `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone` (PI15 also `aNewPairingInTheSameProcessStartsAFreshSyncWindow`); PI12 by `unlistedSendsAreBoundedOldestFirst` |
| 96 | entries checked: bash's `IFS='\|' read` parse of every entry, each target counted in its file with `grep -cF`; `bash -n`; every entry whose target line was written by 2430dc5 or 4ab3be5 listed with `git blame` | b25310a, again at 8f9ca7f | 276 entries, 276 unique ids, every target found once; syntax ok; the entries on lines of 2430dc5/4ab3be5 are PI1, PI7, PI13–PI24, all in #95 |
| 97 | focused mutation check of untouched entries next to the changed code (`recover`, `Recovery.add`, `sessionReady`, the `observe` guard and event condition): SN3, SN6, SN8, S39, then S42, S43, as #95 | b25310a; SN6 again and S42, S43 at 8f9ca7f | SN3 (`aRelaunchWithTheStoredMarkNotifiesTheMessagesOfTheGap`), SN8 (several first-full-sync tests), S39 (`aCommandOnADownLinkIsNotSentAndNotRetried`, `noAutomaticResendAfterReconnectDeadlineOrError`) caught; **SN6 not caught** at b25310a (all tests passed: see 8f9ca7f); at 8f9ca7f SN6 caught by `withoutAClientEachRecoveryKeepsItsOwnBound`; S42 (`nothingIsAppliedOrNotifiedWithoutAnAuthenticatedSession` and two more) and S43 (`pageThenEventNotifiesOnce`, `aBacklogEventIsNotifiedOnceByTheNextProcessWhenNoPageCameFirst`) caught at 8f9ca7f; every file restored |
| 98 | host probe (a temporary test, removed): a new pairing, the gateway's clock 10 min ahead, 120 unread inbox rows one every 30 s before the pairing, the first full sync, with and without events for the newest 20 | b25310a | events: 0 notices; the sync: `messageSummary(count: 17, anchorID: 101)` and notices 118, 119, 120, both ways; a second sync: none. Pre-existing path (residual (e) in PRIVACY_DATA_MAP RG18) |
| 99 | `swift test -j 2` (whole package) | 8f9ca7f (the docs commit changes no code) | **430 tests passed** (221 / 149 / 23 / 11 / 26 in 46 suites), exit 0, no error or warning in the output |
| 100 | `scripts/test-protocol.sh` (Swift 6.4.3 on `PATH`, `ANDROID_HOME` set, `GRADLE_OPTS=-Dorg.gradle.workers.max=2`) | 8f9ca7f | **exit 0** in 1 min 42 s: vectors up to date, Kotlin `:protocol :core` passed, Swift generated code up to date and 430 tests passed, differential 4 041 checks with 0 failures (334/334 byte-identical, informational), selftests detected |

**Not checked:** App code is unchanged in this round and was not built (`PhoneCenter` calls `forgetPairing` and posts
the store's notices as before; a re-posted summary uses `LocalNotifier`'s existing identifier path). Nothing ran on a
phone. The full `scripts/mutation-smoke.sh` was not run (only #95 and #97: 32 entries of 276); other untouched entries
on `ConversationStore` and `CommandClient` were not re-run. The gateway's behaviour at activation (the backlog before
the first answer) was read in its code, not run against the iPhone code. **Left open** (also in PRIVACY_DATA_MAP RG18
and RC3): the gateway side of RG18; a live SMS whose event arrives in the pairing session's opening is listed, not
notified; with the gateway's clock behind by more than 2 min, a live SMS after 3 doubtful notices of the session waits
for the recovery; the rest of a backlog of more than 200 rows dated within 2 min (plus the gateway's clock lead) before
the session is notified one by one; a gateway that becomes active more than 15 s after READY has up to 3 of its backlog
notified; with the gateway's clock ahead, the first full sync's later pages can recover rows received within that lead
before the pairing (#98; pre-existing, bounded per session); a late answer to an operation already dropped at the cap is
ignored. **Status:** host-tested only. Device cases: (1) set the Android phone's clock 5 min behind, then an SMS during
a session: one notice at once; (2) the same clock 10 min ahead, a new pairing with SMS received in the last minutes:
none notified from events; (3) gateway out of range while more than 500 SMS arrive, then back: at most 3 notices and one
summary in that session (the summary may alert twice); (4) Unpair, then a new pairing: its first `sync_request` carries
no cursor (debug capture) and the SIM labels are gone after Unpair.

### 8.17 Gateway side of the SMS notices (ws-d/privacy-gw, 2026-12-05)

No iPhone change in this section (the iPhone's are §8.15 and §8.16; this section was §8.15 on its branch). The
gateway's events changed under the rules of §8.1 (PRIVACY_DATA_MAP RG10, RG18; MESSAGES.md §5.3; host-tested only, not
checked on a device): since 04f3aa5 `sms_event` RECEIVED is sent for inbox rows only (sent, outbox,
draft, failed and queued rows, among them this iPhone's own sends, come only with the cursor sync, which §8.1 already
keeps silent), and since ca2859a Unpair and a new pairing's first authorized session make every SMS then on the Android
phone history: none of it comes as an event, so the first full sync's history is never an event notice, also when the
gateway was unpaired for a long time. Since 046a9b0 that also holds when the gateway could not read its SMS store at
that moment, or the system answered it as empty: the gateway then sends events only for SMS dated at or after the
boundary, so an SMS that arrives after it still gets its one event once the store can be read (before, the first read
that worked skipped it). Since eaba17b a gateway process that ends at a new pairing's boundary repeats it at its next
start. Within one pairing the gateway still sends the rows that arrived while no
session ran as events at the next session (case (2) of §8.5). Suggested device case (5) of §8.5 (unpair and pair again
→ no notices for the history) now also covers SMS received on the gateway while it was unpaired.

**Both halves together** (merge of ws-d/privacy-gw and ws-d/privacy-ios; host-tested only, each half on its own
platform: no gateway code was run against the iPhone code, and nothing ran on a phone). §8.15 and §8.16 list the gateway
side of RG18 as left open; it is the gateway changes above, in part. A new pairing: the gateway sends none of the SMS on
the Android phone at its first authorized session as events (its boundary), and the iPhone counts every event of the
pairing session's opening as backlog anyway, so the first full sync's history gets no event notices from either side;
what it can still notify is the recovery's (with the gateway's clock ahead, rows received within that lead before the
pairing, at most 3 notices and one summary per session, #98). SMS received on the gateway while it was unpaired are
history at that boundary too; the iPhone alone kept them silent only while their events came in the pairing session's
opening (not from a gateway that becomes active more than 15 s after READY). Within one pairing nothing changed on the
gateway: after a time out of range it still sends the rows received meanwhile as events (up to 200 at activation, the
rest at its next provider change), and the iPhone's opening rule lists them and leaves them to the recovery's bound per
session (§8.16; its residuals stay, PRIVACY_DATA_MAP RG18). Device cases: §8.5 (2) and (5), §8.15 (1), §8.16 (1)-(4).

**Repair round after the merge** (verifier findings on cac1b9f; host-tested only, each half on its own platform, no
gateway code run against the iPhone code, nothing on a phone; PRIVACY_DATA_MAP RG8 and RG18 hold the details).
- a2076da (gateway): after a boundary whose read failed or was soft-denied, the first read that works decides every row
  up to the newest one then; only rows dated at or after the boundary and at most 2 min after that read become events.
  History dated ahead of the boundary (a clock that ran fast, a network timestamp) was sent as live events before, and
  a row dated further ahead later, when the clock passed its date. Left: history dated between the boundary and that
  first read still comes as events; and when 200 or more rows up to the newest one are dated at or after the boundary,
  that read decides only the rows up to the 200th of them, and the rows after it come by id, whatever their date
  (PRIVACY_DATA_MAP RG18 residual (b)).
- 8a7e053 (gateway): the boundary's write is committed, so it is on disk before the new pairing's epoch (both were
  applied, and Android can skip an applied write for a newer one queued behind the epoch's).
- 89da8ca (gateway): the activation's rows are sent before anything else of the session (the correction in §8.16's
  choices). Left: a gateway that becomes active after the iPhone's first answer, or more than 15 s after READY.
- 4ffb829 (iPhone): a doubtful event beyond the session's 3 that is dated before the pairing's floor (a gateway clock
  behind, near the pairing) was backlog that the recovery never takes, so the 4th and later live SMS of that session were
  never notified; each is now counted at once in the session's one summary (a count, re-posted under its identifier, so
  it can alert again for each). Doubtful events dated at or after the floor are still left to the recovery.
- 0e2f85e (gateway, RG8): a start the link controller refuses starts no foreground service, so no notification names a
  test that does not run.
