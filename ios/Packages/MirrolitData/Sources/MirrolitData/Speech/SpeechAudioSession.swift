import AVFoundation
import Foundation

/// The audio session around an utterance (plan "Differs" 3).
@MainActor
public protocol SpeechAudioSession: AnyObject {
    func activate() throws
    func deactivate() throws
}

/// iOS: AVAudioSession `.playback`, mode `.spokenAudio`, options `.duckOthers`, activated;
/// `deactivate` = `setActive(false, options: .notifyOthersOnDeactivation)`.
/// macOS (Data's `swift test`): both do nothing (there is no AVAudioSession).
@MainActor
public final class SystemSpeechAudioSession: SpeechAudioSession {
    public init() {}

    public func activate() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)
        #endif
    }

    public func deactivate() throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
