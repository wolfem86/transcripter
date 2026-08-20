import Foundation

/// Combines the two independently-transcribed channels into one chronological,
/// speaker-labeled sequence. Because both channels share the same t=0 (both
/// capture managers were started back-to-back at the beginning of the session),
/// a simple sort by start time is enough to interleave them correctly.
enum TranscriptMerger {
    static func merge(_ a: [TranscriptSegment], _ b: [TranscriptSegment]) -> [TranscriptSegment] {
        (a + b).sorted { $0.startSeconds < $1.startSeconds }
    }
}
