import SwiftUI
import AppKit

struct MenuBarView: View {
    @ObservedObject var session: RecordingSession
    @State private var showingPreferences = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(session.isRecording ? Color.red : Color.gray.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .padding(.top, 4)
                Text(session.statusText)
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true) // wrap fully instead of truncating
                    .textSelection(.enabled)                       // so long errors can be copied
            }

            if session.statusText.lowercased().contains("failed") {
                Button("Copy Full Error") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(session.statusText, forType: .string)
                }
                .font(.caption)
            }

            Button(session.isRecording ? "Stop Recording" : "Start Recording") {
                Task {
                    if session.isRecording {
                        await session.stop()
                    } else {
                        await session.start()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .buttonStyle(.borderedProminent)
            .tint(session.isRecording ? .red : .accentColor)

            Divider()

            Button("Choose Output Folder…") {
                chooseOutputFolder()
            }

            if let folder = AppSettings.shared.outputFolderURL ?? session.lastTranscriptFolder {
                Button("Reveal Transcripts Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }

            Button("Preferences…") {
                showingPreferences = true
            }

            Divider()

            Button("Quit Transcripter") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(14)
        .frame(width: 320)
        .sheet(isPresented: $showingPreferences) {
            PreferencesView(isPresented: $showingPreferences)
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder to save call transcripts to"
        panel.directoryURL = AppSettings.shared.outputFolderURL ?? AppSettings.defaultOutputFolder
        if panel.runModal() == .OK, let url = panel.url {
            AppSettings.shared.outputFolderURL = url
        }
    }
}
