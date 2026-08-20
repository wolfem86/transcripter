import Foundation
import AVFoundation

/// Top-level coordinator: owns both capture channels, drives permissions,
/// and hands off to transcription + writing once recording stops. This is
/// the object the menu bar UI binds to.
@MainActor
final class RecordingSession: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var statusText = "Idle"
    @Published private(set) var lastTranscriptFolder: URL?

    private let mic = MicCaptureManager()
    private var systemAudio: SystemAudioCaptureManager?
    private let transcriber = WhisperTranscriber()

    private var sessionId: String?
    private var startedAt: Date?
    private var micURL: URL?
    private var systemURL: URL?
    private var sessionFolder: URL?

    func start() async {
        guard !isRecording else { return }
        statusText = "Requesting permissions…"

        guard await MicCaptureManager.requestPermission() else {
            statusText = "Microphone permission denied"
            return
        }
        guard #available(macOS 13.0, *) else {
            statusText = "Requires macOS 13 or later"
            return
        }
        guard await SystemAudioCaptureManager.requestPermission() else {
            statusText = "Screen Recording permission denied (needed to capture the call audio)"
            return
        }

        let id = Self.makeSessionId()
        let folder = Self.recordingsFolder.appendingPathComponent(id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            statusText = "Could not create recordings folder: \(error.localizedDescription)"
            return
        }

        let micFile = folder.appendingPathComponent("mic.wav")
        let sysFile = folder.appendingPathComponent("system.wav")

        do {
            try mic.start(to: micFile)
            let sysCapture = SystemAudioCaptureManager()
            try await sysCapture.start(to: sysFile)
            systemAudio = sysCapture
        } catch {
            mic.stop()
            statusText = "Failed to start recording: \(error.localizedDescription)"
            return
        }

        sessionId = id
        startedAt = Date()
        micURL = micFile
        systemURL = sysFile
        sessionFolder = folder
        isRecording = true
        // Surfacing the actual input device here (not just in the log) is
        // deliberate: confirmed by testing that macOS's default input can
        // silently be something other than the headset/mic you think you're
        // using (e.g. the built-in mic, if the headset was never explicitly
        // selected in System Settings > Sound > Input), which shows up as
        // real acoustic bleed on the mic channel that looks like a capture
        // bug but isn't. Glancing at the menu bar right after hitting Start
        // is a lot cheaper than diagnosing it from a finished recording.
        statusText = "Recording… (mic: \(mic.inputDeviceName ?? "unknown"))"

        writeMetadata()
    }

    @discardableResult
    func stop() async -> Transcript? {
        guard isRecording,
              let sessionId, let startedAt, let micURL, let systemURL else { return nil }

        statusText = "Stopping capture…"
        let sysCapture = systemAudio
        mic.stop()
        await sysCapture?.stop()
        systemAudio = nil
        isRecording = false

        // Mic capture starts almost instantly; ScreenCaptureKit's async setup
        // can take noticeably longer, so the two channels' own internal
        // t=0s don't line up in real time by default. Comparing when each
        // channel actually wrote its first sample gives us the real skew to
        // correct for before merging -- see the doc comment on
        // WhisperTranscriber.transcribeSession's systemAudioTimeOffsetSeconds.
        var systemAudioTimeOffsetSeconds: Double = 0
        if let micT0 = mic.firstWriteAt, let sysT0 = sysCapture?.firstWriteAt {
            systemAudioTimeOffsetSeconds = sysT0.timeIntervalSince(micT0)
        }

        let endedAt = Date()
        statusText = "Transcribing (this can take a bit for long calls)…"

        do {
            let transcript = try await transcriber.transcribeSession(
                sessionId: sessionId,
                startedAt: startedAt,
                endedAt: endedAt,
                micURL: micURL,
                systemURL: systemURL,
                systemAudioTimeOffsetSeconds: systemAudioTimeOffsetSeconds
            )
            let outputFolder = AppSettings.shared.outputFolderURL ?? AppSettings.defaultOutputFolder
            try TranscriptWriter.write(transcript, to: outputFolder)
            lastTranscriptFolder = outputFolder
            statusText = "Saved transcript to \(outputFolder.lastPathComponent)"
            return transcript
        } catch {
            let message = "Transcription failed: \(error.localizedDescription)"
            Log.transcription.error("\(message, privacy: .public)")
            Self.writeLastError(message)
            statusText = message
            return nil
        }
    }

    private func writeMetadata() {
        guard let sessionId, let startedAt, let micURL, let systemURL, let sessionFolder else { return }
        let outputFolder = AppSettings.shared.outputFolderURL ?? AppSettings.defaultOutputFolder
        let metadata = RecordingSessionMetadata(
            sessionId: sessionId,
            startedAt: startedAt,
            endedAt: nil,
            micFilePath: micURL.path,
            systemAudioFilePath: systemURL.path,
            sampleRate: 16000,
            outputFolderPath: outputFolder.path,
            micDeviceName: mic.inputDeviceName
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(metadata) {
            try? data.write(to: sessionFolder.appendingPathComponent("session.json"))
        }
    }

    private static func makeSessionId() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }

    /// Raw per-channel WAV files + session metadata live here, separate from
    /// the final transcripts the user picks a folder for. Kept around so a
    /// transcription can be re-run later (e.g. with a bigger model) without
    /// re-recording the call.
    static var recordingsFolder: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("Transcripter/Recordings", isDirectory: true)
    }

    /// Full, untruncated text of the most recent failure, at a fixed path so it's
    /// easy to `cat` from Terminal regardless of what the (space-constrained) menu
    /// bar popover shows: ~/Library/Application Support/Transcripter/last_error.txt
    private static func writeLastError(_ message: String) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = appSupport.appendingPathComponent("Transcripter", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("last_error.txt")
        let stamped = "[\(Date())] \(message)\n"
        try? stamped.write(to: url, atomically: true, encoding: .utf8)
    }
}
