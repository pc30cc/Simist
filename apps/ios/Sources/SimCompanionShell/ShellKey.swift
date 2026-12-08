// The key registry of the product shell's string table (`Shell.strings` / `Shell.stringsdict` in the four lproj
// folders of apps/ios/App/SimCompanion, step U4; docs/l10n). Every text the shell shows has a case here, so a view
// never passes a literal and ShellCatalogTests / scripts/check-l10n.py --ios require every key in every language. The
// development table (`Localizable.strings`, en/fa) is not used for shell text and is never edited.
//
// Rules (docs/product/COPY-RULES.md, docs/l10n/GLOSSARY.md, docs/l10n/STYLE.md):
// - Keys are dotted lower-case identifiers. A value with arguments uses positional specifiers only (`%1$@`, `%1$lld`),
//   listed in `placeholders` and filled with String(format:) / String.localizedStringWithFormat; one key per
//   sentence, never assembled from parts. A key whose text depends on a count lives in Shell.stringsdict (`isPlural`).
// - en.lproj/Shell.strings is the source of the wording (U4). The comment after each case repeats the English for
//   reading; when they differ, the table wins. Our own words only; no full-calling, quality or "encrypted" copy.

public enum ShellKey: String, Sendable, CaseIterable {
    // App
    case appName = "app.name" // 2Tell (owner decision D36; not translated)

    // Link status (LinkBadge, CompanionStatus)
    case statusLinked = "status.linked" // Linked
    case statusLinkedDetail = "status.linked.detail" // Using your saved pairing
    case statusNotLinked = "status.not_linked" // Not linked
    case statusNotPaired = "status.not_paired" // Not paired
    case statusSample = "status.sample" // Sample phone

    // Recovery (CompanionStatus)
    case recoveryBluetoothNotAllowed = "recovery.bluetooth_not_allowed" // Bluetooth isn't allowed
    case recoveryBluetoothNotAllowedDetail = "recovery.bluetooth_not_allowed.detail" // Allow Bluetooth for 2Tell in Settings.
    case recoveryNotPairedDetail = "recovery.not_paired.detail" // Pair this iPhone with your Android phone to start.
    case recoveryPairing = "recovery.pairing" // Pairing with your Android phone
    case recoveryPairAgain = "recovery.pair_again" // Pair again
    case recoveryPairAgainDetail = "recovery.pair_again.detail" // The saved pairing can't be used any more.
    case recoveryUnpairedOnAndroid = "recovery.unpaired_on_android" // Unpaired on your Android phone
    case recoveryUnpairedOnAndroidDetail = "recovery.unpaired_on_android.detail" // Your Android phone no longer has this pairing. Pair again to use it.
    case recoveryLinkNotUsable = "recovery.link_not_usable" // Your Android phone can't take requests from here
    case recoveryLinkNotUsableDetail = "recovery.link_not_usable.detail" // The phones found each other, but this iPhone can't send requests over this link. 2Tell on your Android phone may be too old for this iPhone.
    case recoveryReconnecting = "recovery.reconnecting" // Reconnecting
    case recoveryLooking = "recovery.looking" // Looking for your Android phone
    case recoveryCannotReach = "recovery.cannot_reach" // Can't reach your Android phone
    case recoveryCannotReachDetail = "recovery.cannot_reach.detail" // Check these:
    case recoveryTipNearby = "recovery.tip.nearby" // Your Android phone is nearby.
    case recoveryTipBluetooth = "recovery.tip.bluetooth" // Both phones have Bluetooth on.
    case recoveryTipRunning = "recovery.tip.running" // 2Tell is running on the Android phone.
    case recoveryLinkStopped = "recovery.link_stopped" // Link stopped on this iPhone
    case recoveryLinkStoppedDetail = "recovery.link_stopped.detail" // Nothing is looking for your Android phone.
    case recoveryStartOnDevelopmentScreens = "recovery.start_on_development_screens" // For now, start the link on the development screens.

    // Actions
    case actionOpenSettings = "action.open_settings" // Open Settings
    case actionPairNow = "action.pair_now" // Pair now
    case actionPairAgain = "action.pair_again" // Pair again
    case actionScanNewCode = "action.scan_new_code" // Scan a new code
    case actionForgetPairing = "action.forget_pairing" // Forget the pairing first
    case actionOpenPhoneApp = "action.open_phone_app" // Open the Phone app

    // Pills (ShellFeature, ReleaseFacts)
    case pillWorks = "pill.works" // Works
    case pillInTesting = "pill.in_testing" // In testing
    case pillNotYet = "pill.not_yet" // Not yet
    case pillNotShared = "pill.not_shared" // Not shared by your Android phone
    case pillChecking = "pill.checking" // Checking with your Android phone
    case pillSample = "pill.sample" // Sample

    // Features (ShellFeature)
    case featureReadMessages = "feature.read_messages" // Read messages
    case featureSendTexts = "feature.send_texts" // Send texts
    case featureCallHistory = "feature.call_history" // Call history
    case featureContacts = "feature.contacts" // Contacts
    case featurePlaceCalls = "feature.place_calls" // Place calls
    case featureAnswerAndEndCalls = "feature.answer_end_calls" // Answer and end calls
    case featureUssdCodes = "feature.ussd_codes" // USSD codes
    case featureCallAudio = "feature.call_audio" // Call audio on this iPhone
    case featureChooseWhatToCopy = "feature.choose_what_to_copy" // Choose what to copy
    case featurePrivatePreviews = "feature.private_previews" // Message preview privacy

    // Reasons (ShellFeature)
    case reasonNotLinked = "reason.not_linked" // Link with your Android phone to use this.
    case reasonNotSharedAllow = "reason.not_shared.allow" // Allow it in 2Tell on that phone.
    case reasonNotSharedDefaultPhoneApp = "reason.not_shared.default_phone_app" // It needs 2Tell as the default phone app on that phone.
    case reasonCallAudio = "reason.call_audio" // For now you talk on the Android phone.
    case reasonUssdNotOffered = "reason.ussd_not_offered" // Your Android phone doesn't offer USSD codes yet.
    case reasonChooseWhatToCopy = "reason.choose_what_to_copy" // For now copying starts by itself once the phones are linked.
    case reasonPrivatePreviews = "reason.private_previews" // For now message notifications show the text.

    // What works today (ReleaseFacts)
    case whatWorksTitle = "whatworks.title" // What works today
    case whatWorksLinkWhileOpen = "whatworks.link_while_open" // Pairing and the link between the phones, while the app is open on both phones
    case whatWorksLinkInBackground = "whatworks.link_in_background" // The link with an app in the background, the screen locked or after a restart
    case whatWorksMessagesHistoryContacts = "whatworks.messages_history_contacts" // Messages, call history, contacts
    case whatWorksCalls = "whatworks.calls" // Placing, answering and ending calls
    case whatWorksCallsNote = "whatworks.calls.note" // Calls go out on your Android phone's SIM. For now you talk on the Android phone.
    case whatWorksCallAudio = "whatworks.call_audio" // Call audio on this iPhone
    case whatWorksCallAudioNote = "whatworks.call_audio.note" // For now you talk on the Android phone.
    case whatWorksUssdCodes = "whatworks.ussd_codes" // USSD codes
    case whatWorksUssdCodesNote = "whatworks.ussd_codes.note" // Your Android phone doesn't offer them yet.

    // Android phone card (GatewayCard)
    case batteryUnknown = "battery.unknown" // Battery: unknown
    case batteryLow = "battery.low" // Battery low
    case batteryMedium = "battery.medium" // Battery medium
    case batteryHigh = "battery.high" // Battery high
    case batteryFull = "battery.full" // Battery full
    case batteryCharging = "battery.charging" // Charging
    case batteryNotCharging = "battery.not_charging" // Not charging
    case signalUnknown = "signal.unknown" // Signal unknown
    case signalNone = "signal.none" // No signal
    case signalWeak = "signal.weak" // Weak signal
    case signalFair = "signal.fair" // Fair signal
    case signalGood = "signal.good" // Good signal
    case signalStrong = "signal.strong" // Strong signal
    case simNumbered = "sim.numbered" // SIM %1$lld
    case simRoaming = "sim.roaming" // Roaming
    case simDefaultForCalls = "sim.default_calls" // Default for calls
    case simDefaultForTexts = "sim.default_texts" // Default for texts
    case simDefaultsSetThere = "sim.defaults_set_there" // Set on the Android phone
    case simNoneReported = "sim.none_reported" // Your Android phone reports no SIM card
    case simServiceInService = "sim.service.in_service" // In service
    case simServiceNoService = "sim.service.no_service" // No service
    case simServiceEmergencyOnly = "sim.service.emergency_only" // Emergency calls only
    case simServiceRadioOff = "sim.service.radio_off" // Mobile network off
    case simServiceUnknown = "sim.service.unknown" // Service unknown
    case deviceDetailsNotShared = "device.details_not_shared" // Not shared by this version yet
    case deviceLastReported = "device.last_reported" // Last reported by your Android phone

    // Setup (SetupFlow)
    case setupChip = "setup.chip" // Setup %1$lld of %2$lld

    // Pair step failures (IssueKeys.pairingProblem)
    case pairingProblemExpired = "pairing.problem.expired" // The code ran out. Show a new code on your Android phone, then scan it.
    case pairingProblemNotAccepted = "pairing.problem.not_accepted" // This code wasn't accepted. Scan a new code from your Android phone.
    case pairingProblemAlreadyPaired = "pairing.problem.already_paired" // This iPhone is already paired. Forget that pairing first.
    case pairingProblemPairAgain = "pairing.problem.pair_again" // The saved pairing can't be used any more. Pair again.

    // Command issues (IssueKeys.key(CommandIssue)); "Nothing was sent" only where nothing was sent.
    case issueNotConnected = "issue.not_connected" // Not linked to your Android phone. Nothing was sent.
    case issueProtocolTooOld = "issue.protocol_too_old" // 2Tell on your Android phone is too old for this. Nothing was sent.
    case issueFeatureNotServed = "issue.feature_not_served" // Your Android phone doesn't offer this right now. Nothing was sent.
    case issueInvalidNumber = "issue.invalid_number" // This number isn't valid. Nothing was sent.
    case issueServiceCodeRefused = "issue.service_code_refused" // Codes with * or # can't be dialled as a number. Nothing was sent.
    case issueInvalidDigit = "issue.invalid_digit" // This key can't be sent during the call.
    case issueCallNotFound = "issue.call_not_found" // The call has ended.
    case issueActionNotOffered = "issue.action_not_offered" // This isn't available for the call right now.
    case issueEmergencyNumberRefused = "issue.emergency_number_refused" // Emergency numbers are never dialled through your Android phone from here. Use this iPhone's own Phone app.
    case issueRoleNotHeld = "issue.role_not_held" // Refused: 2Tell isn't the default phone or messages app on your Android phone.
    case issuePermissionMissing = "issue.permission_missing" // Refused: a permission is missing on your Android phone.
    case issueSimUnavailable = "issue.sim_unavailable" // Refused: the chosen SIM isn't available.
    case issueConsentRequired = "issue.consent_required" // Refused: this needs your consent on your Android phone first.
    case issueCommandExpired = "issue.command_expired" // Refused: the request arrived too late. Nothing was done.
    case issueOperationConflict = "issue.operation_conflict" // Refused: this clashes with an earlier request. Nothing was done.
    case issuePeerUnpaired = "issue.peer_unpaired" // Refused: the request belongs to an earlier pairing. Nothing was done.
    case issueNoService = "issue.no_service" // Your Android phone has no mobile service.
    case issueCarrierRejected = "issue.carrier_rejected" // The mobile network refused it.
    case issueBusy = "issue.busy" // Your Android phone is busy with another request. Try again later.
    case issueInvalidTarget = "issue.invalid_target" // Your Android phone refused this number or code.
    case issueUnsupported = "issue.unsupported" // Your Android phone doesn't support this right now.
    case issueGatewayStorageUnavailable = "issue.gateway_storage_unavailable" // Your Android phone couldn't record the request safely. Nothing was done.
    case issueOutcomeUnknown = "issue.outcome_unknown" // Outcome unknown: it may or may not have happened. It wasn't repeated; sending again could do it twice.
    case issueNoAnswer = "issue.no_answer" // No answer from your Android phone in time: the outcome is unknown. It wasn't repeated.
    case issueFailed = "issue.failed" // It didn't work.

    // Message delivery (IssueKeys.key(DeliveryStatus)); a missing report is never shown as a failure.
    case deliverySending = "delivery.sending" // Sending
    case deliveryAccepted = "delivery.accepted" // Accepted by your Android phone
    case deliverySubmitted = "delivery.submitted" // Handed to the network
    case deliverySent = "delivery.sent" // Sent
    case deliveryDelivered = "delivery.delivered" // Delivered
    case deliveryPartial = "delivery.partial" // %1$lld of %2$lld parts delivered
    case deliveryFailed = "delivery.failed" // Not delivered
    case deliveryNotSent = "delivery.not_sent" // Not sent
    case deliveryUnknown = "delivery.unknown" // Outcome unknown
    case deliveryQueued = "delivery.queued" // Waiting to send
    case deliveryDraft = "delivery.draft" // Draft
    case deliveryOther = "delivery.other" // Message
    case deliveryReceived = "delivery.received" // Received

    // Emergency numbers (EmergencyNumbers)
    case emergencyUseOwnPhoneApp = "emergency.use_own_phone_app" // For emergencies use this iPhone's own Phone app.

    // Tabs (ShellTab)
    case tabCalls = "tab.calls" // Calls
    case tabContacts = "tab.contacts" // Contacts
    case tabMessages = "tab.messages" // Messages
    case tabSettings = "tab.settings" // Settings

    // List rows (RecentsPresenter, ContactsPresenter, ThreadListPresenter)
    case numberWithheld = "number.withheld" // No caller ID
    case numberUnknown = "number.unknown" // Unknown number
    case callTypeIncoming = "call_type.incoming" // Incoming call
    case callTypeOutgoing = "call_type.outgoing" // Outgoing call
    case callTypeMissed = "call_type.missed" // Missed call
    case callTypeDeclined = "call_type.declined" // Declined call
    case callTypeBlocked = "call_type.blocked" // Blocked call
    case callTypeOther = "call_type.other" // Call
    case phoneTypeMobile = "phone_type.mobile" // Mobile
    case phoneTypeHome = "phone_type.home" // Home
    case phoneTypeWork = "phone_type.work" // Work
    case phoneTypeMain = "phone_type.main" // Main
    case phoneTypeOther = "phone_type.other" // Other
    case recentsFilterAll = "recents.filter.all" // All
    case recentsFilterMissed = "recents.filter.missed" // Missed
    case recentsEmpty = "recents.empty" // No calls yet
    case recentsEmptyMissed = "recents.empty.missed" // No missed calls
    case contactsFavourites = "contacts.favourites" // Favourites
    case contactsEmpty = "contacts.empty" // No contacts yet
    case threadsFilterAll = "threads.filter.all" // All
    case threadsFilterUnread = "threads.filter.unread" // Unread
    case threadsEmpty = "threads.empty" // No messages yet
    case threadsEmptyUnread = "threads.empty.unread" // No unread messages
    case threadsUnread = "threads.unread" // Unread
    case threadsUnreadCount = "threads.unread_count" // %1$lld unread (plural: Shell.stringsdict)
    case threadsOlderLoad = "threads.older.load" // Load older messages
    case threadsOlderLoading = "threads.older.loading" // Loading older messages
    case threadsOlderUnknown = "threads.older.unknown" // Older messages can't be asked for yet
    case threadsOlderNone = "threads.older.none" // No older messages
    case threadsOlderFull = "threads.older.full" // This iPhone holds as many messages as it can
    case searchNoResults = "search.no_results" // No results
    case actionCall = "action.call" // Call
    case actionMessage = "action.message" // Message
    case actionCopyNumber = "action.copy_number" // Copy number

    // Sample phone (DemoShellSource, LiveCallRule)
    case sampleBanner = "sample.banner" // Sample phone · made-up data
    case sampleBannerAccessibility = "sample.banner.accessibility" // Sample phone with made-up data. Exit sample phone
    case sampleExit = "sample.exit" // Exit
    case sampleNoCall = "sample.no_call" // Sample phone: no call was made.
    case sampleNothingSent = "sample.nothing_sent" // Sample phone: nothing was sent.
    case sampleNothingDeleted = "sample.nothing_deleted" // Sample phone: nothing was deleted.
    case samplePreviewDuringCall = "sample.preview_during_call" // The sample call can't be shown during a call.

    // Sample call preview (DemoCallPreview, U11): in the app only; never CallKit, no ringtone, no sound
    case sampleCallOpen = "sample.call.open" // Show a sample call
    case sampleCallOpenDetail = "sample.call.open.detail" // See how a call screen looks. Nothing rings and no call is made.
    case sampleCallTitle = "sample.call.title" // Sample call
    case sampleCallNote = "sample.call.note" // A preview with made-up data. Nothing rings, no sound plays and no call is made.
    case sampleCallAnswer = "sample.call.answer" // Answer
    case sampleCallDecline = "sample.call.decline" // Decline

    // Sample phone data (DemoDataset): fictional, localized per language; no digits (the only code-like text is the
    // sample code "123 456", passed as %1$@ in ASCII digits); no real person, brand or carrier names.
    case demoContactA = "demo.contact.a" // Maya
    case demoContactB = "demo.contact.b" // Omar
    case demoContactC = "demo.contact.c" // Lina
    case demoContactD = "demo.contact.d" // Daniel
    case demoContactE = "demo.contact.e" // Grace
    case demoContactOrganization = "demo.contact.organization" // Town library
    case demoSimPersonal = "demo.sim.personal" // Personal
    case demoSimWork = "demo.sim.work" // Work
    case demoCarrier = "demo.carrier" // Sample network
    case demoMessageA1 = "demo.message.a1" // Are we still on for lunch tomorrow?
    case demoMessageA2 = "demo.message.a2" // Yes, see you at noon.
    case demoMessageB1 = "demo.message.b1" // Can you call me when you're free?
    case demoMessageB2 = "demo.message.b2" // No rush.
    case demoMessageC1 = "demo.message.c1" // The parcel arrived. Thank you!
    case demoMessageD1 = "demo.message.d1" // The meeting moved to the small room.
    case demoMessageD2 = "demo.message.d2" // Thanks, I'll be there.
    case demoMessageCode = "demo.message.code" // Your sample code is %1$@. This is made-up data.

    // Guided tour (TourScript)
    case tourWelcomeTitle = "tour.welcome.title" // A quick look around
    case tourWelcomeBody = "tour.welcome.body" // This short tour shows where things are.
    case tourCallsTitle = "tour.calls.title" // Calls
    case tourCallsBody = "tour.calls.body" // Your Android phone's call history. This is in testing.
    case tourKeypadTitle = "tour.keypad.title" // Keypad
    case tourKeypadBody = "tour.keypad.body" // Dial a number here. The call goes out on your Android phone's SIM. For now you talk on the Android phone. Placing calls is in testing.
    case tourContactsTitle = "tour.contacts.title" // Contacts
    case tourContactsBody = "tour.contacts.body" // Contacts copied from your Android phone. You can't change them here. This is in testing.
    case tourMessagesTitle = "tour.messages.title" // Messages
    case tourMessagesBody = "tour.messages.body" // Texts copied from your Android phone. Reading and sending texts are in testing.
    case tourLinkBannerTitle = "tour.link_banner.title" // Link status
    case tourLinkBannerBody = "tour.link_banner.body" // When the phones aren't linked, a bar at the top says why and what to do.
    case tourSettingsTitle = "tour.settings.title" // Settings
    case tourSettingsBody = "tour.settings.body" // Your Android phone, SIM cards, copied data and help.
    case tourAndroidPhoneTitle = "tour.android_phone.title" // Your Android phone
    case tourAndroidPhoneBody = "tour.android_phone.body" // Link status, battery and SIM cards, as your Android phone reports them.
    case tourCopiedDataTitle = "tour.copied_data.title" // Copied data
    case tourCopiedDataBody = "tour.copied_data.body" // What this app holds. It stays in the app's memory and is cleared when the app closes. Message notifications stay on this iPhone after the app closes.
    case tourCopiedDataBodyOutside = "tour.copied_data.body.outside" // What this app holds. Apart from what you turned on for the Phone app or the Contacts app, it stays in the app's memory and is cleared when the app closes. Message notifications stay on this iPhone after the app closes.
    case tourHelpTitle = "tour.help.title" // Help
    case tourHelpBody = "tour.help.body" // Tips, a connection check and this tour again.
    case tourSkip = "tour.skip" // Skip
    case tourNext = "tour.next" // Next
    case tourDone = "tour.done" // Done
    case tourProgress = "tour.progress" // %1$lld of %2$lld

    // Preview tab of the development screens (`PreviewEntryView`, tag 3), shell root, keypad button, the shell's own
    // return-to-call banner and the Developer section (U7)
    case previewTab = "preview.tab" // Preview
    case previewTitle = "preview.title" // New design
    case previewNote = "preview.note" // A development preview of the new design. It isn't finished, and parts of it are missing.
    case previewBack = "preview.back" // To come back here, open Settings in the new design and tap Development screens. Closing the app brings you back too.
    case previewOpenShell = "preview.open_shell" // Open the new design
    case previewOpenSample = "preview.open_sample" // Open the sample phone
    case previewNotBuilt = "preview.not_built" // This part of the new design isn't in the preview yet.
    case keypadOpen = "keypad.open" // Keypad
    case callReturn = "call.return" // Back to your call
    case actionTrySample = "action.try_sample" // Try the sample phone
    case actionClose = "action.close" // Close
    case developerTitle = "developer.title" // Developer
    case developerScreens = "developer.development_screens" // Development screens
    case developerScreensDetail = "developer.development_screens.detail" // Leave the new design and go back to the screens used for tests.

    // Setup (U8): Welcome, "Setup 1 of 2: Pair", the scan sheet, "Setup 2 of 2: What your Android phone shares", Ready
    case welcomeTitle = "welcome.title" // Welcome
    case welcomeLead = "welcome.lead" // Texts and calls go through your Android phone's SIM.
    case welcomeFactNearby = "welcome.fact.nearby" // Your Android phone, with its SIM, stays nearby and runs 2Tell.
    case welcomeFactBluetooth = "welcome.fact.bluetooth" // The two phones link directly over Bluetooth.
    case welcomeFactNoServer = "welcome.fact.no_server" // Nothing goes through a server.
    case actionSetUp = "action.set_up" // Set up
    case pairTitle = "pair.title" // Pair with your Android phone
    case pairStepOpen = "pair.step.open" // On your Android phone, open 2Tell. Tap Set up this phone, follow its steps, then tap Pair an iPhone.
    case pairStepScan = "pair.step.scan" // Scan the code your Android phone shows.
    case actionScan = "action.scan" // Scan the code
    case pairWaitingDetail = "pair.waiting.detail" // Keep both phones close until this finishes.
    case pairSecondsLeft = "pair.seconds_left" // %1$lld seconds left (plural: Shell.stringsdict)
    case pairHelpTitle = "pair.help.title" // Pairing help
    case pairHelpCodeTime = "pair.help.code_time" // Each code works once, for two minutes. If it runs out, show a new one on your Android phone.
    case pairHelpFrame = "pair.help.frame" // Hold this iPhone so the whole code is inside the frame.
    case pairHelpOneIPhone = "pair.help.one_iphone" // Your Android phone pairs with one iPhone. If it is paired with another iPhone, unpair it there first.
    case pairHelpNearby = "pair.help.nearby" // Keep both phones close, with Bluetooth on.
    case actionCancel = "action.cancel" // Cancel
    case actionBack = "action.back" // Back
    case scanTitle = "scan.title" // Scan the code
    case scanHint = "scan.hint" // Point the camera at the code on your Android phone.
    case scanCamera = "scan.camera" // Camera for scanning the pairing code
    case scanRead = "scan.read" // Code read
    case scanDeniedTitle = "scan.denied.title" // The camera isn't allowed
    case scanDeniedDetail = "scan.denied.detail" // To scan the code, allow the camera for 2Tell in Settings.
    case forgetTitle = "forget.title" // Forget your Android phone?
    case forgetMessage = "forget.message" // This iPhone forgets the pairing and deletes what it copied: messages, call history, contacts and this app's notifications. To link again, pair again.
    case forgetConfirm = "forget.confirm" // Forget
    case forgetKeep = "forget.keep" // Keep
    case shareTitle = "share.title" // What your Android phone shares
    case shareLead = "share.lead" // This iPhone copies only what your Android phone shares with it.
    case shareCountMessages = "share.count.messages" // %1$lld messages copied so far (plural: Shell.stringsdict)
    case shareCountCalls = "share.count.calls" // %1$lld calls copied so far (plural: Shell.stringsdict)
    case shareCountContacts = "share.count.contacts" // %1$lld contacts copied so far (plural: Shell.stringsdict)
    case shareNote = "share.note" // In this test build, copying starts by itself once the phones are linked. Copies stay only in this app's memory, and closing the app removes them. Message notifications stay on this iPhone after the app closes.
    case shareNoteOutside = "share.note.outside" // In this test build, copying starts by itself once the phones are linked. Apart from what is listed below, copies stay only in this app's memory, and closing the app removes them. Message notifications stay on this iPhone after the app closes.
    case actionContinue = "action.continue" // Continue
    case readyTitle = "ready.title" // You're set
    case readyAndroidPhone = "ready.android_phone" // Your Android phone
    case readySims = "ready.sims" // SIM cards
    case readyFeatures = "ready.features" // What you can use
    case deviceDetails = "device.details" // Name, model and system version
    case actionStart = "action.start" // Start

    // Link banner and recovery view (U8)
    case linkTitle = "link.title" // Link status
    case linkDetails = "link.details" // Details

    // Calls, keypad, contacts and messages (U9): Recents, the keypad sheet, Contacts and contact detail, the conversation
    // list, a conversation and the compose sheet
    case searchPrompt = "search.prompt" // Search
    case timeYesterday = "time.yesterday" // Yesterday
    case actionDetails = "action.details" // Details
    case keypadDelete = "keypad.delete" // Delete
    case keypadZeroHint = "keypad.zero_hint" // Touch and hold to type +
    case simChooser = "sim.chooser" // SIM
    case simChooserDefault = "sim.chooser.default" // Default SIM
    case noticeCopied = "notice.copied" // Copied
    case messageCopy = "message.copy" // Copy
    case messageForward = "message.forward" // Forward
    case messageCopyCode = "message.copy_code" // Copy code
    case messageCopyLink = "message.copy_link" // Copy link
    case messageCallNumber = "message.call_number" // Call %1$@
    case threadShowEarlier = "thread.show_earlier" // Show earlier messages
    case threadCannotReply = "thread.cannot_reply" // You can't reply to this sender.
    case composeTitle = "compose.title" // New message
    case composeTo = "compose.to" // To
    case composePlaceholder = "compose.placeholder" // Text message
    case composeSend = "compose.send" // Send
    case composeParts = "compose.parts" // %1$lld parts (plural: Shell.stringsdict)
    case composeCharactersLeft = "compose.characters_left" // %1$lld characters left (plural: Shell.stringsdict)
    case composeNote = "compose.note" // Sending texts is in testing. The text goes out on your Android phone's SIM.
    // U9 review: Recents' footnote keeps "in testing" (R4); what a screen reader says for a one-time code (R2)
    case recentsNote = "recents.note" // Calls go out on your Android phone's SIM and are in testing. For now you talk on the Android phone.
    case spokenCode = "spoken.code" // one-time code
    // Owner decision D38 item 3: Recents while the Android phone serves no call log (`RecentsMode.missedCalls`), the
    // missed calls this iPhone learned from call events in a list of their own
    case recentsMissedOnlyTitle = "recents.missed_only.title" // Full call history isn't available
    case recentsMissedOnlyDetail = "recents.missed_only.detail" // Your Android phone doesn't share its call history. Only the missed calls it reported to this iPhone are listed here.
    case recentsMissedOnlyEarlier = "recents.missed_only.earlier" // %1$lld earlier missed calls (plural: Shell.stringsdict)
    case recentsMissedOnlyEarlierDetail = "recents.missed_only.earlier.detail" // This iPhone no longer holds who called or when.

    // Settings (U10): the Settings page and its rows (SettingsPage), Your Android phone, SIM cards, Copied data
    // (DeleteCopies), General (NotificationAccess, ShellLanguage), Help with the connection check (ConnectionCheck),
    // About and the licences, the Developer section, and "Take the tour" (TourScript)
    case settingsCopiedData = "settings.copied_data" // Copied data
    case settingsGeneral = "settings.general" // General
    case settingsGeneralDetail = "settings.general.detail" // Language and notifications
    case settingsTour = "settings.tour" // Guided tour
    case settingsHelp = "settings.help" // Help
    case settingsHelpDetail = "settings.help.detail" // Tips, a connection check and the tour
    case settingsAbout = "settings.about" // About
    case settingsNotYet = "settings.not_yet" // Not available yet
    case androidPairOther = "android.pair_other" // Pair with another phone
    case androidPairOtherDetail = "android.pair_other.detail" // This iPhone forgets the current pairing first.
    case androidForget = "android.forget" // Forget this phone
    case simsLead = "sims.lead" // As your Android phone reports them. SIM cards and their defaults are set on that phone.
    case copiedLead = "copied.lead" // What this iPhone holds now, copied from your Android phone.
    case copiedNote = "copied.note" // Copies stay only in this app's memory. Closing the app removes them, and they are copied again from your Android phone at the next link. Message notifications stay on this iPhone after the app closes.
    case copiedDelete = "copied.delete" // Delete copies from this iPhone
    case copiedDeleteTitle = "copied.delete.title" // Delete the copies on this iPhone?
    case copiedDeleteMessage = "copied.delete.message" // This deletes the messages, call history and contacts copied to this iPhone, and this app's notifications. They are copied again at the next link, or with pull to refresh once your Android phone's status is back.
    case copiedDeleteConfirm = "copied.delete.confirm" // Delete
    case copiedRefusedCall = "copied.refused.call" // Not during a call. Try again once the call has ended.
    case copiedRefusedInFlight = "copied.refused.in_flight" // Not while a message or call is still waiting for its result. Try again in a few minutes.
    case copiedDeleted = "copied.deleted" // Copies deleted from this iPhone.
    // Copies outside this app's memory while a D22 switch is on (`CopiesOutsideApp`, reviews SEC-R2-1, HC2-1, HC2-3)
    case copiedNoteOutside = "copied.note.outside" // Apart from what is listed below, copies stay only in this app's memory. Closing the app removes them, and they are copied again from your Android phone at the next link. Message notifications stay on this iPhone after the app closes.
    case outsideCalls = "outside.calls" // You turned on calls in the Phone app: calls that ring on this iPhone are also kept in the Phone app's Recents, with the caller's name. They stay there until you delete them in the Phone app, even after you turn this off, delete copies or forget your Android phone.
    case outsideContacts = "outside.contacts" // You turned on contacts in the Contacts app: your Android phone's contacts are also a list in the Contacts app, which apps with access to your contacts can read. The list stays after this app closes. Turning that switch off, deleting copies or forgetting your Android phone removes it.
    case outsideCallsStay = "outside.calls.stay" // Calls kept in the Phone app's Recents stay there. Delete them in the Phone app.
    case outsideContactsRemoved = "outside.contacts.removed" // The list in the Contacts app is removed too, and its switch is turned off. It does not come back by itself: turn it on again on the development screens.
    case generalLanguage = "general.language" // Language
    case generalLanguageNote = "general.language.note" // Choose the language of this app in the Settings app.
    case generalNotifications = "general.notifications" // Notifications
    case generalNotificationsAllowed = "general.notifications.allowed" // Allowed
    case generalNotificationsQuiet = "general.notifications.quiet" // Delivered quietly
    case generalNotificationsOff = "general.notifications.off" // Off
    case generalNotificationsNotAsked = "general.notifications.not_asked" // Not asked yet
    case generalNotificationsNote = "general.notifications.note" // Message notifications come from this app. Change them in the Settings app.
    // Names from this iPhone's own Contacts (spec §18; `ContactNamesSetting`): off until the person turns it on
    case generalContactNames = "general.contact_names" // Names from Contacts
    case generalContactNamesToggle = "general.contact_names.toggle" // Use names from this iPhone's Contacts
    case generalContactNamesNote = "general.contact_names.note" // A number from your Android phone that has no name there gets the name it has in this iPhone's Contacts app. The names stay on this iPhone: nothing is copied or sent.
    case generalContactNamesDenied = "general.contact_names.denied" // This app can't read your contacts. Allow Contacts on this app's page in the Settings app.
    case generalContactNamesRestricted = "general.contact_names.restricted" // Contacts can't be read: access is restricted on this iPhone.
    case generalContactNamesLimited = "general.contact_names.limited" // Only the contacts you chose for this app give names. You can choose more in the Settings app.
    case helpCheckTitle = "help.check.title" // Connection check
    case helpCheckRoundTrip = "help.check.round_trip" // Last round trip
    case helpCheckNext = "help.check.next" // Next step
    case helpNextNone = "help.next.none" // Nothing to do. The phones are linked.
    case helpNextAllowAll = "help.next.allow_all" // Your Android phone shares nothing yet. Open 2Tell on that phone and allow the parts listed above.
    case helpNextAllowSome = "help.next.allow_some" // Some parts aren't shared yet. Each one above says what to change on your Android phone.
    case helpNextWaitStatus = "help.next.wait_status" // Wait a moment while your Android phone reports what it shares.
    case helpNextWaitLooking = "help.next.wait_looking" // Keep both phones close. This iPhone keeps looking for your Android phone.
    case helpNextChecklist = "help.next.checklist" // Go through the checklist above.
    case helpNextUpdate = "help.next.update" // Check that 2Tell on your Android phone is up to date.
    case helpNextSample = "help.next.sample" // This is the sample phone. It has no link: exit it to check your Android phone.
    case helpTipsTitle = "help.tips.title" // If something doesn't work
    case helpLastProblem = "help.last_problem" // The last request
    case helpTipNotShared = "help.tip.not_shared" // If a part says it isn't shared by your Android phone, allow it in 2Tell on that phone.
    case helpTipPairing = "help.tip.pairing" // If pairing stops, show a new code on your Android phone and scan it again.
    case helpTourAgain = "help.tour_again" // Take the tour again
    case actionTakeTour = "action.take_tour" // Take the tour
    case aboutVersion = "about.version" // Version
    case aboutBuild = "about.build" // Build
    case aboutLicences = "about.licences" // Open-source licences
    case licencesNote = "licences.note" // The project's own list of open-source parts and their licences, in English, as kept with its source code. It also lists tools used only to build or test the app, which are not in it.
    case licencesMissing = "licences.missing" // The licence list isn't in this build.
    case developerBuild = "developer.build" // Debug build

    /// The format arguments every translation of this key must carry, in order; empty for plain text.
    public var placeholders: [String] {
        switch self {
        case .simNumbered, .threadsUnreadCount, .pairSecondsLeft, .shareCountMessages, .shareCountCalls, .shareCountContacts,
             .composeParts, .composeCharactersLeft, .recentsMissedOnlyEarlier:
            return ["%1$lld"]
        case .setupChip, .deliveryPartial, .tourProgress: return ["%1$lld", "%2$lld"]
        case .demoMessageCode, .messageCallNumber: return ["%1$@"]
        default: return []
        }
    }

    /// True for a key whose text depends on a count: it lives in `Shell.stringsdict` (CLDR plural categories of each
    /// language) and is never in `Shell.strings`.
    public var isPlural: Bool {
        switch self {
        case .threadsUnreadCount, .pairSecondsLeft, .shareCountMessages, .shareCountCalls, .shareCountContacts,
             .composeParts, .composeCharactersLeft, .recentsMissedOnlyEarlier:
            return true
        default: return false
        }
    }

    /// The table the shell's keys live in (`Shell.strings`), never the development table.
    public static let table = "Shell"
}
