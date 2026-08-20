import SwiftUI

@main
struct TranscripterApp: App {
    @StateObject private var session = RecordingSession()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(session: session)
        } label: {
            MenuBarLabel(isRecording: session.isRecording)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The always-visible menu bar icon. Fills red while recording so "am I
/// recording right now" is answerable at a glance, without opening the menu.
private struct MenuBarLabel: View {
    let isRecording: Bool

    var body: some View {
        Image(systemName: isRecording ? "record.circle.fill" : "waveform.circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(isRecording ? .red : .primary, .primary)
    }
}
