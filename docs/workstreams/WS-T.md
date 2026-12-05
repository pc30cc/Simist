# WS-T — Android gateway telephony adapters (C01 SMS, C02 calls)

- **Branch:** `claude/ws-t-telephony` (from `main` 1a1cea3). **Owner decision:** D18 (reuse 2tell-old where the
  comparison says ADOPT CODE). **Rules:** `docs/workstreams/README.md`.
- **Status words:** the adapters are **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (JVM and
  Robolectric). **Nothing is DEVICE_VERIFIED**: no device, no SIM, no Mac was used. **G2-CONTROL is untouched.** The
  adapters are **not wired to the link** (WS-P's catalogue is needed first).
- **Where:** `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/**`, tests in
  `apps/android/app/src/test/kotlin/com/example/simcompanion/gateway/telephony/**`, manifest entries in
  `apps/android/app/src/main/AndroidManifest.xml`, test dependencies in `apps/android/app/build.gradle.kts`, strings
  `telephony_*` in `res/values` and `res/values-fa`.

## 1. Design

### 1.1 Layout (package `com.example.simcompanion.gateway.telephony`)
| Package | What | Android-free? |
|---|---|---|
| `common` | `TelephonyClock` (wall, monotonic, boot id), `TelephonyScheduler`, `TelephonyLog` (allowlisted events), `Refusal` / `UncertainReason` / `Failure`, `AccessStatus` (roles, permissions), `KeyValueStore`, `numberKey` | interfaces yes; Android implementations beside them |
| `journal` | `OperationJournal`, `JournalEntry`, `OperationState` state machine, `JournalCodec` (TJ1 file format), `FileJournalStore`, `IntentFingerprinter` (HMAC-SHA256), `CommandResult`, `CommandContext` | yes |
| `calls` | `CallState`/`CallSnapshot` model, `CallStates` (Telecom ints → model), `CallTable`, `CallRegistry`, `CallCommandExecutor`, `DialPolicy`, `CallScreenRules`, `CallTone`, `BlockList`, `MissedCalls`/`MissedCallTracker`; Android: `GatewayInCallService`, `GatewayCallScreeningService`, `MissedCallReceiver`, `CallActionReceiver`, `CallNotifications`, `AndroidPlatformCall`, `AndroidCallPlacer`, `AndroidEmergencyNumbers`, `AndroidSystemBlockedNumbers` | domain yes, adapters no |
| `sms` | `SmsSegments` (multipart combiner), `SmsSendExecutor`, `DeliveryStatus`; Android: `SmsProviderReader`, `SmsObserver`, `SmsWriter`, `AndroidSmsTransport`, `SmsStatusReceiver`, `SmsReceivedReceiver` | executor yes |
| `contacts`, `calllog` | `ContactsReader`, `PhoneLabels`; `CallLogReader` (read-only) | ContentResolver-based |
| `device` | `SimSelection`, `SimDirectory`; Android: `AndroidSimDirectory`, `AndroidDeviceStatus` (SIMs, signal/network/service per SIM, battery and signal buckets, roles, permissions) | selection yes |
| `ussd` | `UssdExecutor` (journaled, consented), `AndroidUssdTransport` (`sendUssdRequest` only) | executor yes |
| `ui` | `DialerActivity` (dial pad: ACTION_DIAL / tel:), `InCallActivity` (in-call screen) — plain Compose development screens | no |
| root | `TelephonyGraph` (composition root: constructor injection, no singletons), `TelephonyApplication` (holds the graph, lazily) | no |

Interfaces for WS-P (wire mapping, not done here): `CallCommandExecutor.execute(CommandContext, CallCommand)`,
`SmsSendExecutor.execute(CommandContext, SmsSendCommand)` + `addResultListener`, `UssdExecutor.execute(...)`,
`CallRegistry.addObserver` (revisioned `CallSnapshot`s), `MissedCallTracker.addListener`, `SmsObserver.onNew`,
`SmsProviderReader.since/after/allIds/unreadIds` (paging, id reconciliation), `SmsWriter.markRead/delete`,
`ContactsReader.all/version/nameFor`, `CallLogReader.since/after/allIds/observe`, `AndroidDeviceStatus.snapshot/onChange`.
(`SmsProviderReader.after` and `CallLogReader.since/after` take an optional `minDateMs` date window that is part of the
provider query, before the limit: WS-C §4b, 2026-12-05, host-tested only. `CallLogReader.maxId` and the `upToId` bound
of `CallLogReader.since` serve the recent-calls cursor: WS-C §4c, host-tested only.)
Every command returns a `CommandResult` = the journal state of its operation id (+ refusal / uncertain reason /
failure / call id / `replayed`).

### 1.2 Operation journal (spec §13)
- Key: (authenticated peer id, operation kind, operation id). Same key + same intent fingerprint → the stored result,
  nothing executed (`replayed = true`). Same key + different intent → `INTENT_MISMATCH`, nothing executed, entry
  unchanged.
- The fingerprint is HMAC-SHA256 over the length-prefixed canonical intent, keyed by a random 32-byte per-install key in
  `no_backup/telephony/`. The journal stores **no number, text, digit or USSD code** (spec §18 "minimal content").
- States: `ACCEPTED → SUBMITTING → SUBMITTED → SENT_REPORTED → DELIVERY_REPORTED`, with `COMPLETED` (call/USSD
  effect observed), `FAILED` (+ phase: NOT_SUBMITTED, SEND, DELIVERY, PLATFORM, INTERRUPTED_BEFORE_SUBMIT), `REFUSED`
  (+ refusal) and `OUTCOME_UNKNOWN` (+ reason). Allowed transitions are a table (`OperationState.canMoveTo`); a late or
  duplicate callback that would break it changes nothing and is logged (`JOURNAL_IGNORED`).
- `SUBMITTING` is written (fsync + atomic rename) **before** the platform call. Recovery at process start:
  ACCEPTED → FAILED/INTERRUPTED_BEFORE_SUBMIT (provably not sent); SUBMITTING → OUTCOME_UNKNOWN/INTERRUPTED_DURING_SUBMIT;
  SUBMITTED from another boot (BOOT_COUNT differs or unknown) → OUTCOME_UNKNOWN/REBOOTED_BEFORE_RESULT; SUBMITTED from
  this boot keeps waiting (PendingIntent callbacks restart the process). **Nothing is ever resubmitted.**
- Deadlines are monotonic (`elapsedRealtime` + boot id), never wall clock. Missing result → OUTCOME_UNKNOWN /
  NO_RESULT_BEFORE_DEADLINE. Only trustworthy late evidence (the platform's own SMS callback, an observed call) can move
  an OUTCOME_UNKNOWN entry.
- Retention: settled entries older than 7 days (default) are pruned, at most 5000 entries, unsettled ones never. The
  link layer must refuse commands older than its retry horizon (`CommandContext.fresh = false` → `STALE_COMMAND`); the
  horizon must be shorter than the retention (open question Q3).
- A journal that cannot be read or written marks itself unavailable: every new sensitive command is refused
  (`JOURNAL_UNAVAILABLE`) and an unreadable file is not overwritten.

### 1.3 Calls (C02)
- Route: **default phone app role** (`ROLE_DIALER`): `GatewayInCallService` (`IN_CALL_SERVICE_UI=true`, Telecom rings),
  dial pad activity, in-call activity, call-screening service, missed-call notification receiver. Self-managed calls of
  other apps are ignored. No `ConnectionService` and no `MANAGE_OWN_CALLS`: managing the carrier call is not an
  app-owned VoIP account (spec §14).
- `CallRegistry` (adapted from the original's `CallTable`/`CallRegistry`, now an injected class): opaque UUID call ids,
  a revision per call that grows only on a real change, observers called **outside** the registry lock (no deadlock with
  the executor), late callbacks after removal ignored, calls Telecom no longer lists pruned to ENDED, a bounded memory of
  ended ids.
- States: RINGING_IN, DIALING, CONNECTING, ACTIVE, HELD, ENDING, ENDED, FAILED (disconnect cause ERROR),
  STATE_UNKNOWN; RINGING_OUT is not observable through Telecom and is never produced. `supportedActions` follows state
  and `CAPABILITY_HOLD`.
- Commands (`CallCommandExecutor`): answer, reject, end (ringing → reject), hold, unhold, DTMF (one digit, tone stopped
  after 250 ms or at call end; digits never logged or stored), place. Checks at execution: fresh, dialer role, call id
  known and not ended (**no "only call" fallback**: a late command never hits a later call), action offered now.
  Outcome: SUBMITTED, then COMPLETED when the observed state matches (ACTIVE / ENDED / HELD), FAILED when the call ends
  instead, OUTCOME_UNKNOWN after 10 s. DTMF is COMPLETED on submission (no observable confirmation).
- Place: CALL_PHONE; number cleaned (digits, +, pauses) but not rewritten; **service codes** (star/hash before the first
  pause, MMI shape) → `SERVICE_CODE`; **emergency numbers** via `TelephonyManager.isEmergencyNumber` → `EMERGENCY_NUMBER`
  (fail closed: `EMERGENCY_CHECK_UNAVAILABLE` if the check throws); SIM by `SimSelection` (requested SIM must be active,
  else the default voice SIM, else the only SIM; never a silent switch). The operation id rides in
  `EXTRA_OUTGOING_CALL_EXTRAS`; the call that carries it (or, if Telecom dropped it, the single pending dial) completes the
  operation and gets `originatingOperationId`. No call within 15 s → OUTCOME_UNKNOWN. Never redialed.
- Local actions (in-call screen, notification Decline/End) use the same checks without the journal; Answer from the
  notification opens the in-call activity (notification trampolines are blocked on API 31+).
- Blocking: system block list when writable (default dialer), mirrored in the app's own list; the screening service
  rejects blocked incoming calls before they ring (still logged in the call log); the in-call service rejects a blocked
  caller as a last line.
- Missed calls: Telecom's `SHOW_MISSED_CALLS_NOTIFICATION` → plan → notification (call-back action only for one known
  number); `MissedCallTracker` also reports incoming calls observed to end as MISSED.

### 1.4 SMS (C01)
- Route: **not the default SMS app** this round. Read and observe the system provider (READ_SMS), wake on SMS_RECEIVED
  (RECEIVE_SMS; the message is read from the provider, the broadcast is not consumed), send with `SmsManager`
  (SEND_SMS, `createForSubscriptionId`). Android writes our sent messages into the provider itself.
- Send (`SmsSendExecutor`): fresh, SEND_SMS, non-empty recipient/body, SIM (default SMS SIM or explicit), ≤ 20 segments
  (`divideMessage`, platform segmentation) → request code allocated and persisted → SUBMITTING with the segment count →
  `sendMultipartTextMessage` with per-segment sent (immutable) and delivery (mutable, so the status-report PDU is filled
  in) PendingIntents → SUBMITTED, 180 s sent deadline.
- Callbacks: `SmsSegments` (adapted from the original's `SmsParts`) combines segments: every distinct segment's sent
  callback is needed; the first error fails the message (no automatic resend of anything); only the final segment's
  delivery report decides, an earlier segment's delivery error is kept; an early delivery report is held until "sent".
  Its state is persisted in the journal entry, so a restart between two segment callbacks loses nothing. Delivery status
  is TP-Status from the PDU: 0x00–0x1F delivered, 0x20–0x3F pending (ignored), ≥ 0x40 not delivered; no PDU → no
  conclusion (an absent receipt is not a failure, spec §17).
- Observer: `SmsObserver` reports provider rows strictly above a persisted cursor, oldest first, 200 per poll; history
  present at first start is not reported as new; without a consumer the cursor does not move. (Fixes the original's
  `coerceAtLeast(1)`, which skipped id 1.)
- Mark-read / delete (`SmsWriter`): only with the default SMS role; otherwise **"refused: role not held"**
  (`Refusal.ROLE_NOT_HELD`) and the provider is not touched. The original's adb-granted WRITE_SMS app-op is not taken.

### 1.5 Contacts, call log, SIM/device status, USSD
- Contacts and call log are **read-only** (spec §18 initial scope): phones per contact deduplicated by number key, an
  address-book version hash, name lookup; call-log paging by id with SIM mapping through the calling account. Photos,
  e-mail addresses, writes, starring and the original's debug inserts are not taken.
- Device status: per SIM subscription id, slot, display name, carrier, country, eSIM flag, signal bucket, network label
  (5G/LTE+/LTE/H+/H/3G/E/2G), service bucket, roaming; default voice/SMS SIM; battery bucket and charging; roles held;
  permissions granted. **No ICCID, IMSI, IMEI, line number, device name**, no Wi-Fi or Wireless-debugging flag.
- USSD: `TelephonyManager.sendUssdRequest` only, journaled (kind USSD), separate consent required (no consent UI yet,
  so it is refused with `CONSENT_REQUIRED`), CALL_PHONE, star/hash code shape, 30 s deadline → OUTCOME_UNKNOWN, never
  resent. The answer text is handed to the caller once and is not stored or logged.

### 1.6 Logging and privacy
`TelephonyLog` takes only `LogField`s built from opaque ids, numbers, booleans and enum names; there is no string
field, so numbers, texts, names, digits and USSD answers cannot reach logcat (tag `SC-TEL`). Tests assert this for
the SMS, call and USSD paths and for the journal file (`logsCarryNoNumberOrText`, `logsCarryNoNumber`,
`anAnswerCompletesAndItsTextIsOnlyHandedOver`). Data stays in `no_backup/telephony/` (journal, fingerprint key) and
SharedPreferences `telephony` (SMS cursor, own block list), both excluded by the existing data-extraction rules.

## 2. What came from 2tell-old (b5998b5) and what did not
Adapted (header `// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): <original path>` on each file):
`telecom/Calls.kt` → `CallTable`, `CallRegistry`, `CallStates`, `CallCommands`, `AndroidCalls`, `CallNotifications`,
`CallServices`; `telecom/CallScreen.kt` → `CallScreenRules`, `DialPolicy`; `telecom/CallNotice.kt` → `CallNotice`;
`telecom/CallTone.kt` → `CallTone`; `telecom/Blocking.kt`, `data/Lists.kt` → `Blocking.kt`; `telecom/MissedCalls.kt` →
`MissedCalls.kt`; `data/SmsRepo.kt` → `SmsProvider.kt`, `SmsSender.kt`, `AndroidSms.kt`; `data/SmsParts.kt` →
`SmsSegments.kt`; `data/ContactsRepo.kt`, `data/PhoneLabels.kt` → `contacts/Contacts.kt`; `data/DeviceRepo.kt` →
`CallLogReader`, `AndroidSimDirectory`, `SimSelection`, `DeviceStatus`; `data/Ussd.kt` (sendUssdRequest path only) →
`ussd/Ussd.kt`; tests `CallTableTest`, `CallToneTest`, `MissedCallsTest`, `CallScreenTest`, `SmsPartsTest`,
`SmsRepoTest`, `DeviceRepoTest`, `ContactsRepoTest`, `PhoneLabelsTest` → our tests. (The original sources are under
`android/app/src/main/java/app/twotell/`, not `kotlin/`.)

Changed on adoption: process-wide `object`s → injected classes; org.json → typed models; boolean flags → state machines
(`OperationState`, `SmsSegments.Phase`); minSdk 33 (pre-31 PhoneStateListener, pre-29 direction and pre-30 ICCID
branches removed); `chooseCall`'s "only call" fallback removed; `resolveSub`'s fallback to another SIM removed; delivery
PendingIntent made mutable and the report PDU read; the observer's id-1 skip fixed.

Not taken (FORBIDDEN or out of scope): handshake/crypto/key storage; anything turning on USB/Wireless debugging, adb,
`WRITE_SECURE_SETTINGS`, app-op grants, adb TCP; the USSD screen-automation fallback (`UssdRoute`, `UssdScreen`,
`UssdDialer`); ShareProxy; the self-updater; accessibility/notification scraping; `TestConnectionService` (optional,
not included: see Q6); `FindPhone.kt`, `ScheduledSms.kt`, muted conversations, audio routes/proximity, contact writes,
call-log deletion.

## 3. Permissions and roles
| Permission / role | Why | Where checked |
|---|---|---|
| `ROLE_DIALER` (requested by the user from the dial pad) | in-call service bound by Telecom: answer/reject/end/hold/DTMF, system block list, screening, missed-call broadcast | `CallCommandExecutor` (ROLE_NOT_HELD) |
| `ROLE_SMS` | **not requested this round**; checked so that mark-read/delete report "refused: role not held" | `SmsWriter` |
| `READ_PHONE_STATE` | active subscriptions, default SIMs, calling accounts, signal/service callbacks | `AndroidSimDirectory`, `AndroidDeviceStatus.watch` |
| `CALL_PHONE` | `TelecomManager.placeCall`, `sendUssdRequest` | `CallCommandExecutor.place`, `UssdExecutor`, dial pad |
| `READ_CALL_LOG` | recents (read-only) | `CallLogReader` (SecurityException → empty/null) |
| `READ_CONTACTS` | contact list and caller names (optional) | `ContactsReader` |
| `READ_SMS` | read/observe the SMS provider | `SmsProviderReader` |
| `RECEIVE_SMS` | wake the process on a new SMS (the broadcast is not consumed) | manifest receiver (`BROADCAST_SMS`) |
| `SEND_SMS` | send through `SmsManager` | `SmsSendExecutor` |
| `POST_NOTIFICATIONS` | call and missed-call notifications | notifications fail softly |
| `USE_FULL_SCREEN_INTENT` | incoming-call screen over the lock screen | `CallNotifications` |
| `android.hardware.telephony` `required=false` | the diagnostics shell still installs without telephony | — |
Not requested: `ANSWER_PHONE_CALLS` (the in-call service answers), `MANAGE_OWN_CALLS`, `READ_PHONE_NUMBERS`,
`WRITE_SMS`, `WRITE_CALL_LOG`, `WRITE_CONTACTS`, `WRITE_SECURE_SETTINGS`, `REQUEST_INSTALL_PACKAGES`
(`TelephonyManifestTest.noForbiddenPermissionIsDeclared`).

Store policy: SMS and call-log permissions are restricted on Google Play (default-handler or approved exception);
Bazaar and Myket policies were **not checked** in this workstream (Q1).

## 4. Commands run and their real results (2026-12-04, Linux cloud container, no device)
| # | Command | Result |
|---|---|---|
| 1 | `sdkmanager --sdk_root=/root/android-sdk --licenses` then `"platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` (commandlinetools 17093898) | exit 0; licence hash of D12 present |
| 2 | `scripts/doctor.sh` (ANDROID_HOME=/root/android-sdk) | exit 0; JDK 21.0.13.1, SDK android-37.2 / build-tools 36.0.0; swift, xcodebuild, adb not on PATH; "physical device tests: BLOCKED" |
| 3 | Baseline on `main` 1a1cea3: `./gradlew --no-daemon :protocol:test :core:test :app:assembleDevelopmentDebug` | attempts 1–2 FAILED (Maven Central HTTP 429 on `protoc-4.36.2.pom`), attempt 3 **BUILD SUCCESSFUL** in 1m 43s, 57 tasks |
| 4 | `./gradlew -q :app:compileDevelopmentDebugKotlin` (first compile of WS-T code) | FAILED: `SignalStrength.SIGNAL_STRENGTH_*` unresolved; fixed (`CellSignalStrength`), then compiled |
| 5 | `./gradlew :app:testDevelopmentDebugUnitTest` (several attempts, with and without `--max-workers=1`) | FAILED before running tests: Maven Central HTTP 429 on `org.robolectric:nativeruntime-dist-compat:1.0.20` (`curl` shows "You have exceeded the per-IP download limit for this file"). A container-local Gradle init script redirecting to Google's Maven Central mirror was **refused by the session's permission check and not used**. Resolution in the repo: that one jar is excluded and Robolectric runs `sqliteMode=LEGACY`, `graphicsMode=LEGACY` (`app/src/test/resources/robolectric.properties`) |
| 6 | `./gradlew --max-workers=2 :app:testDevelopmentDebugUnitTest` | 119 tests, **1 failed** (`BlockListTest.alphanumericSendersMatchOnlyExactlyAndBlanksNever`: a bug in the test's fake system list, which matched two alphanumeric senders by their empty number key); fake fixed |
| 7 | `./gradlew --max-workers=2 :app:testDevelopmentDebugUnitTest --rerun` | BUILD SUCCESSFUL; 119/119 |
| 8 | `./gradlew --max-workers=2 :app:lintDevelopmentDebug` | BUILD SUCCESSFUL; 16 issues (0 errors); the 7 in WS-T code (UnsafeProtectedBroadcastReceiver on the SMS_RECEIVED receiver, PluralsCandidate, UseKtx ×5, AutoboxingStateCreation) fixed |
| 9 | **Final:** `./gradlew --no-daemon --max-workers=2 :protocol:test :core:test :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug --rerun` | exit 0, **BUILD SUCCESSFUL** in 1m 7s, 77 tasks (25 executed). Results below |

Final results (from the JUnit XML in `build/test-results`):
- `:app:testDevelopmentDebugUnitTest`: **119 tests, 0 failures, 0 errors, 0 skipped** — JournalTest 18, SmsSendExecutorTest 19,
  SmsSegmentsTest 10, CallCommandsTest 20, CallRegistryTest 8, CallTableTest 2, CallStatesTest 3, CallToneTest 1,
  MissedCallsTest 4, CallScreenRulesTest 5, DialPolicyTest 2, SimSelectionTest 1, BlockListTest 5, SmallRulesTest 5,
  UssdExecutorTest 4, and Robolectric (SDK 36, LEGACY SQLite): SmsProviderTest 6, CallLogReaderTest 1,
  ContactsReaderTest 1, TelephonyManifestTest 4.
- `:core:test` 12/12 (executed in this session after the WS-T changes); `:protocol:test` 353/353 (executed at the
  baseline, step 3; up-to-date afterwards: WS-T changes no input of `:protocol`).
- `:app:assembleDevelopmentDebug`: `app-development-debug.apk`, 38,098,531 bytes. Built **without** the Rust
  `.so` (`build/rustJniLibs` is empty here; `app/build.gradle.kts` documents that the app builds without it and the
  Noise debug fixture then reports the library missing). Nothing was done about the `.so`; it is built on the Mac.
- `:app:lintDevelopmentDebug`: 0 errors, 8 warnings, none in `gateway/telephony/**`: `UseTomlInstead` (the two test
  dependencies, deliberately not in the shared catalogue, Q7) and pre-existing ones (OldTargetApi, NotShrinkingResources,
  LockedOrientationActivity, DiscouragedApi, MissingApplicationIcon, StaticFieldLeak, PluralsCandidate on
  `link_test_status`).

Fault injection covered by the host tests (spec §13 acceptance): crash before submission (ACCEPTED left) → FAILED
not-submitted; crash right after submission (SUBMITTING left) → OUTCOME_UNKNOWN and a retry does not resend (SMS and
dial); duplicate ids across "sessions" (new journal + executor over the same store) → replayed, one send; changed
payload under the same id → INTENT_MISMATCH, nothing sent; loss of the final sent callback → OUTCOME_UNKNOWN at the
monotonic deadline; late callback after an unknown outcome → reconciled; reboot while waiting → OUTCOME_UNKNOWN; segment
progress across process restarts; partial segment failure; old journal cleanup; journal unwritable/unreadable →
JOURNAL_UNAVAILABLE. Privacy canaries: synthetic numbers, texts, Persian text, DTMF digits and a USSD answer never appear
in the recorded logs or the journal file.

## 5. Not run / not verified
- **No device, no SIM, no Mac.** Nothing is DEVICE_VERIFIED; G2-CONTROL is untouched; no role was ever granted on a
  phone; no SMS was sent, no call placed, answered or screened. Robolectric and fakes are not device evidence.
- Not exercised on the host: `GatewayInCallService`, `GatewayCallScreeningService`, `MissedCallReceiver`,
  `SmsStatusReceiver`/`SmsReceivedReceiver` bodies, `AndroidSmsTransport`, `AndroidCallPlacer`,
  `AndroidEmergencyNumbers`, `AndroidSimDirectory`, `AndroidDeviceStatus` (TelephonyCallback), `AndroidUssdTransport`,
  `CallNotifications`, the two Compose screens (only their manifest declarations are tested).
- Device checks the coordinator needs (with a test SIM, D-list "SMS / call device tests"): Telecom keeps
  `EXTRA_OUTGOING_CALL_EXTRAS` in `Call.Details.getIntentExtras()` (else the single-pending-dial fallback applies);
  the delivery PendingIntent receives the status-report PDU (mutable intent) on Samsung; `Settings.Global.BOOT_COUNT`
  is readable; the dialer-role request and the in-call/full-screen UI work on One UI; `isEmergencyNumber` without a SIM;
  multipart Persian SMS segment callbacks; premium/short-code confirmation dialogs; SIM removal mid-operation.
- Not run: `scripts/test-protocol.sh`, differential and mutation scripts (no protocol change), any Mac script.

## 6. Open questions for the coordinator
1. **Store policy.** SMS and call-log permissions are restricted on Google Play (default handler or an approved
   exception). Bazaar and Myket policies for READ_SMS/SEND_SMS/READ_CALL_LOG were **not checked** here. C01's route
   (not default SMS app) needs a policy decision before any store build.
2. **Default SMS role?** Mark-read/delete are refused without it. Taking it means SMS_DELIVER/WAP_PUSH_DELIVER
   receivers that write the provider, a RESPOND_VIA_MESSAGE service, a SENDTO activity and MMS handling (spec §14: the
   phone must stay usable). Not implemented; owner/coordinator decision.
3. **Freshness and horizon (WS-P).** The link layer must compute `CommandContext.fresh` from a session-relative clock
   (spec §13 "Timers"); the horizon must be shorter than the journal retention (7 days default). WS-P: please add the
   fields; the mapping goes onto `CommandResult` (state, refusal, uncertain reason, failure phase/code, call id,
   replayed) and `CallSnapshot` (call id, revision, state, actions, SIM, end cause/tone, originating operation).
4. **Peer identity and journal deletion.** The journal key needs the stable authenticated pair id from the pairing
   record. Spec §18 requires that deleting the whole journal revokes old command authorization (re-pair); there is no
   delete path yet, and unpairing does not touch the journal. Decide the authorization-epoch design.
5. **USSD consent** has no UI or storage: `TelephonyGraph.ussdConsent` stays false, so USSD is refused
   (CONSENT_REQUIRED).
6. **TestConnectionService** (debug-only self-managed test line) was **not included**: it would need a debug source
   set and manifest outside WS-T's paths. If wanted, add it there, marked "loopback is never evidence".
7. **Build files.** JUnit 4.13.2 and Robolectric 4.18.1 are pinned in `app/build.gradle.kts`, not in
   `gradle/libs.versions.toml` (coordinator-owned); move them if preferred. The `nativeruntime-dist-compat` exclusion
   and LEGACY modes exist only because of the 429 limit; on the Mac they can be dropped if NATIVE mode is wanted.
8. **Application class.** The manifest now names `.telephony.TelephonyApplication` (it only holds the lazy graph). Move
   it to the gateway root if other subsystems need an Application.
9. **Shared docs to update** (not edited here): PRIVACY_DATA_MAP (new local data: journal with HMAC fingerprints and
   no content in `no_backup/telephony/`, fingerprint key, SMS cursor and own block list in SharedPreferences
   `telephony`, call/SMS/contact data passing through memory to the companion), THREAT_MODEL T5 (journal checks role and
   permission at execution), BACKLOG C01/C02 status, the diagnostics capability rows (still NOT_IMPLEMENTED; `core`
   and the diagnostics screen are not WS-T files).
10. **History sync consent** (spec §17): `SmsProviderReader.since(0, cap)` and `CallLogReader.since(0, cap)` exist, but
    when and how much history the companion may pull is a product decision.
