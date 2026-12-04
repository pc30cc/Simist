// What a typed string is, before anything is sent (WS-I). Mirrors the catalogue charsets (MESSAGES.md §3):
// a destination is `^\+?[0-9]{1,20}$`; a USSD code `^[*#][0-9*#]+#$` of at most 32 characters. A string with
// `*` or `#` is never dialled or texted: it goes to the USSD sheet only (spec §16).

import Foundation
import SimCompanionProtocol

public enum NumberShape: Equatable, Sendable {
    case empty
    /// A destination for `call_dial` and `sms_send`, already reduced to the catalogue charset.
    case dialable(String)
    /// A service code for `ussd_request`.
    case serviceCode(String)
    /// A service-code-like string that is not a valid USSD code (e.g. `*#06` without the closing `#`).
    case invalidServiceCode
    case invalid

    public static func of(_ typed: String) -> NumberShape {
        let n = PhoneFormat.dialString(typed)
        if n.isEmpty { return .empty }
        if n.contains("*") || n.contains("#") {
            if n.count <= CatalogueLimits.maxUssdCodeChars,
               n.range(of: #"^[*#][0-9*#]+#$"#, options: .regularExpression) != nil { return .serviceCode(n) }
            return .invalidServiceCode
        }
        if n.range(of: #"^\+?[0-9]{1,20}$"#, options: .regularExpression) != nil { return .dialable(n) }
        return .invalid
    }

    /// A message from this address can be answered (a number or a numeric short code, not an alphanumeric sender id).
    public static func canReply(to address: String) -> Bool {
        if case .dialable = of(address) { return true }
        return false
    }
}

/// Which SIM a command uses when the user did not choose: the gateway's default for that use, else its first SIM.
public enum SimChoice {
    public enum Use: Sendable { case calls, sms }

    public static func preferred(_ sims: [SCv1_SimStatus], for use: Use) -> SCv1_SimStatus? {
        let d = sims.first { use == .calls ? $0.defaultForCalls : $0.defaultForSms }
        return d ?? sims.first
    }
}
