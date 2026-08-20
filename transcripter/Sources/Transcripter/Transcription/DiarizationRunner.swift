import Foundation
import AVFoundation

/// Speaker separation for the "Other" channel only -- clusters distinct
/// voices within that one already-mixed-down system-audio stream, so that
/// when more than one other person is on a call, they show up as "Other 1"
/// / "Other 2" / etc. instead of one undifferentiated "Other". This is the
/// fix for the limitation the architecture doc has flagged since day one:
/// system audio is a single mixed stream by the time ScreenCaptureKit hands
/// it to us, so there's no per-participant channel left to separate by
/// construction -- this recovers *some* of that separation after the fact,
/// acoustically.
///
/// Deliberately NOT platform integration (no bot joins the call, no
/// Zoom/Meet/Teams API, no per-app wiring -- explicitly ruled out) and NOT a
/// cloud API. This shells out to a local sherpa-onnx CLI binary
/// (`sherpa-onnx-offline-speaker-diarization`), the same pattern
/// `WhisperTranscriber` already uses for whisper.cpp: a one-time local
/// build + model download via `Scripts/install_diarizer.sh`, then
/// everything at transcription time is local CPU compute -- no network
/// calls, no per-call or per-minute cost, nothing that resembles API/LLM
/// token usage. It either runs for free on this Mac or it doesn't run.
///
/// Accuracy caveat, stated plainly rather than oversold: this clusters
/// voices in a single mixed-down audio stream -- everyone else's voice
/// already combined into one waveform by the Mac's own audio output --
/// not separate per-person tracks the way a meeting-bot-based tool gets
/// directly from the call platform. Overlapping speech and similar-sounding
/// voices will be less reliable here than in a platform-integrated tool.
/// Treat it as a real improvement over zero separation, not a guarantee of
/// correct identity every time -- see `Transcript.limitations`, which says
/// this plainly in every transcript it actually ran on.
enum DiarizationRunner {
    struct DiarizedSegment {
        let startSeconds: Double
        let endSeconds: Double
        /// 0-based cluster index as sherpa-onnx assigned it for this one
        /// recording -- not a stable identity across calls, just "a voice
        /// distinct from the other voices in this same Other channel".
        let speakerIndex: Int
    }

    /// Below this many frames (~0.5s at 16kHz) there's nothing meaningful to
    /// diarize -- matches WhisperTranscriber's own skip threshold for the
    /// same reason (e.g. a call where nothing played through the Mac's
    /// output at all).
    private static let minimumFramesToDiarize: AVAudioFramePosition = 8000

    /// Matches sherpa-onnx's `OfflineSpeakerDiarizationSegment::ToString()`
    /// output format, e.g. "0.123 -- 4.567 speaker_00". Deliberately
    /// tolerant of minor formatting drift between sherpa-onnx versions
    /// (leading/trailing whitespace, extra trailing fields) -- it captures
    /// just the three values it needs out of each line and ignores
    /// anything else, rather than requiring an exact full-line match that a
    /// version bump could silently break.
    private static let lineRegex = try! NSRegularExpression(
        pattern: #"([\d.]+)\s*--\s*([\d.]+)\s*speaker_(\d+)"#
    )

    /// Runs diarization against `fileURL` (expected to be the system-audio /
    /// "Other" channel WAV). Returns an empty array -- never throws -- if
    /// diarization isn't configured (binary/model paths unset or missing on
    /// disk) or if the process itself fails. This is an enhancement layered
    /// on top of the existing "Other" transcript, not something that should
    /// be able to block or take down the rest of the transcript if it's
    /// missing or broken -- callers fall back to plain "Other" labeling
    /// whenever this returns empty.
    static func diarize(fileURL: URL) async -> [DiarizedSegment] {
        let binary = AppSettings.shared.diarizerBinaryPath
        guard let segmentationModel = AppSettings.shared.diarizerSegmentationModelPath, !segmentationModel.isEmpty,
              let embeddingModel = AppSettings.shared.diarizerEmbeddingModelPath, !embeddingModel.isEmpty else {
            // Not configured -- this is the default, fully-supported state
            // (nothing to install for this to keep working exactly as it
            // did before this feature existed), so this is routine info,
            // not a warning.
            Log.transcription.info("Speaker separation for Other is not configured (no diarizer model paths set) -- Other will stay undifferentiated. See docs/SETUP.md if you want to enable it.")
            return []
        }
        guard FileManager.default.fileExists(atPath: segmentationModel),
              FileManager.default.fileExists(atPath: embeddingModel) else {
            Log.transcription.error("Diarization model path(s) configured in Preferences don't exist on disk -- skipping, Other will stay undifferentiated this time. Check Preferences.")
            return []
        }

        if let frames = try? AVAudioFile(forReading: fileURL).length,
           frames < minimumFramesToDiarize {
            return []
        }

        let threshold = AppSettings.shared.diarizationClusterThreshold

        let output: String
        do {
            output = try await ProcessRunner.runCapturingStdout(binary: binary, args: [
                "--segmentation.pyannote-model=\(segmentationModel)",
                "--embedding.model=\(embeddingModel)",
                "--clustering.cluster-threshold=\(threshold)",
                fileURL.path
            ])
        } catch {
            Log.transcription.error("Speaker separation for Other failed, falling back to plain \"Other\" for this transcript: \(error.localizedDescription, privacy: .public)")
            return []
        }

        let parsed = parse(output)
        if parsed.isEmpty {
            Log.transcription.info("Speaker separation for Other ran but produced no parseable segments -- falling back to plain \"Other\". If this keeps happening, run the diarizer binary by hand on a saved system.wav and send the raw output for troubleshooting.")
        }
        return parsed
    }

    private static func parse(_ output: String) -> [DiarizedSegment] {
        var results: [DiarizedSegment] = []
        for line in output.split(separator: "\n") {
            let s = String(line)
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            guard let match = lineRegex.firstMatch(in: s, range: range),
                  let startRange = Range(match.range(at: 1), in: s),
                  let endRange = Range(match.range(at: 2), in: s),
                  let indexRange = Range(match.range(at: 3), in: s),
                  let start = Double(s[startRange]),
                  let end = Double(s[endRange]),
                  let index = Int(s[indexRange]) else { continue }
            results.append(DiarizedSegment(startSeconds: start, endSeconds: end, speakerIndex: index))
        }
        return results
    }

    /// Applies the same wall-clock offset correction used for the
    /// "Other"/whisper segments (see WhisperTranscriber's
    /// systemAudioTimeOffsetSeconds) so diarized segments line up on the
    /// same corrected timeline before being matched against them. Both
    /// whisper and sherpa-onnx run against the same raw system.wav, so both
    /// start out on that file's own uncorrected internal clock -- this must
    /// be shifted the same way `applyTimeOffset` shifts whisper's "Other"
    /// segments, or the two would be compared on mismatched timelines.
    static func applyTimeOffset(_ offsetSeconds: Double, to segments: [DiarizedSegment]) -> [DiarizedSegment] {
        guard offsetSeconds != 0 else { return segments }
        return segments.map {
            DiarizedSegment(
                startSeconds: max(0, $0.startSeconds + offsetSeconds),
                endSeconds: max(0, $0.endSeconds + offsetSeconds),
                speakerIndex: $0.speakerIndex
            )
        }
    }

    /// Assigns each whisper-produced "Other" segment a 1-based speaker
    /// index by finding which diarized segment it overlaps most with, in
    /// time. Segments that don't overlap any diarized segment (can happen
    /// right at edges, or if diarization returned nothing at all) are left
    /// with `otherSpeakerIndex == nil` and simply display as plain "Other"
    /// -- this only ever adds information onto segments whisper already
    /// produced, never removes, reorders, or drops any of them.
    ///
    /// Display numbers are assigned by total speaking duration (most speech
    /// first), not sherpa-onnx's own raw cluster IDs. Confirmed by testing
    /// against a real call: raw cluster IDs are arbitrary internal numbers
    /// with no inherent order -- on one real ~51-minute call, the single
    /// dominant voice (92% of all speech) landed on raw cluster index 3,
    /// while several tiny, likely-spurious clusters had lower raw indices
    /// (0, 1, 2). Labeling directly off those raw IDs meant the transcript
    /// opened with "Other 1 -> Other 3 -> Other 4 -> Other 5" during the
    /// first couple minutes before settling on "Other 4" as the dominant
    /// voice for the rest of the call -- technically not wrong, but
    /// confusing to read, since a reader expects "1" to mean "whoever
    /// talked the most", not "whichever cluster the algorithm happened to
    /// number first". Ranking by total duration instead means "Other 1" is
    /// always the person who spoke most overall -- on that same real call,
    /// this reduced the dominant voice's label to a consistent "Other 1"
    /// for nearly the entire transcript.
    static func applyLabels(to segments: [TranscriptSegment], diarized: [DiarizedSegment]) -> [TranscriptSegment] {
        guard !diarized.isEmpty else { return segments }

        var durationByRawIndex: [Int: Double] = [:]
        for d in diarized {
            durationByRawIndex[d.speakerIndex, default: 0] += max(0, d.endSeconds - d.startSeconds)
        }
        let rankedRawIndices = durationByRawIndex.keys.sorted { durationByRawIndex[$0]! > durationByRawIndex[$1]! }
        var rankByRawIndex: [Int: Int] = [:]
        for (offset, rawIndex) in rankedRawIndices.enumerated() {
            rankByRawIndex[rawIndex] = offset + 1 // 1-based for display ("Other 1", not "Other 0")
        }

        return segments.map { segment in
            guard segment.speaker == .other else { return segment }
            var bestRawIndex: Int?
            var bestOverlap: Double = 0
            for d in diarized {
                let overlapStart = max(segment.startSeconds, d.startSeconds)
                let overlapEnd = min(segment.endSeconds, d.endSeconds)
                let overlap = overlapEnd - overlapStart
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestRawIndex = d.speakerIndex
                }
            }
            guard let bestRawIndex, let rank = rankByRawIndex[bestRawIndex] else { return segment }
            var labeled = segment
            labeled.otherSpeakerIndex = rank
            return labeled
        }
    }
}
