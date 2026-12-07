# Privacy data map (spec §23 fields)

**As of main 06ab9e8 (2026-12-05).** This map replaces the diagnostics-shell map of 75dbbac. It is built from two
read-only code audits of that commit (the gateway, then the companion and the tooling). Every open risk was
re-checked against the code when this map was written; row details come from the audits and were spot-checked.

**Status words** (CLAUDE.md) as used here:
- IMPLEMENTED: the code exists at this commit.
- AUTOMATED_TEST_VERIFIED: the named host tests cover it (JVM/Robolectric for the gateway, SwiftPM on Linux for the
  companion). This is never device evidence.
- DEVICE_VERIFIED: only the behaviour named, and only where a `docs/TEST_RESULTS.md` row (#N) is cited.
- Nothing in this file is device evidence unless it cites a TEST_RESULTS row. "Not run" means that no execution is
  recorded.

**Scope facts that hold for every row:**
- **Gateway builds.** There are two flavors, `development` and `lab`, and no store flavor. The only release variant
  is `developmentRelease`; lab release is disabled. G22 exists in the lab flavor only.
- **Companion builds.** Every companion row except C19 and the DIAG1 lines of C18 exists **only in debug builds**. A
  Release build shows only `DiagnosticsView` and starts no link service (`IA/SimCompanionApp.swift`,
  `IA/Link/CompanionLinkService.swift`). No release build has run on the phones.
- **One SIM in the gateway phone since 2026-12-06.** SIM-CONTROL-1 ran once (TEST_RESULTS #203–#206,
  `evidence/EV-SIM-CONTROL-1-1.json`): one phone, one SIM of carrier 1, debug builds ad99a58, the iPhone app in
  front. SMS sends and an incoming SMS event, device status, call states, call actions, a missed call and call-log
  rows crossed the authenticated link on the phones, and the iPhone posted an SMS and a missed-call notification.
  The captured log lines (the gateway's `SC-CMD`, `SC-TEL` and `SCLinkTest` lines, the iPhone app's `LK1` and
  `DIAG1` lines) held no number and no message text (#206). The run checked no storage, retention, backup or
  deletion behaviour and nothing outside the foreground; contacts and USSD did not run. The telephony rows below
  add what it showed; the rest of the map is as of 06ab9e8.
- **IP egress off the phones, per gateway build.** `scripts/check-lab-isolation.sh` builds each gateway variant and
  reads its permissions with aapt2: each variant has an exact list, and any added or missing permission fails the check
  (rule P1, with the package name and debuggable flag checked first, P2).
  - Development release: no `INTERNET`, so the platform refuses every socket: no IP egress. It carries no lab code
    (L1, L2) and no account client (A1: no account or sign-in classes, no `/v1/customer/` strings, no sign-in component,
    `:account` not on its classpath). `scripts/check-network-isolation.sh` (N4) checks the same APK on its own.
  - Lab debug: `INTERNET`, for the loopback socket between the shell-uid audio helper and the lab app (G22, audio r2
    U2); no account client (A1). `scripts/check-network-isolation.sh` allows network references only in the lab
    packages and the account module there, and the account module is absent (NL). That the socket goes to 127.0.0.1
    only is the lab code's own constant; no check reads the address.
  - Development debug (ADR-0013, PROPOSED): `INTERNET`, for customer sign-in alone (`AA/src/developmentDebug/
    AndroidManifest.xml`). Account data (G27–G30) goes over HTTPS to the account server set at build time (the
    `:account` Gradle property `simcompanion.accountBaseUrl`, empty by default: then nothing is sent), or, after a
    debug-only switch on the account screen, over HTTP or HTTPS to a development server on 127.0.0.1, localhost or
    10.0.2.2 (G31). `scripts/check-network-isolation.sh` reads its dex and network security config: only the
    `:account` module references a network API (N1; third-party classes from a reviewed list, N3); the sign-in glue
    references no telephony, provider, Bluetooth, `Build` or other device API and no link, pairing, telephony, media,
    command, core, protocol or secure-session code (N7); no other first-party class references the account client or
    names it in a string (N6); cleartext is allowed to those three hosts only, and only system CAs are trusted (N8).
    The permission is per app, not per module: the isolation is checked at build time, on the dex, not enforced at
    run time (RG20; its limits are listed in ADR-0013).

  The default iPhone build has no entitlements file: no push, iCloud or app groups. The opt-in contacts build
  (`apps/ios/project-contacts.yml`, D22) adds one App Group, shared only by the app and its Contact Provider
  extension (C23); still no push or iCloud. Data leaves the apps only in these ways:
  - over BLE: GATT / L2CAP CoC sessions to the paired phone; advertising and the unauthenticated discovery-info
    characteristic to any nearby scanner (G24, no personal data);
  - optically: the pairing QR from the gateway's screen to the iPhone's camera (G3, C4);
  - over the cellular network to the carrier, on the iPhone's command: SMS destinations and bodies, dialled numbers,
    DTMF digits and USSD codes (G9, G11, G15; USSD is refused in every build);
  - lab flavor only: loopback TCP (127.0.0.1) between the shell-uid audio helper and the lab app, carrying call
    audio inside the gateway (G22);
  - development debug gateway builds only: account requests to the account server (G27–G31, above);
  - in the opt-in contacts build only, into the iPhone's Contacts database through the Contact Provider extension
    (C23), where apps with Contacts access, Phone and Mail can read it;
  - into the OS stores named in the rows: notifications, CallKit call history, pasteboard and app snapshot on the
    iPhone; notifications, the system SMS sent box, the system call log and Recents snapshots on the gateway;
  - into logs.

**Path abbreviations:**
- `GW` = `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway`
- `PR` = `apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol`
- `IA` = `apps/ios/App/SimCompanion`
- `IK` = `apps/ios/Sources`
- `AA` = `apps/android/app`
- `AC` = `apps/android/account/src/main/kotlin/com/example/simcompanion/account` (ADR-0013 branch)
- `AD` = `apps/android/app/src/developmentDebug/kotlin/com/example/simcompanion/gateway/account` (ADR-0013 branch)

Open risks are numbered in [Open privacy risks](#open-privacy-risks): RG = gateway, RC = companion, RT = tooling.
The rows refer to them by number.

## 1. Android gateway

| id | data_class | purpose | origin | storage | key_owner | transit_path | retention | backup_eligibility | access_roles | consent | deletion_method | diagnostics_risk | status / evidence | code |
|----|-----------|---------|--------|---------|-----------|--------------|-----------|--------------------|--------------|---------|-----------------|------------------|-------------------|------|
| G1 | Pairing trust record: the gateway's static key pair and the pinned companion public key | Authenticates LK1 Noise sessions (PAIRING with the QR PSK, then RECONNECT) and L2CAP KK handshakes; decides whether a session belongs to the stored pairing | Key pair made on the gateway when the pairing object starts without a readable record. The companion key comes from handshake message 3 and is stored only at key confirmation (PERSIST_PEER) | `no_backup/trust-v1.bin`, a TR1 record (role, flags, private key, public key, optional peer key) sealed with AES-256-GCM. Written as .tmp + rename, without fsync. Kept in credential-encrypted storage (the app is not direct-boot aware). In memory: public keys only; the private key is read for each handshake and zeroed after it (best effort) | Keystore key G2 | The private key never leaves the phone. The public key is in the QR and the handshakes | Unpair drops the peer key and keeps the gateway key pair (RG4). An unreadable record is deleted and a new key is made. Otherwise until uninstall / clear data | Excluded: `allowBackup=false`, data extraction rules exclude every domain (cloud backup and device transfer), `no_backup/`, sealing key not exportable | App uid. On debuggable builds `adb run-as` can copy the file but cannot open it | The owner taps Pair and the iPhone scans the QR; Unpair asks for confirmation | Unpair: FORGET_PEER, then CLOSE_SESSION. CLEAR_TRUST when unreadable. Uninstall. `KeystoreSealer.destroy()` is never called | Low: logs carry the pairing state and the Keystore level only | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (TrustAndPairingFlowTest, PairingKeyringTest); DEVICE_VERIFIED: no ALLOW_BACKUP flag, record location, restart, reinstall, old record refused (#113 K1–K5); restart PAIRED from the stored trust, unpair during a session (#122 R3/R8, #143). Not run: cloud backup, device transfer, StrongBox | `GW/pairing/GatewayPairing.kt`, `GW/pairing/KeystoreStorage.kt`, `PR/TrustRecord.kt`, `PR/PairingFlow.kt`, `AA/src/main/AndroidManifest.xml`, `AA/src/main/res/xml/data_extraction_rules.xml` |
| G2 | Keystore wrapping key `sc_trust_wrap_v1` | Seals and opens G1 | Generated in AndroidKeyStore on first use (StrongBox tried first) | Android Keystore: AES-256-GCM, randomized encryption, **no user-authentication and no unlocked-device requirement**, because the gateway serves while locked (RG16) | Keystore, app uid; not exportable | None | Until uninstall / clear data | Keystore keys are never backed up | Code running as the app uid, after the first unlock | n/a | Uninstall / clear data | Low: only the security level is logged and shown | IMPLEMENTED; DEVICE_VERIFIED indirectly (#113 K5: an old sealed record does not open after a reinstall). StrongBox not run | `GW/pairing/KeystoreStorage.kt` |
| G3 | Pairing window / QR text (gateway public key, one-time PSK, attempt id) | Authenticates the first handshake | PSK and attempt id from SecureRandom when Pair is tapped | Memory only; the QR is on screen under FLAG_SECURE | Gateway app | Optical only (screen to camera); never sent over BLE | 120 s window, single use, at most 5 failures, 15 s grace after it is consumed | n/a | Anyone who sees the screen during the window. A debug-only launch extra can lift FLAG_SECURE | Pair tap | Cancel, expiry or consumption (ERASE_ATTEMPT) | Low: the QR text is never logged, window states only | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (PairingBootstrapTest, PairingKeyringTest); DEVICE_VERIFIED (#122 R0 FLAG_SECURE blocked 3 reads, leak check 0; R2 consumed QR refused; R4 expiry). Zeroing of the PSK not verified | `GW/pairing/GatewayPairing.kt`, `GW/ui/PairingCard.kt`, `GW/MainActivity.kt` |
| G4 | Session secrets: Noise state, transport keys, L2CAP channel keys; the 6-digit pairing confirmation code | Encrypts and authenticates every link record | A Noise handshake per session (snow through the Rust FFI); a KK handshake per L2CAP channel | Memory only; sessions are renewed after their maximum age | Both phones, per session | BLE GATT (LF1), L2CAP CoC | One session; dropped at close, renewal or process end | n/a | App process | Pairing | Session end | Low to medium: no key bytes are logged, but the confirmation code is logged at the READY of a PAIRING session and shown on the link-test tab (RG9) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (NoiseLinkAuthenticatorTest, ChannelAuthenticatorTest, LinkDriverTest); DEVICE_VERIFIED sessions (#143) and L2CAP BULK (#161). snow's internal state is not wiped (TOB-SNOW-8, TEST_RESULTS gaps) | `PR/LinkDriver.kt` (`enterReady`), `PR/NoiseLinkAuthenticator.kt`, `GW/link/GatewayLinkSession.kt` |
| G5 | Command authorization state: SharedPreferences `commands` | Scopes operation ids, SIM refs, event numbers and sync cursors to one pairing | Gateway SecureRandom at the first authorized session of a pairing | `shared_prefs/commands.xml`, plaintext:<br>• `cmd_epoch` = 16-byte epoch id plus the SHA-256 of the pinned companion key<br>• `cmd_simrefs_<epoch>` = subscription id ↔ 12-byte ref<br>• `cmd_event_seq_<epoch>`<br>• `cmd_contacts_seen_<epoch>` = the 16-hex address-book version this pairing last saw (a hash of raw-contact ids and versions; no name, number or time; D22) | None (uid + FBE) | SIM refs go to the iPhone; 4 epoch bytes are in each sync cursor; the key hash is never sent | Indefinite. `revoke()` runs only when a later authenticated session finds no pairing, so after Unpair the key hash normally stays until the next pairing. Per-epoch keys are never deleted (RG3). **Since ca2859a: Unpair removes the epoch, its key hash and every per-epoch key; a new epoch removes other epochs' keys (RG3; host-tested only)**. **Since 4d8adbf and eaba17b also a gateway start with no paired companion (REPAIR_REQUIRED included; checked by reading only) and every session change with no pairing, so what a command racing Unpair writes goes when the session closes (RG3; host-tested only)** | Excluded (sharedpref domain) | App uid; `adb run-as` on debuggable builds | Pairing | Overwritten at the next pairing; uninstall / clear data. **Not on Unpair** (since ca2859a: also on Unpair; since 4d8adbf and eaba17b also at a start with no paired companion and at a session change with no pairing) | Low: an 8-hex epoch prefix in `SC-CMD` | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (CommandRouterTest epoch and cursor tests); not device-verified | `GW/command/CommandSupport.kt` (`AuthorizationEpochs`, `SimRefs`, `EventSequence`, `SyncCursor`), `GW/command/CommandHost.kt` (`forgetPairing`), `GW/command/CommandRouter.kt` (`authorizedEpoch`, `end`), `GW/pairing/GatewayPairing.kt` (`init`, FORGET_PEER) |
| G6 | Gateway device and SIM status | Shows battery, SIMs and service on the iPhone; lets the user choose a SIM | SubscriptionManager, TelephonyManager, battery. ICCID, IMSI, IMEI and the line number are never read | Memory (SIM refs as in G5) | n/a | `device_status`:<br>• battery bucket, charging<br>• per SIM (≤ 4): sim_ref, SIM display name (≤ 32), operator name (≤ 64), service, roaming, signal bucket, slot, default flags<br>• roles, features | Memory | n/a | The paired iPhone; the person at the gateway | READ_PHONE_STATE, pairing | Not stored | Low: counts; `SIM_WATCH` logs the local subscription id | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (CommandRouterTest); sent to the iPhone on the phones with a SIM, in the foreground (#203–#205) | `GW/telephony/device/DeviceStatus.kt`, `GW/command/WireMapping.kt` |
| G7 | SMS read from the system provider and sent to the iPhone (pages, events, id lists) | History sync, new-SMS events, reconciliation | `content://sms` (READ_SMS): id, thread, address, body, date, type, read, sub_id. Woken by SMS_RECEIVED (PDUs not read) and a ContentObserver | The app stores no SMS: rows live in memory for one page or event. The OS provider is the store | n/a at rest; session keys in transit | Authenticated LK1 only:<br>• `sms_page` (cursor, optional window inside the query)<br>• `fetch_ids` (not windowed)<br>• `sms_event` (kind RECEIVED) for every provider row above the observer cursor (G8): live while an authorized session is active, and, when the next authorized session becomes active, the rows that arrived while none was, starting from the stored cursor (up to 200 at activation, the rest at the next provider change). This includes the first session of a new pairing, so a different iPhone gets the backlog as live events (RG18). **Since ca2859a and 04f3aa5: inbox rows only (RG10), and none received before Unpair or before a new pairing's first authorized session (RG18); host-tested only**. **Since 046a9b0 this also holds when the SMS store could not be read, or was answered as empty, at that moment: only rows dated at or after it are sent then (RG18; host-tested only)**. **Since a2076da only those also dated at most 2 min after the first read that works then; since 89da8ca the activation's rows leave before any answer of that session (RG18; host-tested only)**<br>• `reconcile_result` (ids)<br>Address ≤ 64, body ≤ 4000 | None beyond the request. History depth is set by the iPhone's requests (RG12) | The app keeps no copy | Sessions of the stored pairing; READ_SMS re-checked per request | READ_SMS / RECEIVE_SMS and pairing; no per-dataset consent on the gateway | n/a. `sms_modify` is always refused (no SMS role) | Low: counts and seq only | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (ProviderReadersTest, CommandRouterTest, AndroidGatewayDataTest); an SMS event sent to the iPhone on the phones, in the foreground (#204 S2); reads, storage and retention not device-verified | `GW/telephony/sms/SmsProvider.kt`, `GW/command/CommandHost.kt` (`subscribe`), `GW/command/CommandRouter.kt` (`onNewSms`, sync), `GW/command/WireMapping.kt` |
| G8 | SMS observer cursor (`telephony_sms_cursor` in prefs `telephony`); since 046a9b0 also the boundary's time (`telephony_sms_floor`) | Reports each new provider row once, across restarts. **It also decides which stored SMS are pushed as live events.** At 06ab9e8 it was not per epoch and did not move while no session consumed rows, so everything above it went out as `sms_event` at the next authorized session, of this or a new pairing (G7, RG18). **Since ca2859a it moves at Unpair and at a new pairing's first authorized session (see deletion); within one pairing the rows above it still go out at the next session. Since 046a9b0 the floor bounds what a cursor of 0 or unknown can report (RG18; host-tested only)** | The highest provider id handed to a live session. At 06ab9e8 set to the current maximum only when the observer first starts with no stored value. **Since ca2859a also set at the boundaries (`SmsObserver.rebase`: the newest id, or unknown when unreadable). Since 046a9b0 the floor is the wall time of the last boundary (or of the first poll when none ran), the first start no longer sets the cursor, and a cursor of 0 or unknown reports only rows dated at or after the floor** | `shared_prefs/telephony.xml` (one long; since 046a9b0 two, written in one edit at a boundary; since 8a7e053 that edit is committed: on disk before a new pairing's epoch is written) | None | None | At 06ab9e8: indefinite; not reset on Unpair or a new pairing. **Since ca2859a: replaced at Unpair and at a new pairing's first authorized session; since 4d8adbf also at a gateway start with no paired companion. Otherwise indefinite** | Excluded | App uid | READ_SMS | Uninstall / clear data. **Not on Unpair or a new pairing** (at 06ab9e8). **Since ca2859a: moved to the provider's newest row at Unpair and at a new pairing's first authorized session, unknown when the provider cannot be read then (RG18; host-tested only).** At ca2859a the first read that worked after an unknown cursor started at the newest row (an SMS that arrived meanwhile got no event), and a read the system answered with an empty result (a soft denial) was taken for an empty provider (the history was then reported). **Since 046a9b0 the boundary stores its time with the cursor; while the cursor is 0 or unknown only rows dated at or after it are reported, so neither replays history dated before it (RG18 residual (b) aside) and an SMS that arrives after the boundary is reported once reads work. Since eaba17b a new pairing's boundary runs before its epoch is stored (a process ending between them repeats it); since 4d8adbf a start with no paired companion also moves it**. **Since a2076da the first read that works after a cursor of 0 or unknown decides every row up to the newest one then (an event only if dated at or after the floor and at most 2 min after that read) and the cursor becomes that newest row, so history dated more than 2 min after that read is not replayed (history dated between the floor and then is: RG18 residual (a)); when 200 or more rows up to that newest one are dated at or after the floor, that read decides only the rows up to the 200th of them and the rows after it come by id, whatever their date (RG18 residual (b)); since 8a7e053 the boundary's edit is committed (RG18; host-tested only)** | The values are an id and a time, never logged. Their effect is not low: they select which received SMS (OTPs included) cross the link as events and become iPhone notifications (C14, RG18) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (ProviderReadersTest: no consumer, no move; restart continues from the stored cursor; boundary; since 046a9b0 soft-denied and failed reads at a boundary and a first start, a live SMS after an unreadable boundary; UnpairCleanupTest: Unpair and the production wiring of the new-pairing boundary; since a2076da and 8a7e053 history dated ahead after an untrusted boundary, more rows than one poll, the committed write) | `GW/telephony/sms/SmsProvider.kt` (`SmsObserver.poll`, `rebase`), `GW/command/CommandHost.kt` (`forgetPairing`, `AndroidGatewayData.smsEventsFromNow`, `subscribe`), `GW/command/CommandRouter.kt` (`newEpoch`), `GW/pairing/GatewayPairing.kt` (`init`) |
| G9 | Outgoing SMS sent on the iPhone's command (destination, body, SIM) | The iPhone user sends through the gateway's SIM | `sms_send` from the paired iPhone | Memory for the call; the journal (G10) keeps an HMAC of (destination, body, subscription) and segment progress. **For a non-default SMS app, the platform writes the sent message to the system sent box** (Android documentation; not checked on a device) | G10 key; the provider has none | In over LK1; out to the carrier via `SmsManager.sendMultipartTextMessage` | Journal: 7 days after it settles (RG2). Provider copy: indefinite, outside the app's control (RG11) | Journal excluded; the provider copy is outside the app's rules | Authorized epoch only; fresh command (30 s horizon); SEND_SMS and SIM checked at execution | SEND_SMS, pairing; one user action per send | Journal pruning; none for the provider copy | Low: op ids and states | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (SmsSendExecutorTest incl. logsCarryNoNumberOrText); SMS sent on the phones on the iPhone's command, in the foreground (#203, #204); the captured `SC-CMD` and `SC-TEL` lines held no number or text (#206); the system sent box not checked | `GW/telephony/sms/SmsSender.kt`, `GW/telephony/sms/AndroidSms.kt`, `GW/command/CommandRouter.kt` |
| G10 | Operation journal `journal.tj1` and intent-fingerprint key `fingerprint.key` | Stops duplicates and replays of sensitive commands; honest unknown outcomes after a crash | One entry per journaled command (SMS send, call place / answer / reject / end / hold / unhold / DTMF, USSD) | `no_backup/telephony/journal.tj1` (TJ1 text, fsync + atomic move): peer `e:<epoch>`, kind, op id, HMAC-SHA256 fingerprint, state, times, call id, SMS segment progress. `no_backup/telephony/fingerprint.key`: **32 raw bytes, not Keystore-wrapped** (RG1) | File permissions only | None directly; operation updates are derived from it | Settled entries are dropped after 7 days or beyond 5000; unsettled entries are kept. `prune()` runs only at process start (RG2); the key is never rotated | Excluded | App uid; `adb run-as` on debuggable builds reads both files | Implied by each command | `prune()`; not cleared on Unpair; uninstall | Low in logs (ids, kinds, states) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (JournalTest); on the phones an operation id sent again was answered from the journal with no second SMS (#204 X1); the files not checked on the phone | `GW/telephony/TelephonyGraph.kt`, `GW/telephony/journal/OperationJournal.kt` (`prune`, `IntentFingerprinter`), `GW/telephony/calls/CallCommands.kt` (`fingerprint`) |
| G11 | Live calls and call control (numbers, call refs, dial / answer / reject / end / hold / DTMF) | Show and control the gateway's carrier calls from the iPhone | Telecom InCallService (dialer role); commands from the iPhone | Memory: call registry snapshots, CallRefs (12 random bytes per call, ≤ 256); journal fingerprints (G10) | n/a | `call_state` / `call_snapshot` (number filtered to `[0-9+*#]`, ≤ 40); in: `call_dial`, `call_command` (one DTMF digit); out to the carrier: the dialled number and DTMF tones | In the app: process lifetime; ended calls pruned. **Telecom writes carrier calls, including those placed on the iPhone's command through `TelecomManager.placeCall`, to the system call log** (platform behaviour, not checked on a device); G13 later syncs those rows back to the iPhone. That copy is indefinite and outside the app (RG11) | n/a in the app; the system call log is outside the app's rules | Stored pairing's sessions; the person at the gateway | Dialer role, CALL_PHONE, pairing. Emergency numbers and MMI codes are refused from the remote side | Process end, prune. The app never deletes the system call-log entry | Low: 8-hex ref prefixes, states | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (CallRegistryTest, CallCommandsTest incl. logsCarryNoNumber and emergency refusal); calls dialled, answered, held, unheld, sent DTMF, rejected and ended on the iPhone's command on the phones, in the foreground (#204, #205); the captured lines held no number (#206); the emergency refusal not run on a phone | `GW/telephony/calls/CallServices.kt`, `GW/telephony/calls/CallCommands.kt`, `GW/telephony/calls/AndroidCalls.kt` (`AndroidCallPlacer.placeCall`), `GW/command/WireMapping.kt` |
| G12 | Missed calls (number, count, contact name for the gateway notification) | Missed-call notice on the iPhone and on the gateway | Telecom `SHOW_MISSED_CALLS_NOTIFICATION` extras (receiver requires MODIFY_PHONE_STATE); name from PhoneLookup | Memory; NotificationManager | n/a | `missed_call` (call_ref, number, presentation, time, sim_ref); local notification | Until the notification is tapped or cleared; memory | n/a | Anyone seeing the gateway's screen or lock screen; notification listeners (RG7) | Dialer role, READ_CONTACTS, POST_NOTIFICATIONS | Auto-cancel / delete intent | Low: count, ref prefix | IMPLEMENTED; partly AUTOMATED_TEST_VERIFIED (CallRegistryTest, CommandRouterTest); notification untested; a missed call reported and counted on the phones (#204 C5); the gateway's own notification not checked | `GW/telephony/calls/CallServices.kt`, `GW/telephony/calls/CallNotifications.kt`, `GW/telephony/contacts/Contacts.kt` |
| G13 | Android call log rows | Recents and history on the iPhone | CallLog provider (READ_CALL_LOG): id, number, CACHED_NAME, date, duration, type, account | None (memory per request) | n/a | `call_log_page`: number filtered, presentation, type, time, duration, sim_ref. **CACHED_NAME is read but not sent** (RG12). Also `dataset_changed`, `reconcile_result` | n/a; the window is set by the iPhone | n/a | Stored pairing's sessions; READ_CALL_LOG re-checked | READ_CALL_LOG, pairing | Read-only | Low (counts) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (ProviderReadersTest, CommandRouterTest); call-log rows sent after each call on the phones (#204, #205: `SYNC dataset=SYNC_DATASET_CALL_LOG` lines give counts only); their content not checked | `GW/telephony/calllog/CallLogReader.kt`, `GW/command/WireMapping.kt` |
| G14 | Contacts (entries with phone numbers) | Names for numbers on the iPhone | ContactsContract phone rows (READ_CONTACTS): id, display name, number, type, custom label, starred. No photos, no e-mail | None: the whole address book is read into memory per request | n/a | `contacts_page`: name ≤ 128, ≤ 16 numbers ≤ 40, label ≤ 32, starred; `reconcile_result` (ids). **D22 (claude/d22-contacts):** also `stable_id` (16 opaque bytes, G26; sent only with the lowest row id when two aggregates share a lookup key), `revision` (a 63-bit hash, keyed like the stable id, of the contact's raw-contact ids and versions, no edit time) and `dataset_changed(CONTACTS)` from a debounced provider observer (no content); a refused read is answered PERMISSION_REVOKED, never as an empty page | n/a | n/a | Stored pairing's sessions; READ_CONTACTS re-checked | READ_CONTACTS, pairing; no separate opt-in, no account filter (RG12) | Read-only | Low (counts) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (ProviderReadersTest, CommandRouterTest); not device-verified | `GW/telephony/contacts/Contacts.kt`, `GW/command/WireMapping.kt` |
| G15 | USSD codes and network answers | Run USSD from the iPhone | `ussd_request`; answer from the network | Answer never stored or logged; journal keeps HMAC(code, subscription) | G10 key | `ussd_response` (≤ 512), `ussd_session_ended` | Journal entry only | Excluded | Stored pairing's sessions | **Separate USSD consent (spec §16): `ussdConsent` is a volatile false with no consent screen**, so every request is refused CONSENT_REQUIRED and the feature is not advertised | Journal pruning | Low | IMPLEMENTED but disabled in every build; AUTOMATED_TEST_VERIFIED with consent forced (UssdExecutorTest, CommandRouterTest) | `GW/telephony/TelephonyGraph.kt`, `GW/telephony/ussd/Ussd.kt` |
| G16 | Own block list | Reject blocked callers before ringing | `BlockList.setBlocked()`, **which nothing calls** (no UI, no wire command); screening also reads the system BlockedNumbers provider | If written: raw numbers as a StringSet in `shared_prefs/telephony.xml` (`telephony_blocked`), plaintext | None | None | Indefinite if written | Excluded | App uid | n/a | `setBlocked(n, false)`; uninstall | Low | IMPLEMENTED but dormant; AUTOMATED_TEST_VERIFIED (PoliciesTest) | `GW/telephony/calls/Blocking.kt` |
| G17 | Gateway notifications (call, missed call, foreground service) | Call UI, missed-call notice, visible sign that the link service runs | Calls (`telephony_calls`, high importance): title / CallStyle person = raw number or "Unknown caller", full-screen intent while ringing. Missed: name or number, or a count. Service (`link_test`): "SIM Companion link test running / Development Bluetooth test, not authenticated." | System NotificationManager | n/a | Local; readable by notification-listener apps | Until cancelled | n/a | Anyone viewing the screen or lock screen | POST_NOTIFICATIONS, USE_FULL_SCREEN_INTENT | cancel on call end, auto-cancel, service stop | Low | IMPLEMENTED; foreground notification DEVICE_VERIFIED (#70; #163 S1/S2 isForeground=true); call and missed-call notifications neither host-tested nor device-verified. No lock-screen redaction (RG7); "not authenticated" text is wrong for the paired session (RG8). **Since 647384b: the paired session shows "SIM Companion link running / Authenticated, encrypted Bluetooth link for the paired iPhone.", debug fixture keys "Development Bluetooth test with debug keys." (en and fa; host-tested only)**. At 647384b that paired text showed whenever the session ran on the pairing's keys, also with no iPhone paired (after Unpair, after a reboot of an unpaired gateway, from the first Pair tap). **Since adad40c it shows only while an iPhone is paired (state PAIRED); otherwise "SIM Companion: no iPhone paired / No iPhone is paired; the Bluetooth link is waiting for a pairing." (en and fa; host-tested only)**. **Since 0e2f85e a start the controller refuses (the LT1 echo on a paired gateway without the debug opt-in) starts no service, so no notification shows for it (host-tested only)** | `GW/telephony/calls/CallNotifications.kt`, `GW/link/LinkTestService.kt`, `AA/src/main/res/values/strings.xml` |
| G18 | Data on the gateway's own screens, and the Recents snapshots the OS keeps of them | Dial pad and in-call screen (dialer role); diagnostics; pairing | Dialer: typed number, SIM names. In-call: caller numbers over the lock screen. Link-test tab: the last 60 `SCLinkTest` lines (incl. the confirmation code). Pairing card: state, Keystore level, QR | Memory (Compose state). **The OS keeps a Recents snapshot** of MainActivity (for example the link-test tab with the confirmation code) and of DialerActivity (the typed number). Only InCallActivity is `excludeFromRecents`, and FLAG_SECURE, which also blanks the snapshot, is set only while the QR is composed (platform behaviour, not checked on a device) | OS (snapshot) | None | In the app: process lifetime. Snapshot: until the OS replaces or drops it | n/a | The person holding the gateway; Recents viewers | n/a | Process end; nothing in the app removes a snapshot (RG19) | Low | IMPLEMENTED; diagnostics screen observed on the device (#38); dialer / in-call not device-verified with a live call; no snapshot protection outside the QR window (RG19) | `GW/telephony/ui/DialerActivity.kt`, `GW/telephony/ui/InCallActivity.kt`, `GW/ui/LinkTestScreen.kt`, `GW/ui/PairingCard.kt` (FLAG_SECURE), `GW/link/LinkTestController.kt`, `AA/src/main/AndroidManifest.xml` |
| G19 | Structured logs `SC-TEL`, `SC-CMD` | Diagnose commands and telephony | `TelephonyLog` / `CommandLog`: enum event plus `LogField` (private constructor; only id / num / flag / enum factories): op ids, call UUIDs, 8-hex prefixes, counts, flags, enums, local subscription id | Logcat ring buffer (system), bugreports | n/a | `adb logcat -s SC-CMD SC-TEL` to the Mac in the SIM-control scripts (T1) | Ring rotation; Mac files (T1) | n/a | adb, bugreport, privileged READ_LOGS | Developer action | Rotation / `logcat -c` | Low by API design; `LogField.id` accepts any string ≤ 64 (RG14) | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (CommandRouterTest.noNumberTextOrDigitReachesTheLogs, SmsSendExecutorTest, CallCommandsTest, CallRegistryTest); captured on the phones in SIM-CONTROL-1 (#203–#205): no number or text in them (#206) | `GW/telephony/common/TelephonyLog.kt`, `GW/command/CommandSupport.kt`, `scripts/mac/sim-control-run.sh`, `scripts/mac/sim-control-preflight.sh` |
| G20 | Free-text logs `SCLinkTest`, `SC.media` (media pump), `SC.lab` (lab bridge; `sim-lab` before audio r2 U2) | Device-run diagnostics of link, pairing, L2CAP, boot start, synthetic events | `LinkTestController.log()` and the link, pairing and media classes. Content:<br>• link states, capability summaries, pairing and window states, Keystore level<br>• **pairing confirmation code**, handshake failure reasons, PSMs and offer prefixes<br>• boot decisions, SYNTH lines, exception class names<br>Some exception messages are logged verbatim. No BLE address or name | Logcat; 60 lines on the link-test tab | n/a | `capture-lt1.sh` takes only `SCLinkTest:I` to the Mac (T1); sanitized excerpts in `evidence/` (T3). `SC.media` and `SC.lab` lines stay in logcat: no script captures them | Ring rotation; Mac files and git (`SCLinkTest` only) | n/a | adb, bugreport, READ_LOGS; viewers of the tab | Developer action | Rotation; Mac files by hand | Low to medium: free text without a type-level allowlist; `Log.i` stays in release builds (RG13) | IMPLEMENTED; `SCLinkTest` captured in every recorded device run; #122 leak check 0; #162 and #184 import scans found nothing personal. GatewayMediaPumpTest checks only that a stats line is emitted and that the pump's `SC.media` lines hold no 8-byte run of a record's audio payload in hex (`logLinesCarryNoPayloadOrSamples`). No host test checks `SCLinkTest` lines (including CallMediaController's `LK1 media:` lines) or `SC.lab` lines for numbers, texts or names. Since audio r2 U2 the `SC.lab` lines log exception class names only, never messages | `GW/link/LinkTestController.kt`, `GW/link/L2capChannelListener.kt`, `GW/media/GatewayMediaPump.kt`, `GW/media/CallMediaController.kt`, `AA/src/lab/java/.../lab/HelperBridge.kt`, `scripts/mac/capture-lt1.sh` |
| G21 | Debug-only launch extras: Noise fixture keys, synthetic events, unauthenticated LK1 opt-in, L2CAP probe, pairing / screenshot extras | Unattended device runs from the Mac | MainActivity extras; synthetic keys made for one run | Memory; fixture extras removed after reading, never logged | Mac run script | `adb am start`; synthetic events carry seq and session ms only, never SMS or calls | Process lifetime | n/a | Whoever can start the exported MainActivity with extras | Developer action | Process end; Pair drops fixture keys | Low | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (SyntheticEventSenderTest, L2capBulkProbePlanTest); synthetic events used on devices (#173, #183). Unauthenticated opt-in, L2CAP probe and pairing extras check `BuildConfig.DEBUG`; **fixture keys and the `sc_link_test` auto-start check only `LINK_TEST_ENABLED`, true in both flavors** (RG6). **Since 3a21c55 they also need `BuildConfig.DEBUG` (`GW/LaunchExtras.kt`; host-tested only)** | `GW/MainActivity.kt`, `GW/link/NoiseFixture.kt`, `GW/link/SyntheticEventSender.kt`, `AA/build.gradle.kts` |
| G22 | LAB-001 call audio (lab flavor only): remote party downlink capture, uplink injection, MEDIA frames; helper port and token | Investigate call-audio bridging (WS-G, ADR-0006 R9) | Shell-uid helper started from the tester's computer; lab app connects over 127.0.0.1 (one-shot token, peer-uid check) with `INTERNET`, declared in the lab manifest only (loopback to the helper; checked absent from the development APKs and present in the lab debug APK by `scripts/check-lab-isolation.sh`, audio r2 U2); one MEDIA offer per ACTIVE call on the stored pairing's session, also for a bridge connected during the call; the helper's START reports `started` only when capture opened, and a failed START or a lost helper releases the channel | Memory only (jitter buffers; at most 5 queued records per direction, FRAMING.md 7.7); the helper writes no audio to file or log | L2CAP KK channel keys | Helper → loopback TCP → lab app → L2CAP MEDIA → iPhone. The development flavor has no port, so it never offers MEDIA | None (real time) | n/a | Lab flavor only: debug-only, release disabled, `scripts/check-lab-isolation.sh` | LAB-001 procedure (consenting participants); no in-app prompt for the remote party (RG17) | Pump stop at call or session end | Low: counts and reasons | IMPLEMENTED (lab); AUTOMATED_TEST_VERIFIED (GatewayMediaPumpTest, CallMediaControllerTest, LabMediaPortTest, HelperBridgeTest, FlavorCallAudioPortsLabTest, StartReportTest; audio r2 U2 in docs/workstreams/AUDIO-R2-LAB.md); not device-verified (LAB-001 H2–H4 need a live consenting call; the bridge has never connected on a phone) | `GW/media/CallMediaController.kt`, `AA/src/development/.../media/FlavorCallAudioPorts.kt`, `AA/src/lab/.../media/FlavorCallAudioPorts.kt`, `apps/android/labhelper/.../CallAudio.kt` |
| G23 | Foreground service `LinkTestService` and `BootReceiver` | Keep the LK1 session (SMS events, calls, commands) alive off screen and restart it after a reboot | Service in development and lab manifests; BootReceiver in development only (not exported, not direct-boot aware) | None of its own; BootReceiver reads only **whether `trust-v1.bin` exists** and the Bluetooth grants | n/a | Starts SESSION mode with the stored keyring | START_NOT_STICKY; until Stop or process death | n/a | System (BOOT_COMPLETED), the user | Ongoing notification; Bluetooth permissions; pairing | Stop; uninstall | Low: decision lines in `SCLinkTest` | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (BootReceiverTest, `decide()` only); DEVICE_VERIFIED: service keeps the link off screen (#70; #163 S1/S2); BootReceiver started the session after the owner's first unlock (#173 B10). "Pairing stored" = "file exists" (RG5) | `GW/link/BootReceiver.kt`, `GW/link/LinkTestService.kt`, `GW/pairing/GatewayPairing.kt` (`hasStoredTrust`), `AA/src/development/AndroidManifest.xml` |
| G24 | BLE advertising, discovery-info characteristic, Hello, capability reports | Let the iPhone find the gateway and negotiate | App constants, platform facts | None | n/a | Advertising: the fixed service UUID only (no name, no TX power). Discovery info (unauthenticated): `{lt, lf, pv, role: gateway, auth: none}`. In session: Hello with app version, capability states and tokens | While the service runs | n/a | Any nearby scanner (advertising, discovery info); the session peer | Bluetooth permissions; starting the service | Stop the service | Low | IMPLEMENTED; DEVICE_VERIFIED discovery and negotiation (#143, #161, #173) | `GW/link/GattServerTransport.kt`, `GW/link/LinkTestController.kt` (`discoveryInfo`), `GW/link/LocalCapabilityReports.kt` |
| G25 | Platform facts and capability assessments | Honest capability state on screen and in Capabilities | SDK level, feature flags, adapter state, role and permission grants; no identifiers | Memory | n/a | Inside Capabilities (states, tokens) | Screen / one negotiation | n/a | Gateway user; the paired iPhone | Implicit (no prompts) | Process end | Low | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (AndroidCapabilityEvaluatorTest); observed on the device (#38) | `GW/PlatformFactsCollector.kt`, `GW/ui/DiagnosticsScreen.kt` |
| G26 | Contact-id salt `no_backup/telephony/contact-id-salt.bin` (32 random bytes) and the opaque contact ids and revisions made with it (D22, claude/d22-contacts) | An id per contact that survives Android's re-aggregation (`Contact.stable_id`) without sending `LOOKUP_KEY`, which carries account and source ids | Gateway SecureRandom at the first contacts read of a pairing | The salt: a file in no-backup storage, plaintext, written through a `.tmp` and a rename. The ids are not stored: each read computes the first 16 bytes of SHA-256(`"sc-contact-id-v2"`, 0x00, salt, UTF-8 pairing epoch id, 0x00, UTF-8 lookup key); the revision is 63 bits of SHA-256(`"sc-contact-rev-v1"`, 0x00, salt, epoch, 0x00, raw-contact ids and versions). The router keeps one read in memory for the pages of a fetch series (at most 60 s, same address-book version; dropped after the last page, at the session's end and at Unpair) | None: not key material (it protects and authenticates nothing); uid + FBE | The salt never leaves the gateway. The ids go in `contacts_page.stable_id` to the paired iPhone; not reversible without the salt; the raw lookup key is never sent. `Contact.id` (the aggregate row id) is the same across pairings; the gain is that `LOOKUP_KEY` never leaves the gateway | Until Unpair, or a gateway start with no paired companion | Excluded (`noBackupFilesDir`) | App uid; `adb run-as` on debuggable builds (with the salt and the lookup keys, ids can be matched to contacts) | READ_CONTACTS, pairing | `CommandHost.forgetPairing` deletes the file at Unpair and at a start with no paired companion; the epoch goes with the pairing too, so a later pairing gets stable ids that cannot be linked to this one's, also when a read racing Unpair wrote a salt again; uninstall / clear data | Low: never logged | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (ContactsReaderTest with fixed outputs of both formulas, UnpairCleanupTest, CommandRouterTest); not device-verified | `GW/telephony/contacts/Contacts.kt` (`ContactIdSalt`, `ContactIds`), `GW/telephony/TelephonyGraph.kt`, `GW/command/CommandHost.kt` (`forgetPairing`) |
| G27 | Account email, password and pasted emailed-link tokens (ADR-0013, development debug only) | Customer sign-up, sign-in, email confirmation, password reset, deletion (D24 item 9) | Typed or pasted by the person on the account screen; the signed-in account's email also comes back from `/me` | Memory only: Compose `remember` fields (never the saved instance state); the `/me` answer while the screen shows. The password is never stored; the Recents thumbnail of the account screen is disabled | n/a | HTTPS (system CAs, no redirects) to the build's configured account server, or to the development server of G31: sign-up, login, verify, resend, reset start/finish, deletion. Only the contract's requests and body fields can leave (`AccountRoutes`, checked in the transport) | Screen and process lifetime | n/a (not stored) | The person at the phone; the account server | Typing it; sign-up needs the current Terms and Privacy versions ticked (sent as consent versions) | Leaving the screen; process end | Low: never logged (enum-only `SC-ACCOUNT` lines), model `toString()` masks the address | IMPLEMENTED; AUTOMATED_TEST_VERIFIED on the host (`:account:test` against a fake server on 127.0.0.1, `LogPrivacyTest`; `AccountGlueTest`). Not run against a real server or on a phone | `AC/AccountApi.kt`, `AC/AccountClient.kt`, `AD/AccountScreens.kt`, `AD/AccountController.kt` |
| G28 | Account tokens: access token (15 min) and rotating refresh token (60 days, bound to G29) | Stay signed in; `/me`, sessions, sign-out, deletion | Login and refresh answers | Access token: memory only. Refresh token: `no_backup/account/session-v1.bin`, JSON v2 with the issuing server's origin, sealed with AES-256-GCM (format byte, 12-byte IV, AAD "SimCompanion account session v1"); a file that does not open is deleted and reads as signed out; a record for another server (development server switch, another build setting) reads as signed out and is deleted unused, its token never sent | Keystore alias `sc_account_wrap_v1` (not exportable, StrongBox when present, no user authentication, no unlocked-device requirement: ADR-0013 open item 3) | Bearer header and refresh body over HTTPS to the account server only | Until sign-out, a refresh refused with `refresh_invalid` (expired, revoked, replayed) or uninstall; any other failed refresh keeps it; replaced at every refresh | Excluded: `no_backup/`, data extraction rules exclude every domain, key not exportable | App uid; on debuggable builds `adb run-as` can copy the file but cannot open it | Signing in | Sign-out deletes file and key first, then tells the server; sign-out everywhere after the server confirmed; refused refresh; a token that cannot be sealed (the new session is ended on the server with its access token, the record deleted); uninstall | Low: never logged, `toString()` redacted | IMPLEMENTED; AUTOMATED_TEST_VERIFIED on the host (`AccountSessionTest`: rotation, single-flight refresh, reuse ends the session, 401 → one refresh → one retry, clearing, only `refresh_invalid` ends it (403, 404, 408, 401, 422, 429, closed port, timeout keep it), origin binding, seal failures; `AccountGlueTest`: sealed file, key loss → signed out, over `FakeAndroidKeyStore`). The phone's Keystore and StrongBox: not run | `AC/AccountSession.kt`, `AC/SessionStore.kt`, `AD/AccountStorage.kt`, `AD/AccountGraph.kt` |
| G29 | Installation id (random UUID v4) | The server binds the app session to it; refresh needs the same id | `UUID.randomUUID()` at first sign-in | `no_backup/account/installation-id`, plain text (not a secret) | n/a | Login and refresh bodies to the account server | Until uninstall or clear data (sign-out keeps it); a reinstall makes a new one | Excluded | App uid; the account server | Implicit with sign-in | Uninstall / clear data | Low: never logged. Lets the server link this install's sign-ins over time (by design); never derived from hardware, SIM or pairing | IMPLEMENTED; AUTOMATED_TEST_VERIFIED on the host (`EndpointAndStorageTest`, `AccountGlueTest`) | `AC/SessionStore.kt` (`FileInstallationId`) |
| G30 | What the account server learns from the app | Server operation, sessions list, consent records (ADR-0012) | Each request | Server side (WS-ADMIN, ADR-0012); nothing extra on the phone | Server operator | The IP address and time of each request; `User-Agent: SimCompanion-Gateway/<versionName> (Android)` (no phone model or OS build; `AccountClient.create` takes a version name only); the email, installation id, UI language (`fa`/`en`) and accepted Terms/Privacy versions; the server lists each session with its user agent and times. Not sent: SMS, calls, call log, contacts, numbers, SIM data, device ids, pairing keys or fingerprint, link data, `device_pairs` | Server retention per ADR-0012 | n/a | Account server operator and admins (ADR-0012 roles) | Sign-up consent versions | Account deletion (grace period) and session revocation, per ADR-0012 | n/a | IMPLEMENTED (client side); the server side belongs to WS-ADMIN; not run against a real server | `AC/UrlConnectionTransport.kt` (headers), `AC/AccountApi.kt` (bodies) |
| G31 | Development server setting (debug builds only) | Point the account client at a local or test server | Typed on the account screen's Development server page; off by default; changeable only while signed out, once the sign-in state is known | `shared_prefs/account_development.xml` (address and switch) | n/a | None itself; decides where G27–G29 go: a server on this phone (127.0.0.1, localhost; `adb reverse`) or the emulator host (10.0.2.2), HTTP or HTTPS, nothing else (`ServiceEndpoint.developmentServer`, network security config); every other server is the build setting | Until changed, uninstall or clear data | Excluded (data extraction rules) | App uid | The person at the phone; not a launch extra (MainActivity is exported) | Switch off; uninstall | Low: the banner shows it is in use; never logged | IMPLEMENTED; AUTOMATED_TEST_VERIFIED on the host (`AccountGlueTest`, `EndpointAndStorageTest`) | `AD/AccountGraph.kt` (`DevServerSetting`), `AA/src/developmentDebug/res/xml/network_security_config.xml` |

**Gateway storage inventory.**
- **Files:**
  - `no_backup/trust-v1.bin` (sealed, G1), plus a transient `.tmp`
  - `no_backup/telephony/journal.tj1` (G10), plus a transient `.tmp`
  - `no_backup/telephony/fingerprint.key` (G10, unwrapped)
  - `no_backup/telephony/contact-id-salt.bin` (G26, D22), plus a transient `.tmp`
- **Prefs:** `shared_prefs/commands.xml` (G5) and `shared_prefs/telephony.xml` (G8, plus G16 if it is ever written).
- **Elsewhere:** no databases, no cache files, no external storage. One Keystore alias (G2).
- **Account sign-in, development debug builds only (ADR-0013 branch):** `no_backup/account/session-v1.bin` (G28,
  sealed by a second Keystore alias, `sc_account_wrap_v1`), `no_backup/account/installation-id` (G29) and
  `shared_prefs/account_development.xml` (G31).
- **What is sealed:** only G1 is sealed by the Keystore. Everything else relies on the app uid and file-based
  encryption. On debuggable builds `adb run-as` can read every unsealed file (#113 K1 shows DEBUGGABLE).
- **Uninstall / clear data** removes everything. **In-app Unpair removes only the peer key from G1** (RG3, RG4). Since ca2859a Unpair also removes G5 and moves the G8 cursor (RG3, RG18), and since 4d8adbf so does a gateway start with no paired companion (REPAIR_REQUIRED included); the journal (G10), its fingerprint key and the gateway's key pair stay. With D22 contacts (claude/d22-contacts) both also delete the contact-id salt (G26) and the pairing's contacts version goes with G5.

## 2. iPhone companion

| id | data_class | purpose | origin | storage | key_owner | transit_path | retention | backup_eligibility | access_roles | consent | deletion_method | diagnostics_risk | status / evidence | code |
|----|-----------|---------|--------|---------|-----------|--------------|-----------|--------------------|--------------|---------|-----------------|------------------|-------------------|------|
| C1 | Pairing trust record: the iPhone's own static key pair and the pinned gateway public key | Authenticates LK1 (XKpsk3 at pairing, KK at reconnect, KK per L2CAP channel) to the one paired gateway | Key pair made on the iPhone when no readable record exists; the peer key comes from the scanned QR and is stored only at key confirmation | One Keychain generic-password item (`com.example.simcompanion.companion.trust` / `trust-v1`), TR1 record. `kSecAttrGeneric` holds the install id (C2). `AfterFirstUnlockThisDeviceOnly`, not synchronizable. Memory: public keys only; the private key is read per handshake and zeroed after it | iPhone Keychain, default access group | Never leaves the phone | Unpair drops the peer key and **keeps the own key pair** (PAIRING.md §8). REPAIR_REQUIRED deletes the item. The install check deletes an item not bound to this install. After an uninstall iOS may keep the item until a later install's check deletes it (RC15) | ThisDeviceOnly: not in iCloud Keychain, not moved to another phone. An encrypted backup restored to the same phone is caught by the install binding (C2 is not restored) | App process after first unlock | Scanning the gateway's QR | Unpair (confirmation dialog) runs FORGET_PEER. CLEAR_TRUST when unreadable. Install check. Delete + reinstall. No user action deletes the own key pair | Low: states and OSStatus only | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (TrustAndPairingFlowTests, InstallBindingTests); DEVICE_VERIFIED: RECONNECT from the stored trust after a restart (#143 P2), a left-behind item deleted by the app's install check (#121 J0), kept across app updates (#166, #173, #183). Not run: backup, same-phone restore, device transfer | `IA/Link/CompanionPairing.swift`, `IA/Link/SecureNoise.swift`, `IK/SimCompanionProtocol/TrustRecord.swift`, `packages/protocol/PAIRING.md` |
| C2 | Install id (16 random bytes) | Ties C1 to this install, so trust is never reused across a reinstall, a restore or another phone (DECISIONS D15) | SecRandomCopyBytes | `Application Support/sc-install-id-v1`: atomic write, `completeFileProtectionUntilFirstUserAuthentication`; `isExcludedFromBackup` set after the write, and the file is deleted if that fails | n/a (not secret) | None | Until the app container is removed; updates and offloading keep it | Excluded (set by the code, RC16) | App process | None needed | Delete the app | Low: decisions only, never the id | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (InstallBinding.decide); DEVICE_VERIFIED new id and unbound item deleted (#121 J0/J4); backup exclusion not verified | `IA/Link/CompanionPairing.swift`, `IK/SimCompanionProtocol/InstallBinding.swift` |
| C3 | UserDefaults (Bools only): D22 call switches `sc_d22_system_call_screen_v1` (switch 1, the system call screen for the ring), `sc_d22_phone_recents_v1` (switch 2, calls in the Phone app's Recents), `sc_d22_setup_answered_v1` (setup offered them); legacy `callsInPhoneRecents` and `sc_trust_install_marker_v1`. Switch 3's two Bools (`sc_d22_contacts_provider_v1`, `sc_d22_contacts_provider_disable_pending_v1`) are kept in the same `IntegrationSettings`, opt-in contacts build only: see C23 | The D22 switches (ADR-0010 Recommendation A): both **off** until the person turns them on, or answers when setup offers them once (skipped = off); switch 2 is in effect only while switch 1 is on, and turning switch 1 off stores switch 2 off. Since D22 the pre-RC1 value `callsInPhoneRecents` is removed once `PhoneCenter` runs with protected data available (never written before the first unlock; `SwitchFollower`) and never read, so it never counts as consent; the switches are read again until then (start, protected data available, each session change); the old marker is removed at every install check. The debug launch argument `sc_lab_media` (C5, media route for lab builds) is read, never stored | User toggle (development toggles in PhoneView; Settings and setup on the UI branch) | Standard UserDefaults | n/a | None | Until the app is deleted | Backed up (Bools only) | App process | User setting | Toggle; delete the app | None (`PHONE switches system_call_screen=… recents=…`) | IMPLEMENTED (debug); `IntegrationSettings` and `SwitchFollower` AUTOMATED_TEST_VERIFIED (IntegrationSettingsTests, mutations SD1–SD5, SR4, SR5); App glue untested; never device-run | `IK/SimCompanionPhone/IntegrationSettings.swift`, `IA/Calls/PhoneCenter.swift`, `IA/Link/CompanionPairing.swift` |
| C4 | Pairing QR payload (attempt id, gateway public key, 32-byte PSK) and camera frames | Bootstrap the first handshake | Gateway screen read by AVCaptureMetadataOutput (QR only); in debug runs the same text as `-sc_pairing_scan` | Memory; the PSK is zeroed on cancel, expiry, confirmation and after each handshake object is made. The scanned `String` cannot be zeroed. Frames never saved; the scanner stops after the first PB1 text | Gateway | Optical; the PSK is used inside Noise only | Pairing window (120 s) | n/a | App process | Camera prompt when the scanner opens | Automatic | Low: rejection reasons only | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (PairingBootstrapTests); camera scans by a person (#121, #143); QR-only runs with leak check 0 (#122) | `IA/Link/PairingScannerView.swift`, `IA/Link/CompanionPairing.swift`, `IK/SimCompanionProtocol/PairingBootstrap.swift` |
| C5 | Debug launch arguments: fixture Noise keys, PB1 text, debug switches | Unattended device runs | `devicectl … process launch -- -key value` from the Mac (keys made per run) | UserDefaults argument domain (volatile); fixture keyrings in memory | Mac run script | USB launch | Process lifetime | n/a | Mac operator | Owner-run procedure | Process end | Low: never key bytes | IMPLEMENTED (debug paths); used in device runs (#105). `NoiseFixture.read` and its call in `start()` are not inside `#if DEBUG` (RC10). Commands are never routed on fixture sessions | `IA/Link/SecureNoise.swift` (`NoiseFixture`), `IA/Link/LinkSessionModel.swift`, `scripts/mac/lk1-noise-run.sh` |
| C6 | Session secrets and the pairing check code | As G4 | As G4 | Memory; renewal after the maximum session age | Per session | BLE GATT, L2CAP CoC; restored CoreBluetooth connections are dropped and a fresh handshake runs | One session | n/a | App process | Pairing | Session end | Low: the 6-digit check code is logged `.public` and shown in the debug log (RG9) | IMPLEMENTED (debug); DEVICE_VERIFIED sessions (#105, #143), L2CAP BULK (#161) | `IK/SimCompanionProtocol/LinkDriver.swift` (`enterReady`), `IK/SimCompanionProtocol/NoiseLinkAuthenticator.swift`, `IA/Link/SharedCentral.swift` |
| C7 | **SMS notice mark** (WS-I §8.6): gateway SMS row ids and timestamps; no content | After a reconnect or relaunch, notify an SMS whose `sms_event` was lost once, without notifying history (MESSAGES.md §5.3) | Derived from `sms_page` / `sms_event` of the authenticated session | **One file `sc-sms-notice-mark-v1` in Application Support**, JSON:<br>• a version<br>• the highest gateway SMS row id the sync delivered<br>• the iPhone's clock when the pairing's first full sync began<br>• up to 256 gateway row ids notified from their event, each with its gateway timestamp<br>No number, text or name. Atomic write, file protection complete until first user authentication, `isExcludedFromBackup` set after every write (file deleted if that fails) | n/a | None | Deleted on the iPhone's Unpair, at a new pairing (committed at key confirmation), on the SMS sync's `CURSOR_INVALID`, when the mark becomes empty, and by delete + reinstall. Updates and offloading keep it. Not deleted when only the gateway unpairs (RC14) | Excluded (RC16) | App process after first unlock (also a background relaunch while locked) | Implied by pairing | `ConversationStore.clear()` → `forgetMark()` → `SmsNoticeMarkFile.clear()`; delete the app | Low: never logged; only `PHONE sms sync notices=N` | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED for content, save, clear, damaged file, relaunch (SmsNoticeMarkFileTests); no test asserts protection or backup exclusion; never device-run | `IK/SimCompanionPhone/SmsNoticeMark.swift`, `IK/SimCompanionPhone/ConversationStore.swift` (`forgetMark`, `clear`), `IA/Link/LinkSessionModel.swift` |
| C8 | The Android phone's SMS held on the iPhone; this iPhone's sends not yet listed; parsed rich text | Conversations, threads, delivery state, search, reply | `sms_page` / `sms_event`; text the user typed | **Memory only** (WS-I §2.7):<br>• `ConversationStore.messages` (≤ 5 000, oldest dropped)<br>• `outgoing` (≤ 100 since cc53a73, oldest dropped; removed when the gateway lists the message)<br>• `RichTextCache` (emptied above 3 000)<br>• **`CommandClient.recentMessages` (≤ 20)**<br>• compose drafts | n/a | Gateway → iPhone over the authenticated session; sends iPhone → gateway | Process lifetime. Store, cache and (since 9197b29) `recentMessages`: also cleared on Unpair and at a new pairing (RC3) | n/a | Device user with the app open | Pairing; one tap per send | Unpair (partly), process end | Low: never logged | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (ConversationStoreTests incl. unlistedSendsAreBoundedOldestFirst, RecoveredNoticeTests, CommandClientTests incl. forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone); an incoming SMS event received on the phones (#204 S2); storage not checked | `IK/SimCompanionPhone/ConversationStore.swift`, `IA/Calls/PhoneCenter.swift` (`clear`), `IA/Messages/RichText.swift`, `IK/SimCompanionCommands/CommandClient.swift` |
| C9 | Calls on the iPhone: call-log rows, missed calls, live call states, the number being dialled | Recents, missed-call notices, in-call screen, CallKit plan | `call_log_page`, `missed_call`, `call_state` / `call_snapshot`; keypad input | **Memory only:**<br>• `ConversationStore`: callLog ≤ 500, missedCalls ≤ 50, noticed refs ≤ 256<br>• `CommandClient`: calls (cleared at session end), **missedCalls ≤ 20**<br>• CallKitPlanner state<br>• `PhoneCenter.dialingNumber` | n/a | Gateway ↔ iPhone over the session | Process lifetime; the store and (since 9197b29) `CommandClient.missedCalls` are cleared on Unpair and at a new pairing (RC3) | n/a (see C16 for Recents) | Device user | Pairing | Unpair (partly); process end | Low: 4-byte ref prefixes, states | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (CallKitPlannerTests, ConversationStoreTests, CommandClientTests); call states, call-log rows and a missed call received on the phones (#204, #205); storage not checked | `IK/SimCompanionPhone/ConversationStore.swift`, `IK/SimCompanionCommands/CommandClient.swift`, `IK/SimCompanionPhone/CallKitPlanner.swift`, `IA/Calls/PhoneCenter.swift` |
| C10 | The Android phone's contacts held on the iPhone | Contacts page; names for notifications and CallKit | `contacts_page` (synced with SMS and the call log) | Memory only: `ConversationStore.contacts` (≤ 5 000) and its name index | n/a | Gateway → iPhone; **names then go to Notification Center (C14) and CallKit / Recents (C16)** | Process lifetime or Unpair | n/a in the app; OS copies in C14 / C16 | Device user | Pairing | Unpair; process end | Low: never logged | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (store tests); not device-run | `IK/SimCompanionPhone/ConversationStore.swift`, `IA/Calls/PhoneCenter.swift`, `IA/Calls/PhoneView.swift` |
| C11 | Command client model: operation intents (SMS destination and body, dialled number, DTMF digits, USSD code), USSD answers, device status (SIM labels, operator names) | Track each user-started operation; know what the gateway serves | User actions; `operation_update`, `ussd_response`, `device_status` | Memory only:<br>• `CommandClient.operations` / `order` (since 9197b29 ≤ 200; since 4ab3be5 the oldest final ones dropped first, then those past their final deadline; one in flight never)<br>• `MemoryOperationStore.saved` (the same ones; the app passes no persistent store)<br>• debug builds: every command envelope again in `bodies` (the same ones)<br>• `deviceStatus` | n/a | iPhone → gateway (`sms_send`, `call_dial`, `call_command`, `ussd_request`); answers back | Whole process. Since 9197b29 cleared at Unpair and at a new pairing (`forgetPairing`); since 4ab3be5 `deviceStatus` and the sync cursors too (RC3) | n/a | App process; the debug command screen shows kinds and states | One tap per action | Process end | Low: `CMD` lines carry id prefixes, kinds, phases, counts; host-tested free of numbers, texts, digits | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED (CommandClientTests incl. logLinesCarryNoNumberTextOrDigit, operationsAreBoundedAndOneInFlightIsNeverDropped, aLateDeliveryReportStillAppliesAfterManyLaterSends, forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone); device: `device_status` with sims=0 observed (#183); SMS, dial, call actions and DTMF sent from the development screen on the phones (#203–#205), its `CMD` lines with no number or text (#206) | `IK/SimCompanionCommands/CommandClient.swift`, `IK/SimCompanionProtocol/CatalogueValidator.swift` (`OperationIntent`), `IA/Link/LinkSessionModel.swift` |
| C12 | USSD conversation (codes, answers) | USSD sheet | Typed code; `ussd_response` | Memory: `PhoneCenter.ussdLines` (the newest 100 since cc53a73), plus the copy in C11 | n/a | Over the session | Process lifetime or Unpair; since 9197b29 the C11 copy too | n/a | Device user | One tap per code; the sheet warns that a code may buy or change something | Unpair; process end | Low: never logged | IMPLEMENTED (debug); client AUTOMATED_TEST_VERIFIED; not device-run; disabled on the gateway (G15) | `IA/Calls/PhoneCenter.swift`, `IA/Calls/UssdSheet.swift` |
| C13 | Link payloads in transit (both directions) | Remote use of the gateway's SIM | iPhone → gateway: Hello (app version, no device ids), Capabilities, pings, the commands of C11, `sync_request` (cursor, page size, window from the iPhone clock, fetch ids), `status_request`, L2CAP bind / release, MEDIA uplink. Gateway → iPhone: G6, G7, G11–G14 | Not stored in transit | Noise keys of the paired phones | GATT LF1 records sealed by Noise; L2CAP channels with their own KK. Catalogue commands and phone data only on the stored pairing's authenticated session, never on fixture or unauthenticated sessions. No server | n/a | n/a | The two paired apps | Pairing; taps | n/a | Low: bodies never logged | IMPLEMENTED (debug); authenticated LK1 DEVICE_VERIFIED (#105, #143, #173, #183), L2CAP BULK (#161); catalogue payloads AUTOMATED_TEST_VERIFIED, and carried on the phones in the foreground (#203–#205) | `IA/Link/LinkSessionModel.swift`, `packages/protocol/proto/simcompanion/v1/envelope.proto` |
| C14 | Local notifications for received SMS, missed calls and (D22) calls | Tell the user about a new SMS (event, or recovered by sync) or a missed call; since D22 also a call ringing without CallKit (switch 1 off, or CallKit refused the report: NF-1) and, after an answer on the iPhone while the app is not in front, that the call is connected on the Android phone (ADR-0010 "The honest limit") | `PhoneNotice` from `ConversationStore` (authenticated paired session only). Since 8bd5ebf, repaired at 2430dc5 (RG18, iPhone side): an `sms_event` that arrives in its session's opening (before the session's first sync answer, at most 15 s) dated before the session (more than 2 min before the iPhone first saw it, or before the pairing's floor), and every event in the pairing session's opening, is backlog: listed, not notified from the event; the sync then decides it as recovery, with the time floor and the cap of 3 per session (`maxRecoveredNotices`, then one summary per session). After the opening an event dated in the session is notified once, at once. An event whose arrival and date disagree (clock skew, a short link drop, the rest of a large backlog) is notified at once up to 3 per session (`maxDoubtfulEventNotices`), then backlog. Since 4ffb829 such an event beyond the 3 that is dated before the pairing's floor (which the recovery never passes) is counted at once in the session's summary (a count) instead of never being notified. Before 8bd5ebf every received, unread inbox row new to the store got its own notification (G7) | iOS Notification Center. Content:<br>• **title**: the Android contact's name, else the formatted number, else "Unknown sender" / withheld / unknown; "New messages" for the summary<br>• **body**: the SMS text without markers, first 160 characters (OTPs included); or "Other new messages: N"; or "Missed call"<br>• ids `sms-<gateway id>`, `sms-more-<id>`, `missed-<call_ref prefix>`<br>• calls (D22): title the caller as above; body "Incoming call on your Android phone" or the honest-limit text; ids `call-incoming-`, `call-answered-`, `call-connected-<call_ref prefix>`; user info the call_ref (a random id) for a tap; normal interruption level; removed when the call stops ringing (incoming) or ends, and call notices the running plan does not hold (an earlier process's) are removed at start and when the session's call snapshot arrives<br>Also shown as a banner in front | OS | Local only (no push) | Until the user clears them. Since c87f883 Unpair and a new pairing remove this app's delivered and pending notifications (RC2) | OS-managed | Anyone who sees the screen or lock screen, per the user's Show Previews setting | Authorization (alert, sound, badge) asked when the phone, messages or USSD screen opens, never at launch | The user clears them; Unpair; a new pairing | Low: `NOTIFY posted kind=… ok=…`, `NOTIFY removed all`, `NOTIFY stale call notices removed=N` | IMPLEMENTED (debug); notice decisions AUTOMATED_TEST_VERIFIED (ConversationStoreTests, RecoveredNoticeTests); `LocalNotifier` untested; posted on the phones for one received SMS and one missed call (#204 S2 and C5: `NOTIFY posted … ok=true`; the owner saw both); the D22 call notices never device-run | `IA/Messages/LocalNotifier.swift`, `IA/Calls/PhoneCenter.swift`, `IK/SimCompanionPhone/ConversationStore.swift` |
| C15 | Synthetic test-event notifications (debug) | Background / lock-screen runs | `synthetic_event` (seq, gateway ms) | Notification Center: "Test event N", "Debug link test (not a message or a call)" | OS | Over the session | Until cleared | OS-managed | Device user | Authorization via the debug button only | The user clears them | None | IMPLEMENTED (debug); observed on devices (#173, #183) | `IA/Link/SyntheticEventNotifier.swift` |
| C16 | CallKit call data, including the Phone app's Recents | System call UI for the ring, calls in the Phone app | Number (empty unless presentation ALLOWED), caller name (contact name or formatted number, plus the SIM label when there are several SIMs), times, end reason; Hold and DTMF offered only as the gateway's `supported_actions` allow | Since D22 (ADR-0010 A1): CallKit only while switch 1 (C3) is on, off by default; an incoming call is reported for the ring and its CallKit call ends at the answer (`answeredElsewhere`, by a report); a call keeps CallKit after the answer, and a dial from the app uses `CXStartCallAction`, only with a media route (Amendment 1; lab builds only). Calls started or answered on the Android phone are **never** reported (no mirroring). `includesCallsInRecents` follows switch 2, in effect only with switch 1; while on, iOS writes each call that rang here, with its caller name, into the system call history. `contactIdentifier` is no longer set | OS | App → CallKit (local). OS call history may sync to the user's other Apple devices through iCloud, and entries may show in Spotlight (OS behaviour, not verified) | Recents: until the user deletes them; the switch affects only future calls | Whether OS call history is in device backups: UNKNOWN | Device user; OS; the user's other devices if sync is on; Spotlight | No prompt; both switches off by default | Delete in the Phone app or turn the switch off. **Unpair and app deletion do not remove entries** (RC1) | Low: `CALLKIT` lines carry states, reasons and, for a refused report or transaction, the `NSError` domain and code; never a number, name or digit | IMPLEMENTED (debug); CallKitPlanner AUTOMATED_TEST_VERIFIED (mutations S44–S46, SD6–SD22, SF1–SF10); `CallController` untested; on the phones CallKit refused every incoming-call report and many requests (#204, #205; SC1-F7), before D22 and NF-1; the D22 and NF-1 code never device-run | `IA/Calls/CallController.swift`, `IA/Calls/PhoneCenter.swift` (`callerName`), `IK/SimCompanionPhone/CallKitPlanner.swift` |
| C17 | Call audio (microphone uplink, downlink playback) | Carry call audio between the phones (WS-A / WS-G) | Microphone through voice processing, 16 kHz mono Opus; MF1 downlink records | Memory only (converter, jitter and playout buffers; at most 5 queued records per direction, FRAMING.md 7.7); nothing written to a file | L2CAP MEDIA KK keys | L2CAP MEDIA channel next to the authenticated session; offers accepted only while a CallKit call is up | Real time | n/a | App process during a call | Microphone prompt at the first call audio | Engine stop at call end | Low: counts, states, route port types; `MEDIA1` errors use `String(describing:)` | IMPLEMENTED (debug); AUTOMATED_TEST_VERIFIED only (#148, #155: nothing DEVICE_VERIFIED; G2-MEDIA open); the development gateway has no audio port (G22) | `IA/Audio/MediaCallAudio.swift`, `IA/Audio/CallAudioEngine.swift`, `IA/Audio/CallAudioSession.swift` |
| C18 | App log lines (os_log) and the on-screen development log | Device-run evidence (LK1, DIAG1, LT1) and debugging (MEDIA1) | LK1 lines:<br>• link states, BLE phases with RSSI and CoreBluetooth error text, Noise mode<br>• install-check and pairing states, **the check code**, capability states<br>• L2CAP ids, `CMD`, `PHONE`, `NOTIFY`, `CALLKIT`, `MEDIA`, `SYNTH` lines (a refused CallKit report or transaction adds the `NSError` domain and code and the action's kind: NF-1; never a number, name or digit)<br>• 24 characters of an unhandled envelope body's description<br>DIAG1: OS version, Bluetooth states. LT1: link-test results and the gateway's discovery-info text | Logger subsystem `com.example.simcompanion.companion`. **Every interpolation is `privacy: .public`**, at Notice level, except the `MEDIA1` engine start and restart failures, which are logged at Error level. Kept by iOS for an OS-managed period and included in sysdiagnose. The last 120 lines are also shown on the debug session screen | n/a | USB log relay to the Mac during runs (T1) | OS-managed; Mac copies (T1) | n/a (system log) | Anyone with the unlocked phone and a trusted Mac; the run operator | Development builds; owner-run procedures | OS rotation | Medium by construction (all public), low by current content (RC9) | IMPLEMENTED. `CMD` content AUTOMATED_TEST_VERIFIED. LK1, DIAG1, LT1, `CMD status` and `PHONE session` lines seen in device captures (#77, #83, #183). `NOTIFY`, `CALLKIT` and `MEDIA` lines first produced on a phone on 2026-12-06 (#204, #205); the captured lines held no number or text (#206); the NF-1 error codes never produced on a phone | `IA/Link/LinkSessionModel.swift` (`note`, `envelope`), `IK/SimCompanionProtocol/LinkDriver.swift`, `IA/Audio/CallAudioEngine.swift`, `IA/DiagnosticsLog.swift`, `IA/Link/LinkTestModel.swift` |
| C19 | Platform facts and capability assessments (release and debug) | Diagnostics screen; Capabilities sent to the gateway | OS version, `CBManager.authorization` (class property, no prompt), simulator flag | Memory; DIAG1 lines at activation, appear and refresh | n/a | Capabilities in NV1 (debug builds) | Screen lifetime; OS log | n/a | Device user; gateway | Opening the app | n/a | Low: no identifiers | IMPLEMENTED; AUTOMATED_TEST_VERIFIED (IOSCapabilityEvaluatorTests); DEVICE_VERIFIED for the diagnostics build (#77, #83) | `IA/PlatformFactsProvider.swift`, `IA/DiagnosticsLog.swift`, `IA/DiagnosticsView.swift` |
| C20 | Pasteboard copies (SMS text, codes, links, numbers) and paste into the keypad | Copy / copy code / copy link; copy a number; paste to dial | User taps | `UIPasteboard.general`. Since 7b40dcd the copy buttons write with `localOnly` and a 120 s expiration (`LocalPasteboard`); text selected in the USSD sheet and copied with the system menu has neither | OS | Copy buttons: none (`localOnly`). The USSD sheet's system copy: Universal Clipboard may carry it to the user's other Apple devices (OS behaviour) | Copy buttons: 120 s at most; otherwise until replaced | n/a | Apps that paste (with the iOS paste prompt); the user's nearby devices | An explicit tap | Expires after 120 s (copy buttons); overwritten by a later copy (RC5) | None | IMPLEMENTED (debug); untested; not device-run | `IA/LocalPasteboard.swift`, `IA/Messages/MessagesView.swift`, `IA/Calls/PhoneView.swift`, `IA/Calls/UssdSheet.swift` |
| C21 | Screen content kept by iOS (app-switcher snapshot) | None (OS side effect) | Whatever the messages, phone or call screen shows when the app leaves the foreground | OS snapshot (OS-managed, not verified) | OS | None | Until the OS replaces it | OS-managed | App-switcher users; OS | None | None by the app (RC6) | n/a | No mitigation implemented: no privacy cover, no capture handling; the idle timer is off while a session runs | `IA/SimCompanionApp.swift`, `IA/Link/LinkSessionModel.swift` (`isIdleTimerDisabled`) |
| C22 | Bluetooth identifiers and CoreBluetooth restoration state | Find and reconnect to the gateway; background relaunch (ADR-0009) | Service-UUID scan, peripheral identifiers, RSSI | OS restoration state (restore id `com.example.simcompanion.companion.central`); in memory, an owner map by peripheral id | OS | BLE (the iPhone scans, does not advertise) | OS-managed / process | n/a | App process; OS | Bluetooth permission; the manager is created at launch only if already authorized | OS | Low: no identifiers or names logged | IMPLEMENTED (debug); device runs (#173, #183) | `IA/Link/SharedCentral.swift`, `IA/Link/BLECentralTransport.swift` |
| C23 | The Android phone's contacts as a list in the iPhone's Contacts app (switch 3, D22, claude/d22-contacts; opt-in build `project-contacts.yml` only, iOS 18+, a development toggle off by default) | Names and numbers of the Android phone in Contacts, Phone and Mail (ADR-0010 B1) | Complete re-reads of `contacts_page` (explicit fetches) over the stored pairing's session | (1) `sc-provided-contacts-v1.json` in the App Group container `group.com.example.simcompanion.companion` (placeholder until D01): names, organizations, numbers with kinds and labels, gateway ids, stable ids (hex), revisions, a random 8-byte list scope, a log of changed item ids (at most 32 generations and 10 000 ids), the time of the last complete read; ≤ 5 000 items. Written atomically with `completeUntilFirstUserAuthentication`; a failed write keeps the earlier file, a file written but not excluded from backups is removed. (2) The provided contacts in iOS's Contacts database, read-only, managed by iOS. (3) Standard UserDefaults, Bools only, in the same `IntegrationSettings` as switches 1 and 2 (C3): `sc_d22_contacts_provider_v1` (the person's choice, off by default) and `sc_d22_contacts_provider_disable_pending_v1` (an off whose `disable()` has not finished) | None: iOS data protection; the container is shared by the app and its extension only | Gateway → app (link) → file → extension → Contacts database, all on the iPhone; no server | Until the switch goes off, Unpair, a new pairing, or the person turns the provider off in Settings. An empty or refused read keeps the list (a real "all contacts deleted" on Android stays until one of those) | The file: excluded from backups (`isExcludedFromBackup` after each write, RC17). The provided contacts: excluded from iCloud by an Apple DTS statement (ADR-0010 B1, iOS 18 era, not reconfirmed); device backups UNKNOWN | The app and its extension; **every app the person gave Contacts access to, and Phone and Mail**, can read the provided contacts (said in the switch's text) | The person's switch plus iOS's enable prompt; pairing | Switch off, Unpair and a new pairing store the off, delete the file and call `ContactProviderManager.disable()`, which removes the provided contacts; a `disable()` that fails or does not finish is called again at the next launch or activation, and no re-read starts while the choice is off. Turned off in Settings: when the app next becomes active the stored choice goes off (file deleted, `disable()` called). Nothing is decided before the first unlock (UserDefaults reads nothing then). Deleting the app: UNKNOWN until device test T11 | Low: logs carry counts and states only, never a name or a number | IMPLEMENTED; BUILD_VERIFIED in the branch CI only (unsigned simulator builds of the default and the opt-in contacts project, Xcode 26.6; see `docs/workstreams/D22-contacts.md`); AUTOMATED_TEST_VERIFIED (ProvidedContactsTests: mapper, planner, paging, file, re-read, switch policy; the file's protection and backup flag are Apple-only and untested); not device-run (T9–T11 pending) | `IK/SimCompanionPhone/ProvidedContacts.swift`, `IK/SimCompanionPhone/ContactsReread.swift`, `IK/SimCompanionPhone/ContactsProviderPolicy.swift`, `IK/SimCompanionPhone/IntegrationSettings.swift`, `IA/Calls/ContactsProviderSwitch.swift`, `apps/ios/App/SimCompanionContacts/ContactsProviderExtension.swift`, `apps/ios/project-contacts.yml` |

**iPhone storage inventory (debug builds):**
- the Keychain item (C1);
- two files in Application Support, both excluded from backups: `sc-install-id-v1` (C2) and
  `sc-sms-notice-mark-v1` (C7);
- UserDefaults Bools (C3: the D22 call switches; the legacy `callsInPhoneRecents` is removed);
- in the opt-in contacts build only: `sc-provided-contacts-v1.json` in the App Group container (C23), excluded from
  backups, protected until the first unlock, deleted at switch-off and Unpair; and two more UserDefaults Bools for
  switch 3 in the same `IntegrationSettings` (`sc_d22_contacts_provider_v1`,
  `sc_d22_contacts_provider_disable_pending_v1`, C23), never written by the default build.

Everything else the app holds is memory only, as WS-I §2.7 proposed. Unlike that text, the code at 06ab9e8 left copies
in OS stores that outlive Unpair: Notification Center (C14), CallKit Recents (C16), the pasteboard (C20) and the app
snapshot (C21). Since the privacy fixes of round 1 (not checked on a device): Unpair and a new pairing remove the app's
notifications (RC2), Recents is used only when the person turns it on (RC1), and the copy buttons write local copies
that expire after 120 s (RC5). Recents entries made while D22 switches 1 and 2 are on, and the snapshot, still outlive
Unpair.

**Project configuration** (`apps/ios/project.yml`):
- `UIBackgroundModes` is exactly `[audio, bluetooth-central]`, enforced by `scripts/build-ios.sh`.
- Usage strings: Bluetooth, camera (scanner only) and microphone (first call audio). No contacts, photos, location or
  push.
- No `PrivacyInfo.xcprivacy` (RC12).
- `apps/ios/project-contacts.yml` (opt-in, D22) adds the Contact Provider extension (extension point
  `com.apple.contact.provider.extension`), and two entitlements files with the App Group only (C23). The provider
  needs no Contacts usage string: the app never reads the person's address book.

## 3. Tooling, CI and evidence

| id | data_class | purpose | origin | storage | key_owner | transit_path | retention | backup_eligibility | access_roles | consent | deletion_method | diagnostics_risk | status / evidence | code |
|----|-----------|---------|--------|---------|-----------|--------------|-----------|--------------------|--------------|---------|-----------------|------------------|-------------------|------|
| T1 | Raw log captures on the Mac | Device-run evidence | `capture-lt1.sh`: iPhone: `idevicesyslog` into awk. Only SimCompanion lines at Notice level that start with `LT1 `, `LK1 ` or `DIAG1 ` are written, so `CMD`, `PHONE`, `NOTIFY` and `CALLKIT` are kept but `MEDIA1` is not. Gateway: `SCLinkTest:I` only (never `SC.media` or `SC.lab`); SIM-CONTROL adds `SC-CMD`, `SC-TEL` and an action log. #159 also read the gateway's Bluetooth stack lines at a link drop by hand, with peer addresses replaced. `lab-001-run.sh media`/`g2media` (audio r2 U8): its own filter, `lab-001-report.py --capture`, which also replaces number-like tokens with `<n>` before anything is written: iPhone SimCompanion lines at Notice or Error level starting `LK1 MEDIA`, `LK1 CALLKIT`, `LK1 CMD`, `LK1 state` or `MEDIA1`; gateway `SC.media`, `SC.lab`, `SC-CMD`, `SC-TEL`, and `SCLinkTest` lines starting `LK1 media`, `LK1 state`, `LK1 READY` or `central connected/disconnected`; a run log of counts, yes/no answers and verdicts, never the spoken words | `~/simist-work/logs` on the Mac (outside the repo); lab-001 runs: `evidence/lab-001/<stamp>/` in the working tree by default (RT2) | Mac user | USB | **Indefinite: no script cleans up** (RT3) | Whatever backs up the Mac | Mac user / operator | Owner-run; SIM-CONTROL-1 needs the participant's written consent | Manual | Depends entirely on the apps' log discipline; no capture-time scrubber in `capture-lt1.sh` (the lab-001 media capture has one, and `lab-001-report.py` counts number-like tokens left in its three files). The report scans are partial (RT6) | IMPLEMENTED; used in every device run (#158–#184). The lab-001 media capture: IMPLEMENTED, self-tested and dry-run against stub tools only, never run on a phone | `scripts/mac/capture-lt1.sh`, `scripts/mac/sim-control-run.sh`, `scripts/mac/sim-control-report.py`, `scripts/mac/lab-001-run.sh`, `scripts/mac/lab-001-report.py` |
| T2 | Secrets and identifiers handled by run scripts | Drive pairing, Noise, SIM-control and LAB-001 runs | `adb screencap` of the QR, decoded by `qr-decode.swift`; `openssl rand` fixture keys; `SC_TEST_LINE`; `adb getprop` | Screenshots deleted after decoding. QR text and keys in shell variables, passed as `devicectl` launch arguments to the iPhone and as `adb shell am start --es` extras to the gateway: `lk1-noise-run.sh` passes the gateway's fixture static private key and the PSK (`sc_noise_static`, `sc_noise_psk`); `lk1-pair-run.sh` also its public key and the attempt id. `lab-helper-start.sh` puts the lab helper's one-shot token on the helper's command line and prints it with the port. `sim-control-run.sh` logged **an unsalted 8-hex SHA-256 prefix of the consenting number** (RT1) before cb7f9ec (on main until the merge of claude/sim-line-hash); from cb7f9ec a tag keyed by a secret kept on the Mac only (`~/simist-work/.sc-line-key`, mode 600). `SC_TEST_LINE` lives only in the shell's environment, typed at a hidden prompt (`read -rs`): an `export SC_TEST_LINE=…` command line would be saved in the zsh history. `lab-001-run.sh` writes the build fingerprint (number-like parts scrubbed; the adb serial no longer since audio r2 U8) to `evidence/lab-001/<stamp>/` inside the repo by default (RT2) | Mac operator | USB launch arguments and adb intent extras | Shell lifetime; Mac logs indefinitely; lab-001 logs in the working tree | Mac backups (also the line key `~/simist-work/.sc-line-key`) | Mac user; anyone who receives a committed lab-001 log | Owner; participant consent for SIM-CONTROL-1 | Manual | Leak checks count QR text in the capture and action logs (must be 0), but not in the Mac process list (RT4) | IMPLEMENTED; QR-only runs leak check 0 (#122); SIM-CONTROL-1 ran on 2026-12-06 with the older script (the unsalted prefix; the keyed tag not yet used in a run); LAB-001 H2–H5 not run | `scripts/mac/lk1-qronly-run.sh`, `scripts/mac/lk1-noise-run.sh` (`gw_start`), `scripts/mac/lk1-pair-run.sh`, `scripts/mac/lab-helper-start.sh`, `scripts/mac/sim-control-run.sh` (`line_hash`), `scripts/mac/lab-001-run.sh` |
| T3 | Committed evidence (`EV-*.json` and sanitized log excerpts) | Record device results (spec §30) | Packed Mac bundles, scanned on import for addresses, long hex runs, home paths, e-mail and UDIDs (#162, #184) | git, public repository | Project | tar.xz + base64 from the Mac to the container | **Permanent** (history is never rewritten) | Every clone | Public | Owner; synthetic or consenting data only | None: a leak is permanent | Excerpts hold LK1 / LT1 / DIAG1 / logcat lines; some hold raw pairing check codes (RG9) | DOCUMENTED rules (`evidence/README.md`); import scans recorded as commands in TEST_RESULTS rows, not as a committed script. The bundling script `pack-run.sh` is not in the repo (RT5) | `evidence/README.md` |
| T4 | CI artifacts and job logs | Test and lint reports; iOS build record | Host-test reports, Android test results and lint, iOS build info (commit and tool versions) | GitHub artifact storage; job logs | GitHub | Runner → GitHub | **Artifacts: `retention-days: 7`. Job logs follow the repository's log retention, not 7 days** (RT8) | n/a | Public repo: logs public; artifacts for signed-in users | n/a | Expiry | Low: synthetic fixtures only (policy, enforced by review); no secrets; `persist-credentials: false` | IMPLEMENTED; CI ran on 63e54b9 (#181) | `.github/workflows/ci.yml` |

## Not implemented / planned

These are truly absent at 06ab9e8. Each is a design constraint, not a description of code.

| item | state | constraint |
|------|-------|-----------|
| Diagnostics / support bundle (spec §23) | Not implemented: no export path exists in either app | Opt-in, previewable before export, redacted (app / OS / model, capability results, redacted event timeline, error codes, a description the user chooses); never sent automatically |
| Privacy canary test (spec §23) | Not implemented. Host tests check only specific log paths: G19, the `CMD` lines of C11, and G20's `SC.media` pump lines for audio payload bytes only. No test checks G20's `SCLinkTest` or `SC.lab` lines, or C18 beyond `CMD`, for personal data | Seed synthetic numbers, OTPs, names, texts and keys; exercise the normal, error, backup and export paths; search logs, captures and exports; a hit fails the release gate |
| Crash / error reporting SDK | None integrated in either app | Audit the defaults; no content-rich capture (spec §23) |
| Persistent operation store on the iPhone; retention horizon (spec §13) on the iPhone | Not implemented: `MemoryOperationStore` only, no horizon; since 9197b29 bounded with the client (`CommandClient.maxOperations`) and cleared at Unpair and a new pairing (RC3) | Local, opaque ids, bounded retention, cleared with the pairing |
| USSD consent screen | Not implemented; USSD is refused everywhere (G15) | Separate consent (spec §16) before the feature is advertised |
| History-depth or per-dataset sync consent on the gateway (spec §17) | Not implemented; the depth is set by the iPhone's requests (G7, G13, G14) | A gateway-side choice of what history and which datasets may leave the phone |
| Default-SMS-role writes (mark read, delete) | `SmsWriter` exists but the link never reaches it; `sms_modify` is always refused | Only with the SMS role, journaled |
| Writer for the gateway's own block list | None (G16 is dormant) | Do not store raw numbers in plaintext prefs (RG15) |
| "Delete local data" control on the iPhone (named in a `ConversationStore.clear()` comment) | No such UI; only Unpair clears the store | Must also clear C11, C14 and C16 entries where the platform allows |
| Release builds with link features | iPhone Release has none; no gateway store flavor (deferred) | This map must be re-done before any release build carries C1–C18 |
| Commercial accounts, entitlements, purchase tokens, backend | Phase F only (spec §07, §24); not started | No communication content on any server; no remote access to personal communications |
| Call recording, cloud forwarding, ad / data-sale SDKs | Excluded by policy (spec §03, §23); none present | Keep excluded |

## Open privacy risks

Each risk below was confirmed by reading the code at 06ab9e8. Gateway RG1–RG19 (RG9 and RG18 cover both apps), companion
RC1–RC17 (RC17 added with D22 contacts, after that audit), tooling RT1–RT8. "Suggested" is a proposal, not implemented.

### Gateway
- **RG1 — The journal's fingerprint key is not wrapped.** `no_backup/telephony/fingerprint.key` is 32 raw bytes
  next to `journal.tj1`.
  - A DTMF entry stores the call id, and its fingerprint is HMAC(key, "dtmf", callId, digit). With both files, the
    digit (it may be an IVR PIN) can be recovered in 12 tries.
  - Dialled numbers (HMAC("place", number, subId)) and USSD codes can be brute-forced over their small spaces.
  - SMS fingerprints include the body, which makes brute force impractical.
  - Anyone with both files can do this: `adb run-as` on debuggable builds, root, or a forensic image.
  - Suggested: keep the HMAC key in Android Keystore (a non-exportable HMAC key).
  - Code: `GW/telephony/TelephonyGraph.kt` (`fingerprints`), `GW/telephony/journal/OperationJournal.kt`
    (`IntentFingerprinter.fromFile`), `GW/telephony/calls/CallCommands.kt` (`fingerprint`).
- **RG2 — Journal retention is enforced only at process start.** `prune()` runs only when the telephony graph is
  built, so a process that the foreground service keeps alive for weeks holds settled entries past 7 days.
  - Code: `GW/telephony/TelephonyGraph.kt` (`journal`), `GW/telephony/journal/OperationJournal.kt` (`prune`).
- **RG3 — Unpair leaves pairing-linked data behind.** These stay until the next pairing or uninstall:
  - `commands.xml`: the epoch with the SHA-256 of the former iPhone's key (a stable pseudonym), per-epoch SIM refs and
    event sequences, which are never deleted.
  - The SMS observer cursor (G8). It is more than leftover state: the next pairing's first session gets every SMS
    received since the last authorized session as live events (RG18).
  - The journal (G10) and the fingerprint key.

  `revoke()` runs only when a later authenticated session finds no pairing. The old map's "deleted on unpair" is not
  true. Suggested: on Unpair, revoke the epoch and remove the `cmd_simrefs_*` and `cmd_event_seq_*` keys.
  - Code: `GW/command/CommandSupport.kt` (`AuthorizationEpochs.revoke`, `SimRefs`, `EventSequence`),
    `GW/command/CommandRouter.kt` (authorized-epoch check), `GW/pairing/GatewayPairing.kt` (`apply`: FORGET_PEER).
  - **Status: the `commands.xml` part and the SMS cursor are fixed at ca2859a, with two gaps closed at 4d8adbf and
    eaba17b; host-tested only, not checked on a device.** Unpair (FORGET_PEER, after the pin is dropped) calls
    `CommandHost.forgetPairing`: the epoch with the key hash and every `cmd_simrefs_*` and `cmd_event_seq_*` key are
    removed, and the SMS cursor moves (RG18). A new epoch also removes other epochs' keys (a write that raced an
    Unpair, older builds); a reconnect of the same pairing keeps its own. The gaps at ca2859a (verifier; reproduced on
    the host): a record found unreadable at start (REPAIR_REQUIRED, `CLEAR_TRUST`) never ran this step, and no session
    could reach the router's revoke without a pinned peer, so the former key's hash and its epoch data could stay for
    ever; and an Unpair landing between the router's authorization read and its epoch lookup (Unpair revokes on the
    main thread with its own `AuthorizationEpochs`) made the router write a new epoch with the former key's hash, and
    its event sequence, after the Unpair. Since 4d8adbf a gateway start that finds no paired companion (REPAIR_REQUIRED,
    none stored yet, or a record kept without a peer after Unpair, which also completes an Unpair whose cleanup was cut
    short) runs the same cleanup. Since eaba17b the router reads the pairing again after its epoch lookup (an Unpair
    seen there: nothing runs and the epoch goes) and revokes at every session change with no pairing, so the session
    close that follows every Unpair removes what a racing command wrote. Still left: the journal (G10) and its
    fingerprint key (RG1, RG2) and the gateway's key pair (RG4). Tests: CommandRouterTest
    (`unpairRemovesTheEpochWithItsSimRefsAndEventSequences`, `aNewEpochRemovesWhatEarlierEpochsLeftAndAReconnectKeepsItsOwn`,
    `anUnpairLandingBeforeTheEpochLookupRunsNothingAndLeavesNothing`,
    `anUnpairLandingAfterTheRecheckIsCleanedUpWhenTheSessionCloses`,
    `aSessionChangeWithNoPairingRemovesALeftoverEpochSoTheSameIphonesNextPairingGetsItsBoundary`), UnpairCleanupTest;
    mutation smoke PG9–PG12, PG23, PG24. The FORGET_PEER → `forgetPairing` call and the start cleanup in
    `GatewayPairing`'s init are checked by reading only (GatewayPairing needs the Keystore).
- **RG4 — Unpair keeps the gateway's identity key pair,** so the same gateway key is linkable across pairings (by
  design, PAIRING.md §8).
  - Code: `GW/pairing/GatewayPairing.kt` (`storePeer(null)`).
- **RG5 — "Pairing stored" means "trust file exists".** After Unpair the record is kept without a peer, and the
  first Pair tap writes a record even if pairing never finishes. So an unpaired gateway still starts the foreground
  service and BLE advertising after every boot. This contradicts the BootReceiver doc ("without a pairing nothing
  starts") and the ADR-0009 decision 9 wording.
  - Suggested: a non-secret "peer pinned" flag, or decode the record (the Keystore is available after first unlock).
  - Code: `GW/pairing/GatewayPairing.kt` (`hasStoredTrust`), `GW/link/BootReceiver.kt` (`onReceive`),
    `GW/link/LinkTestController.kt` (`_pairing`).
- **RG6 — The fixture-key extras and the `sc_link_test` auto-start are not gated on `BuildConfig.DEBUG`.**
  - They check only `LINK_TEST_ENABLED`, which is true in both flavors; the defaultConfig `false` is never used.
  - `MainActivity` is exported (it is the launcher).
  - So in a `developmentRelease` build any installed app can inject fixture keys, which takes the paired session's
    commands and media away (denial of service, no data exposure), or start the unauthenticated LT1 echo service.
  - Code: `AA/build.gradle.kts`, `GW/MainActivity.kt` (`onCreate`, `applyNoiseFixture`), `GW/link/NoiseFixture.kt`.
  - **Status: fixed at 3a21c55, host-tested only, not checked on a device (no release build was built or run).**
    `GW/LaunchExtras.kt` honours the fixture-key extras (`sc_noise_static`, `sc_noise_psk`, `sc_noise_public`,
    `sc_pairing_attempt`) and the `sc_link_test` auto-start only when `BuildConfig.DEBUG`; other builds remove the
    fixture extras unread. The paired session never used these extras. Every `scripts/mac` run that sends them
    expects debug builds, so none is affected. Tests: LaunchExtrasTest (debug as a parameter); mutation smoke
    PG14–PG17. The `BuildConfig.DEBUG` argument in `MainActivity` is checked by reading only. After the merge with
    main's echo start guard (c8770c7) the gates compose in this order: `MainActivity.applyLaunch` acts on a launch's
    extras once per launch and asks `LaunchExtras` first, so a release build removes the fixture extras unread and
    starts nothing from a launch; only a debug build's launch start reaches `LinkTestController.startRefusal`, which
    refuses the LT1 echo on a paired gateway without the `sc_link_unauthenticated` opt-in, as it refuses a tap (the
    screen greys that Start out while paired). The order is checked by reading only: the host tests run debug
    variants (LaunchExtrasTest takes `debug` as a parameter; the echo guard's tests run with `BuildConfig.DEBUG` true).
- **RG7 — No lock-screen redaction on the gateway's call and missed-call notifications.** They set no visibility and
  no public version, so numbers and contact names show on the lock screen unless the user's setting hides them.
  - Code: `GW/telephony/calls/CallNotifications.kt`.
- **RG8 — The foreground notification says "not authenticated"** even while it runs the authenticated paired
  session.
  - Code: `AA/src/main/res/values/strings.xml` (`link_test_notification_text`), `GW/link/LinkTestService.kt`.
  - **Status: fixed at 647384b and corrected at adad40c, host-tested only, not checked on a device.** The service
    names what runs (en and fa, no content): debug fixture keys as a debug test, and only unauthenticated runs as "not
    authenticated". At 647384b a session on the pairing's keys showed "SIM Companion link running / Authenticated,
    encrypted Bluetooth link for the paired iPhone." whenever a pairing object existed, also with no iPhone paired:
    after Unpair (REVOKED, the service keeps running), after a reboot of an unpaired gateway (the trust file stays,
    RG5), and from the first Pair tap (verifier, by reading). Since adad40c that text shows only in state PAIRED;
    otherwise "SIM Companion: no iPhone paired / No iPhone is paired; the Bluetooth link is waiting for a pairing."
    The service follows the controller's state and the pairing's state, so a restart for a pairing, a completed
    pairing and an Unpair update it. Tests: LinkNotificationTextTest (the mapping for every pairing state, both
    languages); mutation smoke PG18–PG20, PG25–PG28. The notification update itself, the service's flow wiring and
    `LinkTestController.authFor` were not run (checked by reading; the pairing needs the Keystore).
  - **Repair after the merge (verifier on cac1b9f): a refused start showed "not authenticated"; fixed at 0e2f85e,
    host-tested only.** `LinkTestService.start` started the foreground service before the controller's start gate
    (`startRefusal`) ran in `onStartCommand`, and `startForeground` has to come first there, so a start the gate refused
    (the LT1 echo on a paired gateway without a debug build's opt-in, from a debug launch with `sc_link_test` or a tap
    that reached it) showed "SIM Companion link test running / Development Bluetooth test, not authenticated." until
    `stopSelf`, for a test that never ran (reproduced on the host). `LinkTestController.refuseStart` now runs that gate
    without starting anything (logs the refusal, shows its reason) and `LinkTestService.start` asks it before
    `startForegroundService`. Left: a start the gate allows there and refuses in `onStartCommand` (the pairing or the
    opt-in changed in between) still shows the requested mode's notification until `stopSelf`. Tests:
    LinkTestControllerStartTest (a refused start starts no service; an allowed one does), MainActivityLinkExtrasTest
    (an echo launch on a paired gateway starts no service); mutation smoke PG33. The notification itself was not
    observed (Robolectric records the service start).
- **RG9 — The pairing confirmation code is still logged and shown on both platforms.**
  - Since ADR-0007 rev 2 no person compares it, so it has no use.
  - It appears raw in some evidence excerpts and TEST_RESULTS text, while EV-B02-G1-1 pseudonymizes it.
  - Code: `PR/LinkDriver.kt` and `IK/SimCompanionProtocol/LinkDriver.swift` (`enterReady`),
    `GW/link/LinkTestController.kt`.
- **RG10 — `sms_event` reports provider rows of every box with kind RECEIVED.** This includes drafts, outbox and
  sent rows (among them the gateway's own sends); the box field is carried.
  - Code: `GW/command/CommandRouter.kt` (`onNewSms`), `GW/telephony/sms/SmsProvider.kt` (`SmsObserver.poll`).
  - **Status: fixed at 04f3aa5, host-tested only, not checked on a device.** Only inbox rows are sent as `sms_event`
    RECEIVED; the others take no event number, reach the iPhone with the cursor sync, and the observer's cursor still
    moves past them. Test: CommandRouterTest `onlyInboxRowsAreReceivedEvents`; mutation smoke PG13.
- **RG11 — Messages sent and calls placed through the gateway get a lasting copy outside the app's control.**
  - SMS: for a non-default SMS app the platform writes them to the system sent box (Android documentation; not
    checked on a device). That copy is then reported back to the iPhone (RG10; since 04f3aa5 by the cursor sync only,
    not as a received event).
  - Calls: Telecom writes calls placed on the iPhone's command (`TelecomManager.placeCall`) to the system call log,
    like every carrier call (platform behaviour; not checked on a device). The dialled number stays there
    indefinitely, outside the app's deletion paths, and G13 syncs it back to the iPhone.
  - Code: `GW/telephony/sms/AndroidSms.kt`, `GW/telephony/sms/SmsSender.kt`, `GW/telephony/calls/AndroidCalls.kt`
    (`AndroidCallPlacer.placeCall`).
- **RG12 — Least-data gaps.**
  - The gateway sets no cap on history depth.
  - The whole call log and every contact with a number can be shared on request, with no account filter and no
    consent beyond the OS permissions.
  - `CACHED_NAME` is read from the call log for no use.
  - The SIM display name (free text) and the operator name go to the iPhone.
  - Code: `GW/telephony/calllog/CallLogReader.kt`, `GW/telephony/contacts/Contacts.kt`,
    `GW/telephony/device/DeviceStatus.kt`, `GW/command/CommandRouter.kt` (sync).
- **RG13 — Free-text logs.** `SCLinkTest`, `SC.media` and the lab bridge lines have no type-level allowlist.
  `L2capChannelListener` logs platform exception messages (`send refused: ${e.message}`), and `HelperBridge` logs
  the exception string. The `Log.i` calls stay in release builds.
  - Code: `GW/link/LinkTestController.kt` (`log`), `GW/link/L2capChannelListener.kt`,
    `AA/src/lab/java/.../lab/HelperBridge.kt`.
- **RG14 — Latent log leaks.** `LogField.id` accepts any string up to 64 characters, and data classes that hold
  numbers or bodies (`SmsMessage`, `CallSnapshot`, `MissedCall`) have the default `toString`. Only the tests keep
  them out of logs.
  - Code: `GW/telephony/common/TelephonyLog.kt`, `GW/telephony/sms/SmsProvider.kt`.
- **RG15 — The dormant block list would hold raw numbers in plaintext prefs** if a writer is ever added.
  - Code: `GW/telephony/calls/Blocking.kt`.
- **RG16 — The Keystore key has no unlocked-device requirement** (an accepted trade-off: the gateway serves while
  locked). Anything running as the app uid while the phone is locked, after the first unlock, can unseal G1.
  - Code: `GW/pairing/KeystoreStorage.kt`.
- **RG17 — LAB-001 open points.**
  - The remote party's voice is the most sensitive class, and its consent rests only on the lab procedure.
  - Addressed by audio r2 U2 (IMPLEMENTED, host-tested; that the bridge now connects on a phone is not verified): the
    lab manifest alone declares `INTERNET`, for the loopback socket to the helper, and `scripts/check-lab-isolation.sh`
    fails if a development APK declares it (with the lab debug APK as its positive control). The lab screen connects
    off the main thread. This widens the lab APK's network ability: it is debug-signed, lab only, the helper binds
    127.0.0.1 behind the peer-uid gate and the token challenge, and the G2-MEDIA procedure turns the gateway's public
    data paths off.
  - Addressed by audio r2 U2: the CI lab step also runs `gateway.media.*` (`FlavorCallAudioPortsLabTest`).
  - Since the WS-ACCOUNT merge (ADR-0013, PROPOSED), `scripts/check-lab-isolation.sh` compares an exact permission
    list per variant instead (P1): development debug also declares `INTERNET`, for the account client alone
    (RG20); development release declares none, and the lab debug APK keeps it, with no account client (A1).
  - Code: `AA/src/lab/AndroidManifest.xml`, `AA/src/lab/java/.../lab/HelperBridge.kt`, `.github/workflows/ci.yml`.
- **RG18 — SMS received while no session ran are pushed as live events and notified one by one, also to a new
  pairing (both apps).**
  - **Status, both sides together (ws-d/privacy-gw with ws-d/privacy-ios merged): partly fixed; host-tested only, each
    side on its own platform; the gateway and iPhone code were never run against each other, and nothing was checked
    on a device.** A new pairing: the gateway sends none of the SMS then on the Android phone as events (its boundary,
    gateway status below), and the iPhone counts every event of the pairing session's opening as backlog anyway
    (iPhone status below), so that history reaches the iPhone only by the pairing's sync, whose recovered notices are
    bounded (3 and one summary per session). SMS received while the gateway was unpaired are history at the same
    boundary. Within one pairing the gateway still pushes the rows that arrived while no session ran as events (up to
    200 at activation, the rest at its next provider change); the iPhone bounds their notices to at most 3 from the
    events and 3 and one summary from the sync, per session. Not fixed: the residuals of each side listed below.
    The repair round after the merge (verifier on cac1b9f: a2076da, 8a7e053, 89da8ca, 4ffb829) closed four gaps of this
    composition: history dated ahead after an untrusted boundary, the boundary's write order, the order of the
    activation's events against the first answer (the iPhone's opening rule rested on it and it did not hold), and live
    SMS beyond the doubtful cap dated before the floor (never notified); details in each side's status.
  - Gateway: the observer cursor (G8) is not per epoch and is reset neither on Unpair nor at a new pairing.
    Without a consumer `poll()` returns 0 and leaves it, so rows pile up while no authorized session runs (out of
    range, unpaired). `AndroidGatewayData.subscribe()` polls each time a session becomes active, and
    `CommandRouter.onNewSms` sends each row above the cursor as `sms_event` kind RECEIVED (up to 200 at activation,
    the rest at the next provider change).
  - iPhone: `ConversationStore` calls `noticeOnce()` for every received, unread inbox row that is new to the store.
    Event notices have no time floor and no count cap; the floor and `maxRecoveredNotices` apply only to sync
    recovery, and `clear()` at Unpair or a new pairing empties the store and forgets the mark.
  - **iPhone side: fixed at 8bd5ebf, repaired at 2430dc5 and 4ffb829, host-tested only, not checked on a device**
    (BacklogEventNoticeTests; mutation smoke PI1–PI5, PI13–PI21, PI25, PI26). The gateway dates an SMS by its own clock, never
    assumed in sync with the iPhone's, so the rule does not rest on the date alone. An `sms_event` RECEIVED for a new,
    unread inbox message is sorted by two signals of the iPhone's own:
    - where it arrives: in the session's *opening* (before the session's first answer to a sync or fetch request, at
      most 15 s after the store first saw the session), where the gateway pushes its backlog when the session becomes
      active, before it answers the iPhone's first request; or after the opening. **That premise did not hold at
      cac1b9f (verifier): the gateway posted those events to its link thread, so a request the link handled right
      after the Ready was answered first and the backlog arrived after the opening (up to 3 of it notified). Since
      89da8ca the gateway sends them at once, before anything else of the session (gateway status below);**
    - its gateway date against max(session start − 2 min, pairing time). The session start is this iPhone's clock when
      the store first sees that authenticated session; the pairing time is the mark's floor, or the session start
      when there is no mark or its floor is later.
    In the opening, an event dated before that bound is backlog, and in the pairing session every event of the opening
    is. After the opening, an event dated at or after the bound is live: notified once, at once. When the two signals
    disagree (a gateway clock more than 2 min off, an SMS received during a short link drop, the rest of a backlog of
    more than 200 rows that the gateway pushes at a later provider change) the event is notified at once, at most 3
    per session (`maxDoubtfulEventNotices`), and is backlog beyond that (since 4ffb829 one dated before the floor is
    counted in the session's summary instead: left, below). A backlog event is listed but not notified
    from the event. The next page of the gap fetch or the cursor sync that brings it treats it as a message whose event
    was lost: notified only above the mark, unread and at or after the floor, within the recovery's bound, once (the
    notified ids stay in the mark). Since 2430dc5 that bound is per session: at most 3 recovered messages get a notice
    each, and one summary counts the others (a later recovery of the same session posts it again, same identifier,
    with the new total). In the example above the new pairing's iPhone gets no notification for the 150 SMS from their
    events; after a long time out of range it gets at most 3 from the events, and 3 and one summary from the sync, per
    session. These iPhone commits do not change the gateway; its side is the gateway status below (since ca2859a a
    new pairing's history is no longer pushed; within one pairing the backlog still is).
  - iPhone side, left (from reading the code and the host tests; nothing checked on a device):
    - A live SMS whose event arrives in the pairing session's opening (about its first second, before the first sync
      answer) is listed and not notified.
    - With the gateway's clock behind by more than 2 min, a live SMS in a session that has already posted 3 doubtful
      notices waits for the recovery (the next sync page or the next session) when it is dated at or after the
      pairing's floor. Dated before the floor (near the pairing) the recovery never takes it: at cac1b9f it was never
      notified (verifier). **Since 4ffb829 it is counted at once in the session's one summary** (a count, no sender or
      text, the recovery's summary posted again under its identifier, so it can alert again for each such SMS; the same
      holds for the rest of a backlog dated before the floor that arrives after the opening).
    - The rest of a backlog of more than 200 rows that is dated within 2 min (plus any lead of the gateway's clock)
      before the session is notified one by one.
    - A gateway that becomes active more than 15 s after the iPhone's READY (authorization retries), or after the
      iPhone's first answer, pushes its backlog after the opening: up to 3 of it are notified (dated before the floor,
      the rest is counted in the summary). At cac1b9f this also happened when the link handled the iPhone's first
      request right after the Ready (fixed at 89da8ca on the gateway).
    - Pre-existing since round 3, not changed: with the gateway's clock ahead of the iPhone's, history rows received
      within that lead before the pairing are dated after the floor, and those that come on a later page of the first
      full sync are recovered (host probe: clock 10 min ahead, 120 rows, the newest 20 within the lead: one summary of
      17 and 3 notices, with or without their events; at 9e8880b the events alone gave 20). Bounded per session; with no
      gateway clock on the wire the iPhone cannot tell them from a message whose event was lost.
  - Example (from reading the code, not run on a device): the gateway is unpaired for a week and receives 150 SMS,
    OTPs included, then is paired to a different iPhone. At its first authorized session all 150 cross the link as
    live events and up to 150 notifications (sender and the first 160 characters) reach that iPhone's lock screen.
    The same happens, without re-pairing, after a long time out of range.
  - A new pairing could already fetch this history by sync (RG12). The extra exposure is the lock-screen content and
    the push of that history without any request from the iPhone.
  - Suggested: set the cursor to the provider maximum at Unpair or at an epoch change, or give event notices the
    same time floor and cap as sync recovery.
  - Code: `GW/telephony/sms/SmsProvider.kt` (`SmsObserver.start`, `poll`), `GW/command/CommandHost.kt`
    (`AndroidGatewayData.subscribe`), `GW/command/CommandRouter.kt` (`tryActivate`, `onNewSms`),
    `IK/SimCompanionPhone/ConversationStore.swift` (`smsEvent` case, `noticeOnce`, `clear`),
    `IA/Calls/PhoneCenter.swift` (notice posting).
  - **Status, gateway side: fixed at ca2859a, with three gaps closed at 046a9b0 and eaba17b; host-tested only, not
    checked on a device.** These gateway commits do not change the iPhone (its side is the iPhone status above).
    `SmsObserver.rebase()` moves the cursor to
    the provider's newest row at Unpair (`CommandHost.forgetPairing`), at a gateway start with no paired companion
    (since 4d8adbf) and when the router first authorizes a new epoch (`smsEventsFromNow`, before the subscription's
    poll), so SMS received while unpaired or before the new pairing never go out as events; the pairing's sync lists
    them. Within one pairing nothing changed: rows missed while out of range still come as events at the next session
    (bounding their notices is the iPhone side). A row a poll read for an earlier subscription is dropped. The gaps at
    ca2859a (verifier; reproduced on the host): (a) a soft-denied read (READ_SMS granted, its app op ignored: the
    platform answers an empty cursor and no exception; modelled from the framework code, not checked on a device) was
    taken for an empty provider, so the boundary stored cursor 0 and the whole history went out as events once reads
    came back; the text here then said an unreadable provider was "never read as empty", which did not hold for a soft
    denial; (b) after a boundary whose read failed, the first read that worked started at the newest row, past the
    live SMS that woke it, which then got no notice; (c) the boundary ran after the new epoch was stored, in another
    prefs file, so a process ending between the two writes skipped it after the restart. Since 046a9b0 the boundary
    also stores its wall time (the floor) in the same write as the cursor; a cursor above 0 (from a read that returned
    a row) is used as before, and while it is 0 or unknown only rows dated at or after the floor are reported (the
    first start's floor is its first poll), so neither a failed nor a soft-denied read replays history and an SMS that
    arrives after the boundary is reported once reads work (content-free `SMS_CURSOR` log line at a boundary). Since
    eaba17b the boundary runs before the new epoch is stored, so a restart repeats it. Residual: while the cursor is 0
    or unknown, a row dated before the floor (the wall clock stepped back after the boundary, or an SMS app that stores
    the network's timestamp for a late delivery) gets no event; the sync lists it. Tests: SmsProviderTest (boundary,
    missed rows within a pairing, unreadable, failing and soft-denied reads at a boundary and at a first start, a live
    SMS after an unreadable boundary), CommandRouterTest (boundary order, reconnect, restart, new pairing, late row, a
    process ending at the boundary, a leftover epoch after REPAIR_REQUIRED), UnpairCleanupTest (Unpair, and the
    production wiring `AndroidGatewayData.smsEventsFromNow`); mutation smoke PG1–PG8, PG21, PG22.
  - **Gateway, repair after the merge (verifier on cac1b9f; host-tested only, not checked on a device).**
    - a2076da: while the cursor was 0 or unknown, every row dated at or after the floor was reported and the cursor
      moved only with a reported row, so history received before the boundary but dated after it (a wall clock that
      ran fast and was set back, a network timestamp ahead) went out as events once reads worked, and a row dated
      further ahead later, when the clock passed its date (reproduced on the host). Now the first poll that reads a row
      decides every row up to the provider's newest id then: an event only for rows dated at or after the floor and at
      most 2 min (`FUTURE_DATE_TOLERANCE_MS`) after that poll's time; the cursor becomes that newest id (with 200 or
      more rows dated at or after the floor up to it, only the rows up to the 200th of them: residual (b)).
    - 8a7e053: the boundary and the new epoch were both written with `apply()`, to two prefs files. Android runs
      those writes in order but skips an applied write when a newer edit of the same file is pending
      (`SharedPreferencesImpl.writeToFile`, read in the Android 16 framework classes), and that newer write (a cursor
      move) can be queued behind the epoch's, so a process that ended then could keep the epoch without the boundary.
      `KeyValueStore.putLongs` (only the boundary uses it) now commits: on disk when the boundary returns.
    - 89da8ca: the activation poll's rows were posted to the link thread, behind the answer to a request the link
      handled right after the Ready (iPhone status above). The router's sink now sends rows reported on the link thread
      while it subscribes at once (`activating`); rows from the observer's other threads are posted as before.
    - Residuals: (a) after a boundary whose read failed or was soft-denied, history dated between the floor and the
      first readable poll plus 2 min still goes out as events (the longer reads stay unreadable, the wider); (b) at that
      first readable poll, with 200 or more rows dated at or after the floor up to the newest id, the rows after the
      200th are taken by id, so when that 200th row is still history dated ahead (at least 200 such rows), the history
      rows after it by id are reported whatever their date; (c) an SMS dated more than 2 min after that poll's time (the
      gateway's clock set back meanwhile, a network timestamp ahead) gets no event; the sync lists it; (d) a gateway
      that becomes active after the iPhone's first answer still pushes its backlog after the opening. Tests:
      SmsProviderTest (history dated ahead after a soft-denied boundary, decided once and not reported when the clock
      reaches its date, a history row inserted after one dated ahead, more SMS than one poll after an untrusted
      boundary, the boundary on disk when it returns), CommandRouterTest
      (`theActivationsRowsLeaveBeforeTheAnswerToARequestHandledAfterTheReady`); mutation smoke PG6 (retargeted),
      PG29–PG32, PG34. The write reordering itself was not reproduced (Robolectric's SharedPreferences); the gateway and
      iPhone code were not run against each other.
- **RG19 — No Recents snapshot protection on the gateway.** FLAG_SECURE is set only while the pairing QR is
  composed, and only InCallActivity is `excludeFromRecents`. The OS snapshot of MainActivity (the link-test tab with
  the confirmation code, RG9) or of DialerActivity (a typed number) can stay in Recents (platform behaviour, not
  checked on a device). This is the gateway counterpart of RC6.
  - Code: `GW/ui/PairingCard.kt` (FLAG_SECURE), `AA/src/main/AndroidManifest.xml`, `GW/telephony/ui/DialerActivity.kt`.
- **RG20 — The account client is the gateway's first IP egress (ADR-0013 branch, development debug builds).**
  - `INTERNET` is granted to the whole app process, not to the `:account` module: any code in a development debug
    build could open a socket at run time. The isolation is a build-time property, checked on the dex
    (`scripts/check-network-isolation.sh`): `:account` is the only module allowed to reference network APIs (N1, with a
    reviewed list of exact third-party classes, N3); the sign-in glue reaches no device API and no other first-party
    code (N7); nothing else references or names the client (N6). The development release build declares no
    `INTERNET` (N4, and `scripts/check-lab-isolation.sh` P1); the lab build declares it for its helper socket only and
    carries no client (NL, A1). What the dex checks cannot see is listed in ADR-0013 §1: native code (JNA, `.so`
    files), code loaded at run time, class names built at run time, data passed through files or other shared state.
  - A refresh whose answer is lost (the request reached the server, the reply did not) leaves the phone with a
    rotated-away token; the next refresh is a replay and the server revokes the session (sign in again). Contract
    gap reported to WS-ADMIN (`docs/workstreams/WS-ACCOUNT.md`): a short grace for the previous token, or an
    idempotency key on refresh, is a server question. The client streams every POST with a fixed length so the JDK
    never resends one; whether Android's `HttpURLConnection` resends a POST is UNKNOWN until a phone run.
  - No certificate pinning (the domain can change, D24); system CAs only, user CAs not trusted.
  - The refresh key has no unlocked-device requirement (like RG16; ADR-0013 open item 3).
  - Code: `AA/src/developmentDebug/AndroidManifest.xml`, `AC/UrlConnectionTransport.kt`, `AC/AccountSession.kt`,
    `AD/AccountStorage.kt`, `scripts/check-network-isolation.sh`.
- **Minor.**
  - The trust file is renamed without fsync, so a crash can lose the record (REPAIR_REQUIRED). This is an
    availability problem, not a privacy one (`GW/pairing/KeystoreStorage.kt`, `FileBlobStore`).
  - The fixed service UUID is advertised whenever the service runs, including while unpaired after a boot (RG5).
    Discovery info always says `auth: none`, a stale label (`GW/link/GattServerTransport.kt`,
    `GW/link/LinkTestController.kt`).

### Companion
- **RC1 — CallKit Recents is on by default.**
  - Numbers, Android contact names and SIM labels go into the iOS call history. That history is in device backups,
    may sync through iCloud (OS behaviour), and outlives Unpair and app deletion.
  - WS-I §2.7's text ("Recents is not used") was not applied as written.
  - **Fixed at 84838ab** (App code: read line by line, not compiled or run here; not checked on a device).
    `callsInPhoneRecents` reads false when nothing is stored, so `includesCallsInRecents` is false unless the person
    turns on "Show calls in the Phone app" (no new UI). Left: a value stored earlier (the switch moved on a test
    iPhone) is kept, and entries already in Recents stay.
  - Code: `IA/Calls/CallController.swift` (`callsInPhoneRecents`, `configuration`), `IA/Calls/PhoneCenter.swift`
    (`callerName`).
  - **Since D22** (branch `claude/d22-calls`; App code not compiled here): the switch is switch 2 under a new key, in
    effect only with switch 1; the old value is removed at launch and never read, so the "Left" above no longer holds.
    Whether the call history is in device backups is UNKNOWN (C16). `IK/SimCompanionPhone/IntegrationSettings.swift`.
- **RC2 — Delivered notifications survive Unpair.** They keep the sender (a contact name or a number) and up to 160
  characters of SMS text, OTPs included.
  - The app never removes delivered notifications and sets no hidden-preview placeholder.
  - The Unpair dialog says the Android phone's messages held on this iPhone are removed. That is not true for
    notifications, call history, the pasteboard, the in-memory command client or the OS snapshot.
  - Code: `IA/Messages/LocalNotifier.swift`, `IA/en.lproj/Localizable.strings` (`pairing.unpair.body`).
  - **Fixed at c87f883** (App code: read line by line, not compiled or run here; not checked on a device).
    `PhoneCenter.clear()` (Unpair, and a new pairing at its commit) first calls `LocalNotifier.removeAll()`: every
    pending and delivered notification of this app goes (SMS, the summary, missed calls; also debug synthetic test
    notices). `pairing.unpair.body` (en, fa) now names what goes and says that calls in the Phone app's Recents and
    copies on other devices are not removed. Left: no hidden-preview placeholder; the snapshot (RC6).
- **RC3 — The command client keeps everything with no limit, past Unpair.**
  - `CommandClient.operations`, `MemoryOperationStore.saved` and the debug `bodies` map have no cap.
  - Between them they hold SMS destinations and bodies, dialled numbers, DTMF digits, and USSD codes and answers.
  - `recentMessages` (20) and `missedCalls` (20) are also kept.
  - None of this is cleared by Unpair or a new pairing: `PhoneCenter.clear()` does not touch the command client, and
    no screen uses `recentMessages`.
  - Code: `IK/SimCompanionCommands/CommandClient.swift`, `IA/Calls/PhoneCenter.swift` (`clear`),
    `IA/Link/LinkSessionModel.swift` (`unpair`, pairing-code handler).
  - **Fixed at 9197b29, repaired at 4ab3be5, host-tested only, not checked on a device** (CommandClientTests
    `operationsAreBoundedAndOneInFlightIsNeverDropped`, `aLateDeliveryReportStillAppliesAfterManyLaterSends`,
    `forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone`; mutation smoke PI6–PI11, PI15, PI22–PI24). At most
    `CommandClient.maxOperations` (200) operations: before each new command the oldest final ones go, then, only while
    still above the cap, the oldest past their final deadline (a late answer such as a delivery report still applies
    while one is kept), from `operations`, `order`, the store (`OperationStore.forget`) and the debug bodies; one in
    flight is never dropped. `PhoneCenter.clear()` calls `forgetPairing()`: operations, the store's copies
    (`forgetAll`), debug bodies, `recentMessages` and `missedCalls` go, and since 4ab3be5 also the sync cursors, the
    sync requests in flight, the event sequence and the last `deviceStatus` (SIM labels, operator names). Before
    4ab3be5 the next pairing's first `sync_request` carried the earlier gateway's cursor (its epoch's prefix and its
    last SMS, call-log and contacts row ids), and the SIM labels stayed on screen after Unpair. The `PhoneCenter` call
    is App code, read only. Left: a late answer to an operation already dropped at the cap is ignored (after 200
    later commands, final ones dropped first).
- **RC4 — Other uncapped lists.** `PhoneCenter.ussdLines` and `ConversationStore.outgoing` have no cap.
  - Code: `IA/Calls/PhoneCenter.swift`, `IK/SimCompanionPhone/ConversationStore.swift`.
  - **Fixed at cc53a73.** `ConversationStore.outgoing` keeps the newest `maxOutgoing` (100), host-tested only, not
    checked on a device (`unlistedSendsAreBoundedOldestFirst`; mutation smoke PI12). `PhoneCenter.ussdLines` keeps the
    newest 100 and follows only USSD operations still waiting (App code: read line by line, not compiled or run here;
    not checked on a device).
- **RC5 — The pasteboard has no `localOnly` and no expiration.** SMS text, OTP codes and numbers copied in the app
  can reach the user's other devices through Universal Clipboard.
  - Code: `IA/Messages/MessagesView.swift`, `IA/Calls/PhoneView.swift`.
  - **Fixed at 7b40dcd** (App code: read line by line, not compiled or run here; not checked on a device). Every copy
    button (SMS text, code, link, number) goes through `LocalPasteboard`: `UIPasteboard` items with `localOnly` and an
    expiration 120 s later. Left: text selected in the USSD sheet (`textSelection`) and copied with the system menu
    has no such options.
- **RC6 — No snapshot protection.** Nothing covers the screen in the app switcher, and `isIdleTimerDisabled` is set
  for every running session.
  - Code: `IA/SimCompanionApp.swift`, `IA/Link/LinkSessionModel.swift` (`start`).
- **RC7 — The iPhone never learns that the gateway unpaired.**
  - No app sends a Revoke envelope, and the iPhone's `eraseTrust` only logs a stale line.
  - A gateway-side unpair therefore leaves the iPhone PAIRED, with its held data and C7, until the user unpairs
    there too. The gateway refuses the iPhone's handshakes meanwhile.
  - Code: `IA/Link/CentralLinkPort.swift` (`eraseTrust`), `GW/pairing/GatewayPairing.kt` (CLOSE_SESSION only).
- **RC8 — Unpair keeps the iPhone's own private key** by design (PAIRING.md §8). The old map's "deleted on unpair" was
  wrong (see also RC15).
  - Code: `IA/Link/CompanionPairing.swift`.
- **RC9 — All os_log lines are `.public`, and only `CommandClient`'s lines are host-tested.** Content-derived or
  verbatim pieces in the logs:
  - `LK1 envelope received: <24 characters of the body's description>`;
  - CoreBluetooth and AVAudioEngine error descriptions;
  - LT1 discovery-info text;
  - the check code (RG9).
  - Code: `IA/Link/LinkSessionModel.swift` (`note`, `envelope`), `IA/Audio/CallAudioEngine.swift`,
    `IA/Link/LinkTestModel.swift`.
- **RC10 — `NoiseFixture` is not compiled out of release.** It is only unreachable there, because `start()` is
  reached from debug code alone. A future release path would honour fixture keys passed on the command line.
  - Code: `IA/Link/SecureNoise.swift` (`NoiseFixture`), `IA/Link/LinkSessionModel.swift` (`start`).
- **RC11 — Stale or wrong in-app text.**
  - `linksession.notice` says the session carries "only protocol test messages (pings), no messages or calls".
  - `diagnostics.notice` says "Pairing, SMS, calls and call audio are not implemented yet", and debug builds show it
    too.
  - The Unpair dialog overclaims (RC2).
  - Code: `IA/en.lproj/Localizable.strings`.
  - **Fixed at 711c3e2** (strings, en and fa; not checked on a device). `diagnostics.notice` says what the screen
    reports, that it is no proof that a feature works, and that pairing, messages and calls are only in the LK1
    session tab of debug builds. `linksession.notice` says the paired session carries the Android phone's messages,
    calls, call log and contacts, and that with debug fixture keys or unauthenticated it carries only test messages.
    The Unpair dialog: fixed at c87f883 (RC2).
- **RC12 — App configuration.**
  - There is no `PrivacyInfo.xcprivacy`, although the app uses UserDefaults, an Apple required-reason API.
  - Release declares both background modes and the camera and microphone strings, but uses none of them.
  - Code: `apps/ios/project.yml`.
- **RC13 — Contact names leave the app** into Notification Center and CallKit. WS-I §2.5 still says contacts are not
  synced.
  - Code: `IA/Calls/PhoneCenter.swift`.
- **RC14 — C7 is not deleted when only the gateway unpairs** (RC7), nor at REPAIR_REQUIRED:
  it stays until a new pairing commits.
  - Code: `IK/SimCompanionPhone/ConversationStore.swift`, `IA/Link/LinkSessionModel.swift`.
- **RC15 — A Keychain item can outlive the app.** After an uninstall without a reinstall, iOS may keep the item,
  private key included, on the phone.
  - Code: `IA/Link/CompanionPairing.swift` (install check).
- **RC16 — The backup-exclusion flag is set after the atomic write** for C2 and C7, a small window in which the new
  file lacks it. No test asserts file protection or backup exclusion.
  - Code: `IK/SimCompanionPhone/SmsNoticeMark.swift` (`save`), `IA/Link/CompanionPairing.swift` (install id).
- **RC17 — Provided contacts (C23, D22; opt-in build only).** Accepted by design and said in the switch's text:
  every app with Contacts access, Phone and Mail can read the Android phone's names and numbers while the switch is
  on. Open:
  - whether deleting the app removes the provided contacts, and what turning the provider off in Settings does to
    them, is UNKNOWN until device test T11;
  - the file's backup flag is set after the atomic write (as in RC16), and no test can check the protection class
    or the flag on Linux;
  - an Unpair made only on the gateway leaves the list until the iPhone unpairs, a new pairing commits or the
    switch goes off (as RC14);
  - a real "all contacts deleted" on the Android phone is not mirrored (an empty read keeps the list).
  - Code: `IK/SimCompanionPhone/ProvidedContacts.swift` (`ProvidedContactsFile`, `ProvidedContactsPlanner`),
    `IA/Calls/ContactsProviderSwitch.swift`.
- **Minor:**
  - `.badge` is requested but never used (`IA/Messages/LocalNotifier.swift`).
  - `contactIdentifier` holds a display name rather than a contact identifier (`IA/Calls/CallController.swift`,
    `startOutgoing`).
  - `MEDIA1` lines are not kept by the Mac capture filter, so their content is never reviewed (`scripts/mac/capture-lt1.sh`).
    The lab-001 media capture keeps them (audio r2 U8, `scripts/mac/lab-001-report.py` `CAPTURE_KEEP`); not yet run on
    a device.

### Tooling, CI, evidence
- **RT1 — The consenting participant's number is hashed, not anonymized.** It is logged as an unsalted 8-hex SHA-256
  prefix, which can be reversed by enumerating numbers (spec §23: hashing numbers is not anonymization).
  - Code: `scripts/mac/sim-control-run.sh` (`line_hash`).
  - **Status: fixed at cb7f9ec (branch claude/sim-line-hash), host-checked only, not yet used in a run.** The tag is
    an HMAC-SHA256 of the number under a key kept on the Mac only (`~/simist-work/.sc-line-key`, made with mode 600;
    a key that others can read is refused; like the logs, it is in the Mac's own backups), cut to 8 hex digits.
    `scripts/check-sim-control-cases.sh` (CI, from 70fe09e) runs `line_hash` alone with a temporary HOME and a
    fictional number; mutation entries PZ4–PZ20. Review fixes at da7d684: the key is written in full to a new file
    and then linked to its name (no short key after a stopped run), a number needs 7 digits, and the check also
    allows `SC_TEST_LINE` only in the guard line and in `line_hash`. The four captures of 2026-12-06 hold the old
    unsalted prefix: their committed copies must withhold it, and `scripts/check-line-tag-withheld.sh` must pass
    before every evidence commit (`docs/lab/SIM-CONTROL-1.md` section 5).
- **RT2 — `lab-001-run.sh` writes device identifiers into the repo.** By default it writes the device serial and the
  build fingerprint to `evidence/lab-001/<stamp>/`, which is not in `.gitignore`. That breaks the "no serials" rule
  if committed.
  - Partly addressed by audio r2 U8 (IMPLEMENTED, host dry run only): neither `lab-001-run.sh` nor
    `lab-helper-start.sh` prints or writes the serial any more, and every line the run writes passes the number-like
    scrubber.
  - Still open: the directory is in the working tree and not ignored. It holds the build fingerprint (scrubbed), the
    model, OS builds and the commit, and the owner's short free-text answers (the isolation method, the locations,
    notes). Those are asked for without names or numbers, but only number-like tokens are removed.
  - Code: `scripts/mac/lab-001-run.sh` (`LOGDIR`, the `device …` log line).
- **RT3 — No retention limit or cleanup for raw Mac logs.**
  - Code: `scripts/mac/capture-lt1.sh`, `scripts/mac/sim-control-run.sh`.
- **RT4 — QR text and fixture keys show in process lists.** The leak check scans only logs.
  - To the iPhone they are passed as `devicectl` launch arguments.
  - To the gateway they are passed as `adb shell am start --es` extras: the fixture static private key and the PSK
    (`sc_noise_static`, `sc_noise_psk`), and in `lk1-pair-run.sh` also the public key and attempt id. They show in
    the Mac's process list (the adb client's arguments) and, while the command runs, in the gateway's shell-visible
    process list. The activity manager's start log line shows only "(has extras)", not the values (platform
    behaviour, not checked on a device).
  - `lab-helper-start.sh` passes the lab helper's one-shot token on the helper's command line and prints it.
  - Code: `scripts/mac/lk1-qronly-run.sh`, `scripts/mac/lk1-noise-run.sh` (`gw_start`, `ios_launch`),
    `scripts/mac/lk1-pair-run.sh`, `scripts/mac/lab-helper-start.sh`.
- **RT5 — The sanitizer cannot be reviewed.** `pack-run.sh`, which builds the sanitized bundles, is not in the
  repository.
  - Code: (absent) `scripts/mac/`.
- **RT6 — The report privacy scan is partial.**
  - `PHONE_LIKE` misses numbers written with spaces, dashes or brackets.
  - It never looks for message text, OTPs or names.
  - It reads iPhone lines only if they contain `LK1 CMD`, so `PHONE`, `NOTIFY` and `CALLKIT` lines are skipped.
  - Code: `scripts/mac/sim-control-report.py` (`PHONE_LIKE`, `privacy`).
- **RT7 — The evidence rule list is incomplete,** and history is permanent. `evidence/README.md` does not name device
  serials, Bluetooth addresses, UDIDs, device names, team ids or handshake check codes; the import scans check only
  some of them.
  - Code: `evidence/README.md`.
- **RT8 — CI retention and scanning.** "7 days" applies to artifacts only; job logs follow the repository's log
  retention. No CI step scans reports for phone-like strings.
  - Code: `.github/workflows/ci.yml`.
