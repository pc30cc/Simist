# WS-C — catalogue commands over the authenticated link (gateway router, iPhone client, SIM device-test preparation)

- **Branch:** `claude/ws-c-commands` (from `main` d34da6f). **Rules:** `docs/workstreams/README.md`.
- **Session:** cloud container (Linux x86_64), 2026-12-04. No Mac, no phones, no SIM: nothing was installed or run on a
  device.
- **Status words:** router, client, protocol changes **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only**
  (JVM, Linux Swift 6.3.3). The iOS app changes (`App/`) are **IMPLEMENTED, NOT BUILT** (Xcode only). SIM-CONTROL-1
  is **DOCUMENTED, NOT RUN**. **Nothing is DEVICE_VERIFIED; G2-CONTROL is untouched.**

## 1. What was built

| Item | Where | Status |
|---|---|---|
| Gateway command router: catalogue envelopes → WS-T executors/readers, results and events back with `LinkDriver.send` | `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/` (`CommandRouter.kt`, `CommandSupport.kt`, `WireMapping.kt`, `CommandHost.kt`) | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (42 JVM tests) |
| Wiring, smallest change | `GatewayLinkSession.kt` (new optional `commands` parameter; `onStatus`, `onReady`, `onEnvelope`, `onPairingConfirmed`, `init` attach), `LinkTestController.kt` (passes the router only for the stored pairing's keyring) | IMPLEMENTED (compiled, assembled, linted; not run on a phone) |
| Protocol minor 1 advertised | `constants.json` `protocol.minor` 1, `ProtocolVersion` (Kotlin, Swift), negotiation vectors regenerated, `LinkDriverTest`/`LinkDriverTests` assert 1.1, NEGOTIATION.md §6, MESSAGES.md §2 | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| `ERROR_CODE_CONSENT_REQUIRED = 21` (USSD without consent) | `envelope.proto`, regenerated `envelope.pb.swift`, MESSAGES.md §7 | IMPLEMENTED |
| `CapabilityId` 24–27 (`CONTACTS_READ`, `CALL_LOG_READ`, `USSD`, `L2CAP_CHANNEL`) — WS-P Q2 | `envelope.proto`, `:core` `Capability.kt` + evaluator, `SimCompanionCore` `Capability.swift` + evaluator, `CapabilityReports.swift` names | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (`AndroidCapabilityEvaluatorTest` one-to-one check still meaningful and green; iOS: the three telephony ids are gateway-owned, `L2CAP_CHANNEL` needs Bluetooth) |
| iPhone client `SimCompanionCommands` (Linux-testable SwiftPM target) | `apps/ios/Sources/SimCompanionCommands/` (`CommandClient.swift`, `CommandIssue.swift`), `Package.swift`, `project.yml` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (20 Swift tests) |
| iPhone development command screen | `apps/ios/App/SimCompanion/Link/CommandDevView.swift`, `LinkSessionModel.swift` (feeds the client), `LinkSessionView.swift` (link), en/fa strings | IMPLEMENTED, NOT BUILT (Xcode); clearly marked "development", final UI waits for D17 |
| Device test preparation | `scripts/mac/sim-control-run.sh`, `scripts/mac/sim-control-report.py`, `docs/lab/SIM-CONTROL-1.md` | DOCUMENTED, NOT RUN (report checked against synthetic logs only) |
| Mutation entries R1–R6 (router freshness, authorization, epochs) and C1–C2 (client no-resend) | `scripts/mutation-smoke.sh` | see §3 |

Not built: L2CAP bind/release handling (coordinator), `sms_modify` execution (refused, §2.6), contact/call-log change
events other than a call-log `dataset_changed`, a USSD consent UI (WS-T Q5), history-sync consent (WS-T Q10).

## 2. Design decisions

### 2.1 Router position and authorization
- The router (`SessionCommands`) is given to `GatewayLinkSession` only when the session authenticates with the
  **stored pairing's keyring** (never debug fixture keys, never `DevelopmentNoAuthentication`). Inside, nothing runs
  unless the session is authenticated **and** agreed minor ≥ 1 **and** `CommandHost.authorization` says
  `Authorized` (pairing state PAIRED with a pinned companion key). This is re-checked for **every** command, so a
  pairing removed during a session stops commands at once. A refused body is consumed (logged as `UNAUTHORIZED_BODY`
  with the body name only) and never reaches an executor; nothing is sent back to an unauthorized peer.
- Bodies handled: `status_request`, `sms_send`, `sms_modify`, `call_dial`, `call_command`, `ussd_request`,
  `sync_request`, `reconcile_request`. Everything else (L2CAP, Ping …) is left to the existing path.

### 2.2 Freshness (WS-T Q3)
- Session clock: both sides start it at the handshake's end (`LinkDriver.beginNegotiation`); the router records its
  start at `NEGOTIATING`. A command is fresh while `now ≤ sent_session_ms + ttl + 2 s`, with `ttl = ttl_ms` clamped to
  the **30 s horizon** (0 = horizon); a command stamped more than 2 s in the future is also stale (the clocks
  disagree). `CommandPolicy` requires horizon < journal retention (7 days) and a test asserts it.
- A stale command reaches the executor with `fresh = false`; WS-T journals it as `REFUSED STALE_COMMAND` →
  wire `REFUSED COMMAND_EXPIRED`, so a later copy of the same id answers the same and never runs.
- The iPhone client sets `ttl_ms = 10 000` on every command (PROPOSED).

### 2.3 Authorization epochs (WS-T Q4) — decided conservatively
- The journal's peer identity is `e:<epoch>`, a random 16-byte id stored in SharedPreferences `commands` together with
  the SHA-256 of the pinned companion key (never the key itself).
- **Every committed pairing starts a new epoch**: `onPairingConfirmed` (a PAIRING session reached key confirmation)
  marks it, and the next authorized check mints a new epoch — also when the same iPhone pairs again.
- When the router finds **no pairing** it revokes the epoch; a session whose pinned key differs from the epoch's also
  gets a new one.
- An operation id the journal holds under **another epoch** is refused with `ErrorReport PEER_UNPAIRED` before any
  executor sees it: it neither runs nor returns the old outcome in a new pairing (test
  `anOldPairingsOperationNeverRunsOrReplaysInANewPairing`, `aRepairingWithoutAnObservedUnpairStillStartsANewEpoch`;
  mutations R4–R6). Old epochs' entries are content-free and age out with the journal's retention.
- SIM references and the event sequence are kept per epoch, so they are local to one pairing.
- Spec §18 "delete the whole journal": with the epoch in the key, an emptied journal cannot make an old id run in the
  current epoch either, because ids are only accepted fresh in the current session (§2.2) and the client never
  resends. A journal delete path still does not exist (WS-T); see open question 3.

### 2.4 Operation updates
- The first update of a command is correlated (`correlation_id` = the command's message id); later ones are pushed
  when the journal changes: SMS through `SmsSendExecutor.addResultListener`, calls through the `CallRegistry`
  observer, deadlines through a 1 s poll while operations are followed (at most 30 min, 256 operations).
- **Revision without storage:** `rank(state) × 64 + SMS segment callbacks`, where `rank` is the longest path from
  ACCEPTED in WS-T's acyclic state table; every allowed transition increases it, so revisions only grow, also across
  a gateway restart. A duplicate answer carries the same revision with `duplicate = true`.
- `OPERATION_CONFLICT` (same id, other intent or other kind), `PEER_UNPAIRED` and `STORE_UNAVAILABLE` are sent as an
  `ErrorReport` with the operation id, never as an `operation_update`, so the recorded state is not overwritten.
- Mapping notes: SUBMITTING (persisted just before the platform call) is sent as ACCEPTED; FAILED
  INTERRUPTED_BEFORE_SUBMIT uses `STORE_UNAVAILABLE` (no better code exists); `EMERGENCY_CHECK_UNAVAILABLE` is sent
  as `EMERGENCY_NUMBER_REFUSED` (fail closed, recovery USE_ANDROID_PHONE).

### 2.5 Calls, SIMs, numbers
- `call_ref` and `sim_ref` are 12 random bytes: call refs in memory per call id (bounded), SIM refs persisted per
  epoch and subscription id. An unknown `call_ref` becomes a call id no call has, so WS-T refuses it
  (`UNKNOWN_CALL` → `TARGET_NOT_FOUND`), never "the only call"; an unknown `sim_ref` becomes a subscription id no SIM
  has (`SIM_UNAVAILABLE`), never the default SIM.
- **DTMF: one digit per command** (WS-T plays one bounded tone); a longer `dtmf_digits` is refused
  (`INVALID_TARGET`), not split. The iPhone client sends one digit per key press.
- Numbers are brought inside the catalogue charsets on the way out (observed numbers `[0-9+*#]` ≤ 40, else empty and
  presentation UNKNOWN); texts lose control characters and are cut at their limits, so the peer's validator never
  rejects a whole page. Every envelope the router sends in the tests passes the companion's `EnvelopeReceiver`.
- `CallState.emergency` is always false: WS-T's snapshot has no emergency flag (open question 5).

### 2.6 SMS, sync, events
- `sms_modify` is refused without a journal entry: `ROLE_REQUIRED` without the default SMS role, else
  `UNSUPPORTED_CAPABILITY` (WS-T's writer is not journaled and the role is not taken, WS-T Q2). `SMS_MODIFY` is never
  listed in `features`.
- `features` follow permissions, the dialer role and USSD consent at the moment of sending.
- Cursors: 16 bytes (`"SC"`, version, dataset, 4 bytes of the epoch id, last id). Another epoch's or dataset's cursor
  is `CURSOR_INVALID` (RETRY_LATER). SMS pages run oldest first from id 0 with `min_timestamp_ms` applied in the
  provider read, before the page limit (§4b); **call log with an empty cursor returns only the newest page** inside
  the window (`has_more = false`; a page sent whole sets `next_cursor` to the call log's highest id at the read,
  §4c), the "recent calls" scope of spec §18: an oldest-first read (`CallLogReader.after`) exists since §4b and
  serves paging after a cursor and `fetch_ids`, but full call-log history waits for the WS-T Q10 consent decision;
  contacts page by contact id. Pages stop before
  `min(60 000 B, peer record limit − 2 KiB)`. A `fetch_ids` answer's `next_cursor` is a placeholder (the request's
  resume point); the iPhone client never stores it.
- `sms_event` (RECEIVED, from WS-T's `SmsObserver`) and `dataset_changed` (call log) share one persisted sequence per
  epoch; the sequence advances even when a send fails, so the companion sees a gap and syncs. Observers are attached
  only while a session is active (`SmsObserver`'s cursor does not move without a consumer).
- `missed_call.started_ms` is the time the miss was observed (WS-T's tracker has no start time).
- **Deviation:** `sms_send.request_delivery_report` is part of the catalogue intent but not of WS-T's fingerprint
  (WS-T always asks for delivery reports), so the same id with only that flag changed is answered as a duplicate
  instead of `OPERATION_CONFLICT`. Nothing runs twice. Open question 4.

### 2.7 iPhone client
- Builds commands only on an authenticated session with minor ≥ 1 and only for families in the latest
  `device_status.features`; refuses locally (nothing sent) invalid numbers, star/hash strings (`serviceCodeRefused`:
  service codes go through USSD only), unknown calls, actions the call does not offer, keys other than `0-9*#`.
- Each command: a new random 16-byte operation id, `OperationIntent`, stored (`OperationStore`) **before** it is sent,
  its own first-answer (10 s) and final deadlines (SMS 200 s, dial 25 s, call actions 15 s, DTMF 5 s, USSD 40 s).
  A passed deadline makes the operation `noAnswer` (outcome unknown); a later gateway update still applies.
- **Never resends**: not after a reconnect, a deadline, an error or a link that was down (`notSent`). The only repeat
  path is the debug-only `debugResendSameOperation` for SIM-CONTROL-1 X1 (mutations C1, C2 cover the rule).
- Unknown operation states map to `outcomeUnknown` (never success). Call events follow revisions; ended refs stay
  ended; snapshots never revive them. Event-sequence gaps and every new session mark datasets for sync; an invalid
  cursor clears it.
- `CommandIssue`: 25 stable reasons (raw values `[a-z_]`) with English and Persian text (refusals, outcome unknown, no
  answer, role not held, emergency number refused, service code refused, consent required, …).
- Logs (`LK1 CMD …` on the iPhone, `SC-CMD` on the gateway): operation id prefixes, kinds, states, revisions, reasons,
  counts. Tests check that no number, text or digit appears.

## 3. Commands and results (all on this container; real outputs)

| # | Command | Tree | Result |
|---|---|---|---|
| 1 | `sdkmanager … "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` (commandlinetools 17093898); Swift 6.3.3 for Ubuntu 24.04 into `/root/swift-6.3.3` | — | both installed (`SDK_OK`, `SWIFT_OK`) |
| 2 | `./gradlew --max-workers=1 :protocol:compileTestKotlin :core:compileKotlin :app:compileDevelopmentDebugKotlin` (retry loop) | work | attempts 1–3 FAILED: Maven Central HTTP 429 (kotlinx-coroutines-android, zxing core, …), then a compile error in my code (recursive type in an anonymous listener), fixed; later attempts BUILD SUCCESSFUL |
| 3 | `scripts/generate-vectors.sh` | work | first run: `SELF-CHECK FAILED: current-build-pair` (the hand table still said 1.0); table updated to 1.1; regenerated, 25 negotiation cases |
| 4 | `scripts/generate-swift-proto.sh` | work | generated 1 file (protoc libprotoc 36.2, swift-protobuf 1.42.1) |
| 5 | `scripts/test-protocol.sh` | after the protocol changes | **exit 0**: vectors fresh; `:protocol` 585 + `:core` 12 tests, 0 failures; Swift 166 tests in 19 suites passed; differential 4017 checks, 0 failures |
| 6 | `./gradlew :app:testDevelopmentDebugUnitTest --tests '*CommandRouterTest*'` | work | first run 41 tests, 2 failed (a test Ping without nonce; a test that did not advance to the router's next poll) — both test fixes; then 41/41, later 42/42 |
| 7 | `swift test --filter CommandClientTests` | work | first builds: compile errors (enum not `Error`, `hasMore_p`, `UNRECOGNIZED`), fixed; 17/17, then 20/20 passed |
| 8 | `zsh -n scripts/mac/sim-control-run.sh`; `bash -n` same; `python3 -I -m py_compile scripts/mac/sim-control-report.py` | `47051ba` | all exit 0 (zsh 5.9 installed with apt for the check) |
| 9 | `sim-control-report.py` on synthetic logs (scratchpad) | `47051ba` | good run: exit 0, C0/S1/X1/X2/C3/C5 PASS, others NOT_RUN, E1 HOST_ONLY, privacy clean; broken run (stale command submitted, a number in a log line, `SC_TEST_LINE` set): exit 1, X2 FAIL, privacy 1 line |
| 10 | **Final:** `./gradlew --max-workers=2 :protocol:test :core:test :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug` | `e52b567` | exit 0, **BUILD SUCCESSFUL** in 2m 47s, 77 tasks (28 executed). JUnit XML: `:protocol` 585, `:core` 12, `:app` **161** (119 WS-T + 42 router), 0 failures, 0 errors, 0 skipped. APK `app-development-debug.apk` 38,563,121 B (without the Rust `.so`, as in WS-T). Lint: 0 errors, 8 warnings (the same 8 as WS-T reported; the one in a file I touched is the pre-existing `StaticFieldLeak` on `LinkTestController`) |
| 11 | **Final:** `scripts/test-protocol.sh` | `e52b567` | **exit 0**: framing 39, envelope 114/120, negotiation 25, catalogue 229, mappers 23/28 up to date; Swift generated code up to date; Kotlin `:protocol` + `:core` 0 failures; **Swift 186 tests in 20 suites passed**; differential 4017 checks, 0 failures, 332/332 byte-identical (informational) |
| 12 | **Final:** `swift test` in `apps/ios` (inside #11 and from the clean clone) | `e52b567` | 186 tests in 20 suites passed (166 earlier + 20 `CommandClientTests`) |
| 13 | `git clone . <scratch>/mclone && scripts/mutation-smoke.sh --json /tmp/mut.json` | `e52b567` | exit 1: Swift baseline FAILED in the worktree (fresh Swift scratch directory, while my Gradle build ran in parallel); not investigated further at that point |
| 14 | same, rerun (scratch now populated) | `e52b567` | exit 0, 68/68 "caught" — but **R3 was invalid**: its text contained `\|\|`, which splits on the script's `\|` field separator, so the shell ran `!authenticated` as the suite and "caught" meant nothing. R3 fixed in `2d00f4f` (target `this.authenticated = authenticated`) |
| 15 | fresh clone at `2d00f4f`, `scripts/mutation-smoke.sh --json /tmp/mut.json` | `2d00f4f` | exit 1: Swift baseline FAILED again on the fresh scratch. A standalone `swift test` on a fresh scratch then passed (186 tests), so the cause is not the code; Gradle/Kotlin daemons held ~5 GB at the time (memory pressure suspected, **not proven**). Daemons stopped (`./gradlew --stop`) |
| 16 | **Final:** same clone and command | `2d00f4f` | **exit 0**: baseline kotlin/swift/vector/app suites pass; **68/68 mutations caught**, all reverted (60 existing + R1–R6 router freshness/authorization/epochs + C1–C2 client no-resend); main working tree unchanged: true |

Commits after `2d00f4f` change only this record, so #10–#12 (run at `e52b567`, whose code equals `2d00f4f` except the
R3 line of `mutation-smoke.sh`) and #16 apply to the pushed code.

## 4. Not run, and why
- Anything on a phone: no Mac, no phones, no SIM in this workstream (D15). SIM-CONTROL-1 is for the coordinator with
  the owner and a consenting participant. Host tests and fakes are **not** device evidence.
- The iOS app target (`App/`: `LinkSessionModel` changes, `CommandDevView`): Xcode only; not compiled here. Risk: a
  compile error the Mac build will show (kept small on purpose).
- Observed, not resolved: `mutation-smoke.sh`'s Swift baseline failed twice on a fresh Swift scratch directory in a
  fresh clone (§3 #13, #15) and passed once the scratch existed and the JVM daemons were stopped. On the Mac this may
  not occur; if it does, run it twice or warm the scratch with one `swift test` first.
- `scripts/build-ios.sh`, `scripts/test-secure-session.sh` (no change to the secure session), any `scripts/mac/*` run.
- The emergency case E1 on a phone: never (no safe synthetic number); host tests only.

## 4a. Round 2: merge of `main` and session renewal (coordinator note, 2026-12-04)

- **Merge:** `origin/main` at `158231c` (session renewal D19 item 4, WS-L L2CAP, per-handshake key reads) merged as
  `2e69251` (merge commit, no rebase, no force-push). One conflict, `scripts/mutation-smoke.sh`: kept main's entries and
  its `gen_stream_framing_vectors.py` vector check, added `app_suite`, and **renumbered WS-C's entries** R1–R6 →
  **K35–K40**, C1–C2 → **S38–S39** (main ends at K34/S37/P9). New: **S40, S41**.
- **Session renewal (D19 item 4):** `CommandClient.inUse` = live calls (until ENDED or session loss) + commands of the
  current session still waiting for their result within their own final deadline (SMS until its delivery report).
  `LinkSessionModel`'s renewal policy renews only when `operationsInUse == 0 && commands.inUse == 0`. Being derived
  from the model, every path releases it (result, error, deadline, session loss); nothing calls `endUse()` by hand.
  `sessionEnded()` now also clears the live-call list (the gateway sends a fresh snapshot after READY).
  IMPLEMENTED, AUTOMATED_TEST_VERIFIED: four host tests in `LinkDriverTests.swift` on the real driver pair
  (`aPendingCommandDefersRenewalUntilItsResult`, `aCommandWithoutAnswerReleasesTheSessionAtItsDeadline` — also checks
  the SMS is not resent —, `anActiveCallDefersRenewalForTheWholeCall`, `aLostSessionReleasesItsUses`);
  `SimCompanionProtocolTests` now also depends on `SimCompanionCommands`. The gateway is not given a renewal policy
  (main's design: only the companion renews), so the router needed no change.
- **Keys:** WS-C holds no private key. The only key it touches is the pinned companion's **public** key
  (`keyring.pinnedPeer`, read in `CommandHost.authorization`) to compute the SHA-256 stored with the epoch.
- **No real SMS, call or SIM** was used: host tests with synthetic data only.

| # | Command | Tree | Result |
|---|---|---|---|
| 17 | `git fetch origin main && git merge --no-edit origin/main` | `5b35c83` + `158231c` | CONFLICT in `scripts/mutation-smoke.sh` only; resolved as above → `2e69251` |
| 18 | `swift build --build-tests` | work | first: compile error in my new test (`#expect` with a non-escaping closure); fixed |
| 19 | `swift test` (apps/ios) | `97b8594` | **209 tests in 24 suites passed** |
| 20 | `scripts/test-protocol.sh` | `97b8594` | **exit 0**: vectors fresh, Kotlin 0 failures, Swift 209 tests passed, differential 4017 checks, 0 failures |
| 21 | `./gradlew --max-workers=2 :protocol:test :core:test :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug` | `97b8594` | **exit 0**, BUILD SUCCESSFUL in 1m 38s: `:protocol` 666, `:core` 12, `:app` 162 tests, 0 failures, 0 errors; lint 0 errors, 8 warnings |
| 22 | fresh clone at `97b8594`; Swift scratch warmed with `swift build --build-tests`; Gradle daemons stopped; `scripts/mutation-smoke.sh --json /tmp/mut.json` | `97b8594` | **exit 0**: baseline kotlin/swift/vector/app suites pass; **90/90 mutations caught**, all reverted (incl. WS-C K35–K40, S38–S41); main working tree unchanged: true |

## 4b. Round 3: the sync window inside the provider query (2026-12-05)

Defect (found by two reviewers of the iPhone recovered-SMS notices work, reproduced here first): `onSync` read
`size + 1` rows in `_id` order and dropped rows older than `min_timestamp_ms` **after** the limit, so `has_more` and
`next_cursor` came from the filtered rows. The iPhone's first sync without a stored cursor asks for 90 days
(`PhoneCenter.syncIfDue`, WS-I). On a phone whose oldest `size + 1` SMS are older than that, the first page came
back empty with `has_more = false` and the cursor unmoved: the companion took the history as complete and empty
(its next sync, now with a stored cursor and no window, then pulled the whole history from id 1). Any page whose
read rows were partly outside the window ended the sync early or came back short. The call log had the same defect
after a cursor, and its recent-calls page could shrink to the in-window rows among the newest `size` rows.

- **Fix (`2fe5060`):** the window is part of the read. `SmsProviderReader.after` and `CallLogReader.since` take
  `minDateMs` and add `date >= ?` (a selection argument) to `_id > ?` when it is > 0, through one builder
  (`telephony/common/ProviderSelection.kt`); `GatewayData.smsAfter/callLogAfter` carry it, `AndroidGatewayData`
  passes it on. `has_more` and `next_cursor` count only rows inside the window. Byte-budget `fill()`, the cursor
  encoding (`SyncCursor`) and the wire are unchanged; MESSAGES.md §5.3 gains one sentence. `min_timestamp_ms` past
  `Long.MAX_VALUE` (uint64 on the wire) now matches no row instead of meaning "no bound".
- **Cursor rule (decided):** `next_cursor` is the id of the last row sent. It never passes an in-window row that
  was not sent (rows are read in id order and a page is a prefix of the in-window rows). A page with no row inside
  the window (empty history, or every remaining row older than the window) leaves the cursor **where it was**, so a
  later request with `min_timestamp_ms = 0` from that cursor still pages through those rows. The alternative,
  advancing the cursor past rows read outside the window, would hide them from every later incremental request,
  and with the window in the query those rows are no longer read at all. Consequence (inherent in a one-id
  cursor): once a windowed page has sent rows, older out-of-window rows with **lower ids** are not sent again from
  that cursor; they stay reachable with an empty cursor and no window (SMS) or with reconcile + `fetch_ids`
  (both datasets). Out-of-window rows with ids above the cursor (old dates written later, e.g. a restore) come with
  the next request without a window (SMS, and the call log after a cursor; not after a recent-calls page, §4c).
- **Recent calls (spec §18):** unchanged rule (empty call-log cursor: one page, the newest, `has_more = false`,
  cursor = its highest id); the page is now the newest rows **inside** the window. (Cursor superseded in §4c: the
  call log's highest id at the read, so old-dated rows written later are not paged in as new calls.)
- **`fetch_ids` (`b197bef`, separate commit, pre-existing defects found on the way):** MESSAGES.md §5.3 says
  "exactly those ids"; now also stated that `min_timestamp_ms` does not apply. (a) The call-log fetch read
  `callLogAfter(0, n)` for a range starting at id 1, which meant "the newest n rows": wrong rows, and with a later
  range the same row twice, so the companion's validator rejected the page (duplicate `entries.id`); it also
  applied the window. `GatewayData` now has `callLogAfter` (oldest first, also from id 0, over the new
  `CallLogReader.after`) and `callLogNewest` (recent calls). (b) Both datasets: a range read `span` rows after
  `first - 1` and only the concatenation was filtered; across an id gap rows of the next range were sent twice
  (page rejected) or used up the page so later ranges were never read while `has_more` stayed false. Each range is
  now cut to itself. The iPhone client does not send `fetch_ids` yet, so neither was reachable from it. (Since the
  merge of `ws-i/sync-recovered-notify` the iPhone's gap fetch sends SMS `fetch_ids` with one range
  [mark + 1, 2^63 − 1], `page_size` 50 or 1, which neither defect affected: WS-I §8.)
- **Not changed, for the iPhone side (WS-I):** "Load older" (`PhoneCenter.loadMore`) sends `min_timestamp_ms = 0`
  with the **stored** cursor, so it reads only rows above the cursor. That was already so whenever a first windowed
  page had rows; with this fix it is the usual case. Older SMS need an empty cursor without a window (or reconcile +
  `fetch_ids`); no wire change is needed. (Done on the iPhone in WS-I §8.11: "Load older messages" now fetches the
  ids just below the oldest one held with `fetch_ids`; no gateway change.)
- **Also not changed, for WS-I (added in §4c):** when **every** SMS on the gateway is older than the window, the
  first windowed sync still answers an empty page with the cursor at 0 (the cursor rule above), and the iPhone
  stores that cursor (`CommandClient` keeps `next_cursor` even for an empty page) and sends the window only while it
  has **no** stored cursor (`PhoneCenter.syncIfDue`). Every later sync therefore asks from id 0 without a window and
  pages the whole pre-window history (up to the pacer's 20 pages per session) before it reaches new messages; an
  SMS recovered after a link drop can come pages later or in a later session. Same as on `a571f45`, so not a
  regression of this fix, and no gateway change: the cursor must not pass those rows. Suggested WS-I follow-up:
  keep sending the window (or treat the stored cursor as absent) until a page with at least one row has arrived.
  No wire change is needed. (Done on the iPhone in WS-I §8.11, with a check for a gateway built before this fix; the
  call log needed nothing: its empty cursor is the recent-calls read, one page, never a walk.)
- **Tests (host only: JVM fakes and Robolectric fake providers over in-memory SQLite, synthetic rows):**
  `CommandRouterTest` +11 (windowed first sync over old rows; a page boundary with rows outside the window; empty and
  all-old histories, cursor kept and a later unwindowed request paging the old rows; rows above the cursor reachable
  without a window; the uint64 bound; SMS `fetch_ids` not windowed; call log after a cursor, recent calls, all-old
  call log; call-log `fetch_ids` from id 1 with a window; fetches across id gaps for both datasets). Seven of these
  failed before the fixes (on `a571f45`: the five window tests for the first sync, the page boundary, call log after
  a cursor, recent calls and the uint64 bound, plus the call-log fetch; on `2fe5060`: the call-log fetch and the
  id-gap fetch); the other four pin behaviour that was already right. The fake `GatewayData` applies the window
  before the limit, as the provider queries do. `SmsProviderTest` (+1), `CallLogReaderTest` (+2) check the
  selection and arguments the provider receives; `ProviderSelectionTest` the builder; `AndroidGatewayDataTest` (new)
  the glue from `GatewayData` to the readers.
- **Mutations:** KS1–KS13 in `scripts/mutation-smoke.sh` (window applied after the limit again for SMS, call log
  after a cursor and recent calls; window ignored; fetch windowed; range not cut to itself; window dropped from the
  selection builder, from either reader or from the glue; call-log read after id 0 newest-first again), with a new
  `reader_suite` (`SmsProviderTest`, `CallLogReaderTest`, `ProviderSelectionTest`, `AndroidGatewayDataTest`;
  BLOCKED without the Android SDK like `app_suite`).
- **Status:** IMPLEMENTED, AUTOMATED_TEST_VERIFIED **on the host only**. Not run on a phone (the gateway has no SIM);
  the real SMS and call-log providers' handling of the `date >= ?` selection is not DEVICE_VERIFIED.

| # | Command | Tree | Result |
|---|---|---|---|
| 23 | new router tests on the unfixed code: `./gradlew --offline :app:testDevelopmentDebugUnitTest --tests '*CommandRouterTest*'` (ANDROID_HOME=/root/android-sdk) | `a571f45` + tests | **52 tests, 6 failed**: first sync `expected [7, 8] but was []`; page boundary `expected [([2, 3], true), ([5, 7], true), ([8], false)] but was [([2, 3], false)]`; call log after a cursor `but was [([3], false)]`; recent calls `expected [2, 3, 4] but was [4]`; uint64 bound; call-log fetch (`CALL_LOG_PAGE rejected … call_log_page.entries.id`) |
| 24 | same filter plus `*SmsProviderTest*`, `*CallLogReaderTest*`, `*ProviderSelectionTest*`, then `*AndroidGatewayDataTest*` | `2fe5060` | all pass: router 51, SMS reader 7, call-log reader 2, builder 1, glue 2 |
| 25 | router tests with the two fetch tests | `2fe5060` + tests | **53 tests, 2 failed**: call-log fetch as in #23; id-gap fetch `SMS_PAGE rejected … sms_page.messages.id` (an id sent twice) |
| 26 | the five classes of #24 | `b197bef` | all pass: router 53, SMS reader 7, call-log reader 3, builder 1, glue 2 |
| 27 | KS1–KS13 one at a time, read from the script's own `MUTATIONS` array (scratchpad runner: same replace and revert as the script, suites narrowed as `app_suite`/`reader_suite`, `--offline`, Gradle daemon) | `b197bef` + script | baseline `app_suite` and `reader_suite` pass; **13/13 caught**, each reverted; `apps/` equal to HEAD afterwards. The full `scripts/mutation-smoke.sh` (now 146 entries) was **not** run |
| 28 | **Final:** `./gradlew --offline :app:testDevelopmentDebugUnitTest :app:lintDevelopmentDebug` | `b197bef` | **exit 0**, BUILD SUCCESSFUL in 1m 22s; JUnit XML `:app` **210** tests (+17), 0 failures, 0 errors, 0 skipped; lint 0 errors, 8 warnings (the same 8 as before; none in a file changed here) |
| 29 | **Final:** `./gradlew --offline :protocol:test :core:test` (both test tasks executed) | `b197bef` | **exit 0**: `:protocol` 711, `:core` 86, 0 failures, 0 errors |

## 4c. Round 3, verifier findings on `ws-t/sync-window-in-query` (2026-12-05)

Five minor findings on `a571f45..7bc7712`; each checked here first. Findings 1 and 4 are the same defect.

- **1 and 4, MESSAGES.md §5.3 promised too much (fixed, docs):** the new sentence said `next_cursor` never passes
  an unsent in-window row, for SMS and call log. An empty call-log cursor (recent calls, spec §18) sends only the
  newest page inside the window with `has_more = false`, so older in-window calls are passed; MESSAGES.md did not
  say so (confirmed with `recentCallsAreTheNewestRowsInsideTheWindowAndStillOnePage`: rows 1-4 in the window,
  page size 3, page `[2, 3, 4]`, row 1 never sent). §5.3 now limits the guarantee to SMS and to the call log after a
  cursor and states the recent-calls exception (one page, `has_more = false`, older in-window calls not sent, the
  cursor as below). Wording only: no field, value or validator changes.
- **2, recent-calls continuation without a bound (fixed, code, `c13eb90`):** reproduced first with the new router
  test `recentCallsMoveTheCursorPastOldDatedRowsWrittenAfterThem` (calls 1-4 in the window, 5-40 with old dates
  written later, as after a restored backup): on `7bc7712` the recent page set the cursor to 4, and the iPhone's next
  sync (stored cursor, `min_timestamp_ms = 0`) paged all 36 old-dated rows as if they were new calls; the test
  failed with `expected:<40> but was:<4>`. Now the router reads the call log's highest id first
  (`GatewayData.callLogMaxId` over the new `CallLogReader.maxId`), reads the newest in-window page with
  `_id <= ?` that id (`callLogNewest(…, maxId)`, `CallLogReader.since(…, upToId)`, `ProviderSelection.atMostId`, a
  selection argument), and when the page is sent whole sets `next_cursor` to that id. No row inside the window lies
  between the page's last row and that id (the page is the newest in-window rows up to it), so no in-window call is
  passed; a call written after the read has a higher id and comes with the next sync (the id is read before the
  page, so a call written in between is never behind the cursor: `aCallWrittenWhileRecentCallsAreReadIsNotPassed`).
  A page cut by the byte budget still stops at its last row (`aRecentPageCutByTheByteBudgetStopsAtItsLastRow`), and
  an empty page still leaves the cursor where it was (`anAllOldCallLogGivesAnEmptyRecentPageAndKeepsTheCursor`,
  unchanged: the next sync is again the recent-calls read, one page). The existing recent-calls test now expects
  cursor 6 instead of 4 (rows 5 and 6 are outside the window). The rows passed are old-dated, which is the history
  the recent-calls rule excludes until WS-T Q10; they stay reachable with reconcile + `fetch_ids`. SMS is not
  affected (SMS history is paged; old-dated SMS above the cursor come with the next request without a window, §4b).
- **3, all-old SMS history still leads to a full pull on the iPhone (docs only):** confirmed by reading
  `PhoneCenter.syncIfDue` (window only while `commands.cursors[d] == nil`) and `CommandClient` (`cursors[dataset] =
  cursor` for every non-fetch page, also an empty one). Same on `a571f45`; the gateway cursor rule (empty page:
  cursor unchanged) is what the task requires. Added to §4b as a WS-I follow-up (keep sending the window until a page
  with rows has arrived). No gateway change, no wire change.
- **5, WS-C §2.6 gave a stale reason (fixed, docs):** it said the empty call-log cursor returns one page because
  WS-T's reader has no oldest-first read; `CallLogReader.after` exists since §4b. §2.6 now names the real reason
  (the recent-calls scope of spec §18; full history waits for the WS-T Q10 consent decision) and the new cursor.
- **Mutations:** KS3 and KS12 retargeted to the new call text (same mutation: the window applied after the limit /
  dropped from the glue); new KS14-KS21: recent-calls cursor at the page's last row again (the finding); a
  budget-cut page jumping to the highest id; the highest id read after the page; an empty page moving the cursor;
  the id bound dropped from the builder, from `CallLogReader.read` or from `AndroidGatewayData`; `maxId` reading the
  lowest id.
- **Status:** IMPLEMENTED, AUTOMATED_TEST_VERIFIED **on the host only** (JVM fakes and Robolectric fake providers,
  synthetic rows). Not run on a phone (the gateway has no SIM); the real call-log provider's handling of `_id <= ?`
  and of the `_id DESC` + limit read for the highest id is not DEVICE_VERIFIED.

| # | Command | Tree | Result |
|---|---|---|---|
| 30 | the three new router tests on the unfixed code: `./gradlew --offline :app:testDevelopmentDebugUnitTest --tests '*CommandRouterTest*'` (ANDROID_HOME=/root/android-sdk) | `7bc7712` + tests | **56 tests, 1 failed**: `recentCallsMoveTheCursorPastOldDatedRowsWrittenAfterThem` `the highest id when the page was read expected:<40> but was:<4>`; the race and budget tests pass (they pin behaviour that was already right) |
| 31 | `*CommandRouterTest*`, `*SmsProviderTest*`, `*CallLogReaderTest*`, `*ProviderSelectionTest*`, `*AndroidGatewayDataTest*` | `c13eb90` | all pass: router 56, SMS reader 7, call-log reader 4, builder 1, glue 2 |
| 32 | KS1–KS21 one at a time, read from the script's own `MUTATIONS` array (scratchpad runner: same replace and revert as the script, suites narrowed as `app_suite`/`reader_suite`, `--offline`) | `c13eb90` + script (`6f2c3c9`) | baselines `app_suite` and `reader_suite` pass; **21/21 caught**, each by failing tests (none by a compile error), each reverted; `apps/` equal to HEAD afterwards. The full `scripts/mutation-smoke.sh` (now 154 entries) was **not** run |
| 33 | **Final:** `./gradlew --offline :app:testDevelopmentDebugUnitTest :app:lintDevelopmentDebug` | `6f2c3c9` (+ these doc edits) | **exit 0**, BUILD SUCCESSFUL in 2m 45s; JUnit XML `:app` **214** tests (+4), 0 failures, 0 errors, 0 skipped; lint 0 errors, 8 warnings (the same 8; none in a file changed here) |
| 34 | **Final:** `./gradlew --offline :protocol:test :core:test` (both test tasks executed) | `6f2c3c9` | **exit 0**, 35 s: `:protocol` 711, `:core` 86, 0 failures, 0 errors |

## 5. Open questions for the coordinator
1. **Mac build of the iOS app**: `project.yml` gained the `SimCompanionCommands` product; please `xcodegen generate`
   and build; `CommandDevView` and the `LinkSessionModel` hooks have not been compiled.
2. **Capture of the gateway's command lines**: `capture-lt1.sh` keeps only `SCLinkTest`; `sim-control-run.sh` starts
   its own `logcat -s SC-CMD:I SC-TEL:I` for the run. Fold that into `capture-lt1.sh` if preferred.
3. **Journal deletion (spec §18)**: still no "delete local data" path. With epochs, the conservative rule is: a delete
   of the journal must also revoke the epoch (`AuthorizationEpochs.revoke()`) and require a new pairing before
   commands run again. Wire it when the delete action exists.
4. **`request_delivery_report` in the intent** (§2.6): add it to WS-T's SMS fingerprint (a one-line change in
   `SmsSendExecutor`, outside WS-C's files) or drop it from MESSAGES.md §6. Until then the same id with only that flag
   changed is a duplicate, not a conflict.
5. **`CallState.emergency`**: WS-T's `CallSnapshot` has no emergency flag; the router always sends false. A
   native emergency call on the gateway would show its actions to the companion. Add the flag (Telecom
   `Call.Details.hasProperty(PROPERTY_EMERGENCY_CALLBACK_MODE)` / `isEmergencyNumber` on the handle) in WS-T.
6. **Call-log history**: an empty call-log cursor returns only the newest page (§2.6); full history needs an
   oldest-first reader and the history-sync consent decision (WS-T Q10). (Since §4b an oldest-first read exists,
   `CallLogReader.after`, used for paging after a cursor and for `fetch_ids`; the recent-calls rule is unchanged,
   and since §4c its cursor is the call log's highest id at the read, so it stays one page also when old-dated
   rows are written after the recent calls.)
7. **Horizon and ttl values** (30 s, 2 s tolerance, client ttl 10 s, client deadlines) are PROPOSED; tune with
   SIM-CONTROL-1 data (radio latency, background delays).
8. **USSD consent** (WS-T Q5): `features` never lists USSD while `TelephonyGraph.ussdConsent` is false; the router
   answers `CONSENT_REQUIRED` (new code 21).
9. **ADR**: the epoch design (§2.3) and the freshness model (§2.2) may deserve an ADR or a section in ENVELOPE.md §9.

### Proposed text for PRIVACY_DATA_MAP.md (coordinator applies)
> **Gateway, SharedPreferences `commands`** (no backup, no device transfer: `data_extraction_rules.xml`): the current
> authorization epoch (random 16 bytes) with the SHA-256 of the pinned companion's public key; per epoch, opaque SIM
> references (12 random bytes ↔ Android subscription id) and the event sequence number. No phone number, message text,
> contact, call content or key. Deleted with the app's data; a new pairing starts a new epoch and new references.
> **Gateway, memory only:** call references (random ↔ Telecom call id), the list of operations followed for updates
> (ids and revisions). **iPhone, memory only (this build):** the command client's operations (kind, intent incl. the
> number and text the user typed, state), call states, recent received messages (≤ 20) and USSD answers; lost when the
> app ends; never logged. A persistent `OperationStore` is not implemented yet.
> **Logs:** `SC-CMD` (gateway) and `LK1 CMD` (iPhone) lines carry operation-id prefixes, kinds, states, revisions,
> reasons and counts only.

### Proposed text for THREAT_MODEL.md (coordinator applies)
> **T5 (command abuse):** the gateway's router runs a command only on an authenticated session of the stored pairing
> (re-checked per command), refuses commands older than the 30 s horizon on the session clock (journaled, so a copy
> cannot run later), refuses an operation id known from another pairing (PEER_UNPAIRED) or another intent/kind
> (OPERATION_CONFLICT), and never executes `sms_modify` without the SMS role. The companion never resends. Residual:
> a compromised paired iPhone can send fresh commands within its pairing (out of scope of the link; mitigated by the
> gateway's own checks of role, permission, SIM, emergency number and USSD consent at execution time).
