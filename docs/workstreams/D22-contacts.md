# D22 contacts — switch 3: the Android phone's contacts in the iPhone's Contacts app (ADR-0010 B1)

- **Branch:** `claude/d22-contacts`, from `main` 8abc2c1 (ADR-0010 accepted by the owner, the recommended answer to
  each question); `main` 0a71c76 merged in (2653b60) for the review round, and `main` a061d91 (`claude/d22-calls`) in 1b8c4cb
  (section 7). **Design:** `docs/adr/ADR-0010-iphone-system-apps.md` section B and "Implementation outline" B.
  **Rules:** `docs/workstreams/README.md`, CLAUDE.md. The calls part of D22 is another session's
  (`claude/d22-calls`, now in `main`); `CallKitPlanner`, `CallController`, `Audio/**`, `SimCompanionMedia`,
  `Shell/**`, the link, pairing, secure session and transports are untouched by this branch's own changes (the merges
  bring `main`'s versions unchanged).
- **Status words:**
  - Protocol (`Contact.stable_id`, the revision's meaning, the companion behaviour in MESSAGES.md 5.3): **IMPLEMENTED,
    AUTOMATED_TEST_VERIFIED** (catalogue vectors in Python, Kotlin and Swift; differential test).
  - Gateway (contacts observer and `dataset_changed(CONTACTS)`, `Contact.revision`, the salted stable id, refused
    reads, Unpair): **IMPLEMENTED, AUTOMATED_TEST_VERIFIED** on the JVM (Robolectric). Never run on a phone.
  - iPhone pure logic (SimCompanionPhone: mapper, planner, paging, file, re-read): **IMPLEMENTED,
    AUTOMATED_TEST_VERIFIED** with SwiftPM on Linux.
  - iPhone app glue (`ContactsProviderSwitch`, PhoneCenter hooks, PhoneView toggle) and the Contact Provider extension:
    **IMPLEMENTED, BUILD_VERIFIED in the branch CI only**: unsigned simulator builds on GitHub's macos-26 runner with
    Xcode 26.6 (not the pinned 27.2), both the default build (`project.yml`) and the opt-in contacts build
    (`project-contacts.yml`: extension compiled and embedded, `SC_CONTACT_PROVIDER` path compiled), no Swift warnings
    in the new files; again after the review fixes (section 7). No signed build, no device build, no run. The switch's
    decisions (`ContactsProviderPolicy`) are host-tested; the glue around them is not.
  - **Nothing is DEVICE_VERIFIED.** ADR-0010 B1 asks for device tests T9–T11 before the switch is offered; the toggle
    here is a development toggle, off by default, in an opt-in build only.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Stable id on the wire | `Contact.stable_id = 7` (bytes) in `envelope.proto`; `contact_stable_id_bytes` = 16 in `constants.json`; MESSAGES.md §4 row, §5.3 "Contacts: identity, revision and changes", §8; both validators; vectors | Empty or exactly 16 bytes, unique among the non-empty ids of a page. Additive in catalogue minor 1 under the pre-release exception (MESSAGES.md §9, NEGOTIATION.md §2): an older gateway leaves it empty and the iPhone falls back to the row id. 236 catalogue cases (new: `acc-contacts_page-no-stable-ids`, `acc-contacts_page-distinct-stable-ids`, `inv-contacts_page-stable-id-short`, `-long`, `-duplicate`) |
| Opaque id | `GW/telephony/contacts/Contacts.kt` `ContactIds`, `ContactIdSalt` | First 16 bytes of SHA-256(`"sc-contact-id-v2"`, 0x00, salt, UTF-8 pairing epoch id, 0x00, UTF-8 `LOOKUP_KEY`) (v1 had no epoch; review n2). Two aggregates sharing a lookup key: the router sends the id with the lowest row id only (review M1). `Contact.id` (the aggregate row id) is the same across pairings; the gain is that `LOOKUP_KEY` never leaves the gateway. Salt: 32 SecureRandom bytes in `no_backup/telephony/contact-id-salt.bin`, written through a `.tmp` and a rename, kept in memory if it cannot be stored. Not key material, not reversible without the salt; the salt never leaves the gateway, the raw lookup key is never sent. Unpair (and a gateway start with no paired companion) deletes it: a later pairing gets unlinkable ids |
| Revision | `ContactIds.revision` → `WireMapping.contact` | 63 bits of SHA-256(`"sc-contact-rev-v1"`, 0x00, salt, epoch, 0x00, the contact's raw contacts' `_ID:VERSION;` by row id), never 0 when the contact has a raw contact (salted since review m4). Chosen over `CONTACT_LAST_UPDATED_TIMESTAMP`: no edit time leaves the gateway, a clock set back cannot repeat a value, and a join or split changes it. Opaque: compared, never ordered (MESSAGES.md) |
| Change observer | `ContactsReader.observe/stop`, `AndroidGatewayData`, `CommandRouter.contactsChanged` / `checkContactsVersion` | Debounced: checked once the provider is quiet for 3 s, at the latest 30 s after the first change of a burst. `dataset_changed(CONTACTS)` only when the whole-book version (`ContactsReader.version()`) differs from the one this pairing last saw (`cmd_contacts_seen_<epoch>`, removed with the epoch). Also checked at each session activation (edits made while no session ran); the pairing's first session only records the version. Unreadable book: nothing sent, nothing recorded. The version is recorded only once the event was handed to the link (review m1). The observer is kept only once registered; without READ_CONTACTS it is tried again at each device-status change and each contacts read (review n1; the call-log observer the same) |
| Refused read | `CommandRouter` contacts sync (`contactsFor`) | `ContactsReader.all(epoch)` returns null when the provider refuses; the router answers `PERMISSION_REVOKED`, never an empty page (the iPhone must not delete on it). One read is kept for the pages of a fetch series while the book's version is the same (at most 60 s; dropped after the last page, at the session's end and at Unpair; review m7) |
| Mapper | `IK/SimCompanionPhone/ProvidedContacts.swift` `ProvidedContactsMapper` | Item id `"<scope>.s.<hex stable id>"`, or `"<scope>.g.<gateway id>"` when the gateway sent none; scope = 8 random bytes (hex) made per list, so ids are scoped per pairing and per switch-on. One item per id (lowest gateway id wins), blank contacts dropped, at most 5 000 (`ConversationStore.maxContacts`) |
| Planner | `ProvidedContactsPlanner` | Only a complete re-read reaches it. An empty read keeps the stored list (`.keep(.emptyRead)`), also for a first read. Otherwise a new generation with a log entry (updated and deleted ids), or only the read time when nothing changed. Log bounded (32 generations, 10 000 ids); its base moves |
| Paging | `ProvidedContactsPaging` | Content pages and change batches for the extension. Markers `sc1|scope|base|target`; a marker of another list, older than the log, or of a list that changed during a content enumeration is expired; a change series keeps its target while newer generations are written; deletions first |
| File | `ProvidedContactsFile` (`sc-provided-contacts-v1.json`) | In the App Group container `group.com.example.simcompanion.companion` (placeholder until D01). Atomic write with `completeFileProtectionUntilFirstUserAuthentication` (iOS), `isExcludedFromBackup` after each write (Darwin). `read()` tells none, list and unreadable apart: the extension answers unreadable with `cannotEnumerate`, never as "no contacts". A failed write keeps the earlier file; only a file written but not excluded from backups is removed (review m5) |
| Re-read | `ContactsReread` | Explicit fetches `fetch_ids [1, 2^63-1]`, then `[last+1, …]`, 50 per page, until `has_more` is false or 5 000 contacts. Wanted on switch-on, `dataset_changed(CONTACTS)`, pull to refresh, and at session start when no list is stored, it is 7 days old or the clock went back. An error page, a malformed page (an empty page with more, a row below the start), a continuation that could not be sent, or a session end fails the read and keeps the list. Two-step API (`start` / `sent` / `observe` → action) so sending never happens inside a mutation of the re-read (sending can end the session, which calls back). Review m6: the first fetch waits for this session's `device_status` (`CommandClient.sessionNumber`); each request gets 15 s (`requestTimeoutMs`), then the read ends as interrupted and is wanted again. Review m1: a gap in `event_seq` wants a re-read |
| App glue | `IA/Calls/ContactsProviderSwitch.swift`; hooks in `PhoneCenter.swift` (+11/−2); toggle in `PhoneView.swift` | `ContactProviderManager` `enable()` / `disable()` / `isEnabled` / `signalEnumerator()` behind one seam, a new manager per call (not documented as Sendable). Switch off, Unpair and a new pairing: the off stored, re-read reset, file deleted, `disable()`. Since review M2 the switch follows the person's stored choice (`IntegrationSettings`, `sc_d22_contacts_provider_v1`, and `sc_d22_contacts_provider_disable_pending_v1` for an off whose `disable()` has not finished), decided by the host-tested `ContactsProviderPolicy` at launch, on becoming active and when protected data becomes available; `isEnabled` only tells that the person turned the provider off in Settings. Provider calls run one at a time; a failed `disable()` is logged and called again. The toggle shows only where the switch is available (review m2). `signalEnumerator()` after each changed list. Logs: counts and states only |
| Extension | `apps/ios/App/SimCompanionContacts/ContactsProviderExtension.swift` | `SimCompanionContactsExtension: ContactProviderExtension` (`@main`; not named `ContactProviderExtension`, which does not compile: Apple Developer Forums 760546); one `ContactItemEnumerator` for the root container reading the file at each call; `CNMutableContact` with the whole Android name as given name (organizations as `.organization`), numbers with `CNLabel*` labels (custom labels kept). No link, network or logs in the extension |
| Opt-in project | `apps/ios/project-contacts.yml` (includes `project.yml`); `apps/ios/Entitlements/*.entitlements`; `scripts/build-ios.sh` with `SC_CONTACT_PROVIDER=1` | Adds the `extensionkit-extension` target (iOS 18.0, embedded in `Extensions/`), `-DSC_CONTACT_PROVIDER`, `-weak_framework ContactProvider` (the app stays at iOS 17.0) and the two entitlements files (App Group only). `project.yml` itself is unchanged apart from a comment; the default build's only difference is the new `ContactsProviderSwitch.swift`, which compiles as "unavailable" |
| Strings | en/fa `Localizable.strings`: `calls.contacts.provider.toggle`, `.note`, `.denied`, `.failed` (`.unavailable` removed with review m2) | The note says who can see the list (apps with Contacts access, Phone, Mail) and that switch-off and Unpair remove it |
| Privacy | `docs/PRIVACY_DATA_MAP.md`: G26 (salt), C23 (the file and the provided contacts), G5 (`cmd_contacts_seen_<epoch>`), G14 (wire additions), scope facts, inventories, RC17 | |
| Mutation smoke | `scripts/mutation-smoke.sh` KC1–KC22 (gateway, protocol), SC1–SC23 (iPhone, protocol); `reader_suite` also runs `ContactsReaderTest` | |

## 2. Decisions, and deviations from ADR-0010

- **The extension is not in `project.yml`** (ADR outline: "An extension target in `project.yml`"). It is in
  `project-contacts.yml`, which includes `project.yml`, because the extension and the App Group need the owner's
  developer account (registered App Group, app ids, signing): the default build and today's signing stay unchanged.
- **Re-read, not `reconcile_request`.** ADR-0010 allows "reconciles ... or re-reads". A complete re-read is one
  explicit fetch series (100 requests of 50 for 5 000 contacts) and makes the "never delete on an empty or refused
  page" rule simple: only a complete read changes the list, and an empty complete read keeps it. Residual: a real
  "all contacts deleted" on Android is not mirrored until switch-off or Unpair (RC17).
- **The lookup key is never sent** (the ADR said "a lookup-key field"): an opaque salted id instead, per the task.
- **Revision from the raw contacts' versions**, not `CONTACT_LAST_UPDATED_TIMESTAMP` (both allowed by the ADR).
- **No minor bump** for `stable_id`: additive field in minor 1, as earlier minor-1 additions (`synthetic_event`,
  device status fields). Empty means a gateway built before it. The coordinator accepted this with the exception
  written down: MESSAGES.md §9 "Pre-release exception" (until the first public release, additive optional fields that
  a peer can ignore stay in minor 1; cases `synthetic_event` 8ea5db7 and `stable_id`), pointed to from NEGOTIATION.md
  §2.
- **`PhoneCenter` calls go through `ContactsProviderSwitch`**, which `PhoneCenter` owns, to keep its edit small.
- **No Contacts usage string**: the provider does not read the person's address book.
- **A development toggle in the contacts list** (PhoneView), off by default; the Settings shell (`Shell/**`) is not
  touched here. The ADR's "offer only after T9–T11 pass" stays open.
- **`disable()` also when the person turned the provider off in Settings**, so the contacts are removed whatever iOS
  does with them then (T11 will tell).
- **CI (the coordinator's file):** one step added to `.github/workflows/ci.yml`, after the default build and its
  record: `SC_CONTACT_PROVIDER=1 scripts/build-ios.sh simulator debug`. It is the only way to compile the extension
  without a Mac here (row 12 below). Drop it at the merge if it is not wanted.
- **Finding:** the task brief said "debounced like the call-log one", but the call-log observer at 8abc2c1 has no
  debounce (it reports each provider change). The contacts debounce here is its own. **Follow-up** (coordinator: not in
  this branch): give the call-log observer the same debounce.

## 3. Commands run (Linux container, 2026-12-06)

First round, before the review. All on this Linux container unless marked CI. Swift is
`/root/swift-6.4.3/usr/bin/swift`. Final runs at head 2ed794e (the docs commit after it changes no code). The runs of
the review round are in section 7.

| # | Command | Result | Status |
|---|---|---|---|
| 1 | `cd apps/ios && swift build` | `Build complete! (1.43 secs)` (incremental), exit 0 | pass |
| 2 | `cd apps/ios && swift test` | exit 0; `Test run with 269 tests in 25 suites passed`, `176 tests in 21 suites` (SimCompanionPhone, with the 5 new suites of `ProvidedContactsTests.swift`: Mapper 5, Planner 6, Paging 5, File 1, Reread 8), `23 tests in 5 suites`, `11 tests in 1 suite`, `26 tests in 1 suite`: 505 tests, 0 failures | AUTOMATED_TEST_VERIFIED |
| 3 | `cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew :app:testDevelopmentDebugUnitTest --rerun` | `BUILD SUCCESSFUL in 38s`; JUnit XML: 406 tests, 0 failures, 0 errors (CommandRouterTest 71, ContactsReaderTest 5, UnpairCleanupTest 3). The same command without `--rerun` first: `BUILD SUCCESSFUL in 52s`, test task up to date | AUTOMATED_TEST_VERIFIED |
| 4 | `cd apps/android && ./gradlew :protocol:test --rerun` (ANDROID_HOME unset, as `test-protocol.sh`) and `:core:test --rerun` | exit 0; JUnit XML: protocol 765 tests, core 86 tests, 0 failures | AUTOMATED_TEST_VERIFIED |
| 5 | `scripts/generate-vectors.sh --check` | exit 0; `catalogue-v1.json is up to date (235 cases)`, `catalogue SF1 mappers are up to date (24 bodies, 29 messages)`, framing 39, envelope 114, negotiation 25, pairing, stream framing, media up to date | pass |
| 6 | `scripts/generate-swift-proto.sh --check` | exit 0; `OK: Swift generated code is up to date` | pass |
| 7 | `scripts/test-protocol.sh` | exit 0 (87 s); vectors and Swift code up to date, Swift 505 tests passed, differential as below | pass |
| 8 | `scripts/differential-test.sh` | exit 0; `differential: 4089 checks, 0 failures; byte-identical encodings across producers (informational): 338/338`; self-tests `semantic: detected`, `missing: detected` | pass |
| 9 | `scripts/build-ios.sh simulator debug` and `SC_CONTACT_PROVIDER=1 scripts/build-ios.sh simulator debug` | exit 3, `BLOCKED: iOS builds require macOS with Xcode (host is Linux)` | BLOCKED here (see 12) |
| 10 | Mutation smoke, KC1–KC14 and SC1–SC15 only | `scripts/mutation-smoke.sh` has no subset option and was **not run**. Emulated by a scratch script that reads the same array, applies each entry with the same "exactly once" check and replacement in a scratch copy of the commit (Swift entries 281e12f, Kotlin entries 2ed794e; the same code, 2ed794e only adds the CI step), runs the suite and restores the file: baselines pass; **29/29 caught, 29/29 reverted**. Narrowed suites: app_suite = CommandRouterTest, reader_suite = ContactsReaderTest, privacy_suite = UnpairCleanupTest; kotlin_suite (`:protocol:test`) and swift_suite (full `swift test`) as in the script. All 29 targets also checked to occur exactly once, with five fields each and no duplicate id in the 554-entry array | emulated, not the script |
| 11 | XcodeGen 2.49.0 (built from source in the scratchpad; `USER=builder`) on a copy of the tree: `generate --spec project.yml` and `--spec project-contacts.yml` | both `Created project`. Contacts project: the `extensionkit-extension` target with an "Embed ExtensionKit Extensions" phase to `$(EXTENSIONS_FOLDER_PATH)`, extension deployment 18.0, app 17.0, `-DSC_CONTACT_PROVIDER`, `-weak_framework ContactProvider`, the entitlements. Default project compared with one generated from main 8abc2c1 (object ids and paths masked): the only difference is `ContactsProviderSwitch.swift` (file reference and build file) | pass |
| 12 | **CI** run 47706706328 (head d6e7404) and run 47707676447 (head 2ed794e) | all three jobs success both times. macOS job (Xcode 26.6, build 17F113): `Test run with 505 tests in 53 suites passed`; default build `spec: project.yml`, `** BUILD SUCCEEDED **`, `ContactsProviderSwitch.swift` compiled; run 2 also `spec: project-contacts.yml`, `ContactsProviderExtension.swift` compiled for `arm64-apple-ios18.0-simulator`, `** BUILD SUCCEEDED **`, `OK: SimCompanionContacts.appex embedded (com.apple.contact.provider.extension)`; the only warnings are `appintentsmetadataprocessor` "Metadata extraction skipped". Host job: vectors up to date (235 catalogue cases), `differential: 4089 checks, 0 failures`. Android job: unit tests, debug build and lint, `BUILD SUCCESSFUL` | BUILD_VERIFIED (CI simulator, unsigned) |
| 13 | `swiftc -typecheck -swift-version 6 -I .build/debug App/SimCompanion/Calls/ContactsProviderSwitch.swift` (Linux) | without a shim: one error, `FileManager` has no `containerURL` (Apple-only API); with a scratch shim declaring it: exit 0. Default-build path only (no `SC_CONTACT_PROVIDER`) | superseded by 12 |
| 14 | en/fa `Localizable.strings` key parity (scratch script) | `en=182 fa=182`, no key in one only; the five provider keys in both; no digit runs in their texts | pass |
| 15 | `git push -u origin claude/d22-contacts` | `* [new branch]`, then `d6e7404..2ed794e` | done |

## 4. Not checked here (needs the Mac or the phones)

- **The Mac build with the pinned Xcode 27.2.** CI compiled both builds with Xcode 26.6 only (row 12). Still to see:
  - that the app links ContactProvider weakly (`otool -l` on the app binary, or on `SimCompanion.debug.dylib` in a
    debug build, shows `LC_LOAD_WEAK_DYLIB` for ContactProvider; CI shows only the `-weak_framework` flag) and that
    the contacts build still launches on iOS 17;
  - a device build and a signed build of the contacts build.
- **Signing**: the App Group must be registered before the contacts build can run on a phone (owner action below).
- **Device tests T9–T11** (ADR-0010): enable prompt, presentation in Contacts and Phone search, about 5 000 synthetic
  contacts, `signalEnumerator` in the background, the extension's memory, switch off / Unpair / app deletion removing
  every provided contact, turning the provider off in Settings. And the gateway half on the Android phone: observer,
  debounce and the refused read with the permission revoked.
- **The file's protection class and backup flag**: Apple-only code paths, untested on Linux (RC16, RC17).
- **The switch glue after the review (M2, m6)**: `ContactsProviderPolicy` is host-tested, the glue around it is only
  compiled. Still to see on a phone: a launch before the first unlock (nothing decided until protected data becomes
  available, then the stored choice followed); the order of the enable prompt and `didBecomeActive`; the 15 s request
  timer over a real link; a `disable()` that fails, stays pending and is called again at the next activation.

## 5. Owner actions

1. Register the App Group `group.com.example.simcompanion.companion` (placeholder until D01) in the developer account
   and add it to the app id `com.example.simcompanion.companion.dev` and to a new app id
   `com.example.simcompanion.companion.dev.contacts` (the extension).
2. Generate the contacts build (`cd apps/ios && xcodegen generate --spec project-contacts.yml`) and select the team for
   both targets in Xcode (signing stays the owner's, spec §32). An unsigned compile check needs none of this:
   `SC_CONTACT_PROVIDER=1 scripts/build-ios.sh simulator debug`.

## 6. Questions of the first round, answered by the coordinator

- `Contact.stable_id` stays an additive minor-1 field, with the pre-release exception written in MESSAGES.md §9.
- No `reconcile_request` for contacts for now; RC17 (a real "all contacts deleted" is not mirrored) stays recorded.
- The call-log debounce is not in this branch: a follow-up.
- The CI step for the contacts build stays.

## 7. Review of 2bd64d9 and the fixes (round 2)

An independent review of 2bd64d9 found no blocker, 2 MAJOR, 8 MINOR and 4 NIT findings. Each is fixed on this branch,
in focused commits; nothing went to `main` and nothing ran on a phone. During the round `claude/d22-calls` was merged
into `main` (ba10686, a061d91); the coordinator asked that switch 3 be stored in the same `IntegrationSettings` /
`KeyValueStore` as switches 1 and 2, with their patterns (off by default, a non-Bool reads as off, read again once
protected data is available). That is done in the merge commit 1b8c4cb; both sides' behaviour is kept in
`PhoneCenter.swift` and in PRIVACY_DATA_MAP (C3 is main's row with a pointer to switch 3's Bools in C23; C14 is
main's row, which this branch never changed; the inventory lines of both sides kept).

### 7.1 Commits (first parent, oldest first)

| Commit | What |
|---|---|
| 2653b60 | Merge `origin/main` 0a71c76 (m8) |
| 61708b6 | gateway: contact ids and revisions keyed to the salt and the pairing epoch (m4, n2); observers kept only once registered, tried again (n1, also the call-log observer); fixed id and revision outputs (n3) |
| c08880f | gateway: one stable id per read, lowest row id keeps it (M1); one read per fetch series while the version is the same (m7) |
| a45c129 | gateway: the contacts version recorded only once its `dataset_changed` was handed to the link (m1); 3 s and 30 s pinned exactly (n3) |
| 644de50 | protocol: MESSAGES.md §9 pre-release exception and the NEGOTIATION.md §2 pointer (m3); §5.3/§8 formulas and wording (m4); accept vector `distinct-stable-ids` (M1) |
| 920037c | iPhone: a failed write keeps the earlier list file (m5); the toggle shows only where switch 3 is available (m2) |
| 4e8fe68 | iPhone: switch 3 follows the stored choice and a disable-pending flag, decided by the host-tested `ContactsProviderPolicy`, provider calls serialized, a failed `disable()` logged and retried (M2); the first fetch waits for this session's `device_status`, 15 s per request (m6); a gap in `event_seq` wants a re-read (m1) |
| e93c9e0 | `scripts/mutation-smoke.sh`: KC15–KC22, SC16–SC23 added; KC1–KC4, KC8, SC9 follow the new code (n3) |
| 5095271 | docs: PRIVACY_DATA_MAP (G14, G26, C23; n4, m4) and this record |
| 1b8c4cb | Merge `origin/main` a061d91 (`claude/d22-calls`): switch 3 moved into the shared `IntegrationSettings` (keys `sc_d22_contacts_provider_v1`, `sc_d22_contacts_provider_disable_pending_v1`); `ContactsProviderSettings.swift` renamed `ContactsProviderPolicy.swift` (the policy only); PhoneCenter keeps main's notification observers and `followSwitches()` next to the contacts hooks; C3 points to C23 (m8, M2) |
| (this commit) | docs: this section |

### 7.2 Findings and fixes

| Finding | Fix | Commit | Test | Mutation |
|---|---|---|---|---|
| **M1** a lookup key shared by two aggregates gives two contacts one `stable_id`; every validator rejects that page and the sync stalls | The router keeps the id for the lowest row id and sends later repeats with an empty `stable_id` (the iPhone falls back to the row id); compared in lower case | c08880f, 644de50 | `CommandRouterTest.aStableIdTwoAggregatesShareIsSentForTheLowestRowIdOnly`; accept vector `acc-contacts_page-distinct-stable-ids` (new); reject vector `inv-contacts_page-stable-id-duplicate` (first round) | KC18, KC19 |
| **M2** switch 3 followed `isEnabled` instead of the person's choice; disable not serialized; a failed disable lost | `IntegrationSettings.contactsProvider` (`sc_d22_contacts_provider_v1`, off by default, a non-Bool reads as off) and `contactsProviderDisablePending`; `ContactsProviderPolicy.reconcile` decides at launch, on becoming active and when protected data becomes available, and decides nothing before the first unlock or while a provider call runs; `isEnabled == false` only means the person turned the provider off in Settings; calls run one at a time in one task chain; a failed `disable()` is logged, stays pending and is called again | 4e8fe68, 1b8c4cb | `ContactsProviderPolicyTests` (6: off by default and non-Bool; an unfinished off not turned back on; a failed disable stays pending; a failing manager does not turn the choice off; disabled in Settings; nothing decided before the first unlock or during a call) | SC19–SC22 |
| **m1** version recorded before the send; no re-read on a lost event | Gateway: `sendDatasetChanged` returns whether the event went to the link; the version is recorded only then. iPhone: `event_seq` followed per session for `sms_event` and `dataset_changed`; a gap wants a re-read. Events have no acknowledgement: "sent" means handed to the link; a loss after that is what the iPhone's gap check covers | a45c129, 4e8fe68 | `aContactsChangeThatCouldNotBeSentIsSentAgainAtTheNextCheck`; `aGapInTheEventSequenceAsksForARead` | KC22 (KC8 updated), SC18 |
| **m2** the toggle showed where switch 3 cannot work | `PhoneView` shows it only when `contactsProvider.available`; the "unavailable" footer and `calls.contacts.provider.unavailable` (en, fa) removed | 920037c | app glue: compiled in CI only | — |
| **m3** the minor-1 addition had no written rule | MESSAGES.md §9 "Pre-release exception" (additive optional fields a peer can ignore stay in minor 1 until the first public release; cases `synthetic_event` 8ea5db7 and `Contact.stable_id`); NEGOTIATION.md §2 points to it | 644de50 | docs | — |
| **m4** revision unsalted; docs overclaimed unlinkability | Revision salted and keyed to the epoch (`"sc-contact-rev-v1"`); docs now say: `Contact.id` (the aggregate row id) is the same across pairings; the gain is that `LOOKUP_KEY` never leaves the gateway (MESSAGES.md §5.3/§8, PRIVACY_DATA_MAP G14/G26, section 1) | 61708b6, 644de50, 5095271 | `ProviderReadersTest` (salted revision; fixed outputs) | KC3 updated, KC15–KC17 |
| **m5** a failed atomic write deleted the good file | `ProvidedContactsFile.commit(write:exclude:remove:)`: a failed write keeps the earlier file; only a file written but not excluded from backups is removed | 920037c | `aFailedWriteKeepsTheEarlierFileAndOnlyAnUnexcludedOneGoes` | SC23 |
| **m6** a request without an answer stalled the re-read; a fetch could go before authorization | `requestTimeoutMs = 15_000` per request (`sent` / `tick` / `deadlineMs`), then the read ends as interrupted and is wanted again; `start` needs this session's `device_status` (`CommandClient.sessionNumber`) | 4e8fe68 | `theFirstFetchWaitsForThisSessionsAuthorization`; `aRequestWithoutAnAnswerTimesOutAndIsWantedAgain` | SC16, SC17 |
| **m7** each page of a fetch series read the whole book | One read kept per (epoch, version) for at most 60 s; dropped after the last page, at the session's end, on another epoch and when the version is unreadable | c08880f | `aFetchSeriesReadsTheAddressBookOncePerVersion` | KC20, KC21 |
| **m8** branch behind `main` | Merges 2653b60 (0a71c76) and 1b8c4cb (a061d91) | 2653b60, 1b8c4cb | all suites below | — |
| **n1** an observer registration refused without READ_CONTACTS was kept as registered | Kept only on success; `CommandHost.observeLater()` tries again from subscribe, each device-status change and each contacts read; the call-log reader the same | 61708b6 | `ProviderReadersTest.aRefusedRegistrationIsNotKeptAndIsTriedAgain` | — |
| **n2** a read racing Unpair could write the salt again and link two pairings | The pairing epoch is mixed into the id (`"sc-contact-id-v2"`) and the revision | 61708b6 | `ProviderReadersTest` epoch test; fixed outputs | KC17 |
| **n3** pins and mutation entries | `contactsDebounceBoundariesArePinned` (3 s and 30 s exactly); `idAndRevisionFormulasHaveFixedOutputs` (a fixed id and revision vector); mutation entries for M1, M2, m1, m5, m6 (and m7, n2) | a45c129, 61708b6, e93c9e0 | as named | KC15–KC22, SC16–SC23 |
| **n4** C23 drifted from the code | C23 rewritten: storage (UserDefaults Bools in `IntegrationSettings`, with C3), failed-write rule, retried disable, BUILD_VERIFIED status, file references | 5095271, 1b8c4cb | docs | — |

Answers from the coordinator this round: `stable_id` stays in minor 1 with the exception written down; the CI step
stays; no `reconcile_request` (RC17 stays recorded); the call-log debounce is a follow-up.

### 7.3 Commands and results

Linux container, 2026-12-06; Swift `/root/swift-6.4.3/usr/bin/swift`. Rows 1–9 at 1b8c4cb (the merged head),
`git status` clean; rows 1–9 were also run at e93c9e0 before the merge with the same exits (Swift 515 tests, app 412,
protocol 766, core 86, 236 catalogue cases, differential 4101 checks, 0 failures).

| # | Command | Result at 1b8c4cb | Status |
|---|---|---|---|
| 1 | `cd apps/ios && swift build` | exit 0 | pass |
| 2 | `cd apps/ios && swift test` | exit 0; `Test run with 269 tests in 25 suites passed`, `251 tests in 24 suites` (SimCompanionPhone, with `ContactsProviderPolicyTests` and the new re-read and file tests), `23 tests in 5 suites`, `11 tests in 1 suite`, `27 tests in 1 suite`: 581 tests, 0 failures | AUTOMATED_TEST_VERIFIED |
| 3 | `cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew :app:testDevelopmentDebugUnitTest --rerun` | `BUILD SUCCESSFUL in 2m 1s`; JUnit XML: 412 tests, 0 failures, 0 errors (CommandRouterTest 75, ContactsReaderTest 7, UnpairCleanupTest 3, CallLogReaderTest 4) | AUTOMATED_TEST_VERIFIED |
| 4 | `cd apps/android && ./gradlew :protocol:test --rerun` and `:core:test --rerun` (ANDROID_HOME unset) | both `BUILD SUCCESSFUL`; JUnit XML: protocol 766 tests, core 86 tests, 0 failures, 0 errors | AUTOMATED_TEST_VERIFIED |
| 5 | `scripts/generate-vectors.sh --check`; `scripts/generate-swift-proto.sh --check` | exit 0 both; `catalogue-v1.json is up to date (236 cases)`, `catalogue SF1 mappers are up to date (24 bodies, 29 messages)`, framing 39, envelope 114, negotiation 25, pairing up to date; `OK: Swift generated code is up to date` | pass |
| 6 | `scripts/test-protocol.sh` | exit 0 (222 s); vectors (236 catalogue cases) and Swift code up to date, Kotlin `:protocol`/`:core`, Swift 581 tests passed, differential as row 7 | pass |
| 7 | `scripts/differential-test.sh` | exit 0; `differential: 4101 checks, 0 failures; byte-identical encodings across producers (informational): 339/339`; self-tests `verdict`, `semantic`, `missing`: detected | pass |
| 8 | `scripts/build-ios.sh simulator debug`, and with `SC_CONTACT_PROVIDER=1` | exit 3 both, `BLOCKED: iOS builds require macOS with Xcode (host is Linux)` | BLOCKED here (row 11) |
| 9 | `swiftc -typecheck -swift-version 6 -I .build/debug -I <stubs>` of `App/SimCompanion/Calls/ContactsProviderSwitch.swift` with scratch stubs (a few UIKit and ContactProvider names, `containerURL`), without and with `-DSC_CONTACT_PROVIDER` | exit 0 both; shows only that the file type-checks against the stubs in Swift 6 mode, not against Apple's SDK | superseded by 11 |
| 10 | Mutation entries from a clean clone (`git clone` of the branch into the scratchpad). `scripts/mutation-smoke.sh` has no subset option and was **not run**; a scratch script reads the same array, applies each entry with the same "exactly once" check, runs the suite, restores and compares the file (suites narrowed as in section 3 row 10) | e93c9e0: baselines pass; KC1–KC22 **22/22** caught and reverted, SC1–SC23 **23/23** caught and reverted. 1b8c4cb (after the merge, which moved switch 3 into `IntegrationSettings`): KC1–KC22 22/22; SC1–SC23 **23/23**, and the switches-1-and-2 entries on the same file, SD1–SD5, SR4, SR5, **7/7**, caught and reverted (baseline pass). Array: 638 entries, five fields each, no duplicate id, every target text exactly once at 1b8c4cb | emulated, not the script |
| 11 | **CI** run 47715439886 (head e93c9e0) and run 47717397508 (head 1b8c4cb) | Run 47715439886: attempt 1 host job failed resolving dependencies (Maven Central HTTP 429, before any test); `gh run rerun --failed`, attempt 2 all jobs success. Run 47717397508: all three jobs success. macOS job 146296792727 (Xcode 26.6, build 17F113): `Test run with 581 tests in 56 suites passed`; `spec: project.yml` `** BUILD SUCCEEDED **` (`ContactsProviderSwitch.swift`, `ContactsProviderPolicy.swift` compiled); `spec: project-contacts.yml` `** BUILD SUCCEEDED **`, `ContactsProviderExtension.swift` compiled, `OK: SimCompanionContacts.appex embedded (com.apple.contact.provider.extension)`; warnings only in vendored `COpus` C files and the `appintentsmetadataprocessor` notice. Host job 146296791868: catalogue up to date (236 cases), `581 tests in 56 suites passed`, `differential: 4101 checks, 0 failures`, 339/339. Android job 146296792170: `BUILD SUCCESSFUL` (unit tests; debug build and lint) | BUILD_VERIFIED (CI simulator, unsigned) |
| 12 | en/fa `Localizable.strings` key parity at 1b8c4cb | `en=190 fa=190`, no key in one only | pass |
| 13 | `git push -u origin claude/d22-contacts` | `2bd64d9..e93c9e0`, then `e93c9e0..1b8c4cb`, then this commit | done |

The commit after 1b8c4cb changes only this file; CI ignores docs-only pushes, so the CI evidence is run 47717397508
at 1b8c4cb.

### 7.4 Still open after the round

- Device behaviour of the switch glue (section 4): the first-unlock path, the order of the enable prompt and
  `didBecomeActive`, the 15 s timer on a real link, a `disable()` that fails and is retried.
- **Follow-up** (coordinator): the call-log observer's debounce.
- RC17 stays (no `reconcile_request`).
