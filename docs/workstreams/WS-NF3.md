# WS-NF3: Read state on the iPhone and the app icon badge (NATIVE-FEEL NF-3)

- **Branch:** `claude/nf3-read-badge`, from `main` 0eac33d. Not merged into `main` (the task's rule). **Rules:**
  `docs/workstreams/README.md`.
- **Task:** NF-3 of `docs/product/NATIVE-FEEL.md` (rows D2 and E5): an iPhone-side read mark per conversation (gateway
  ids only); the app icon badge = unread received texts + unseen missed calls (`setBadgeCount`); opening a thread or
  the missed-calls list clears its count and removes its delivered notifications; a text marked read on the Android
  phone does the same; Unpair and a new pairing set the badge to 0 and delete the read marks. Android's own read state
  (NF-14) is out of scope: nothing under `apps/android` changed.
- **Session:** cloud container (Linux x86_64), 2026-12-07, Swift 6.3.3 (`/root/swift-6.3.3`, the pinned version). No
  Mac, no phones, no SIM. Nothing was installed or run on a device.
- **Status words:**
  - **Pure part** (`apps/ios/Sources/SimCompanionPhone/ReadState.swift`, the wiring in `ConversationStore.swift`):
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; 18 tests in 2 suites; mutation entries
    NB1–NB38, each shown caught by hand, §6).
  - **App glue** (`apps/ios/App/SimCompanion/**`): **IMPLEMENTED**, debug builds only (`PhoneCenter` exists only in
    debug builds; a Release build shows the diagnostics screen and sets no badge), and **BUILD_VERIFIED by the branch
    CI's iOS simulator build** (§7). Here on Linux each changed App file was only checked with `swiftc -parse`. Never
    run.
  - **Nothing is DEVICE_VERIFIED.** The device test plan is in §8.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Read marks | `ReadMarks` (pure) | Per Android conversation (the gateway's `thread_id`, which `WireMapping.sms` fills with Android's provider thread id) the highest gateway SMS id read on this iPhone: every text of that conversation up to it is read here, as Android's own "mark read up to an id" works. Plus the `call_ref`s of missed calls not seen here, oldest first. Bounds: 1 000 conversations (the lowest mark goes first), 50 missed calls (as the store keeps 50). A mark is only ever raised |
| Stored marks | `ReadMarksFile` (pure, Foundation) | One file `sc-read-marks-v1` in Application Support, JSON `{"v":1,"threads":[{"t":…,"to":…}],"calls":["<hex>"]}`: gateway ids only, no number, text, name or time. As `SmsNoticeMarkFile` and `NoticeKeyFile`: atomic write, `completeFileProtectionUntilFirstUserAuthentication` (iOS), `isExcludedFromBackup` set after every write (file deleted if that fails). Empty marks delete the file. A damaged file, another version, a file beyond the bounds or bad hex reads as no marks (the next write replaces it). A file that is there but cannot be read (before the first unlock) is **never** replaced: the marks made meanwhile wait in memory and are merged when it can be read (NB17–NB19) |
| Read state | `ReadState` (pure, final class), held by `ConversationStore.readState` | Unread = the store's own notion (a received inbox text the Android phone has not marked read) less what was read here. `refresh(_:visible:missedListOpened:)` reads the conversations on screen, sees the missed calls when the list was opened, and returns the counts, the texts read since the last refresh (here or by the Android read flag: their notices go), how many missed calls were seen, and the badge to set (nil: leave it). In memory only: texts with `thread_id` 0 read here, texts that came in late (below), what the last refresh counted, the badge set last |
| Badge arithmetic | `BadgeCounts` | `unreadTexts` and `unseenMissedCalls`, each clamped at 0; `badge` is their sum (`Int.max` on overflow). Each gateway id and each `call_ref` once. Also what the UI shell's tab badges can show (§9) |
| When the badge is set | `ReadState.textsCountable`, `textsSettled`; `PhoneCenter.followTextsSettled` | Only once both are known: the stored marks (the file can be read) and the texts, i.e. the session of the stored pairing is up with the Android phone's status and its SMS cursor sync has no page left (`needsSync` without `.sms`), has reached the session's page cap, or is not served. Until then iOS keeps the badge it showed (after a relaunch the store starts empty: a badge from an empty store would be wrong). Then the badge is set only when its value changed |
| Which notices go | `ReadNotices` (pure); `LocalNotifier.removeTexts`, `removeDelivered(kind:_:)` | A text read: `sms-<id>`. A thread opened: the delivered text notices in its notification thread (`sms-c-<token>`, NF-2; also of texts not held now) and those of its held texts posted in the shared thread. The missed-calls list opened: every `missed-…`. Once the texts can be counted, and when the last unread text is read: the notices of held texts the Android phone marked read, and the summary `sms-more-…` once none is unread. **Never** a draft (`sms-reply-…`, NF-2), a call notice or a test notice |
| App glue | `PhoneCenter` (debug), `LocalNotifier`, `ThreadView` and `RecentsList` | `ThreadView.onAppear/onDisappear` → `threadAppeared/threadDisappeared(conversationID)` (a count per conversation: the list's thread and a tapped notice's sheet may both show one); `RecentsList.onAppear/onDisappear` → `recentsAppeared/recentsDisappeared`. Only with the app in front (`applicationState == .active`) does a screen count; `sceneBecameActive` counts the screens on display as opened again. `PhoneCenter.observe` lets the read state follow each SMS page, SMS event and missed call before posting the store's notices; a text read as it came in (its thread on screen, the app in front) is not posted. `PhoneCenter.clear()` sets the badge to 0 |
| Store wiring | `ConversationStore` | `init(noticeMarks:readMarks:nowMs:)`; `Conversation.unread` leaves out texts read here; a new `missed_call` is noted unseen; `badgeCounts`, `refreshReadState`, `receivedIDs(conversation:)`, `readOnAndroid(_:)`, `receivedRead(_:)`, `noticed(_:)`; `clear()` clears the read state and deletes the file; `CURSOR_INVALID` for SMS drops the texts' marks |

## 2. Design choices

1. **The marks persist** (C26). The Android phone's read flag does not change when a text is read on the iPhone
   (until NF-14). Without stored marks every text read here would count unread again after a relaunch, and its notice
   would be swept back into the count. The store's `missedCalls` are memory only, so unseen missed calls would also
   drop out of the badge at a relaunch while their notices stay. What is kept is the smallest thing that survives:
   gateway ids, no times.
2. **One mark per Android conversation, up to an id.** The gateway's `thread_id` is Android's conversation id, so
   one number per conversation covers its history, rows brought later by a page or "Load older" included. The
   iPhone's own conversation id (`PhoneFormat.matchKey`, the last ten digits) is the number and is never stored. A text
   with `thread_id` 0 (no conversation) is read in memory only.
3. **A text that comes in late stays unread.** A text new to this iPhone (the store notices it now: never held or
   notified before) whose id a mark already covers (its event was lost and it came back below a text read here) stays
   unread until its conversation is read again (`ReadState.arrived`, memory only, NB32–NB34).
4. **A history reset drops the texts' marks.** The SMS sync's `CURSOR_INVALID` (unknown, expired, history deleted,
   store reset) may mean other rows under the same ids; the texts' marks go, as the SMS notice mark does (C7). Texts
   read here before may then count unread again: the safe side, never a new text counted read. The unseen missed calls
   stay (`call_ref` is random). Also when it comes before the stored file can be read (NB37, NB38).
5. **Opening a thread** = `ThreadView` appears with the app in front, or is on screen when the app comes to the front.
   While it stays on screen with the app in front, texts arriving in it are read and get no notice (as in Messages).
6. **Opening the missed-calls list** = the development Recents list (`RecentsList`, All or Missed) appears with the
   app in front, or is on screen when the app comes to the front. A missed call reported while it stays on screen
   counts, and keeps its notice, until it is opened again: the call log row may come later than the `missed_call`, so
   the person may not have seen it in the list (D1 unchanged).
7. **The badge counts what the in-app dots count.** History that is unread on the Android phone counts too, also rows
   older than the pairing that the first 90-day sync brings (owner question 1, §9).
8. **Logs carry counts and classes only:** `NOTIFY badge count=N ok=…`, `NOTIFY removed kind=sms_read count=N`,
   `NOTIFY removed kind=missed_call count=N`, `NOTIFY not posted kind=sms reason=read count=N`,
   `PHONE read state settled unread_texts=N unseen_missed=N`, `PHONE missed calls seen count=N`. Never a number, a
   name, a text or an id.
9. **Badge authorization is not asked again.** The existing request (`.alert, .sound, .badge`, when the phone,
   messages or USSD screen opens, never at launch, C14) covers it. Without it iOS shows no badge.
10. **No "Mark as read" notification action** (as in NF-2): reading follows opening the thread only (owner question 2).
11. **No new strings, no change to `SimCompanionApp` or `LinkSessionView`** (the dev-UI contract, §10).

### Known edges (documented, not handled)
- A gateway id reused after the newest row of a conversation was deleted while this iPhone was away: the new row is
  covered by the old mark and counts read. Android's provider normally does not reuse a deleted row's id [I].
- A text that came in late (design 3) counts read again after a relaunch (the exception is memory only); its notice
  stays.
- More than 1 000 SMS in the 90-day window: the session's page cap ends the sync early, so the badge counts the rows
  held then; the rest count as the sync or "Load older" brings them.
- An SMS sync refused in a session (e.g. a permission error) never ends: no badge is set in that session; the badge
  iOS showed stays.
- The marks are not deleted when only the gateway unpairs (as C7, RC14).

## 3. Goals → code → tests

| Goal | Code | Tests (host, `ReadStateTests.swift`) |
|---|---|---|
| Badge = unread received texts + unseen missed calls, never negative, each id once | `BadgeCounts`, `ReadState.counts`, `ReadMarks.addUnseenCall`, `ConversationStore.badgeCounts` | `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeIsNeverNegative`, `duplicatesAreCountedOnce` |
| Opening a thread clears that thread's count; on screen it reads texts as they arrive | `ReadState.read(conversation:in:)`, `refresh` | `openingAThreadClearsThatThreadOnly`, `aThreadOnScreenReadsTextsAsTheyArrive`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| Opening the missed list sees every missed call | `ReadState.missedCallsSeen`, `refresh(missedListOpened:)` | `openingTheMissedListSeesEveryMissedCall` |
| The Android read flag clears the same way (page and CHANGED event) | `ReadState.isUnread`, `refresh` (`read`) | `aTextReadOnTheAndroidPhoneClearsTheSameWay` |
| A history reset drops the texts' marks, not the missed calls | `ReadState.textsReset`, `ConversationStore` (`CURSOR_INVALID`) | `aSyncThatCannotResumeForgetsTheTextsMarksButNotTheMissedCalls` |
| The badge waits until the texts can be counted, then is set only when it changed | `ReadState.textsCountable`, `textsSettled`, `badge` | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded` |
| Unpair and a new pairing: marks deleted, badge 0, the next pairing's badge waits | `ReadState.clear`, `ConversationStore.clear` | `unpairClearsTheMarksAndTheBadgeIsZero` |
| The marks survive a relaunch; gateway ids only | `ReadMarksFile` | `theMarksSurviveARelaunch` (also asserts the file holds no number or text), `theFileRoundTripsWithinItsBounds` |
| A file that cannot be read is never replaced; marks made meanwhile are merged | `ReadMarksFile.load`, `ReadState.prepare`, `save` | `aFileThatCannotBeReadIsNeverReplaced` (a directory in the file's place, as `NoticeKeyFileTests`; and the memory store) |
| Which notices go | `ReadNotices` | `openingAThreadRemovesItsTextNoticesOnly`, `openingTheMissedListRemovesTheMissedCallNotices`, `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` (suite `ReadNoticesTests`) |
| App glue: screens, badge, removal, no notice for a text read as it came | `PhoneCenter`, `LocalNotifier`, `ThreadView`, `RecentsList` | compile only (CI's simulator build); device plan §8 |

Two suites, `ReadStateTests` (15 tests) and `ReadNoticesTests` (3 tests), with the fictional numbers +15550100042 and
+15550100077, invented texts and made-up ids only.

## 4. Files

- New: `apps/ios/Sources/SimCompanionPhone/ReadState.swift`, `apps/ios/Tests/SimCompanionPhoneTests/ReadStateTests.swift`,
  this file.
- Changed (Swift): `apps/ios/Sources/SimCompanionPhone/ConversationStore.swift`,
  `apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift` (a comment only),
  `apps/ios/App/SimCompanion/Calls/PhoneCenter.swift`, `apps/ios/App/SimCompanion/Messages/LocalNotifier.swift`,
  `apps/ios/App/SimCompanion/Messages/NoticeActions.swift` (a comment only),
  `apps/ios/App/SimCompanion/Messages/MessagesView.swift` (2 lines), `apps/ios/App/SimCompanion/Calls/PhoneView.swift`
  (2 lines).
- Changed (other): `scripts/mutation-smoke.sh` (NB1–NB38), `docs/PRIVACY_DATA_MAP.md`, `docs/product/NATIVE-FEEL.md`.

## 5. Privacy

- **New row C26** (`docs/PRIVACY_DATA_MAP.md`): the read-marks file, gateway ids only, deleted at Unpair and at a new
  pairing; the storage inventory lists it.
- **C14:** the badge is a count; the notices that NF-3 removes; no notice for a text read as it came in; the new log
  lines (counts only).
- **RC2:** Unpair and a new pairing set the badge to 0 and delete the marks.
- The badge itself shows a number on the Home Screen to anyone who sees the iPhone; it carries no name or text.

## 6. Mutation entries (`scripts/mutation-smoke.sh`, suite `swift_suite`)

All are on the pure part and the store: the App glue cannot run on Linux.
- **How each was checked** (`<scratch>/mutrun/run-nb.sh`):
  - a clean clone of the branch (`git clone --branch claude/nf3-read-badge`), built once;
  - it reads the `MUTATIONS` array from the script itself and takes the `NB` entries;
  - it applies each mutant with a literal replace (`str.replace(FROM, TO, 1)` after checking one occurrence, as the
    script does);
  - `swift build --build-tests`, then `swift test --skip-build --filter 'ReadStateTests|ReadNoticesTests'` in
    `apps/ios`;
  - it restores the file from a copy.
- `bash <scratch>/mut-targets.sh <clone>` (each entry's `from` exactly once in its file): `entries 965, bad 0`.
- **Not run:** the full mutation smoke (as the task says).

| Id | Mutation | Clone | Run (exit) | Failing tests |
|---|---|---|---|---|
| NB1 | the badge adds 0 instead of the missed calls | b98a26d | exit 1, 11 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesEveryMissedCall`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB2 | the clamp at 0 removed (a negative count) | b98a26d | exit 1, 2 issues | `theBadgeIsNeverNegative` |
| NB3 | a missed call already unseen added again | b98a26d | exit 1, 1 issue | `duplicatesAreCountedOnce` |
| NB4 | the conversations on screen not read | b98a26d | exit 1, 18 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadClearsThatThreadOnly`, `theMarksSurviveARelaunch` |
| NB5 | a mark covers every text of its conversation, later ones too | b98a26d | exit 1, 3 issues | `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadClearsThatThreadOnly` |
| NB6 | texts read since the last refresh not reported (their notices would stay) | b98a26d | exit 1, 4 issues | `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly` |
| NB7 | the Android read flag ignored | b98a26d | exit 1, 18 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesEveryMissedCall`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges` |
| NB8 | opening the missed list sees nothing | b98a26d | exit 1, 2 issues | `openingTheMissedListSeesEveryMissedCall` |
| NB9 | the seen missed calls kept | b98a26d | exit 1, 3 issues | `openingTheMissedListSeesEveryMissedCall` |
| NB10 | a text without a conversation id never read here | b98a26d | exit 1, 2 issues | `aThreadOnScreenReadsTextsAsTheyArrive` |
| NB11 | the store's `clear()` keeps the read state and the file | b98a26d | exit 1, 6 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB12 | `clear()` keeps the texts counted (the next pairing's badge at once) | b98a26d | exit 1, 3 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB13 | the badge set before the texts can be counted | b98a26d | exit 1, 4 issues | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB14 | the badge set again when unchanged | b98a26d | exit 1, 2 issues | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB15 | texts countable without a session or the phone's status | b98a26d | exit 1, 1 issue | `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded` |
| NB16 | the missed calls not written to the file | b98a26d | exit 1, 6 issues | `aFileThatCannotBeReadIsNeverReplaced`, `theFileRoundTripsWithinItsBounds`, `theMarksSurviveARelaunch` |
| NB17 | a file that cannot be read taken as none (and so replaced) | b98a26d | exit 1, 6 issues | `aFileThatCannotBeReadIsNeverReplaced` |
| NB18 | a write while the file cannot be read | b98a26d | exit 1, 7 issues | `aFileThatCannotBeReadIsNeverReplaced` |
| NB19 | the marks made while the file could not be read not merged | 9c755d0 | exit 1, 2 issues | `aFileThatCannotBeReadIsNeverReplaced` |
| NB20 | a mark lowered | b98a26d | exit 1, 1 issue | `theFileRoundTripsWithinItsBounds` |
| NB21 | no bound on the conversations | b98a26d | exit 1, 2 issues | `theFileRoundTripsWithinItsBounds` |
| NB22 | a file beyond its bounds read | b98a26d | exit 1, 1 issue | `theFileRoundTripsWithinItsBounds` |
| NB23 | any notice kind taken for a text (a draft removed) | b98a26d | exit 1, 2 issues | `openingAThreadRemovesItsTextNoticesOnly` |
| NB24 | the conversation's own notification thread not matched | b98a26d | exit 1, 1 issue | `openingAThreadRemovesItsTextNoticesOnly` |
| NB25 | its held texts in the shared thread not matched | b98a26d | exit 1, 2 issues | `openingAThreadRemovesItsTextNoticesOnly` |
| NB26 | the shared thread taken for a conversation without a token | b98a26d | exit 1, 1 issue | `openingAThreadRemovesItsTextNoticesOnly` |
| NB27 | the missed-call notices kept | b98a26d | exit 1, 1 issue | `openingTheMissedListRemovesTheMissedCallNotices` |
| NB28 | the sweep removes unread texts' notices | b98a26d | exit 1, 2 issues | `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB29 | the summary swept while texts are unread | b98a26d | exit 1, 2 issues | `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB30 | a new missed call never counted | b98a26d | exit 1, 17 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesEveryMissedCall`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theMarksSurviveARelaunch` |
| NB31 | the conversations list ignores what was read here | b98a26d | exit 1, 4 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly`, `theMarksSurviveARelaunch` |
| NB32 | a text that came in late counted read | b98a26d | exit 1, 3 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB33 | a late text stays unread after its thread is read again | b98a26d | exit 1, 1 issue | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB34 | the store does not report the texts it noticed | b98a26d | exit 1, 3 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB35 | a sent text among a conversation's received ids | b98a26d | exit 1, 1 issue | `openingAThreadClearsThatThreadOnly` |
| NB36 | a sent text taken as read on the Android phone | b98a26d | exit 1, 1 issue | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB37 | `CURSOR_INVALID` keeps the texts' marks | 9c755d0 | exit 1, 2 issues | `aSyncThatCannotResumeForgetsTheTextsMarksButNotTheMissedCalls` |
| NB38 | a reset before the file could be read keeps the stored texts' marks | 9c755d0 | exit 1, 2 issues | `aSyncThatCannotResumeForgetsTheTextsMarksButNotTheMissedCalls` |

- **Result:** every mutant compiled and failed the tests named; each file was restored from its copy (the clone was
  clean afterwards). NB1–NB36 ran at b98a26d (unmutated: 17 tests in 2 suites passed); NB19 (its text changed),
  NB37 and NB38 ran again at 9c755d0 (unmutated: 18 tests in 2 suites passed). NB19's first run, at b98a26d with the
  earlier text `let all = stored.merged(with: marks)`, was also caught (`aFileThatCannotBeReadIsNeverReplaced`).

## 7. Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `git clone /home/user/sim-companion <scratch>/nf3`, `git remote set-url origin https://github.com/pc30cc/Simist.git`, `git fetch origin`, `git checkout -b claude/nf3-read-badge origin/main` | branch at 0eac33d |
| 2 | `cd apps/ios && nice -n 10 swift test --filter 'ReadStateTests\|ReadNoticesTests'`, first runs | build errors in the tests only, fixed: `ReadState.Refresh`'s initializer was internal (made public), mutating calls inside `#expect` (moved before it). Then `✔ Test run with 16 tests in 2 suites passed`; at the head `✔ Test run with 18 tests in 2 suites passed` |
| 3 | `nice -n 10 swift test` (whole package) | 09ea4de: `✔ Test run with 723 tests in 70 suites passed`; bd6980f: `✔ Test run with 724 tests in 70 suites passed`; the head's code (9c755d0): `✔ Test run with 725 tests in 70 suites passed`. No compiler warning in the new or changed files |
| 4 | `swiftc -parse` on each changed App file (`PhoneCenter.swift`, `LocalNotifier.swift`, `MessagesView.swift`, `PhoneView.swift`, `NoticeActions.swift`) | exit 0 each (syntax only; no type check without the iOS SDK) |
| 5 | `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3` | syntax OK; `entries 965, bad 0` |
| 6 | `<scratch>/mutrun/run-nb.sh`, `<scratch>/mutrun/run-nb-extra.sh` (§6) | 38 of 38 caught |
| 7 | branch CI: `gh run list --branch claude/nf3-read-badge`, `gh run view <id>`, `gh run view --job <id> --log` | run 47863917794 (bd6980f) **cancelled** by hand, superseded by b98a26d (same App code). Run **47864421542 (b98a26d): success, 3/3 jobs**: host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session) **success**; Android debug build, unit tests, lint **success**; iOS job **success**: `✔ Test run with 724 tests in 70 suites passed` on macOS (so `ReadMarksFile`'s Darwin path with `isExcludedFromBackup` ran there), the Debug simulator build `** BUILD SUCCEEDED **` (compiles `PhoneCenter`, `LocalNotifier`, `MessagesView`, `PhoneView`), and the opt-in Contact Provider simulator build `** BUILD SUCCEEDED **`. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning in an NF-3 file (the job's 5 warnings: 2 in COpus C sources, 3 from `appintentsmetadataprocessor`). The App code has not changed since b98a26d; 9c755d0 changed the pure part only. The run of the commit that adds this record is reported in the hand-off to the coordinator (`gh run list --branch claude/nf3-read-badge`) |

## 8. What is not verified, and the device test plan

**Not verified:**
- **Nothing ran on a phone.** No badge was set and no notice was removed on a real iPhone.
- **App code was only compiled**, by the CI's Debug simulator build; Release is not compiled by CI, and Release has no
  `PhoneCenter`. Unverified at run time: `PhoneCenter`'s screen tracking, `followReadState`, `followTextsSettled`, the
  notice removal and `setBadge`.
- **Inferred API behaviour [I]:**
  - that `setBadgeCount` works with the app in the background (a Bluetooth relaunch, after a sync) [C N7 does not
    say];
  - that `getDeliveredNotifications` lists the notices of an earlier process with their `threadIdentifier`;
  - that `onAppear`/`onDisappear` of `ThreadView` and `RecentsList` follow pushes, pops, tab and page changes as
    assumed, and that `applicationState` is `.active` when `scenePhase` reports `.active`;
  - that a removal that races a notice still being added (`center.add` in flight) is harmless (a read text's notice
    could then stay).
- **The settle rule against a real link:** whether `needsSync` loses `.sms` at the end of every session's sync on the
  phones, and how long a relaunch shows the old badge.

**Device test with the owner** (NATIVE-FEEL NF-3), on a debug build, with badges allowed. Read the `NOTIFY badge` and
`PHONE read state` lines:
1. iPhone locked, the app in the background: three texts from the consenting line and one missed call. Expect three
   text notices and one missed-call notice, and the badge **4** once the session's sync has ended
   (`NOTIFY badge count=4`).
2. Unlock, open the app, open that conversation: the badge drops by three, its text notices go
   (`NOTIFY removed kind=sms_read count=…`). Open Recents: the badge is 0, the missed-call notice goes.
3. One more text, then open it on the **Android phone** (Messages there marks it read): after the next page or
   CHANGED event the badge drops by one and its notice goes on the iPhone.
4. One more text while its thread is on screen with the app in front: no notice, no badge change
   (`NOTIFY not posted kind=sms reason=read`).
5. Relaunch (iOS ends the app for memory, or a debug relaunch): the texts read in step 2 stay read; a missed call not
   seen stays counted; the badge is unchanged until the sync ends, then the same.
6. Unpair: the badge is 0 at once and the file `sc-read-marks-v1` is gone (container download from Xcode, or the log).
   Pair again: no badge until the new pairing's sync has ended.

## 9. Open questions for the owner, and work left to others

1. **Should texts unread on the Android phone before the pairing count?** Today the badge counts every received
   text unread on both phones that the sync holds, 90 days of history included: a phone with many unread texts gives a
   large badge at the first pairing. The alternative is to count only texts dated after the pairing's floor (C7).
2. **A "Mark as read" notification action?** Not added (NF-2 left it out for lack of read state). It would mark the
   conversation read up to that text without opening it.
3. **A missed call reported while Recents is on screen:** today it counts and keeps its notice until Recents is opened
   again (design 6). Should it count as seen at once?
- **Tab badges are deferred to the UI shell** (`claude/ws-u-ui`, D17): `ConversationStore.badgeCounts`
  (`BadgeCounts.unreadTexts` for Messages, `unseenMissedCalls` for Phone) gives the counts; the development screens
  get no tab badge.
- **Android's own read state** is NF-14 (`SmsProvider.markRead(threadId, upTo)` has the same shape as these marks).

## 10. Merge notes for the coordinator

- Not edited: `docs/TEST_RESULTS.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/DECISIONS.md`, `CLAUDE.md`, anything
  under `apps/android`.
- **Pinned dev-UI files changed** (the contract on `claude/ws-u-ui`, `tests/dev-ui-contract.json`; not on `main`):
  - `apps/ios/App/SimCompanion/Messages/MessagesView.swift`: two modifiers on `ThreadView` (`onAppear`,
    `onDisappear`);
  - `apps/ios/App/SimCompanion/Calls/PhoneView.swift`: two modifiers on `RecentsList` (`onAppear`, `onDisappear`).
  - At the merge with the UI branch their hashes need `--update-hash FILE --reason TEXT`. No string key, no change to
    `SimCompanionApp.swift`, `LinkSessionView.swift` or any other pinned file.
- Edited shared docs: `docs/product/NATIVE-FEEL.md` (D2 and E5 status cells, NF-3's status line) and
  `docs/PRIVACY_DATA_MAP.md` (C14 additions, the new row **C26**, the storage inventory, an RC2 sub-bullet).
- Mutation ids **NB1–NB38** are appended after NR24.
- `ConversationStore.init` gained a `readMarks:` parameter with a memory default: existing callers and tests are
  unchanged. `Conversation.unread` now leaves out texts read on this iPhone (with no marks it is the same as before).
