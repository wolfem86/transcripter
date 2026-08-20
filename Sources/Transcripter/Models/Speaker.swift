import Foundation

/// Which audio channel a transcript segment came from.
///
/// Speaker attribution in Transcripter is channel-based, not acoustic
/// diarization: the mic channel is always "me", the system-audio channel is
/// always "other". By itself, that means if more than one other person is
/// on the call, their voices are NOT separated from each other -- they all
/// show up as "Other" because they all arrive on the single system-audio
/// channel.
///
/// `DiarizationRunner` optionally subdivides the "Other" channel further,
/// by clustering distinct voices *within* that one channel (see
/// `TranscriptSegment.otherSpeakerIndex`/`displayLabel`) -- but that's a
/// layer on top of this enum, not a change to it. This enum only ever
/// answers "which channel", never "which specific person". See
/// docs/ARCHITECTURE.md.
enum Speaker: String, Codable, CaseIterable {
    case me
    case other

    var label: String {
        switch self {
        case .me: return "Me"
        case .other: return "Other"
        }
    }
}
