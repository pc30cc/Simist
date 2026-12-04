import AVFoundation

/// The shared AVAudioSession for a CallKit call (WS-A). CallKit owns activation: the app sets the category before it
/// fulfils CXStartCallAction / CXAnswerCallAction, CallKit activates the session and calls
/// `provider(_:didActivate:)`, where the coordinator starts `CallAudioEngine`; `provider(_:didDeactivate:)` stops it.
/// This type never activates or deactivates the session itself, plays nothing outside a call and declares no
/// background mode: no silent audio, no keepalive (spec §15/§20).
enum CallAudioSession {
    /// playAndRecord + voiceChat (the system's voice processing and call routing), Bluetooth HFP allowed.
    static func configureForCall(_ session: AVAudioSession = .sharedInstance()) throws {
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        // 10 ms I/O keeps the capture chunks below one 20 ms media frame; the system may choose otherwise.
        try session.setPreferredIOBufferDuration(0.01)
    }

    /// Port types only (never port names, which can carry a person's name): for the counts-only logs.
    static func routeSummary(_ session: AVAudioSession) -> String {
        let r = session.currentRoute
        let ins = r.inputs.map(\.portType.rawValue).joined(separator: ",")
        let outs = r.outputs.map(\.portType.rawValue).joined(separator: ",")
        return "in=[\(ins)] out=[\(outs)] rate=\(Int(session.sampleRate))"
    }
}
