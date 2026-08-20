import Foundation

/// A single transcribed utterance on one channel, with timestamps relative to
/// the start of the recording (t=0 is the moment both channels started capturing).
struct TranscriptSegment: Codable, Identifiable {
    var id = UUID()
    let speaker: Speaker
    let startSeconds: Double
    let endSeconds: Double
    let text: String

    /// 1-based index distinguishing this "Other" segment from other
    /// participants on the same call, when local speaker separation
    /// (`DiarizationRunner`) successfully attributed it to a specific voice
    /// cluster. Always `nil` for "Me" segments. Also `nil` for "Other"
    /// segments when diarization wasn't configured, failed, or couldn't
    /// confidently attribute this particular segment -- those still display
    /// as plain "Other" via `displayLabel` below, exactly like before this
    /// field existed. Omitted from older transcripts entirely; decodes to
    /// `nil` there too, so nothing about reading past transcripts changes.
    ///
    /// This is acoustic voice clustering within the single mixed-down
    /// system-audio stream, not verified identity or a stable ID across
    /// calls -- "Other 1" in one recording has no relationship to "Other 1"
    /// in another. See docs/ARCHITECTURE.md for the accuracy caveats.
    var otherSpeakerIndex: Int?

    enum CodingKeys: String, CodingKey {
        case speaker, startSeconds, endSeconds, text, otherSpeakerIndex
    }

    /// What actually gets shown/written: "Me", "Other" (no diarization data
    /// for this segment), or "Other 1"/"Other 2"/etc. (diarization
    /// confidently attributed this segment to a specific voice cluster).
    var displayLabel: String {
        if speaker == .other, let index = otherSpeakerIndex {
            return "\(speaker.label) \(index)"
        }
        return speaker.label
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

    /// Shared tail of limitations that apply regardless of whether
    /// diarization ran this session.
    private static let commonLimitations = [
        "On a Mac without headphones, the other participant's voice plays out of the speakers and can bleed back into the mic, showing up as near-duplicate or blended lines across Me and Other for the same moment. An automatic echo-cancellation fix for this was tried and reverted after it suppressed real speech on the mic channel in testing -- for now, using headphones is the reliable way to avoid this.",
        "The \"Me\" channel is whatever your microphone physically hears, independent of any calling app's own mute state. Muting yourself in Zoom/Meet/FaceTime stops that app from transmitting your mic audio into the call, but does not silence the microphone hardware -- Transcripter taps it directly. Anything audible to your mic (including talking to a second device, like a phone on the same call) will appear on \"Me\" whether or not the call app considered you muted at the time."
    ]

    /// Built per-session rather than a fixed constant, because whether
    /// speaker separation for "Other" actually ran (and actually labeled
    /// anything) changes what's true and worth flagging about that
    /// particular transcript. `diarizationApplied` should be `true` only
    /// when at least one "Other" segment in this transcript actually got an
    /// `otherSpeakerIndex` -- not just "diarization was configured", since a
    /// configured-but-failed run should get the same honest limitations as
    /// a not-configured one.
    static func limitations(diarizationApplied: Bool) -> [String] {
        let separationLine: String
        if diarizationApplied {
            separationLine = "Other-channel speakers were separated using local, fully offline acoustic voice clustering (DiarizationRunner) -- not the calling app's own participant identity, and not verified who's who. This clusters voices within a single already-mixed-down audio stream, so it's less reliable than a tool with per-participant platform access, especially with overlapping speech or similar-sounding voices. \"Other 1\"/\"Other 2\"/etc. are consistent within this one recording only -- they don't correspond to the same person across different calls."
        } else {
            separationLine = "Speaker separation is channel-based (mic vs. system audio), not voice diarization. If more than one other participant spoke, all of them appear as \"Other\" -- their voices are not separated from each other. Optional local speaker separation for \"Other\" is available (Scripts/install_diarizer.sh + Preferences) and wasn't used for this transcript, either because it isn't set up or because it didn't confidently label anything this time."
        }
        return [separationLine] + commonLimitations
    }
}
