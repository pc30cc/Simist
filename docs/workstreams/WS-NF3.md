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
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; 33 tests in 3 suites; mutation entries
    NB1–NB67, each shown caught by hand, §6). Review rounds 1 and 2 fixed (§11, §12).
  - **App glue** (`apps/ios/App/SimCompanion/**`): **IMPLEMENTED**, debug builds only (`PhoneCenter` exists only in
    debug builds; a Release build shows the diagnostics screen and sets no badge), and **BUILD_VERIFIED by the branch
    CI's iOS simulator build** (§7). Here on Linux each changed App file was only checked with `swiftc -parse`. Never
    run.
  - **Nothing is DEVICE_VERIFIED.** The device test plan is in §8.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Read marks | `ReadMarks` (pure) | Per Android conversation (the gateway's `thread_id`, which `WireMapping.sms` fills with Android's provider thread id) a mark: the highest gateway SMS id held in that conversation, received or sent, when it was last read on this iPhone. Every text of that conversation up to it is read here, as Android's own "mark read up to an id" works. Plus the `call_ref`s of missed calls not seen here, oldest first. Bounds: 1 000 conversations (beyond it the one read longest ago goes, never the one just read: `order`, which the file keeps), 50 missed calls (as the store keeps 50). A mark is only ever raised |
| Stored marks | `ReadMarksFile` (pure, Foundation) | One file `sc-read-marks-v1` in Application Support, JSON `{"v":1,"threads":[{"t":…,"to":…}],"calls":["<hex>"]}` (the threads in the order read, longest ago first): gateway ids only, no number, text, name or time. As `SmsNoticeMarkFile` and `NoticeKeyFile`: atomic write, `completeFileProtectionUntilFirstUserAuthentication` (iOS), `isExcludedFromBackup` set after every write (file deleted if that fails). Empty marks delete the file. A damaged file, another version, a file beyond the bounds or bad hex reads as no marks (the next write replaces it). A file that is there but cannot be read (before the first unlock) is **never** replaced: the marks made meanwhile wait in memory and are merged when it can be read (NB17–NB19) |
| Read state | `ReadState` (pure, final class), held by `ConversationStore.readState` | Unread = the store's own notion (a received inbox text the Android phone has not marked read) less what was read here. `refresh(_:visible:missedListOpened:)` reads the conversations shown, sees the missed calls the list can show while it is shown (design 6), and returns the counts, the texts read since the last refresh (here or by the Android read flag: their notices go), the missed calls seen (their `call_ref`s: exactly their notices go), and the badge to set (nil: leave it). `replied(to:)`: a Reply sent reads its conversation up to the text replied to. Before the texts can be counted from (`textsKnown`), an open or a Reply reads the texts held only, in memory, and the conversation's mark rises once they can (`foldEarlyReads`, design 5). `arrived(_:)`: a text new to this iPhone, as the store decides (design 3). In memory only: texts with `thread_id` 0 or read before the texts were known (`readHere`), the conversations read then (`readEarly`), texts that came in late (below), which missed calls the list can show, what the last refresh counted, the badge set last |
| Badge arithmetic | `BadgeCounts` | `unreadTexts` and `unseenMissedCalls`, each clamped at 0; `badge` is their sum (`Int.max` on overflow). Each gateway id and each `call_ref` once. Also what the UI shell's tab badges can show (§9) |
| When the badge is set | `ReadState.textsCountable(_:)`, `textsSettled`, `badgeNotShown`; `PhoneCenter.followTextsSettled` | First only once both are known: the stored marks (the file can be read) and the texts, i.e. the session of the stored pairing is up with the Android phone's status and its SMS cursor sync has sent its last page (`needsSync` without `.sms`: a page without `has_more`) or is not served. Never at the session's page cap (a capped sync pages upward, so the newest texts are not held) and never after a refusal (the client keeps `.sms` and asks again). Until then iOS keeps the badge it showed (after a relaunch the store starts empty: a badge from an empty store would be wrong). Then the badge is set only when its value changed, and again after iOS reported an error (at the next refresh) or when badges are allowed (`LocalNotifier.onAuthorized`, at once) |
| Which notices go | `ReadNotices` (pure); `LocalNotifier.removeTexts`, `removeNotices(_:kind:)`, `removeDelivered(kind:_:)` | A text read: `sms-<id>`. A thread shown: the notices of its held texts, in whatever thread they were posted (also the shared one); never one of a text not held (review round 2: whether it is read is not known; the sweep removes it once it is held and read). Missed calls seen: exactly their `missed-<prefix>` notices (also one still pending), never one posted for a call not seen. Once the texts can be counted, and when the last unread text is read: the notices of held texts read (on the Android phone or here: `ConversationStore.receivedRead`), and the summary `sms-more-…` once none is unread. **Never** a draft (`sms-reply-…`, NF-2), a call notice or a test notice |
| Screens shown | `ShownScreens` (pure) | The threads on display (the messages list's, and a tapped notice's sheet's, NF-2) and the Recents list, a count each, and the rule for "covered": with `covering` sheets or dialogs open, the notice sheet's thread counts while nothing else is over it (`covering` ≤ 1, the sheet itself), the list's thread and the Recents list only while nothing is open (`covering` 0) and no notice sheet shows a thread |
| App glue | `PhoneCenter` (debug), `LocalNotifier`, `ThreadView` and `RecentsList` | `ThreadView.onAppear/onDisappear` → `threadAppeared/threadDisappeared(conversationID, inNoticeSheet: onText != nil)`; `RecentsList.onAppear/onDisappear` → `recentsAppeared/recentsDisappeared`. `PhoneCenter.shownNow()`: nothing with the app not in front (`applicationState != .active`); `covering` = the open sheets of these screens (`presentations`, `heldInput`: a composer, the USSD sheet, the call screen, the scanner, a tapped notice's sheet) + the Phone-app call's SIM choice + the call screen about to come up (`showCallScreen` with a call, `CallScreenPresenter`'s rule). `followReadState()` reads what is shown, removes the notices, sets the badge; it runs on each SMS page, SMS event, missed call and call-log page (before the store's notices are posted; then only what `ConversationStore.needsPosting` keeps is posted: a text read, a missed call seen or the summary with nothing unread is not, design 13), when a screen appears, a sheet or the SIM choice closes, the app comes to the front, a Reply is sent and badges are allowed. A thread shown again (reopened, uncovered, the app back in front) has its thread's notices removed again. Call log: a cursor request → `callLogRequested`, its last page → `callLogSynced`, `dataset_changed(CALL_LOG)` → `callLogChanged`, a new session → `sessionStarted`, no call log served → `noCallLog`. `PhoneCenter.clear()` sets the badge to 0 |
| Store wiring | `ConversationStore` | `init(noticeMarks:readMarks:nowMs:)`; `Conversation.unread` leaves out texts read here; a new `missed_call` is noted unseen; `badgeCounts`, `refreshReadState`, `receivedIDs(conversation:)`, `receivedRead(_:)`, `needsPosting(_:)`; the store tells the read state which texts are new to this iPhone (`arrived`, from its `sms_event` path and its recovery, design 3); `clear()` clears the read state and deletes the file; `CURSOR_INVALID` keeps the marks (design 4) |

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
3. **A text that comes in late stays unread.** A text new to this iPhone whose id a mark already covers (its event
   was lost and it came back below a text read here) stays unread until its conversation is read again
   (`ReadState.arrived`, memory only). The store decides what is new (review round 2): an `sms_event` of a text it does
   not hold, above the SMS notice mark's `syncedThrough` and not notified by an earlier process; and each text its
   recovery takes that it did not hold before the page, also one counted in the summary. A backlog event's text is new
   when its event comes: read in its thread, it stays read when the recovery takes it later, and its notice is not
   posted (NB32–NB34, NB47, NB57–NB59).
4. **`CURSOR_INVALID` keeps the marks** (review round 1, finding 10). The gateway sends it only when it cannot read
   the cursor (`CommandRouter.onSync`: `SyncCursor.decode` fails for another epoch or a damaged cursor); the SMS ids
   are Android's provider `_id`s and do not change with it, so a mark still names the same rows. Round 0 dropped the
   texts' marks there; that made texts read here count unread again for no reason. The SMS notice mark (C7) still goes
   (its own reasons, SN5).
5. **Opening a thread** = `ThreadView` shown with the app in front and nothing over it (`ShownScreens`): a sheet of
   these screens, the call screen, the Phone-app call's SIM choice; for the list's thread also a tapped notice's sheet
   with another conversation. While it stays shown, texts arriving in it are read and get no notice (as in Messages).
   It counts as opened again when it is shown again (reopened, uncovered, the app back in front). Its notices: those of
   the texts it holds. **Before the texts can be counted from** (review round 2; after a relaunch the sync pages up
   from the window's oldest row, and a tapped notice's row is fetched alone), an open or a Reply reads the texts held
   only, in memory; no mark rises. Once the texts are known, the mark of each conversation read meanwhile rises over
   its texts read in a row from the old mark (read here, on the Android phone, or sent), never over one still unread
   (a text never shown); the texts read here above it stay read in memory (`foldEarlyReads`, NB26, NB46, NB60–NB62).
6. **Seeing missed calls** = the development Recents list (`RecentsList`, All or Missed) shown with the app in front
   and nothing over it, **and only the calls the list can show** (review round 1, finding 1). Recents shows the
   store's call log, which after a relaunch is empty until the session's call-log sync brings it, and the
   `missed_call` comes from the call's end (`MissedCallTracker`), possibly before Android writes the call-log row. So
   a missed call is seen only once a call-log cursor sync that read its row has sent its last page: its row is written
   once the gateway's `dataset_changed(CALL_LOG)` came (its content observer, after the write), at a new session (its
   `dataset_changed` may have been lost with the session that ended; [I] the row is written within the seconds a
   session takes to come up), or at once for calls stored by an earlier process; the calls written when a cursor
   request goes out are listed when that sync's last page comes (the cursor pages upward, so a later page request
   reads them too). Until then they count, and keep their notices. A missed call reported while Recents stays shown
   is seen once its row is listed, and its notice goes. When the Android phone serves no call log, no list will show
   them: they are seen when Recents is shown (owner question 3).
7. **The badge counts what the in-app dots count.** History that is unread on the Android phone counts too, also rows
   older than the pairing that the first 90-day sync brings (owner question 1, §9).
8. **Logs carry counts and classes only:** `NOTIFY badge count=N ok=…`, `NOTIFY removed kind=sms_read count=N`,
   `NOTIFY removed kind=missed_call count=N`, `NOTIFY not posted kind=sms reason=read count=N`,
   `NOTIFY not posted kind=missed_call reason=seen count=N`,
   `NOTIFY not posted kind=sms_summary reason=none_unread count=N`,
   `PHONE read state settled unread_texts=N unseen_missed=N`, `PHONE missed calls seen count=N`. Never a number, a
   name, a text or an id.
9. **Badge authorization is not asked again.** The existing request (`.alert, .sound, .badge`, when the phone,
   messages or USSD screen opens, never at launch, C14) covers it. Without it iOS shows no badge. When it is granted
   (also each launch once allowed) the badge is set again at once; after an error from `setBadgeCount` it is set again
   at the next refresh, not at once (an error that stays would repeat it in a loop).
10. **No "Mark as read" notification action** (as in NF-2): reading follows opening the thread, or a Reply sent from
    the notice (review round 1, finding 9: the conversation is read up to the text replied to, as Messages does; a
    later text stays unread) (owner question 2).
11. **No new strings, no change to `SimCompanionApp` or `LinkSessionView`** (the dev-UI contract, §10).
12. **At the bound the conversation read longest ago goes** (review round 1, finding 3), never the one just read:
    reading a conversation, also without a new text, makes it the one read last; the file keeps that order. A read
    that changes nothing (already the one read last, mark unchanged) writes nothing. A change of the order alone (a
    conversation read again while the file could not be read) is written when the marks are merged (review round 2;
    `ReadMarks ==` compares the marks and calls only, as the tests compare them).
13. **Nothing is posted that no longer tells anything** (review round 2): `PhoneCenter.post` lets the read state
    follow the screens first, then posts only what `ConversationStore.needsPosting` keeps: a text not read (here or on
    the Android phone), a missed call not seen (with no call log served and Recents on screen it is seen as it comes
    in), a missed call without a reference, and the summary before the texts are known or while a text is unread.

### Known edges (documented, not handled)
- A gateway id reused after the newest row of a conversation was deleted while this iPhone was away: the new row is
  covered by the old mark and counts read. Android's provider normally does not reuse a deleted row's id [I].
- A text that came in late (design 3) counts read again after a relaunch (the exception is memory only); its notice
  stays.
- A backlog text read in its thread in one process and recovered by the next (the process ended before its session's
  sync took it) cannot be told from a text that came in late: it is flagged late, so its notice is posted again and it
  counts unread until its thread is read again (the safe side). Telling them apart would need the ids read here
  stored, not only the marks (review round 2, the relaunch variant of finding 2).
- A text read before the texts were known (design 5) is read in memory only: after a relaunch before the session's
  sync ended it counts unread again.
- A notice of a text the store does not hold (older than the sync's window, or deleted since) is not removed when its
  thread is opened, nor by the sweep: it stays until the person clears it.
- The summary's count is not recounted when texts it counts are read; it goes once none is unread (the sweep), and
  it is not posted when none is unread.
- More than 1 000 SMS in the 90-day window (20 pages of 50): the session's page cap stops the sync before its last
  page, so no badge is set in that session; the badge iOS showed stays. The cursor is kept in memory, so the next
  session (a reconnect) goes on from it and its sync can end; after a relaunch the window starts again.
- An SMS sync refused in a session (e.g. a permission error) never ends: no badge is set in that session; the badge
  iOS showed stays.
- A missed call whose `dataset_changed(CALL_LOG)` was lost inside a session (an event gap) waits for the next
  call-log change, the next session or a relaunch.
- After a relaunch the call log's first sync is the gateway's recent-calls read (one page of its newest rows): an unseen
  missed call older than those is counted seen once that sync ends although the list may not show it.
- The marks are not deleted when only the gateway unpairs (as C7, RC14).

## 3. Goals → code → tests

| Goal | Code | Tests (host, `ReadStateTests.swift`) |
|---|---|---|
| Badge = unread received texts + unseen missed calls, never negative, each id once | `BadgeCounts`, `ReadState.counts`, `ReadMarks.addUnseenCall`, `ConversationStore.badgeCounts` | `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeIsNeverNegative`, `duplicatesAreCountedOnce` |
| Opening a thread clears that thread's count; on screen it reads texts as they arrive | `ReadState.read(conversation:in:)`, `refresh` | `openingAThreadClearsThatThreadOnly`, `aThreadOnScreenReadsTextsAsTheyArrive`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| A Reply sent reads its conversation up to the text replied to | `ReadState.replied(to:)` | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| A text new to this iPhone below a mark is late, also one counted in the summary; what an earlier process knew, or a backlog text read in its thread, is not | `ConversationStore` (its `sms_event` path, `recover`), `ReadState.arrived` | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` (a real recovery and a late event), `recoveredTextsCountedInTheSummaryComeInLateToo`, `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| Before the texts are known an open or a Reply reads the held texts only; the marks rise later, never over a text not shown | `ReadState.read(conversation:in:)`, `replied(to:)`, `foldEarlyReads` | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| What is read or seen as it comes in is not posted; nor the summary with nothing unread | `ConversationStore.needsPosting`, `ReadState.isUnseen` | `aMissedCallSeenAsItComesInIsNotPosted`, `theSummaryIsNotPostedOnceNoTextIsUnread`, `aBacklogTextReadInItsThread…` |
| The shown missed list sees only the calls it can show | `ReadState.callLogRequested`, `callLogSynced`, `callLogChanged`, `sessionStarted`, `noCallLog`, `missedCallsSeen` | `openingTheMissedListSeesTheMissedCallsItShows`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| The Android read flag clears the same way (page and CHANGED event) | `ReadState.isUnread`, `refresh` (`read`) | `aTextReadOnTheAndroidPhoneClearsTheSameWay` |
| `CURSOR_INVALID` keeps the marks and the missed calls | `ConversationStore` (no reset) | `aSyncThatCannotResumeKeepsTheMarks` |
| The badge waits until the texts can be counted, then is set only when it changed, and again when not shown | `ReadState.textsCountable`, `textsSettled`, `badge`, `badgeNotShown` | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded`, `aBadgeNotShownIsSetAgain` |
| Never counted from at the page cap or after a refusal; only after the last page | `ReadState.textsCountable(_ client:)` over a real `CommandClient` | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage` |
| Unpair and a new pairing: marks deleted, badge 0, the next pairing's badge waits | `ReadState.clear`, `ConversationStore.clear` | `unpairClearsTheMarksAndTheBadgeIsZero` |
| The marks survive a relaunch; gateway ids only; a file beyond its bounds (calls, conversations) is not read | `ReadMarksFile` | `theMarksSurviveARelaunch` (also asserts the file holds no number or text), `theFileRoundTripsWithinItsBounds` |
| At the bound the conversation read longest ago goes, never the one just read; the order survives a relaunch | `ReadMarks.read(thread:through:)`, `order`, `ReadMarksFile` | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead` |
| A file that cannot be read is never replaced; marks made meanwhile are merged (an order-only change too) | `ReadMarksFile.load`, `ReadState.prepare`, `save` | `aFileThatCannotBeReadIsNeverReplaced` (a directory in the file's place, as `NoticeKeyFileTests`; and the memory store), `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| Which notices go | `ReadNotices`, `ConversationStore.receivedIDs` | `openingAThreadRemovesItsTextNoticesOnly`, `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `seenMissedCallsRemoveExactlyTheirNotices`, `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` (suite `ReadNoticesTests`) |
| A covered thread or Recents list is not shown | `ShownScreens` | `aThreadCountsOnlyWhileNothingCoversIt`, `theRecentsListCountsOnlyWhileNothingCoversIt` (suite `ShownScreensTests`) |
| App glue: screens, badge, removal, no notice for a text read as it came | `PhoneCenter`, `LocalNotifier`, `ThreadView`, `RecentsList` | compile only (CI's simulator build); device plan §8 |

Three suites, `ReadStateTests` (27 tests), `ReadNoticesTests` (4 tests) and `ShownScreensTests` (2 tests), with the
fictional numbers +15550100042 and +15550100077, invented texts and made-up ids only. Since review round 2 the tests
of late texts, backlog texts and texts read before they are known drive the store as the app does (`Session`: a real
`CommandClient` session, its SMS cursor sync and `sms_event`s, the store's notice mark and recovery, and
`PhoneCenter.post`'s order: the read state follows, then `needsPosting`).

## 4. Files

- New: `apps/ios/Sources/SimCompanionPhone/ReadState.swift`, `apps/ios/Tests/SimCompanionPhoneTests/ReadStateTests.swift`,
  this file.
- Changed (Swift): `apps/ios/Sources/SimCompanionPhone/ConversationStore.swift`,
  `apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift` (a comment only),
  `apps/ios/App/SimCompanion/Calls/PhoneCenter.swift`, `apps/ios/App/SimCompanion/Messages/LocalNotifier.swift`,
  `apps/ios/App/SimCompanion/Messages/NoticeActions.swift` (a comment only),
  `apps/ios/App/SimCompanion/Messages/MessagesView.swift` (2 lines), `apps/ios/App/SimCompanion/Calls/PhoneView.swift`
  (2 lines).
- Changed (other): `scripts/mutation-smoke.sh` (NB1–NB67), `docs/PRIVACY_DATA_MAP.md`, `docs/product/NATIVE-FEEL.md`.

## 5. Privacy

- **New row C26** (`docs/PRIVACY_DATA_MAP.md`): the read-marks file, gateway ids only (per conversation the highest id
  held there, sent rows included, when it was last read here; the unseen calls' references), deleted at Unpair and at
  a new pairing, kept on `CURSOR_INVALID`; the storage inventory lists it.
- **C14:** the badge is a count, first set once the session's SMS cursor sync has sent its last page; the notices that
  NF-3 removes (exactly those of the missed calls seen); no notice for a text read as it came in; the new log lines
  (counts only).
- **RC2:** Unpair and a new pairing set the badge to 0 and delete the marks.
- The badge itself shows a number on the Home Screen to anyone who sees the iPhone; it carries no name or text.

## 6. Mutation entries (`scripts/mutation-smoke.sh`, suite `swift_suite`)

All are on the pure part and the store: the App glue cannot run on Linux.
- **How each was checked** (`<scratch>/mutrun/r2/run-nb-r2.sh`; round 1: `<scratch>/mutrun/r1/run-nb-r1.sh`,
  `run-nb-r1-extra.sh`):
  - a clean clone of the branch (`<scratch>/nf3-mut`), moved to the commit named in the table (`git fetch` of the
    branch, `git checkout --detach FETCH_HEAD`, checked clean), built once;
  - it reads the `MUTATIONS` array from that commit's script and takes the `NB` entries;
  - it applies each mutant with a literal replace (`str.replace(FROM, TO, 1)` after checking one occurrence, as the
    script does);
  - `swift build --build-tests`, then `swift test --skip-build --filter 'ReadStateTests|ReadNoticesTests|ShownScreensTests'`
    in `apps/ios`;
  - it restores the file from a copy (the clone was clean after each run).
- Review round 2 changed the code and the tests under many entries, so **every entry ran again**: NB1–NB67 at
  8f1daf9 (unmutated: `✔ Test run with 33 tests in 3 suites passed`). Round 1's runs (NB1–NB55 at 5c0f4c2,
  NB39–NB44 and NB56 at 34db617) and round 0's are superseded. At 8f1daf9 66 were caught and **NB36 survived** (a
  sent text taken as read): the late test's rewrite had dropped round 1's check of a sent text. 2f3fba0 puts the
  check in `aTextReadOnTheAndroidPhoneClearsTheSameWay`, and NB36 ran again there (`run-nb-r2-extra.sh`): caught.
- `bash <scratch>/mut-targets.sh <scratch>/nf3` (each entry's `from` exactly once in its file): `entries 994, bad 0`
  (first `bad 1`: NB26's target held backticks, which the script's double quotes cannot carry; shortened).
- **Not run:** the full mutation smoke (as the task says).
- Round 1 rewrote the targets of NB8, NB9, NB19–NB21, NB25, NB27 and reassigned NB36 (`readOnAndroid` removed), NB37
  (the `CURSOR_INVALID` reset removed: now a mutant that puts it back) and NB38 (`storedTextsGone` removed: now a
  Reply that reads nothing).
- Round 2 reassigned the entries whose code it removed: NB24–NB26 (the notification-thread match and the shared
  thread: now held-only removal and the open before the texts are known), NB34 (`noticed`: now the recovery's
  `arrived`), NB46 and NB47 (`readThrough`: now the fold's order and the late event); NB10 and NB38 follow renames.

| Id | Mutation | Clone | Run (exit) | Failing tests |
|---|---|---|---|---|
| NB1 | the badge adds 0 instead of the missed calls | 8f1daf9 | exit 1, 14 issues | `aBadgeNotShownIsSetAgain`, `aFileThatCannotBeReadIsNeverReplaced`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB2 | the clamp at 0 removed (a negative count) | 8f1daf9 | exit 1, 2 issues | `theBadgeIsNeverNegative` |
| NB3 | a missed call already unseen added again | 8f1daf9 | exit 1, 1 issue | `duplicatesAreCountedOnce` |
| NB4 | the conversations shown not read | 8f1daf9 | exit 1, 39 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aFileThatCannotBeReadIsNeverReplaced`, `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadClearsThatThreadOnly`, `recoveredTextsCountedInTheSummaryComeInLateToo`, `theMarksSurviveARelaunch`, `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB5 | a mark covers every text of its conversation, later ones too | 8f1daf9 | exit 1, 5 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB6 | texts read since the last refresh not reported (their notices would stay) | 8f1daf9 | exit 1, 5 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly` |
| NB7 | the Android read flag ignored | 8f1daf9 | exit 1, 20 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges` |
| NB8 | the shown missed list sees nothing | 8f1daf9 | exit 1, 12 issues | `aMissedCallSeenAsItComesInIsNotPosted`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB9 | the seen missed calls kept | 8f1daf9 | exit 1, 10 issues | `aMissedCallSeenAsItComesInIsNotPosted`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB10 | a text without a conversation id, or read before the texts are known, never read here | 8f1daf9 | exit 1, 7 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `theBadgeIsNeverNegative` |
| NB11 | the store's `clear()` keeps the read state and the file | 8f1daf9 | exit 1, 6 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB12 | `clear()` keeps the texts counted (the next pairing's badge at once) | 8f1daf9 | exit 1, 3 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB13 | the badge set before the texts can be counted | 8f1daf9 | exit 1, 4 issues | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB14 | the badge set again when unchanged | 8f1daf9 | exit 1, 6 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aBadgeNotShownIsSetAgain`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB15 | texts countable without a session or the phone's status | 8f1daf9 | exit 1, 3 issues | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage`, `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded` |
| NB16 | the missed calls not written to the file | 8f1daf9 | exit 1, 7 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aSyncThatCannotResumeKeepsTheMarks`, `theFileRoundTripsWithinItsBounds`, `theMarksSurviveARelaunch` |
| NB17 | a file that cannot be read taken as none (and so replaced) | 8f1daf9 | exit 1, 6 issues | `aFileThatCannotBeReadIsNeverReplaced` |
| NB18 | a write while the file cannot be read | 8f1daf9 | exit 1, 8 issues | `aFileThatCannotBeReadIsNeverReplaced`, `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB19 | the marks made while the file could not be read not merged | 8f1daf9 | exit 1, 3 issues | `aFileThatCannotBeReadIsNeverReplaced`, `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB20 | a mark lowered | 8f1daf9 | exit 1, 2 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB21 | no bound on the conversations | 8f1daf9 | exit 1, 6 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB22 | a file beyond its bounds read | 8f1daf9 | exit 1, 2 issues | `theFileRoundTripsWithinItsBounds` |
| NB23 | any notice kind taken for a text (a draft removed) | 8f1daf9 | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB24 | a thread shown removes the notices of texts it does not hold | 8f1daf9 | exit 1, 5 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB25 | a thread shown removes none of its texts' notices | 8f1daf9 | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB26 | an open before the texts are known raises the mark (over texts not held yet) | 8f1daf9 | exit 1, 4 issues | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB27 | a seen missed call's notice kept | 8f1daf9 | exit 1, 2 issues | `seenMissedCallsRemoveExactlyTheirNotices` |
| NB28 | the sweep removes unread texts' notices | 8f1daf9 | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB29 | the summary swept while texts are unread | 8f1daf9 | exit 1, 2 issues | `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB30 | a new missed call never counted | 8f1daf9 | exit 1, 26 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aMissedCallSeenAsItComesInIsNotPosted`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theMarksSurviveARelaunch` |
| NB31 | the conversations list ignores what was read here | 8f1daf9 | exit 1, 7 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly`, `theMarksSurviveARelaunch` |
| NB32 | a text that came in late counted read | 8f1daf9 | exit 1, 9 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB33 | a late text stays unread after its thread is read again | 8f1daf9 | exit 1, 3 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB34 | a recovered text new to this iPhone never flagged late | 8f1daf9 | exit 1, 6 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB35 | a sent text among a conversation's received ids | 8f1daf9 | exit 1, 1 issue | `openingAThreadClearsThatThreadOnly` |
| NB36 | a sent text taken as read (what the sweep asks) | 2f3fba0 | exit 1, 1 issue | `aTextReadOnTheAndroidPhoneClearsTheSameWay` |
| NB37 | `CURSOR_INVALID` drops the marks | 8f1daf9 | exit 1, 3 issues | `aSyncThatCannotResumeKeepsTheMarks` |
| NB38 | a Reply reads nothing (once the texts are known) | 8f1daf9 | exit 1, 3 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| NB39 | the call log's sync never lists its calls | 8f1daf9 | exit 1, 10 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB40 | every unseen call seen, listed or not | 8f1daf9 | exit 1, 7 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB41 | a call whose row may not be written yet listed | 8f1daf9 | exit 1, 5 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB42 | the call log's `dataset_changed` ignored | 8f1daf9 | exit 1, 8 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB43 | a call of this session taken as written at once | 8f1daf9 | exit 1, 5 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB44 | no call log served: nothing ever seen | 8f1daf9 | exit 1, 4 issues | `aMissedCallSeenAsItComesInIsNotPosted`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB45 | a badge not shown never set again | 8f1daf9 | exit 1, 1 issue | `aBadgeNotShownIsSetAgain` |
| NB46 | the marks of conversations read early raised over a text not shown (the fold's order reversed) | 8f1daf9 | exit 1, 3 issues | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB47 | a text whose event comes late never flagged | 8f1daf9 | exit 1, 3 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB48 | the list's thread counted under a sheet | 8f1daf9 | exit 1, 2 issues | `aThreadCountsOnlyWhileNothingCoversIt` |
| NB49 | the notice sheet's thread counted under the call screen | 8f1daf9 | exit 1, 1 issue | `aThreadCountsOnlyWhileNothingCoversIt` |
| NB50 | Recents counted under a sheet | 8f1daf9 | exit 1, 2 issues | `theRecentsListCountsOnlyWhileNothingCoversIt` |
| NB51 | texts countable while the SMS sync has pages left (the cap, a refusal) | 8f1daf9 | exit 1, 3 issues | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage` |
| NB52 | the conversation just read evicted first | 8f1daf9 | exit 1, 9 issues | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB53 | a conversation read again not made the one read last | 8f1daf9 | exit 1, 6 issues | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead` |
| NB54 | the file loses the order | 8f1daf9 | exit 1, 3 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB55 | a late text replied to stays unread | 8f1daf9 | exit 1, 1 issue | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| NB56 | a call of an earlier session waits for a change its session lost | 8f1daf9 | exit 1, 1 issue | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB57 | a recovered text the store held before (a backlog event's) flagged late | 8f1daf9 | exit 1, 2 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt` |
| NB58 | an event of a text at or below the sync mark flagged late | 8f1daf9 | exit 1, 1 issue | `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| NB59 | an event of a text an earlier process notified flagged late | 8f1daf9 | exit 1, 1 issue | `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| NB60 | a Reply before the texts are known raises the mark | 8f1daf9 | exit 1, 4 issues | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB61 | the marks of conversations read early never raised | 8f1daf9 | exit 1, 1 issue | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB62 | the marks of conversations read early raised before the texts are known | 8f1daf9 | exit 1, 3 issues | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB63 | a missed call seen as it came in posted | 8f1daf9 | exit 1, 1 issue | `aMissedCallSeenAsItComesInIsNotPosted` |
| NB64 | a text read as it came in posted | 8f1daf9 | exit 1, 3 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB65 | the summary posted with nothing unread | 8f1daf9 | exit 1, 1 issue | `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB66 | an order-only change not written | 8f1daf9 | exit 1, 1 issue | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB67 | a file with more conversations than the bound read | 8f1daf9 | exit 1, 1 issue | `theFileRoundTripsWithinItsBounds` |

- **Result:** 67 of 67 compiled and failed the tests named (NB36 at 2f3fba0, below).

## 7. Commands and real results (2026-12-07, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | `git clone /home/user/sim-companion <scratch>/nf3`, `git remote set-url origin https://github.com/pc30cc/Simist.git`, `git fetch origin`, `git checkout -b claude/nf3-read-badge origin/main` | branch at 0eac33d |
| 2 | `cd apps/ios && nice -n 10 swift test --filter 'ReadStateTests\|ReadNoticesTests'`, first runs | build errors in the tests only, fixed: `ReadState.Refresh`'s initializer was internal (made public), mutating calls inside `#expect` (moved before it). Then `✔ Test run with 16 tests in 2 suites passed`; at the head `✔ Test run with 18 tests in 2 suites passed` |
| 3 | `nice -n 10 swift test` (whole package) | 09ea4de: `✔ Test run with 723 tests in 70 suites passed`; bd6980f: `✔ Test run with 724 tests in 70 suites passed`; the head's code (9c755d0): `✔ Test run with 725 tests in 70 suites passed`. No compiler warning in the new or changed files |
| 4 | `swiftc -parse` on each changed App file (`PhoneCenter.swift`, `LocalNotifier.swift`, `MessagesView.swift`, `PhoneView.swift`, `NoticeActions.swift`) | exit 0 each (syntax only; no type check without the iOS SDK) |
| 5 | `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3` | syntax OK; `entries 965, bad 0` |
| 6 | `<scratch>/mutrun/run-nb.sh`, `<scratch>/mutrun/run-nb-extra.sh` (§6) | round 0: 38 of 38 caught (superseded by row 10) |
| 7 | branch CI: `gh run list --branch claude/nf3-read-badge`, `gh run view <id>`, `gh run view --job <id> --log` | run 47863917794 (bd6980f) **cancelled** by hand, superseded by b98a26d (same App code). Run **47864421542 (b98a26d): success, 3/3 jobs**: host tests (protocol, Kotlin, Swift Linux 6.3.3, differential, secure session) **success**; Android debug build, unit tests, lint **success**; iOS job **success**: `✔ Test run with 724 tests in 70 suites passed` on macOS (so `ReadMarksFile`'s Darwin path with `isExcludedFromBackup` ran there), the Debug simulator build `** BUILD SUCCEEDED **` (compiles `PhoneCenter`, `LocalNotifier`, `MessagesView`, `PhoneView`), and the opt-in Contact Provider simulator build `** BUILD SUCCEEDED **`. Xcode 26.6 on the runner (the job warns that it differs from the pinned 27.2). No compiler warning in an NF-3 file (the job's 5 warnings: 2 in COpus C sources, 3 from `appintentsmetadataprocessor`). The App code has not changed since b98a26d; 9c755d0 changed the pure part only. The run of the commit that adds this record is reported in the hand-off to the coordinator (`gh run list --branch claude/nf3-read-badge`) |
| 8 | Review round 1: `cd apps/ios && nice -n 10 swift build --build-tests`, `swift test --skip-build --filter 'ReadStateTests\|ReadNoticesTests\|ShownScreensTests'` | `Build complete!`; `✔ Test run with 26 tests in 3 suites passed` (5c0f4c2 and 34db617) |
| 9 | Review round 1: `nice -n 10 swift test` (whole package) | 5c0f4c2's code: `✔ Test run with 733 tests in 71 suites passed`; 34db617: `✔ Test run with 733 tests in 71 suites passed`; no compiler warning in the incremental build of the changed files |
| 10 | Review round 1: `swiftc -parse` on `PhoneCenter.swift`, `LocalNotifier.swift`, `MessagesView.swift`, `PhoneView.swift`; `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3`; `<scratch>/mutrun/r1/run-nb-r1.sh`, `run-nb-r1-extra.sh` | exit 0 each; syntax OK; `entries 983, bad 0` (first `bad 1`: NB27's target held `""`, which the script's double quotes cannot carry; retargeted); 56 of 56 caught (superseded by row 14) |
| 11 | Review round 1 CI: `gh run view 47877523243`, `gh run view --job 146833116971 --log` | run **47877523243 (34db617): success, 3/3 jobs**: host tests success; Android debug build, unit tests, lint success; iOS job success: `✔ Test run with 733 tests in 71 suites passed` on macOS, the Debug simulator build and the Contact Provider simulator build `** BUILD SUCCEEDED **` (they compile the round-1 `PhoneCenter`, `LocalNotifier`, `MessagesView`, `PhoneView`). 5 warnings, none in an NF-3 file (2 in COpus C sources, 3 from `appintentsmetadataprocessor`). The commit that added this row, a8f1861: run **47879810824, success, 3/3 jobs** |
| 12 | Review round 2: `cd apps/ios && nice -n 10 swift build --build-tests`, `swift test --skip-build --filter 'ReadStateTests\|ReadNoticesTests\|ShownScreensTests'` | `Build complete!`; `✔ Test run with 33 tests in 3 suites passed` (8f1daf9 and 2f3fba0) |
| 13 | Review round 2: `nice -n 10 swift test --skip-build` (whole package) | 8f1daf9 and 2f3fba0: `✔ Test run with 740 tests in 71 suites passed`; no compiler warning in the build of the changed files |
| 14 | Review round 2: `swiftc -parse App/SimCompanion/Calls/PhoneCenter.swift`; `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3`; `<scratch>/mutrun/r2/run-nb-r2.sh` | exit 0; syntax OK; `entries 994, bad 0`; 66 of 67 caught at 8f1daf9, NB36 survived; NB36 again at 2f3fba0 (`run-nb-r2-extra.sh`): caught (§6) |

## 8. What is not verified, and the device test plan

**Not verified:**
- **Nothing ran on a phone.** No badge was set and no notice was removed on a real iPhone.
- **App code was only compiled**, by the CI's Debug simulator build; Release is not compiled by CI, and Release has no
  `PhoneCenter`. Unverified at run time: `PhoneCenter`'s screen tracking (`shownNow`, `presentations` as the covering
  count), `followReadState`, `followTextsSettled`, the call-log hooks, the Reply hook, the notice removal, `post`'s
  `needsPosting` check (review round 2), `setBadge` and `onAuthorized`.
- **Inferred API behaviour [I]:**
  - that `setBadgeCount` works with the app in the background (a Bluetooth relaunch, after a sync) [C N7 does not
    say];
  - that `getDeliveredNotifications` lists the notices of an earlier process with their `threadIdentifier`;
  - that `onAppear`/`onDisappear` of `ThreadView` and `RecentsList` follow pushes, pops, tab and page changes as
    assumed, and that `applicationState` is `.active` when `scenePhase` reports `.active`;
  - that a removal that races a notice still being added (`center.add` in flight) is harmless (a read text's notice
    could then stay; a seen missed call's is removed by its exact id, pending too);
  - that `setBadgeCount` reports an error when it cannot set the badge, and that `requestAuthorization` answers
    `granted` at each launch once allowed (no prompt then);
  - that Android writes a missed call's call-log row within the seconds a new session takes to come up (design 6);
  - that `ThreadView`'s `onAppear` in a tapped notice's sheet comes before or after the sheet's own `heldInput`
    report without changing the result (the sheet's thread counts with `covering` 0 or 1).
- **The settle rule against a real link:** whether `needsSync` loses `.sms` at the end of every session's sync on the
  phones, and how long a relaunch shows the old badge.

**Device test with the owner** (NATIVE-FEEL NF-3), on a debug build, with badges allowed. Read the `NOTIFY badge` and
`PHONE read state` lines:
1. iPhone locked, the app in the background: three texts from the consenting line and one missed call. Expect three
   text notices and one missed-call notice, and the badge **4** once the session's sync has ended
   (`NOTIFY badge count=4`).
2. Unlock, open the app, open that conversation: the badge drops by three, its text notices go
   (`NOTIFY removed kind=sms_read count=…`). Open Recents: once the call is in the list, the badge is 0 and the
   missed-call notice goes (`PHONE missed calls seen count=1`, `NOTIFY removed kind=missed_call count=1`).
3. One more text, then open it on the **Android phone** (Messages there marks it read): after the next page or
   CHANGED event the badge drops by one and its notice goes on the iPhone.
4. One more text while its thread is on screen with the app in front: no notice, no badge change
   (`NOTIFY not posted kind=sms reason=read`). Then open the composer ("New message") over the thread and get one
   more text: it is notified and counted; close the composer: it is read and its notice goes.
4a. A missed call while Recents is on screen: its notice comes, and goes once the call appears in the list.
4b. Reply to a text from its notice (unlocked): once it is sent, the badge drops by that conversation's unread texts
   up to it.
4c. With the Android phone's call-log permission off (no call log served): a missed call while Recents is on screen
   gets no notice (`NOTIFY not posted kind=missed_call reason=seen count=1`) and the badge does not change.
5. Relaunch (iOS ends the app for memory, or a debug relaunch): the texts read in step 2 stay read; a missed call not
   seen stays counted, also when Recents is opened before the call log's sync has brought it; the badge is unchanged
   until the SMS sync's last page, then the same.
5a. With two unread texts from one contact, end the app, then tap the newer one's notice at once (before the SMS
   sync's last page): its thread opens; go back. The older text keeps its notice, and once the sync has ended it
   counts in the badge until its thread is opened again (review round 2, finding 1).
6. Unpair: the badge is 0 at once and the file `sc-read-marks-v1` is gone (container download from Xcode, or the log).
   Pair again: no badge until the new pairing's sync has ended.

## 9. Open questions for the owner, and work left to others

1. **Should texts unread on the Android phone before the pairing count?** Today the badge counts every received
   text unread on both phones that the sync holds, 90 days of history included: a phone with many unread texts gives a
   large badge at the first pairing. The alternative is to count only texts dated after the pairing's floor (C7).
2. **A "Mark as read" notification action?** Not added (NF-2 left it out for lack of read state). It would mark the
   conversation read up to that text without opening it.
3. **Missed calls when the Android phone serves no call log** (its call-log permission not granted): Recents shows
   nothing, and today the missed calls count as seen when Recents is shown (design 6); otherwise they would count
   until Unpair. Keep that, or show them in a list of their own (the store's `missedCalls`)?
   (Round 0's question 3, a missed call reported while Recents is on screen, is settled by review round 1: it is
   seen once the list shows it.)
- **Tab badges are deferred to the UI shell** (`claude/ws-u-ui`, D17): `ConversationStore.badgeCounts`
  (`BadgeCounts.unreadTexts` for Messages, `unseenMissedCalls` for Phone) gives the counts; the development screens
  get no tab badge.
- **Android's own read state** is NF-14 (`SmsProvider.markRead(threadId, upTo)` has the same shape as these marks).

## 10. Merge notes for the coordinator

- Not edited: `docs/TEST_RESULTS.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/DECISIONS.md`, `CLAUDE.md`, anything
  under `apps/android`.
- **Pinned dev-UI files changed** (the contract on `claude/ws-u-ui`, `tests/dev-ui-contract.json`; not on `main`):
  - `apps/ios/App/SimCompanion/Messages/MessagesView.swift`: two modifiers on `ThreadView` (`onAppear`,
    `onDisappear`, each passing `inNoticeSheet: onText != nil` since review round 1);
  - `apps/ios/App/SimCompanion/Calls/PhoneView.swift`: two modifiers on `RecentsList` (`onAppear`, `onDisappear`;
    round 1 changed only the comment).
  - At the merge with the UI branch their hashes need `--update-hash FILE --reason TEXT`. No string key, no change to
    `SimCompanionApp.swift`, `LinkSessionView.swift` or any other pinned file.
- Edited shared docs: `docs/product/NATIVE-FEEL.md` (D2 and E5 status cells, NF-3's status line) and
  `docs/PRIVACY_DATA_MAP.md` (C14 additions, the new row **C26**, the storage inventory, an RC2 sub-bullet).
- Mutation ids **NB1–NB67** are appended after NR24 (NB56 sits with NB39–NB44, the missed-call group; NB57–NB67,
  review round 2, after NB55).
- Review round 2 removed `ConversationStore.readThrough(conversation:)`, `ConversationStore.noticed(_:)` and
  `ReadState.readThrough` (all added in round 1, never on `main`) and added `ConversationStore.needsPosting(_:)` and
  `ReadState.isUnseen(_:)`; `ReadNotices.conversation` lost its `token:` and `through:` parameters. Round 2 changed no
  pinned dev-UI file (`PhoneCenter.swift` is not pinned).
- `ConversationStore.init` gained a `readMarks:` parameter with a memory default: existing callers and tests are
  unchanged. `Conversation.unread` now leaves out texts read on this iPhone (with no marks it is the same as before).

## 11. Review round 1 (an independent reviewer read 7fee2f1)

Fixed in 5c0f4c2 and 34db617 (code, tests, mutation entries) and the commit that adds this section (docs).

| # | Finding | Fix | Tests | Mutation entries |
|---|---|---|---|---|
| 1 | Recents marked missed calls seen without showing them (after a relaunch the call log is empty until its sync) | Seen only once a call-log cursor sync that read their rows has sent its last page; a call noted in this session counts as written once `dataset_changed(CALL_LOG)` came or a new session is up; no call log served: seen when Recents is shown (design 6) | `openingTheMissedListSeesTheMissedCallsItShows`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` | NB8, NB9, NB39–NB44, NB56 |
| 2 | The badge was set from a partly loaded store (the page cap counted requested pages, a capped sync pages upward, refusals counted) | `textsCountable` drops the cap: only the last page (`needsSync` without `.sms`) or SMS sync not served; `textsCountable(_ client:)` reads the client | `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded`, `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage` (a real `CommandClient`: a refusal, 22 pages with `has_more`, then the last page) | NB15, NB51 |
| 3 | Self-eviction at the 1 000-conversation bound | `ReadMarks.order`: the conversation read longest ago goes, never the one just read; reading makes it last also without a new text; the file keeps the order (design 12) | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` | NB21, NB52–NB54 |
| 4 | Opening a thread removed notices of unread texts not held | Not-held notices in the thread go only up to `readThrough` (the lowest mark of its Android conversations); above it they stay. Replaced in round 2 (§12): no not-held notice goes | `aNoticeOfATextNotHeldAboveTheMarkStays` | NB46, NB47 |
| 5 | The badge might never be set after permission was granted | `LocalNotifier.onAuthorized` → `badgeNotShown` + `followReadState`; a `setBadgeCount` error → `badgeNotShown` (set again at the next refresh, design 9) | `aBadgeNotShownIsSetAgain` | NB45 |
| 6 | A covered thread still counted as on screen | `ShownScreens` (pure) with `covering` = `presentations` + the SIM choice + the call screen about to come up; the notice sheet's own thread allows its sheet | `aThreadCountsOnlyWhileNothingCoversIt`, `theRecentsListCountsOnlyWhileNothingCoversIt` | NB48–NB50 |
| 7 | The sweep ignored texts read on this iPhone | `isRead: { self.store.receivedRead($0) }`; `readOnAndroid` removed | `aTextThatComesInLate…` (asserts `receivedRead` for read here, read on Android, unread, sent, not held) | NB36 |
| 8 | A narrow race could remove a just-posted missed-call notice | `refresh` returns the seen `call_ref`s; exactly their `missed-<prefix>` ids go (`LocalNotifier.removeNotices`, pending and delivered) | `seenMissedCallsRemoveExactlyTheirNotices` | NB27 |
| 9 | A Reply from a notice did not mark the conversation read | On `.sent`, `ReadState.replied(to:)` with the row held or fetched by the reply (`route.messageID`), then `followReadState` | `aReplyReadsItsConversationUpToTheTextRepliedTo` | NB38, NB55 |
| 10 | The `CURSOR_INVALID` reset was unnecessary | Removed (design 4: the gateway sends it only for a cursor it cannot decode; SMS ids are stable) | `aSyncThatCannotResumeKeepsTheMarks` | NB37 |
| Docs | C26: the mark is the highest id held, sent rows included; C14 and this record on when the badge is set | C26, C14, RC2, NATIVE-FEEL NF-3 status, §1, §2, §5 here | n/a | n/a |

Changed in round 1: `ReadState.swift` (`ReadMarks.order` and `read(thread:through:)`, `ReadState` call-log listing,
`replied(to:)`, `readThrough`, `badgeNotShown`, `textsCountable(_:)`, `ShownScreens`, `ReadNotices.conversation`'s
`through:` and `missedCalls(_ refs:)`; `textsReset` and `storedTextsGone` removed), `ConversationStore.swift`
(`readThrough(conversation:)`; `readOnAndroid` and the `CURSOR_INVALID` reset removed), `ReadStateTests.swift`,
`PhoneCenter.swift`, `LocalNotifier.swift`, `MessagesView.swift` (the two modifiers' arguments), `PhoneView.swift` (a
comment), `scripts/mutation-smoke.sh`.

## 12. Review round 2 (an independent reviewer read a8f1861)

Fixed in 8f1daf9 (code, tests, mutation entries), 2f3fba0 (a test check the rewrite had dropped: NB36) and the commit
that adds this section (docs). The reviewer's probes
(`ZProbeNF3Tests.swift`, scratch only) were not committed; each became a test of `ReadStateTests` that drives the store
as the app does (`Session`: a real `CommandClient` session, the store's notice mark and recovery, `PhoneCenter.post`'s
order).

| # | Finding | Fix | Tests | Mutation entries |
|---|---|---|---|---|
| 1 (high) | Opening a thread before the SMS sync ended marked texts not held as read (the mark rose to the newest id held) and removed their notices | Before the texts are known (`textsKnown`) an open or a Reply reads the held texts only, in memory; the marks rise once the texts are known, over the texts read in a row from the old mark only (`foldEarlyReads`, design 5); a thread shown removes the notices of its held texts only | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` (the probe: notice of 300 kept, 300 unread after the sync and after the texts are known, the mark never over it; a Reply too; a fold over texts read on the Android phone and sent), `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt` | NB10, NB24–NB26, NB46, NB60–NB62 |
| 2 (high) | A backlog or doubtful event's text read in its open thread was notified again and counted unread when recovered (`noticed` flagged every posted text late) | `noticed` removed: the store decides what is new to this iPhone (design 3): its `sms_event` path (not held, above the sync mark, not notified by an earlier process) and its recovery (texts not held before the page); a text read is not posted (`needsPosting`, design 13) | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt` (the probe, and read before the texts are known), `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` | NB47, NB57–NB59, NB64 |
| 3 (high) | Recovered texts folded into the summary never reached `arrived` (the probe: unread 3, not 9) | The recovery calls `arrived` for each text it takes that was not held, summary or not | `recoveredTextsCountedInTheSummaryComeInLateToo` (unread 9) | NB34 |
| 4 (high) | No call log served, Recents on screen: the missed call was seen in the refresh before its notice, which was posted anyway and stayed | `post` skips a notice that `needsPosting` drops: a missed call no longer unseen (`ReadState.isUnseen`) | `aMissedCallSeenAsItComesInIsNotPosted` | NB63 |
| 5 (medium) | `readThrough` took the lowest mark over the Android conversations held only | `readThrough` removed: no notice of a text not held is removed on open (finding 1's fix) | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt` | NB24 |
| Gap | The late test called `noticed` by hand | Rewritten over a real recovery and a late `sms_event` | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` | NB32–NB34, NB47 |
| Found here | The late test's rewrite dropped round 1's check that a sent text is not taken as read: NB36 survived at 8f1daf9 | The check restored in 2f3fba0 | `aTextReadOnTheAndroidPhoneClearsTheSameWay` | NB36 |
| Gap | The not-held notice test missed an open that raises the mark | The open raises the mark over 50; its notice stays until 50 is held and read (the sweep) | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt` | NB24 |
| Gap | The load-side bound on conversations was untested | A file with 1 001 conversations is not read; 1 000 are | `theFileRoundTripsWithinItsBounds` | NB67 |
| Minor | A summary was posted when every text in it was read | Not posted once the texts are known and none is unread (`needsPosting`); one posted while some text is unread keeps its count (known edges) | `theSummaryIsNotPostedOnceNoTextIsUnread` | NB65 |
| Minor | `ReadMarks ==` ignores the order, so an order-only change was not written | `prepare` writes when the order differs too (design 12); `==` is unchanged | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` | NB66 |
| Not fixed | The relaunch variant of finding 2: a backlog text read in one process and recovered by the next | Documented (known edges): the next process cannot tell it from a late text without storing the ids read here; it errs on the safe side (posted again, unread) | n/a | n/a |

Changed in round 2: `ReadState.swift` (`readHere` and `readEarly` in place of `readRows`, `read(conversation:in:)` and
`replied(to:)` before the texts are known, `foldEarlyReads`, `isUnseen`, `arrived`'s contract, the order-only write,
`ReadNotices.conversation(_:held:)`; `readThrough` removed), `ConversationStore.swift` (`arrived` from the
`sms_event` path and `recover`, `needsPosting`; `readThrough(conversation:)` and `noticed(_:)` removed),
`PhoneCenter.swift` (`post`, `removeConversationNotices`), `ReadStateTests.swift`, `scripts/mutation-smoke.sh`. No
pinned dev-UI file changed. Owner questions (§9) unchanged.
