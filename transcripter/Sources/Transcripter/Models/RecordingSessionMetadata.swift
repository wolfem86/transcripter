import Foundation

/// On-disk metadata written alongside the two raw WAV files for a recording,
/// so the transcription stage (which may run later, or be re-run) knows what
/// it's looking at without guessing from filenames alone.
struct RecordingSessionMetadata: Codable {
    let sessionId: String
    let startedAt: Date
    var endedAt: Date?
    let micFilePath: String
    let systemAudioFilePath: String
    let sampleRate: Double
    let outputFolderPath: String
    /// The system default input device's name at the moment recording
    /// started (e.g. "MacBook Pro Microphone" vs. your headset's actual
    /// name). `AVAudioEngine` always taps whatever CoreAudio considers the
    /// default input with no explicit device picker, so this is here to
    /// make "which mic did it actually use" checkable from session.json
    /// after the fact, rather than needing to listen to mic.wav to find out.
    var micDeviceName: String?
}
