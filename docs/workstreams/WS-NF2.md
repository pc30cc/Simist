# WS-NF2: Reply, open and group from the text notification (NATIVE-FEEL NF-2)

- **Branch:** `claude/nf2-reply`, from `main` be2a8fd. **Rules:** `docs/workstreams/README.md`.
- **Task:** NF-2 of `docs/product/NATIVE-FEEL.md`: an SMS notification category with a Reply action, one thread per
  conversation, a tap that opens the conversation, and a Reply handler that sends one `sms_send` or says "Not sent".
- **Session:** cloud container (Linux x86_64), 2026-12-07, Swift 6.4.3 (`/root/swift-6.4.3`). The pinned Swift 6.3.3
  runs only in the branch CI's host job. No Mac, no phones, no SIM. Nothing was installed or run on a device.
- **Status words:**
  - **Pure part** (`apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift`, `NoticeKeyFile.swift`):
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; 23 tests in 3 suites; mutation entries
    NR1–NR10, each shown caught by hand, §4).
  - **App glue** (`apps/ios/App/SimCompanion/**`): **IMPLEMENTED**, debug builds only, and **BUILD_VERIFIED by the
    branch CI's iOS simulator build** (run 47805302841 on 5615f25, Xcode 26.6, Debug, unsigned; §5 row 8). Here on Linux
    each changed App file was only checked with `swiftc -parse`. Never run. A Release build is not compiled by CI (by
    design, `docs/CI.md`).
  - **Nothing is DEVICE_VERIFIED.** The device test plan is in §6.
  - **Owner question Q1** (NATIVE-FEEL §9) is open; the Reply asks for an unlock until it is answered (§7).

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Category and delegate at launch | `App/.../Messages/NoticeActions.swift` (`NoticeSetup.register`), called from `AppDelegate.application(_:didFinishLaunchingWithOptions:)` in `Link/CompanionLinkService.swift` | An explicit launch step, before `processStarted()`. It sets `UNUserNotificationCenter.current().delegate = NoticeDelegate.shared` and registers the category `sc.sms` with one `UNTextInputNotificationAction` `sc.sms.reply` (title "Reply", button "Send", placeholder of the composer). Its options come from `NotificationRoutes.replyRequiresUnlock` (one constant, `true` → `.authenticationRequired`, comment pointing at NATIVE-FEEL §9 Q1). No "Mark as read" action (§3). Debug builds only, like every notice the app posts. `LocalNotifier` no longer sets the delegate in its init (its `ForegroundPresenter` moved into `NoticeDelegate`, same `willPresent`, same call-notice tap) |
| One thread per conversation | `NotificationRoutes.threadIdentifier`, `ConversationTokens` (pure); `LocalNotifier.post(_:title:route:canReply:)` | Thread `sms-c-<token>`. The token is the first 16 bytes (32 lowercase hex) of HMAC-SHA256 of `"sc-nf2-conversation-v1:" + PhoneFormat.matchKey(address)` under a per-install key: never the number or the text. The same conversation in another address format gives the same thread. No key or no address: the shared thread `messages` and no Reply. The summary of recovered messages keeps `messages`; missed calls keep `missed-calls`, call notices `calls` (unchanged) |
| Token key | `SimCompanionPhone/NoticeKeyFile.swift`; `PhoneCenter.tokens(create:)` | One file `sc-notice-key-v1` in Application Support, 32 bytes from `UInt8.random` (the system's secure generator), made at the first SMS notice. Atomic write with file protection, then `isExcludedFromBackup` (the file is deleted if that fails). A damaged file (wrong length) is replaced, a random source of the wrong length is refused; a file that is there but cannot be read (before the first unlock) is **never** replaced, since that would cut every earlier notice from its conversation (NR10). Deleted at Unpair and at a new pairing (PRIVACY_DATA_MAP C25). HMAC comes from CryptoKit; nothing cryptographic is written here |
| User info | `SmsNoticeRoute.userInfo` / `parse(identifier:userInfo:)` | Exactly three keys: `sc_conversation` (the token, absent without one), `sc_message` (the gateway message id, decimal), `sc_sim` (the SIM the text came in on, hex of `sim_ref`; empty when unknown). The kind (text or "Not sent") comes from the request identifier (`sms-<id>` or `sms-reply-<id>-<8 hex>`), whose id must equal `sc_message` (NR8). Damaged values are not routes. Extra keys are ignored (iOS may add its own) |
| Tap opens the conversation | `NoticeDelegate.didReceive` → `NoticeActions.open` → `SmsNoticeTap` → `PhoneCenter.openThread` → `threadTarget` → `ThreadTargetPresenter` (sheet in `LinkSessionView`); `SimCompanionApp` switches to the session tab | Routed as `CallNoticeTap` → `PhoneCenter` → call screen is. The sheet holds the development `ThreadView` of that conversation, with a "Not sent" notice's draft in the composer and the text's SIM selected. When the conversation is not held yet (iOS ended the app since the notice), the sheet shows a note and the draft as selectable text, and the gateway is asked once for the text's row when the session is up (`askThreadTargetRow`; the sheet fills in when the row arrives) |
| Reply handler | `NoticeActions.reply` (background task) → `PhoneCenter.reply(_:requestID:actionID:text:)` driving the pure `ReplyPlan` | See below |
| "Not sent" / "Not confirmed" notice | `LocalNotifier.postReply`; `ReplyOutcome.notice` | Identifier `sms-reply-<gateway id>-<8 random hex>`, title "Reply to <name or number> not sent" (or "Reply not sent"), a subtitle saying nothing was sent, **body = the draft**, the conversation's thread, user info of the same route. A tap opens the composer with the draft; nothing is resent without the person's tap. For an outcome that may have been sent (no answer in time, outcome unknown): "Reply to … not confirmed", "It may have been sent. Check the conversation before sending it again." |
| Strings | `en.lproj`, `fa.lproj` `Localizable.strings` | 8 keys: `messages.notification.reply`, `messages.reply.not_sent.title %@` / `title_unknown` / `subtitle`, `messages.reply.unconfirmed.title %@` / `title_unknown` / `subtitle`, `messages.open_thread.waiting`. Persian marked as a DRAFT for native review (DECISIONS D21 (4)). Both files have the same 198 keys |

### The Reply handler, step by step
1. `NoticeDelegate` receives the response with action `sc.sms.reply`. It parses the route from the identifier and the
   user info, reads `UNTextInputNotificationResponse.userText`, and awaits `NoticeActions.reply` on the main actor.
2. `NoticeActions.reply` starts `BackgroundTask(name: "sc-sms-reply")` (`UIApplication.beginBackgroundTask`) and ends it
   with `defer` on every path: duplicate, empty text, each outcome. iOS's expiry handler ends it first if it ever runs.
   `BackgroundTask.end()` ends it exactly once. Nothing else keeps the app awake: no audio, no keepalive, no push.
3. `PhoneCenter.reply`:
   - **Dedupe:** `ReplyDedupe.claim(requestID:actionID:text:)`. A response already claimed in this process ends as
     `duplicate`, with no send and no notice. It keeps up to 64 claims, oldest dropped first.
   - **Empty text** ends as `empty_text`, with nothing sent.
   - **The `ReplyPlan` loop:**
     - It waits at most **10 s** (`sessionWaitMs`) from the action for all of these:
       - the stored pairing's authenticated session (`CommandClient.connected`);
       - the Android phone's `device_status`;
       - the reply's destination.
     - Each wait is a continuation woken by `commandsChanged()` or by a timer for the bound. The timer is cancelled
       after each wake.
     - **Destination:** the text's row, if its id matches and its address has the route's token. Otherwise, the held
       conversation with that token. It is never another sender's number when a gateway id is reused (NR6).
     - If this iPhone no longer holds the conversation (iOS ended the app), the gateway is asked **once** for the
       text's row (`requestFetch(.sms, ranges: [id...id], pageSize: 1)`). The page is listed without a new notice.
   - **SIM** (`ReplySim.choose`):
     - the SIM the text came in on, when the latest `device_status` lists it;
     - `sim_unavailable` if it is not listed;
     - with no SIM recorded, the only SIM when there is exactly one, else `sim_unknown` (NR4).
   - **One send:** `.send` goes through `submitMessage`, the same private path the composer's `sendMessage` now uses:
     - it checks `MessageText.sendable`, refuses service codes, and calls `CommandClient.sendSms`;
     - the text is listed in the thread until the gateway lists it.
     - The client gives the send one new operation id. The plan never asks for a second one: a plan asked again after
       `.send` without a report ends as `outcome_unknown` (NR3).
   - **Answer:** it waits at most **6 s** (`answerWaitMs`) for the operation's first answer.
     - Accepted, submitted, sent or delivered → `sent`.
     - Failed or refused → `refused`.
     - `notSent` → `no_session`.
     - Silence → `no_answer`.
     - The bounds add up to 16 s (plus the client's own work), well under the ~30 s iOS gives a background task.
   - **Unpair or a new pairing during the wait** (`pairingGeneration` changed): the reply ends as `forgotten`, with no
     notice.
4. `endReply` logs `NOTIFY action=reply outcome=<class>` and posts the notice that `ReplyOutcome.notice` names:
   - `no_session`, `no_conversation`, `sim_unknown`, `sim_unavailable`, `refused_locally`, `refused` → "Not sent";
   - `no_answer`, `outcome_unknown` → "Not confirmed";
   - `sent`, `empty_text`, `duplicate`, `forgotten` → none.

## 2. Goals → code → tests

| Goal | Code | Tests (host) |
|---|---|---|
| Category, Reply with `authenticationRequired` from one constant, registered with the delegate before launch finishes | `NoticeSetup.register` from `AppDelegate`; `NotificationRoutes.replyRequiresUnlock` | `theReplyNeedsAnUnlockUntilTheOwnerAnswers` (the constant; the App glue is compile-only) |
| One opaque thread per conversation; calls keep theirs | `threadIdentifier`, `ConversationTokens` | `oneThreadPerConversationWhateverTheAddressFormat`, `theTokenIsOpaqueAndDependsOnTheKey` |
| User info: only token, message id, SIM | `SmsNoticeRoute` | `theUserInfoHoldsTheTokenTheMessageIdAndTheSimOnly`, `aNoticeIsParsedBackFromItsIdentifierAndUserInfo`, `otherNoticesAndDamagedValuesAreNotRoutes` |
| Tap opens the conversation | `NoticeDelegate`, `SmsNoticeTap`, `PhoneCenter.openThread`, `ThreadTargetPresenter` | `ConversationTokens.conversation` in `theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender`; the presentation itself is compile-only |
| Background task, bounded wait, one `sms_send` on the text's SIM, one operation id per tap | `BackgroundTask`, `ReplyPlan`, `ReplyDedupe`, `ReplySim`, `PhoneCenter.reply` / `submitMessage` | `bothBoundsStayWellUnderTheBackgroundTime`, `connectedItSendsOnceOnTheTextsSimAndWaitsForTheAnswer`, `itNeverAsksForASecondSend`, `withoutASessionItGivesUpAtTheBound`, `aSessionThatComesInTimeSends`, `aTextNoLongerHeldIsAskedForOnceThenTheBoundEndsIt`, `theSimDecidesBeforeAnythingIsSent`, `theReplyUsesTheSimTheTextCameInOn`, `aRepeatedDeliveryOfOneResponseIsClaimedOnce`, `theDedupeIsBoundedOldestFirst` |
| "Not sent" on failure, never silent, never resent | `ReplyOutcome.notice`, `LocalNotifier.postReply`, `ThreadView(draft:sim:)` | `outcomeClassesAndTheirNotices`, `refusalsAndSilenceAreClassified`, `unpairEndsItWithoutANotice` |
| Log the action kind and outcome class only | `endReply`, `openThread` | by reading: the lines carry fixed words only |
| Token key kept, replaced only when damaged, cleared | `NoticeKeyFile` | `createdOnceKeptAcrossLaunchesAndCleared`, `aDamagedKeyIsReplacedAndAWrongLengthIsRefused`, `aKeyThatIsThereButCannotBeReadIsNeverReplaced` |

The tests are in `apps/ios/Tests/SimCompanionPhoneTests/NotificationRoutesTests.swift`. They have three suites:
`NotificationRoutesTests` (11 tests), `ReplyPlanTests` (9 tests) and `NoticeKeyFileTests` (3 tests). They use only a
stand-in MAC and the fictional numbers +15550100042 and +15550100077.

## 3. Decisions and deviations

1. **No "Mark as read" action.** The NF-2 scope lists one, but the iPhone has no read state until NF-3. The button would
   do nothing, so it is left out. NATIVE-FEEL's NF-2 status says so.
2. **The thread token is a keyed HMAC, not a hash.** The conversation id is `PhoneFormat.matchKey`, which is the
   number. An unkeyed hash of a phone number can be reversed by trying every number. The key is per install and
   deleted at Unpair (C25).
3. **The dedupe key includes a fingerprint of the text**, besides the request id and the action. A repeated delivery
   of one response has the same text and is claimed once. Two different texts on one notice each send once. Trade-off:
   the same text typed twice on the same notice sends once; the second ends as `duplicate` (logged, no notice). The
   claims live in memory only: a delivery repeated across a relaunch would not be caught [I] (§6).
4. **The "Not sent" body is the draft.** That keeps the draft through process death: the tap reads it back from the
   notice. It is the person's own text, as an SMS notice shows the received text (C14). It goes at Unpair with
   `removeAll()` (RC2).
5. **"Not confirmed" is a second notice class**, for a send whose outcome is unknown (no answer within 6 s, or
   `outcome_unknown`). It is not called "Not sent", because the SMS may have gone; it never resends.
6. **The SIM with no SIM recorded:** the only SIM when there is exactly one, never a guess between two. NR4 guards this.
7. **The thread target is a sheet over the development session screen.** The product's thread target belongs to UI
   (NATIVE-FEEL NF-2 "Depends").
8. **The kind of a notice comes from its identifier, not from the user info**, so the user info holds only the three
   ids. The identifier and the user info must name the same message.

## 4. Mutation entries (`scripts/mutation-smoke.sh`, suite `swift_suite`)

All ten are on the pure part: the App glue cannot run on Linux.
- **How each was checked** (`<scratch>/verify-nr.sh`):
  - it reads the `MUTATIONS` array from the script itself;
  - it checks that each `from` occurs exactly once;
  - it applies the mutant to the clone with a literal replace;
  - it runs `nice -n 15 swift test --filter 'NotificationRoutesTests|ReplyPlanTests|NoticeKeyFileTests'` in `apps/ios`;
  - it reverts with `git checkout` and checks that the file is clean.
- **Result:** every mutant compiled (0 compile errors) and failed the tests named below; each file was reverted.
- **Not run:** the full mutation smoke (the host was busy, as the task says).
- **Ids:** the array then had 913 entries, with no duplicate id. The `NR` prefix is new on `main` at be2a8fd.

| Id | Mutation | Run (exit) | Failing tests |
|---|---|---|---|
| NR1 | `replyRequiresUnlock = true` → `false` | exit 1, 1 issue | `theReplyNeedsAnUnlockUntilTheOwnerAnswers` |
| NR2 | dedupe guard removed | exit 1, 2 issues | `aRepeatedDeliveryOfOneResponseIsClaimedOnce`, `theDedupeIsBoundedOldestFirst` |
| NR3 | after `.send` the plan goes back to waiting (would send again) | exit 1, 16 issues | `connectedItSendsOnceOnTheTextsSimAndWaitsForTheAnswer`, `itNeverAsksForASecondSend`, `refusalsAndSilenceAreClassified` |
| NR4 | no SIM recorded → first listed SIM | exit 1, 2 issues | `theReplyUsesTheSimTheTextCameInOn`, `theSimDecidesBeforeAnythingIsSent` |
| NR5 | session wait without its bound | exit 1, 2 issues | `withoutASessionItGivesUpAtTheBound` |
| NR6 | destination from the message row without the id/token check | exit 1, 2 issues | `theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender` |
| NR7 | unconfirmed outcomes → no notice | exit 1, 2 issues | `outcomeClassesAndTheirNotices` |
| NR8 | identifier's id no longer compared with `sc_message` | exit 1, 2 issues | `otherNoticesAndDamagedValuesAreNotRoutes` |
| NR9 | every conversation in the shared thread | exit 1, 3 issues | `oneThreadPerConversationWhateverTheAddressFormat` |
| NR10 | an unreadable key file that exists gets replaced | exit 1, 1 issue | `aKeyThatIsThereButCannotBeReadIsNeverReplaced` |

Unmutated, the same filter passes 23/23 tests.

## 5. Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `git clone /home/user/sim-companion <scratch>/nf2`, `git remote set-url origin https://github.com/pc30cc/Simist.git`, `git fetch origin`, `git checkout -b claude/nf2-reply origin/main` | branch at be2a8fd |
| 2 | `cd apps/ios && nice -n 15 swift test --filter 'NotificationRoutesTests\|ReplyPlanTests\|NoticeKeyFileTests'`, first runs | build errors in the tests only, fixed: `Conversation`'s initializer is internal (tests build conversations through `ConversationStore` events), mutating calls inside `#expect` (moved before it), a global of a non-Sendable type (made computed). Then **23 tests in 3 suites passed, exit 0** |
| 3 | `nice -n 15 swift test` (whole package) on 5615f25 | **exit 0**, no warnings. Test runs: **284** tests in 26 suites, **274** in 27 (SimCompanionPhone, incl. the 23 new), **76** in 11, **32** in 2, **27** in 1, all passed: **693** tests. The same counts on 1c53807 before (the package has not changed since) |
| 4 | `swiftc -swift-version 6 -strict-concurrency=complete` on a stand-in (`<scratch>/stubcheck/main.swift`: UIKit's `beginBackgroundTask` shapes with and without `@MainActor` on the expiry handler, `BackgroundTask`, the continuation wait with its timer) and run | compiles with no diagnostics; prints `timer=203ms change=0ms` (204 ms on a rerun: a 200 ms bound wakes on time, a change wakes at once) and `opened [41]` (a posted tap reaches the main-actor observer). A stand-in, not UIKit: it checks the concurrency shape only |
| 5 | `nice swiftc -parse` on each changed App file (7 files) | exit 0 each (syntax only; no type check without the iOS SDK) |
| 6 | the `Localizable.strings` key sets, en vs fa (script) | 198 keys each, the same set |
| 7 | `bash -n scripts/mutation-smoke.sh`; `<scratch>/verify-nr.sh` | syntax OK; §4 table |
| 8 | branch CI: `gh run list --branch claude/nf2-reply`, `gh run view <id>`, `gh run view --job <id> --log` | run 47804413192 (c817935) **cancelled** by hand, superseded by the push of 5615f25 (same App code). Run **47805302841 (5615f25): success, 3/3 jobs**: host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session) **success**; Android debug build, unit tests, lint **success**; iOS job **success**: Swift package tests on macOS **693 tests in 67 suites passed** (the 23 NF-2 tests among them, so `NoticeKeyFile`'s Darwin path with `isExcludedFromBackup` ran on macOS), `xcodebuild … -configuration Debug -destination "generic/platform=iOS Simulator"` **BUILD SUCCEEDED** (compiles `NoticeActions.swift` and the other App files), and the opt-in Contact Provider simulator build **BUILD SUCCEEDED**. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning in an NF-2 file (the job's 5 warnings: 2 in COpus C sources, 3 from `appintentsmetadataprocessor`) |

## 6. What is not verified, and the device test plan

**Not verified:**
- **Nothing ran on a phone.** No notice was posted, tapped or replied to on a real iPhone or Watch.
- **App code was only compiled**, by the CI's Debug simulator build; Release is not compiled by CI. Here on Linux it
  was only parsed. Unverified at run time:
  - `NoticeSetup`, `NoticeDelegate`, `BackgroundTask`, `PhoneCenter.reply`/`openThread`;
  - the sheet, and the `tab = 1` switch.
- **Inferred API behaviour [I]:**
  - that iOS delivers a Reply to a suspended or memory-ended app through the delegate set in `didFinishLaunching`
    [C N2, N5] within the background task's time;
  - that the text-input action dismisses the notice after the Reply (no second Reply on the same notice);
  - that a Watch reply runs the handler on the iPhone [C N28];
  - the exact signature of `beginBackgroundTask`'s expiry handler in the SDK CI uses (both shapes were checked on the
    stand-in, row 4);
  - that a response is not delivered twice across a relaunch (the dedupe is in memory only);
  - that `removeAll()` also catches a "Not sent" notice whose `add` is still in flight at the moment of Unpair
    (PRIVACY_DATA_MAP RC2; not reproduced).
- **Bounds against a real link:**
  - whether 10 s is enough for a background reconnect plus handshake plus `device_status` on the phones. If it is
    not, the reply ends "Not sent" with the draft (safe, but it should be measured);
  - whether 6 s covers the gateway's first answer.
- **Persian strings** are drafts, not reviewed.

**Device test with the owner** (NATIVE-FEEL NF-2), on a debug build. For each step, read the `NOTIFY action=…` lines and
the gateway's journal:
1. iPhone locked, a text from the consenting line: one notice, in its own stack (a second text from the same line joins
   it; a text from another line makes another stack).
2. Reply from the Lock Screen: iOS asks for the unlock (Q1 default); the reply goes out on the SIM the text came in on;
   `outcome=sent`.
3. Reply from the Watch (if he wears one): the handler runs on the iPhone; one submission.
4. Reply with the Android phone out of range: after about 10 s a "Reply to … not sent" notice with the draft; its tap
   opens the conversation with the draft in the composer; nothing is sent until he taps send.
5. Reply after iOS ended the app for memory (not a force quit): the app relaunches in the background, the row is
   fetched once, one reply goes out (or "Not sent" within the bound).
6. Tap on a text notice (app in front, in the background, and ended): the conversation opens.
7. The gateway journal shows exactly one submission per reply, also when a step was repeated.
8. Unpair afterwards: every notice of the app, "Not sent" included, is gone.

## 7. Open owner question Q1 (NATIVE-FEEL §9)

Reply from the Lock Screen without unlocking, as Messages allows [I], or only after an unlock? Without
`authenticationRequired`, a person holding the locked iPhone could send an SMS on the Android phone's SIM. Until the
owner answers, the Reply asks for an unlock. The answer is a one-line change: `NotificationRoutes.replyRequiresUnlock`
(NR1 must then be updated with its test `theReplyNeedsAnUnlockUntilTheOwnerAnswers`).

## 8. Merge notes for the coordinator

- Not edited: `docs/TEST_RESULTS.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `CLAUDE.md`.
- Edited shared docs:
  - `docs/product/NATIVE-FEEL.md`: E3, E4, E9 and F4 status cells, the note in 2.1, NF-2's status, and the Q1 note;
  - `docs/PRIVACY_DATA_MAP.md`: C8 and C14 additions, the new row **C25** (token key), and an RC2 sub-bullet.
- Mutation ids **NR1–NR10** are appended after PH22.
- The SMS notice identifiers are unchanged (`sms-<id>`). The new ones are:
  - threads `sms-c-<token>`;
  - "Not sent" ids `sms-reply-<id>-<hex>`;
  - the category `sc.sms`.
- Interaction with UI (`claude/ws-u-ui-ios`): `ThreadTargetPresenter` is the development screen's stand-in for the
  product's thread target.
