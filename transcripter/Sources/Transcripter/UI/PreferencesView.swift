import SwiftUI

/// Lets the user point at their whisper.cpp install (binary + model) without
/// editing UserDefaults by hand. Run Scripts/install_whisper.sh first, which
/// prints the exact paths to paste in here.
struct PreferencesView: View {
    @Binding var isPresented: Bool

    @State private var whisperBinaryPath: String = AppSettings.shared.whisperBinaryPath
    @State private var whisperModelPath: String = AppSettings.shared.whisperModelPath ?? ""

    @State private var diarizerBinaryPath: String = AppSettings.shared.diarizerBinaryPath
    @State private var diarizerSegmentationModelPath: String = AppSettings.shared.diarizerSegmentationModelPath ?? ""
    @State private var diarizerEmbeddingModelPath: String = AppSettings.shared.diarizerEmbeddingModelPath ?? ""
    @State private var diarizationClusterThresholdText: String = String(AppSettings.shared.diarizationClusterThreshold)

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

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Speaker separation for \"Other\" (optional)").font(.caption).foregroundStyle(.secondary)
                Text("Leave these three blank (the default) to keep the current behavior: everyone besides you shows up as one undifferentiated \"Other\". Run Scripts/install_diarizer.sh to build a local, fully offline speaker separator and download its models, then paste the paths it prints below. Runs entirely on this Mac -- no network calls, no per-call cost, same one-time local setup as whisper.cpp above.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                TextField("sherpa-onnx-offline-speaker-diarization (or full path)", text: $diarizerBinaryPath)
                    .textFieldStyle(.roundedBorder)
                TextField("/path/to/sherpa-onnx-pyannote-segmentation-3-0/model.onnx", text: $diarizerSegmentationModelPath)
                    .textFieldStyle(.roundedBorder)
                TextField("/path/to/embedding model (.onnx)", text: $diarizerEmbeddingModelPath)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 6) {
                    Text("Cluster threshold").font(.caption2).foregroundStyle(.secondary)
                    TextField("0.9", text: $diarizationClusterThresholdText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                    Text("higher = fewer/coarser speakers, lower = more/finer").font(.caption2).foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Save") {
                    AppSettings.shared.whisperBinaryPath = whisperBinaryPath
                    AppSettings.shared.whisperModelPath = whisperModelPath
                    AppSettings.shared.preferredInputDeviceUID = selectedInputDeviceUID
                    AppSettings.shared.diarizerBinaryPath = diarizerBinaryPath
                    AppSettings.shared.diarizerSegmentationModelPath = diarizerSegmentationModelPath.isEmpty ? nil : diarizerSegmentationModelPath
                    AppSettings.shared.diarizerEmbeddingModelPath = diarizerEmbeddingModelPath.isEmpty ? nil : diarizerEmbeddingModelPath
                    if let threshold = Double(diarizationClusterThresholdText) {
                        AppSettings.shared.diarizationClusterThreshold = threshold
                    }
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
