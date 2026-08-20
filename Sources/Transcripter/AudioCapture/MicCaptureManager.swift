import AVFoundation
import AudioUnit
import CoreAudio

/// Captures microphone input ("me") to a 16kHz mono PCM16 WAV file on disk,
/// streaming buffer-by-buffer rather than holding audio in memory so long
/// calls don't grow unbounded RAM usage.
final class MicCaptureManager {
    private let engine = AVAudioEngine()
    private var audioFile: AVAudioFile?
    private var converter: AVAudioConverter?
    private(set) var isRunning = false
    private var framesWritten: Int64 = 0
    private var lastLoggedFrames: Int64 = 0

    /// The name of the input device this session actually ended up using --
    /// either the one explicitly pinned via `AppSettings.preferredInputDeviceUID`,
    /// or (if no preference is set, or the preferred device isn't currently
    /// connected) whatever macOS's system default input device was at the
    /// moment recording started.
    ///
    /// This matters more than it sounds like it should: confirmed by testing
    /// on a real call where a wired headset was in use for listening, that
    /// mic.wav ended up containing *both* the user's own voice *and* the
    /// remote participant's voice mixed together -- while system.wav
    /// correctly had only the remote participant. The most likely
    /// explanation is that the system's default input device wasn't
    /// actually the headset's mic at that moment (many wired headsets don't
    /// auto-select as the input device just from being plugged in/paired --
    /// System Settings > Sound > Input has to have them chosen explicitly).
    /// If the built-in mic was still the default, it would happily pick up
    /// real acoustic bleed of the call audio playing out of the headset,
    /// mixed with the user's own voice -- exactly matching what was found.
    ///
    /// `AppSettings.preferredInputDeviceUID` (set via the Preferences device
    /// picker) fixes the actual cause -- pinning `AVAudioEngine`'s input to a
    /// specific device rather than trusting the system default. Logging and
    /// persisting the resulting device name here still matters even with a
    /// pin in place: it's the confirmation that the pin actually took effect
    /// (or the visible warning sign if the pinned device wasn't connected
    /// and capture silently fell back to the default).
    private(set) var inputDeviceName: String?

    /// Queries CoreAudio's current system default input device ID, without
    /// resolving it to a name -- used both for logging and as the fallback
    /// target when no preferred device is pinned (or pinning fails).
    private static func currentDefaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var deviceIDSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let deviceStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress, 0, nil,
            &deviceIDSize, &deviceID
        )
        guard deviceStatus == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    /// Attempts to pin `engine.inputNode`'s underlying `AudioUnit` to a
    /// specific CoreAudio device, overriding whatever the system default
    /// input is. Must be called after `engine.prepare()` (or a first
    /// `inputFormat`/`inputNode` access) so the input node has actually
    /// instantiated its `AudioUnit` -- before that, `inputNode.auAudioUnit`
    /// /`.audioUnit` can be nil or not yet backed by real hardware.
    ///
    /// Returns the `AudioDeviceID` actually left in place afterward (the
    /// pinned device on success, or whatever the node already had if the pin
    /// couldn't be applied), so callers can look up its name for logging
    /// without a second round of CoreAudio queries.
    private func pinInputDevice(uid: String) -> AudioDeviceID? {
        guard let targetDeviceID = AudioInputDeviceLister.deviceID(forUID: uid) else {
            Log.capture.error("Mic: preferred input device (uid=\(uid, privacy: .public)) is not currently connected -- falling back to the system default input")
            return Self.currentEngineInputDeviceID(engine)
        }
        guard let audioUnit = engine.inputNode.audioUnit else {
            Log.capture.error("Mic: could not access the input node's AudioUnit to pin a device -- falling back to the system default input")
            return Self.currentEngineInputDeviceID(engine)
        }

        var deviceID = targetDeviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            Log.capture.error("Mic: failed to pin input device (uid=\(uid, privacy: .public), status=\(status)) -- falling back to the system default input")
            return Self.currentEngineInputDeviceID(engine)
        }
        Log.capture.info("Mic: pinned input to preferred device (uid=\(uid, privacy: .public))")
        return Self.currentEngineInputDeviceID(engine)
    }

    /// Reads back whichever device `engine.inputNode`'s `AudioUnit` is
    /// actually assigned to right now -- the ground truth after either a
    /// successful pin, a failed pin (falls back to whatever it already had),
    /// or no pin attempt at all (the system default it started with).
    /// Falls back to `currentDefaultInputDeviceID()` if the AudioUnit itself
    /// can't be queried, so logging always has *something* to report.
    private static func currentEngineInputDeviceID(_ engine: AVAudioEngine) -> AudioDeviceID? {
        guard let audioUnit = engine.inputNode.audioUnit else {
            return currentDefaultInputDeviceID()
        }
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            &size
        )
        guard status == noErr, deviceID != 0 else {
            return currentDefaultInputDeviceID()
        }
        return deviceID
    }

    /// Wall-clock moment the first sample was actually written to disk --
    /// i.e. what mic.wav's own internal t=0 corresponds to in real time.
    /// `SystemAudioCaptureManager` has the equivalent for system.wav. The
    /// two channels don't start at exactly the same real moment (mic starts
    /// almost immediately; ScreenCaptureKit's async setup can take much
    /// longer), so comparing these two timestamps after a recording is what
    /// lets `RecordingSession` correct for that skew before merging --
    /// without it, an event on the slower-starting channel can be reported
    /// several seconds off from where it truly happened relative to the
    /// other channel, which showed up as visibly wrong cross-channel
    /// ordering in testing. Persists until the next `start()`, not reset by
    /// `stop()`, so it's still readable after a recording ends.
    private(set) var firstWriteAt: Date?

    enum CaptureError: Error, LocalizedError {
        case formatCreationFailed
        case converterCreationFailed

        var errorDescription: String? {
            switch self {
            case .formatCreationFailed: return "Could not create target audio format."
            case .converterCreationFailed: return "Could not create audio converter for mic input."
            }
        }
    }

    /// Triggers the system microphone permission prompt on first call.
    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    // Apple's built-in voice processing (AEC/AGC/noise suppression) was
    // tried here to stop the other participant's voice, played out of the
    // Mac's speakers, from bleeding back into the mic (see git history).
    // In practice its automatic gain control / noise suppression turned out
    // to be far more aggressive than expected: across two separate real
    // tests it suppressed real, intended speech on the mic channel down to
    // near-total silence (whisper had nothing to transcribe but a couple of
    // silence-hallucinated "You"s), which is a worse failure mode than the
    // echo bleed it was meant to fix -- a channel that's blended with the
    // other one is still readable; a channel that's empty isn't. Disabled
    // by default until it can be tuned (e.g. AGC off, AEC only) and
    // verified not to eat real speech. Flip this to `true` to re-enable it
    // for testing.
    private static let voiceProcessingEnabled = false

    func start(to fileURL: URL) throws {
        firstWriteAt = nil
        let inputNode = engine.inputNode

        if Self.voiceProcessingEnabled {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                Log.capture.info("Mic: voice processing enabled")
            } catch {
                Log.capture.error("Mic: failed to enable voice processing -- echo cancellation unavailable, cross-talk between channels may occur: \(error.localizedDescription)")
            }
        }

        // `inputNode.audioUnit` is only non-nil once the engine has actually
        // instantiated the node's underlying AudioUnit -- `engine.prepare()`
        // forces that. This has to happen BEFORE any device-pinning attempt
        // (pinning needs a live AudioUnit to call AudioUnitSetProperty on)
        // and BEFORE reading `inputFormat(forBus:)` for real (a pin, or
        // voice processing above, can both change the node's native format
        // -- e.g. a USB mic's sample rate differing from the built-in mic's)
        // -- so this ordering (prepare, then pin, then read format) is
        // deliberate, not incidental.
        engine.prepare()

        let resolvedDeviceID: AudioDeviceID?
        if let preferredUID = AppSettings.shared.preferredInputDeviceUID {
            resolvedDeviceID = pinInputDevice(uid: preferredUID)
        } else {
            resolvedDeviceID = Self.currentEngineInputDeviceID(engine)
        }

        if let resolvedDeviceID, let name = AudioInputDeviceLister.name(forDeviceID: resolvedDeviceID) {
            inputDeviceName = name
        } else {
            inputDeviceName = "unknown (couldn't determine the active input device)"
        }
        Log.capture.info("Mic: recording from input device: \(self.inputDeviceName ?? "unknown", privacy: .public)")

        // Query the input format AFTER prepare()/pinning: both can change
        // the node's native format versus what it would have reported
        // beforehand.
        let inputFormat = inputNode.inputFormat(forBus: 0)

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ) else {
            throw CaptureError.formatCreationFailed
        }

        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(
            forWriting: fileURL,
            settings: fileSettings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        audioFile = file

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CaptureError.converterCreationFailed
        }
        self.converter = converter

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer: buffer, inputFormat: inputFormat, targetFormat: targetFormat)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    private func handle(buffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat, targetFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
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
            Log.capture.error("Mic conversion error: \(error.localizedDescription)")
            return
        }
        do {
            try audioFile?.write(from: outBuffer)
            if firstWriteAt == nil {
                firstWriteAt = Date()
            }
            framesWritten += Int64(outBuffer.frameLength)
            // Log roughly every 5 seconds of captured audio (at 16kHz) so a
            // `log stream` session run alongside a call shows whether mic
            // capture is continuing throughout, rather than only at
            // start/stop -- if this stops advancing mid-call while you're
            // still talking, that's a real capture dropout, not a
            // transcription/VAD problem downstream.
            if framesWritten - lastLoggedFrames >= 80_000 {
                lastLoggedFrames = framesWritten
                Log.capture.info("Mic: \(self.framesWritten, privacy: .public) frames written so far (~\(self.framesWritten / 16000, privacy: .public)s)")
            }
        } catch {
            Log.capture.error("Mic write error: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioFile = nil
        converter = nil
        isRunning = false
        Log.capture.info("Mic: stopped, total frames written=\(self.framesWritten) (~\(self.framesWritten / 16000)s)")
        framesWritten = 0
        lastLoggedFrames = 0
    }
}
