import SwiftUI

/// Lets the user point at their whisper.cpp install (binary + model) without
/// editing UserDefaults by hand. Run Scripts/install_whisper.sh first, which
/// prints the exact paths to paste in here.
struct PreferencesView: View {
    @Binding var isPresented: Bool

    @State private var whisperBinaryPath: String = AppSettings.shared.whisperBinaryPath
    @State private var whisperModelPath: String = AppSettings.shared.whisperModelPath ?? ""

    // `nil` represents "System Default" -- i.e. no preference stored, and
    // MicCaptureManager falls back to whatever CoreAudio's default input
    // device is at recording time, same as before this feature existed.
    @State private var selectedInputDeviceUID: String? = AppSettings.shared.preferredInputDeviceUID
    @State private var availableInputDevices: [AudioInputDevice] = AudioInputDeviceLister.availableInputDevices()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Preferences").font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Mic input device").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $selectedInputDeviceUID) {
                    Text("System Default").tag(String?.none)
                    ForEach(availableInputDevices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                HStack(spacing: 8) {
                    Text("Pin a specific device instead of trusting whatever macOS currently defaults to -- recommended if you've ever seen the other caller's voice bleed into your \"Me\" channel.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") {
                        availableInputDevices = AudioInputDeviceLister.availableInputDevices()
                        // If the previously-selected device disappeared (unplugged,
                        // Bluetooth headset powered off), don't silently keep pointing
                        // at a UID that no longer resolves to anything -- surface that
                        // by falling back to System Default in the picker itself.
                        if let selectedInputDeviceUID, !availableInputDevices.contains(where: { $0.uid == selectedInputDeviceUID }) {
                            self.selectedInputDeviceUID = nil
                        }
                    }
                    .font(.caption2)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("whisper.cpp binary path").font(.caption).foregroundStyle(.secondary)
                TextField("whisper-cli (or full path)", text: $whisperBinaryPath)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("whisper.cpp model path (.bin)").font(.caption).foregroundStyle(.secondary)
                TextField("/path/to/ggml-base.en.bin", text: $whisperModelPath)
                    .textFieldStyle(.roundedBorder)
            }

            Text("Run Scripts/install_whisper.sh to build whisper.cpp and download a model; it prints the paths to use here.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Save") {
                    AppSettings.shared.whisperBinaryPath = whisperBinaryPath
                    AppSettings.shared.whisperModelPath = whisperModelPath
                    AppSettings.shared.preferredInputDeviceUID = selectedInputDeviceUID
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
