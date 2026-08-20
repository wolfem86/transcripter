# Transcripter Project Instructions

## Project facts

- Transcripter is an offline-first SwiftUI menu-bar app targeting macOS 13+.
- `Package.swift` defines the `Transcripter` executable under `Sources/Transcripter`.
- The pipeline is microphone capture plus ScreenCaptureKit system-audio capture, local Whisper transcription, optional local diarization of the Other channel, transcript merging, and Markdown/JSON output.
- Preserve channel semantics: microphone is `Me`; system audio is `Other`; diarization may subdivide only `Other`.
- Treat `README.md`, `docs/SETUP.md`, and `docs/ARCHITECTURE.md` as sources of truth. Update them when behavior, setup, permissions, output, or a stated limitation changes.
- `.build/` and `build/` are generated. Never edit them directly.
- Recordings and transcripts contain sensitive data. Inspect them only when the user explicitly identifies the file and the task requires it.
- The project currently has no automated test target. Do not describe compilation as passing tests.

## Project safeguards

- Ask before running `Scripts/install_whisper.sh` or `Scripts/install_diarizer.sh` because they download and build external software and models.
- Ask before processing more than two minutes of real audio.
- Ask before launching the app, changing signing configuration, resetting TCC permissions, or modifying `~/.transcripter` or `~/Library`.
- Never run `tccutil reset` unless the user explicitly requests that exact reset and acknowledges that existing permissions will be erased.

## Verification ladder

Use the lowest sufficient level:

1. Inspect the diff and run a narrow syntax or static check when available.
2. For Swift changes, compile with `swift build -c debug --jobs 2`.
3. Run `Scripts/build_app.sh debug` only when bundle assembly, resources, or signing is relevant; provide the required time/resource notice first if it may exceed 60 seconds.
4. Launch `build/Transcripter.app` or exercise microphone, screen capture, Whisper, or diarization only with approval because these involve GUI permissions, private audio, or heavy compute.
