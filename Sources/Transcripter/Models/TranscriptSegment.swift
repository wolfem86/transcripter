import Foundation

/// A single transcribed utterance on one channel, with timestamps relative to
/// the start of the recording (t=0 is the moment both channels started capturing).
struct TranscriptSegment: Codable, Identifiable {
    var id = UUID()
    let speaker: Speaker
    let startSeconds: Double
    let endSeconds: Double
    let text: String

    enum CodingKeys: String, CodingKey {
        case speaker, startSeconds, endSeconds, text
    }
}

/// Everything about one recording, produced at the end of the pipeline and
/// serialized to both Markdown and JSON.
struct Transcript: Codable {
    let sessionId: String
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Double
    let segments: [TranscriptSegment]
    let whisperModel: String
    let limitations: [String]

    static let defaultLimitations = [
        "Speaker separation is channel-based (mic vs. system audio), not voice diarization.",
        "If more than one other participant spoke, all of them appear as \"Other\" -- their voices are not separated from each other.",
        "On a Mac without headphones, the other participant's voice plays out of the speakers and can bleed back into the mic, showing up as near-duplicate or blended lines across Me and Other for the same moment. An automatic echo-cancellation fix for this was tried and reverted after it suppressed real speech on the mic channel in testing -- for now, using headphones is the reliable way to avoid this.",
        "The \"Me\" channel is whatever your microphone physically hears, independent of any calling app's own mute state. Muting yourself in Zoom/Meet/FaceTime stops that app from transmitting your mic audio into the call, but does not silence the microphone hardware -- Transcripter taps it directly. Anything audible to your mic (including talking to a second device, like a phone on the same call) will appear on \"Me\" whether or not the call app considered you muted at the time."
    ]
}
