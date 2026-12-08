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
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; 35 tests in 3 suites; mutation entries
    NB1–NB72, each shown caught by hand, §6). Review rounds 1 and 2 and the re-review of round 2 fixed (§11–§13).
  - **App glue** (`apps/ios/App/SimCompanion/**`): **IMPLEMENTED**, debug builds only (`PhoneCenter` exists only in
    debug builds; a Release build shows the diagnostics screen and sets no badge), and **BUILD_VERIFIED by the branch
    CI's iOS simulator build** (§7). Here on Linux each changed App file was only checked with `swiftc -parse`. Never
    run.
  - **Nothing is DEVICE_VERIFIED.** The device test plan is in §8.
- **Follow-up on `claude/nf3-shell`** (from local `main` 4b1c9a30, after owner decision D38): NF-3 in the product
  shell's thread and Recents, and D38 item 3 (a list of missed calls of its own while no call log is served), §14.
  Design 6, §1, §3, §6, §8, §9 and §10 are updated for it.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Read marks | `ReadMarks` (pure) | Per Android conversation (the gateway's `thread_id`, which `WireMapping.sms` fills with Android's provider thread id) a mark: the highest gateway SMS id held in that conversation, received or sent, when it was last read on this iPhone. Every text of that conversation up to it is read here, as Android's own "mark read up to an id" works. Plus the `call_ref`s of missed calls not seen here, oldest first. Bounds: 1 000 conversations (beyond it the one read longest ago goes, never the one just read: `order`, which the file keeps), 50 missed calls (as the store keeps 50). A mark is only ever raised |
| Stored marks | `ReadMarksFile` (pure, Foundation) | One file `sc-read-marks-v1` in Application Support, JSON `{"v":1,"threads":[{"t":…,"to":…}],"calls":["<hex>"]}` (the threads in the order read, longest ago first): gateway ids only, no number, text, name or time. As `SmsNoticeMarkFile` and `NoticeKeyFile`: atomic write, `completeFileProtectionUntilFirstUserAuthentication` (iOS), `isExcludedFromBackup` set after every write (file deleted if that fails). Empty marks delete the file. A damaged file, another version, a file beyond the bounds or bad hex reads as no marks (the next write replaces it). A file that is there but cannot be read (before the first unlock) is **never** replaced: the marks made meanwhile wait in memory and are merged when it can be read (NB17–NB19) |
| Read state | `ReadState` (pure, final class), held by `ConversationStore.readState` | Unread = the store's own notion (a received inbox text the Android phone has not marked read) less what was read here. `refresh(_:visible:missedLists:)` reads the conversations shown, sees the missed calls the lists on display show (design 6; `refresh(_:visible:missedListOpened:)` is the call log's list alone), and returns the counts, the texts read since the last refresh (here or by the Android read flag: their notices go), the missed calls seen (their `call_ref`s: exactly their notices go), and the badge to set (nil: leave it). `replied(to:)`: a Reply sent reads its conversation up to the text replied to. Before the texts can be counted from (`textsKnown`), an open or a Reply reads the texts held only, in memory, and the conversation's mark rises once they can (`foldEarlyReads`, design 5). `arrived(_:)`: a text new to this iPhone, as the store decides (design 3). In memory only: texts with `thread_id` 0 or read before the texts were known (`readHere`), the conversations read then (`readEarly`), texts that came in late (below), which missed calls the list can show, what the last refresh counted, the badge set last |
| Badge arithmetic | `BadgeCounts` | `unreadTexts` and `unseenMissedCalls`, each clamped at 0; `badge` is their sum (`Int.max` on overflow). Each gateway id and each `call_ref` once. Also what the UI shell's tab badges can show (§9) |
| When the badge is set | `ReadState.textsCountable(_:)`, `textsSettled`, `badgeNotShown`; `PhoneCenter.followTextsSettled` | First only once both are known: the stored marks (the file can be read) and the texts, i.e. the session of the stored pairing is up with the Android phone's status and its SMS cursor sync has sent its last page (`needsSync` without `.sms`: a page without `has_more`) or is not served. Never at the session's page cap (a capped sync pages upward, so the newest texts are not held) and never after a refusal (the client keeps `.sms` and asks again). Until then iOS keeps the badge it showed (after a relaunch the store starts empty: a badge from an empty store would be wrong). Then the badge is set only when its value changed, and again after iOS reported an error (at the next refresh) or when badges are allowed (`LocalNotifier.onAuthorized`, at once) |
| Which notices go | `ReadNotices` (pure); `LocalNotifier.removeTexts`, `removeNotices(_:kind:)`, `removeDelivered(kind:_:)` | A text read: `sms-<id>`. A thread shown: the notices of its held texts, in whatever thread they were posted (also the shared one); never one of a text not held (review round 2: whether it is read is not known; the sweep removes it once it is held and read). Missed calls seen: exactly their `missed-<prefix>` notices (also one still pending), never one posted for a call not seen. Once the texts can be counted, and when the last unread text is read: the notices of held texts read (on the Android phone or here: `ConversationStore.receivedRead`), and the summary `sms-more-…` once none is unread. **Never** a draft (`sms-reply-…`, NF-2), a call notice or a test notice |
| Screens shown | `ShownScreens` (pure) | The screens on display (`ReadScreen`, since `claude/nf3-shell`): the threads (the messages list's or the product shell's, and a tapped notice's sheet's, NF-2) and the lists of missed calls by kind (`MissedCallsList`: the call log's, which the development Recents and the shell's Recents with the call log show, and the shell's list of their own, D38 item 3), a count each, from the development views and the shell alike, and the rule for "covered": with `covering` sheets or dialogs open, the notice sheet's thread counts while nothing else is over it (`covering` ≤ 1, the sheet itself), the list's thread and the lists of missed calls only while nothing is open (`covering` 0) and no notice sheet shows a thread |
| App glue | `PhoneCenter` (debug), `LocalNotifier`, `ThreadView` and `RecentsList` | `ThreadView.onAppear/onDisappear` → `threadAppeared/threadDisappeared(conversationID, inNoticeSheet: onText != nil)`; `RecentsList.onAppear/onDisappear` → `recentsAppeared/recentsDisappeared` (the call log's list); the product shell's screens → `screenAppeared/screenDisappeared(ReadScreen)` (§14), into the same counts. `PhoneCenter.shownNow()`: nothing with the app not in front (`applicationState != .active`); `covering` = the open sheets of these screens (`presentations`, `heldInput`: a composer, the USSD sheet, the call screen, the scanner, a tapped notice's sheet) + the Phone-app call's SIM choice + the call screen about to come up (`showCallScreen` with a call, `CallScreenPresenter`'s rule). `followReadState()` reads what is shown, removes the notices, sets the badge; it runs on each SMS page, SMS event, missed call and call-log page (before the store's notices are posted; then only what `ConversationStore.needsPosting` keeps is posted: a text read, a missed call seen or the summary with nothing unread is not, design 13), when a screen appears, a sheet or the SIM choice closes, the app comes to the front, a Reply is sent and badges are allowed. A thread shown again (reopened, uncovered, the app back in front) has its thread's notices removed again. (The re-review's appearance rule for no call log, `missedListHidden` and `noCallLog`, is gone since D38 item 3, design 6.) Call log: a cursor request → `callLogRequested`, its last page → `callLogSynced`, `dataset_changed(CALL_LOG)` → `callLogChanged`, a new session → `sessionStarted`. `PhoneCenter.clear()` sets the badge to 0 |
| Shell screens (`claude/nf3-shell`) | `ShellReadScreens` (SimCompanionShell, pure), `ShellReadReporting.swift`, `LiveShellSource`, `DemoShellSource` | The shell's thread and Recents views report what they show while on display, its own sheets and overlays that they cover them; each view's appearance is told once and released only after it was told; the live source passes the reports to `PhoneCenter`; the sample phone notes them and, since `claude/sample-read-marks`, reads its own made-up store by the same rule, in memory only (§14, §15) |
| Store wiring | `ConversationStore` | `init(noticeMarks:readMarks:nowMs:)`; `Conversation.unread` leaves out texts read here; a new `missed_call` is noted unseen; `badgeCounts`, `refreshReadState`, `unseenMissedCallsNotHeld` (D38 item 3), `receivedIDs(conversation:)`, `receivedRead(_:)`, `needsPosting(_:)`; the store tells the read state which texts are new to this iPhone (`arrived`, from its `sms_event` path and its recovery, design 3); `clear()` clears the read state and deletes the file; `CURSOR_INVALID` keeps the marks (design 4) |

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
   not hold that it notifies as new (a live event; also a later SMS that reuses a deleted row's id, which the Android
   SMS table can do, WS-I §3: re-review), or, whatever its notice (backlog, doubtful), one above the SMS notice mark's
   `syncedThrough` and not notified by an earlier process; and each text its recovery takes that it did not hold
   before the page, also one counted in the summary. A backlog event's text is new
   when its event comes: read in its thread, it stays read when the recovery takes it later, and its notice is not
   posted (NB32–NB34, NB47, NB57–NB59, NB68).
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
   (a text never shown); the texts read here above it stay read in memory, and the conversation is folded again at each
   refresh while one lies above its mark (when the text it stopped at is read on the Android phone, say: re-review),
   so the mark keeps them across a relaunch from then on (`foldEarlyReads`, NB26, NB46, NB60–NB62, NB69).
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
   is seen once its row is listed, and its notice goes. **Revisited for owner decision D38 item 3** (`claude/nf3-shell`,
   §14): a missed call counts as seen once **a list that shows it** is on screen. When the Android phone serves no call
   log, the call log's list (the development Recents, or the shell's Recents in the other mode) shows none of them and
   sees none; the product shell's Recents shows instead the missed calls learned from call events in a list of their
   own (`MissedCallsList.missedCalls`), which shows every missed call not seen (the store's calls as rows; those an
   earlier process noted, which the store no longer holds, as one line), so while it is on display every one is seen,
   also one that comes in meanwhile (seen in the refresh before its notice: no notice, as a text in an open thread).
   This replaces the re-review's rule (the calls noted when Recents appears; `noCallLog`, `missedListHidden`; NB44 and
   NB70–NB72 retired).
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
11. **No new strings, no change to `SimCompanionApp` or `LinkSessionView`** (the dev-UI contract, §10). The shell's
    list of D38 item 3 adds four Shell strings (§14); still no change to those files.
12. **At the bound the conversation read longest ago goes** (review round 1, finding 3), never the one just read:
    reading a conversation, also without a new text, makes it the one read last; the file keeps that order. A read
    that changes nothing (already the one read last, mark unchanged) writes nothing. A change of the order alone (a
    conversation read again while the file could not be read) is written when the marks are merged (review round 2;
    `ReadMarks ==` compares the marks and calls only, as the tests compare them).
13. **Nothing is posted that no longer tells anything** (review round 2): `PhoneCenter.post` lets the read state
    follow the screens first, then posts only what `ConversationStore.needsPosting` keeps: a text not read (here or on
    the Android phone), a missed call not seen (one a list on display shows is seen in the refresh before its
    notice), a missed call without a reference, and the summary before the texts are known or while a text is unread.

### Known edges (documented, not handled)
- The Android SMS table can reuse the id of a deleted newest row (WS-I §3; the store's `aReusedIdIsNotifiedAgain`). A
  later SMS with that id that the store notifies as new (an event while connected) is new here: posted and unread
  (re-review). One that comes while this iPhone is away (a backlog event, or brought only by the sync) gets no notice
  from the store (its recovery takes only ids above the sync mark) and is covered by the old mark: it counts read.
- A text that came in late (design 3) counts read again after a relaunch (the exception is memory only); its notice
  stays.
- A backlog text read in its thread in one process and recovered by the next (the process ended before its session's
  sync took it) cannot be told from a text that came in late: it is flagged late, so its notice is posted again and it
  counts unread until its thread is read again (the safe side). Telling them apart would need the ids read here
  stored, not only the marks (review round 2, the relaunch variant of finding 2).
- A text read before the texts were known (design 5) is read in memory only until its conversation's mark rises over
  it (once the texts are known and every text below it is read): a relaunch before then counts it unread again.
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
- No call log served (D38 item 3): the development Recents shows no missed call and sees none, so in the development
  views they count until the shell's Recents is opened or Unpair. The shell's list of their own sees every missed call
  not seen while it is on display, also one its search or the scroll position hides (as a thread's texts above the
  scroll position are read).
- A Recents view that changes mode while on display (the status lists the call log again, or no longer) is the old list
  going and the new one appearing; a call seen by the list of their own stays seen when the call log comes back.

## 3. Goals → code → tests

| Goal | Code | Tests (host, `ReadStateTests.swift`) |
|---|---|---|
| Badge = unread received texts + unseen missed calls, never negative, each id once | `BadgeCounts`, `ReadState.counts`, `ReadMarks.addUnseenCall`, `ConversationStore.badgeCounts` | `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeIsNeverNegative`, `duplicatesAreCountedOnce` |
| Opening a thread clears that thread's count; on screen it reads texts as they arrive | `ReadState.read(conversation:in:)`, `refresh` | `openingAThreadClearsThatThreadOnly`, `aThreadOnScreenReadsTextsAsTheyArrive`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| A Reply sent reads its conversation up to the text replied to | `ReadState.replied(to:)` | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| A text new to this iPhone below a mark is late, also one counted in the summary; what an earlier process knew, or a backlog text read in its thread, is not | `ConversationStore` (its `sms_event` path, `recover`), `ReadState.arrived` | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` (a real recovery and a late event), `recoveredTextsCountedInTheSummaryComeInLateToo`, `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread`, `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| Before the texts are known an open or a Reply reads the held texts only; the marks rise later, never over a text not shown | `ReadState.read(conversation:in:)`, `replied(to:)`, `foldEarlyReads` | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead` |
| What is read or seen as it comes in is not posted; nor the summary with nothing unread | `ConversationStore.needsPosting`, `ReadState.isUnseen` | `withNoCallLogOnlyTheListOfTheirOwnSeesTheMissedCalls`, `theSummaryIsNotPostedOnceNoTextIsUnread`, `aBacklogTextReadInItsThread…` |
| Each list of missed calls on display sees the calls it shows: the call log's those its sync listed; with no call log served the shell's list of their own every one not seen, those of an earlier process too (D38 item 3) | `ReadState.callLogRequested`, `callLogSynced`, `callLogChanged`, `sessionStarted`, `missedCallsSeen(in:)`, `unseenCallRefs`; `ConversationStore.unseenMissedCallsNotHeld` | `openingTheMissedListSeesTheMissedCallsItShows`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `withNoCallLogOnlyTheListOfTheirOwnSeesTheMissedCalls`, `theListOfTheirOwnSeesTheCallsOfAnEarlierProcessToo` |
| The Android read flag clears the same way (page and CHANGED event) | `ReadState.isUnread`, `refresh` (`read`) | `aTextReadOnTheAndroidPhoneClearsTheSameWay` |
| `CURSOR_INVALID` keeps the marks and the missed calls | `ConversationStore` (no reset) | `aSyncThatCannotResumeKeepsTheMarks` |
| The badge waits until the texts can be counted, then is set only when it changed, and again when not shown | `ReadState.textsCountable`, `textsSettled`, `badge`, `badgeNotShown` | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded`, `aBadgeNotShownIsSetAgain` |
| Never counted from at the page cap or after a refusal; only after the last page | `ReadState.textsCountable(_ client:)` over a real `CommandClient` | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage` |
| Unpair and a new pairing: marks deleted, badge 0, the next pairing's badge waits | `ReadState.clear`, `ConversationStore.clear` | `unpairClearsTheMarksAndTheBadgeIsZero` |
| The marks survive a relaunch; gateway ids only; a file beyond its bounds (calls, conversations) is not read | `ReadMarksFile` | `theMarksSurviveARelaunch` (also asserts the file holds no number or text), `theFileRoundTripsWithinItsBounds` |
| At the bound the conversation read longest ago goes, never the one just read; the order survives a relaunch | `ReadMarks.read(thread:through:)`, `order`, `ReadMarksFile` | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead` |
| A file that cannot be read is never replaced; marks made meanwhile are merged (an order-only change too) | `ReadMarksFile.load`, `ReadState.prepare`, `save` | `aFileThatCannotBeReadIsNeverReplaced` (a directory in the file's place, as `NoticeKeyFileTests`; and the memory store), `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| Which notices go | `ReadNotices`, `ConversationStore.receivedIDs` | `openingAThreadRemovesItsTextNoticesOnly`, `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `seenMissedCallsRemoveExactlyTheirNotices`, `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` (suite `ReadNoticesTests`) |
| A covered thread or list of missed calls is not shown; each list counted on its own; a thread by screen is the same count | `ShownScreens` | `aThreadCountsOnlyWhileNothingCoversIt`, `theRecentsListCountsOnlyWhileNothingCoversIt`, `eachMissedCallsListCountsOnItsOwn`, `aThreadByScreenIsTheSameCount` (suite `ShownScreensTests`) |
| The shell's screens: told once, released only after told, hidden under the shell's sheets, a mode change as the old list going; the same counts as the development views; the sample phone reads its made-up store in memory only (§15) | `ShellReadScreens`, `DemoShellSource.readScreen`, `DemoDataset.makeStore` | `ShellReadScreensTests.swift` (suites `ShellReadScreensTests`, §14, and `SampleReadTests`, §15) |
| Recents without a call log (D38 item 3): the mode, the rows newest first, the earlier line, the empty states | `RecentsMode`, `RecentsPresenter.missedList` | `ShellReadScreensTests.swift` (suite `RecentsWithoutCallLogTests`, §14) |
| App glue: screens, badge, removal, no notice for a text read as it came | `PhoneCenter`, `LocalNotifier`, `ThreadView`, `RecentsList`; the shell's `ShellReadReporting.swift`, `ShellThreadView`, `ShellRecentsView`, `LiveShellSource` | compile only (CI's simulator build); device plan §8 |

Three suites, `ReadStateTests` (30 tests since `claude/nf3-shell`; 29 before), `ReadNoticesTests` (4 tests) and
`ShownScreensTests` (4 tests; 2 before), plus the shell's two (§14), with the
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
- Changed (other): `scripts/mutation-smoke.sh` (NB1–NB72), `docs/PRIVACY_DATA_MAP.md`, `docs/product/NATIVE-FEEL.md`.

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
- **How each was checked** (`<scratch>/nf3-r3-tools/run-nb-r3.sh`, round 2's `run-nb-r2.sh` with its paths changed;
  rounds 1 and 2: `<scratch>/mutrun/r1/`, `<scratch>/mutrun/r2/`; scratch only, removed once the results were copied
  here):
  - a clean clone of the branch (`<scratch>/nf3-mut`), moved to the commit named in the table (`git fetch` of the
    branch, `git checkout --detach FETCH_HEAD`, checked clean), built once;
  - it reads the `MUTATIONS` array from that commit's script and takes the `NB` entries;
  - it applies each mutant with a literal replace (`str.replace(FROM, TO, 1)` after checking one occurrence, as the
    script does);
  - `swift build --build-tests`, then `swift test --skip-build --filter 'ReadStateTests|ReadNoticesTests|ShownScreensTests'`
    in `apps/ios`;
  - it restores the file from a copy (the clone was clean after each run).
- The re-review (§13) changed the code under NB44, NB46, NB47, NB58, NB59 and NB63 and the tests under several
  more, so **every entry ran again**: NB1–NB72 at a6e027d (unmutated: `✔ Test run with 35 tests in 3 suites
  passed`). Round 2's runs are superseded, as are round 1's and round 0's. Round 2 ran NB1–NB67 at 8f1daf9
  (`✔ Test run with 33 tests in 3 suites passed`): 66 caught and **NB36 survived** (a sent text taken as read), as
  the late test's rewrite had dropped round 1's check of a sent text; 2f3fba0 put the check in
  `aTextReadOnTheAndroidPhoneClearsTheSameWay`, and NB36 was caught there (`run-nb-r2-extra.sh`).
- `bash <scratch>/mut-targets.sh <scratch>/nf3` (each entry's `from` exactly once in its file): `entries 999, bad 0`
  at a6e027d (round 2: `entries 994, bad 0`, first `bad 1`: NB26's target held backticks, which the script's double
  quotes cannot carry; shortened).
- **Not run:** the full mutation smoke (as the task says).
- Round 1 rewrote the targets of NB8, NB9, NB19–NB21, NB25, NB27 and reassigned NB36 (`readOnAndroid` removed), NB37
  (the `CURSOR_INVALID` reset removed: now a mutant that puts it back) and NB38 (`storedTextsGone` removed: now a
  Reply that reads nothing).
- Round 2 reassigned the entries whose code it removed: NB24–NB26 (the notification-thread match and the shared
  thread: now held-only removal and the open before the texts are known), NB34 (`noticed`: now the recovery's
  `arrived`), NB46 and NB47 (`readThrough`: now the fold's order and the late event); NB10 and NB38 follow renames.
- The re-review retargeted NB46 (the fold's order, on its own line now), NB47 (both `arrived` calls of the event
  path), NB58 and NB59 (the event's two guards, now one line each) and added NB68–NB72.
- `claude/nf3-shell` (D38 item 3, §14) retargeted NB8 (`missedCallsSeen(in:)` in `refresh`), NB9 (the seen calls
  removed), NB40 (the call log's list sees every unseen call, listed or not) and NB50 (the lists counted under a sheet),
  and **retired NB44 and NB70–NB72**: the code they mutated (the appearance rule for no call log) is gone. Their rows
  below keep the a6e027d results; the NB entries ran again with the NS entries at 81e16a7 (§14).

| Id | Mutation | Clone | Run (exit) | Failing tests |
|---|---|---|---|---|
| NB1 | the badge adds 0 instead of the missed calls | a6e027d | exit 1, 14 issues | `aBadgeNotShownIsSetAgain`, `aFileThatCannotBeReadIsNeverReplaced`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB2 | the clamp at 0 removed (a negative count) | a6e027d | exit 1, 2 issues | `theBadgeIsNeverNegative` |
| NB3 | a missed call already unseen added again | a6e027d | exit 1, 1 issue | `duplicatesAreCountedOnce` |
| NB4 | the conversations shown not read | a6e027d | exit 1, 45 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aFileThatCannotBeReadIsNeverReplaced`, `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread`, `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadClearsThatThreadOnly`, `recoveredTextsCountedInTheSummaryComeInLateToo`, `theMarksSurviveARelaunch`, `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB5 | a mark covers every text of its conversation, later ones too | a6e027d | exit 1, 6 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB6 | texts read since the last refresh not reported (their notices would stay) | a6e027d | exit 1, 5 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly` |
| NB7 | the Android read flag ignored | a6e027d | exit 1, 21 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges` |
| NB8 | the shown missed list sees nothing | a6e027d | exit 1, 16 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB9 | the seen missed calls kept | a6e027d | exit 1, 14 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB10 | a text without a conversation id, or read before the texts are known, never read here | a6e027d | exit 1, 11 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `aThreadOnScreenReadsTextsAsTheyArrive`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `theBadgeIsNeverNegative` |
| NB11 | the store's `clear()` keeps the read state and the file | a6e027d | exit 1, 6 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB12 | `clear()` keeps the texts counted (the next pairing's badge at once) | a6e027d | exit 1, 3 issues | `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB13 | the badge set before the texts can be counted | a6e027d | exit 1, 4 issues | `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB14 | the badge set again when unchanged | a6e027d | exit 1, 6 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `aBadgeNotShownIsSetAgain`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `unpairClearsTheMarksAndTheBadgeIsZero` |
| NB15 | texts countable without a session or the phone's status | a6e027d | exit 1, 3 issues | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage`, `theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded` |
| NB16 | the missed calls not written to the file | a6e027d | exit 1, 7 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aSyncThatCannotResumeKeepsTheMarks`, `theFileRoundTripsWithinItsBounds`, `theMarksSurviveARelaunch` |
| NB17 | a file that cannot be read taken as none (and so replaced) | a6e027d | exit 1, 6 issues | `aFileThatCannotBeReadIsNeverReplaced` |
| NB18 | a write while the file cannot be read | a6e027d | exit 1, 8 issues | `aFileThatCannotBeReadIsNeverReplaced`, `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB19 | the marks made while the file could not be read not merged | a6e027d | exit 1, 3 issues | `aFileThatCannotBeReadIsNeverReplaced`, `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB20 | a mark lowered | a6e027d | exit 1, 2 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB21 | no bound on the conversations | a6e027d | exit 1, 6 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB22 | a file beyond its bounds read | a6e027d | exit 1, 2 issues | `theFileRoundTripsWithinItsBounds` |
| NB23 | any notice kind taken for a text (a draft removed) | a6e027d | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB24 | a thread shown removes the notices of texts it does not hold | a6e027d | exit 1, 5 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB25 | a thread shown removes none of its texts' notices | a6e027d | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds`, `openingAThreadRemovesItsTextNoticesOnly` |
| NB26 | an open before the texts are known raises the mark (over texts not held yet) | a6e027d | exit 1, 5 issues | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB27 | a seen missed call's notice kept | a6e027d | exit 1, 2 issues | `seenMissedCallsRemoveExactlyTheirNotices` |
| NB28 | the sweep removes unread texts' notices | a6e027d | exit 1, 4 issues | `aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt`, `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB29 | the summary swept while texts are unread | a6e027d | exit 1, 2 issues | `theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread` |
| NB30 | a new missed call never counted | a6e027d | exit 1, 30 issues | `aFileThatCannotBeReadIsNeverReplaced`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextReadOnTheAndroidPhoneClearsTheSameWay`, `duplicatesAreCountedOnce`, `openingAThreadClearsThatThreadOnly`, `openingTheMissedListSeesTheMissedCallsItShows`, `theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls`, `theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges`, `theMarksSurviveARelaunch`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB31 | the conversations list ignores what was read here | a6e027d | exit 1, 7 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aSyncThatCannotResumeKeepsTheMarks`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `openingAThreadClearsThatThreadOnly`, `theMarksSurviveARelaunch` |
| NB32 | a text that came in late counted read | a6e027d | exit 1, 10 issues | `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB33 | a late text stays unread after its thread is read again | a6e027d | exit 1, 4 issues | `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB34 | a recovered text new to this iPhone never flagged late | a6e027d | exit 1, 6 issues | `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain`, `recoveredTextsCountedInTheSummaryComeInLateToo` |
| NB35 | a sent text among a conversation's received ids | a6e027d | exit 1, 1 issue | `openingAThreadClearsThatThreadOnly` |
| NB36 | a sent text taken as read (what the sweep asks) | a6e027d | exit 1, 1 issue | `aTextReadOnTheAndroidPhoneClearsTheSameWay` |
| NB37 | `CURSOR_INVALID` drops the marks | a6e027d | exit 1, 3 issues | `aSyncThatCannotResumeKeepsTheMarks` |
| NB38 | a Reply reads nothing (once the texts are known) | a6e027d | exit 1, 3 issues | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| NB39 | the call log's sync never lists its calls | a6e027d | exit 1, 10 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB40 | every unseen call seen, listed or not | a6e027d | exit 1, 9 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB41 | a call whose row may not be written yet listed | a6e027d | exit 1, 5 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB42 | the call log's `dataset_changed` ignored | a6e027d | exit 1, 8 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `openingTheMissedListSeesTheMissedCallsItShows` |
| NB43 | a call of this session taken as written at once | a6e027d | exit 1, 5 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB44 | no call log served: nothing ever seen (retired by `claude/nf3-shell`) | a6e027d | exit 1, 8 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB45 | a badge not shown never set again | a6e027d | exit 1, 1 issue | `aBadgeNotShownIsSetAgain` |
| NB46 | the marks of conversations read early raised over a text not shown (the fold's order reversed) | a6e027d | exit 1, 4 issues | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB47 | no received event flagged late (a late one, a reused id) | a6e027d | exit 1, 4 issues | `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread`, `aReplyReadsItsConversationUpToTheTextRepliedTo`, `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain`, `aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain` |
| NB48 | the list's thread counted under a sheet | a6e027d | exit 1, 2 issues | `aThreadCountsOnlyWhileNothingCoversIt` |
| NB49 | the notice sheet's thread counted under the call screen | a6e027d | exit 1, 1 issue | `aThreadCountsOnlyWhileNothingCoversIt` |
| NB50 | Recents counted under a sheet | a6e027d | exit 1, 2 issues | `theRecentsListCountsOnlyWhileNothingCoversIt` |
| NB51 | texts countable while the SMS sync has pages left (the cap, a refusal) | a6e027d | exit 1, 3 issues | `neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage` |
| NB52 | the conversation just read evicted first | a6e027d | exit 1, 9 issues | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB53 | a conversation read again not made the one read last | a6e027d | exit 1, 6 issues | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged`, `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead` |
| NB54 | the file loses the order | a6e027d | exit 1, 3 issues | `atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead`, `theFileRoundTripsWithinItsBounds` |
| NB55 | a late text replied to stays unread | a6e027d | exit 1, 1 issue | `aReplyReadsItsConversationUpToTheTextRepliedTo` |
| NB56 | a call of an earlier session waits for a change its session lost | a6e027d | exit 1, 1 issue | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` |
| NB57 | a recovered text the store held before (a backlog event's) flagged late | a6e027d | exit 1, 2 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt` |
| NB58 | an event of a text at or below the sync mark flagged late | a6e027d | exit 1, 1 issue | `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| NB59 | an event of a text an earlier process notified flagged late | a6e027d | exit 1, 1 issue | `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` |
| NB60 | a Reply before the texts are known raises the mark | a6e027d | exit 1, 4 issues | `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB61 | the marks of conversations read early never raised | a6e027d | exit 1, 3 issues | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB62 | the marks of conversations read early raised before the texts are known | a6e027d | exit 1, 4 issues | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead`, `openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds` |
| NB63 | a missed call already seen when its notice would be posted, posted | a6e027d | exit 1, 1 issue | `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB64 | a text read as it came in posted | a6e027d | exit 1, 3 issues | `aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt`, `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB65 | the summary posted with nothing unread | a6e027d | exit 1, 1 issue | `theSummaryIsNotPostedOnceNoTextIsUnread` |
| NB66 | an order-only change not written | a6e027d | exit 1, 1 issue | `anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged` |
| NB67 | a file with more conversations than the bound read | a6e027d | exit 1, 1 issue | `theFileRoundTripsWithinItsBounds` |
| NB68 | a later SMS that reuses a deleted row's id, notified as new, not flagged (read by the old mark) | a6e027d | exit 1, 1 issue | `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread` |
| NB69 | the fold not run again once stopped below a text not shown | a6e027d | exit 1, 2 issues | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead` |
| NB70 | no call log: a missed call that comes in while the list stays shown seen (retired by `claude/nf3-shell`) | a6e027d | exit 1, 3 issues | `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB71 | no call log: the list shown again not counted as appearing (retired by `claude/nf3-shell`) | a6e027d | exit 1, 4 issues | `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync`, `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |
| NB72 | the status's lack of a call log kept after it changed (retired by `claude/nf3-shell`) | a6e027d | exit 1, 1 issue | `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` |

- **Result:** 72 of 72 compiled and failed the tests named, all at a6e027d (the clone clean after each restore).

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
| 14 | Review round 2: `swiftc -parse App/SimCompanion/Calls/PhoneCenter.swift`; `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3`; `<scratch>/mutrun/r2/run-nb-r2.sh` | exit 0; syntax OK; `entries 994, bad 0`; 66 of 67 caught at 8f1daf9, NB36 survived; NB36 again at 2f3fba0 (`run-nb-r2-extra.sh`): caught (superseded by row 17) |
| 15 | Re-review: `cd apps/ios && nice -n 10 swift build --build-tests`, `swift test --skip-build --filter 'ReadStateTests\|ReadNoticesTests\|ShownScreensTests'` | `Build complete!`; `✔ Test run with 35 tests in 3 suites passed` (a6e027d) |
| 16 | Re-review: `nice -n 10 swift test --skip-build` (whole package) | a6e027d: `✔ Test run with 742 tests in 71 suites passed`; no compiler warning in the build of the changed files |
| 17 | Re-review: `swiftc -parse App/SimCompanion/Calls/PhoneCenter.swift`; `bash -n scripts/mutation-smoke.sh`; `bash <scratch>/mut-targets.sh <scratch>/nf3`; `<scratch>/nf3-r3-tools/run-nb-r3.sh` | exit 0; syntax OK; `entries 999, bad 0`; NB1–NB72 at a6e027d: 72 of 72 caught, none failed to build (§6) |

## 8. What is not verified, and the device test plan

**Not verified:**
- **Nothing ran on a phone.** No badge was set and no notice was removed on a real iPhone.
- **App code was only compiled**, by the CI's Debug simulator build; Release is not compiled by CI, and Release has no
  `PhoneCenter`. Unverified at run time: `PhoneCenter`'s screen tracking (`shownNow`, `presentations` as the covering
  count), `followReadState`, `followTextsSettled`, the call-log hooks, the Reply hook, the notice removal, `post`'s
  `needsPosting` check (review round 2), `screensHidden` (the re-review), `setBadge` and `onAuthorized`.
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
- **The shell's glue** (`claude/nf3-shell`, §14): that `onAppear`/`onDisappear` of the shell's thread, its Recents
  in a tab of the `TabView`, and its sheets and the tour overlay come as `ShellReadScreens` assumes (a view's
  appearance at most repeated, a sheet's appearance and disappearance paired), and that `onChange` of the Recents mode
  reaches a view in a tab not shown (`update` ignores it then) [I].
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
4c. With the Android phone's call-log permission off (no call log served; D38 item 3, `claude/nf3-shell`), in the
   product shell (live): Calls shows the header "Full call history isn't available" and the missed calls instead of
   the call log, with no All / Missed control. A missed call while it is on screen gets no notice and does not count
   (`NOTIFY not posted kind=missed_call reason=seen`). Go to another tab, get a missed call: its notice comes and the
   badge rises; open Calls: it is seen, its notice goes and the badge drops (`PHONE missed calls seen count=1`). Open
   the keypad over Calls and get a missed call: notice and badge; close the keypad: seen. In the development Recents
   with no call log: a missed call is never seen there.
4d. In the product shell (live), as steps 2 and 4: open a conversation with unread texts: its count, the badge and its
   notices go as in the development views; a text that comes in while it is on screen gets no notice; open the
   composer, the pair step or the link details over it and get a text: notified and counted until the sheet closes.
   In the sample phone nothing of the live phone's badge, counts or notices changes.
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
3. **Missed calls when the Android phone serves no call log** (its call-log permission not granted): **answered by
   owner decision D38 item 3** («فهرست جدا نشان داده شود (پیشنهادی)»): the shell's Recents shows them in a list of
   their own, and a missed call counts as seen once the list that shows it is on screen; built on `claude/nf3-shell`
   (design 6, §14). The question as it was: Recents showed nothing, the missed calls noted when Recents appeared counted
   as seen then; keep that, or a list of their own (the store's `missedCalls`)?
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
- Mutation ids **NB1–NB72** are appended after NR24 (NB56 sits with NB39–NB44, the missed-call group; NB57–NB67,
  review round 2, after NB55; NB68–NB72, the re-review, after NB67).
- Review round 2 removed `ConversationStore.readThrough(conversation:)`, `ConversationStore.noticed(_:)` and
  `ReadState.readThrough` (all added in round 1, never on `main`) and added `ConversationStore.needsPosting(_:)` and
  `ReadState.isUnseen(_:)`; `ReadNotices.conversation` lost its `token:` and `through:` parameters. Round 2 changed no
  pinned dev-UI file (`PhoneCenter.swift` is not pinned). The re-review added `ReadState.missedListHidden()` and
  `PhoneCenter.screensHidden()` and changed what `ReadState.noCallLog()` means (the status at the next refresh); no
  pinned file either.
- `ConversationStore.init` gained a `readMarks:` parameter with a memory default: existing callers and tests are
  unchanged. `Conversation.unread` now leaves out texts read on this iPhone (with no marks it is the same as before).
- `claude/nf3-shell` (§14): no pinned dev-UI file changed (`PhoneView.swift` and `MessagesView.swift` keep their calls;
  `PhoneCenter.swift` is not pinned). Removed: `ReadState.noCallLog()`, `missedListHidden()`. Changed:
  `ReadState.missedCallsSeen(in:)` (default: the call log's list, as before), `refresh(_:visible:missedLists:)` and
  `ConversationStore.refreshReadState(visible:missedLists:)` (the `missedListOpened:` forms stay, for the call log's
  list), `ShownScreens` counts by `ReadScreen`. `ShellSource` now refines `ShellReadSink`: a new source must implement
  `readScreen(_:shown:)`. Four new Shell strings in all seven languages: if D34's removal of zh-Hans, id and ur lands
  first, their entries go at the merge.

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
| 4 (high) | No call log served, Recents on screen: the missed call was seen in the refresh before its notice, which was posted anyway and stayed | `post` skips a notice that `needsPosting` drops: a missed call no longer unseen (`ReadState.isUnseen`) | `aMissedCallSeenAsItComesInIsNotPosted` (reworked and renamed by the re-review, §13) | NB63 |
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

## 13. Re-review of round 2 (an independent reviewer read a3642c7)

The reviewer found the five round-2 findings closed (probes a–d and f pass), one regression and two smaller issues.
Fixed in a6e027d (code, tests, mutation entries) and the commit that adds this section (docs). The probes (e and g,
scratch only) were not committed; each became a test of `ReadStateTests`.

| # | Finding | Fix | Tests | Mutation entries |
|---|---|---|---|---|
| 1 (high, regression of round 2) | A new SMS that reuses a deleted row's id while connected got no notice and was not counted: round 2's guard (`id > syncedThrough`) skipped `arrived`, the old mark covered it, and `needsPosting` dropped its notice (probe e: `posted: [] unread: 0`) | The `sms_event` path calls `arrived` when the store notifies the event as new (`eventNotice` returns its `.message`), or, whatever its notice, when it is above the sync mark and not notified by an earlier process (design 3); known edges and WS-I §3 now agree that the id can be reused | `aNewTextThatReusesADeletedRowsIdIsPostedAndUnread` (posted, unread, read when its thread is read again); `aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain` stays green | NB47, NB58, NB59 (retargeted), NB68 |
| 2 (low) | Texts above where `foldEarlyReads` stopped stayed read in memory only: `readEarly` was cleared after one pass, so once the text it stopped at was read on the Android phone no fold ran again, and a relaunch counted the shown text unread (probe g) | A conversation stays in `readEarly` and is folded again at each refresh while a text read here lies above its mark (design 5) | `aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead` (the probe: mark 600 once 300 is read on the Android phone, nothing unread after a relaunch; before that, the documented edge) | NB46 (retargeted), NB69 |
| 3 (low) | No call log served: a missed call that came in while Recents was shown was seen at once, though Recents shows nothing without a call log: no notice, no badge | With no call log served, only the calls noted when Recents appears are seen (`ReadState.missedListHidden`, called by `PhoneCenter.screensHidden` when Recents goes, is covered, or the app comes back to front; `noCallLog` is the status at the next refresh only); a call that comes in while it stays shown keeps its notice and counts until it appears again (design 6). No missed-calls list added (the Recents redesign is D36's); owner question 3 reworded | `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears` (replaces round 2's `aMissedCallSeenAsItComesInIsNotPosted`, whose case it keeps: a call noted before the list appears is seen in the refresh before its notice); `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` (the list left, then shown again) | NB44, NB63, NB70–NB72 |

Changed in the re-review: `ReadState.swift` (`foldEarlyReads`, `noCallLog`, `missedListHidden`, `refresh`, `clear`),
`ConversationStore.swift` (the `sms_event` path), `PhoneCenter.swift` (`screensHidden`, `recentsDisappeared`,
`sceneBecameActive`), `ReadStateTests.swift`, `scripts/mutation-smoke.sh`. No pinned dev-UI file changed. Owner
question 3 reworded (§9); the others unchanged.


## 14. NF-3 in the product shell, and D38 item 3 (branch `claude/nf3-shell`)

- **Branch:** `claude/nf3-shell`, from local `main` 4b1c9a30 (the UI preview, D36/D37 and NF-3 merges). Tasks #114
  (NF-3 in the shell) and #113 (owner decision D38 item 3). Commits 99ca8e8 (the read state's lists of missed calls),
  3dad3fd (the shell's screens), 81e16a7 (Recents without a call log) and the commit that adds this section (docs).
  Debug builds only (D21), as the rest of the shell.
- **Status words:** the pure parts (`ReadState.swift`, `ConversationStore.swift`, `ShellReadScreens.swift`,
  `RecentsPresenter.swift`, `DemoShellSource.swift`) **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the Linux host
  only**; the App glue (`PhoneCenter.swift`, `LiveShellSource.swift`, `ShellReadReporting.swift`, the shell's views)
  **IMPLEMENTED**, checked here with `swiftc -parse` only, BUILD_VERIFIED by the branch CI's simulator build (§14.6).
  **Nothing ran on a phone.**

### 14.1 NF-3 in the shell (task #114)
- **What a view tells.** The shell's thread (`ShellThreadView`) tells, while on display, that it shows its
  conversation (`ShellReadScreens.thread(address)`: `.thread(PhoneFormat.matchKey(address), inNoticeSheet: false)`, the
  same key and count as the development `ThreadView` of the messages list). The shell's Recents tells which list of
  missed calls it shows (`RecentsMode.screen`: the call log's, or the list of their own, 14.2). The shell's own sheets
  and overlays tell that they cover them: the forward sheet (thread), the compose sheet (thread list), the pair step
  and the keypad (root), the link details (banner), the guided tour's overlay and its paged sheet.
- **The rule is in `ShellReadScreens`** (SimCompanionShell, host-tested; the views only call it through two modifiers,
  `ShellReadReporting.swift`): each view passes its own token; an appearance is told once however often SwiftUI repeats
  it; a disappearance only after the appearance was told; a change of what a view shows (Recents changing mode) is the
  old screen going and the new one appearing, and is told only for a view on display (SwiftUI tells a change also to a
  view in a tab not shown); while any shell sheet or overlay is open the screens under it count as gone, and they are
  told again once the last one has closed; a view that comes and goes under a sheet is not told.
- **Where the reports go.** Every `ShellSource` is a `ShellReadSink`. `LiveShellSource.readScreen` passes them to
  `PhoneCenter.screenAppeared` / `screenDisappeared`, which count them in the same `ShownScreens` as the development
  views and then follow the read state (`followReadState`) or forget what was hidden (`screensHidden`), exactly as
  `threadAppeared` / `recentsAppeared` (which now call them): reading a thread or seeing missed calls in the shell
  clears the unread counts, sets the app badge and removes the delivered notices as the development screens do. A
  thread open in the shell and in a tapped notice's sheet is counted under its own key each (the list's and the
  sheet's), one count per view, so it is neither counted twice nor released early; two views of one conversation (or a
  development and a shell view while the root switches) are two counts of one key. Whether the app is in front, the
  call screen about to come up and a Phone-app call's SIM choice stay `PhoneCenter`'s rule for both surfaces.
- **The sample phone** (`DemoShellSource.readScreen`) notes the reports (the newest 64, `readReports`). It has no
  `PhoneCenter` (the shell lint's `demo` class keeps a Demo file from naming it). Until `claude/sample-read-marks` it
  changed nothing and its made-up store kept its unread texts; since then it reads that store by the live phone's rule,
  in memory only (§15).

### 14.2 Recents without a call log (task #113, owner decision D38 item 3)
- **Mode** (`RecentsMode.of`): the list of their own while the Android phone's last status does not list
  `CALL_LOG_SYNC`, linked or not; the call log (D36's All / Missed) when it does, before any status, and on the sample
  phone.
- **The list** (`RecentsPresenter.missedList`): a header ("Full call history isn't available", why, and "Allow it in
  2Tell on that phone."), the store's `missedCalls` newest first (a tie: the later report first) as Recents' missed
  rows (tap calls back while offered, info button, context menu), and one line for the missed calls not seen that the
  store no longer holds (`ConversationStore.unseenMissedCallsNotHeld`: noted by an earlier process, or beyond the
  store's 50), hidden while searching. Empty states: "No missed calls", "No results" while searching, or "Not shared by
  your Android phone" with the default-phone-app reason when no call events are served either. Not linked: the reason
  above, the rows held stay. No All / Missed control in this mode. Four new Shell strings
  (`recents.missed_only.title`, `.detail`, `.earlier` (plural), `.earlier.detail`), seven languages.
- **Seen** (design 6, revisited): `ReadState.missedCallsSeen(in:)` takes the lists on display. The call log's list sees
  the calls its sync listed (unchanged); the list of their own sees every missed call not seen, since its rows and its
  earlier line together show every one (`theCallsAnEarlierProcessNotedAreOneLineUnderTheRows` checks that the rows and
  the line add up to the unseen count), also one that comes in while it is on display (no notice). A Recents that shows
  the other mode sees nothing it does not show; with no call log the development Recents sees nothing (known edges).

### 14.3 Tests (host, Linux)
- `ReadStateTests.swift`: `withNoCallLogOnlyTheListOfTheirOwnSeesTheMissedCalls` (replaces
  `withNoCallLogTheRecentsListSeesTheMissedCallsNotedWhenItAppears`: the call log's list with no call log sees
  nothing; the list of their own sees the call before its notice is posted and one that comes in while it is shown;
  covered or gone: counted and posted; a call without a reference always posted),
  `theListOfTheirOwnSeesTheCallsOfAnEarlierProcessToo`, `aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync` (its
  no-call-log step now through the list of their own), `theBadgeIsNeverNegative` (no `noCallLog`);
  `ShownScreensTests`: `eachMissedCallsListCountsOnItsOwn`, `aThreadByScreenIsTheSameCount`.
- `SimCompanionShellTests/ShellReadScreensTests.swift`: suite `ShellReadScreensTests`
  (`aViewIsToldOnceAndReleasedOnlyAfterItWasTold`, `theShellsThreadIsTheMessagesListsConversation`,
  `theShellsSheetsCoverTheScreensUnderThem`, `aRecentsModeChangeIsTheOldListGoingAndTheNewOneAppearing`,
  `theShellAndTheDevelopmentViewsShareOneCount` (a sink that counts as `PhoneCenter` does, with development calls and
  a notice sheet's thread mixed in), `theSamplePhoneNotesTheReportsAndChangesNothing` (since §15 `theSamplePhoneNotesTheReports`; the real `DemoShellSource`: its
  badge counts, unread counts and unseen calls unchanged)); suite `RecentsWithoutCallLogTests`
  (`theModeFollowsTheServedCallLog`, `theRowsAreTheMissedCallsNewestFirstUnderAnHonestHeader`,
  `theCallsAnEarlierProcessNotedAreOneLineUnderTheRows`, `itsEmptyStatesSayWhy`). Synthetic numbers in
  +1 202 555-01xx only.

### 14.4 Mutation entries
NB8, NB9, NB40 and NB50 retargeted, NB44 and NB70–NB72 retired (§6). New, all `swift_suite`:

| Id | Mutation | Result |
|---|---|---|
| NS1 | the list of their own sees only what the call log's sync listed | caught (81e16a7) |
| NS2 | no earlier line (unseen calls not held counted 0) | caught (81e16a7) |
| NS3 | the earlier line counts the held calls too | caught (81e16a7) |
| NS4 | every list of missed calls counted as the call log's | caught (81e16a7) |
| NS5 | a list of missed calls never released | caught (81e16a7) |
| NS6 | a notice's sheet does not cover the lists | caught (81e16a7) |
| NS7 | `ReadState.refresh(…missedListOpened:)` takes the list of their own | caught (81e16a7) |
| NS8 | `ConversationStore.refreshReadState(…missedListOpened:)` takes the list of their own | caught (81e16a7) |
| NS9 | a view's repeated appearance told again | caught (81e16a7) |
| NS10 | a view's own earlier report not found (counted twice) | caught (81e16a7) |
| NS11 | a view gone stays registered | caught (81e16a7) |
| NS12 | a change told for a view not on display | caught (81e16a7) |
| NS13 | a second sheet hides the screens again | caught (81e16a7) |
| NS14 | the screens shown again while another sheet still covers them | caught (81e16a7) |
| NS15 | a view told while a sheet covers it | caught (81e16a7) |
| NS16 | a sheet hides nothing | caught (81e16a7) |
| NS17 | the screens never shown again after the last sheet | caught (81e16a7) |
| NS18 | the shell's thread not keyed as the messages list's conversation | caught (81e16a7) |
| NS19 | the sample phone reads its own texts | caught (81e16a7); retired in §15, where that reading became the rule |
| NS20 | the list of their own only when the status serves nothing | caught (81e16a7) |
| NS21 | the list of their own before any status | caught (81e16a7) |
| NS22 | the view tells the call log's list in either mode | caught (81e16a7) |
| NS23 | a tie in time: the earlier report first | caught (81e16a7) |
| NS24 | the earlier line shown while searching | caught (81e16a7) |
| NS25 | the store's earlier line never passed | caught (81e16a7) |
| NS26 | no reason when no call events are served | caught (81e16a7) |
| NS27 | an empty state over the earlier line | caught (81e16a7) |

How they ran: `scripts/mutation-smoke.sh` copied, in a clean clone of 81e16a7 (`git clone . <tmp>/nf3s-mut`), to
`scripts/mutation-smoke-nf3s.sh` (untracked there) with a skip list that keeps the NS and NB entries only (95: NS1–NS27
and NB1–NB69 less NB44) and a baseline of `swift_suite` only, the one suite they use; run under `nice -n 10`; nothing in
the worktree was edited while it ran. The script's own literal replace, its whole `swift test` per entry, its revert
check and its unchanged-tree check. Result: baseline `swift_suite: pass`; **95 of 95 caught**, each
reverted; `main working tree unchanged: true`; exit 0 (NS1–NS27 caught, NB1–NB69 less NB44 caught).

### 14.5 Commands and real results (2026-12-07, Linux cloud container, Swift 6.4.3)

| # | Command | Result |
|---|---|---|
| 1 | `cd apps/ios && nice -n 10 swift build --build-tests` | `Build complete!` (after the test edits; the first build failed in `ReadStateTests.swift` only, on the removed `noCallLog` / `missedListHidden`, fixed) |
| 2 | `nice -n 10 swift test --skip-build --filter 'ShellReadScreensTests\|RecentsWithoutCallLogTests\|ReadStateTests\|ShownScreensTests\|ReadNoticesTests\|RecentsPresenterTests'` | one failure first (`theListOfTheirOwnSeesTheCallsOfAnEarlierProcessToo` expected an empty file where empty marks delete it; the expectation fixed), then `✔ Test run with 38 tests in 3 suites passed` (the Phone suites) and the shell suites passed |
| 3 | `nice -n 10 swift test` (whole package) | `✔ Test run with 235 tests in 39 suites`, `284 tests in 26 suites`, `326 tests in 31 suites`, `76 tests in 11 suites`, `32 tests in 2 suites`, `27 tests in 1 suite passed` (980 tests); no failure |
| 4 | `swiftc -parse` on the ten changed or new App files (`PhoneCenter.swift`, `RecentsView.swift`, `LiveShellSource.swift`, `ThreadListView.swift`, `ThreadView.swift`, `ShellModel.swift`, `ShellRootView.swift`, `LinkBanner.swift`, `TourOverlay.swift`, `ShellReadReporting.swift`) | exit 0 (syntax only; no type check without the iOS SDK) |
| 5 | `scripts/test-ui.sh` | before the smoke's retargets: exit 1, only `[mutation_target]` for NB8, NB9, NB40, NB44, NB50, NB70–NB72; after them: `dev-ui contract: OK`, `check-l10n: ios: OK (7 languages, 364 strings and 8 plural entries …, 372 ShellKey cases)`, `shell UI: 85 files, 0 findings`, every self-test passing; exit 0 |
| 6 | `bash -n scripts/mutation-smoke.sh` | syntax OK |
| 7 | `cd <tmp>/nf3s-mut && nice -n 10 scripts/mutation-smoke-nf3s.sh --json <tmp>/nf3s-mut-result.json` (14.4) | 81e16a7: 95 entries, 95 caught, 0 not caught, 0 not reverted, `main_tree_status_unchanged: true`, exit 0 (about 25 minutes, 21:22–21:47 UTC, beside two other mutation runs on the machine) |

### 14.6 CI, and what is left open
- **CI:** the branch run of the last commit is reported in the hand-off to the coordinator (`gh run list --branch
  claude/nf3-shell`); it is the first run that compiles the App changes (the Debug simulator build).
- **Not verified:** nothing ran on a phone; the device steps are §8 4c and 4d. The shell's glue is compiled only (§8,
  "The shell's glue"). The intermediate commits 99ca8e8 and 3dad3fd were not built on their own (the tree was built
  and tested at 81e16a7 and at the head).
- **Known edges** (§2): the development Recents sees no missed call without a call log; the list of their own sees
  calls its search or scroll position hides.
- **Languages:** the four new strings are in all seven languages present at the base; D34's removal of zh-Hans, id and
  ur reached main first, so their entries were dropped when main was merged into this branch (English, Arabic,
  Persian and Turkish remain).
- **Tab badges** stay with the UI work (`ConversationStore.badgeCounts`); not drawn here.

## 15. The sample phone reads its made-up store (branch `claude/sample-read-marks`)

- **Why:** owner request (2026-12-08): in the shell's sample phone, opening an unread conversation left its unread
  count where it was. Until now `DemoShellSource.readScreen` only noted the reports (§14.1).
- **Branch:** `claude/sample-read-marks`, from `main` d143b4c5; code commit 6e54a5a8. **Status words:** the package
  parts (`DemoShellSource.swift`, `DemoDataset.swift`) **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the Linux host
  only**; the App glue (`DemoSourceAdapter.swift`: `DemoStoreChanges`) **IMPLEMENTED**, type-checked on Linux with
  stubs for two App helpers (15.3), **not built by Xcode** here. **Nothing ran on a phone.**

### 15.1 The rule
- **Same rule as the live phone, on the made-up store.** The report of a screen as it appears goes to the same
  `ConversationStore.refreshReadState` that `PhoneCenter.followReadState` calls: a thread
  (`ShellReadScreens.thread(address)`) reads every made-up text of its conversation and no other; Recents
  (`RecentsMode.of(.sample)` is the call log's list) sees the missed calls its sync listed; the list of their own would
  see every one (D38 item 3). The row's unread count, the Unread filter and the Messages tab's badge
  (`ThreadListPresenter.unreadCount`) drop while the thread is shown, as in the live shell.
- **When:** on `shown: true` only, as `PhoneCenter.screenAppeared` reads; a screen going reads nothing, and a screen
  under one of the shell's sheets is told gone (`ShellReadScreens`), so it reads nothing until the sheet closes.
  Unlike `PhoneCenter.shownNow`, the sample phone does not ask whether the app is in front: nothing comes into the
  made-up store later, so what a screen shows is read as it appears.
- **Starting state** (`DemoDataset.makeStore`): the live store's once its syncs are over. The three made-up unread
  texts count; `textsSettled()` (every made-up text is held); the one missed call of the call log is noted as not
  seen in the read state with a made-up `call_ref` (`DemoDataset.missedCallRefs`, `sample-call-<call-log id>`), as its
  `missed_call` would note it, and `callLogChanged` / `callLogRequested` / `callLogSynced` list it, so the call log's
  Recents sees it by the live rule. No `missed_call` envelope is made, so the store still makes no notice value
  (`theStoreIsBuiltThroughObserveWithoutANoticeAndWithAMemoryOnlyMark` unchanged) and its own `missedCalls` stays empty.
- **Memory only, never the live phone.** The made-up store has a `MemoryReadMarksStore` and a
  `MemorySmsNoticeMarkStore`; the sample phone has no `PhoneCenter`, notifier or file. The badge the refresh returns is
  never set: the app icon badge is the live phone's only. The read state lives as long as the `DemoShellSource`: a new
  `ShellModel` (switching back to the sample phone, `ShellRootView`'s `.id(mode)`) or a relaunch builds a new one, which
  starts from the three unread texts and the missed call again.
- **Redraw.** `DemoShellSource.store` is computed over a private `madeUpStore` and tells an injected
  `SampleStoreChanges` that it was read; after a read that changed the counts it tells `changed()`. The app passes
  `DemoStoreChanges` (`@Observable`, a `version` counter), as `LiveShellSource.store` reads `PhoneCenter.version`.
  Observation stays in the App target (Package.swift's rule for SimCompanionShell).
- **`readReports`** still keeps the newest 64 reports.

### 15.2 Tests (host, Linux) and mutation entries
- `ShellReadScreensTests.swift`: `theSamplePhoneNotesTheReportsAndChangesNothing` became
  `theSamplePhoneNotesTheReports` (the noting and its bound only); new suite `SampleReadTests`:
  `aSampleThreadShownIsReadAndTheCountsDrop` (read only on display, a report of a screen going reads nothing, only the
  thread shown, the Unread filter and the tab badge's count, the views told once per change),
  `theSampleRecentsSeesItsMissedCall` (call log's list and the list of their own; a list going sees nothing),
  `aNewSamplePhoneStartsUnreadAgain`, `nothingReachesTheLivePhone` (a live-like store with an unread text in a
  conversation of the same number and a missed call keeps its counts and its marks store is never written; the sample's
  marks are a `MemoryReadMarksStore`).
- `DemoDatasetTests.swift`: `theStoreStartsWithItsUnreadTextsAndItsMissedCallNotSeenInMemoryOnly`;
  `itHasNoCommandPath` now finds the stored `madeUpStore`.
- `scripts/mutation-smoke.sh`: NS19 retired (its planted reading is now the rule). New, all `swift_suite`:

| Id | Mutation | Result |
|---|---|---|
| NS28 | a sample thread shown reads nothing | caught (targeted run, 15.3) |
| NS29 | a screen going reads too | caught (targeted run, 15.3) |
| NS30 | a sample thread reads every conversation | caught (targeted run, 15.3) |
| NS31 | the sample Recents sees no missed call | caught (targeted run, 15.3) |
| NS32 | the views are never told of a change | caught (targeted run, 15.3) |
| NS33 | a view reading the store is not told | caught (targeted run, 15.3) |
| NS34 | the made-up missed call seen from the start | caught (targeted run, 15.3) |
| NS35 | the made-up missed call never listed by the call log's sync | caught (targeted run, 15.3) |

### 15.3 Commands and real results (2026-12-08, Linux cloud container, Swift 6.4.3)

| # | Command | Result |
|---|---|---|
| 1 | `cd apps/ios && swift build` | `Build complete!`, exit 0 |
| 2 | `swift test` (whole package) | exit 0; `✔ Test run with 240 tests in 40 suites`, `284 tests in 26 suites`, `326 tests in 31 suites`, `76 tests in 11 suites`, `32 tests in 2 suites`, `27 tests in 1 suite passed` (985 tests); no `✘` |
| 3 | `swift test --filter "SampleReadTests\|ShellReadScreensTests\|DemoDatasetTests\|DemoShellSourceTests\|RecentsWithoutCallLogTests"` | `✔ Test run with 29 tests in 5 suites passed` |
| 4 | NS28–NS35, each applied to the worktree by a scratch script (the entry's literal replace, read from the script), then `swift test --filter SimCompanionShellTests`, then the file restored and compared | 8 of 8 caught: each run `✘ Test run with 240 tests in 40 suites failed` with 1 to 12 issues (test failures, not build errors); every file restored. Not run through `scripts/mutation-smoke.sh` itself |
| 5 | `bash scripts/test-ui.sh` | exit 0: `dev-ui contract: OK (… mutation targets of scripts/mutation-smoke.sh)`, `check-l10n: ios: OK`, `shell UI: 85 files, 0 findings`, every self-test passing |
| 6 | `swiftc -parse` on `DemoSourceAdapter.swift`, `ShellModel.swift`, `ShellReadReporting.swift` | exit 0 (syntax only) |
| 7 | `swiftc -typecheck -swift-version 6 -I .build/debug` on a copy of `DemoSourceAdapter.swift` plus a stub file (`ShellKey.localized`, `ShellFormat.region`), then the same linked with the package's objects and a scratch `main.swift` that reads `ThreadListPresenter.unreadCount(source.store)` inside `withObservationTracking` and shows a thread through `ShellReadScreens` | type check exit 0; the run printed `before=3 after=1 toldViews=1`, `again told=0 unseen=1`, `recents told=1 unseen=0`, `fresh unread=3 unseen=1`. Linux only: not the iOS SDK, not SwiftUI |

- **Not verified:** the Xcode build of the App target (the branch CI's simulator build is the first that compiles
  `DemoStoreChanges` for iOS); the redraw in SwiftUI itself (a tracking pass on Linux stands in for a view body); no
  phone.
