import AVFoundation
import ScreenCaptureKit

/// Captures system audio output ("other participant(s)") via a ScreenCaptureKit
/// audio-only tap, to a 16kHz mono PCM16 WAV file. This captures whatever the
/// Mac is playing through its output device -- the call app's audio -- without
/// needing to integrate with any specific call app's API.
///
/// Known limitation: if multiple other people are on the call, they all arrive
/// on this one channel and are labeled "Other" collectively. See docs/ARCHITECTURE.md.
@available(macOS 13.0, *)
final class SystemAudioCaptureManager: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var audioFile: AVAudioFile?
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16000,
        channels: 1,
        interleaved: true
    )!
    private let outputQueue = DispatchQueue(label: "com.wolfejmichael.transcripter.systemaudio")
    private var didLogFirstBuffer = false
    private var framesWritten: Int64 = 0

    /// Wall-clock moment the first sample was actually written to disk --
    /// see the matching property on `MicCaptureManager` for why this exists
    /// and how it's used to correct cross-channel timestamp skew.
    private(set) var firstWriteAt: Date?

    enum CaptureError: Error, LocalizedError {
        case noDisplay
        var errorDescription: String? {
            "No display available to attach the system-audio capture filter to."
        }
    }

    /// Triggers the Screen Recording permission prompt (or, if already denied,
    /// this simply fails -- the user must re-enable it in System Settings).
    static func requestPermission() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return true
        } catch {
            Log.capture.error("Screen Recording permission check failed: \(error.localizedDescription)")
            return false
        }
    }

    func start(to fileURL: URL) async throws {
        firstWriteAt = nil
        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        audioFile = try AVAudioFile(
            forWriting: fileURL,
            settings: fileSettings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw CaptureError.noDisplay
        }

        // We only want audio, but SCStream still requires a valid (minimal) video
        // configuration. Shrinking the frame + a slow frame interval keeps overhead low.
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        config.queueDepth = 5

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
        self.stream = stream
        try await stream.startCapture()
        Log.capture.info("System audio: stream started")
    }

    func stop() async {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        audioFile = nil
        converter = nil
        Log.capture.info("System audio: stopped, total frames written=\(self.framesWritten)")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        // asPCMBuffer logs the specific failure reason itself (format init,
        // buffer-list status code, etc.) -- nothing more to add here.
        guard let pcmBuffer = sampleBuffer.asPCMBuffer else { return }
        if !didLogFirstBuffer {
            didLogFirstBuffer = true
            Log.capture.info("System audio: first sample buffer received (frames=\(pcmBuffer.frameLength), sampleRate=\(pcmBuffer.format.sampleRate))")
        }
        writeConverted(pcmBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.capture.error("System audio stream stopped with error: \(error.localizedDescription)")
    }

    private func writeConverted(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var providedData = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if providedData {
                outStatus.pointee = .noDataNow
                return nil
            }
            providedData = true
            outStatus.pointee = .haveData
            return buffer
        }

        if let error {
            Log.capture.error("System audio conversion error: \(error.localizedDescription)")
            return
        }
        do {
            try audioFile?.write(from: outBuffer)
            if firstWriteAt == nil {
                firstWriteAt = Date()
            }
            framesWritten += Int64(outBuffer.frameLength)
        } catch {
            Log.capture.error("System audio write error: \(error.localizedDescription)")
        }
    }
}
