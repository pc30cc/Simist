// What each feature of the iPhone shell shows (D17-UI-PLAN.md sections 4 and 6; COPY-RULES.md section 3). A feature
// shows real data only when the Android phone's catalogue serves it (`DeviceStatus.features`, built by the gateway's
// `CommandRouter.features()` from its permissions and roles). Otherwise it shows one honest reason, or it is left out.
//
// - No status yet is not "not shared": before the first `device_status` of the stored pairing arrives, and after the
//   copies were deleted, `CommandClient.deviceStatus` is nil. That is its own state, "Checking with your Android
//   phone". `PhoneCenter.serves(_:)` reads nil like an empty status, so the shell passes the optional set itself.
// - Call audio on this iPhone is never available while G2-MEDIA is open, in the sample phone too.
// - Features the iPhone has not built (choosing what to copy, private message previews) are "Not yet"; features that
//   are left out (hotspot, files, Watch, Live Activity, ringing the Android phone, editing contacts, deleting messages)
//   have no screen, no menu item and no text at all.
// - The sample phone shows made-up data for built features only; it never makes an unbuilt feature available.

import SimCompanionProtocol

/// Where a feature is looked at.
public enum FeatureContext: Equatable, Sendable {
    /// The live Android phone. `linked` is `LinkBadge.linked`; `served` is `CommandClient.deviceStatus?.features`
    /// (nil: no status received yet).
    case live(linked: Bool, served: Set<SCv1_CatalogueFeature>?)
    /// The sample phone (made-up data, no command path).
    case sample
}

public enum FeatureAvailability: String, Sendable, CaseIterable {
    /// Served and linked: real data. G2-CONTROL is not decided and these screens have not run on a phone, so the pill says "In testing".
    case inTesting
    /// The sample phone shows made-up data for it.
    case sample
    /// Not linked to the Android phone now.
    case notLinked
    /// Linked, no status from the Android phone yet.
    case checking
    /// The Android phone's status does not list it (a permission or role is missing there).
    case notShared
    /// Not built or not offered yet (call audio on this iPhone, USSD codes not offered, the planned settings).
    case notYet
    /// Not in the UI at all.
    case leftOut

    /// The pill's word; nil for `leftOut`.
    public var pill: ShellKey? {
        switch self {
        case .inTesting: return .pillInTesting
        case .sample: return .pillSample
        case .notLinked: return .statusNotLinked
        case .checking: return .pillChecking
        case .notShared: return .pillNotShared
        case .notYet: return .pillNotYet
        case .leftOut: return nil
        }
    }

    public var tone: StatusTone {
        switch self {
        case .inTesting, .sample, .checking: return .info
        case .notLinked, .notYet: return .warning
        case .notShared, .leftOut: return .neutral
        }
    }

    /// Whether the feature's screen shows data (real or sample) and its actions.
    public var showsData: Bool { self == .inTesting || self == .sample }
}

public enum ShellFeature: String, Sendable, CaseIterable {
    // Listed in the UI.
    case readMessages
    case sendTexts
    case callHistory
    case contacts
    case placeCalls
    case answerAndEndCalls
    case ussdCodes
    case callAudioOnIPhone
    case chooseWhatToCopy
    case privateMessagePreviews
    // Left out: no screen, no menu item, not shown as "coming" (D17-UI-PLAN.md section 10).
    case hotspot
    case photosAndFiles
    case appleWatch
    case liveActivity
    case ringAndroidPhone
    case editContacts
    case deleteMessages

    /// The catalogue feature that unlocks it, one each; nil when no catalogue feature can (not built, left out).
    /// `SMS_MODIFY` (deleting messages) is never served by the gateway and the feature is left out.
    public var catalogueFeature: SCv1_CatalogueFeature? {
        switch self {
        case .readMessages: return .smsSync
        case .sendTexts: return .smsSend
        case .callHistory: return .callLogSync
        case .contacts: return .contactsSync
        case .placeCalls: return .callDial
        case .answerAndEndCalls: return .callControl
        case .ussdCodes: return .ussd
        case .callAudioOnIPhone, .chooseWhatToCopy, .privateMessagePreviews: return nil
        case .hotspot, .photosAndFiles, .appleWatch, .liveActivity, .ringAndroidPhone, .editContacts, .deleteMessages:
            return nil
        }
    }

    public var isListedInUI: Bool {
        switch self {
        case .readMessages, .sendTexts, .callHistory, .contacts, .placeCalls, .answerAndEndCalls, .ussdCodes,
             .callAudioOnIPhone, .chooseWhatToCopy, .privateMessagePreviews:
            return true
        case .hotspot, .photosAndFiles, .appleWatch, .liveActivity, .ringAndroidPhone, .editContacts, .deleteMessages:
            return false
        }
    }

    public func availability(_ context: FeatureContext) -> FeatureAvailability {
        guard isListedInUI else { return .leftOut }
        // G2-MEDIA is open: call audio stays on the Android phone, in the sample phone too.
        if self == .callAudioOnIPhone { return .notYet }
        guard let needed = catalogueFeature else { return .notYet }
        switch context {
        case .sample:
            // The gateway offers no USSD (no consent screen), so the sample phone does not show it either.
            return self == .ussdCodes ? .notYet : .sample
        case .live(let linked, let served):
            guard linked else { return .notLinked }
            guard let served else { return .checking }
            guard served.contains(needed) else { return self == .ussdCodes ? .notYet : .notShared }
            return .inTesting
        }
    }

    /// The feature's name in lists (Ready, Settings, setup); nil for left-out features, which have no text.
    public var title: ShellKey? {
        switch self {
        case .readMessages: return .featureReadMessages
        case .sendTexts: return .featureSendTexts
        case .callHistory: return .featureCallHistory
        case .contacts: return .featureContacts
        case .placeCalls: return .featurePlaceCalls
        case .answerAndEndCalls: return .featureAnswerAndEndCalls
        case .ussdCodes: return .featureUssdCodes
        case .callAudioOnIPhone: return .featureCallAudio
        case .chooseWhatToCopy: return .featureChooseWhatToCopy
        case .privateMessagePreviews: return .featurePrivatePreviews
        case .hotspot, .photosAndFiles, .appleWatch, .liveActivity, .ringAndroidPhone, .editContacts, .deleteMessages:
            return nil
        }
    }

    /// The one reason shown next to the pill, if any.
    public func reason(_ availability: FeatureAvailability) -> ShellKey? {
        switch availability {
        case .inTesting, .sample, .checking, .leftOut: return nil
        case .notLinked: return .reasonNotLinked
        case .notShared:
            return self == .answerAndEndCalls ? .reasonNotSharedDefaultPhoneApp : .reasonNotSharedAllow
        case .notYet:
            switch self {
            case .callAudioOnIPhone: return .reasonCallAudio
            case .ussdCodes: return .reasonUssdNotOffered
            case .chooseWhatToCopy: return .reasonChooseWhatToCopy
            case .privateMessagePreviews: return .reasonPrivatePreviews
            default: return nil
            }
        }
    }

    /// The rows of setup step 2, "What your Android phone shares", in order (copying, no switches).
    public static let shareStep: [ShellFeature] = [.readMessages, .callHistory, .contacts]
    /// The Ready card's feature list, in order.
    public static let readyList: [ShellFeature] = [
        .readMessages, .sendTexts, .callHistory, .contacts, .placeCalls, .answerAndEndCalls, .ussdCodes, .callAudioOnIPhone,
    ]
    /// The features each list of the shell is about, in order (Recents with its Call action, Contacts, the
    /// conversations with their compose and send). While a list shows their data they are "In testing", and the pill
    /// stays above the list (`ListContext.inTesting`; COPY-RULES.md sections 3 and 5; U9 review R4).
    public static let recentsList: [ShellFeature] = [.callHistory, .placeCalls]
    public static let contactsList: [ShellFeature] = [.contacts]
    public static let messagesList: [ShellFeature] = [.readMessages, .sendTexts]
    /// The three "Not yet" rows Settings shows (D17-UI-PLAN.md section 8).
    public static let settingsNotYet: [ShellFeature] = [.callAudioOnIPhone, .chooseWhatToCopy, .privateMessagePreviews]
}
