# ADR-0010 — Calls, contacts and SMS in the iPhone's own apps (Phone, Contacts, Messages)

- **Status:** PROPOSED (2026-12-06, coordinator). Answers the owner's request D22 (2026-12-06): «تماس ها و کانتکت ها
  مستقیم در گوشی آیفون قرار نمیگیره ؟ فقط توی اپ نشون میده ؟ من میخام دقیقا داخل خود آیفون باشه نظرت چیه ؟» (are
  calls and contacts not placed directly in the iPhone, only shown in the app? I want them exactly inside the iPhone
  itself; what do you think?). The same evening the owner decided (D22, DECIDED 2026-12-06) to build three switches in
  the iPhone app's Settings (the system call screen; calls in the Phone app's Recents; the gateway's contacts copied
  into the Contacts app) "on the platform facts of ADR-0010", with privacy defaults off until the user turns a switch
  on or answers at setup, debug builds only, and no install or merge to `main` without the owner (D21). This ADR gives
  those facts, the options per area and a recommendation. What stays open is listed under "Questions for the owner".
- **Decides (once accepted):** which Apple API each switch uses, what the app shows and needs, what is not built (SMS in
  Messages, the default calling app, Siri, CarPlay), and which device tests must pass before a switch is offered.
- **Does not change:** ADR-0009 (background modes exactly `audio` and `bluetooth-central`, no keepalive, the ~10 s
  background budget, the build check), ADR-0008 (MEDIA only during a CallKit call), no PushKit, G2-MEDIA (open),
  spec §15 (CallKit "only for genuine supported call functionality"; Android SMS stays in this app), spec §18 ("Never
  write into either native address book without separate user intent").
- **Method and limits.** Four research lenses (calls, contacts, SMS and default apps, this repository's code), each
  checked by a separate skeptic pass, 2026-12-06. Only facts that survived that check are used; the rest are marked
  unknown. Apple pages were read through the documentation JSON API
  (`https://developer.apple.com/tutorials/data/documentation/<framework>/<symbol>.json`). support.apple.com,
  help.apple.com, register.apple.com and docs-assets.developer.apple.com could not be opened from the research
  sessions (proxy or DNS refusal), so Apple Support claims rest on search-engine excerpts and are marked as such.
  **No device test was run for this ADR**; nothing here is DEVICE_VERIFIED.
- **Labels.** **[C]** confirmed in a primary source (Apple documentation, App Review Guidelines, WWDC session, Apple
  release notes, the Android reference). **[DTS]** stated by an Apple DTS engineer on developer.apple.com/forums (Apple
  staff, not reference documentation; month given). **[X]** an Apple Support page seen only as a search excerpt.
  **[I]** inferred. **[U]** unknown. **[R]** this repository at e8d41f2 (code and documents read, not run). **[3P]**
  a third-party report (a developer's forum post, another project): never evidence here; it only orders the device
  tests. Source ids S1… are listed at the end.

## Context

### What the iPhone app does today [R]
- CallKit is wired end to end, in debug builds only (a Release build has no link service). `CallKitPlanner`
  (host-tested) reports a gateway call in RINGING_IN with `reportNewIncomingCall`, only while the app runs and only for
  calls the authenticated link reports (no PushKit, no VoIP push, no made-up calls). A call dialled or answered on the
  Android phone, or still live after a reconnect, is shown as a mirrored `CXStartCallAction` / `CXAnswerCallAction`
  that sends nothing. Answer, reject or end, hold and unhold, and DTMF become gateway `call_command`s only when the
  call's `supported_actions` offers them. Emergency calls are never reported. On session loss every CallKit call ends
  as `failed` and is shown again after the reconnect. Mute and grouping are refused (`action.fail()`).
- `includesCallsInRecents` follows the "Show calls in the Phone app" toggle (UserDefaults `callsInPhoneRecents`),
  **off unless the person turns it on** since 84838ab (PRIVACY_DATA_MAP C3, C16, RC1). The only UI is a toggle in the
  development PhoneView's menu; the D17 shell (branch `claude/ws-u-ui-ios`) has no such switch yet.
- `CallController.update` always sets `supportsHolding = true` and `supportsDTMF = true`, whatever
  `supported_actions` says, so the system screen can offer Hold that the planner then refuses. `startOutgoing` puts
  the display name in `CXStartCallAction.contactIdentifier`, which Apple documents as "displayed in the native call UI,
  and is typically the name of the call recipient" (a CNContact identifier only when the caller is a CNContact)
  [C, S6].
- Contacts: the gateway sends `contacts_page` (id = the Android aggregate CONTACT_ID, display name, up to 16 numbers
  with type and label, starred; organization and revision are never set; no photos or e-mail). The iPhone keeps them
  in memory only (`ConversationStore.contacts`, at most 5 000; C10). The gateway's cursor is "id greater than the
  last", it sends no `dataset_changed` for contacts, and the iPhone never sends `reconcile_request`, so edits and
  deletions on Android never reach a running iPhone process. Names leave the app only as CallKit caller names (C16)
  and notification titles (C14).
- SMS: gateway SMS live in the app and in local notifications (C14). No Messages integration.
- Never run with a real call on a phone: `CallController`, notifications and the screens are BUILD_VERIFIED only
  (TEST_RESULTS #145); FEASIBILITY.md lists "CallKit incoming presentation from a BLE event" as UNKNOWN.

### The device and the target
The owner's iPhone is iPhone17,2 on iOS 27.2 (December 2026). The deployment target is iOS 17.0
(`apps/ios/project.yml`), so every API newer than 17.0 below needs an `#available` gate.

## What changed by iOS version
- **iOS 14:** `CXProviderConfiguration.localizedName` and `init(localizedName:)` deprecated ("No longer supported"):
  an app cannot name its provider any more [C, S3].
- **iOS 14.5:** `CXError.Code.missingVoIPBackgroundMode`, with no description [C, S9].
- **iOS 17.4:** LiveCommunicationKit, with `includesConversationInRecents` [C, S24].
- **iOS 18.0:** Contacts limited access (`CNAuthorizationStatus.limited`, a two-step prompt), `ContactAccessButton`,
  `contactAccessPicker`; the ContactProvider framework; Live Caller ID Lookup [C, S41, S42, S47, S56, S58, S22].
- **iOS 18.2:** the default calling app (`com.apple.developer.calling-app`), the default messaging app (`im:` links),
  the Critical Messaging API [C, S15, S16, S78, S81, S83].
- **iOS 26.0:** `CXSetTranslatingCallAction` and `supportsAudioTranslation`; the default dialer app
  (`com.apple.developer.dialing-app`, LiveCommunicationKit `TelephonyConversationManager` and
  `ConversationHistoryManager`; testing needs an EU-registered developer account and a device in the EU);
  TelephonyMessagingKit (the default carrier messaging app; its users need an EU account and a device in the EU)
  [C, S18, S19, S23, S24, S25, S82]. Apps built with the iOS 26 SDK are terminated for an unreported PushKit VoIP push
  [DTS Jun 2025, S69]; not relevant here (no PushKit).
- **iOS 27.0:** App Intents `.phone.startCall` and `.phone.phonePerson` schemas [C, S32, S33]. Release-note fixes:
  "Starting a call with Siri might fail with an error in apps that adopt CallKit and the `phone.startCall` AppSchema",
  and Siri not finding "app-specific contacts that are only indexed in Spotlight and do not appear in the Contacts app"
  [C, S34]. WWDC26 session 226 tells `CXProvider` apps "now is a great time to move over" to LiveCommunicationKit
  [C, S39]; an Apple DTS engineer called LiveCommunicationKit ignoring `Handle.displayName` on iOS 27.0.1 a bug on
  Apple's side [DTS Oct 2026, S68], so CallKit stays the way to show the caller's name for now [I].
- **iOS 27.2:** no calling, contacts or messaging change in the release notes [C, S35]. 27.3 beta 3 changes only the
  Live Caller ID Lookup server rules [C, S36].
- **Not confirmed for iOS 27** (the CallKit, LiveCommunicationKit, ContactsUI and Default Apps update pages have no
  2026 entry, and no device test was run) [U]: any change to `includesCallsInRecents`; how Recents labels or syncs
  third-party calls; the Lock Screen call UI; whether Call Screening or Silence Unknown Callers apply to CallKit
  calls; how ContactProvider contacts are presented; limited-access write behaviour; and whether CallKit needs the
  `voip` mode in the foreground, in the background or when locked.

## A. Calls in the Phone app

### A1. The system call screen (D22 switch 1)
**What it gives the user.** CallKit "displays the same interfaces as the Phone app" for incoming and outgoing calls and
respects Do Not Disturb [C, S1]. On a locked iPhone: the full-screen call UI and slide to answer [C, S38]. The system
may refuse a report when the handle is blocked or Do Not Disturb is on (`filteredByBlockList`,
`filteredByDoNotDisturb`) [C, S7, S8], so the iPhone's own block list and Focus apply to gateway calls. When an answer
is fulfilled, the system activates the app's audio session "at an elevated priority" [C, S38], which interrupts other
iPhone audio [I]. Apple Watch: a `CXProvider` call on the iPhone is not relayed to the paired Watch, "this is not
something watchOS has ever supported" [DTS Jun 2026, S67]. Headsets and cars: answering from them is [I] (WWDC16
names "integration with Siri, CarPlay, and Bluetooth", S38). A CarPlay icon or UI needs the CarPlay entitlement of
the app's category, and the communication category is for apps with short-form messaging or VoIP calling features
[C, S43, S44], so this app may not qualify [I].

**What it needs.** Nothing new for what exists: CallKit is linked and the provider exists; no entitlement or usage
string is added [R]. **The open risk is the `voip` background mode:**
- `CXError.Code.missingVoIPBackgroundMode` exists (iOS 14.5+) without a description: CallKit checks for the mode
  somewhere, but Apple does not say which calls return it [C, S9]. It arrived with the 14.5 PushKit-payload API and
  may belong only to that path [I].
- Apple's own WWDC26 calling setup "registers for the Audio and Voice over IP background modes" [C, S39]; the `voip`
  mode is described as "The app provides Voice over IP services" [C, S13].
- No Apple document forbids reporting a call that an authenticated Bluetooth event announced: the
  `reportNewIncomingCall` reference sets no rule on the trigger; "Making and receiving VoIP calls" names PushKit only
  as an example ("such as"); the PushKit article says that if the app "is running and has an active connection with
  the server, communicate directly with the app using your existing connection"; the termination rule applies only to
  PushKit VoIP pushes [C, S7, S10, S11; DTS Jun 2025, S69]. A Core Bluetooth app that was woken "has around 10
  seconds" and should not do unrelated tasks [C, S12]; reporting the call the event announced is related work [I].
- Whether reporting and dialling work **without `voip`** on iOS 27.2, in the foreground, the background, locked, or
  after a state-restoration relaunch: **UNKNOWN** [U]. Two third-party reports say CallKit failed without `voip`, one
  of them with the app in the foreground [3P, S70, S71]; they only set the order of the device tests (foreground
  first).
- If `voip` is needed, switch 1 cannot be built under ADR-0009 decision 1 and `scripts/build-ios.sh`. Adding `voip`
  is a new ADR and an owner decision, with App Review 2.5.4 risk ("Multitasking apps may only use background services
  for their intended purposes: VoIP, …") while the iPhone carries no call audio [C for the text, S90; I for this app].

**Privacy (with this switch on, even with Recents off).** When a person makes a call through a CallKit app, the
recipient's contact information goes to the system, which may suggest it in the Journal app or to apps that use
Journaling Suggestions [C, S1]; this concerns outgoing calls, and the repo's mirrored starts would count too [I]. A
health-research app with SensorKit entitlements may collect Speech Metrics while a CallKit app is in use unless the app
sets `SRResearchDataGeneration` to NO (key from iOS 17.0, default YES) [C, S1, S14]. No app-side control for the
Journal path was found [U].

**App Review (App Store or TestFlight builds only, not builds the owner signs).** 2.5.1 (public APIs "for their
intended purposes"), 1.1.6 (no inaccurate device data or "trick/joke functionality"), 5.1.2(vi) (CallKit best
practices) [C, S90]. No rule was found on CallKit for a call whose audio is on another phone [U]; a call screen whose
Mute and Speaker do nothing is exposed to 1.1.6 [I]. Mainland China: a 2018 App Review message quoted by a developer
said MIIT asked for CallKit to be deactivated in apps on the China App Store [3P, S75]; the current status is [U].

**With the switch off,** the app needs a path that does not exist yet [R]: an incoming-call local notification (a new
`PhoneNotice` kind) removed when the call ends (spec §15), and answer or decline from the app's own screen without
CallKit. A notification cannot ring like a call: its sound must be shorter than 30 s [C, S88]; the `.timeSensitive`
level (iOS 15) breaks through Focus, but the person can turn that off [C, S89].

### A2. Calls in the Phone app's Recents (D22 switch 2)
**What it gives the user.** With `includesCallsInRecents` true, the provider "includes a call in the system's Recents
list after the call ends"; Apple's default is true, this app's is false [C, S2; R]. WWDC16 lists CallKit "appearances
in recents, favorites, and contacts" [C, S38]. WWDC26 says LiveCommunicationKit conversations also show "in contact
details", and that "When your app's conversations are saved to recents, Apple Intelligence already knows about them"
[C, S39, said of LiveCommunicationKit]; the same for `CXProvider` entries is [I]. Tapping an entry: "If your app
supports CallKit, you may also receive this intent when the user tries to initiate a call from system interfaces, such
as the Recents tab of the Phone app"; the intent arrives in an `NSUserActivity` whose interaction carries the
`INStartCallIntent` and its `contacts` (`INPerson.personHandle`) [C, S26]. For SiriKit launches the `activityType` is
the intent class name [C, S27]; for Recents launches that is [I], and whether `NSUserActivityTypes` must list it is
[U, S28]. Today there is no handler, so a tap only opens the app [R]. A third-party report says a `CXStartCallAction`
requested in the background was refused (`invalidAction`) [3P, S72]; the callback should therefore bring the app to
the front and dial from there [I].

**Label and content.** The app cannot set a provider name (S3) [C]; the exact Recents label (for example the app's
display name) is [U]. An entry carries the `localizedCallerName` the app set (the Android contact's name or the
formatted number, plus the SIM name when the Android phone has two SIMs) and the number as a `.phoneNumber` handle
[R]. A withheld number has no handle [R], so its entry cannot be called back [I].

**Where entries go.** Apple Support (excerpt only): with iCloud "Phone & FaceTime" on, "Phone data, like call history
and carrier voicemails, is securely stored in the cloud" and shows on the person's other devices; it is "not part of
your iCloud Backup"; with sync off "this data is only stored on your device" [X, S92]. Whether third-party CallKit
entries take part, whether call history is end-to-end encrypted, and what a local (Finder) backup holds: [U]. No
CallKit API sets a sync or backup policy; the configuration has nothing beyond `includesCallsInRecents` [I, S2].
Entries are removed only by the person in the Phone app; Unpair and deleting the app do not remove them (C16) [I].
C16's "in device backups" and the same phrase in the `CallController` comment should read UNKNOWN (follow-up).

**Fidelity [R; consequences I].** Only calls CallKit saw while the app ran are written; the Android call log is never
written. A session loss ends the CallKit call as `failed` and the reconnect shows it again as a mirrored start, so one
real call can leave two partial entries with wrong durations; an incoming call answered on Android is mirrored as a
start and would read as outgoing. Spec §18 forbids implying calls the app never observed; this is fixed before the
switch is offered.

**Dependency.** Entries come only from CallKit calls, so switch 2 works only while switch 1 is on; Settings shows that.

### A3. Calling back from Recents, contact cards and Siri
- Recents and contact cards: the `INStartCallIntent` path above; WWDC16: "from places like the phone apps, recents
  tab, or a contact card or from Siri, the app will be launched with an intent" [C, S26, S38].
- Siri on iOS 17: SiriKit `INStartCallIntentHandling` in an Intents extension, or in the app through
  `application(_:handlerFor:)` (iOS 14+, multi-scene apps, `INIntentsSupported`), plus the Siri entitlement
  [C, S29, S30]; `INVocabulary` tells Siri contact names the app manages outside the Contacts database [C, S31].
- Siri on iOS 27: `@AppIntent(schema: .phone.startCall)` and `.phone.phonePerson` [C, S32, S33]. Apple's template
  conforms the intent to `AudioRecordingIntent, AudioStartingIntent` (an intent that starts audio on the device) [C,
  S33], which meets the same G2-MEDIA limit [I]. A third-party report from an iOS 27 beta says `perform()` was never
  called [3P, S74]. Siri support for Persian: [U].
- Not possible [I]: the Phone app's own keypad dialling through the gateway's SIM (no API found). Without the default
  calling app, `tel:` links and contact-card numbers dial the iPhone's own line.

### A4. Default calling app (iOS 18.2+) and default dialer (iOS 26)
- **Default calling app.** The chosen app "handles tel: URLs", and tapping a number in a contact card starts the call
  in it. App Store submission requires `com.apple.developer.calling-app` set to true, `voip` in `UIBackgroundModes`,
  and linking CallKit or LiveCommunicationKit [C, S15, S16]. "Before someone can set your app as the default calling
  app on their device, your app needs to offer VoIP conversation functionality" [C, S17]; "A default calling app
  handles incoming and outgoing VoIP conversations, requiring VoIP conversation functionality" [C, S18]. SIM Companion
  has no VoIP conversation while G2-MEDIA is open, and even after it the iPhone's call audio would travel over
  Bluetooth L2CAP, not IP [I]. Every `tel:` tap would also come to this app, including calls meant for the iPhone's
  own SIM [I]. `UIApplication.isDefault(_:)` knows only `.webBrowser`, so the app could not tell whether it is the
  default [C, S83].
- **Default dialer.** It places calls on the iPhone's own cellular service, never on the gateway's SIM; EU testing
  condition [C, S18, S19]. Not applicable.

### Recommendation A
1. **Switch 1 (system call screen): build it, off until the person turns it on or answers at setup (D22).** Offer it
   only after device tests T1 to T6 pass **without** `voip`. If they show CallKit needs `voip`, the switch shows "Not
   available" and the question goes to the owner (question 2); this ADR adds no `voip`. Certainty: API confirmed;
   behaviour on iOS 27.2 without `voip` UNKNOWN.
2. **Stop reporting calls started or answered on the Android phone to CallKit** (a change to today's mirroring;
   question 3). A call ringing on the iPhone and answered on the Android phone ends on the iPhone with
   `answeredElsewhere`, "Another device answered the call" [C, S4b]; it is already mapped in `CallController.reason`
   [R]. A call dialled on the Android phone shows in the app only. Why: a mirrored call is an iPhone call with no voice
   that the person never touched, takes the audio session [I], and writes Journal data (and Recents, with switch 2 on)
   for a call not made on the iPhone [I]. Cost: such calls are controlled from the app's own screen only, and a call
   the iPhone answered that outlives a long link drop continues in the app only (a short drop keeps its CallKit call,
   item 3). Certainty: inferred.
3. **Switch 2 (Recents): build it, off by default and asked at setup (recommended), active only while switch 1 is
   on**, and offer it only after: the `INStartCallIntent` handler (the app opens, names the Android SIM that will be
   used, the person confirms, then `call_dial`; emergency numbers go to the iPhone's own Phone app, as the D17 keypad
   rule says); the fidelity fix (a call keeps its CallKit UUID through a short reconnect, so one call leaves one
   entry); and the setup text on iCloud sync and on entries that outlive Unpair. Certainty: API confirmed; the label,
   the sync of third-party entries and contact-card history for `CXProvider` UNKNOWN or inferred.
4. **Not built now:** the default calling app, the default dialer, Siri (SiriKit or App Intents), CarPlay. Revisit
   after G2-MEDIA passes with audio on the iPhone. Certainty: requirements confirmed; fit inferred.
5. **Small fixes:** `supportsHolding` and `supportsDTMF` follow `supported_actions`; `SRResearchDataGeneration` = NO
   if the owner agrees (question 6).

## B. Contacts in the Contacts app (D22 switch 3)

### B1. A Contact Provider extension (iOS 18.0+)
**What it gives the user.** "Use the Contact Provider framework if your app manages its own contacts to make them
available in other apps that use the Contacts framework. This enables apps like Phone and Mail to provide personal
names and images for incoming calls or messages when your app knows the caller or sender. Instead of adding contacts
directly with the Contacts framework, your app provides read-only contact items that it can update, and which the
person using your app can easily enable, disable, add, or remove." [C, S58]. The person "can see providers in the
Settings app and selectively enable or disable them"; "Deleting the app deletes the extension and all of its contacts"
[C, S58]. `ContactProviderManager.disable()` "deletes all previously-provided contacts for the domain"; `reset()`
deletes them and starts the enumeration again [C, S59, S60]. Apple DTS: provided contacts "get stored in a separate
container and do not sync with iCloud contacts" and are not in iCloud Backup [DTS Sep 2024, S62]; "It will be visible
in contacts, however, it isn't actually stored in the same 'common' data store" [DTS Feb 2025, S66]; they are
read-only outside the app and its extension [DTS, S65]. These answers date from the iOS 18 era and are not
reconfirmed for iOS 26 or 27 [U].

**Privacy.** The contacts become available "in other apps that use the Contacts framework" [C, S58], and the provider
cannot restrict which apps [DTS, S63]: every app the person gave Contacts access can read the Android contacts. Their
names also appear in Phone and Mail [C, S58]. The extension needs the contacts at rest on the iPhone (below), which is
new: today they are memory only (C10) [R].

**What it needs.** An app extension that conforms to `ContactProviderExtension` (extension point
`com.apple.contact.provider.extension`, ExtensionKit) [C, S58]; `ContactProviderManager` is used only in the app, not
in an extension, and `enable()` may prompt and throws `deniedByUser` [C, S59]. Items are
`ContactItem.contact(CNMutableContact, Identifier)`, enumerated in pages with sync anchors [C, S58]. The extension must
read the contacts from storage it shares with the app: an App Group (the app's first entitlements file) and a file of
the Android contacts [I]. The extension "should definitely NOT be running prior to first unlock" [DTS, S64], so a
protection class such as `completeUntilFirstUserAuthentication` fits [I]. iOS 18+ only; on iOS 17 the switch is
unavailable [I]. Whether `NSContactsUsageDescription` is also required for a provider-only design: [U].

**Unknown until a device test on iOS 27.2 [U]:** how provided contacts look in the Contacts app (DTS says "visible in
contacts"; a third-party post describes a separate read-only list [3P, S73]) and in Phone search and Siri; whether the
system links them with the person's own card for the same person; whether names on the iPhone's own incoming calls
use them (a third-party post says only the number showed on a locked iPhone [3P, S73]; gateway calls are not affected,
since the app sets `localizedCallerName`); the item limit (`itemsLimitReached`, number undocumented [C, S61]);
whether `signalEnumerator(for:)` works while the app runs in the background under `bluetooth-central`.

**Fit for D22.** "Turning the contacts switch off removes only the contacts the app added" is what `disable()` does
by design, and deleting the app removes them too, with no identifier map that could break on a new iPhone [C for the
API; I for the fit].

### B2. A copy in the person's own address book (Contacts framework)
**What it gives the user.** Ordinary contacts: Contacts search and names for the iPhone's own calls and messages [I],
and the system's name and photo match for gateway calls with a `.phoneNumber` handle [C, S5, S10].

**Where the copies go.** `add(_:toContainerWithIdentifier:)` with nil writes to the default container, "where the
user wants new contacts to be added implicitly" [C, S46, S48]. Container types are local, Exchange and CardDAV ("such
as iCloud") [C, S49]; on most iPhones the default is iCloud [I]. iCloud Contacts are encrypted "in transit & on
server" with keys held by Apple, under both Standard and Advanced Data Protection [X, S93], and sync to the person's
other devices [I]. An app cannot create its own container or account (no such API) [C by the API surface, S50]; it
can mark its copies with a group in an iCloud or local container (Exchange has no groups) [C, S50]; whether a
limited-access app may create groups is [U]. "There is only one local container for a device" [C, S49]; whether it is
writable while iCloud Contacts is on is [U].

**Access.** `NSContactsUsageDescription` is required [C, S54]. iOS 18 limited access: "Your app has automatic access
to contacts it creates" [C, S45]; "With limited access … Just like Full access, your app can modify or create
contacts" [C, S41]. Seeing the person's other contacts (to avoid duplicates) needs full access [C, S45], and App
Review 5.1.1(iii) prefers the picker to full access to Contacts [C, S90]. iOS 17 has no limited mode [C, S47].

**Keeping them right.** `CNContact.identifier` "only uniquely identifies the contact on the current device" [C, S51]:
the app's map from gateway id to identifier does not survive a new iPhone or a restore, while iCloud brings the cards
back, so "remove only what the app added" cannot be guaranteed after a migration [I]. `transactionAuthor` (iOS 15) with
`excludedTransactionAuthors` (iOS 13) tells the app's writes from the person's edits [C, S52, S53]; the change-history
enumerator is documented for Objective-C only [C, S53]. The system links contacts from different accounts
automatically, and there is no public link or unlink API [C, S50]; a copy next to the person's own iCloud card for the
same person is a visible duplicate [I]. The note field needs an entitlement Apple must grant [C, S55]; there is no
favorites property [C by absence, S50]. Deleting the app does not remove the copies, and once access is turned off the
app cannot delete them [I].

**Privacy and review.** Every app with Contacts access reads the copies [I]; they go to iCloud (not end-to-end
encrypted [X]) and into backups [I]. App Review 5.1.2(iv) ("Do not use information from Contacts … to build a contact
database for your own use") is probably not about the person's own contacts copied onto their own phone [C for the
text, S90; I].

### B3. No copy: names on the call screen only (today)
`localizedCallerName`: "By default, the system automatically provides a localized caller name using information like
the user's contacts based on the supplied caller identifier. You can set this property to override the
system-provided value." [C, S5]. The app already sets the Android contact's name (C16) [R]. Nothing is written to the
address book; the iPhone's own calls get no names from Android.

### B4. Considered and not proposed
- A vCard the person imports through the share sheet (`CNContactVCardSerialization`, iOS 9) [C, S57]: the same
  iCloud trade-offs as B2, and the app can never update or remove the copies [I]; whether iOS 27.2 offers importing a
  .vcf from the share sheet is [U].
- A Call Directory extension: entries in bulk, never per call, no web request; the person enables it in Settings; the
  system shows "(App Name) Caller ID: <name>" when no contact matches [C, S20, S21]. It "ONLY applies to standard call
  calls, it does NOT apply to voip calls" [DTS Jan 2025, S66], so it would label only the iPhone's own SIM calls, by
  copying gateway numbers and names into a system database.
- Live Caller ID Lookup needs the developer's own private-information-retrieval server [C, S22]: excluded (no server).
- Siri finding gateway contacts without the Contacts app (`INVocabulary`; iOS 27 `phonePerson` with Spotlight
  indexing): deferred with A3.

### What the gateway must add before any copy [R, with S94]
- `dataset_changed(CONTACTS)` from a contacts change observer (today only the call log has one, `CommandRouter.kt`).
  `ContactsReader.version()` already hashes every RawContacts `_ID:VERSION` and is used only by tests.
- `Contact.revision` set (`WireMapping.contact`), from that hash or from `CONTACT_LAST_UPDATED_TIMESTAMP` [C, S94].
- A stable id. Android documents the Contacts `_ID` as "Row ID. Consider using LOOKUP_KEY instead", and LOOKUP_KEY
  "contains hints on how to find the contact if its row id changed as a result of a sync or aggregation" [C, S94]. A
  lookup-key field is a protocol change (constants, proto, generators, both languages: CLAUDE.md conventions).
- The iPhone reconciles (`reconcile_request`, which the gateway already answers for CONTACTS) or re-reads the list,
  and never deletes on an empty or refused page (Android's contacts permission revoked).

### Recommendation B
1. **Switch 3 uses a Contact Provider extension (B1), off until the person turns it on or answers at setup, iOS 18+
   only.** Offer it only after device tests T9 to T11 pass with synthetic contacts. Certainty: API and removal
   confirmed; iCloud exclusion stated by Apple DTS (iOS 18 era); presentation on iOS 27.2 UNKNOWN.
2. **B2 (the person's own address book) only if B1 fails its device test, and only as the owner's explicit choice**
   (question 5): limited access, the iCloud warning in the switch text, a group, and the plain note that copies can
   stay after a new iPhone or after the app is deleted. Certainty: API confirmed; consequences inferred.
3. The gateway changes above come first for either option; the new at-rest data on the iPhone (B1's file or B2's map)
   gets a PRIVACY_DATA_MAP row and is deleted at Unpair.

## C. SMS

### C1. The Messages app: not possible
No public API puts received SMS into the Messages app's conversation list or lets Messages send through the Android
SIM [I, from absence across Apple's documentation, update pages and release notes up to iOS 27.3 beta 3, S34–S37,
S83; high confidence]. What each nearby API does [C]:
- Messages framework: sticker packs and iMessage apps; `MSConversation` inserts or sends only from inside Messages,
  while the iMessage app is visible and after a recent touch by the person [S76, S77].
- Critical Messaging API (18.2): sends SMS only to numbers authorized beforehand, only while the app is in the
  background, rate-limited [S78]; it is meant for critical situations and uses the iPhone's own SMS service [I].
- `MFMessageComposeViewController`: Messages sends on the iPhone's own service after the person approves; `sms:`
  links "go directly to the Messages app" [S79].
- SMS and MMS filter extension: classifies messages from unknown senders that already arrive in Messages [S80].
- Default messaging app (18.2): only `im:` links, which "must not include any message text" [S81].
- TelephonyMessagingKit (26.0): a default carrier messaging app receives every SMS, MMS and RCS of the iPhone's own SIM
  instead of Messages; its users need an EU account and a device in the EU [S82].

Spec §15 also says to keep Android SMS in this app and not to promise Apple Messages.

### C2. What brings SMS closer to the iPhone instead
- Today: local notifications with the sender and the text (C14) [R].
- Communication notifications (iOS 15+): a sender avatar; the sender matched to the iPhone's contacts with a
  `.phoneNumber` handle and suggestion type none, which "ensures an exact match"; they break through the scheduled
  summary by default and can break through Focus [C, S84]. They work with local notifications posted by the app
  ("You can also do this in your main app process for local notifications") [C, S40]. WWDC21: they "will be announced
  by default" by Siri on a supported audio device such as AirPods Pro [C, S40]; whether that still depends on an
  Announce Notifications setting, and its default, is [U] (Apple Support pages not opened). Announcement
  authorization "is always included" since iOS 15 [C, S85], so today's notifications can already be announced if the
  person turns it on for the app [I]. They need the Communication Notifications capability (entitlement key name
  [U]) and `INInteraction` donations, which keep sender identities (and the text if passed) on the device until
  deleted with `deleteAll` [C, S86].
- Focus filters (iOS 16, `SetFocusFilterIntent`), for example per SIM [C, S87].
- Siri messaging (SiriKit `INSendMessageIntent`; the iOS 27 messages schemas): deferred with A3.

### Recommendation C
Tell the owner plainly that gateway SMS cannot appear in Messages. SMS stay in the app and its notifications.
Communication notifications are a later, separate opt-in (they create on-device Siri donation data and change the
announce default, which can read one-time codes aloud), not one of D22's three switches. Certainty: each API's scope
confirmed; "no API" inferred from absence.

## The honest limit while G2-MEDIA is open
- A call answered on the iPhone (Lock Screen, the app, a headset or a car) is answered **on the Android phone**: the
  gateway calls `Call.answer` with no audio route change, and the development gateway has no MEDIA port, so the
  iPhone's audio engine never starts [R]. The voice uses the Android phone's earpiece or its connected headset [I]. To
  talk, the person picks up the Android phone.
- What the iPhone shows: CallKit's connected-call screen with a timer and the system controls. In this app **Keypad**
  sends real DTMF to the gateway and **Hold** sends hold or unhold when the gateway offers it (shown only then, after
  fix 5 of Recommendation A) [R]; **Mute** is refused, and CallKit has no property to hide it [C, S4];
  **Speaker** or the audio route changes only the silent iPhone route [I]. The system screen shows no text of the
  app's own [I].
- So the honesty lives where the app writes the text: (1) the switch's explanation in Settings and at setup, before it
  is turned on (draft: "Your iPhone rings and you can answer, decline, hold or send tones. Until call audio on the
  iPhone works, the voice stays on your Android phone: pick it up to talk. Mute and speaker on the iPhone's call
  screen do nothing."); (2) the app's own call screen, which already says "The call's audio stays on the Android
  phone." / «صدای تماس روی گوشی اندروید می‌ماند.» [R]; (3) a local notification right after an answer taken on the
  iPhone while the app is not in front: "Answered on your Android phone: pick it up to talk" (whether it shows in the
  background is part of T6) [I].
- No product, store or marketing text says the iPhone makes or carries calls while G2-MEDIA is open (CLAUDE.md). The
  ring is a real carrier call on the Android phone that the authenticated link reported: never a made-up call and
  never a keepalive (spec §15, §20).

## Device tests before a switch is offered
iPhone17,2 on iOS 27.2 with the paired gateway; synthetic contacts only; a real call only with the owner on a
consenting line (SIM-CONTROL rules). First, the CALLKIT log lines gain the `NSError` domain and code of a refused
report or transaction (never a number, name or digit), so `missingVoIPBackgroundMode`, `unentitled`, `invalidAction`
and `filteredBy*` can be told apart.
- **T1** incoming report with the app in front, no `voip`. **T2** in-app dial (`CXStartCallAction`) in front.
  **T3** incoming with the app in the background. **T4** locked. **T5** after a Core Bluetooth state-restoration
  relaunch. **T6** answer from the Lock Screen: `CXAnswerCallAction` arrives, `call_command` is sent, the notification
  of the honest limit shows.
- **T7** Recents on: the entry's label and name, the contact card's history, a withheld number, a link drop during the
  call (one entry, the right duration), a tap leading to `INStartCallIntent`, the confirmation and `call_dial`.
- **T8** answer from AirPods and, if available, a car; whether the iPhone's music is interrupted.
- **T9** a Contact Provider with about 5 000 synthetic contacts: enable, presentation in Contacts and Phone search,
  linking with an existing synthetic card for the same person, `itemsLimitReached`, the extension's memory,
  `signalEnumerator` in the background.
- **T10** the caller name from provided contacts on an incoming call on the iPhone's own line, locked and unlocked
  (only if the iPhone has its own SIM; otherwise not run).
- **T11** switch off (`disable()`), Unpair and deleting the app each remove every provided contact.
- **T12** (only if B2 is chosen) limited access: created contacts stay readable after the person changes the limited
  set; the local container is writable with iCloud on; a group can be created.

## Implementation outline (debug builds; host tests first; D21 rules)
- **A, calls.**
  - Settings (D17 shell, U10) and the setup step (U8): switch 1 (a new UserDefaults key) and switch 2 (bound to the
    existing `PhoneCenter.callsInPhoneRecents`), disabled while switch 1 is off; strings in the seven languages,
    drafts marked for native review. The development PhoneView toggle stays as the DEV-UI contract protects it.
  - The defaults and the dependency in a pure, host-tested type (SimCompanionPhone or SimCompanionShell) with
    mutation-smoke entries; today the default lives in untested App code.
  - Switch 1 off: an incoming-call notification kind, removed at the call's end, and answer or decline from the app's
    screen without CallKit.
  - If the owner agrees to question 3: `CallKitPlanner` ends a call answered elsewhere with `answeredElsewhere`, keeps
    a call's UUID through a short reconnect, and does not report calls started on Android; `CallKitPlannerTests` cases.
  - `CXCallUpdate.supportsHolding` and `supportsDTMF` from `supported_actions`.
  - `INStartCallIntent`: `onContinueUserActivity` in `SimCompanionApp.swift` (anchored by the DEV-UI contract: the
    `scenePhase` hook stays first), a parser in SimCompanionShell with tests, a confirmation naming the Android SIM,
    emergency numbers to `tel:`.
  - `SRResearchDataGeneration` = NO in `project.yml` if the owner agrees (question 6).
  - PRIVACY_DATA_MAP: C3 (the new key), C16 (backups UNKNOWN; mirrored calls), the Unpair text.
- **B, contacts (Contact Provider).**
  - An extension target in `project.yml` (iOS 18), an App Group for the app and the extension (the first entitlements
    file), a file of the Android contacts in the App Group container (`completeUntilFirstUserAuthentication`, excluded
    from backup), and its PRIVACY_DATA_MAP row.
  - A pure mapper and planner in SimCompanionPhone (gateway `Contact` to item, ids per pairing, never deleting on an
    empty or refused page) with host tests; `enable()`, `disable()` and `signalEnumerator` from `PhoneCenter`; switch
    off and Unpair call `disable()` and delete the file.
  - The gateway changes listed under B; if a usage string turns out to be needed, the DEV-UI contract and
    `scripts/check-l10n.py --ios` (exact usage keys, branch `claude/ws-u-ui-ios`) change with it.
- **C, SMS.** Nothing under D22.

## Questions for the owner
1. **Setup.** Offer the three switches once during setup, each with its explanation (recommended), or only in
   Settings? Skipped means off.
2. **System call screen and `voip`.** If the device test shows CallKit needs the `voip` background mode, keep switch 1
   "Not available" (recommended), or open a new ADR to add `voip` (App Review risk while the iPhone has no call
   audio)?
3. **Calls started or answered on the Android phone.** Keep showing them on the iPhone's call screen (today), or not
   (recommended: they would be iPhone calls with no voice that interrupt the iPhone's audio and enter Recents)?
4. **Recents.** Off by default and asked at setup (recommended), or on by default? On means numbers and names in the
   iPhone's call history, possibly synced to the owner's other Apple devices through iCloud, possibly known to Apple
   Intelligence, and kept after Unpair or deleting the app.
5. **Contacts: copy or not, and where.** (a) A separate list provided by the app (Contact Provider, iOS 18+): removed
   completely when the switch is turned off or the app is deleted, not in iCloud according to Apple DTS, readable by
   apps with Contacts access; recommended, after the device test. (b) Into the owner's own address book: usually
   iCloud, not end-to-end encrypted, duplicates, may stay after a new iPhone or after deleting the app. (c) No copy:
   names only on the call screen and in the app.
6. **Privacy by default.** Set `SRResearchDataGeneration` = NO, so health-research apps get no speech metrics during
   these calls (recommended: yes).
7. **Wording.** The English and Persian explanation of switch 1 (draft above) and of switches 2 and 3.

## Consequences
- D22's switches are built against this ADR with their defaults off. None is offered to a user before its device
  tests pass; none is installed on a phone or merged to `main` without the owner (D21).
- If `voip` turns out to be required, A1 stops there; ADR-0009 decision 1 and the build check are not changed by this
  ADR.
- New iPhone data at rest appears only with switch 3 and gets its PRIVACY_DATA_MAP row before the code merges.
- BACKLOG "Use for calls and texts" (default calling and messaging apps) is DEFERRED until G2-MEDIA passes (A4, C1).
- D17 owner question 6 (CallKit or a notification for incoming calls) becomes switch 1.
- Follow-up: C16's and the `CallController` comment's "in device backups" become UNKNOWN.

## Sources
Apple documentation (read through the JSON API, 2026-12-06):
- S1 CallKit overview — https://developer.apple.com/documentation/callkit
- S2 `includesCallsInRecents` — https://developer.apple.com/documentation/callkit/cxproviderconfiguration/includescallsinrecents
- S3 `localizedName` (deprecated) — https://developer.apple.com/documentation/callkit/cxproviderconfiguration/localizedname
- S4 `CXCallUpdate` — https://developer.apple.com/documentation/callkit/cxcallupdate
- S4b `CXCallEndedReason.answeredElsewhere` — https://developer.apple.com/documentation/callkit/cxcallendedreason/answeredelsewhere
- S5 `localizedCallerName` — https://developer.apple.com/documentation/callkit/cxcallupdate/localizedcallername
- S6 `CXStartCallAction.contactIdentifier` — https://developer.apple.com/documentation/callkit/cxstartcallaction/contactidentifier
- S7 `reportNewIncomingCall` — https://developer.apple.com/documentation/callkit/cxprovider/reportnewincomingcall(with:update:completion:)
- S8 incoming-call error codes — https://developer.apple.com/documentation/callkit/cxerrorcodeincomingcallerror-swift.struct/code
- S9 `missingVoIPBackgroundMode` — https://developer.apple.com/documentation/callkit/cxerror/code/missingvoipbackgroundmode
- S10 Making and receiving VoIP calls — https://developer.apple.com/documentation/callkit/making-and-receiving-voip-calls
- S11 Responding to VoIP notifications from PushKit — https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit
- S12 Core Bluetooth background processing (archive) — https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html
- S13 `UIBackgroundModes` — https://developer.apple.com/documentation/bundleresources/information-property-list/uibackgroundmodes
- S14 `SRResearchDataGeneration` — https://developer.apple.com/documentation/bundleresources/information-property-list/srresearchdatageneration
- S15 Preparing your app to be the default calling app — https://developer.apple.com/documentation/callkit/preparing-your-app-to-be-the-default-calling-app
- S16 `com.apple.developer.calling-app` — https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.calling-app
- S17 Initiating VoIP conversations with LiveCommunicationKit — https://developer.apple.com/documentation/livecommunicationkit/initiating-voip-conversations-with-livecommunicationkit
- S18 Preparing your app to be the default dialer app — https://developer.apple.com/documentation/livecommunicationkit/preparing-your-app-to-be-the-default-dialer-app
- S19 `com.apple.developer.dialing-app` — https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.dialing-app
- S20 Identifying and blocking calls — https://developer.apple.com/documentation/callkit/identifying-and-blocking-calls
- S21 `CXCallDirectoryManager.openSettings` — https://developer.apple.com/documentation/callkit/cxcalldirectorymanager/opensettings(completionhandler:)
- S22 Live Caller ID Lookup — https://developer.apple.com/documentation/identitylookup/understanding-how-live-caller-id-lookup-preserves-privacy
- S23 CallKit updates — https://developer.apple.com/documentation/updates/callkit
- S24 LiveCommunicationKit updates — https://developer.apple.com/documentation/updates/livecommunicationkit
- S25 `CXSetTranslatingCallAction` — https://developer.apple.com/documentation/callkit/cxsettranslatingcallaction
- S26 `INStartCallIntent` — https://developer.apple.com/documentation/intents/instartcallintent
- S27 `INIntentResponse.userActivity` — https://developer.apple.com/documentation/intents/inintentresponse/useractivity
- S28 `NSUserActivityTypes` — https://developer.apple.com/documentation/bundleresources/information-property-list/nsuseractivitytypes
- S29 `application(_:handlerFor:)` — https://developer.apple.com/documentation/uikit/uiapplicationdelegate/application(_:handlerfor:)
- S30 Siri entitlement — https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.siri
- S31 `INVocabulary` — https://developer.apple.com/documentation/intents/invocabulary
- S32 App Intents phone domain — https://developer.apple.com/documentation/appintents/app-schema-domain-phone
- S33 `phone.startCall` — https://developer.apple.com/documentation/appintents/appschema/phoneintent/startcall
- S34 iOS 27 release notes — https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes
- S35 iOS 27.2 release notes — https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27_2-release-notes
- S36 iOS 27.3 release notes — https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27_3-release-notes
- S37 iOS 26 release notes — https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-26-release-notes
- S43 CarPlay Developer Guide (October 2026) — https://developer.apple.com/download/files/CarPlay-Developer-Guide.pdf
- S44 CarPlay communication apps — https://developer.apple.com/documentation/carplay/communication-apps
- S45 Accessing the contact store — https://developer.apple.com/documentation/contacts/accessing-the-contact-store
- S46 `CNSaveRequest` — https://developer.apple.com/documentation/contacts/cnsaverequest
- S47 `CNAuthorizationStatus.limited` — https://developer.apple.com/documentation/contacts/cnauthorizationstatus/limited
- S48 `defaultContainerIdentifier()` — https://developer.apple.com/documentation/contacts/cncontactstore/defaultcontaineridentifier()
- S49 `CNContainerType` (and `.local`) — https://developer.apple.com/documentation/contacts/cncontainertype
- S50 Contacts framework (containers, groups, unified contacts) — https://developer.apple.com/documentation/contacts
- S51 `CNContact.identifier` — https://developer.apple.com/documentation/contacts/cncontact/identifier
- S52 `CNSaveRequest.transactionAuthor` — https://developer.apple.com/documentation/contacts/cnsaverequest/transactionauthor
- S53 `CNChangeHistoryFetchRequest` — https://developer.apple.com/documentation/contacts/cnchangehistoryfetchrequest
- S54 `NSContactsUsageDescription` — https://developer.apple.com/documentation/bundleresources/information-property-list/nscontactsusagedescription
- S55 Contacts notes entitlement — https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.contacts.notes
- S56 `ContactAccessButton` — https://developer.apple.com/documentation/contactsui/contactaccessbutton
- S57 `CNContactVCardSerialization` — https://developer.apple.com/documentation/contacts/cncontactvcardserialization
- S58 ContactProvider — https://developer.apple.com/documentation/contactprovider
- S59 `ContactProviderManager` — https://developer.apple.com/documentation/contactprovider/contactprovidermanager
- S60 `ContactProviderManager.disable()` — https://developer.apple.com/documentation/contactprovider/contactprovidermanager/disable()
- S61 `itemsLimitReached` — https://developer.apple.com/documentation/contactprovider/contactprovidererror/itemslimitreached
- S76 Messages framework — https://developer.apple.com/documentation/messages
- S77 `MSConversation` — https://developer.apple.com/documentation/messages/msconversation
- S78 Critical Messaging API — https://developer.apple.com/documentation/messages/critical-messaging-api
- S79 `MFMessageComposeViewController` — https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller
- S80 SMS and MMS message filtering — https://developer.apple.com/documentation/identitylookup/sms-and-mms-message-filtering
- S81 Preparing your app to be the default messaging app — https://developer.apple.com/documentation/messages/preparing-your-app-to-be-the-default-messaging-app
- S82 TelephonyMessagingKit — https://developer.apple.com/documentation/telephonymessagingkit
- S83 Default apps updates — https://developer.apple.com/documentation/updates/defaultapps
- S84 Implementing communication notifications — https://developer.apple.com/documentation/usernotifications/implementing-communication-notifications
- S85 `UNAuthorizationOptions.announcement` — https://developer.apple.com/documentation/usernotifications/unauthorizationoptions/announcement
- S86 `INInteraction` — https://developer.apple.com/documentation/intents/ininteraction
- S87 `SetFocusFilterIntent` — https://developer.apple.com/documentation/appintents/setfocusfilterintent
- S88 `UNNotificationSound` — https://developer.apple.com/documentation/usernotifications/unnotificationsound
- S89 `UNNotificationInterruptionLevel.timeSensitive` — https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel/timesensitive

WWDC sessions (transcripts):
- S38 WWDC16 230, Enhancing VoIP Apps with CallKit — https://developer.apple.com/videos/play/wwdc2016/230/
- S39 WWDC26 226 (LiveCommunicationKit) — https://developer.apple.com/videos/play/wwdc2026/226/
- S40 WWDC21 10091, Send communication and Time Sensitive notifications — https://developer.apple.com/videos/play/wwdc2021/10091/
- S41 WWDC24 10121, Meet the Contact Access Button — https://developer.apple.com/videos/play/wwdc2024/10121/
- S42 WWDC24 10123, What's new in privacy — https://developer.apple.com/videos/play/wwdc2024/10123/

App Review and Apple Support:
- S90 App Review Guidelines (Last Updated October 16, 2026) — https://developer.apple.com/app-store/review/guidelines/
- S92 iCloud User Guide, Phone & FaceTime [X] — https://support.apple.com/guide/icloud/icloud-phone-facetime-mmc2662aa6e0/icloud
- S93 iCloud data security overview [X] — https://support.apple.com/en-us/102651

Apple DTS answers on the developer forums [DTS]:
- S62 ContactProvider storage, iCloud and backup (Sep 2024) — https://developer.apple.com/forums/thread/761516
- S63 ContactProvider contacts visible to all apps (2024) — https://developer.apple.com/forums/thread/760600
- S64 `ContactProviderManager` only in the app; not before first unlock (2024) — https://developer.apple.com/forums/thread/760607
- S65 ContactProvider contacts read-only outside the app (2024) — https://developer.apple.com/forums/thread/765571
- S66 ContactProvider "visible in contacts"; Call Directory only for standard calls (Jan–Feb 2025) — https://developer.apple.com/forums/thread/773144
- S67 No Apple Watch relay of `CXProvider` calls (Jun 2026) — https://developer.apple.com/forums/thread/834779
- S68 LiveCommunicationKit `displayName` bug (Oct 2026) — https://developer.apple.com/forums/thread/849718
- S69 PushKit and iOS 26 (Jun 2025) — https://developer.apple.com/forums/thread/787466

Android reference:
- S94 `ContactsContract.Contacts` — https://developer.android.com/reference/android/provider/ContactsContract.Contacts

Third-party reports [3P] (not evidence; they only order the device tests):
- S70 CallKit refusal without `voip`, app in front, iOS 27.0.1 — https://developer.apple.com/forums/thread/852594
- S71 `reportNewIncomingCall` never completes without `voip` — https://github.com/MeshLive/meshlive-ios/pull/3
- S72 background `CXStartCallAction` refused (`invalidAction`), iOS 16.6.1 — https://developer.apple.com/forums/thread/766125
- S73 ContactProvider contacts and the incoming-call name — https://developer.apple.com/forums/thread/859345
- S74 `phone.startCall` `perform()` not called, iOS 27 beta — https://developer.apple.com/forums/thread/839079
- S75 2018 App Review message on CallKit in China, quoted by a developer — https://developer.apple.com/forums/thread/103083

Repository (e8d41f2): `apps/ios/App/SimCompanion/Calls/CallController.swift`, `PhoneCenter.swift`, `InCallView.swift`,
`apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift`, `ConversationStore.swift`, `apps/ios/project.yml`,
`scripts/build-ios.sh`, `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt`,
`WireMapping.kt`, `gateway/telephony/contacts/Contacts.kt`, `docs/PRIVACY_DATA_MAP.md` (C3, C10, C14, C16, RC1, RC2),
`docs/MASTER_SPEC.txt` §15, §16, §18, §20, `docs/FEASIBILITY.md`, `docs/DECISIONS.md` (D17, D21, D22), D17-UI-PLAN
and DEV-UI-CONTRACT on branch `claude/ws-u-ui-ios`.
