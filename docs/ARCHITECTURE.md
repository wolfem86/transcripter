# Transcripter — Architecture

## Goal

A macOS menu bar app that records a call (Zoom, Meet, FaceTime, or anything
else routing audio through the Mac), separates "me" from "everyone else"
without acoustic diarization, and produces a speaker-labeled transcript the
moment recording stops — all running fully offline by default.

## Why dual-channel instead of diarization

Acoustic speaker diarization (clustering voices by embedding similarity) is
unreliable on short recordings, expensive to run locally at good quality, and
doesn't know which voice is "me" — it just knows voice A vs. voice B without
an inherent label. Dual-channel capture sidesteps all of that:

- **Mic input** is captured on its own channel. Only my voice (plus room
  noise/echo) reaches it. That channel is unconditionally "Me".
- **System audio output** is captured on its own channel via a
  ScreenCaptureKit audio tap. That's whatever the call app is playing —
  i.e., everyone else on the call. That channel is unconditionally "Other".

Attribution becomes "which channel had signal", not "whose voice is this",
which is far more reliable and works identically regardless of which call
app is running, since we never talk to Zoom/Meet/FaceTime directly — we just
capture what the OS is playing.

**Known limitation:** if more than one other person is on the call, they all
land on the single "Other" channel undifferentiated. Splitting them further
would require diarization *on top of* that one channel — deliberately out of
scope for v1, flagged in every transcript's output rather than silently
glossed over.

**Known limitation:** "Mic input is unconditionally Me" is true at the
hardware level, but *hardware level is exactly the problem* when a calling
app's own mute button is in the picture. Muting yourself inside Zoom/Meet/
FaceTime only tells that app to stop *transmitting* your mic audio into the
call -- it has no way to, and makes no attempt to, silence the microphone
hardware itself. `MicCaptureManager` taps the input device directly via
`AVAudioEngine`, entirely independent of any call app's mute state, so it
faithfully records whatever your mic physically picks up regardless of
whether the call app considers you muted. Confirmed by testing: muting
inside Meet while talking to a second device (e.g. a phone also on the same
call) still puts that speech on the "Me" channel, because the wired
headset's mic heard it acoustically, mute toggle or not. This isn't a bug to
fix so much as an inherent property of channel-based (not app-integrated)
capture -- the only real mitigations are physically muting/removing the mic
itself, or accepting that anything audible to your mic ends up on "Me"
whether or not it was meant for the call.

**Known limitation / real bug found via testing:** `MicCaptureManager` taps
`AVAudioEngine`'s `inputNode`, which always uses whatever macOS's *system
default* input device is -- there's no explicit device picker, and no
guarantee that's the device the user thinks they're using. Confirmed on a
real call: with a wired headset in use for listening, `mic.wav` ended up
containing both the user's own voice and the remote participant's voice
mixed together, while `system.wav` correctly had only the remote
participant. Most likely cause: the headset was never actually selected as
the default *input* in `System Settings > Sound > Input` (pairing/plugging
in a device doesn't always make it the default), so the built-in mic stayed
active and picked up genuine open-air acoustic bleed of the call audio
playing out of the headset. First mitigated (not fully solved) by having `MicCaptureManager` query and
log the actual default input device's name at recording start
(`Log.capture`, plus `RecordingSessionMetadata.micDeviceName` in
`session.json`), with the menu bar status line showing it too
(`Recording… (mic: <device name>)`) so a mismatch is visible immediately
rather than discovered after the fact.

**Update -- explicit device pinning shipped.** Detection/logging alone only
tells you *after the fact* that the wrong device was used; it doesn't stop
it from happening. Preferences now has a "Mic input device" picker
(`AudioInputDeviceLister` in `AudioCapture/AudioInputDevice.swift`, backed by
`AppSettings.preferredInputDeviceUID`) listing every CoreAudio device with an
input stream. Picking one persists its stable device UID (not its
session-local `AudioDeviceID`, which isn't guaranteed to survive
reconnect/reboot). At recording start, `MicCaptureManager.pinInputDevice`
resolves that UID back to a live `AudioDeviceID` and pins
`engine.inputNode`'s underlying `AudioUnit` to it directly via
`AudioUnitSetProperty(kAudioOutputUnitProperty_CurrentDevice, ...)` --
bypassing whatever macOS's system default input happens to be at that
moment, rather than just hoping it matches. If the pinned device isn't
currently connected (headset off, USB mic unplugged), capture falls back to
the system default and logs a warning rather than failing the recording.
Either way, `inputDeviceName` (and therefore the status line and
`session.json`) always reflects the device actually in use -- read back
directly from the `AudioUnit` after the pin attempt, not assumed from the
preference -- so a silent fallback is still visible, not just a silent pin
success. Leaving the picker on "System Default" preserves the original
detect-only behavior exactly.

## Pipeline

```
                         ┌─────────────────────┐
                         │   Menu Bar UI        │
                         │  (SwiftUI, always-on)│
                         └──────────┬───────────┘
                                    │ start() / stop()
                                    ▼
                         ┌─────────────────────┐
                         │  RecordingSession     │  coordinator / app state
                         └──────────┬───────────┘
                    ┌───────────────┴────────────────┐
                    ▼                                 ▼
        ┌────────────────────┐            ┌─────────────────────────┐
        │ MicCaptureManager    │            │ SystemAudioCaptureManager│
        │ AVAudioEngine input  │            │ ScreenCaptureKit         │
        │ node -> 16kHz mono   │            │ SCStream audio tap ->    │
        │ PCM16 WAV            │            │ 16kHz mono PCM16 WAV     │
        └──────────┬──────────┘            └────────────┬────────────┘
                    │  mic.wav                            │ system.wav
                    └───────────────┬─────────────────────┘
                                    ▼  (on Stop)
                         ┌─────────────────────┐
                         │  WhisperTranscriber   │  runs whisper.cpp CLI
                         │  (one run per file,   │  once per channel, in
                         │   in parallel)         │  parallel (async let)
                         └──────────┬───────────┘
                                    ▼
                         ┌─────────────────────┐
                         │  TranscriptMerger      │  sort both segment
                         │                        │  lists by start time
                         └──────────┬───────────┘
                                    ▼
                         ┌─────────────────────┐
                         │  TranscriptWriter      │  .md (human-readable)
                         │                        │  .json (LLM-ready)
                         └─────────────────────────┘
```

**Update, post-testing:** the "approximately the same t=0" assumption above
turned out not to hold closely enough in practice, and the clock-sync step
this section originally called optional is now implemented. Mic capture
(`AVAudioEngine`) starts producing real samples almost immediately;
`SCStream`'s async setup (`SCShareableContent` enumeration +
`startCapture()`) can take substantially longer -- multi-second delays were
observed in testing, not the sub-100ms this doc originally assumed. Left
uncorrected, that skew showed up as visibly wrong cross-channel ordering: an
Other-channel event that happened several seconds before a Me-channel event
could be reported at nearly the same timestamp, since each channel's offsets
are relative to its own (differently-timed) t=0.

Fixed by having both `MicCaptureManager` and `SystemAudioCaptureManager`
record the wall-clock moment (`firstWriteAt`) their first sample actually
hit disk. `RecordingSession.stop()` compares the two after capture ends and
passes the difference to `WhisperTranscriber.transcribeSession` as
`systemAudioTimeOffsetSeconds`, which is added to every Other-channel
segment's start/end time before merging -- putting both channels back on a
shared real-world timeline before `TranscriptMerger` sorts them. This
doesn't correct for whisper's own per-segment timestamp imprecision (a
separate, smaller source of error, particularly for short isolated
utterances surrounded by long silence), only for the systematic
capture-start skew between the two channels.

## Component responsibilities

- **`MicCaptureManager`** (`AudioCapture/MicCaptureManager.swift`) — wraps
  `AVAudioEngine`, taps the input node, converts to 16kHz mono PCM16 via
  `AVAudioConverter`, and streams each buffer straight to an `AVAudioFile` on
  disk (never buffers the whole call in memory).
- **`SystemAudioCaptureManager`** (`AudioCapture/SystemAudioCaptureManager.swift`) —
  wraps `SCStream` configured for `.audio` output only (video frame size is
  shrunk to 2x2 and frame rate minimized since ScreenCaptureKit requires a
  nominal video config even for audio-only capture). Each `CMSampleBuffer` is
  converted to an `AVAudioPCMBuffer` (`CMSampleBuffer+PCM.swift`), resampled
  to 16kHz mono, and streamed to disk the same way.
- **`RecordingSession`** (`AudioCapture/RecordingSession.swift`) — the
  `ObservableObject` the UI binds to. Owns permission requests, session
  bookkeeping (session ID, folder, metadata JSON), and orchestrates
  start/stop across both capture managers plus the transcription handoff.
- **`WhisperTranscriber`** (`Transcription/WhisperTranscriber.swift`) —
  shells out to a local whisper.cpp CLI binary (`Process`), once per channel,
  in parallel via `async let`. Parses whisper's `-oj` JSON output
  (`offsets.from`/`offsets.to` in ms) into `TranscriptSegment`s tagged with
  the channel's `Speaker`.
- **`TranscriptMerger`** (`Transcription/TranscriptMerger.swift`) — merges
  and time-sorts the two segment lists into one chronological conversation.
- **`TranscriptWriter`** (`Transcription/TranscriptWriter.swift`) — writes
  the merged `Transcript` to the user's chosen output folder as both
  Markdown and JSON, named `<sessionId>_call.{md,json}`.

## Data on disk

Two distinct locations, on purpose:

1. **Raw recordings** — `~/Library/Application Support/Transcripter/Recordings/<sessionId>/`
   `mic.wav`, `system.wav`, `session.json`. Kept so a call can be
   re-transcribed later (bigger model, different settings) without
   re-recording. Not something the user picks; not meant to be browsed.
2. **Transcripts** — the folder the user chose via "Choose Output Folder…"
   (default `~/Documents/Transcripter`). `<sessionId>_call.md` and
   `<sessionId>_call.json`. This is the folder meant to be fed into an LLM
   or otherwise consumed afterward.

## Offline-by-default, swappable later

Transcription runs entirely through a local whisper.cpp process — no network
call is made anywhere in the pipeline. If cloud transcription (e.g. for
higher accuracy) is wanted later, `WhisperTranscriber` is the single seam to
swap: it just needs to produce the same `[TranscriptSegment]` shape per
channel, so a `CloudTranscriber` implementing the same interface would drop
in without touching capture, merging, or writing.

## macOS specifics

- **Permissions**: microphone access is requested via
  `AVCaptureDevice.requestAccess(for:.audio)` (prompts using
  `NSMicrophoneUsageDescription` from Info.plist). System audio capture is
  gated by the **Screen Recording** privacy permission — macOS does not use
  an Info.plist string for this one; the first `SCShareableContent` call
  triggers the OS prompt (or fails silently if previously denied, in which
  case the user has to flip it on manually in System Settings → Privacy &
  Security → Screen Recording). See `docs/SETUP.md` for the exact first-run
  flow.
- **Sandboxing / notarization**: the app is currently built ad-hoc signed
  and *not* sandboxed (`Scripts/build_app.sh`) — fine for running on your own
  Mac. Distributing it beyond that (Gatekeeper, another machine) needs a
  Developer ID signing identity and `notarytool` submission; sandboxing
  ScreenCaptureKit + a subprocess-launching architecture (Process launching
  whisper.cpp) would additionally need the
  `com.apple.security.temporary-exception.audio-unit-host` /
  entitlement research and likely a bundled (not subprocess) whisper.cpp —
  out of scope for v1, called out here so it isn't a surprise later.
- **Long calls**: audio is streamed to disk buffer-by-buffer, never
  accumulated in memory, so recording length is bounded only by disk space.
  Because ScreenCaptureKit capture is app-lifecycle-driven (not tied to
  window focus) and the app is `LSUIElement` (no Dock icon / doesn't steal
  focus), it keeps recording while the call app is in the foreground.
