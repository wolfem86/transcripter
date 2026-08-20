import Foundation

/// Persisted user preferences. Backed by UserDefaults; nothing here is sensitive.
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let outputFolderPath = "outputFolderPath"
        static let whisperModelPath = "whisperModelPath"
        static let whisperBinaryPath = "whisperBinaryPath"
        static let preferredInputDeviceUID = "preferredInputDeviceUID"
        static let diarizerBinaryPath = "diarizerBinaryPath"
        static let diarizerSegmentationModelPath = "diarizerSegmentationModelPath"
        static let diarizerEmbeddingModelPath = "diarizerEmbeddingModelPath"
        static let diarizationClusterThreshold = "diarizationClusterThreshold"
    }

    private init() {}

    /// The folder transcripts get saved into, stored as a plain path.
    ///
    /// This is deliberately NOT a security-scoped bookmark: the app is not
    /// sandboxed (see Resources/Info.plist / docs/ARCHITECTURE.md), so it
    /// already has unrestricted filesystem access and doesn't need one. A
    /// plain path is also simpler to reason about across rebuilds -- it's
    /// stored under this app's bundle identifier in
    /// ~/Library/Preferences/com.wolfejmichael.transcripter.plist, which
    /// stays constant regardless of code signature, so this setting (and
    /// the two whisper paths below) already survive every rebuild without
    /// any extra plumbing.
    var outputFolderURL: URL? {
        get {
            guard let path = defaults.string(forKey: Keys.outputFolderPath) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            defaults.set(newValue?.path, forKey: Keys.outputFolderPath)
        }
    }

    /// Path to a whisper.cpp CLI binary (e.g. built by Scripts/install_whisper.sh).
    /// Defaults to `whisper-cli` on PATH if unset.
    var whisperBinaryPath: String {
        get { defaults.string(forKey: Keys.whisperBinaryPath) ?? "whisper-cli" }
        set { defaults.set(newValue, forKey: Keys.whisperBinaryPath) }
    }

    /// Path to a ggml whisper.cpp model file (e.g. ggml-base.en.bin).
    var whisperModelPath: String? {
        get { defaults.string(forKey: Keys.whisperModelPath) }
        set { defaults.set(newValue, forKey: Keys.whisperModelPath) }
    }

    /// CoreAudio device UID of the mic input the user explicitly wants
    /// recorded, instead of trusting whatever macOS considers the system
    /// default input at the moment recording starts. `nil` means "use the
    /// system default" (the original, still-supported behavior).
    ///
    /// A UID (not a device name or `AudioDeviceID`) is stored because it's
    /// the one identifier CoreAudio guarantees is stable across
    /// disconnect/reconnect and reboot -- `AudioDeviceID`s are reassigned
    /// per-session, and names aren't guaranteed unique.
    var preferredInputDeviceUID: String? {
        get { defaults.string(forKey: Keys.preferredInputDeviceUID) }
        set { defaults.set(newValue, forKey: Keys.preferredInputDeviceUID) }
    }

    /// Path to a sherpa-onnx CLI binary (`sherpa-onnx-offline-speaker-diarization`),
    /// built by Scripts/install_diarizer.sh. Used by DiarizationRunner to
    /// split the "Other" channel into distinct voices ("Other 1", "Other
    /// 2", ...) when more than one other participant is on a call.
    /// Defaults to the plain binary name on PATH, same convention as
    /// whisperBinaryPath. This alone doesn't turn the feature on -- both
    /// model paths below also need to be set; see diarizerSegmentationModelPath.
    var diarizerBinaryPath: String {
        get { defaults.string(forKey: Keys.diarizerBinaryPath) ?? "sherpa-onnx-offline-speaker-diarization" }
        set { defaults.set(newValue, forKey: Keys.diarizerBinaryPath) }
    }

    /// Path to the pyannote segmentation ONNX model (`model.onnx` inside the
    /// extracted `sherpa-onnx-pyannote-segmentation-3-0` folder that
    /// Scripts/install_diarizer.sh downloads). `nil` (the default) means
    /// speaker separation for "Other" is off -- DiarizationRunner treats an
    /// unset/missing path here as "not configured" and falls back to plain
    /// "Other" labeling, exactly as if this feature didn't exist. This is
    /// deliberately opt-in and additive: nothing about existing setups
    /// changes until both this and diarizerEmbeddingModelPath are set.
    var diarizerSegmentationModelPath: String? {
        get { defaults.string(forKey: Keys.diarizerSegmentationModelPath) }
        set { defaults.set(newValue, forKey: Keys.diarizerSegmentationModelPath) }
    }

    /// Path to the speaker embedding extractor ONNX model that
    /// Scripts/install_diarizer.sh downloads. See diarizerSegmentationModelPath
    /// for the opt-in behavior when this is unset.
    var diarizerEmbeddingModelPath: String? {
        get { defaults.string(forKey: Keys.diarizerEmbeddingModelPath) }
        set { defaults.set(newValue, forKey: Keys.diarizerEmbeddingModelPath) }
    }

    /// Passed to sherpa-onnx as `--clustering.cluster-threshold`: higher
    /// values merge more voices together (fewer, coarser speaker
    /// clusters), lower values split more readily (more, finer clusters).
    ///
    /// 0.9 -- NOT sherpa-onnx's own library default of 0.5 -- based on a
    /// real test against a ~51-minute call's `mic.wav` (this specific
    /// test was run against the wrong file -- `mic.wav`, not `system.wav`,
    /// the one this feature actually runs against in the app -- confirmed
    /// after the fact; corrected here rather than left wrong): at 0.5, the
    /// file fractured into 150 "speakers" (74 of them appearing in exactly
    /// one segment, clearly noise/artifacts, not real people). At 0.9 --
    /// the value sherpa-onnx's own `--help` usage example uses for its
    /// "unknown speaker count" case -- the same file collapsed to
    /// essentially one dominant cluster instead. 0.5 is definitively too
    /// low -- 150 "speakers" out of one recording is wrong regardless of
    /// which file it came from, so that half of the finding stands. What's
    /// NOT yet confirmed is that 0.9 is actually right: this test file
    /// genuinely has two real voices in it (the user's own, plus real
    /// acoustic bleed of the other call participant through their
    /// headset/speakers), and 0.9 still only produced one dominant
    /// cluster -- which could mean 0.9 correctly recognized the bled-through
    /// voice as too degraded/quiet to confidently call a second speaker, or
    /// could mean 0.9 is now too high and merging real distinct voices
    /// together. Bleed-through audio is quiet, filtered, and re-recorded
    /// through air, so it's not a fair stand-in for how two genuinely
    /// separate participants will sound on `system.wav`, which is what
    /// this feature actually runs against -- a real test against
    /// `system.wav` with more than one other participant is still needed
    /// before 0.9 should be trusted, not just assumed correct because it
    /// beat 0.5.
    ///
    /// Tune per your own calls if "Other" ends up over-split (two labels
    /// for one real person -- turn this up) or under-split (two real
    /// people still merged into one "Other N" -- turn this down).
    /// `UserDefaults.double(forKey:)` returns 0 for an unset key, which
    /// isn't a sensible threshold on its own, so that specific value is
    /// treated as "unset" and mapped to the 0.9 default rather than
    /// actually being used as 0.
    var diarizationClusterThreshold: Double {
        get {
            let stored = defaults.double(forKey: Keys.diarizationClusterThreshold)
            return stored == 0 ? 0.9 : stored
        }
        set { defaults.set(newValue, forKey: Keys.diarizationClusterThreshold) }
    }

    /// Fallback output folder if the user hasn't picked one yet: ~/Documents/Transcripter.
    static var defaultOutputFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Transcripter", isDirectory: true)
    }
}
