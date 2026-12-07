# NATIVE-FEEL: how close the iPhone comes to "the SIM is in the iPhone" (D25)

- **Status:** DOCUMENTED (plan), 2026-12-06. Documentation only: no code, no build, no device run. Nothing here is
  DEVICE_VERIFIED by this document; device facts are quoted from the records named.
- **Answers:** DECISIONS D25 (1) the list of every place an iPhone user meets "their line", with status and work,
  ordered by the goal; (2) the honest limits; (3) no security rule is relaxed for the goal.
- **Read for this plan:** `origin/main` 2531fc5 (CLAUDE.md; DECISIONS D17, D21–D25; ADR-0006, ADR-0009, ADR-0010;
  PRIVACY_DATA_MAP; MASTER_SPEC §15, §18, §20; `apps/ios`); `origin/claude/ws-u-ui-ios` 7f55d00 (D17-UI-PLAN, the
  shell code); `origin/claude/sim1-record` 8434300 (the first real SIM run, SIM-CONTROL-1; **not merged to main** when
  this was written); `claude/d22-calls` and `claude/d22-contacts` (both at 8abc2c1 with no commit of their own and not
  pushed when this was written, so nothing of them could be read).
- **Method.** Apple pages were read on 2026-12-06 through the documentation JSON API
  (`https://developer.apple.com/tutorials/data/documentation/<framework>/<symbol>.json`), two Android reference pages
  and one Apple archive page as HTML. Facts that ADR-0010 confirmed the same day and that were not re-read here are
  cited with their ADR-0010 source id and URL. An absence ("no API") is never labelled [C]: it is [I].
- **Labels.** **[C]** confirmed in a primary source, with the source id of section 10 (each id has its URL there);
  **[C-DTS]** an Apple DTS engineer's answer on the developer forums (Apple staff, not reference documentation);
  **[I]** inferred; **[U]** unknown until a device test or a source; **[R]** a fact of this repository (file or record
  named). No personal data, real numbers or operator names appear here.
- **Status words in the tables:** DONE (exists in code; the verification state is given next to it), IN PROGRESS
  (branch), POSSIBLE NOW (work item NF-n in section 6), AFTER G2-MEDIA (call audio on the iPhone), AFTER A COMMERCIAL
  ROUTE DECISION (ADR-0011, D23; ADR-0011 does not exist yet on main [R]), NOT POSSIBLE (reason and source).

## 1. The answer in one table

| What the person does | With a SIM in the iPhone | Best we can reach | When |
|---|---|---|---|
| Hears the line ring | system call screen, lock screen, Watch, car | system call screen and lock screen for the ring; not the Watch | D22 calls branch, after NF-1 |
| Answers and talks | on the iPhone, AirPods, car | answers from the iPhone, AirPods or car; talks on the Android phone | talking on the iPhone: AFTER G2-MEDIA and the route |
| Sees calls in the Phone app | every call | calls that rang on the iPhone while the app ran | D22 calls branch (switch 2) |
| Finds names in Contacts | one address book | the Android contacts as a separate list | D22 contacts branch (iOS 18+) |
| Reads and answers texts | Messages | the app, plus notifications with reply on the lock screen and the Watch | NF-2 (now) |
| Uses a one-time code | AutoFill | "Copy code" on the notification | NF-4 (owner decision first) |
| Looks at the line | status bar | widget on the Home and Lock Screen; Live Activity during a call | NF-8, NF-6 |
| Talks to Siri, drives with CarPlay | yes | texts: after an ADR-0010 amendment; calls: AFTER G2-MEDIA | NF-11 |

The line can never ring after a force quit, before the first unlock after a restart, or out of Bluetooth range, and
texts never enter Messages (section 7).

## 2. Facts this plan stands on

### 2.1 What the iPhone app does today [R]
- **Debug builds only.** A Release build shows only `DiagnosticsView` and starts no link service
  (`apps/ios/App/SimCompanion/SimCompanionApp.swift`; PRIVACY_DATA_MAP scope facts).
- **Calls.** `CallController` (`apps/ios/App/SimCompanion/Calls/CallController.swift`) reports a gateway call in
  RINGING_IN to CallKit only while the app runs and only for calls the authenticated link reports; mirrors calls
  started or answered on the Android phone as `CXStartCallAction`/`CXAnswerCallAction`; sets `supportsHolding` and
  `supportsDTMF` to true whatever the gateway offers; refuses Mute and grouping; `includesCallsInRecents` follows the
  "Show calls in the Phone app" toggle, off unless the person turns it on (C3, C16). No `ringtoneSound`, no
  `iconTemplateImageData`. The caller name is the Android contact's name or the formatted number, plus the SIM label
  when there are several SIMs (`PhoneCenter.callerName`). `PhoneCenter.act` sends an in-call action through CallKit
  whenever CallKit holds the call. The app's own call screen (`InCallView.swift`) shows one call, Hold and Keypad only
  when offered, and "The call's audio stays on the Android phone". ADR-0010 (accepted design) changes this to the
  ring-only model (A1): implemented on `claude/d22-calls`, not readable yet.
- **Notifications.** `LocalNotifier.swift` posts SMS, the recovered-SMS summary and missed calls; one thread id for all
  SMS (`"messages"`); no categories, no actions, no badge set (badge permission is asked); the delegate implements only
  `willPresent`, so a tap opens the app without going to the thread. Previews show the text (PRIVACY_DATA_MAP C14; spec
  §15 wants private previews by default, an owner question in D17-UI-PLAN §14 Q8). *Since NF-2 (`claude/nf2-reply`,
  2026-12-07): one thread per conversation, a Reply action, a tap opens the thread; see NF-2's status below.*
- **Texts.** In the app only (`MessagesView.swift`); copy, "copy code", copy link; the read flag comes only from the
  Android phone (`ConversationStore`); a reply goes out on the Android phone's default SMS SIM unless the person picks
  one, not on the line the text came in on (`SimChoice.preferred`; the same on the UI branch's `ThreadView`).
  `SMS_MODIFY` (mark read, delete) is never served by the gateway.
- **Two SIMs.** SIM labels in Recents and the call screen, a SIM picker on the keypad and the composer; defaults are
  read from the Android phone and not changed from the iPhone (spec §16; D17-UI-PLAN).
- **USSD.** `UssdSheet` exists; the gateway refuses every USSD request until a consent screen exists (G15).
- **Emergency.** The gateway refuses emergency numbers (`EMERGENCY_NUMBER_REFUSED`, envelope.proto); the UI branch's
  keypad never sends them to the gateway and opens the iPhone's own Phone app (`SimCompanionShell/EmergencyNumbers.swift`
  on `claude/ws-u-ui-ios`). E1 never ran on a phone.
- **Background.** `UIBackgroundModes` is exactly `audio` (CallKit call audio only) and `bluetooth-central`; no `voip`,
  no PushKit; the build check fails otherwise (`apps/ios/project.yml`, `scripts/build-ios.sh`, ADR-0009).

### 2.2 Device facts so far [R]
- **Background link (synthetic events, debug builds, no SIM):** after an iPhone restart and one unlock, the app's new
  process reached an authenticated session without being opened, three times (EV-B04-BG-3, TR #196) and with the
  gateway out of range until after the unlock (EV-B04-BG-4, TR #198); events sent 60 s, 5 min and 15 min later reached
  the locked iPhone and were notified. Force quit: not run (needs the person; TN3115 says no relaunch).
- **SIM-CONTROL-1** (one SIM, app in front, development command screen; `origin/claude/sim1-record`, not merged):
  DEVICE_VERIFIED for that configuration: SMS sent with reports, an incoming SMS shown and notified, an outgoing call
  placed and ended, an incoming call answered, held, unheld, DTMF and ended, rejected, a missed call notified.
- **SC1-F7 (open, cause not investigated):** on the owner's iPhone CallKit refused all 5 incoming-call reports and 34
  call requests of the debug app, in the foreground; most likely the product call screen's buttons sent nothing
  (inference in EV-SIM-CONTROL-1-1). Until this is explained, **no call-related touchpoint below can be called
  working**.
- **Gates (STATE):** G2-MEDIA BLOCKED (no supported production path, ADR-0006 rev 2); G2-LIFECYCLE BLOCKED;
  G2-CONTROL has the evidence above, gate not decided.

## 3. Touchpoint inventory

### 3.1 Ringing and answering

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| A1 | Incoming ring, unlocked | system call screen, ringtone, name from Contacts | CallKit report code (debug) [R]; refused on the owner's iPhone (SC1-F7) [R] | ring on the system screen; on answer the CallKit call ends with "Another device answered the call" and continues in the app (ADR-0010 A1): `CXProvider.reportNewIncomingCall` [C N47], `CXCallEndedReason.answeredElsewhere` [C N48]; the system may refuse a report for a blocked handle or Do Not Disturb [C N47]; whether it works without `voip`: [U] (`missingVoIPBackgroundMode` exists, undocumented [C N51]) | IN PROGRESS (`claude/d22-calls`); NF-1 first |
| A2 | Ring on the Lock Screen | full-screen call, slide to answer | as A1 | CallKit's locked call UI [C, ADR-0010 S38]; a locked, suspended app received synthetic events [R]; for a CallKit report: [U] (ADR-0010 T4, T6) | IN PROGRESS (`claude/d22-calls`) |
| A3 | Answer from AirPods, a headset or a car's buttons | answer and talk there | nothing | answering a CallKit call from them [I, ADR-0010]; the call then connects **on the Android phone** and nothing is heard in them [I] (T8) | ring and answer: IN PROGRESS (`claude/d22-calls`); talking there: AFTER G2-MEDIA |
| A4 | Apple Watch rings | Watch rings and answers | nothing | `CXProvider` calls are not relayed to the Watch: "this is not something watchOS has ever supported" [C-DTS, ADR-0010 S67]; a notification of the ring goes to the Watch when the iPhone is locked and the Watch worn [C N27], so only on the notification path (switch 1 off or a refused report) [I] | as a call: NOT POSSIBLE (S67); as a notification: IN PROGRESS (`claude/d22-calls`, switch-off path) |
| A5 | Ringtone, ringtone per SIM | system ringtone, per-contact ringtone | no `ringtoneSound` set [R] | `ringtoneSound` names a sound in the app bundle [C N52]; what plays when unset, per-contact ringtones, and a per-SIM sound by changing the provider configuration before each report: [U] | POSSIBLE NOW (add to the d22-calls device tests; owner asked for "a ringtone per SIM", BACKLOG D17) |
| A6 | Caller name and line on the ring | contact name; line label on dual-SIM iPhones | Android contact name or formatted number, plus " · SIM label" [R] | `localizedCallerName` overrides the system's name [C N50]; the app's icon on the system call screen: `iconTemplateImageData` [C N53] | DONE in code (not seen on a phone: SC1-F7); icon: POSSIBLE NOW (in NF-1) |
| A7 | Decline with a text | "Message" on the call screen | nothing | reject plus a canned SMS from the app's call screen and the incoming-call notification [I]; a "Message" button on CallKit's screen for an app: [U] | POSSIBLE NOW (NF-12) |

### 3.2 During a call

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| B1 | The call screen after the answer | the system in-call screen | the app's own screen, with "audio stays on the Android phone" [R] | spec §15 forbids a screen that suggests media before it runs; CallKit's connected screen comes back only for a call whose media really runs (ADR-0010 amendment 1) [R] | app screen: DONE (debug); system screen: AFTER G2-MEDIA |
| B2 | Hold, unhold | yes | DEVICE_VERIFIED from the development command screen (C3) [R]; the product screen sends through CallKit, refused (SC1-F7) [R] | send the gateway command directly (A1 has no CallKit call after the answer) [R, ADR-0010] | DONE (dev); fix in NF-1 |
| B3 | Call waiting, swap | "Hold & Accept", swap | one call per screen [R]; `maximumCallGroups` 2 [R] | the app's call screen lists both calls; hold one, answer the other, swap with hold/unhold; only actions in `supported_actions` [R] | POSSIBLE NOW (NF-7) |
| B4 | Keypad tones (DTMF) | yes | six digits sent and heard in SIM-CONTROL-1 C3 (dev screen) [R] | as B2 | DONE (dev); fix in NF-1 |
| B5 | Mute, speaker, audio route | on the iPhone | Mute refused (`CXSetMutedCallAction` fails), not shown [R] | meaningful only when the voice runs on the iPhone; `CXSetMutedCallAction` [C N54] | AFTER G2-MEDIA |
| B6 | The call outside the app (Lock Screen, Dynamic Island, Watch, CarPlay) | green call pill, Dynamic Island | nothing | a Live Activity: shown in the Dynamic Island, the Lock Screen, a paired Apple Watch and CarPlay [C N29]; started in the foreground, or in the background only from a `LiveActivityIntent` [C N29, N30]; at most 8 h active [C N29] | POSSIBLE NOW (NF-6) |

### 3.3 The Phone app, Contacts, dialling, Siri, CarPlay

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| C1 | Phone app Recents | every call | off by default (C3, C16) [R] | `includesCallsInRecents` (default true in iOS) [C N49]; under A1 only calls that rang on the iPhone while the app ran; the Android call log is never written [R, ADR-0010 A2]; how an answered-elsewhere call reads: [U] (T7) | IN PROGRESS (`claude/d22-calls`, switch 2) |
| C2 | Call back from Recents | tap to call | no handler: a tap only opens the app [R] | `INStartCallIntent` arrives "from system interfaces, such as the Recents tab of the Phone app" [C N55]; the app confirms the SIM and dials on its own screen (ADR-0010 A2) | IN PROGRESS (`claude/d22-calls`) |
| C3 | The Contacts app | one address book | Android contacts in memory only (C10) [R] | Contact Provider extension, iOS 18+ (ADR-0010 B1) [C, ADR-0010 S58] | IN PROGRESS (`claude/d22-contacts`) |
| C4 | Names on the iPhone's own calls and texts from the Android contacts | n/a | none | depends on how provided contacts are used by Phone and Messages: [U] (T10) | IN PROGRESS (`claude/d22-contacts`) [U] |
| C5 | Dial from a contact card, Favorites | tap a number | `tel:` dials the iPhone's own line [I] | a contact card can launch the app with an intent [C, ADR-0010 S38]; for provided contacts and Favorites on iOS 27: [U] | IN PROGRESS (`claude/d22-calls`, the intent handler) [U] |
| C6 | Phone app keypad, `tel:` links, numbers tapped in Safari or Mail | dial on the SIM | the iPhone's own line | only a default calling app receives `tel:`; it needs `voip` and real VoIP conversations [C, ADR-0010 S15–S18] | NOT POSSIBLE with the current design (ADR-0010 A4); revisit only AFTER A COMMERCIAL ROUTE DECISION [I] |
| C7 | A keypad that dials the line | Phone app keypad | development keypad with SIM picker [R]; product keypad with the emergency guard on the UI branch [R] | — | DONE (dev); IN PROGRESS (`claude/ws-u-ui-ios`) |
| C8 | "Siri, call …" | yes | none | `INStartCallIntent` [C N55]; iOS 27 App Intents phone schema [C, ADR-0010 S32]; deferred by ADR-0010 recommendation 4 | AFTER G2-MEDIA |
| C9 | CarPlay calls | CarPlay Phone | none | CarPlay communication entitlement "SiriKit messaging or VoIP calling services" [C N23]; answering in the car without audio there is the A3 limit [I] | AFTER G2-MEDIA |

### 3.4 Missed calls, voicemail, badges

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| D1 | Missed-call alert | notification, Recents in red | local notification (C14) [R]; DEVICE_VERIFIED with the app in front (SIM-CONTROL-1 C5) [R]; locked with a real call: not run | — | DONE (debug; locked: IN PROGRESS under G2-LIFECYCLE) |
| D2 | App icon badge | Phone and Messages badges | permission asked, no badge ever set [R] | `setBadgeCount` (iOS 16) [C N7] | IMPLEMENTED (branch `claude/nf3-read-badge`: NF-3, debug; host-tested only, never on a phone; the tab badges are UI's) |
| D3 | Phone app badge for gateway missed calls | yes | none | whether CallKit entries count in the Phone app's badge: [U] (T7) | IN PROGRESS (`claude/d22-calls`) [U] |
| D4 | Voicemail | Voicemail tab, visual voicemail | the person can dial the voicemail number on the keypad and send tones [R] | no API puts anything in the Phone app's Voicemail tab [I]; a one-tap voicemail button needs the access number from the gateway (protocol change) [I]; Android visual voicemail for a store app: [U] | Voicemail tab: NOT POSSIBLE [I]; button: POSSIBLE NOW (NF-16) |

### 3.5 Texts

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| E1 | Texts in Messages | Messages app | in the app only [R] | no public API puts SMS into Messages or sends through another phone's SIM [I, ADR-0010 C1]; spec §15: keep Android SMS in this app | NOT POSSIBLE |
| E2 | Text notification (banner, Lock Screen, Notification Center) | yes | C14 [R]; DEVICE_VERIFIED in front (S2) [R]; locked delivery after a restart seen for synthetic events [R] | — | DONE (debug) |
| E3 | Reply from the notification, also locked | inline reply | none [R] | `UNTextInputNotificationAction` [C N1]; the system "launches your app in the background" to handle an action [C N2]; `authenticationRequired` asks for an unlock first [C N3] | IMPLEMENTED (NF-2, debug; after an unlock unless the person turned on "Reply from the Lock Screen without unlocking", D27; host-tested only, never on a phone) |
| E4 | Reply on the Apple Watch | yes | the notification reaches the Watch [C N26]; no action to use [R] | the iPhone's notification is forwarded with its actions; a background action "runs it in the background on their iPhone" [C N28]; text input on the Watch for a forwarded notification without a watchOS app [I] | IMPLEMENTED on the iPhone side (NF-2, debug); the Watch path [I], never run |
| E5 | Mark as read | reading clears it | the read flag comes only from the Android phone [R] | iPhone-side read state, badge and notification removal (`removeDeliveredNotifications` [C N8]); on the Android phone it needs the default SMS role and `SMS_MODIFY`, never served [R] | iPhone: IMPLEMENTED (branch `claude/nf3-read-badge`: NF-3, debug; host-tested only, never on a phone); Android: POSSIBLE NOW (NF-14) |
| E6 | One-time code from a notification | AutoFill | "Copy code" inside the thread [R] | a "Copy code" action on the notification [C N2]; the code read from the store by message id, never put in the notification [I]; a pasteboard write from a background action: [U] (fallback `foreground` [C N4]) | POSSIBLE NOW (NF-4, owner decision first) |
| E7 | Security Code AutoFill in other apps | the QuickType bar offers the code | none | iOS uses "data detector heuristics to infer that an incoming message carries a security code" [C N37], for fields typed `oneTimeCode` [C N35, N36]; no API lets an app's notification or data feed that feature [I]; the only app-side source is an AutoFill credential provider supplying OTPs (iOS 18) [C N38, N39], built for authenticator codes the person picks, enabled in Settings [C N38]; its fit for forwarded SMS codes [I] and App Review [U]; spec §15: do not promise "universal keyboard OTP autofill" | system feature: NOT POSSIBLE; credential provider: POSSIBLE NOW as research only (NF-18) |
| E8 | Sender avatars, Messages-like look | Messages notifications | plain notifications [R] | communication notifications: "prominent avatars", break through the summary and can break through Focus; `INSendMessageIntent` donation and `updating(from:)` [C N11, N12]; an exact match with the iPhone's contacts through a phone handle [C N11]; the entitlement key name is not in Apple's entitlements list [U, N25] | POSSIBLE NOW (NF-5; a separate opt-in, ADR-0010 C2) |
| E9 | One stack per conversation; a tap opens it | yes | all SMS in one thread id; a tap opens the app only [R] | `threadIdentifier` per conversation [C N9]; the default action in `didReceive` [C N6] | IMPLEMENTED (NF-2, debug; the development thread screen; host-tested only, never on a phone) |
| E10 | Siri sends and reads texts; AirPods announce and reply | yes | announcing today's notifications may work if the person allows it [I, ADR-0010 C2] | SiriKit `INSendMessageIntent` and `INSearchForMessagesIntent`: both needed for messages read on AirPods [C N17, N18] (the related `allowAnnouncement` option is deprecated since iOS 15 [C N19]); iOS 27 `.messages` schemas [C N20, N21]; Siri entitlement [C N22]; deferred by ADR-0010 C2 | POSSIBLE NOW, needs an ADR-0010 amendment (NF-11) |
| E11 | CarPlay messages | yes | none | CarPlay communication entitlement for "SiriKit messaging or VoIP calling services" [C N23, N24]; Apple must grant it [I] | POSSIBLE NOW after NF-11 (NF-11) |
| E12 | `sms:` links, "Send Message" in other apps | Messages on the SIM | Messages on the iPhone's own line | `sms:` links "go directly to the Messages app" [C, ADR-0010 S79]; a default messaging app handles only `im:` links [C, ADR-0010 S81] | NOT POSSIBLE |
| E13 | Focus per line | Focus filters | none | `SetFocusFilterIntent` (iOS 16) [C N14, N15] and `filterCriteria` on each notification [C N13]; whether dual-SIM iPhones offer a per-line Focus filter themselves: [U] | POSSIBLE NOW (NF-9) |

### 3.6 Two SIMs and USSD

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| F1 | Line labels on calls, texts, Recents | line labels | SIM labels in Recents, threads and the call screen; on the system call screen in the name [R] | — | DONE (debug) |
| F2 | Choosing the line | a line picker | SIM picker on the keypad and the composer [R] | — | DONE (debug) |
| F3 | Default lines | Settings > Cellular | read from the Android phone, shown read-only [R] | changing defaults from the iPhone is not offered (spec §16, D17-UI-PLAN) [R] | DONE (read-only) |
| F4 | Last line used per contact; reply on the line the text came in | iOS remembers the line per contact [I] | none: replies use the default SMS SIM [R] | remember the line per contact; reply on the thread's line | POSSIBLE NOW (NF-10); a reply from a notification goes on the text's SIM: IMPLEMENTED (NF-2, host-tested only) |
| F5 | USSD, balance | dial a service code | `UssdSheet` [R]; gateway refuses every request (no consent screen) [R] | `sendUssdRequest` on the gateway after a consent screen (D17-UI-PLAN U14) [R] | POSSIBLE NOW (NF-15, gateway) |

### 3.7 The line's status, mobile data

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| G1 | Signal bars and carrier in the status bar | yes | none | no API adds a line to the status bar [I] | NOT POSSIBLE |
| G2 | A glance at the line (Home Screen, Lock Screen, Watch Smart Stack) | Control Center, status bar | in the app: battery bucket, charging, per SIM label, carrier, signal 0–4, service state (`DeviceStatus`) [R] | WidgetKit: Lock Screen accessory widgets [C N33]; reloads are budgeted ("typically" 40 to 70 a day for a widget the person views often) and not counted while the app is in front [C N32]; `reloadTimelines(ofKind:)` [C N34] | POSSIBLE NOW (NF-8) |
| G3 | Line status as a Live Activity or in the Dynamic Island | n/a | none | at most 8 h active, 12 h on the Lock Screen [C N29]; ADR-0009 rejects a Live Activity as background activity unrelated to the person's task [R] | NOT POSSIBLE as a permanent status (8 h limit [C N29]); during a call: NF-6 |
| G4 | Alerts: Android battery low, a SIM without service, the Android phone out of reach | n/a | none | local notifications from `DeviceStatus` and from the link's disconnect callback, which wakes the app with `bluetooth-central` [R, ADR-0009 decision 4]; no timer may keep the app awake [R] | POSSIBLE NOW (NF-13) |
| G5 | Mobile data for the iPhone through the Android SIM | cellular data | none | only what the person does: turn on the Android phone's hotspot and join it on the iPhone [I]; the app can guide; joining by code needs the hotspot's name and password and the person's approval (`NEHotspotConfigurationManager` [C N42, N43]); Android's app-startable local-only hotspot "will not have Internet access" [C N59]; whether a store Android app may start tethering through `TetheringManager.startTethering` (listed in the public reference) [U, N60]; turning it on through a shell-uid helper is FORBIDDEN (2tell-old comparison §3, CLAUDE.md) [R] | POSSIBLE NOW, guide only (NF-17) |

### 3.8 Other Apple devices, identity, emergency

| # | Touchpoint | A SIM in the iPhone gives | We give today | What we can give, and how | Status |
|---|---|---|---|---|---|
| H1 | Calls and texts of the line on a Mac or iPad (Continuity, Text Message Forwarding) | yes | none | these relay the iPhone's own cellular calls and Messages texts [I]; no API for another app's line [I] | NOT POSSIBLE [I] |
| H2 | iMessage and FaceTime on the line's number | the SIM's number registers | none | no API registers a number held by another phone [I]; the gateway never reads the line's number (G6) [R] | NOT POSSIBLE [I] |
| I1 | Emergency calls | the iPhone's Phone app, also without a SIM | gateway refuses emergency numbers (host-tested; E1 not run) [R]; UI branch keypad opens the iPhone's Phone app [R] | always the iPhone's own Phone app; a `tel:` link from an app is confirmed by the person (iOS 10.3+) [C N44]; how iOS treats an emergency number in a `tel:` link: [U] | gateway: DONE (host only); iPhone routing: IN PROGRESS (`claude/ws-u-ui-ios`) |

## 4. Will it ring? Per state (ADR-0009 facts)

| State | What happens today | Status |
|---|---|---|
| App in front, link up | the authenticated link delivers the call at once [R]; CallKit refused the report on the owner's iPhone (SC1-F7) [R] | IN PROGRESS (`claude/d22-calls`, NF-1) |
| App in the background or suspended, screen locked, after the first unlock | `bluetooth-central` wakes the app for link events; synthetic events reached the locked iPhone and were notified (TR #173, #196, #198) [R]; a woken Core Bluetooth app "has around 10 seconds" [C, ADR-0010 S12]; a real call or SMS in this state: not run | IN PROGRESS (G2-LIFECYCLE; ADR-0010 T3–T5) |
| After a system relaunch (state restoration) | relaunch for pending Core Bluetooth requests [C N45]; reached READY without the person opening the app (B9 ×3, B13) [R] | link: DONE for synthetic events (debug, two runs); calls: IN PROGRESS |
| After the person force-quits the app | "App Force Quit by the user: No" relaunch [C N45]; no PushKit [R] | NOT POSSIBLE (N45). A wake from a server would need a real VoIP service: PushKit is for apps that "provide Voice-over-IP (VoIP) phone services" [C N46], and spec §15 makes any online wake a separate product decision: AFTER A COMMERCIAL ROUTE DECISION at the earliest |
| After an iPhone restart, before the first unlock | the trust record is readable only after the first unlock (C1, AfterFirstUnlock) [R]; nothing rings by design | NOT POSSIBLE (by design, ADR-0009 decision 7) |
| After an iPhone restart, after the first unlock | relaunch "Yes (see note 4)" [C N45]; READY 93.5 s after the unlock in B13 with the gateway brought back [R] | link: DONE for synthetic events; calls: IN PROGRESS |
| Phones out of Bluetooth range | nothing reaches the iPhone (local link only) [R] | NOT POSSIBLE (local design); online relay: AFTER A COMMERCIAL ROUTE DECISION and a spec change |
| Android phone restarted | the gateway starts its session after its first unlock when paired (ADR-0009 decision 9) [R] | DONE (gateway reboot event delivered in TR #173) [R] |

## 5. Latency [R]
Durations from the records; "two clocks" means the start and end were logged on different phones' clocks, so the value
is indicative only. A SIM in the iPhone has none of this hop.

| Path | Measured | Record |
|---|---|---|
| Gateway SMS observed → iPhone notification posted (app in front) | about 0.09 s (two clocks) | SIM-CONTROL-1 S2 |
| Gateway missed call → iPhone notification posted | about 0.08 s (two clocks) | SIM-CONTROL-1 C5 |
| Synthetic event, locked iPhone after a restart: queued → acknowledged by the iPhone's link | 42–189 ms (B9; one at 3.9 s), 56–77 ms (B13) | TR #196, #198 |
| Same: received → notification posted | 30–76 ms (B13, iPhone clock) | TR #198 |
| iPhone command → the call's new state on the gateway (answer, hold, unhold, end, reject) | 0.34–0.68 s (gateway clock) | SIM-CONTROL-1 |
| SMS submitted → sent report / delivery report (network) | 1.33 s / 4.49 s | SIM-CONTROL-1 S1 |
| Reconnect after a restart: gateway found → READY | 1.98 s (B13); 1.9–2.7 s after the last discovery restart (B9) | TR #196, #198 |
| Incoming call: gateway RINGING_IN → iPhone ring | **not measured** (SC1-F7) | — |

What is added: the Android phone's own ring path, one authenticated Bluetooth record, and the CallKit report; the
measured hop for texts and missed calls is under 0.2 s. A cold relaunch adds a scan, a connect and a handshake (seconds)
[R]. NF-1's device test records the ring latency.

## 6. POSSIBLE NOW: work items, ordered by how much they add to "the SIM is in the iPhone"

Rules for every item: debug builds first, host tests (SwiftPM on Linux) and mutation-smoke entries for the pure logic,
nothing installed on a phone or merged to `main` without the owner (D21); no new background mode, no `voip`, no
PushKit, no keepalive (ADR-0009, spec §15/§20); no full-calling wording (CLAUDE.md); every new kind of data on the
iPhone gets its PRIVACY_DATA_MAP row before the code merges; strings in the app's languages as drafts for native
review (UI branch; four since owner decision D34: en, ar, fa, tr). "Depends" names the branches: **D22-calls** = `claude/d22-calls`, **D22-contacts** =
`claude/d22-contacts`, **UI** = `claude/ws-u-ui-ios`.

| Order | Item | Adds | Depends |
|---|---|---|---|
| 1 | NF-1 CallKit refusals explained and survived (SC1-F7) | the ring and in-call buttons at all | D22-calls |
| 2 | NF-2 Reply, open and group from the text notification (Lock Screen, Watch) | texting without opening the app | UI (thread target only) |
| 3 | NF-3 Read state and app badge | unread counts behave like Messages and Phone | UI (tab badges) |
| 4 | NF-4 "Copy code" on the text notification | the closest we get to code AutoFill | NF-2; owner decision |
| 5 | NF-5 Communication notifications (avatars, Focus, Siri announce) | texts look like Messages texts | NF-2 |
| 6 | NF-6 Live Activity for a call (Dynamic Island, Lock Screen, Watch, CarPlay) | the call is visible like a native call | D22-calls; UI |
| 7 | NF-7 Two calls: call waiting, Hold & Answer, swap | call waiting as on the iPhone | D22-calls; UI |
| 8 | NF-8 Line widget (Home Screen, Lock Screen) | signal, carrier and battery at a glance | App Group (D22-contacts) |
| 9 | NF-9 Focus filter per SIM | a work line that goes quiet in a Focus | — |
| 10 | NF-10 Line per contact; reply on the text's line | dual-SIM behaviour of the iPhone | UI |
| 11 | NF-11 Siri, AirPods and CarPlay for texts | voice and car texting | ADR-0010 amendment; NF-5 |
| 12 | NF-12 Decline with a text | "Message" when you cannot answer | D22-calls; UI |
| 13 | NF-13 Line alerts (battery, no service, out of reach) | the person knows when the line is gone | UI (settings) |
| 14 | NF-14 Mark read on the Android phone too | read on one, read on both | gateway; owner (SMS role) |
| 15 | NF-15 USSD and balance | service codes as on the iPhone | gateway; owner (consent) |
| 16 | NF-16 Voicemail button | one-tap voicemail | protocol change; UI |
| 17 | NF-17 Mobile data guide | how to use the line's data | UI (Help) |
| 18 | NF-18 One-time codes in AutoFill (research) | code AutoFill in other apps | owner decision (spec §15) |

### NF-1 CallKit refusals explained and survived (SC1-F7)
- **Adds:** without it no call touchpoint works on the owner's iPhone; with it the person never taps a button that
  silently does nothing.
- **Scope:** (a) every CALLKIT log line of a refused report or transaction gains the `NSError` domain and code (never a
  number, name or digit), as ADR-0010's device-test section already requires; (b) a refused in-call request
  (`PhoneCenter.act`) is sent to the gateway directly and the refusal is shown, never swallowed; (c) a refused
  `reportNewIncomingCall` falls back, for that call, to the incoming-call notification of ADR-0010's switch-off path
  (Time Sensitive, which "can break through system controls such as Notification Summary and Focus" and which the
  person can turn off [C N16]), removed when the call ends (spec §15, §20); (d) `iconTemplateImageData` [C N53] so the system screen shows the app's
  icon; (e) if the code is `missingVoIPBackgroundMode`, switch 1 shows "Not available" (ADR-0010: no `voip`).
- **Files:** `apps/ios/App/SimCompanion/Calls/CallController.swift`, `PhoneCenter.swift`,
  `apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift` with `CallKitPlannerTests`, `LocalNotifier.swift`.
- **Privacy:** C18 (log lines gain error codes only), C16, C14 (the incoming-call notification kind; caller name or
  number on the Lock Screen per the person's preview setting).
- **Store:** nothing new; the build check keeps exactly `audio` and `bluetooth-central`.
- **Tests:** planner cases for refused report → notification fallback, refused action → direct command, one command per
  tap; mutation entries.
- **Device test with the owner:** consenting line, app in front, then background: three incoming calls; the logged
  error codes; answer, hold, DTMF and end from the app's screen reach the gateway once each; ring latency (gateway
  RINGING_IN to the CallKit report or the notification); A5's ringtone questions.
- **Depends:** D22-calls (same files; do it inside that branch or right after it lands).

### NF-2 Reply, open and group from the text notification (Lock Screen, banner, Apple Watch)
- **Status (2026-12-07, branch `claude/nf2-reply`):** IMPLEMENTED in debug builds. The pure part
  (`SimCompanionPhone/NotificationRoutes.swift`, `NoticeKeyFile.swift`) is AUTOMATED_TEST_VERIFIED on the Linux host
  (after review round 4: 37 tests; mutation entries NR1–NR23 shown caught by hand); the App code is BUILD_VERIFIED by
  CI's macOS simulator build only (run 47824593346 after review round 4, Debug); **nothing ran on a phone** (no
  DEVICE_VERIFIED). Round 4: a "Not confirmed" draft is never put in a composer (shown as text: a resend is a new
  message); a later tap never evicts the sheet on screen; a tap closes nothing while any open sheet, also a forward
  opened from the thread, holds typed input; the shown sheet's text is posted as its draft notice when the app goes to
  the background and removed when it comes back, is sent or closed. Round 3: a tapped "Not sent" draft opens in a
  composer addressed to exactly the sender (else the draft as text, no composer); a tap no longer closes a sheet that holds typed input nor cancels a
  Phone-app call waiting for its SIM (the thread waits); tapped notices queue and a draft whose sheet never came up is
  posted again; the expiry hands its notices to Notification Center before the handler returns. Round 2:
  only a sent report (SENT_REPORTED or later) counts as sent, ACCEPTED/SUBMITTED at the bound and a failure after the
  submission are "Not confirmed"; the background time's expiry ends every pending reply with its notice and nothing is
  sent after it; the reply goes only to exactly the sender (a second keyed digest of the full number). Owner decision
  D27 (Q1, section 9, answered 2026-12-07): the setting "Reply from the Lock Screen without unlocking", **off by
  default**; while it is off the Reply action uses `authenticationRequired`; turning it on first shows a warning and
  needs "Turn On" (development toggle in the phone screen's menu, next to the D22 switches; `IntegrationSettings`
  `lockScreenReply`, the default in `NotificationRoutes.lockScreenReplyDefault`; the SMS category is set again at each
  change and at launch from the stored value). Left out of the scope below: the "Mark as read" action (the
  iPhone has no read state until NF-3; no button that does nothing). The thread opens in the development Messages
  screen (a sheet over the session tab); the product's thread target stays with UI. Record:
  `docs/workstreams/WS-NF2.md`.
- **Adds:** the most frequent daily touchpoint: answer a text without opening the app, also from the Watch.
- **Scope:** register an SMS category (`UNNotificationCategory` [C N10]) at launch with a Reply action
  (`UNTextInputNotificationAction` [C N1]) and a Mark as read action; the notification delegate must be assigned before
  the app finishes launching [C N5]: today `LocalNotifier`'s init sets it, which a debug launch reaches through
  `CompanionLinkService.processStarted` → `LinkSessionModel` → `PhoneCenter` [R]; NF-2 makes that an explicit step of
  `AppDelegate` so a later refactor cannot move it; one `threadIdentifier` per
  conversation [C N9]; `userInfo` holds only the conversation id and the gateway message id, never text or number; a
  tap opens that thread [C N6]; the reply handler runs under `beginBackgroundTask` [C N57, N58], waits a bounded time
  for the authenticated session (`CommandClient.connected`), sends one `sms_send` on the **SIM the text came in on**, and on
  failure posts "Not sent" with an action that opens the composer with the draft (never a silent loss, never a resend
  without a tap: the command client's operation id stays one per tap).
- **Owner question:** reply from the Lock Screen without unlocking, as Messages allows [I], or require an unlock
  (`authenticationRequired` [C N3])? A locked iPhone could then send an SMS on the Android SIM.
- **Files:** `Messages/LocalNotifier.swift`, `Calls/PhoneCenter.swift`, `Link/CompanionLinkService.swift`
  (`AppDelegate`), a pure `NotificationRoutes` type in `apps/ios/Sources/SimCompanionPhone` with tests,
  `en.lproj`/`fa.lproj` strings; the product thread target on UI.
- **Privacy:** C14 (actions, identifiers, `userInfo`), C8 and C11 (the reply text becomes an operation), RC2 (Unpair
  removes them); log lines carry the action kind only.
- **Store:** no capability; standard notification actions.
- **Tests:** route parsing, one operation per reply even if the action is delivered twice, failure classes; mutation
  entries.
- **Device test with the owner:** iPhone locked, a text from the consenting line; reply from the Lock Screen; reply
  from the Watch (if he wears one; the background action must run on the iPhone [C N28]); reply with the Android phone
  out of range (the "Not sent" notice); reply after iOS ended the app for memory (not a force quit); the gateway journal
  shows one submission per reply.
- **Depends:** none on the development screens; UI to open the thread in the product shell.

### NF-3 Read state on the iPhone and the app badge
- **Status (2026-12-07, branch `claude/nf3-read-badge`, not merged; review rounds 1 and 2 and the re-review fixed):**
  IMPLEMENTED in debug builds. The pure part (`SimCompanionPhone/ReadState.swift`, wired in `ConversationStore`) is
  AUTOMATED_TEST_VERIFIED on the Linux host (35 tests in 3 suites; mutation entries NB1–NB72 shown caught by hand);
  the App code (`PhoneCenter`, `LocalNotifier`, two modifiers each on `ThreadView` and `RecentsList`) is
  BUILD_VERIFIED by CI's macOS simulator build only; **nothing ran on a phone**. The read marks persist (C26: per
  Android conversation the highest gateway id held there, sent rows included, when it was last read here; and the
  unseen missed calls' `call_ref`s). A thread counts as read, and the Recents list as seen, only while shown with the
  app in front and nothing over it; before the session's SMS sync has ended, opening a thread reads only the texts it
  holds, and its mark rises once the sync has ended, never over a text not shown. A missed call is seen only once the
  call log's sync has brought it into the list. A text read as it comes in gets no notice. With no call log served
  (owner decision D38 item 3, branch `claude/nf3-shell`), the product shell's Recents lists the missed calls learned
  from call events in a list of their own, which sees them while it is on display; the shell's thread and Recents
  count as the development screens do (one `ShownScreens`). The badge is first set once the session's SMS cursor sync
  has sent its last page (never at the page cap or after a refusal), then only when it changed. Open for the owner:
  whether texts unread on the Android phone before the pairing count, a "Mark as read" action. The tab badges
  stay with UI (`ConversationStore.badgeCounts`). Record: `docs/workstreams/WS-NF3.md`.
- **Adds:** badges and unread marks behave as with Messages and Phone.
- **Scope:** an iPhone-side read mark per conversation (gateway ids); the app icon badge = unread received texts +
  unseen missed calls (`setBadgeCount`, iOS 16 [C N7]); opening a thread or the missed list clears its count and removes
  its delivered notifications (`removeDeliveredNotifications` [C N8]); a text read on the Android phone (read flag in a
  sync page) does the same; Unpair sets the badge to 0. Android's own read state changes only with NF-14.
- **Files:** `ConversationStore.swift`, `PhoneCenter.swift`, `LocalNotifier.swift`; UI's tab and list badges.
- **Privacy:** a new C-row if read marks are kept across a relaunch (gateway ids only, cleared at Unpair); C14 (the
  badge is a count).
- **Tests:** badge arithmetic, clearing, Unpair. **Device:** three texts and a missed call while locked, then open each.
- **Depends:** UI for the in-app badges.

### NF-4 "Copy code" on the text notification
- **Adds:** a code from the Android SIM reaches the login field in two taps.
- **Scope:** for an SMS whose text holds a one-time code (the detector behind the thread's "Copy code" [R]) the
  notification gets a "Copy code" action; the handler reads the code from the store by message id; the action
  requires an unlock (`authenticationRequired` [C N3]); the button title never shows the digits; the pasteboard write
  is `localOnly` with the 120 s expiry (C20); if a background pasteboard write fails [U], the action uses `foreground`
  [C N4].
- **Owner decision first:** private previews by default (spec §15) versus showing codes (D17-UI-PLAN §14 Q8, U14).
- **Files:** `LocalNotifier.swift`, `LocalPasteboard.swift`, `MessageText` (SimCompanionPhone).
- **Privacy:** C14, C20; the code never enters identifiers, `userInfo` or logs.
- **Tests:** action offered only when a code is detected. **Device:** a synthetic code text from the consenting line,
  copy from Notification Center, paste into another app, expiry after 120 s.
- **Depends:** NF-2.

### NF-5 Communication notifications (sender avatar, Focus, Siri announce)
- **Adds:** texts look and behave like Messages notifications.
- **Scope:** a separate opt-in switch (ADR-0010 C2); per notification an `INPerson` sender with a `.phoneNumber` handle
  and suggestion type none for an exact match with the iPhone's contacts, an `INSendMessageIntent` with a conversation
  id, a donated `INInteraction`, then `content.updating(from:)` [C N11, N12, N56]; `NSUserActivityTypes` lists
  `INSendMessageIntent` and the Communication Notifications capability is enabled [C N11]; the text is not passed to the
  intent; donations deleted at Unpair (`INInteraction` delete, [C, ADR-0010 S86]).
- **Effects to state in the switch text:** avatars, breakthrough of the scheduled summary and possibly of Focus [C N11],
  Siri may read texts aloud on AirPods ("Communication and Time Sensitive notifications will be announced by default"
  [C, ADR-0010 S40]), including codes.
- **Files:** `LocalNotifier.swift`, `apps/ios/project.yml` (capability, Info.plist key), settings switch on UI.
- **Privacy:** a new C-row (system donations: sender name, number handle, conversation id).
- **Store:** the capability; entitlement key name [U, N25].
- **Tests:** intent mapping, opt-in default off. **Device:** an avatar for a sender in the iPhone's Contacts; a Focus
  that allows that person; AirPods announce.
- **Depends:** NF-2.

### NF-6 Live Activity for a call on the Android phone
- **Adds:** a running call is visible in the Dynamic Island, on the Lock Screen, on a paired Apple Watch and in CarPlay
  [C N29], with an honest "talk on your Android phone" line.
- **Scope:** a widget extension with the call's Live Activity (`NSSupportsLiveActivities` [C N31]); content: caller
  name or formatted number, SIM label, timer, the honest line; End and Hold as `LiveActivityIntent`s [C N30] that send
  the gateway commands; started when the call becomes active while the app is in front [C N29]; for a call answered
  from the Lock Screen with the app in the background, starting it is [U] (only a `LiveActivityIntent` may start one in
  the background [C N29]); ended at the call's end, and never left after the gateway reported the end (spec §20).
- **Not:** a line-status Live Activity (G3).
- **Files:** a new extension target in `apps/ios/project.yml`, a pure content mapper in SimCompanionPhone or
  SimCompanionShell with tests, `PhoneCenter.swift`, UI's call presenter.
- **Privacy:** a new C-row (caller name or number and SIM label on the Lock Screen, Dynamic Island, Watch, CarPlay;
  OS-managed; no ActivityKit push, no server).
- **Store:** the Info.plist key and extension; review point against ADR-0009 (the activity exists for the call only and
  is not used for background time).
- **Tests:** mapper (no audio claim), end on ENDED and on session loss. **Device:** dial from the app, lock, Dynamic
  Island and Lock Screen, End from the activity, the Watch if available, the Lock-Screen-answer case.
- **Depends:** D22-calls (A1 call lifecycle), UI; shares the extension with NF-8.

### NF-7 Two calls: call waiting, Hold & Answer, swap
- **Adds:** call waiting as the iPhone does it.
- **Scope:** the app's call screen lists every live call; on a second RINGING_IN while one is active: Hold & Answer,
  End & Answer, Decline; Swap with hold and unhold; only actions in `supported_actions` [R]; how the second ring shows
  on the system screen under A1 is ADR-0010 T16.
- **Files:** UI's `ShellCallPresenter`, the development `InCallView.swift` only if the DEV-UI contract allows,
  `PhoneCenter.act`, a pure call-pair presenter with tests.
- **Privacy:** C9, unchanged. **Store:** none.
- **Device test:** two consenting lines calling the gateway (T16).
- **Depends:** D22-calls, UI.

### NF-8 Line widget (Home Screen, Lock Screen)
- **Adds:** the line's signal, carrier, battery and link state at a glance, where the status bar would show them.
- **Scope:** a widget extension reading a status snapshot that the app writes when it receives `device_status`
  (battery bucket, charging, per SIM: label, carrier name, signal 0–4, service state, roaming; link state and the time
  it was last true); the widget always says "as of <time>" (spec §20: last verified state shown as such); reload on a
  new status [C N34] within the budget [C N32]; Lock Screen accessory families [C N33].
- **Files:** extension target and App Group in `apps/ios/project.yml` (the App Group is introduced by D22-contacts for
  the Contact Provider), a snapshot writer, a pure snapshot mapper with tests.
- **Privacy:** a new C-row (status snapshot at rest in the App Group; no numbers or identifiers; deleted at Unpair;
  widget snapshots OS-managed).
- **Store:** App Group, extension. **Device:** widget after a SIM loses service and after the link drops.
- **Depends:** D22-contacts (App Group), shares the extension with NF-6.

### NF-9 Focus filter per SIM
- **Adds:** a second line that goes quiet in a Focus, like a work number.
- **Scope:** a `SetFocusFilterIntent` with "SIMs to allow" [C N14, N15]; texts and missed calls of other SIMs carry
  `filterCriteria` [C N13]; while the filter is active, calls of other SIMs are not reported to CallKit and get a
  passive notification instead [I].
- **Files:** a new App Intents file in the app, `LocalNotifier.swift`, `CallKitPlanner.swift` (filter input).
- **Privacy:** a small new row (SIM references per Focus). **Store:** none.
- **Tests:** filter predicate per SIM. **Device:** a Focus allowing SIM 1 only, texts and a call on SIM 2.
- **Depends:** none.

### NF-10 Line per contact; reply on the text's line
- **Adds:** dual-SIM behaviour: a contact is called and texted on the line last used with them; a reply goes out on the
  line the text came in on.
- **Scope:** remember the SIM per contact for calls and texts, with an "always use" choice; the thread composer starts
  on the thread's SIM; the Android defaults stay the fallback.
- **Files:** a pure `LinePreference` type in SimCompanionPhone with tests; UI's `SimChooser`, `ThreadView`, keypad.
- **Privacy:** a new C-row (a salted hash of the number per pairing → SIM reference; cleared at Unpair; excluded from
  backup).
- **Depends:** UI.

### NF-11 Siri, AirPods and CarPlay for texts
- **Adds:** "send a text with …", texts read and answered on AirPods, texting in the car.
- **Scope:** SiriKit messaging (`INSendMessageIntent`, `INSearchForMessagesIntent` [C N17, N18]) with the Siri
  entitlement [C N22]; on iOS 27 the `.messages` schemas [C N20, N21]; then the CarPlay communication entitlement
  [C N23, N24] with the CarPlay list templates.
- **Needs first:** an ADR-0010 amendment approved by the owner (C2 deferred Siri messaging); Apple's grant of the
  CarPlay entitlement [I].
- **Privacy:** a new C-row (Siri donations, `INVocabulary` of Android contact names [C, ADR-0010 S31]).
- **Depends:** NF-5.

### NF-12 Decline with a text
- **Scope:** editable canned replies (localized defaults) on the app's incoming-call screen and as actions on the
  incoming-call notification: reject, then one `sms_send` to the caller on the call's SIM; not for withheld numbers.
- **Privacy:** C11; the canned texts as a small new row or in C3. **Depends:** D22-calls (the notification kind), UI.

### NF-13 Line alerts
- **Scope:** switchable local notifications: Android battery at or under 15 % and not charging, a SIM without service,
  the link lost (posted at the disconnect callback or when iOS next runs the app; no timer keeps it awake, ADR-0009).
- **Privacy:** C14 kinds. **Depends:** UI (Settings: Alerts).

### NF-14 Mark read on the Android phone too
- **Scope:** gateway: the default SMS role, `SmsWriter` reached by `sms_modify` MARK_READ, journaled, `SMS_MODIFY`
  served; iPhone: NF-3 sends it when a thread is read. **Owner decision:** taking the SMS role changes the Android
  phone's SMS app. **Privacy:** G7, G10. **Depends:** gateway work, NF-3.

### NF-15 USSD and balance
- **Scope:** the gateway's USSD consent screen (D17-UI-PLAN U14), then the existing `UssdSheet`. **Privacy:** G15,
  C12. **Depends:** gateway, owner.

### NF-16 Voicemail button
- **Scope:** the gateway sends the SIM's voicemail access number in `SimStatus` (protocol change: constants, proto,
  generators, both languages, CLAUDE.md conventions); a voicemail key on the keypad dials it. **Privacy:** a new
  field in C11/G6 (a carrier access number, not the person's number). **Depends:** protocol procedure, UI.

### NF-17 Mobile data guide
- **Scope:** a Help page: turn on the Android phone's hotspot in its settings, join it on the iPhone; data and cost
  follow the Android SIM's plan. No automation (G5). **Depends:** UI (Help).

### NF-18 One-time codes in AutoFill (research)
- **Scope:** a study, not a build: an AutoFill credential provider extension that offers the newest SMS codes as
  one-time codes (`ProvidesOneTimeCodes`, `prepareOneTimeCodeCredentialList(for:)`, iOS 18 [C N38, N39, N40]; the
  AutoFill Credential Provider entitlement [C N41]); codes at rest for the extension with a short life; App Review fit
  [U]. **Owner decision:** spec §15 says not to promise "universal keyboard OTP autofill".

## 7. Honest limits (to be said to the owner plainly)
1. **No call screen that suggests audio before the audio runs.** Spec §15 forbids it. The iPhone's system screen is used
   for the ring only; after the answer the call continues in the app's own screen, which says the voice is on the
   Android phone (ADR-0010 A1). The system's connected-call screen, Mute and Speaker come back only for a call whose
   audio really runs on the iPhone (ADR-0010 amendment 1).
2. **Texts cannot enter the Messages app.** No public API puts SMS into Messages or sends through another phone's SIM
   [I, ADR-0010 C1]; `sms:` links and the Messages app stay on the iPhone's own line [C, ADR-0010 S79]. Texts live in
   the app and its notifications (with reply, NF-2).
3. **No ring without the app running and the link up.** There is no PushKit without a real VoIP service (spec §15,
   CLAUDE.md, ADR-0009; PushKit is for VoIP services [C N46], and since the iOS 26 SDK an unreported VoIP push ends the
   app [C-DTS, ADR-0010 S69]). So nothing rings after a force quit [C N45], before the first unlock after a restart [R],
   or out of Bluetooth range [R].
4. **Call audio depends on G2-MEDIA and the commercial route.** G2-MEDIA is BLOCKED with no supported production path
   for a store app (ADR-0006 rev 2); the route is reopened by D23 and will be proposed in ADR-0011. Until then answering
   from the iPhone, AirPods or a car connects the call on the Android phone, and the person picks that phone up to talk.
5. **Today on the owner's iPhone CallKit refuses the app (SC1-F7).** Until NF-1 explains it, the ring on the system
   screen is not shown to work.
6. **Not reachable at all:** the Watch as a phone (S67), the Phone app's keypad and `tel:` links (A4), the status bar,
   Security Code AutoFill from gateway texts, iMessage/FaceTime on the line's number, Continuity on Mac and iPad,
   a permanent line Live Activity.
7. **No relaxing of rules for this goal (D25 (3)):** no `voip`, no PushKit, no silent audio, no private API, no
   accessibility or notification scraping, no shell helper switching Android settings.

## 8. In progress elsewhere, and how it fits the order
- **D22-calls** (switch 1 ring-only, switch 2 Recents, `INStartCallIntent`, the switch-off notification path,
  `SRResearchDataGeneration` = NO): first in the overall order, with NF-1 inside or right after it. Suggested additions
  to its device tests: ring latency, A5 ringtones, A6 icon.
- **D22-contacts** (Contact Provider, the gateway's contact changes): after NF-2 and NF-3 in feel, but its App Group is
  needed by NF-8.
- **UI** (`claude/ws-u-ui-ios`): the product screens where NF-2 to NF-13 surface (thread target, badges, call
  presenter, SIM chooser, Settings switches, Help); the emergency routing (I1).
- **After G2-MEDIA and the route decision:** voice on the iPhone, AirPods and car; CallKit's connected screen; Mute and
  Speaker; Siri and CarPlay calls (B1, B5, C8, C9, A3).

## 9. Questions for the owner raised by this plan
1. NF-2: reply from the Lock Screen without unlocking (like Messages) or only after an unlock? **Answered by the owner
   on 2026-12-07 (D27):** a setting in the app, off by default, with a warning when it is turned on. NF-2 asks for an
   unlock (`authenticationRequired`) while it is off (`NotificationRoutes.lockScreenReplyDefault`,
   `replyActionOptions(lockScreenReply:)`).
2. NF-4: show a "Copy code" action on text notifications (it needs the decision on private previews, D17 Q8)?
3. NF-5: offer communication notifications as an opt-in (avatars, Focus breakthrough, Siri may read texts aloud)?
4. NF-11: amend ADR-0010 to build Siri and CarPlay for texts now (calls stay after G2-MEDIA)?
5. NF-14: may the gateway ask to become the Android phone's default SMS app, so that read marks reach it?
6. NF-18: study code AutoFill through a credential provider, knowing spec §15 forbids promising it?

## 10. Sources
Read on 2026-12-06 through the documentation JSON API (Apple) or as HTML (Android, archive):

| Id | Source | URL |
|---|---|---|
| N1 | `UNTextInputNotificationAction` | https://developer.apple.com/documentation/usernotifications/untextinputnotificationaction |
| N2 | Declaring your actionable notification types | https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types |
| N3 | `UNNotificationActionOptions.authenticationRequired` | https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/authenticationrequired |
| N4 | `UNNotificationActionOptions.foreground` | https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/foreground |
| N5 | `UNUserNotificationCenterDelegate` | https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate |
| N6 | `userNotificationCenter(_:didReceive:withCompletionHandler:)` | https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate/usernotificationcenter(_:didreceive:withcompletionhandler:) |
| N7 | `setBadgeCount(_:withCompletionHandler:)` | https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/setbadgecount(_:withcompletionhandler:) |
| N8 | `removeDeliveredNotifications(withIdentifiers:)` | https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/removedeliverednotifications(withidentifiers:) |
| N9 | `threadIdentifier` | https://developer.apple.com/documentation/usernotifications/unmutablenotificationcontent/threadidentifier |
| N10 | `UNNotificationCategory` | https://developer.apple.com/documentation/usernotifications/unnotificationcategory |
| N11 | Implementing communication notifications | https://developer.apple.com/documentation/usernotifications/implementing-communication-notifications |
| N12 | `UNNotificationContent.updating(from:)` | https://developer.apple.com/documentation/usernotifications/unnotificationcontent/updating(from:) |
| N13 | `filterCriteria` | https://developer.apple.com/documentation/usernotifications/unmutablenotificationcontent/filtercriteria |
| N14 | `SetFocusFilterIntent` | https://developer.apple.com/documentation/appintents/setfocusfilterintent |
| N15 | `FocusFilterAppContext` | https://developer.apple.com/documentation/appintents/focusfilterappcontext |
| N16 | `UNNotificationInterruptionLevel.timeSensitive` | https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel/timesensitive |
| N17 | `INSendMessageIntent` | https://developer.apple.com/documentation/intents/insendmessageintent |
| N18 | `INSearchForMessagesIntent` | https://developer.apple.com/documentation/intents/insearchformessagesintent |
| N19 | `UNNotificationCategoryOptions.allowAnnouncement` (deprecated iOS 15) | https://developer.apple.com/documentation/usernotifications/unnotificationcategoryoptions/allowannouncement |
| N20 | App Intents: Messages domain | https://developer.apple.com/documentation/appintents/app-schema-domain-messages |
| N21 | `AppSchema.MessagesIntent` (iOS 27) | https://developer.apple.com/documentation/appintents/appschema/messagesintent |
| N22 | Siri entitlement | https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.siri |
| N23 | CarPlay Communication App entitlement | https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.carplay-communication |
| N24 | CarPlay: Communication apps | https://developer.apple.com/documentation/carplay/communication-apps |
| N25 | Entitlements index (no communication-notifications key listed) | https://developer.apple.com/documentation/bundleresources/entitlements |
| N26 | watchOS apps: Notifications | https://developer.apple.com/documentation/watchos-apps/notifications |
| N27 | Taking advantage of notification forwarding | https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding |
| N28 | Adding actions to notifications on watchOS | https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos |
| N29 | Displaying live data with Live Activities | https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities |
| N30 | `LiveActivityIntent` | https://developer.apple.com/documentation/appintents/liveactivityintent |
| N31 | `NSSupportsLiveActivities` | https://developer.apple.com/documentation/bundleresources/information-property-list/nssupportsliveactivities |
| N32 | Keeping a widget up to date | https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date |
| N33 | `WidgetFamily.accessoryRectangular` | https://developer.apple.com/documentation/widgetkit/widgetfamily/accessoryrectangular |
| N34 | `reloadTimelines(ofKind:)` | https://developer.apple.com/documentation/widgetkit/widgetcenter/reloadtimelines(ofkind:) |
| N35 | `UITextContentType.oneTimeCode` | https://developer.apple.com/documentation/uikit/uitextcontenttype/onetimecode |
| N36 | Enabling Password AutoFill on a text input view | https://developer.apple.com/documentation/security/enabling-password-autofill-on-a-text-input-view |
| N37 | WWDC18 session 204, Automatic Strong Passwords and Security Code AutoFill (transcript) | https://developer.apple.com/videos/play/wwdc2018/204/ |
| N38 | Providing one-time passcodes to AutoFill | https://developer.apple.com/documentation/authenticationservices/providing-one-time-passcodes-to-autofill |
| N39 | `ASOneTimeCodeCredential` | https://developer.apple.com/documentation/authenticationservices/asonetimecodecredential |
| N40 | `ASCredentialProviderViewController` | https://developer.apple.com/documentation/authenticationservices/ascredentialproviderviewcontroller |
| N41 | AutoFill Credential Provider entitlement | https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.authentication-services.autofill-credential-provider |
| N42 | `NEHotspotConfigurationManager` | https://developer.apple.com/documentation/networkextension/nehotspotconfigurationmanager |
| N43 | Hotspot Configuration entitlement | https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.hotspotconfiguration |
| N44 | Phone Links (Apple URL Scheme Reference, archive) | https://developer.apple.com/library/archive/featuredarticles/iPhoneURLScheme_Reference/PhoneLinks/PhoneLinks.html |
| N45 | TN3115: Bluetooth State Restoration app relaunch rules | https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules |
| N46 | Responding to VoIP Notifications from PushKit | https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit |
| N47 | `reportNewIncomingCall(with:update:completion:)` | https://developer.apple.com/documentation/callkit/cxprovider/reportnewincomingcall(with:update:completion:) |
| N48 | `CXCallEndedReason.answeredElsewhere` | https://developer.apple.com/documentation/callkit/cxcallendedreason/answeredelsewhere |
| N49 | `includesCallsInRecents` | https://developer.apple.com/documentation/callkit/cxproviderconfiguration/includescallsinrecents |
| N50 | `localizedCallerName` | https://developer.apple.com/documentation/callkit/cxcallupdate/localizedcallername |
| N51 | `CXError.Code.missingVoIPBackgroundMode` | https://developer.apple.com/documentation/callkit/cxerror/code/missingvoipbackgroundmode |
| N52 | `ringtoneSound` | https://developer.apple.com/documentation/callkit/cxproviderconfiguration/ringtonesound |
| N53 | `iconTemplateImageData` | https://developer.apple.com/documentation/callkit/cxproviderconfiguration/icontemplateimagedata |
| N54 | `CXSetMutedCallAction` | https://developer.apple.com/documentation/callkit/cxsetmutedcallaction |
| N55 | `INStartCallIntent` | https://developer.apple.com/documentation/intents/instartcallintent |
| N56 | `INPerson` | https://developer.apple.com/documentation/intents/inperson |
| N57 | `beginBackgroundTask(withName:expirationHandler:)` | https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(withname:expirationhandler:) |
| N58 | Extending your app's background execution time | https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time |
| N59 | Android `WifiManager` (`startLocalOnlyHotspot`) | https://developer.android.com/reference/android/net/wifi/WifiManager |
| N60 | Android `TetheringManager` | https://developer.android.com/reference/android/net/TetheringManager |

Confirmed by ADR-0010's research on 2026-12-06 and not re-read here (ids are ADR-0010's):

| Id | Source | URL |
|---|---|---|
| S12 | Core Bluetooth background processing (archive) | https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html |
| S15–S18 | Default calling app and default dialer | https://developer.apple.com/documentation/callkit/preparing-your-app-to-be-the-default-calling-app (and the pages listed in ADR-0010) |
| S31 | `INVocabulary` | https://developer.apple.com/documentation/intents/invocabulary |
| S32 | App Intents phone domain | https://developer.apple.com/documentation/appintents/app-schema-domain-phone |
| S38 | WWDC16 230, Enhancing VoIP Apps with CallKit | https://developer.apple.com/videos/play/wwdc2016/230/ |
| S40 | WWDC21 10091, Send communication and Time Sensitive notifications | https://developer.apple.com/videos/play/wwdc2021/10091/ |
| S58 | ContactProvider | https://developer.apple.com/documentation/contactprovider |
| S67 | [C-DTS] No Apple Watch relay of `CXProvider` calls (Jun 2026) | https://developer.apple.com/forums/thread/834779 |
| S69 | [C-DTS] PushKit and the iOS 26 SDK (Jun 2025) | https://developer.apple.com/forums/thread/787466 |
| S79 | `MFMessageComposeViewController` | https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller |
| S81 | Preparing your app to be the default messaging app | https://developer.apple.com/documentation/messages/preparing-your-app-to-be-the-default-messaging-app |
| S86 | `INInteraction` | https://developer.apple.com/documentation/intents/ininteraction |

Repository records: `docs/adr/ADR-0006…`, `ADR-0009…`, `ADR-0010…`; `docs/PRIVACY_DATA_MAP.md` (C1, C3, C8–C14, C16,
C18, C20, G6, G7, G10, G15); `docs/MASTER_SPEC.txt` §15, §16, §18, §20; `docs/STATE.md` (gates);
`docs/TEST_RESULTS.md` #173, #196, #198; `docs/product/2tell-old-comparison.md` §3; on `origin/claude/ws-u-ui-ios`
`docs/product/D17-UI-PLAN.md` and `apps/ios/Sources/SimCompanionShell/EmergencyNumbers.swift`; on
`origin/claude/sim1-record` `evidence/EV-SIM-CONTROL-1-1.json` (S1, S2, C3, C5, SC1-F7).
