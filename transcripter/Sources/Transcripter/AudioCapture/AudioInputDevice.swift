import CoreAudio
import Foundation

/// A CoreAudio input-capable device, as shown to the user in Preferences and
/// used to pin `MicCaptureManager` to a specific device instead of trusting
/// whatever macOS currently considers the system default input.
struct AudioInputDevice: Identifiable, Hashable {
    /// CoreAudio's session-local handle for this device. NOT stable across
    /// reboots/reconnects -- only `uid` is safe to persist.
    let id: AudioDeviceID
    /// Stable hardware identifier (e.g. "AppleHDAEngineInput:1B,0,1,0:1" or a
    /// USB device's serial-derived UID). Safe to persist in AppSettings.
    let uid: String
    /// Human-readable name shown in the picker (e.g. "Jabra Evolve 65").
    let name: String
}

/// Enumerates CoreAudio devices that can act as an input source, and
/// resolves a persisted device UID back to a live `AudioDeviceID` at
/// recording time (devices can be absent -- unplugged, powered off, a
/// Bluetooth headset not currently connected -- so every lookup here is
/// optional, never a hard failure).
enum AudioInputDeviceLister {

    /// All currently-connected devices with at least one input stream,
    /// sorted by name for a stable, predictable picker order.
    static func availableInputDevices() -> [AudioInputDevice] {
        allDeviceIDs().compactMap { deviceID -> AudioInputDevice? in
            guard hasInputStreams(deviceID) else { return nil }
            guard let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) else { return nil }
            let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) ?? "Unknown device"
            return AudioInputDevice(id: deviceID, uid: uid, name: name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Resolves a persisted device UID to its current `AudioDeviceID`, or
    /// `nil` if that device isn't connected right now. Callers should treat
    /// `nil` as "fall back to the system default and log a warning," not as
    /// an error -- a Bluetooth headset that's off, or a USB mic that's
    /// unplugged, is an expected, recoverable state, not a bug.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allDeviceIDs().first { stringProperty($0, selector: kAudioDevicePropertyDeviceUID) == uid }
    }

    /// Looks up just the display name for a device ID, for logging what
    /// ended up actually selected (e.g. after a pin attempt, or when no
    /// preference is set and the system default is being used as-is).
    static func name(forDeviceID deviceID: AudioDeviceID) -> String? {
        stringProperty(deviceID, selector: kAudioObjectPropertyName)
    }

    // MARK: - CoreAudio plumbing

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        let dataStatus = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs)
        guard dataStatus == noErr else { return [] }
        return deviceIDs
    }

    /// A device "has input streams" if querying its input-scope stream
    /// configuration returns at least one channel. Output-only devices
    /// (e.g. plain speakers) report zero here and are filtered out so the
    /// picker only ever shows devices that can plausibly record a voice.
    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize > 0 else { return false }

        let bufferListPointer = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: Int(dataSize))
        defer { bufferListPointer.deallocate() }
        let dataStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferListPointer)
        guard dataStatus == noErr else { return false }

        let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        let channelCount = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
        return channelCount > 0
    }

    private static func stringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, let cfValue = value?.takeRetainedValue() else { return nil }
        return cfValue as String
    }
}
