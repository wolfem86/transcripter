# Transcripter

A macOS menu bar app that records calls (Zoom, Google Meet, FaceTime, or
anything else routing audio through your Mac), keeps your voice and the
other participant(s)' voices on separate channels, and produces a
timestamped, speaker-labeled transcript the moment you stop recording — all
running fully offline via a local whisper.cpp.

- **Start here:** [`docs/SETUP.md`](docs/SETUP.md) — build steps, whisper.cpp
  install, permissions, first-run flow.
- **How it works:** [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — the
  dual-channel capture → per-channel transcription → merged transcript
  pipeline, and its known limitations.
- **What you get:** [`docs/sample_transcript.md`](docs/sample_transcript.md) /
  [`docs/sample_transcript.json`](docs/sample_transcript.json) — sample
  output in both formats.

## Quick start

```bash
Scripts/install_whisper.sh base.en   # build whisper.cpp + download a model
Scripts/build_app.sh release         # build Transcripter.app
open build/Transcripter.app          # launch it
```

Then: menu bar icon → Preferences (paste in the whisper paths the install
script printed) → Choose Output Folder → Start Recording.

## Project layout

```
Package.swift                          Swift Package manifest (macOS 13+)
Resources/Info.plist                   App bundle metadata + usage strings
Sources/Transcripter/
  App/TranscripterApp.swift            @main SwiftUI App, MenuBarExtra scene
  UI/                                  MenuBarView, PreferencesView
  AudioCapture/
    MicCaptureManager.swift            AVAudioEngine mic -> 16kHz mono WAV
    SystemAudioCaptureManager.swift    ScreenCaptureKit audio tap -> WAV
    CMSampleBuffer+PCM.swift           CMSampleBuffer -> AVAudioPCMBuffer glue
    RecordingSession.swift             Coordinator / app state (ObservableObject)
  Transcription/
    WhisperTranscriber.swift           Shells out to whisper.cpp per channel
    TranscriptMerger.swift             Time-sorts both channels into one thread
    TranscriptWriter.swift             Writes .md + .json to the output folder
  Models/                              Speaker, TranscriptSegment, Transcript
  Utilities/                           AppSettings (UserDefaults), Logger
Scripts/
  install_whisper.sh                   Clone/build whisper.cpp + fetch a model
  build_app.sh                         swift build -> assembled, signed .app
docs/
  ARCHITECTURE.md
  SETUP.md
  sample_transcript.{md,json}
```

## Status

This is a first working pass, written and reviewed carefully but not yet
compiled on macOS (it was built in an environment without a macOS
toolchain). Treat the first `swift build` as the real first compile —
expect small fixes, not a redesign. See the "Status" note at the top of
`docs/SETUP.md`.

## Known limitation

Speaker separation is channel-based (mic vs. system audio), not acoustic
diarization. If more than one other person is on the call, all of them show
up as a single "Other" speaker — their voices aren't separated from each
other. Every transcript's output calls this out explicitly. Adding
diarization on top of the "Other" channel is a natural next step if that
becomes a problem.
