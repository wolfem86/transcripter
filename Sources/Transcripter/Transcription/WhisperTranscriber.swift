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
        return isBracketed || isPunctuationOnly(text)
    }

    /// Defensive backstop, not currently expected to trigger in normal use:
    /// confirmed by testing that whisper.cpp run with `-sns` (suppress
    /// non-speech tokens) can collapse real, audible speech down to a lone
    /// "." per segment instead of either transcribing it or falling back to
    /// a bracketed placeholder -- an entire ~51-minute real call's mic
    /// channel came back as almost nothing but "." even though the speaker
    /// was clearly talking the whole time (confirmed by listening to the
    /// raw WAV directly). `-sns` has since been removed from the whisper.cpp
    /// invocation below because of this, but this filter stays as a
    /// second line of defense: text with no letters or digits at all isn't
    /// something someone said, whatever produced it.
    private static func isPunctuationOnly(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return false }
        return !stripped.contains { $0.isLetter || $0.isNumber }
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
        // Diarization runs against the same raw system.wav independently of
        // (and concurrently with) whisper -- it only needs the audio, not
        // whisper's output -- so there's no reason to make it wait its turn.
        // It never throws (see DiarizationRunner.diarize), so it's safe to
        // await alongside the two throwing whisper runs above without
        // needing its own separate error handling here.
        async let diarizedRawSegments = DiarizationRunner.diarize(fileURL: systemURL)

        let (mine, theirsRaw, diarizedRaw) = try await (micSegments, otherSegments, diarizedRawSegments)
        let theirs = Self.applyTimeOffset(systemAudioTimeOffsetSeconds, to: theirsRaw)
        // Both whisper's "Other" segments and sherpa-onnx's diarized
        // segments start out on system.wav's own uncorrected internal
        // clock, since both tools just process that one raw file -- so the
        // same skew correction has to be applied to both before comparing
        // them, or DiarizationRunner.applyLabels would be matching
        // segments against the wrong points in time.
        let diarized = DiarizationRunner.applyTimeOffset(systemAudioTimeOffsetSeconds, to: diarizedRaw)

        if systemAudioTimeOffsetSeconds != 0 {
            Log.transcription.info("Shifted Other-channel timestamps by \(systemAudioTimeOffsetSeconds, privacy: .public)s to correct for capture-start skew between mic and system audio.")
        }

        let theirsLabeled = DiarizationRunner.applyLabels(to: theirs, diarized: diarized)
        let diarizationApplied = theirsLabeled.contains { $0.otherSpeakerIndex != nil }
        if diarizationApplied {
            let speakerCount = Set(theirsLabeled.compactMap(\.otherSpeakerIndex)).count
            Log.transcription.info("Speaker separation for Other labeled \(speakerCount, privacy: .public) distinct voice(s) this call.")
        }

        let merged = TranscriptMerger.merge(mine, theirsLabeled)

        return Transcript(
            sessionId: sessionId,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: endedAt.timeIntervalSince(startedAt),
            segments: merged,
            whisperModel: (modelPath as NSString).lastPathComponent,
            limitations: Transcript.limitations(diarizationApplied: diarizationApplied)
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

        try await ProcessRunner.run(binary: binary, args: [
            "-m", modelPath,
            "-f", fileURL.path,
            "-oj",
            "-of", outputPrefix,
            "-l", "en",
            // Confirmed by testing: a short (~1-2s) speech burst surrounded
            // by long stretches of silence -- exactly the shape of a real
            // "other" channel between utterances, or any short test clip --
            // can get transcribed as a literal "[Music]"/"[Silence]" token
            // rather than the actual words, even when the underlying audio
            // clearly has real speech in it (verified against the raw WAV's
            // waveform energy, which lined up exactly with the missed
            // utterances).
            //   -nth  lowers the no-speech-probability threshold (default
            //         0.60) that decides whether a segment gets treated as
            //         speech in the first place -- 0.60 was too conservative
            //         for brief, isolated bursts in an otherwise-quiet
            //         channel. Validated safe via a controlled A/B/C test on
            //         a real ~51-minute call (see below): with -nth 0.3
            //         alone, output was essentially identical to stock
            //         whisper.cpp defaults -- full, correct dialogue, no
            //         regressions.
            //
            // -sns (suppress non-speech tokens) was also tried here, on the
            // theory that forcing whisper to attempt real words instead of
            // bailing into a bracketed non-speech guess would help. It does
            // NOT belong here and must not be re-added: on a real, long,
            // two-way call, -sns caused whisper.cpp to collapse nearly the
            // entire mic channel into a wall of literal "." segments instead
            // of transcribing audible, back-and-forth speech (~473 of 476
            // segments were bare "."). This was confirmed both by manually
            // inspecting the JSON and by the user directly listening to the
            // raw mic.wav and confirming it was full of real conversation
            // the whole way through. A controlled comparison of the same
            // WAV run three ways -- stock defaults, -nth 0.3 alone, and
            // -sns -nth 0.3 together -- isolated -sns as the sole cause:
            // the first two produced matching, correct transcripts; only
            // the one with -sns produced the "." wall. isNonSpeechPlaceholder
            // below has a defensive isPunctuationOnly() backstop in case
            // this symptom ever reappears, but the real fix is simply not
            // passing this flag.
            "-nth", "0.3",
            // Cuts down how much whisper.cpp prints to stdout in the first
            // place -- a smaller, secondary defense alongside actually
            // draining the pipe now (see ProcessRunner), which is the real
            // fix for the hang this was found alongside.
            "-np"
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

    // Subprocess execution (Process/Pipe management, including the
    // continuous-drain fix for the pipe-full hang bug found on real long
    // calls) now lives in ProcessRunner, shared with DiarizationRunner --
    // see that type's doc comment for the full story.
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
