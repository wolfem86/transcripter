import Foundation

/// Shared subprocess runner for shelling out to local CLI tools (whisper.cpp,
/// sherpa-onnx, etc.) via `Process`. Continuously drains both stdout and
/// stderr as data arrives, rather than reading only after the process exits.
///
/// This exists because of a real, confirmed bug (originally found in
/// WhisperTranscriber, now fixed here once for every caller): piping a
/// subprocess's standardOutput into a `Pipe()` that nothing ever reads from
/// works fine for short-lived output (anything under the OS's 64KB pipe
/// buffer on macOS), but a long-running CLI tool that prints a lot
/// (whisper.cpp on a real, long call) will eventually fill that buffer,
/// block on its next `write()`, and never terminate -- which then hangs
/// whoever's waiting on `terminationHandler` forever. Confirmed via `ps
/// aux`/Activity Monitor: a stuck process with almost no real CPU time over
/// tens of minutes of wall clock, sleeping rather than running -- the
/// signature of a full-pipe deadlock, not genuine slow work. Every new
/// subprocess integration (e.g. DiarizationRunner) goes through this rather
/// than rolling its own Pipe handling, so that bug class can't reappear
/// somewhere new.
enum ProcessRunner {
    struct RunError: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Runs `binary` with `args`, discarding stdout as it arrives and
    /// accumulating stderr only for use in the thrown error if the process
    /// exits non-zero. Use this when the tool's real output is a file it
    /// writes itself (e.g. whisper.cpp's `-oj` JSON) and stdout is just
    /// progress noise.
    ///
    /// `binary` containing "/" is treated as a full path; otherwise it's
    /// resolved via the user's shell PATH (e.g. a Homebrew install).
    static func run(binary: String, args: [String]) async throws {
        _ = try await runInternal(binary: binary, args: args, captureStdout: false)
    }

    /// Same as `run`, but also captures stdout and returns it as a string
    /// once the process exits successfully. Use this when the tool's real
    /// result IS what it prints to stdout (e.g. sherpa-onnx's diarization
    /// result lines), unlike whisper.cpp where stdout is discarded.
    ///
    /// Still drains continuously via the same readabilityHandler pattern as
    /// `run()` -- capturing stdout doesn't mean reading it only at the end,
    /// that's the exact bug this whole type exists to avoid.
    static func runCapturingStdout(binary: String, args: [String]) async throws -> String {
        let data = try await runInternal(binary: binary, args: args, captureStdout: true)
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult
    private static func runInternal(binary: String, args: [String], captureStdout: Bool) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let process = Process()
            let stderrPipe = Pipe()
            let stdoutPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = stdoutPipe

            let lock = NSLock()
            var stderrData = Data()
            var stdoutData = Data()
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                lock.lock()
                stderrData.append(chunk)
                lock.unlock()
            }
            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                if captureStdout {
                    lock.lock()
                    stdoutData.append(chunk)
                    lock.unlock()
                }
                // else: drain and discard -- the real result is a file the tool wrote itself
            }

            if binary.contains("/") {
                process.executableURL = URL(fileURLWithPath: binary)
                process.arguments = args
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [binary] + args
            }

            process.terminationHandler = { proc in
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                lock.lock()
                let outData = stdoutData
                let errData = stderrData
                lock.unlock()
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: outData)
                } else {
                    let errString = String(data: errData, encoding: .utf8) ?? "unknown error"
                    continuation.resume(throwing: RunError(
                        message: "\((binary as NSString).lastPathComponent) exited with status \(proc.terminationStatus): \(errString)"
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
