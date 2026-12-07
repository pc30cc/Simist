# ADR-0009 — The companion's link in the background, locked, and after the process ends

- **Status:** PROPOSED (2026-12-05, coordinator). Implements ADR-0008 decision 7 ("`bluetooth-central` and state
  restoration for the GATT control link; no application keepalive in the background"), which was decided but never
  built. Owner's instruction of 2026-12-05: priority on closing S5 and on a real implementation of the iPhone's
  background and lock-screen behaviour; root cause from code and logs, not assumed iOS limits; no polling or unrelated
  activity to stay alive; key protection not lowered to ease reconnects.
- **Implementation notes (WS-B, 2026-12-05, branch `claude/ws-b-background`; decisions above unchanged):** decisions
  1–4, 5, 5a (review only), 6–10 implemented as described in `docs/workstreams/WS-B.md`. Host-verified: the liveness
  rules of decision 4 in both drivers (constants `link.liveness`: `probe_reply_ms` 10 000, `check_interval_ms` 5 000;
  LINK.md 5.1), the `synthetic_event` body (EV1 field 32, debug only), the gateway's BootReceiver and synthetic-event
  action (unit tests). iPhone App code compiled by CI only. **Not run on the phones**: every iOS behaviour this ADR
  relies on stays UNKNOWN until `scripts/mac/lk1-background-run.sh` runs with the owner. Details chosen while
  implementing: a timer that runs more than `check_interval_ms` late counts as this process's suspension (probe
  deadlines, the DEGRADED grace, the discovery timeout and reconnect attempts wait again; handshake timeouts do not);
  on entering DEGRADED one more probe is sent; the stored pairing's iPhone session never stops looking for its
  gateway (after rejected handshakes it passes the peer that kept rejecting over for 300 s at a time, amendment (g), and keeps scanning); a restored connected peripheral is reconnected by a pending connect next to the service-filtered scan.
  AccessorySetupKit not done (TN3115 note 5).
- **Evidence it starts from:** lifecycle run EV-B04-LIFE-1 (TEST_RESULTS #163): the iPhone app in the background or
  locked logged nothing, the gateway saw 16.7–18.9 s of silence, went DEGRADED, made six reconnect attempts and kept
  advertising; the app found `linkLost` only when it came back in front.
- **Note 2026-12-05 (after this ADR was written):** the S5 defect of EV-B04-LIFE-1 (a plain debug launch ran the
  unauthenticated LT1 soak) is closed for 1081d1e on the phones (TEST_RESULTS #166, EV-B04-S5FIX-1); decision 10 below
  (LT1 only with an explicit test argument, no LT1 tab in a plain launch) is still to be built (WS-B).
- **Amendment 2026-12-05, pending work of the central (PROPOSED; IMPLEMENTED and AUTOMATED_TEST_VERIFIED on the host
  only, not run on the phones):** amends decisions 3 and 5 after EV-B04-BG-1 B9 (TEST_RESULTS #173 F5); see the
  section at the end.
- **Decides:** what the companion app does with its BLE link when it is not in front, how both sides judge liveness
  then, how the link comes back after the process ends, and what the gateway does after a reboot. It does not change
  PB1, the pairing, the Noise handshakes, LS1 or the L2CAP rules of ADR-0008.

## Root cause (code and logs, cfd36b0 / 1081d1e)
1. `UIBackgroundModes` is exactly `audio` (for a CallKit call's MEDIA, ADR-0008 amendment). Without
   `bluetooth-central` iOS suspends the app shortly after it leaves the screen and "all Bluetooth-related events that
   occur while a foreground-only app is in the suspended state are queued by the system and delivered to the app only
   when it resumes to the foreground" (Apple, Core Bluetooth Background Processing). That matches the log: nothing in
   the background, `READY -> RECONNECTING on linkLost` at the moment the app came back.
2. The session (`LinkSessionModel`) is `@State` of a SwiftUI view, and `CentralLinkPort` makes a new
   `BLECentralTransport`, hence a new `CBCentralManager`, for every discovery attempt, without a restore identifier.
   Nothing outlives the view, and there is no single manager the system could restore.
3. Liveness assumes two running processes: both drivers send a Heartbeat after 5 s without sending and judge silence
   after 15 s (LINK.md 5.1), and the app sends a Ping every 5 s. A suspended app sends nothing, so the gateway ends a
   healthy LE link after ~18 s + 20 s grace. Adding `bluetooth-central` alone would not fix it: the gateway's
   heartbeats would then wake the iPhone every 5 s, a keepalive loop that ADR-0008 decision 7 and Apple's guidance
   ("Apps should not use being woken up as an opportunity to perform extraneous tasks") rule out.
4. Keys are not the cause: the companion's trust is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (readable while
   locked after the first unlock; not before it after a restart), the gateway's Keystore wrapping key has neither
   `setUnlockedDeviceRequired` nor `setUserAuthenticationRequired` (default: usable while locked), and S3/S4 already
   reconnected while the gateway was locked. No key protection changes here.

## Decisions
1. **Background mode.** The companion declares `bluetooth-central` next to `audio`. Justification for review: the app
   talks to the user's own paired gateway (a BLE peripheral) to deliver its messages and calls; it is session based
   (the user pairs and can unpair; no session without a pairing). The build check expects exactly `audio` and
   `bluetooth-central`.
2. **One link service per process.** An app-level `CompanionLinkService` (created when the process starts, also for a
   background relaunch, never by a view) owns one `CBCentralManager` created with
   `CBCentralManagerOptionRestoreIdentifierKey` = a fixed identifier (SwiftUI apps are scene based, so launch options
   carry no identifiers: the manager is created with the same identifier on every launch), the `LinkDriver`, the
   pairing and the command client. Views only observe it. Transports are per connection but share the manager.
3. **State restoration.** `centralManager(_:willRestoreState:)` records the restored peripherals and scan services.
   A restored peripheral is untrusted (ADR-0008 decision 7) and the old session keys died with the old process: a
   restored *connected* peripheral is disconnected and connected again (pending connect), so both sides run a fresh
   RECONNECT handshake; a restored scan continues. Nothing is restored from memory but the CoreBluetooth objects.
4. **Liveness: idle silence is not a failure (both phones, LINK.md 5.1 revised).** Owner, 2026-12-05: idle silence
   must not count as a definite failure; a permanent 5 s ping must not be a condition for the link to live; the
   handshake and real requests in flight keep bounded timeouts; a foreground/background notice, if any, must be
   authenticated and the logic must not depend on its arrival (the app may be suspended before it sends it); the epoch
   guard and the re-authentication rules stay.
   - **No silence rule on an idle link.** Neither driver feeds QualityDropped because nothing arrived. Link loss comes
     from the LE link (disconnect callbacks; on the iPhone they wake the app with `bluetooth-central`), from the
     gateway's service disappearing (`didModifyServices`, R21), and from an exchange that times out.
   - **Bounded exchanges.** Every exchange that expects an answer keeps a deadline: the handshake (unchanged), a Ping
     (its Pong within `probe_reply_ms`), a command (the command client's deadline, unchanged), and an event the gateway
     must know was received (it sends a Ping right after the event; the iPhone's driver answers Pings in any state,
     including when woken in the background). A missed deadline feeds QualityDropped → DEGRADED → grace → reconnect as
     today. Ping/Pong already exist in both directions: no new message is needed for liveness.
   - **Heartbeats become optional.** A side may still send a Heartbeat (e.g. the dev screen's RTT pings while the app is
     in front), but nobody requires one; the iPhone sends none and no diagnostic Ping while it is not in front.
   - **No presence message is required.** If one is added later (authenticated, inside the session), it may only tune
     policy (e.g. defer non-urgent sync); the rules above hold without it.
   - **Epoch and re-authentication unchanged.** A reconnected or restored BLE link is never a valid session: every new
     connection runs a new RECONNECT handshake and gets a new epoch; records of an older epoch are dropped as today.
   - **Renewal.** The companion renews only while its process runs and the app is in front, never in a ~10 s
     background wake; an active call still blocks renewal (D19 item 4).
5. **Reconnect while not in front.** Discovery keeps the service-filtered scan running (Apple: background scans must
   name services, duplicates merged, longer interval) and connects when the gateway is found; timers only pace work
   while the process runs, and a late timer never counts suspended time as failed attempts. A force quit stops the
   app; it is not relaunched for Bluetooth (TN3115: "App Force Quit by the user | No").
5a. **The `audio` mode stays for its one documented use only.** It is used while CallKit's audio session is active for
   a call (the MEDIA engine between `didActivate` and `didDeactivate`, ADR-0008 amendment). It is never used to keep
   Bluetooth or the app alive: no silent audio, no audio session outside a call (checked in code, ADR-0009 review).
6. **What an event does in the background.** A gateway envelope that the app handles (a message, a call, the debug
   synthetic event of decision 8) is processed in the ~10 s the system gives and, when the user would see it, posted as
   a local notification (UNUserNotificationCenter) or reported to CallKit; nothing else runs.
   *Amendment 2026-12-05 (WS-I, host-tested only):* a received SMS whose event was lost at a link drop (B3) or when
   the system relaunched the app as a new process (B7) is notified when a later page brings it, once, never for the
   history a first full sync brings; each session asks first for the rows above the newest one the iPhone knew (an
   explicit fetch, at most 10 pages of 50), so a background relaunch gets the gap in that wake when it is within those
   pages. When the iPhone's mark is below history it never received (a first full sync whose windowed first page held
   old rows or none), the fetch first searches for the first row newer than the pairing with one-row fetches (about
   2·log2 of the rows above the mark; usually in the pairing session itself) instead of walking that history. A small
   file of gateway ids and times survives the relaunch for this (MESSAGES.md §5.3 "Companion behaviour",
   `docs/workstreams/WS-I.md` §8). The synthetic test event stays never re-sent.
7. **Before the first unlock.** If the system relaunches the app before the first unlock after a restart (protected
   data unavailable), the Keychain trust is unreadable: the app waits for `protectedDataDidBecomeAvailable` and never
   treats "unreadable" as "absent" (the install check keeps its rule: an item from another install is deleted only
   when it was read and carries another install id). Nothing is moved to a weaker protection class.
8. **Synthetic test events (debug builds only).** A debug-only gateway action (intent extra or broadcast from adb,
   refused in release builds) sends `synthetic_event` records with a sequence number and the gateway's send time; the
   companion logs arrival, BLE state, authentication and whether a notification was posted. It never looks like an SMS
   or a call, and its result is never reported as one.
9. **Gateway after a reboot.** A `BOOT_COMPLETED` receiver (`exported="false"`; non-direct-boot-aware, so it runs after
   the first unlock) starts the session service only when a pairing is stored; `connectedDevice` is allowed from
   `BOOT_COMPLETED` (Android 15 forbids dataSync, camera, mediaPlayback, phoneCall, mediaProjection, microphone) and the
   app holds BLUETOOTH_ADVERTISE/CONNECT. Nothing runs before the first unlock; the trust record stays in
   credential-encrypted storage.
10. **Unauthenticated test paths.** The LT1 tab and its manual start exist only in debug builds launched with an
    explicit test argument; a plain launch shows no unauthenticated path.

## Not decided here (needs proof first)
- **AccessorySetupKit.** TN3115 (rev. 2025-09-15) note 5: "Starting in iOS 26 and iPadOS 26, only apps that use
  AccessorySetupKit to setup Bluetooth accessories will be relaunched". **Corrected 2026-12-05:** an earlier version of
  this paragraph attached note 5 to the restart row too. The live technote (re-fetched) attaches it to "App Force Quit
  by the user: No (see note 5)" and "Control Center Bluetooth button toggled: Yes (see note 5)", and to Airplane Mode
  only through note 3; "Device restarted" reads "Yes (see note 4)" (relaunch after the first unlock). So, on the
  documentation, ASK is not needed for a relaunch after a restart; it concerns a force quit (apps gain a relaunch with
  ASK) and, as written, the Control Center toggle. Research record: `docs/lab/ASK-1-accessorysetupkit-feasibility.md`.
  Its findings that matter before any proposal: declaring ASK in the Info.plist switches the whole app's CoreBluetooth
  to ASK-only (Apple staff: "mutually exclusive" with plain discovery), so it cannot be tried next to the QR flow in
  the same build; an unbonded peripheral with a rotating address (the Android default, not selectable by an app)
  cannot be tracked by iOS across rotations (Apple staff), so ASK may lose this gateway after its first rotation; the
  experiment needs a separate debug probe app. Not proposed.
- **Identifier churn (iOS 27).** Apple DTS: a non-bonded peripheral's `CBPeer.identifier` can change, also after a
  reboot or update (ASK-1 F9). Decisions 3 and 5 therefore never rely on a stored identifier: a restored peripheral is
  only tried once, next to the service-filtered scan, which is the pending event TN3115 needs for a relaunch.
- A Live Activity (iOS 26: background privileges like the foreground while one runs) is not used: it would be activity
  unrelated to what the user asked for.

## Test plan (each state on its own; synthetic events; no SMS or call)
States: app in the background (screen on); locked; gateway out of range and back; Bluetooth off/on on the iPhone (from
Settings: TN3115 "No", note 2; and from Control Center: "Yes (see note 5)", for a non-ASK app on iOS 26+ to be
measured); Bluetooth off/on on the gateway (its own adapter; the gateway must advertise again by itself, device run
20261205-125741 B4); app ended by the system (memory); force quit; iPhone restart; gateway restart.
Re-runs after device run 20261205-125741 (findings F1 and F5; state ids as `lk1-background-run.sh` and
`lk1-background-report.py` use them): the gateway's own Bluetooth off and on with the iPhone connected (B4), with no
iPhone connected (B11: the iPhone app's own session Stop and Start, its app on screen, so the iPhone's Bluetooth is not
touched and nothing on the iPhone scans while the gateway's adapter cycles; B4 and B11 keep the gateway's Bluetooth off
for the same time, one 60 s silence, so they differ only by the central), and with the gateway app's Stop pressed
while its Bluetooth is off, then Bluetooth on (nothing may reopen, advertise or reconnect while stopped; the report
fails a check if the stopped gateway does), then Start (B12); the iPhone restart three times with the capture running
across it and the one first unlock about 120 s after the lock screen shows (B9, timed by the owner's Enter), and once
with the gateway out of range until after the first unlock (B13). The report gives the gateway's adapter lines for
B4/B11/B12 with their times (reopen → advertising → READY, and whether READY came before the event after the restore),
and lock screen → first unlock → first process start, first authenticated READY and first event for B9/B13, whether
these came before the owner was asked to open the app (the READY's answer is B9/B13's pass signal, see the amendment
below), the iPhone central's connects, refreshes and first link up, and, as a diagnostic, any CONNECTING timeout after
the restart.
Per state: BLE state, authentication (RECONNECT, epoch), whether a synthetic event sent after a silence (1, 5, 15 min)
arrives, whether its notification shows, and the delay from the gateway's send to the notification; and one more
event after the state's recovery (the trigger after the owner's RESTORE step), reported apart from the silence events.
A short run first; then a longer run on battery with no debugger attached. A state not run is listed as not run.

## Consequences
- App Store review must accept `bluetooth-central` for this use; the review note above is the basis.
- The capability rows IOS_LOCKED_DELIVERY and IOS_SUSPENDED_DELIVERY move only on device evidence from this plan, and
  only for the synthetic event; SMS and calls need G2-CONTROL with a SIM.

## Amendment 2026-12-05: pending work of the central (B9)
- **Status:** PROPOSED. IMPLEMENTED in both drivers (Kotlin `:protocol`, Swift `SimCompanionProtocol`) and in the
  iPhone's App code; AUTOMATED_TEST_VERIFIED on the host only (`LinkDriverTest` / `LinkDriverTests`, mutation smoke).
  The App code is built only by Xcode and was not compiled here; nothing of it ran on a phone.
- **Evidence.** EV-B04-BG-1 B9 (iPhone restart): the new app process's background scan found the gateway
  (`BLE CONNECTING` 14:45:57.7). The driver's CONNECTING timer, armed on entry, fired at 14:46:17.4, about 9.7 s late
  (the log does not show what ran the app then): `CONNECTING -> RECONNECTING on timeout`, `attempt 1/6 in 434 ms`.
  That timeout cancelled nothing: no transport had been adopted, so nothing was closed, and the connect stayed
  pending. Most likely the back-off's timer ran only when the owner opened the app (14:46:35.7) and that attempt's
  transport replaced the pending connect, about 38 s after it began; READY followed 2 s later. That is an inference:
  the capture has no line for the attempt's scan (it lost all of this process's earlier lines too), so the attempt may
  also have run on time (about 14:46:18.0), replaced the pending connect after about 20 s, and its fresh background
  scan reported the gateway only when the app came to the front (EV-B04-BG-1, third correction). The first connect
  was pending at least about 20 s and never completed meanwhile (the gateway logged no central). The gateway
  restarted advertising at 14:45:56.969 (`android-bg.txt` line 827), 0.77 s before the iPhone's connect
  (14:45:57.736), and then advertised without a restart until 14:46:26.937 (line 828). It stops and restarts
  advertising at every 30 s DISCOVERING timeout and between reconnect attempts (gaps up to 16.6 s, e.g. 14:44:30.160
  to 14:44:46.828). Whether the connect targeted the new advertisement or the one that stopped at 14:45:56.88 (a scan
  result delivered late) is **UNKNOWN**: the log does not show the address, and a connect aimed at an advertisement
  that had stopped (if the address changed) might never complete. (Corrected in review round 4: an earlier text here
  said a new advertising address at a restart cannot explain that window.) The re-run compares the gateway's
  advertising restarts (the report's `gateway_advertising`) with the iPhone's connects, including those that replace
  the pending connect (rule (b) below). The connect issued, from a new scan, when the owner opened the app
  (`BLE CONNECTING` 14:46:35.722) reached the gateway about 0.26 s later (`central connected` 14:46:35.980). Why the
  first did not complete is **not confirmed** (iOS's scheduling of a background connect is a candidate).
  **Corrected in review (rounds 1 to 3):** earlier texts said the timer ended the connect, that it fired while the
  app was suspended, and that nothing could wake the app, and gave the 38 s as observed; the timer cancelled
  nothing, what ran the app at 14:46:17.4 is not known, the 38 s is the more likely of two readings, and the pending connect could have woken the app had it completed. Consequence: the CONNECTING
  deadline did not end B9's connect, and (a) below alone would not have changed B9's outcome. Under B9's observed
  conditions this amendment helps only if (i) a pending connect completes when it has no deadline, (ii) the gateway's
  advertising address changes, so the scan kept next to the connect reports a new peripheral and wakes the app, or
  (iii) the app runs when the 30 s refresh (e) is due, or the owner opens it. The decision no longer relies on one
  pending connect for long (e).
- **Decision 5 amended (reconnect while not in front).** (a) No deadline before the link is up: a new port input
  `linkUp` (the central's `didConnect`) arms the `connect` limit (10 s, the same constant), which then bounds service
  discovery and subscribing and is not extended when late (an exchange with the peer). (Amended 2026-12-06, below:
  that limit is now `gatt_setup`, 20 s, and `negotiate` is 15 s.) Handshake, negotiation, probe
  and command timeouts are unchanged. (b) The companion's transport keeps its service scan next to a pending connect
  until the link is up; a scan result for another peripheral replaces the pending connect. (c) The central never
  waits with nothing pending: each back-off starts with the scan running (after dropping a connect or link that no
  transport adopted); an attempt that found the peer has no deadline until link up. Attempts are still counted and
  exhaustion still ends in DISCONNECTED. (d) Pacing: a discovery or a link up during the back-off starts the
  attempt at once and a discovery connects at once (the back-off timer may not fire while the app is suspended, and
  a background scan reports a peripheral once, so after that report only a pending connect can wake the app for this
  gateway): a discovery is never held without a connect. After a connection that failed once the peer was found the
  back-off is still a real pause: the connect is issued at once with a start delay until the back-off ends, timed by
  the iPhone's Bluetooth stack (`CBConnectPeripheralOptionStartDelayKey`, public API since iOS 6), not by a timer of
  the app, so a gateway that advertises but fails every connect is retried at the back-off's pace, not at once. The
  count of such failures resets on READY and at every return to DISCONNECTED or REVOKED; a new round paces itself
  from its first failed connection. The iPhone's transport holds the gateway its scan finds (`FOUND`) and connects
  only when the driver asks. (e) Refresh: a connect still pending one discovery window (30 s) after it was issued (a
  delayed one: after its start delay), or when the app comes to the front, is re-issued: the connect is cancelled, a
  new scan starts (the iPhone stops a running scan first, since iOS reports a peripheral once per scan) and the
  first gateway it reports is connected to; not a failure and not an attempt, and nothing happens without a pending
  connect. The window counts from the connect the port actually issued (a port input `connectStarted`, with its
  start delay: a refreshed connect is issued only at the new scan's report), and every timer-driven refresh waits
  one turn of the driver's context, so a Bluetooth event queued behind the timer (a link up, a connect issued at a
  scan's report) goes first (review round 4: before, a scan report late in the window or one that woke the app with
  the timer overdue started a connect the refresh cancelled; the iPhone's clock stops in sleep, so how late a timer
  ran is no sign of a suspension). Coming to the front is `willEnterForeground`, or, when that did not mark the app
  in front, its scene becoming active (EV-B04-BG-1 B9 logged DIAG1's app-active at the owner's opening but no `LK1 app
  front`, ios-bg.txt:949-950; B7's opening logged it, line 790). A transport's deferred stop cancels only its own
  connect, never a newer transport's to the same gateway, and clears the peripheral's delegate only if it is still
  its own. A connection that completes with no owning transport (a cancel's late `didDisconnect` took its owner
  away) is cancelled at once, since the gateway serves one central and stops advertising while connected; a
  peripheral a transport connects to is no longer offered for adoption (review round 4, F3–F5; checked in a
  CoreBluetooth stand-in, not on a phone).
  (f) A Bluetooth state other than powered on (off,
  resetting, unknown) fails a transport that held the gateway, had a connect pending or had the link up, so the
  driver learns of the loss and looks again (`CentralLinkRules.bluetoothNotOn`).
  (g) Rejection back-off (EV-B04-BG-2 F7, added in review round 5). Evidence: in B12 the owner started the gateway's
  LT1 echo test first; per connection the gateway echoed one record (49 bytes) and the iPhone's Noise initiator
  rejected it (`handshake failed: noise SecureError.Rejected`); each rejection is definitive (DISCONNECTED) and the app
  restarts discovery at once for the stored pairing, so the iPhone logged 45 rejected handshakes in 78 s (one about
  every 1.8 s, about 2 000 an hour; `ios-bg.txt` 20:39:21.85 to 20:40:40.20, `restarting discovery (round 47)`).
  Decision: the central counts definitive session-setup failures in a row (a rejected handshake, Failed(AUTHENTICATE),
  or an NV1 rejection, Failed(NEGOTIATE)); after the n-th no connect starts before `min(300 000, 2 000 * 2^(n-1))` ms
  (constants.json `link.rejection_backoff`, no jitter), and each peer's failures are also counted apart
  (`LinkPort.lastPeer`, review round 7): from a peer's own 12th in a row on the port passes that peer over for one
  back-off cap, 300 s, each later failure starting its window again (`LinkPort.excludeLastPeer(forMs:)`; the iPhone
  ignores that CoreBluetooth identifier's scan reports meanwhile, in memory) while the scan goes on for any other. A
  failure of this side before the peer sent anything (the iPhone's key read) is paced but held against no peer. BLE
  failures and timeouts are transient and neither count nor reset the count. Reset (which also readmits the peers passed over): an authenticated READY,
  Stop (and the app's Start, a new driver), revoke, the app coming to the front, a new pairing
  (`resetRejectionBackoff`, called by the app before `refreshPendingConnect`). What is pending during the back-off:
  the scan, then a connect issued at once with the rest of the back-off as its start delay, timed by the Bluetooth
  stack as in (d); the back-off arms no timer, so "never wait with nothing pending" (c) holds through it, with no
  exception. Passing a peer over is the bound that does not depend on iOS honouring the start delay (UNKNOWN for a
  suspended app; if ignored, 12 rejections back to back, then one per window), but only for a peer that keeps its
  identifier (review round 7): a new identifier is a new peer, so with AOSP's rotating private address (7 to 15 min)
  up to 12 more per rotation, and no bound at all from the window if every new advertisement gets a new address and
  iOS ignores the delay (the back-off still paces when the delay is honoured). Nor does it bound the iPhone's own
  key-read failure, which passes no peer over although the gateway keeps its identifier: if iOS ignores the delay, a
  persistent Keychain fault is retried back to back (about every 2 s) for as long as it lasts (host model, review
  round 8; round 6's shared count passed the gateway over at the 12th instead). **Review round 6
  replaced the round-5 hold** (after 12 rejections in a row `start()` was refused and nothing was pending until a
  person acted): the iPhone connects to any peripheral that advertises the public service UUID and only Noise tells
  them apart, so a stray responder (the LT1 echo test of an unpaired gateway; a paired gateway refuses that test since
  c8770c7 unless a debug build was launched with `sc_link_unauthenticated`, EV-B04-BG-2 F8; or any hostile peer,
  THREAT_MODEL TB1) could force the hold, which outlasted it: the paired iPhone stayed DISCONNECTED with nothing pending,
  also with its real gateway back in range, until the owner opened the app (host model, 24 h). **Review round 7
  narrowed round 6:** with one shared count, a stray's twelve followed by one rejection, NV1 failure or key-read
  fault on the gateway's connection passed the gateway over until the owner acted; and the set of identifiers passed
  over lasted until a reset although the identifier is derived from the unauthenticated over-the-air address, so a
  peer advertising from the gateway's address got the gateway passed over after it had gone. Now a stray's failures
  are never held against the gateway (tests `aStraysRejectionsNeverPassThePairedGatewayOver`); a stray with its own
  stable identifier gets 12 connects and then one per window, and the gateway is connected at most one back-off
  (300 s) after its scan report (tests `aStrayResponderNeverKeepsTheCentralFromItsGateway`); the window ends by
  itself, and in front the gateway passed over by an address-copying peer is connected again at the first scan
  after it (tests `aPeerPassedOverIsLookedForAgainAfterItsWindow`). In the background the window's end takes effect
  only at the next new scan: a late discovery timer is armed again instead of ending the scan, and iOS reports a
  peripheral once per scan, so a peripheral already reported (and ignored) in the running scan comes back when the
  app runs for another reason, after a failure, or at the front, unless iOS reports it anew after it went away and
  came back (UNKNOWN). What a stray in range can still do: a newer scan report replaces a held or pending connect,
  keeping the rest of the start delay (this lets a delayed connect follow a gateway whose address changed, B9), so a
  stray that changes its identifier faster than the delay takes every paced connect while it stays (unpaced if iOS
  ignores the delay); once it has gone the gateway reaches READY within about one back-off (tests
  `withThePortsScanRulesAStrayKeepsTheGatewayAwayOnlyWhileItIsThere`). Keeping a held or pending connect on the last
  authenticated peer during a back-off was not chosen: when the gateway's address changes during a delayed connect,
  the connect to the old identifier never starts, a newer report could not replace it, and in the background nothing
  would re-issue it (B9). Trade-off: with the delay honoured, at most 5 attempts in any minute and 12 in about 24
  minutes, then at most one per 300 s window to that peer (12 an hour), instead of about 2 000 an hour; recovery at
  most one back-off (≤ 300 s) after the gateway accepts again, or at once when the owner opens the app (for B12's
  timing about 40 s after the LK1 start instead of 1.6 s, an estimate). Accepted: a paired gateway that itself failed
  12 times in a row (an NV1 skew fixed later, B12's echo test followed by the LK1 session on the same gateway) is
  passed over a window at a time: in front it is connected again at the first scan after its window (about 330 s at
  most), in the background at the next new scan or when the owner opens the app, perhaps sooner under a new
  identifier (whether iOS reports an unbonded gateway whose private address changed as a new peripheral is UNKNOWN).
  The iPhone's own key-read failures never pass the gateway over. What is counted (corrected in review round 5): a
  responder that does not run LK1's handshake and answers message 1 (the LT1 echo test, a malformed or hostile peer),
  an NV1 incompatibility, or a local missing key (paced, blaming no peer). Retrying at the cap for ever with no
  exclusion (at most 12 an hour) was rejected for a peer's failures: it bounds nothing if iOS ignores the delay
  (it is what the iPhone's own key-read failure gets, above). **Not covered (open):** a
  gateway with other keys or another pairing (re-paired with another iPhone, reinstalled, another gateway with this
  app) fails the companion's KK message 1 (`e, es, ss`) itself and drops the connection; the companion sees a lost
  link or an authenticate timeout, both transient, so nothing is counted as a rejection and nothing is passed over
  (tests `aGatewayWithOtherKeysIsNoRejection`; since B02/R23 step 3 each such handshake is counted as unanswered,
  diagnostics only and host-tested only: LINK.md 5.1 "Unanswered handshakes and the not-answered hint"). It stays
  paced only by the reconnect back-off and the gateway's idle pause (about 225 connections and handshakes an hour in
  a review model), so that part of EV-B04-BG-2 F7 ("a gateway
  with another key or pairing") is open. The ADR-0005 amendment 2026-12-06 (PROPOSED; DECISIONS D20 question 5)
  gives it a design: it is counted and seen (B02/R23 step 3 above, diagnostics only; the iPhone's hint, step 4, is
  held for the owner) and deliberately not bounded until the battery run and the owner's answer, neither by a
  companion pace driven by that unauthenticated count (anyone in range could then slow the recovery to a healthy
  gateway) nor by a wider rejection count (a BLE drop must stay transient). Details and logs: LINK.md 5.1 "Pending
  work", *Rejection back-off*, and "Unanswered handshakes and the not-answered hint".
- **Decision 3 amended (restoration).** A peripheral restored while a connect is pending (`.connecting`) is kept as
  the next transport's pending connect, not cancelled (no link and no session exist on it; it is the pending
  Bluetooth event a relaunch needs); only a restored connection (`.connected`) is dropped, so a new connection and a
  new RECONNECT handshake follow. A kept pending connect that completes before a transport took it over is dropped
  like a restored connection; with no session in the process it is cancelled, like the restored scan is stopped. The
  rules are the pure functions `CentralLinkRules.restored` (with `sessionWillRun`) and `restoredScanContinues`;
  `SharedCentral` only carries them out. When Bluetooth leaves powered on (off, resetting, unknown, no longer
  allowed, unsupported; `CentralLinkRules.forgetsRestored`, the same states in which a transport fails), the restored
  peripherals not yet taken over and the restored scan are forgotten: they went with the radio and no callback
  reports them (review round 5: a stale restored connection took a later link's disconnect away from its transport;
  review round 6: `unknown` was skipped, while the transports fail on it); a new scan finds the gateway. A restored BLE link is never a valid crypto session: every connection runs
  a new Noise handshake. (Amended 2026-12-06, below: a kept pending connect that ends before link up is no failed
  connection.)
- **Gateway.** It reports link up together with each connection (`GatewayLinkSession.onSubscribed`); there link up
  stands for `PeerFound` while DISCOVERING and changes nothing else, so its states, timers, pacing and logs are
  unchanged. (Amended 2026-12-06, below: link up at the central's connection, used in RECONNECTING.)
- **Not changed.** No keepalive of any kind (no audio, no periodic Ping as a condition of staying alive, no private
  API); Keychain and Keystore protection unchanged; the epoch and re-authentication rules unchanged.
- **Risks (open, for the device run).** Why the B9 connect did not complete is unconfirmed; the refresh bounds how
  long one pending connect is relied on, it does not explain it, and B9's outcome changes only through (i)–(iii)
  above. The refresh timer of a suspended app may fire late (the scan and the connect stay pending meanwhile, so a
  Bluetooth event can still wake it). UNKNOWN until run on the phones: whether iOS completes a pending, delayed or
  re-issued connect, or delivers a scan result, to a suspended app after a restart; whether it honours a connect's
  start delay while the app is suspended or the phone sleeps (if it ignores it, the connect starts at once: no
  stall, less pacing; a persistent failure of the iPhone's own key read is then bounded by nothing else, about one
  connect every 2 s while it lasts); whether the CoreBluetooth identifier of an unbonded Android peripheral changes
  after a reconnect (the gateway app stops advertising while connected and starts again after) or every 7 to 15 min
  with its private address, and whether a background scan reports a peripheral again after it went away and came back
  (the rejection back-off's exclusion bounds a peer only while it keeps its identifier, and a peer passed over comes
  back in the background only when it is reported again; review round 7, for the B12 and B9 re-runs); whether a new background scan reports the same gateway again after the running scan is
  stopped (the refresh relies on it); whether a kept restored pending connect completes; whether a connect aimed at
  an advertisement that had just stopped can complete (the advertising restarts above); whether `willEnterForeground`
  comes when the owner opens a process iOS launched in the background (B9 logged none; the scene-active fallback
  helps only if the scene's activation is reported then, as DIAG1's line was; the re-run notes whether `LK1 app
  front` and `pending connect refreshed (asked by the app)` follow DIAG1 at the RESTORE step). Known race, not a
  stall: a `didDisconnect` for a cancelled connect that arrives after a new scan reported the same gateway fails the
  new transport, and the driver retries at the back-off's pace.
- **Re-run criterion for B9 (and B13).** Pass means READY before the owner opens the app (the background report's
  `ready_before_restore_step`). The absence of a CONNECTING timeout is not a criterion any more: CONNECTING has no
  timer before link up, so it would pass even if the background connect never completed, and a GATT setup timeout
  after link up is not the F5 signature. `scripts/mac/lk1-background-report.py` (merged from main after this
  amendment's branch began, with the earlier F5 cause and the connect timeouts as its F5 check) was changed right after the
  merge with main: `ready_before_restore_step` is the pass signal per occurrence (also false when the RESTORE step was
  shown and no sign of a session came before it; null, with `ready_before_restore_step_reason`, when the app came to
  the front or left it before the READY, when an iPhone relay gap after the first unlock may hide such a line, or
  when no iPhone READY line came before the step but the gateway's READY or SYNTH lines or an authenticated event
  show a session before it; true read through the capture's restart gap, with the reason stated, when the gateway's
  READY lies in it and an authenticated background event follows before the step; the restart's lines from the
  owner's lock-screen step on: review round 4), summarised as `iphone_restart_pass`, reported and not an exit-code check (whether iOS
  completes a background connect after a restart is an observation, like event arrival); `connect_timeouts` stays a
  diagnostic, with `link_up_before_it`; it also reports the pending-work lines of LINK.md 5.1 (`first_found`,
  `connects` with their start delay and outcome, `refreshes`, `first_link_up`; from review round 4 `scans`, each
  `BLE SCANNING` with its first `FOUND` or `CONNECTING` and the delay, and `gateway_advertising`). On the run
  20261205-125741 logs its output on the earlier keys is unchanged. Report version 2 (EV-B04-BG-3 F13, F14; LINK.md
  5.1): the pass signal still judges the first authenticated iPhone READY, one-sided or not (`verdict_ready_two_sided`
  says which); the restart timings use the first READY both phones reached, a READY only the iPhone reached is
  reported apart; an event the gateway's probe Pong acknowledged without a captured `SYNTH recv` is `received: null`
  with its basis, not false; `capture_line_gaps` (each with `since` and `at`; those outside every state in
  `capture_line_gaps_outside_states`) stay a diagnostic. **Combination (written before the re-run):** the
  re-run's B9 passes only with three true B9 occurrences and a true B13; any false occurrence fails it; a null
  occurrence is repeated (one more B9 or B13), never counted as true or false.
- **Design and tests:** LINK.md section 5.1 "Pending work"; tests named there; mutation smoke KP1–KP20 / SP1–SP28
  (KB8–KB20 / SB8–SB26 before the merge with main, whose KB8–KB20 are the gateway's GATT transport); the rejection
  back-off (g): KP21–KP32 / SP29–SP41 (review round 6: KP22/SP30, KP25/SP33, KP26/SP34, KP31/SP39 retargeted to
  passing a peer over, KP32/SP40/SP41 added; review round 7: KP22/SP30, KP25/SP33, KP31/SP39, KP32/SP40 retargeted
  to the per-peer count, KP33–KP38 / SP43–SP49 added for it and the window), SP42 (restored peripherals forgotten
  also on `unknown`), the report's PB38–PB42 and report version 2's PB43–PB76 (PB13 retargeted from `ready` to
  `both`, PB48 retargeted and PB56–PB76 added in its review; PB77–PB89 added and PB62, PB63, PB70, PB73, PB76
  retargeted in its second review round) with the iPhone capture filter's PA1–PA7 and the run scripts' zsh behaviours
  PC1–PC9 (`scripts/mac/zsh-self-test.zsh`; PZ1–PZ9 on their branch, renumbered at the merge with main, whose
  SIM-CONTROL case-list entries are PZ1–PZ3), host tests only, nothing of it ran on a phone.

## Amendment 2026-12-06: the first background attempt after an iPhone restart (EV-B04-BG-3 F12)

PROPOSED, host tests only; nothing of it has run on a phone. Evidence: EV-B04-BG-3 B9 #1 (run 20261206-114230, the
first of three iPhone restarts): READY on both phones 130.5 s after the app's process started, against 12.6 s in #3.
For about 100 s the iPhone ran seconds slow (cause UNKNOWN), and the gateway cut or refused six connections in a row:
one by its 10 s subscribe guard, two by NEGOTIATE (5 s), two by its reconnect attempt's 10 s window (a central's
connection was not link up for the gateway, so the window had run since the attempt began) and one because it came
during the gateway's back-off. Each cut counted as a failed connection on the iPhone and brought back paced connects,
which iOS refused (`invalidParameters`, code not logged).

- **Decision 5(a) amended (bounded exchange limits).** `link.timeouts_ms.negotiate` is 15 s (was 5 s, now equal to
  `authenticate`), and the GATT setup after link up has its own limit `gatt_setup` (20 s), on both platforms;
  `connect` (10 s) now only bounds a reconnect attempt's scan window. The gateway's subscribe guard is the same
  `gatt_setup`, but it runs from the gateway's own `STATE_CONNECTED`, which comes before the iPhone's `didConnect`
  (about 9.8 s and 6 s before in B9 #1), so the gateway can still drop a central that the iPhone would have waited for
  (review of this change: an earlier text said it never would). All limits stay bounded and late ones are not extended
  (owner rule: authentication and exchanges keep bounded timeouts). Costs: a replayed KK message 1 (the gateway
  answers it, then waits for a Hello that never comes) holds the gateway's responder for 15 s instead of 5 s; a stray
  central that connects and never subscribes holds the gateway, which serves one central at a time, for up to 20 s
  instead of 10 s. LINK.md 5.1 "Exchange limits".
- **Gateway link up at the central's connection (amends the 2026-12-05 "Gateway" item).** The gateway reports link up
  when a central connects, before it subscribes, once per connection (`GatewayLinkSession.onCentralConnected`; at the
  subscription only if the connection was not seen). While DISCOVERING nothing changes (PeerFound still comes with the
  subscription; the proposal to arm CONNECTING at the connection was dropped in the design check). In RECONNECTING the
  central's connection is the attempt's link up: the attempt is bounded by `gatt_setup` from it, not by its 10 s window
  from the attempt's start (B9 #1 connections 5 and 6 had 3.5 s and 2.0 s left), and a connection during the back-off
  starts the attempt at once instead of being closed at its subscription (connection 8). A central that goes before
  subscribing, after its link up was reported, is a failed connect for the gateway's driver; the driver is told nothing
  more about a connection it closed itself until the central disconnects (`CentralLinkUp`, `GatewayLinkSession`,
  JVM-tested). Decided: a connection given to the driver in RECONNECTING without an attempt is still closed, since the
  session reports link up before every other connection (a subscription after its attempt ended is the only such
  case). The review of this change found that a closed connection was forgotten instead, so such a subscription was
  told as a new link up and started an attempt on the connection the driver had just dropped; fixed to the decision.
  LINK.md 5.1 "Gateway link up".
- **Decision 3 amended again (a restored pending connect that ends before link up).** The transport took such a connect
  over without the driver asking or pacing it, so its end (a failed connect, or a disconnect before `didConnect`) is
  no failed connection: nothing is reported to the driver, which stays in CONNECTING and paces nothing; the transport
  takes over the next restored peripheral, or starts a new scan whose report the driver's pending ask connects to at
  once (`CentralLinkRules.restoredConnectEnded`, Linux-tested; `BLECentralTransport` carries it out). The failed
  connect is still cancelled; a disconnect is not. Evidence: in B9 #1 the restored connects failed and each counted, so
  the following connects were paced with start delays that iOS refused. Still a new handshake on every connection; the
  restored link is never a session. LINK.md 5.1 "Restoration".
- **Why iOS refused the paced connects (option D, steps 1 and 2).** Step 1: a failed connect now logs its error's
  domain and code with its text (`BLE FAILED (connect failed: text (domain code))`), never an identifier. Step 2: a
  DEBUG-only probe, `-sc_start_delay_probe front|background` (`StartDelayProbe`, Linux-tested; `StartDelayProbeRunner`
  in the app, read only inside `#if DEBUG`): no link session runs; with a manager of its own (no restore identifier)
  the probe connects to the gateway once per step, a control without a start delay, then a whole and a fractional
  value near 1, 2.5, 5, 10 and 16 s, passed as the link passes them, and logs each outcome with the time it took under
  its own prefix (`PROBE start delay n/11 …`, never `BLE CONNECTING`). Each connect is bounded by its delay plus 10 s
  and cancelled after its outcome (not after a `didDisconnect`); the next step starts only once that cancel's
  `didDisconnect` came, or 5 s passed without one (a line says so), so a step's late disconnect is not taken for the
  next step's outcome (review of this change: after a step without an outcome the next connect went out at once).
  `background` runs it once the app is in the background. Nothing changes in release builds, and
  `SharedCentral.connect` keeps its start delays as they are (no rounding to whole seconds) until the probe has run on
  the phones. Step 3 (acting on the probe's result) is not part of this change.
- **Diagnostics (option E): few lines, once per event, no policy.** The bounded exchange timers (CONNECTING after link
  up, AUTHENTICATING, NEGOTIATING, an attempt's `gatt_setup` limit) and the back-off timer say how late they fired,
  from 1 s late on, in both drivers, never with the pause rule's words (`… fired N ms late`); the renewal, idle and
  refresh timers add nothing. Each handshake's steps get a line of their own when it finishes or ends
  (`ReportingNoiseKeyring` with the app's link clock; `Noise M as R` is unchanged). The iPhone logs `BLE send waiting
  …` once per wait for the stack that lasted at least 500 ms, or once at link end during one (`SendWaitMeter`), and a
  restart summary once per process at its first authenticated READY, yes or no only (`CentralLinkRules.restartSummary`;
  `SharedCentral` compares the restored identifiers with the READY's peripheral in memory). The gateway logs its
  subscribe time (`notifications enabled (N ms after the central connected)`; its `central connected` line is
  unchanged). The run report (`lk1-background-report.py`) does not read these lines yet, except the restored connect's
  end: a connect's outcome is `restored ended` when that line follows it (review of this change: the scan's
  `BLE CONNECTING` after it had made it `replaced`; mutation entries PB90/PB91, PB77/PB78 on their branch).
- **Design and tests (host only).** Kotlin `LinkDriverTest` and Swift `LinkDriverTests`:
  `aPeripheralReportsLinkUpAtTheCentralsConnection`, `aCentralThatConnectsDuringThePeripheralsBackOffIsUsed`,
  `thePeripheralsAttemptCountsFromTheCentralsConnection`,
  `aCentralThatGoesBeforeSubscribingEndsThePeripheralsAttempt`,
  `aRestoredPendingConnectThatEndsBeforeLinkUpIsNotAFailedConnection` (Swift), `gattSetupAfterLinkUpStillTimesOut`,
  `boundedTimersThatFireLateSayHowLateOncePerFiring`, `theReportingKeyringTimesEachHandshakesStepsOnALineOfItsOwn`;
  `:app` `CentralLinkUpTest`, `GatewayLinkSessionTest` (Robolectric: the session's mapping of the central's events to
  the driver), `LinkTestControllerLinkUpTest` (Robolectric: the link test controller's forwarding of its GATT server's
  central events to the session) and `GattServerTransportAdapterPowerTest.aCentralThatDoesNotSubscribeIsDroppedAfterTheGattSetupLimit`;
  Swift `TransportDiagnosticsTests`; the constants parity tests; the run report's self-test. Mutation entries KP1,
  KP13, KP59–KP72, KB47–KB57, SP15, SP74–SP99, PB90–PB91 (each shown to fail its suite in a throwaway copy; the full
  smoke was not run; numbered above the refusal work's ids, up to KB46, KP58 and SP73, and the run tooling branch's,
  PB43–PB89; PB77–PB78 on their branch, renumbered at the merge with it).
- **Merged with the refusal work (B02/R23 steps 1-3, 5, 6; branch `claude/merge-f12-f13`).** Both kept: on the central
  the AUTHENTICATING timer's firing logs its late line (option E), then counts the unanswered handshake (refusal step
  3), then ends AUTHENTICATING; on the gateway the driver's `closeConnection` both marks the connection as closed by the
  driver (`CentralLinkUp.closed`, nothing more reported for it) and drops the central with the service change and the
  bounded drain (refusal steps 1 and 5). The refusal's own texts now give `negotiate` as 15 s (5 s before). Tests added
  at the merge (both drivers, same names): `aLateAuthenticateTimeoutSaysHowLateAndIsStillAnUnansweredHandshake` and
  `aRefusedCentralThatStartsThePeripheralsAttemptIsDroppedAndTheGatewayPausesIdle`; the refusal test
  `aLossBeforeTheFirstHandshakeRecordIsNotCounted` waits out `gatt_setup` instead of `connect` after link up. Mutation
  entries KP73/SP100 (the AUTHENTICATING limit's late line); KB32 retargeted to the new `onCentralDisconnected`. After
  the merge's review, the refusal tests' copy of the controller's listener (`ToSession` in
  `GattServerTransportAdapterPowerTest`) also passes the central's connection to the session, as the controller does,
  so `onlyTheGatewaysOwnUiEndsTheSessionsIdlePauseEarly` covers F12's link up during the idle pause; mutation entries
  KB58/KB59 (that callback ends the pause, in the session and in the controller's listener). Host tests only.

## Note 2026-12-07: BAT-1 histories implemented, the timed series not (branch `claude/bat1-histories`)
- **Implemented (debug builds only; host tests and CI, nothing run on a phone):** the battery run's two histories of
  typed records (`docs/lab/BAT-1-design.md` §4; PRIVACY_DATA_MAP G32 and C24), the read-back after replug
  (`scripts/mac/lk1-battery-readback.sh`) and the report (`scripts/mac/lk1-battery-report.py`, which judges only whether
  the tooling worked and whether the run counts as "on battery, no debugger"; link behaviour is reported as
  observations). The histories observe: no timer, link rule, protocol field or Keychain/Keystore protection changes,
  and decision 8 is unchanged. A release build has none of it (`scripts/mac/check-release-clean.sh` in CI).
- **Not implemented: waits for owner Q1** (`docs/lab/BAT-1-design.md` §13). The design's decision 8a, a debug gateway
  that wakes itself with an exact alarm at each planned event, is not added to this ADR and has no code: no
  `SCHEDULE_EXACT_ALARM`, no alarm receiver, no arm extra. The test plan's "longer run on battery with no debugger
  attached" therefore has no timed series yet.

## Note 2026-12-07: BAT-1 timed series implemented (branch `claude/bat1-series`, owner decision D26)
- The owner answered Q1 (D26), so the design's decision 8a is implemented, debug gateway builds only: armed once over
  adb (`--es sc_synthetic_series "settle=<s>;gaps=<s>,…"`, once per launch; `--ez sc_synthetic_series_stop true` ends
  it), each planned event fired by one `setExactAndAllowWhileIdle(ELAPSED_REALTIME_WAKEUP, …)` alarm to a non-exported
  receiver (`FLAG_IMMUTABLE`, one pending alarm), at least 60 s apart, at most 24 events and 24 h. The arm is refused
  while `canScheduleExactAlarms()` is false, and a series whose next alarm cannot be exact ends; it never falls back to
  an inexact alarm. The alarm's wake lasts until the event is handed to the link, never for the probe's Pong; nothing
  is sent and no wake is held between events; the series never starts, stops or restarts a session, and a refused
  event is recorded, never re-sent. It is not a keepalive. `SCHEDULE_EXACT_ALARM`, the receiver and the series code are
  in the debug build only (`scripts/mac/check-release-clean.sh`). Host tests only; nothing ran on a phone.
- Decision 8 and every link rule, timer and protocol field are unchanged. The limitation D26 names stays with every
  battery run: the allow-while-idle alarm's short Doze allowlist and the exact-alarm permission may relax background
  limits for the debug app, so a run may look better than a release build would.
