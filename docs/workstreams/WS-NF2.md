# WS-NF2: Reply, open and group from the text notification (NATIVE-FEEL NF-2)

- **Branch:** `claude/nf2-reply`, from `main` be2a8fd. **Rules:** `docs/workstreams/README.md`.
- **Task:** NF-2 of `docs/product/NATIVE-FEEL.md`: an SMS notification category with a Reply action, one thread per
  conversation, a tap that opens the conversation, and a Reply handler that sends one `sms_send` or says "Not sent".
- **Session:** cloud container (Linux x86_64), 2026-12-07, Swift 6.4.3 (`/root/swift-6.4.3`). The pinned Swift 6.3.3
  runs only in the branch CI's host job. No Mac, no phones, no SIM. Nothing was installed or run on a device.
- **Status words:**
  - **Pure part** (`apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift`, `NoticeKeyFile.swift`):
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; after review round 4, 37 tests in 4
    suites; mutation entries NR1–NR24, each shown caught by hand, §4, §9, §10, §11 and §12; owner decision D27's
    setting also in `IntegrationSettings.swift`, §12).
  - **Review round 2** (§9) changed the reply's outcomes, bounds, expiry, dedupe key and destination, and the tap's
    presentation. Where §1–§5 (round 1, as delivered at 887c17e) differ from §9, §9 is the current state.
  - **Review round 3** (§10) changed where a tapped notice opens, how a tap treats open sheets, the queue of tapped
    notices and the expiry's hand-over. Where §9 differs from §10, §10 is the current state.
  - **Review round 4** (§11) keeps the sheet on screen out of the queue's eviction, protects a child sheet's input,
    keeps a shown draft as a notice while the app is in the background, and shows a "Not confirmed" draft as text
    only. Where §10 differs from §11, §11 is the current state.
  - **App glue** (`apps/ios/App/SimCompanion/**`): **IMPLEMENTED**, debug builds only, and **BUILD_VERIFIED by the
    branch CI's iOS simulator build** (run 47805302841 on 5615f25; after review round 2, run 47813503068 on 569780f;
    after review round 3, run 47819401074 on e3a51a8; after review round 4, run 47824593346 on c266b1b; with owner decision D27, run 47833159347 on baa20a1; Xcode 26.6,
    Debug, unsigned; §5 row 8, §9.3 row 6, §10.3 row 7, §11.3 row 6).
    Here on Linux
    each changed App file was only checked with `swiftc -parse`. Never run. A Release build is not compiled by CI (by
    design, `docs/CI.md`).
  - **Nothing is DEVICE_VERIFIED.** The device test plan is in §6.
  - **Owner question Q1** (NATIVE-FEEL §9) was answered on 2026-12-07 (decision D27, §12): the setting "Reply from the
    Lock Screen without unlocking", off by default, with a warning when it is turned on. Where §1–§11 say the unlock
    is one constant, §12 is the current state.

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

## 7. Owner question Q1 (NATIVE-FEEL §9), answered: §12

The text below is the question as it stood until 2026-12-07; the owner's answer (D27) and what was built are in §12.


Reply from the Lock Screen without unlocking, as Messages allows [I], or only after an unlock? Without
`authenticationRequired`, a person holding the locked iPhone could send an SMS on the Android phone's SIM. Until the
owner answers, the Reply asks for an unlock. The answer is a one-line change: `NotificationRoutes.replyRequiresUnlock`
(NR1 must then be updated with its test `theReplyNeedsAnUnlockUntilTheOwnerAnswers`).

## 8. Merge notes for the coordinator

- Not edited: `docs/TEST_RESULTS.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `CLAUDE.md`.
- Edited shared docs:
  - `docs/product/NATIVE-FEEL.md`: E3, E4, E9 and F4 status cells, the note in 2.1, NF-2's status, and the Q1 note;
  - `docs/PRIVACY_DATA_MAP.md`: C8 and C14 additions, the new row **C25** (token key), and an RC2 sub-bullet.
- Mutation ids **NR1–NR24** are appended after PH22 (NR24 and the new target of NR1 for owner decision D27) (NR11–NR16 in review round 2, NR17–NR21 in review round 3,
  NR22–NR23 in review round 4).
- Review round 4 adds the string key `messages.open_thread.unconfirmed` (en, fa draft; 200 keys each) and the user
  info key `sc_reply` on reply notices, and edits `docs/PRIVACY_DATA_MAP.md` C14 and the RC2 NF-2 sub-bullet and
  `docs/product/NATIVE-FEEL.md` NF-2's status.
- Review round 3 adds `apps/ios/Sources/SimCompanionPhone/ThreadTargets.swift`, the string key
  `messages.open_thread.unmatched` (en, fa draft; 199 keys each), and edits `docs/PRIVACY_DATA_MAP.md` C14 and the RC2
  NF-2 sub-bullet and `docs/product/NATIVE-FEEL.md` NF-2's status.
- Review round 2 also edited `docs/PRIVACY_DATA_MAP.md` C14 (the sender digest in the user info, the new outcome
  classes) and C25 (the key also makes the sender digest).
- The SMS notice identifiers are unchanged (`sms-<id>`). The new ones are:
  - threads `sms-c-<token>`;
  - "Not sent" / "Not confirmed" ids `sms-reply-<id>-<hex>` (since round 4 also the draft notice of a shown or
    queued sheet: one such id per tapped target);
  - the category `sc.sms`.
- Interaction with UI (`claude/ws-u-ui-ios`): `ThreadTargetPresenter` is the development screen's stand-in for the
  product's thread target; the D27 toggle in `PhoneView`'s menu is the development screens' stand-in for the product's
  Settings row.
- Owner decision D27 (§12): the coordinator records D27 in `docs/DECISIONS.md` (not edited here). It adds the
  `UserDefaults` key `sc_nf2_lock_screen_reply_v1` (in `IntegrationSettings`), seven string keys
  `messages.setting.lock_screen_reply*` (en, fa draft; 207 keys each), changes NR1 and adds NR24, and edits
  `docs/product/NATIVE-FEEL.md` (E3, NF-2's status, §9 Q1) and `docs/PRIVACY_DATA_MAP.md` (C3, C14).

## 9. Review round 2 (2026-12-07)

An independent review of 887c17e found the defects below. They were fixed on the same branch in three code commits
(076db30 pure part and tests, f1343da App glue, 569780f mutation entries) and this docs commit. Where §1–§5 say
otherwise, this section is the current state: the answer bound is now 12 s (not 6 s), ACCEPTED and SUBMITTED are no
longer "sent", the user info has a fourth key, and the dedupe key is wider.

### 9.1 Findings and fixes

| # | Finding | Fix | Where | Tests (host) |
|---|---|---|---|---|
| R1 | ACCEPTED (and SUBMITTED) counted as a sent reply | `ReplyOutcome.settled(_:progressed:)`. Only SENT_REPORTED, DELIVERY_REPORTED and COMPLETED are `sent`. While the phase is sending, ACCEPTED or SUBMITTED, the plan keeps waiting; at the answer bound it ends `not_reported` ("Not confirmed"), or `no_answer` if no answer came at all. FAILED is `refused` ("Not sent") only when nothing was seen SUBMITTED or later, `segmentsSent == 0`, and the code proves it came before the submission (`.invalidTarget` from NOT_SUBMITTED, `.gatewayStorageUnavailable` from INTERRUPTED_BEFORE_SUBMIT, `WireMapping.errorFor`). Every other FAILED is `failed_after_submit` ("Not confirmed"). `answerWaitMs` is 6 s → **12 s**, so both bounds are 22 s, under the ~30 s of background time | `NotificationRoutes.swift` (`ReplyOutcome`, `ReplyPlan.next`) | `connectedItSendsOnceOnTheTextsSimAndWaitsForTheSentReport`, `acceptedOrSubmittedAtTheBoundIsNotConfirmed`, `aFailureAfterTheSubmissionIsNotConfirmed`, `refusalsAndSilenceAreClassified`, `outcomeClassesAndTheirNotices`, `bothBoundsStayWellUnderTheBackgroundTime` (≤ 22 000 ms) |
| R2 | The expiry handler only ended the task; a reply could still be sent hours later | **Pure:** `ReplyPlan.expire(phase:segmentsSent:)`. Waiting → `expired_before_send` ("Not sent"); handed to the client but not reported → `expired_after_send` ("Not confirmed"); after the hand-over → the settled phase, else `expired_after_send`. The plan is then finished, so `next` never yields `.send`. In `.waiting` the session bound is checked first, so a wake at or after it never sends. **App:** `BackgroundTask(name:onExpiry:)`; its expiry handler calls `PhoneCenter.expireReplies()` on the main actor. Every pending `ReplyRun` expires in that step, and each notice is posted. `reply` returns after its notice was added, and the task ends then (`defer`), or at the latest 1 s after the handler (`expiryGraceMs`). `plan.next` returning `.send` and `submitMessage` are one main-actor step with no suspension, so an expiry cannot come between them. All times (start, bounds, the wait's timer) come from `ContinuousClock`, which counts sleep | `NotificationRoutes.swift` (`ReplyPlan.expire`); `PhoneCenter.expireReplies`, `replyClockMs`, `waitForChange`; `NoticeActions.swift` (`BackgroundTask`) | `expiryEndsTheReplyAndNothingIsSentAfterIt`, `aWakeAfterTheBoundNeverSends`, `withoutASessionItGivesUpAtTheBound` |
| R3 | `postReply` did not wait for `center.add` | `LocalNotifier.postReply(...) async` awaits `center.add` through a continuation. `endReply` awaits it, and `reply` awaits `endReply` before the background task ends | `LocalNotifier.swift`, `PhoneCenter.endReply` | compile-only (App code); stand-in §9.3 row 4 |
| R4 | Tapping "Not sent" lost the draft when another sheet or cover was open | `openThread` first closes every other presentation: the call screen (the call goes on, and its banner brings it back), the USSD sheet, and a Phone-app call waiting for its SIM. It then bumps `presentationsCleared`, on which the views close their own sheets: compose (`MessagesView`), forward (`ThreadView`), new message (`ContactDetailView`), the scanner (`LinkSessionView`) and the Unpair confirmation. The thread's sheet is asked for 600 ms later (`threadTargetDelayMs`). The target and its draft stay in `threadTarget` until the sheet reported `onAppear` (`threadTargetAppeared`). A close before that (`closeThreadTarget`) keeps them and asks again after 600 ms | `PhoneCenter.openThread` / `threadTargetAppeared` / `closeThreadTarget`; `MessagesView.swift` (`ThreadTargetPresenter`), `PhoneView.swift`, `LinkSessionView.swift` | compile-only (SwiftUI) |
| R5 | The dedupe key could match a reused notification id of another conversation | The key is request id + action id + **the notification's delivery date** (`response.notification.date`) + **the conversation token** + **the SIM** + the text fingerprint | `ReplyDedupe.claim(requestID:actionID:delivered:route:text:)`; `NoticeDelegate` passes the date | `aReusedMessageIdIsNotADuplicate` (the same `sms-<id>` reused for another conversation and another date, with the same text: both are claimed, so both are sent), `aRepeatedDeliveryOfOneResponseIsClaimedOnce`, `theDedupeIsBoundedOldestFirst` |
| R6 | The conversation fallback could pick another person's number | **Sender digest:** the user info carries a fourth key, `sc_sender`. It is the first 16 bytes of HMAC-SHA256 of `"sc-nf2-sender-v1:"` + the exact key, under the C25 key. The exact key is `n:` + `PhoneFormat.dialString` (all digits, a leading +) for numbers, or `a:` + the lowercased address otherwise. **Destination** (`ConversationTokens.destination(for:row:rowGone:held:)`): (a) the text's row (held, or brought by the reply's fetch) with the message id, whose address must have both the token and the sender digest; (b) if the row is not held and the fetch is not answered, `.awaitingRow`. The plan asks once (`fetchMessage`) and waits within the session bound; the app matches the answer by correlation id (`noteReplyFetch`). (c) Only if the gateway's answer lacks the row (`rowGone`), the held addresses with the token, and only the one with exactly the sender digest. (d) Otherwise `.unknown`: it waits, then at the bound `no_conversation` ("Not sent", with the draft). The "Not sent" title's name is that of exactly the sender. A notice whose route has no sender digest gets no Reply action (`SmsNoticeRoute.canReply` false); a Reply on a notice the round-1 build posted (Reply action, no digest) ends "Not sent" with the draft at the session bound | `NotificationRoutes.swift` (`ConversationTokens.sender`, `destination`, `SmsNoticeRoute.sender`); `PhoneCenter.destination`, `route(for:)`, `replyName`, `noteReplyFetch` | `theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender` (now with `+9995550100042`, which has the same last ten digits as `+15550100042`; +999 is an unassigned country code), `theSenderDigestTellsLookAlikeNumbersApart`, `theUserInfoHoldsTokensTheMessageIdAndTheSimOnly`, `aTextNoLongerHeldIsAskedForOnceThenTheBoundEndsIt` |
| Gap | No test that the unlock constant maps to `.authenticationRequired` | The mapping is in the pure type. `NotificationRoutes.replyActionOptions: Set<ReplyActionOption>` is `[.authenticationRequired]` while `replyRequiresUnlock`. Where UserNotifications exists, `replyNotificationOptions: UNNotificationActionOptions` maps that set, and `NoticeSetup` uses it | `NotificationRoutes.swift`; `NoticeActions.swift` (`NoticeSetup.replyOptions`) | `theReplyNeedsAnUnlockUntilTheOwnerAnswers` (the set on Linux, and the UN options where UserNotifications exists, i.e. the macOS CI job) |
| Gap | No test of the pairing check before the submit | The plan holds the pairing it began in. `Facts.pairing` is checked first in `next`: a change → `forgotten`, never a send | `ReplyPlan.next`; `PhoneCenter.reply` passes `pairingGeneration` | `thePairingIsCheckedBeforeTheSend`, `unpairEndsItWithoutANotice` |

**Decisions in round 2:**
1. **FAILED with a carrier code (SEND / DELIVERY / PLATFORM → CARRIER_REJECTED) is "Not confirmed", not "Not
   sent".** The client keeps only an operation's latest phase, so a SUBMITTED between two wakes can be missed. Only the
   two codes that prove the failure came before the submission give "Not sent". This errs toward "check before sending
   again".
2. **The expiry of one reply's background task ends every pending reply.** iOS's background time is the app's, so they
   run out together [I].
3. **600 ms** between closing the other presentations and asking for the thread's sheet is an estimate of SwiftUI's
   dismissal time [I]. If it is too short, the sheet is asked for again (the target keeps its draft until shown).

### 9.2 Mutation entries (round 2)

- **New entries:**
  - NR11 R1: ACCEPTED/SUBMITTED counted as sent;
  - NR12 R1: FAILED after the submission called "Not sent";
  - NR13 R2: a send after the expiry;
  - NR14 R5: the date dropped from the dedupe key;
  - NR15 R6: the sender-digest check skipped in the fallback;
  - NR16: the pairing check before the send removed.
- **Retargeted:** NR5, NR6 and NR7 now point at the rewritten lines.
- **Checks:**
  - every NR `from` occurs exactly once in its file (a Python count over the array: NR1–NR16, 1 each, 5 fields each);
  - `bash -n` is OK;
  - 919 entries, no duplicate id.
- **How each was shown caught:**
  - The code was committed first.
  - Each mutant (all sixteen, not only the new ones, since the tests were rewritten) was applied by hand as the entry's exact `from` → `to` replacement.
  - `nice -n 15 swift test --filter 'NotificationRoutesTests|ReplyPlanTests|NoticeKeyFileTests'` was run in `apps/ios`.
  - The replacement was undone by hand.
  - After the last one, `git diff --stat -- apps` was empty and the same filter passed 30/30 (exit 0).
  - The round-1 helper `verify-nr.sh` was not used this time: its revert step (`git checkout -- <file>`) would have discarded uncommitted work, and the session's permission check refused to run it.
- **Not run:** the full mutation smoke.

| Id | Mutation | Run (exit) | Failing tests |
|---|---|---|---|
| NR1 | `replyRequiresUnlock = true` → `false` | exit 1, 2 issues | `theReplyNeedsAnUnlockUntilTheOwnerAnswers` |
| NR2 | dedupe guard removed | exit 1, 3 issues | `aRepeatedDeliveryOfOneResponseIsClaimedOnce`, `aReusedMessageIdIsNotADuplicate`, `theDedupeIsBoundedOldestFirst` |
| NR3 | after `.send` the plan goes back to waiting | exit 1, 32 issues | `connectedItSendsOnceOnTheTextsSimAndWaitsForTheSentReport`, `acceptedOrSubmittedAtTheBoundIsNotConfirmed`, `aFailureAfterTheSubmissionIsNotConfirmed`, `itNeverAsksForASecondSend`, `expiryEndsTheReplyAndNothingIsSentAfterIt`, `refusalsAndSilenceAreClassified`, `thePairingIsCheckedBeforeTheSend` |
| NR4 | no SIM recorded → first listed SIM | exit 1, 2 issues | `theReplyUsesTheSimTheTextCameInOn`, `theSimDecidesBeforeAnythingIsSent` |
| NR5 | the session bound check `if nowMs >= deadline` → `if false` | exit 1, 6 issues | `withoutASessionItGivesUpAtTheBound`, `aWakeAfterTheBoundNeverSends`, `aTextNoLongerHeldIsAskedForOnceThenTheBoundEndsIt` |
| NR6 | the row's address used without the token and sender-digest check | exit 1, 4 issues | `theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender` |
| NR7 | unconfirmed outcomes → no notice | exit 1, 8 issues | `outcomeClassesAndTheirNotices`, `acceptedOrSubmittedAtTheBoundIsNotConfirmed`, `aFailureAfterTheSubmissionIsNotConfirmed`, `expiryEndsTheReplyAndNothingIsSentAfterIt` |
| NR8 | identifier's id no longer compared with `sc_message` | exit 1, 2 issues | `otherNoticesAndDamagedValuesAreNotRoutes` |
| NR9 | every conversation in the shared thread | exit 1, 3 issues | `oneThreadPerConversationWhateverTheAddressFormat` |
| NR10 | an unreadable key file that exists gets replaced (applied as a comment line in place of the empty string: the same code) | exit 1, 1 issue | `aKeyThatIsThereButCannotBeReadIsNeverReplaced` |
| **NR11** | `.accepted, .submitted` added to the `sent` case | exit 1, 10 issues | `connectedItSendsOnceOnTheTextsSimAndWaitsForTheSentReport`, `acceptedOrSubmittedAtTheBoundIsNotConfirmed`, `aFailureAfterTheSubmissionIsNotConfirmed`, `expiryEndsTheReplyAndNothingIsSentAfterIt`, `outcomeClassesAndTheirNotices` |
| **NR12** | every FAILED → `refused` ("Not sent") | exit 1, 7 issues | `aFailureAfterTheSubmissionIsNotConfirmed`, `expiryEndsTheReplyAndNothingIsSentAfterIt`, `outcomeClassesAndTheirNotices` |
| **NR13** | `expire` no longer finishes the plan | exit 1, 3 issues | `expiryEndsTheReplyAndNothingIsSentAfterIt` |
| **NR14** | `delivered: 0` in the dedupe key | exit 1, 1 issue | `aReusedMessageIdIsNotADuplicate` |
| **NR15** | fallback returns the first held address with the token, without the sender digest | exit 1, 3 issues | `theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender` |
| **NR16** | pairing check before the send removed | exit 1, 3 issues | `thePairingIsCheckedBeforeTheSend` |

### 9.3 Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `cd apps/ios && nice -n 15 swift test --filter 'NotificationRoutesTests\|ReplyPlanTests\|NoticeKeyFileTests'` | **30 tests in 3 suites passed, exit 0** (13 + 14 + 3) |
| 2 | `nice -n 15 swift test` (whole package), on the content of 569780f | **exit 0**, no warnings. Test runs: **284** tests in 26 suites, **281** in 27 (SimCompanionPhone, incl. the 30 NF-2 tests), **76** in 11, **32** in 2, **27** in 1, all passed: **700** tests |
| 3 | `nice swiftc -parse` on each changed App file (`PhoneCenter`, `PhoneView`, `LinkSessionView`, `LocalNotifier`, `MessagesView`, `NoticeActions`) | exit 0 each (syntax only) |
| 4 | `swiftc -swift-version 6 -strict-concurrency=complete` on a stand-in (`<scratch>/stubcheck2/main.swift`: `beginBackgroundTask` with a `@MainActor @Sendable` expiry handler, `BackgroundTask` with `onExpiry` and the 1 s grace, a non-Sendable center whose `add` completes on another queue, a reply awaiting the expiry's notice) and run | compiles with no diagnostics; prints `events=["end expired", "r1 returned after expiry notice"] notices=["posted expired ok=true"] ended=[1] took<1000ms=true`: the expiry ends the pending reply, its notice is added (completion awaited) before the task ends, the task ends once, inside the grace. A stand-in, not UIKit |
| 5 | `bash -n scripts/mutation-smoke.sh`; the count of each NR `from`; the hand-applied mutants | §9.2 |
| 6 | `git push -u origin claude/nf2-reply` (887c17e..569780f); branch CI `gh run list --branch claude/nf2-reply`, `gh run view 47813503068` | run **47813503068 (569780f): success, 3/3 jobs**. Host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session): **success**. Android debug build, unit tests, lint: **success**. iOS job: **success**. Swift package tests on macOS: **700 tests in 67 suites passed**; among them the 30 NF-2 tests, including `theReplyNeedsAnUnlockUntilTheOwnerAnswers` with its `UNNotificationActionOptions` mapping, which compiles only where UserNotifications exists. `xcodebuild … -configuration Debug -destination "generic/platform=iOS Simulator"`: **BUILD SUCCEEDED** (compiles the round-2 App glue), and the opt-in Contact Provider simulator build: **BUILD SUCCEEDED**. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning or error in an NF-2 file; the job's warnings are in the COpus C sources and from `appintentsmetadataprocessor`. No earlier round-2 run to cancel: the three commits went in one push, and docs-only pushes do not start CI (`paths-ignore`) |

### 9.4 Still open after round 2

- **Device:** everything in §6. Round 2 adds these device checks:
  - a reply whose gateway answer stops at ACCEPTED or SUBMITTED gives "Not confirmed";
  - letting the background time run out gives a notice before the app is suspended;
  - "Not sent" tapped over the call screen or a compose sheet opens the thread with the draft.
- **[I] the expiry handler's timing:** iOS calls the expiry handler "shortly before" the time runs out. The notice's `add` and the 1 s grace must fit in that margin; the stand-in only checks the shape.
- **[I] SwiftUI:**
  - the 600 ms delay before the thread's sheet;
  - that `onAppear` of the sheet's content means the sheet is shown;
  - the order of dismissals.
- **[I] the 22 s total against a real reconnect and a real sent report.** A slow carrier report gives "Not confirmed" (safe), but it should be measured.
- **Old notices:** notices posted before round 2 have no sender digest. A Reply on one ends "Not sent" with the draft until a new text arrives. This applies to debug builds only.
- **App code** is compiled by the CI's Debug simulator build only; Release is not compiled by CI.

## 10. Review round 3 (2026-12-07)

The re-review of 887c17e..97a3660 found F1, F2, F3, F5, F6 and both test gaps fixed and F4 (the tap's presentation)
only partly fixed, and found N1–N5. They were fixed in three code commits (c6858c4 pure part and tests, c8d1750 App
glue, e3a51a8 mutation entries) and this docs commit.

### 10.1 Findings and fixes

| # | Finding | Fix | Where | Tests (host) |
|---|---|---|---|---|
| N1 | Tapping a "Not sent" / "Not confirmed" notice opened the draft in a composer addressed to the conversation's **newest** address (`Conversation.address`), which can be a look-alike's (same last ten digits) | `ConversationTokens.threadOpen(for:row:held:conversations:)` (pure) decides: `.thread(conversationID:address:)` with exactly the sender, by the reply's own rule (`destination` with the row taken as gone: the row if it is still the sender's, else the one held address with the route's token and sender digest); `.unmatched` when the conversation is held but no held text is from exactly that number; `.waiting` when it is not held. Only `.thread` shows a composer. `.unmatched` and `.waiting` show the draft as selectable text with a note (`messages.open_thread.unmatched`: the conversation could not be matched, copy the text to send it from the right conversation; `.waiting` keeps the round-1 note). A notice without a sender digest is `.unmatched` | `ThreadTargets.swift`; `PhoneCenter.threadOpen(for:)`; `MessagesView.swift` (`ThreadTargetView`, `DraftOnlyView`) | `aTappedDraftGoesToExactlyTheSenderNeverToALookAlike` (Alice's and the look-alike's texts: one conversation whose newest address is the look-alike's, and the composer still gets Alice's number; only the look-alike held: `.unmatched`) |
| N2 | The expiry handler returned before `center.add` was called (the add ran in a task) and the task ended up to 1 s later | Inside the handler, on the main actor and in the same call: `PhoneCenter.expireReplies(handedOver:)` finishes each plan (`ReplyPlan.expire` still decides the notice) and calls `LocalNotifier.addReply`, which builds the request and calls `center.add(_:withCompletionHandler:)` directly. `BackgroundTask` ends the task in the adds' completion (`NoticeCountdown`), or after a grace of `min(1 s, max(0, backgroundTimeRemaining − 0.5 s))`, whichever is first; exactly once (`finish` is idempotent; after the expiry `end()` no longer ends it, so a reply that returns early cannot end it before the add) | `NoticeActions.swift` (`BackgroundTask`), `PhoneCenter.expireReplies`, `LocalNotifier.addReply` | stand-in §10.3 row 4 (App code) |
| N3 | Opening the thread closed sheets with unsaved text (New message, Forward, the contact's message sheet, USSD) and replaced an earlier unshown target | `View.heldInput(_:holds:close:)`: each sheet of these screens registers with `PhoneCenter` while open and says whether it holds the person's input. A tap bumps `presentationsCleared`; only a sheet that holds no input closes itself: the call screen (the call goes on), an empty composer or contact message sheet, the scanner, the Unpair dialog (as before), a thread sheet with nothing typed. A composer or forward with text (or a changed number), a typed USSD code, and a thread sheet with a draft stay. The thread's sheet is asked for only once no registered sheet is open and no Phone-app call waits; each sheet's disappearance asks again | `MessagesView.swift` (`HeldInput`, `NewMessageView`), `UssdSheet.swift`, `InCallView.swift` (`CallScreenPresenter`), `LinkSessionView.swift` (scanner), `PhoneCenter.presentationOpened` / `presentationClosed` / `presentThread` | compile-only (SwiftUI) |
| N4 | If the thread's sheet never showed, nothing asked again, and the next tap overwrote the draft | `PendingThreads` (pure): a FIFO of tapped notices, bounded at 4; a tap never replaces a waiting target; past 4 the oldest leaves and its draft is posted again. After asking for the sheet, `PhoneCenter` checks once more after 600 ms whether it appeared (`threadTargetAppeared`) and asks again, at most 3 times; any sheet closing, a later tap or a Phone-app choice asks again. When the scene goes to the background (`scenePhase` → `CompanionLinkService.sceneEnteredBackground` → `PhoneCenter.sceneEnteredBackground`), every target whose sheet was not shown leaves, and a "Not sent" / "Not confirmed" draft is posted again (`LocalNotifier.repostReply`: the tapped notice's own title and subtitle, so its class stays; a new `sms-reply-<id>-<nonce>` identifier; the same thread and user info; an empty title falls back to the "Not confirmed" wording). Unpair clears the queue (`PhoneCenter.clear`) and the notices (`removeAll`, as before) | `ThreadTargets.swift`; `PhoneCenter.openThread` / `presentThreadSoon` / `presentThread` / `threadSheetDismissed` / `sceneEnteredBackground`; `NoticeDelegate` passes the notice's title and subtitle (`SmsNoticeTap`) | `aSecondTapNeverReplacesAWaitingDraft`, `theQueueIsBoundedAndHandsTheOldestBack`, `unshownTargetsLeaveAtTheBackgroundAndUnpairClearsAll` |
| N5 | Opening the thread cancelled a Phone-app call waiting for its SIM | Never cancelled: a waiting Phone-app call holds the screen (`threadScreenBusy`), and its confirmation or cancellation asks for the thread again | `PhoneCenter.openThread`, `confirmPhoneAppCall`, `cancelPhoneAppCall` | compile-only |
| Minor | No mutation entries for the `progressed` term and `isSubmittedOrLater` | NR19, NR20, NR21 (§10.2) and a test of the expiry's FAILED after SUBMITTED or a counted segment | — | `atTheExpiryAFailureAfterTheSubmissionIsNotConfirmed` |

**Decisions in round 3:**
1. **A plain SMS notice uses the same rule:** its composer also goes to exactly the sender, and the conversation without
   an exact match shows no composer. A notice from an earlier build (no sender digest) opens `.unmatched`.
2. **The shown thread sheet is not replaced by a later tap while it holds a draft or typed text**: the later notice
   waits behind it and opens when it closes. With nothing typed, the later tap closes it.
3. **Only an unshown draft is posted again at the background**, as the review asked; a draft in a shown sheet's
   composer lives in that view, as any composer's text does on these development screens.
4. **The call screen still closes on a tap** (it holds no typed input; the call goes on and its banner brings it back).
5. **The `|` in `a || b` cannot appear in a mutation entry** (the smoke splits entries on `|`): NR19 and NR20 drop the
   counted-segment half of `progressed`; NR21 covers the SUBMITTED half through `isSubmittedOrLater`.

### 10.2 Mutation entries (round 3)

- **New:**
  - NR17 N1: a tapped draft's composer to the conversation's newest address;
  - NR18 N4: a second tap replacing a waiting draft;
  - NR19: the counted-segment term of `progressed` dropped in the plan;
  - NR20: the same in the expiry;
  - NR21: `isSubmittedOrLater` without SUBMITTED.
- **Checks:**
  - every NR `from` occurs on exactly one line of its file, read the way the smoke reads it (the array sourced, each entry split with `IFS='|' read`, `grep -cF`): NR1–NR21, 1 each;
  - `bash -n` is OK;
  - 924 entries, no duplicate id.
- **How each was shown caught:**
  - The code was committed first, so a revert can never discard work.
  - Each new mutant was applied by hand as the entry's exact `from` → `to`.
  - `nice -n 15 swift test --filter 'NotificationRoutesTests|ReplyPlanTests|NoticeKeyFileTests|ThreadTargetsTests'` was run in `apps/ios`.
  - The replacement was undone by hand.
  - After the last one, `git status --short` was empty and the same filter passed 35/35 (exit 0).
- **NR1–NR16:** their code and tests are unchanged except for added tests, so they were not re-run.
- **Not run:** the full mutation smoke.

| Id | Mutation | Run (exit) | Failing tests |
|---|---|---|---|
| **NR17** | `.unmatched` → the held conversation's newest address | exit 1, 3 issues | `aTappedDraftGoesToExactlyTheSenderNeverToALookAlike` |
| **NR18** | `targets.append(target)` → `targets = [target]` | exit 1, 7 issues | `aSecondTapNeverReplacesAWaitingDraft`, `theQueueIsBoundedAndHandsTheOldestBack`, `unshownTargetsLeaveAtTheBackgroundAndUnpairClearsAll` |
| **NR19** | `progressed: submittedSeen \|\| facts.segmentsSent > 0` → `… \|\| false` (plan) | exit 1, 1 issue | `aFailureAfterTheSubmissionIsNotConfirmed` |
| **NR20** | the same in `expire` | exit 1, 1 issue | `atTheExpiryAFailureAfterTheSubmissionIsNotConfirmed` |
| **NR21** | `isSubmittedOrLater` without `.submitted` | exit 1, 2 issues | `aFailureAfterTheSubmissionIsNotConfirmed`, `atTheExpiryAFailureAfterTheSubmissionIsNotConfirmed` |

### 10.3 Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `cd apps/ios && nice -n 15 swift test --filter 'NotificationRoutesTests\|ReplyPlanTests\|NoticeKeyFileTests\|ThreadTargetsTests'` | **35 tests in 4 suites passed, exit 0** (13 + 15 + 3 + 4) |
| 2 | `nice -n 15 swift test` (whole package), on the content of e3a51a8 | **exit 0**, no warnings. Test runs: **284** tests in 26 suites, **286** in 28 (SimCompanionPhone), **76** in 11, **32** in 2, **27** in 1, all passed: **705** tests |
| 3 | `nice swiftc -parse` on each changed App file (`InCallView`, `PhoneCenter`, `PhoneView`, `UssdSheet`, `CompanionLinkService`, `LinkSessionView`, `LocalNotifier`, `MessagesView`, `NoticeActions`, `SimCompanionApp`) | exit 0 each (syntax only) |
| 4 | `swiftc -swift-version 6 -strict-concurrency=complete` on a stand-in (`<scratch>/stubcheck3/main.swift`: `beginBackgroundTask` with a `@MainActor @Sendable` expiry handler, the round-3 `BackgroundTask`, `NoticeCountdown`, `addReply` and `postReply` over a non-Sendable center whose `add` completes on another queue, a reply woken by the expiry) and run | compiles with no diagnostics. With a 30 ms add and 2 s left: `["add called expired-r1", "handler returned", "r1 returned", "posted expired-r1 ok=true", "task ended"] ended=[1]`. With a 400 ms add and 0.6 s left (grace capped to 0.1 s): `["add called expired-r1", "handler returned", "r1 returned", "task ended", "posted expired-r1 ok=true"] ended=[1]`. So the add is called before the handler returns; the task ends once, at the add's completion or at the capped grace, whichever comes first; the reply returning early does not end it. A stand-in, not UIKit |
| 5 | the `Localizable.strings` key sets, en vs fa | 199 keys each, the same set |
| 6 | `bash -n scripts/mutation-smoke.sh`; the entry checks; the hand-applied mutants | §10.2 |
| 7 | `git push -u origin claude/nf2-reply` (97a3660..e3a51a8); branch CI `gh run view 47819401074` | run **47819401074 (e3a51a8): success, 3/3 jobs**. Host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session): **success**. Android debug build, unit tests, lint: **success**. iOS job: **success**. Swift package tests on macOS: **705 tests in 68 suites passed**, among them `ThreadTargetsTests`. `xcodebuild … -configuration Debug -destination "generic/platform=iOS Simulator"`: **BUILD SUCCEEDED** (compiles the round-3 App glue: `HeldInput`, the reworked `BackgroundTask`, `PhoneCenter`'s queue). The opt-in Contact Provider simulator build: **BUILD SUCCEEDED**. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning or error in an NF-2 file. There was no earlier round-3 run to cancel: the three commits went in one push, and docs-only pushes start no run |

### 10.4 Still open after round 3

- **Device:** everything in §6 and §9.4. Round 3 adds these device checks:
  - "Not sent" for a number whose look-alike wrote later: the composer shows the right number;
  - a tap while New message has text: the text stays, and the thread opens after it is closed;
  - a tap while a Phone-app call asks for its SIM: the dialog stays;
  - a tap, then the app sent to the background before the sheet shows: the notice comes back with the draft.
- **[I] SwiftUI:**
  - that `onDismiss` and `onDisappear` fire as assumed;
  - that `onAppear` means shown;
  - that 600 ms × 3 tries is enough;
  - that a sheet asked for while another closes is retried rather than lost (bounded; the draft then waits, and is posted again at the background).
- **[I] iOS:** whether `center.add` called inside the expiry handler reaches Notification Center before the app is suspended. The add is now called before the handler returns, but its completion can come after the capped grace.
- **Not covered:**
  - a draft typed into a shown thread sheet is not posted again if iOS ends the app (as any composer on these screens);
  - the Unpair dialog and the call screen are closed by a tap as before.
- **App code** is compiled by the CI's Debug simulator build only; Release is not compiled by CI.

## 11. Review round 4 (2026-12-07)

The re-review of round 3 found every round-2 item fixed and judged the branch fit to merge, with four last items:
one confirmed, two plausible, and one design change the coordinator decided. They were fixed in three code commits
(543662e pure part and tests, dc1816e App glue, 4a740df mutation entries), one App follow-up (c266b1b: a
disappearance counts as a close only together with the person's close, so a child sheet over the thread sheet cannot
remove its target) and this docs commit.

### 11.1 Findings and fixes

| # | Finding | Fix | Where | Tests (host) |
|---|---|---|---|---|
| 1 (confirmed) | A fifth tap evicted the sheet on screen: the full queue dropped its oldest target, the head, whose sheet was shown | `PendingThreads.add(_:keeping:)` evicts the oldest target that is **not** the shown one (`keeping`) and hands it back; its draft is posted again. If no target but the shown one could leave, the new tap's own target is handed back and not queued (its draft is posted). The sheet reports its own `target.id` on appear, on each change of its text and on disappear (`threadTargetAppeared(_:text:)`, `threadTyped(_:_:)`, `threadSheetClosed(_:)`). A target leaves only when that exact shown sheet disappeared **and** the person closed it (`dismissThreadSheet`: Close, a swipe, or a tap while nothing is held; the two in either order), never on a retry's withdrawn request (an appearance after it is ignored), an eviction, or a disappearance while the sheet is still asked for (a child sheet over it, if SwiftUI reports one: settled by its next appearance or close). The sheet's `onDismiss` hook (`threadSheetDismissed`) is gone | `ThreadTargets.swift`; `PhoneCenter.openThread` / `threadTargetAppeared` / `threadSheetClosed`; `MessagesView.swift` (`ThreadTargetPresenter`, `ThreadTargetSheet`) | `aFullQueueNeverEvictsTheSheetOnScreen` (sheet 1 shown, queue full: a 5th tap evicts 2, a 6th evicts 3, the head stays 1; after 1 closes, the next full add evicts the oldest then) |
| 2 (plausible) | A child sheet's input was not protected: a Forward or New message opened from a thread sheet with nothing typed held text, a tap bumped `presentationsCleared`, and the thread sheet closed with its child | `openThread` bumps `presentationsCleared` only while no registered sheet holds input (`presentations.values.contains(true)`); otherwise the tap is only queued and its sheet comes up once they close. `NewMessageView` (New message, Forward, a contact's message, also from a thread sheet) registers its own held input (`heldInput`, round 3) | `PhoneCenter.openThread`; `MessagesView.swift` | compile-only (SwiftUI) |
| 3 (plausible) | A shown draft lived only in memory once its notice was tapped | Each target has one draft-notice identifier (`noticeID`): the tapped reply notice's own, else a new `sms-reply-<id>-<nonce>`. At the background the shown sheet's text (its composer, or the draft shown as text), if not empty, is posted under it (`LocalNotifier.repostReply(identifier:…)`: no category, the ids-only user info with the reply class; a received SMS's typed text as "Not sent", since nothing was sent). It is removed (`removeReply`: pending and delivered) when the scene is active again with that sheet still shown (`CompanionLinkService.sceneBecameActive` → `PhoneCenter.sceneBecameActive`), when the text becomes empty (sent), and when the sheet closes. A tap on that notice while its target is still queued only brings the sheet back (no second target). Unshown and evicted targets' drafts also go under their `noticeID` (posting again replaces) | `PhoneCenter.sceneEnteredBackground` / `sceneBecameActive` / `threadTyped` / `threadSheetClosed` / `postThreadAgain`; `LocalNotifier.swift`; `NoticeActions.swift` passes `request.identifier` (`SmsNoticeTap.identifierKey`); `CompanionLinkService.swift` | compile-only |
| 4 (design, decided) | A "Not confirmed" draft sat in a composer, inviting a resend of a text that may have gone out | The reply notice's user info carries its class (`sc_reply`: `not_sent` / `unconfirmed`; a reply notice without it, from an earlier build, reads as `unconfirmed`; a damaged word gives no route). `threadOpen` returns `.unconfirmed` before anything else for a not-confirmed route: the draft as selectable text with the note `messages.open_thread.unconfirmed` (en, fa draft: it may already have been sent, check the conversation, a resend is a new message), like `.unmatched`. A "Not sent" draft keeps the exact-sender composer | `NotificationRoutes.swift` (`SmsNoticeRoute.ReplyClass`, `reply(_:)`, `userInfo`, `parse`); `ThreadTargets.swift`; `LocalNotifier.addReply`; `MessagesView.swift` (`ThreadTargetView`) | `aNotConfirmedDraftNeverGoesIntoAComposer` (also with the exact sender held, with nothing held, and for a reply notice without the class), the user-info and parse tests (`sc_reply` set on reply routes only; damaged words `7`, `"sent"`, `"NOT_SENT"` give nil) |

**Decisions in round 4:**
1. **The class travels as one word in the user info** (no text, number or name), not read back from the title, so a
   language change or an empty title cannot turn a "Not confirmed" draft into a composer.
2. **The "every target is shown" branch** of `add` is unreachable while the capacity is 4 and one sheet shows at a
   time; it is kept as the rule asks (the new tap's draft is posted) and is not tested.
3. **A "Not confirmed" sheet's draft is posted at the background too** (its text is not empty), under its own class,
   so it never lives only in memory either.
4. **Round 3's decision 3 is reversed:** a shown sheet's text no longer lives only in the view while the app is in the
   background.

### 11.2 Mutation entries (round 4)

- **New:**
  - NR22 (item 1): a full queue evicts the head (the sheet on screen) instead of the oldest target not shown;
  - NR23 (item 4): a "Not confirmed" draft goes to the exact-sender composer.
- **Checks:** every `from` of NR17, NR18, NR22 and NR23 occurs on exactly one line of its file, read the way the smoke
  reads it (the array sourced, each entry split with `IFS='|' read`, `grep -cF`): 1 each; `bash -n` is OK; 926
  entries, no duplicate id.
- **How each was shown caught:** as in §10.2 (committed first; applied by hand as the exact `from` → `to`; the filter
  `NotificationRoutesTests|ReplyPlanTests|NoticeKeyFileTests|ThreadTargetsTests` run with `nice -n 15 swift test`;
  undone by hand). NR17 and NR18 were run again because `threadOpen` and `add` changed around them. After the last
  one, `git status --short` was empty and the filter passed 37/37 (exit 0).
- **Not run:** the full mutation smoke.

| Id | Mutation | Run (exit) | Failing tests |
|---|---|---|---|
| **NR22** | `targets.firstIndex(where: { $0.id != shown })` → `targets.indices.first` | exit 1, 5 issues | `aFullQueueNeverEvictsTheSheetOnScreen` |
| **NR23** | the `.unconfirmed` line of `threadOpen` removed | exit 1, 3 issues | `aNotConfirmedDraftNeverGoesIntoAComposer` |
| NR18 (again) | `targets.append(target)` → `targets = [target]` | exit 1, 13 issues | `aSecondTapNeverReplacesAWaitingDraft`, `theQueueIsBoundedAndHandsTheOldestBack`, `unshownTargetsLeaveAtTheBackgroundAndUnpairClearsAll`, `aFullQueueNeverEvictsTheSheetOnScreen` |
| NR17 (again) | `.unmatched` → the held conversation's newest address | exit 1, 3 issues | `aTappedDraftGoesToExactlyTheSenderNeverToALookAlike` |

### 11.3 Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `cd apps/ios && nice -n 15 swift test --filter 'NotificationRoutesTests\|ReplyPlanTests\|NoticeKeyFileTests\|ThreadTargetsTests'` | **37 tests in 4 suites passed, exit 0** (13 + 15 + 3 + 6) |
| 2 | `nice -n 15 swift test` (whole package), on the content of 4a740df (c266b1b changes App code only) | **exit 0**. Test runs: **284** tests in 26 suites, **288** in 28 (SimCompanionPhone), **76** in 11, **32** in 2, **27** in 1, all passed: **707** tests |
| 3 | `nice -n 15 swiftc -parse` on each changed App file (`PhoneCenter`, `CompanionLinkService`, `LocalNotifier`, `MessagesView`, `NoticeActions`; `PhoneCenter` again at c266b1b) | exit 0 each (syntax only) |
| 4 | the `Localizable.strings` key sets, en vs fa | 200 keys each, the same set, no duplicate |
| 5 | `bash -n scripts/mutation-smoke.sh`; the entry checks; the hand-applied mutants | §11.2 |
| 6 | `git push -u origin claude/nf2-reply` (3bf41a4..4a740df, then 4a740df..c266b1b); branch CI `gh run view 47824593346` | run **47824593346 (c266b1b): success, 3/3 jobs**. Host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session): **success**. Android debug build, unit tests, lint: **success**. iOS job: **success**. Swift package tests on macOS: the step succeeded; its downloaded log shows 68 suites started, no failure mark, and the round-4 tests `aFullQueueNeverEvictsTheSheetOnScreen` and `aNotConfirmedDraftNeverGoesIntoAComposer` passed, but it holds no final summary line (the log as downloaded is incomplete: 1249 starts, 445 pass lines), so no total is quoted. `xcodebuild … -configuration Debug -destination "generic/platform=iOS Simulator"`: **BUILD SUCCEEDED** (compiles the round-4 App glue: the reply class, the draft-notice id, the sheet's own reports and the close settlement). The opt-in Contact Provider simulator build: **BUILD SUCCEEDED**. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning or error in an NF-2 file. The run of the first push, 47824103794 (4a740df), was cancelled as superseded by c266b1b; docs-only pushes start no run |

### 11.4 Still open after round 4

- **Device:** everything in §6, §9.4 and §10.4. Round 4 adds these device checks:
  - a fifth tap while a thread sheet is shown: that sheet stays, and the oldest waiting draft comes back as a notice;
  - a tap while a Forward opened from a thread sheet has text: nothing closes, and the thread opens after both close;
  - text typed in a thread sheet, the app sent to the background: a draft notice appears; back in front it is gone;
    the app ended by iOS in the background: a tap on that notice brings the draft back;
  - a "Not confirmed" tap: the draft as text, no composer.
- **[I] SwiftUI:** the order of a swipe's binding write and the content's `onDisappear` (both orders are handled);
  whether a child sheet over the thread sheet ends its content's appearance (if it does, the target stays and the
  thread sheet's own held-input registration is dropped until it appears again, as in round 3); that `onAppear` means
  shown.
- **[I] iOS:** that `center.add` called at the scene's background phase reaches Notification Center before the app is
  suspended (no background task is taken for it); a removal by identifier while the add is still in flight.
- **Not covered:** a target whose sheet is shown holds its draft notice's identifier only in memory; if iOS ends the
  app, the posted notice is the one copy (by design).
- **App code** is compiled by the CI's Debug simulator build only; Release is not compiled by CI.

## 12. Owner decision D27 (2026-12-07): reply from the Lock Screen is a setting

**The answer to Q1** (given in Persian, as relayed by the coordinator): put it in the app's settings, off by default,
and warn the person when they turn it on. The coordinator records it as **D27** in `docs/DECISIONS.md`.

Built in two code commits (f28870b pure part and tests, 8b24917 App glue), one mutation commit (baa20a1) and this docs
commit:

| Part | What | Where | Tests (host) |
|---|---|---|---|
| The default and the mapping | `NotificationRoutes.lockScreenReplyDefault = false` is the one place of the default. `replyActionOptions(lockScreenReply:)`: off → `[.authenticationRequired]`, on → `[]`. `replyNotificationOptions(lockScreenReply:)` gives the same as `UNNotificationActionOptions`. The constant `replyRequiresUnlock` is gone | `NotificationRoutes.swift` | `theReplyNeedsAnUnlockUnlessThePersonTurnedLockScreenReplyOn` (renamed from `theReplyNeedsAnUnlockUntilTheOwnerAnswers`): the default is off; the mapping both ways; the stored value; a value that is not a Bool reads off; the iOS options both ways where `UserNotifications` exists (the macOS CI job) |
| The setting | `IntegrationSettings.lockScreenReply`, stored as a Bool under `sc_nf2_lock_screen_reply_v1`, next to the D22 switches in the same `UserDefaults` store that `PhoneCenter` uses as `integrations` | `IntegrationSettings.swift` | the same test; `theKeysAreNewAndDistinct` includes the new key |
| The category | `NoticeSetup.register()` (launch) reads the stored value and calls `registerCategories(lockScreenReply:)`. Before the first unlock nothing can be read, so the setting reads off and an unlock is asked for (the safe side). `PhoneCenter.followLockScreenReply()` sets the category again whenever the value it reads changes. It runs at the same moments as the D22 switches: `PhoneCenter`'s start, protected data becoming available, each session change, and the toggle. Log: `NOTIFY lock_screen_reply=<bool>` | `NoticeActions.swift`, `PhoneCenter.swift` | compile-only |
| The toggle | "Reply from the Lock Screen without unlocking", in `PhoneView`'s menu next to the D22 switches. Turning it on first shows the alert "Reply without unlocking?" with the message "Anyone holding your locked iPhone could then send texts from your Android phone's SIM by replying to a notification. Turn this on only if you accept that." and the buttons **Turn On** (destructive) and **Cancel**. Only Turn On switches it on; Cancel leaves it off. Turning it off needs no alert. The item's second line states the current behaviour: off, "iOS asks you to unlock this iPhone before a reply from a text notification is sent"; on, "a reply from a text notification is sent even while this iPhone is locked". Strings in en, with fa marked as a DRAFT for native review (DECISIONS D21 (4)) | `PhoneView.swift`, `Localizable.strings` | compile-only |

**The Unpair rule followed:** switches 1 and 2's rule. They are a preference of this iPhone, kept until the person
changes them or deletes the app (PRIVACY_DATA_MAP C3), and Unpair does not touch them. Switch 3 is turned off at
Unpair, but only because it exports the Android phone's contacts into the iPhone's Contacts app (C23). This setting
holds no data, so Unpair leaves it as it is.

**Mutation entries:**
- **NR1** now targets the default: `public static let lockScreenReplyDefault = false` → `= true`. Result: exit 1,
  6 issues, `theReplyNeedsAnUnlockUnlessThePersonTurnedLockScreenReplyOn`.
- **NR24** (new) targets the mapping: `lockScreenReply ? [] : [.authenticationRequired]` → `[]`. Result: exit 1,
  3 issues, the same test.
- Each `from` occurs once. Every entry on `NotificationRoutes.swift`, `IntegrationSettings.swift`,
  `ThreadTargets.swift` and `NoticeKeyFile.swift` was checked the smoke's way: 1 each.
- 927 entries, no duplicate id; `bash -n` is OK.
- Both mutants were applied by hand after the commit, run with the filter
  `NotificationRoutesTests|ReplyPlanTests|NoticeKeyFileTests|ThreadTargetsTests|IntegrationSettingsTests`, and undone
  by hand. Afterwards `git status --short` was empty and the filter passed 47/47.

**Commands and real results (2026-12-07, Linux cloud container):**

| # | Command | Result |
|---|---|---|
| 1 | `nice -n 15 swift test --filter 'NotificationRoutesTests\|ReplyPlanTests\|NoticeKeyFileTests\|ThreadTargetsTests'` (and with `\|IntegrationSettingsTests`) | 37 tests in 4 suites passed, exit 0 (47 in 5 with the settings suite) |
| 2 | `nice -n 15 swift test` (whole package) | exit 0: 284 + 288 + 76 + 32 + 27 = **707** tests passed |
| 3 | `nice -n 15 swiftc -parse` on `PhoneCenter`, `PhoneView`, `NoticeActions` | exit 0 each (syntax only) |
| 4 | the `Localizable.strings` key sets, en vs fa | 207 keys each, the same set, no duplicate |
| 5 | `git push -u origin claude/nf2-reply` (1722f9d..baa20a1); branch CI `gh run view 47833159347` | run **47833159347 (baa20a1): success, 3/3 jobs**. Host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session): **success**. Android debug build, unit tests, lint: **success**. iOS job: **success**. Swift package tests on macOS: **707 tests in 68 suites passed**, among them `theReplyNeedsAnUnlockUnlessThePersonTurnedLockScreenReplyOn` with its `UNNotificationActionOptions` checks, which only build where `UserNotifications` exists. `xcodebuild … -configuration Debug -destination "generic/platform=iOS Simulator"`: **BUILD SUCCEEDED** (compiles the D27 toggle, alert and category code). The opt-in Contact Provider simulator build: **BUILD SUCCEEDED**. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning or error in an NF-2 file. No earlier D27 run to cancel: the three commits went in one push |

**Still open:**
- **[I] iOS, device check:** whether a new Reply option (an unlock asked for or not) applies to notices that were
  already delivered, or only to notices posted after `setNotificationCategories`. To check: post a notice, change the
  setting, then reply from the Lock Screen to the earlier notice.
- **[I] SwiftUI:** whether the menu shows the toggle's second line as a subtitle, as it does for a menu button. This is
  a simulator or device check.
- **Device:** with the setting off, a Lock Screen reply asks for the unlock. With it on, the reply runs while locked.
  Turning it on shows the warning, and Cancel leaves it off.
- **Not built here:** the product's Settings row (UI branch). The development toggle is in the phone screen's menu.
