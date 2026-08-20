import Foundation
import AVFoundation

/// Runs whisper.cpp against each channel's WAV file independently and returns
/// speaker-tagged segments. Keeping the two channels as separate whisper runs
/// (rather than one run on a mixed-down file) is what makes "which channel"
/// attribution possible in the first place.
final class WhisperTranscriber {
    struct TranscriptionError: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Below this many frames (~0.5s at 16kHz) there's nothing meaningful to
    /// transcribe -- e.g. the system-audio channel on a call where nothing
    /// happened to play through the Mac's output. whisper.cpp itself doesn't
    /// handle a near-empty WAV gracefully (some builds fail to write any
    /// output at all), so we skip invoking it entirely rather than letting
    /// that take down the other channel's transcript too.
    private static let minimumFramesToTranscribe: AVAudioFramePosition = 8000

    /// whisper.cpp (like upstream OpenAI Whisper) doesn't emit empty text
    /// for stretches of near-silence or non-speech noise -- it emits a
    /// bracketed/parenthetical placeholder token instead, e.g. "[silence]",
    /// "[BLANK_AUDIO]", "[no audio]", "[music]", "(indistinct)". On a call
    /// where one channel is mostly quiet (very common for the "other"
    /// channel of a short or one-sided test), this can produce a whole run
    /// of segments that look like dialogue in the raw JSON but are actually
    /// just whisper labeling silence -- exactly what showed up here as a
    /// wall of "[silence]"/"[BLANK_AUDIO]" entries. These aren't
    /// transcription errors and aren't real speech, so they're filtered out
    /// rather than shown as if someone said them.
    private static func isNonSpeechPlaceholder(_ text: String) -> Bool {
        let isBracketed = (text.hasPrefix("[") && text.hasSuffix("]"))
            || (text.hasPrefix("(") && text.hasSuffix(")"))
        return isBracketed
    }

    /// whisper (upstream and .cpp both) is known to occasionally repeat a
    /// just-recognized phrase again verbatim after a stretch of silence --
    /// its autoregressive decoder re-predicting the last thing it "said"
    /// rather than correctly emitting nothing. Confirmed by testing: a
    /// channel with sparse speech and long silence gaps between utterances
    /// produced the exact same phrase twice, ~20s apart, with nothing else
    /// in between on that channel -- not something a person actually said
    /// twice, whisper echoing itself once real audio properly separated the
    /// channels (ruling out the acoustic-bleed explanation for this one).
    /// Collapsing consecutive same-channel segments with identical text
    /// (once normalized) removes this without touching genuinely distinct
    /// speech, at the minor cost of not distinguishing an intentional
    /// back-to-back repeat from a hallucinated one -- an acceptable
    /// trade-off given how rare genuine immediate repeats are in real calls.
    private static func normalizedForDuplicateCheck(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func applyTimeOffset(_ offsetSeconds: Double, to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        guard offsetSeconds != 0 else { return segments }
        return segments.map { segment in
            TranscriptSegment(
                speaker: segment.speaker,
                startSeconds: max(0, segment.startSeconds + offsetSeconds),
                endSeconds: max(0, segment.endSeconds + offsetSeconds),
                text: segment.text
            )
        }
    }

    func transcribeSession(
        sessionId: String,
        startedAt: Date,
        endedAt: Date,
        micURL: URL,
        systemURL: URL,
        /// How many seconds later (positive) or earlier (negative) the
        /// system-audio channel's own t=0 landed in real time compared to
        /// the mic channel's t=0 -- i.e. `systemFirstWriteAt - micFirstWriteAt`.
        /// Mic capture starts almost immediately; ScreenCaptureKit's async
        /// setup can take substantially longer, so without correcting for
        /// this, an event on whichever channel started later gets reported
        /// at the wrong position relative to the other channel -- confirmed
        /// by testing, where a system-audio event that happened several
        /// seconds before a mic event ended up displayed at nearly the same
        /// timestamp, scrambling the visible order. Added to every
        /// system-channel segment's start/end time before merging so both
        /// channels line up on a shared real-world timeline. Defaults to 0
        /// (no correction) if the caller doesn't have both timestamps.
        systemAudioTimeOffsetSeconds: Double = 0
    ) async throws -> Transcript {
        guard let modelPath = AppSettings.shared.whisperModelPath, !modelPath.isEmpty else {
            throw TranscriptionError(message: "No whisper model configured. Run Scripts/install_whisper.sh, then set the model path in Preferences.")
        }
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw TranscriptionError(message: "Whisper model not found at \(modelPath).")
        }

        async let micSegments = transcribeChannel(fileURL: micURL, speaker: .me, modelPath: modelPath)
        async let otherSegments = transcribeChannel(fileURL: systemURL, speaker: .other, modelPath: modelPath)
        let (mine, theirsRaw) = try await (micSegments, otherSegments)
        let theirs = Self.applyTimeOffset(systemAudioTimeOffsetSeconds, to: theirsRaw)

        if systemAudioTimeOffsetSeconds != 0 {
            Log.transcription.info("Shifted Other-channel timestamps by \(systemAudioTimeOffsetSeconds, privacy: .public)s to correct for capture-start skew between mic and system audio.")
        }

        let merged = TranscriptMerger.merge(mine, theirs)

        return Transcript(
            sessionId: sessionId,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: endedAt.timeIntervalSince(startedAt),
            segments: merged,
            whisperModel: (modelPath as NSString).lastPathComponent,
            limitations: Transcript.defaultLimitations
        )
    }

    private func transcribeChannel(fileURL: URL, speaker: Speaker, modelPath: String) async throws -> [TranscriptSegment] {
        if let frames = try? AVAudioFile(forReading: fileURL).length,
           frames < Self.minimumFramesToTranscribe {
            Log.transcription.info("Skipping \(speaker.label, privacy: .public) channel: only \(frames, privacy: .public) frames captured (nothing meaningful to transcribe).")
            return []
        }

        let outputPrefix = fileURL.deletingPathExtension().path // whisper.cpp appends ".json" itself
        let binary = AppSettings.shared.whisperBinaryPath

        try await run(binary: binary, args: [
            "-m", modelPath,
            "-f", fileURL.path,
            "-oj",
            "-of", outputPrefix,
            "-l", "en"
        ])

        let jsonURL = URL(fileURLWithPath: outputPrefix + ".json")
        let data: Data
        do {
            data = try Data(contentsOf: jsonURL)
        } catch {
            throw TranscriptionError(message: "whisper.cpp ran against the \(speaker.label) channel (\(fileURL.lastPathComponent)) but didn't produce \(jsonURL.lastPathComponent). This usually means that WAV had no usable audio in it. Original error: \(error.localizedDescription)")
        }
        let decoded = try JSONDecoder().decode(WhisperOutput.self, from: data)

        var droppedPlaceholders = 0
        let segments: [TranscriptSegment] = decoded.transcription.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            guard !Self.isNonSpeechPlaceholder(text) else {
                droppedPlaceholders += 1
                return nil
            }
            return TranscriptSegment(
                speaker: speaker,
                startSeconds: segment.offsets.from / 1000.0,
                endSeconds: segment.offsets.to / 1000.0,
                text: text
            )
        }
        if droppedPlaceholders > 0 {
            Log.transcription.info("Dropped \(droppedPlaceholders, privacy: .public) non-speech placeholder segment(s) (e.g. \"[silence]\", \"[BLANK_AUDIO]\") from \(speaker.label, privacy: .public) channel -- whisper's way of labeling audio it heard but couldn't transcribe as speech, usually near-silence or noise, not an error.")
        }

        var deduped: [TranscriptSegment] = []
        var droppedDuplicates = 0
        for segment in segments {
            if let previous = deduped.last,
               Self.normalizedForDuplicateCheck(previous.text) == Self.normalizedForDuplicateCheck(segment.text) {
                droppedDuplicates += 1
                continue
            }
            deduped.append(segment)
        }
        if droppedDuplicates > 0 {
            Log.transcription.info("Dropped \(droppedDuplicates, privacy: .public) likely-hallucinated repeat segment(s) from \(speaker.label, privacy: .public) channel -- whisper re-emitting the same phrase again verbatim across a silence gap, a known artifact, not repeated speech.")
        }
        return deduped
    }

    private func run(binary: String, args: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = Pipe()

            if binary.contains("/") {
                process.executableURL = URL(fileURLWithPath: binary)
                process.arguments = args
            } else {
                // Resolve via the user's shell PATH (e.g. a Homebrew-installed whisper-cli).
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [binary] + args
            }

            process.terminationHandler = { proc in
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: ())
                } else {
                    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let errString = String(data: errData, encoding: .utf8) ?? "unknown error"
                    continuation.resume(throwing: TranscriptionError(
                        message: "whisper exited with status \(proc.terminationStatus): \(errString)"
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

/// Matches whisper.cpp's `-oj` (output JSON) format:
/// { "transcription": [ { "offsets": {"from": ms, "to": ms}, "text": "..." }, ... ] }
private struct WhisperOutput: Decodable {
    let transcription: [WhisperSegment]
}

private struct WhisperSegment: Decodable {
    let offsets: Offsets
    let text: String

    struct Offsets: Decodable {
        let from: Double
        let to: Double
    }
}
