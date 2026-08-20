import Foundation

/// Serializes a finished Transcript to the user's chosen folder as both
/// Markdown (for humans / quick review) and JSON (for feeding into an LLM
/// or any other downstream analysis).
enum TranscriptWriter {
    static func write(_ transcript: Transcript, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let baseName = transcript.sessionId + "_call"
        let jsonURL = folder.appendingPathComponent(baseName + ".json")
        let mdURL = folder.appendingPathComponent(baseName + ".md")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(transcript)
        try jsonData.write(to: jsonURL)

        let markdown = renderMarkdown(transcript)
        try markdown.write(to: mdURL, atomically: true, encoding: .utf8)
    }

    private static func renderMarkdown(_ transcript: Transcript) -> String {
        var lines: [String] = []
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short

        lines.append("# Call Transcript — \(df.string(from: transcript.startedAt))")
        lines.append("")
        lines.append("- Session ID: `\(transcript.sessionId)`")
        lines.append("- Duration: \(formatDuration(transcript.durationSeconds))")
        lines.append("- Whisper model: `\(transcript.whisperModel)`")
        lines.append("")
        lines.append("## Known limitations")
        for limitation in transcript.limitations {
            lines.append("- \(limitation)")
        }
        lines.append("")
        lines.append("## Transcript")
        lines.append("")
        for segment in transcript.segments {
            lines.append("**\(segment.speaker.label)** [\(formatTimestamp(segment.startSeconds))]: \(segment.text)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%dh %02dm %02ds", h, m, s) : String(format: "%dm %02ds", m, s)
    }
}
