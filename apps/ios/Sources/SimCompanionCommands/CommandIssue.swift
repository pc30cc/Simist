// User-visible reasons of the command client (WS-C). Stable raw values (they may be stored and logged; they never
// carry a number, text or digit). English and Persian strings are here so that the Linux tests check every reason
// has both; the final UI (D17) may move them to the app's string catalogue.

import SimCompanionProtocol

public enum CommandLanguage: String, Sendable, CaseIterable {
    case en, fa
}

/// Why a command did not (or may not) have its effect, as the user is told.
public enum CommandIssue: String, Error, Sendable, CaseIterable, Equatable {
    // Local refusals: nothing was sent.
    case notConnected = "not_connected"
    case protocolTooOld = "protocol_too_old"
    case featureNotServed = "feature_not_served"
    case invalidNumber = "invalid_number"
    case serviceCodeRefused = "service_code_refused"
    case invalidDigit = "invalid_digit"
    case callNotFound = "call_not_found"
    case actionNotOffered = "action_not_offered"
    // Answers of the gateway.
    case emergencyNumberRefused = "emergency_number_refused"
    case roleNotHeld = "role_not_held"
    case permissionMissing = "permission_missing"
    case simUnavailable = "sim_unavailable"
    case consentRequired = "consent_required"
    case commandExpired = "command_expired"
    case operationConflict = "operation_conflict"
    case peerUnpaired = "peer_unpaired"
    case noService = "no_service"
    case carrierRejected = "carrier_rejected"
    case busy = "busy"
    case invalidTarget = "invalid_target"
    case unsupported = "unsupported"
    case gatewayStorageUnavailable = "gateway_storage_unavailable"
    case outcomeUnknown = "outcome_unknown"
    /// No (final) answer before this iPhone's own deadline: the effect may or may not have happened. Never resent.
    case noAnswer = "no_answer"
    case failed = "failed"

    /// The issue for a gateway error code; unknown codes fall back to `failed` (MESSAGES.md §3: generic, no retry).
    public static func from(_ code: SCv1_ErrorCode) -> CommandIssue {
        switch code {
        case .permissionRevoked: return .permissionMissing
        case .roleRequired: return .roleNotHeld
        case .simUnavailable: return .simUnavailable
        case .peerUnpaired: return .peerUnpaired
        case .unsupportedCapability: return .unsupported
        case .commandExpired: return .commandExpired
        case .outcomeUnknown: return .outcomeUnknown
        case .storeUnavailable: return .gatewayStorageUnavailable
        case .operationConflict: return .operationConflict
        case .targetNotFound: return .callNotFound
        case .busy: return .busy
        case .carrierRejected: return .carrierRejected
        case .noService: return .noService
        case .emergencyNumberRefused: return .emergencyNumberRefused
        case .invalidTarget: return .invalidTarget
        case .consentRequired: return .consentRequired
        default: return .failed
        }
    }

    public func text(_ language: CommandLanguage) -> String {
        let pair = Self.strings[self] ?? ("", "")
        return language == .en ? pair.0 : pair.1
    }

    static let strings: [CommandIssue: (String, String)] = [
        .notConnected: ("Not connected to your Android phone. Nothing was sent.",
                        "به گوشی اندروید شما وصل نیست. چیزی فرستاده نشد."),
        .protocolTooOld: ("The Android phone's app is too old for this. Nothing was sent.",
                          "برنامهٔ گوشی اندروید برای این کار قدیمی است. چیزی فرستاده نشد."),
        .featureNotServed: ("The Android phone does not offer this right now. Nothing was sent.",
                            "گوشی اندروید اکنون این امکان را ندارد. چیزی فرستاده نشد."),
        .invalidNumber: ("This number is not valid. Nothing was sent.",
                         "این شماره معتبر نیست. چیزی فرستاده نشد."),
        .serviceCodeRefused: ("Service codes (with * or #) cannot be dialled as a number. Nothing was sent.",
                              "کدهای سرویس (با * یا #) را نمی‌توان مثل شماره گرفت. چیزی فرستاده نشد."),
        .invalidDigit: ("This key cannot be sent during the call.",
                        "این کلید را نمی‌توان در تماس فرستاد."),
        .callNotFound: ("The call has ended or is no longer known.",
                        "تماس تمام شده است یا دیگر شناخته نمی‌شود."),
        .actionNotOffered: ("This action is not available for the call right now.",
                            "این کار اکنون برای این تماس در دسترس نیست."),
        .emergencyNumberRefused: ("Emergency numbers are never dialled through this app. Use the phone's own emergency call.",
                                  "شماره‌های اضطراری هرگز از این برنامه گرفته نمی‌شوند. از تماس اضطراری خود گوشی استفاده کنید."),
        .roleNotHeld: ("Refused: the app on the Android phone does not hold the role this needs (default phone or SMS app).",
                       "رد شد: برنامهٔ گوشی اندروید نقش لازم (برنامهٔ پیش‌فرض تلفن یا پیامک) را ندارد."),
        .permissionMissing: ("Refused: a permission is missing on the Android phone.",
                             "رد شد: یک مجوز در گوشی اندروید داده نشده است."),
        .simUnavailable: ("Refused: the chosen SIM is not available.",
                          "رد شد: سیم‌کارت انتخاب‌شده در دسترس نیست."),
        .consentRequired: ("Refused: this needs your separate consent on the Android phone first.",
                           "رد شد: این کار ابتدا به رضایت جداگانهٔ شما در گوشی اندروید نیاز دارد."),
        .commandExpired: ("Refused: the request was too old when it arrived. Nothing was done.",
                          "رد شد: درخواست هنگام رسیدن بیش از حد قدیمی بود. کاری انجام نشد."),
        .operationConflict: ("Refused: this request conflicts with an earlier one. Nothing was done.",
                             "رد شد: این درخواست با درخواست قبلی تداخل دارد. کاری انجام نشد."),
        .peerUnpaired: ("Refused: the request belongs to an earlier pairing. Nothing was done.",
                        "رد شد: این درخواست مربوط به جفت‌سازی قبلی است. کاری انجام نشد."),
        .noService: ("No mobile service on the Android phone.",
                     "گوشی اندروید آنتن ندارد."),
        .carrierRejected: ("The mobile network refused it.",
                           "شبکهٔ تلفن همراه آن را نپذیرفت."),
        .busy: ("The Android phone is busy with another request. Try again later.",
                "گوشی اندروید مشغول درخواست دیگری است. بعداً دوباره امتحان کنید."),
        .invalidTarget: ("The Android phone refused this number or code.",
                         "گوشی اندروید این شماره یا کد را نپذیرفت."),
        .unsupported: ("Not supported on the Android phone right now.",
                       "اکنون در گوشی اندروید پشتیبانی نمی‌شود."),
        .gatewayStorageUnavailable: ("The Android phone could not record the request safely. Nothing was done.",
                                     "گوشی اندروید نتوانست درخواست را با اطمینان ثبت کند. کاری انجام نشد."),
        .outcomeUnknown: ("Outcome unknown: it may or may not have happened. It was not repeated; sending again could duplicate it.",
                          "نتیجه نامعلوم است: ممکن است انجام شده باشد یا نه. تکرار نشد؛ فرستادن دوباره ممکن است آن را تکراری کند."),
        .noAnswer: ("No answer from the Android phone in time: the outcome is unknown. It was not repeated.",
                    "پاسخی به‌موقع از گوشی اندروید نرسید: نتیجه نامعلوم است. تکرار نشد."),
        .failed: ("It failed.",
                  "انجام نشد."),
    ]
}
