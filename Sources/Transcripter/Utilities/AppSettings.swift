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

    /// Fallback output folder if the user hasn't picked one yet: ~/Documents/Transcripter.
    static var defaultOutputFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Transcripter", isDirectory: true)
    }
}
