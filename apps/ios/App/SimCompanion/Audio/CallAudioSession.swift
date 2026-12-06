import AVFoundation

/// The shared AVAudioSession for a CallKit call (WS-A). CallKit owns activation: the app sets the category before it
/// fulfils CXStartCallAction / CXAnswerCallAction, CallKit activates the session and calls
/// `provider(_:didActivate:)`, where the coordinator starts `CallAudioEngine`; `provider(_:didDeactivate:)` stops it.
/// This type never activates or deactivates the session and plays nothing outside a call. The app's `audio` background
/// mode (Info.plist) is used only while CallKit's session is active for a call (ADR-0008 decision 7, amendment
/// 2026-12-04): no silent audio, no keepalive (spec §15/§20). The one activation outside CallKit's own is
/// `MediaCallAudio`'s after a media-services reset, at most once per reset and only while CallKit's call and
/// activation stand (audio r2 U3).
enum CallAudioSession {
    /// playAndRecord + voiceChat (the system's voice processing and call routing), Bluetooth HFP allowed. The 10 ms
    /// I/O buffer is a preference: when the system refuses it the call goes on (the pipeline re-chunks) and the
    /// returned note says so for the log (an error code, a number only).
    @discardableResult
    static func configureForCall(_ session: AVAudioSession = .sharedInstance()) throws -> String? {
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        // 10 ms I/O keeps the capture chunks below one 20 ms media frame; the system may choose otherwise.
        do {
            try session.setPreferredIOBufferDuration(0.01)
        } catch {
            return "io buffer preference refused code=\((error as NSError).code)"
        }
        return nil
    }

    /// Port types only (never port names, which can carry a person's name): for the counts-only logs.
    static func routeSummary(_ session: AVAudioSession) -> String {
        let r = session.currentRoute
        let ins = r.inputs.map(\.portType.rawValue).joined(separator: ",")
        let outs = r.outputs.map(\.portType.rawValue).joined(separator: ",")
        return "in=[\(ins)] out=[\(outs)] rate=\(Int(session.sampleRate))"
    }
}
