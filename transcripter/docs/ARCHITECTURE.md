# Transcripter — Architecture

## Goal

A macOS menu bar app that records a call (Zoom, Meet, FaceTime, or anything
else routing audio through the Mac), separates "me" from "everyone else" via
channel-based capture rather than acoustic diarization, and produces a
speaker-labeled transcript the moment recording stops — all running fully
offline by default. Acoustic diarization does show up in the pipeline, but
only in a narrower, optional role: subdividing the "Other" channel itself
into distinct voices when more than one other person is on the call. See
"Speaker separation for Other" below.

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

**Known limitation, now optionally addressed:** if more than one other person
is on the call, they all land on the single "Other" channel undifferentiated
by construction — splitting them further requires diarization *on top of*
that one channel, since there's no per-participant channel left to split by
the time it reaches capture. This was originally out of scope for v1, and
still is by default (nothing changes unless you opt in). `DiarizationRunner`
now provides that on-top-of-Other diarization as an optional, fully local
feature — see "Speaker separation for Other" below for how it works and its
real accuracy limits. Every transcript still states plainly, in its own
`limitations` field, whether this ran for that specific call or not.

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

## Speaker separation for Other (optional, local diarization)

This exists to answer a real question: why can commercial tools like Tactiq
or Google Meet's Gemini notes label each participant by name, when
Transcripter only produces "Me" and "Other"? The honest answer is that those
tools get speaker identity for free from the call platform itself -- either
by reading the platform's own live captions (which already carry a speaker
name, since the platform renders them that way for its own UI), or by
joining the call as a bot and pulling separate per-participant audio/text
through the platform's own API. Either way, they're not solving "whose voice
is this" from a mixed recording at all; the platform already knows.

Transcripter deliberately doesn't do that. No bot joins your calls, and
there's no Zoom/Meet/Teams API integration -- both were explicitly ruled out
(a bot is visible to other participants, and per-platform API integration
would mean losing the "works identically with any call app" property that's
the whole point of the system-audio-tap approach). That means Transcripter
has to solve the harder version of the problem: telling voices apart from
audio alone, after the platform has already mixed everyone else's voice down
into one system-audio stream.

`DiarizationRunner` does that with local, offline acoustic voice clustering
-- specifically [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)'s
`sherpa-onnx-offline-speaker-diarization` CLI tool, built from source the
same way whisper.cpp is (`Scripts/install_diarizer.sh`, mirroring
`Scripts/install_whisper.sh`), using a pyannote segmentation model plus a
speaker-embedding model to cluster distinct voices within `system.wav`. It
runs entirely as local CPU compute: no network calls, no per-call or
per-minute cost, nothing resembling cloud API/LLM token usage -- it's a
one-time model download (tens of MB), then free forever, exactly like
whisper.cpp already is.

**How it fits into the pipeline:** `DiarizationRunner.diarize` runs against
the same raw `system.wav` that `WhisperTranscriber` transcribes, concurrently
with (not after) whisper's own run, since diarization only needs the audio,
not whisper's output. It returns a list of `(start, end, speakerIndex)`
clusters, where `speakerIndex` is sherpa-onnx's own raw, arbitrary cluster
ID -- meaningful for telling clusters apart, not for ordering them.
`DiarizationRunner.applyLabels` re-ranks those raw IDs by total speaking
duration (most speech first) before assigning display numbers, then walks
each whisper-produced "Other" segment and assigns it the *ranked* index of
whichever cluster it overlaps most in time, becoming that segment's
`otherSpeakerIndex` -- `TranscriptSegment.displayLabel` turns that into
"Other 1", "Other 2", etc., where "Other 1" is always whoever spoke the
most overall. (Motivated by testing: without the duration ranking, a real
recording's single dominant voice cluster landed on a raw cluster index
in the middle of the pack, so a chronological rendering opened with that
speaker's label flickering across several different numbers in the first
couple minutes before settling on one -- confusing to read even though
every individual label was technically correct for its segment at the
time. Note: the specific test that surfaced this was run against `mic.wav`,
not `system.wav` -- see the cluster-threshold discussion above for why
that matters for trusting *numbers*, but the underlying problem this fix
addresses -- raw cluster IDs have no inherent order, full stop -- doesn't
depend on which file exposed it, so the fix itself stands regardless.) A
segment that doesn't overlap any diarized cluster (edge cases, or
diarization not
configured/failed) just keeps showing as plain "Other". This only ever adds
information on top of what whisper already produced; it can never move a
segment between Me and Other, reorder anything, or drop a
segment whisper transcribed.

**Fully optional and additive, by design.** Nothing changes for an existing
setup unless both a segmentation and an embedding model path are explicitly
set in Preferences -- the default, out-of-the-box behavior (plain "Other")
is unchanged. `Transcript.limitations` is generated per-session specifically
so each transcript honestly states whether diarization actually ran and
labeled anything for *that* call, rather than a single static claim baked
into every transcript regardless of what happened.

**Accuracy caveat, stated plainly rather than oversold:** this is acoustic
clustering within a single already-mixed-down audio stream, not separate
per-person tracks the way a platform-integrated tool gets. It will be less
reliable than that with overlapping speech or similar-sounding voices, and
the embedding model `Scripts/install_diarizer.sh` downloads by default
(3D-Speaker/ERes2Net) was trained on Mandarin speech, not English -- workable
since it's a voiceprint model rather than a language model, but not
guaranteed optimal for English calls (an English-trained alternative, NeMo
TitaNet, is a known swap-in if quality isn't good enough in practice).
"Other 1"/"Other 2" numbering is only consistent within one recording, never
a stable identity across different calls. This is a real improvement over
zero separation of multiple other participants, not a claim of verified
identity.

**Known bug, partially fixed via real testing: the default cluster
threshold was wrong, and one round of "fixing" it was tested against the
wrong file.** `AppSettings.diarizationClusterThreshold` originally
defaulted to 0.5 -- sherpa-onnx's own library default, which sounded like a
reasonable middle value with nothing else to go on. It was tested by hand
via the CLI, ahead of a full app rebuild, against a real ~51-minute call's
saved audio -- at 0.5, the file fractured into 150 distinct "speakers", 74
of which appeared in exactly one segment each, clearly noise/artifacts, not
real people. That half of the finding is solid regardless of which file it
came from: 150 "speakers" out of one recording is wrong on its face. At 0.9
-- the value sherpa-onnx's own `--help` usage example uses for its "unknown
speaker count" case, not its coded default -- the same file collapsed to
essentially one dominant cluster instead of 150.

**However:** both of those test runs turned out to have been against
`mic.wav`, not `system.wav` -- confirmed after the fact, not caught at the
time. This matters because `mic.wav` for that session has real acoustic
bleed of the other call participant's voice through the user's own
headset/speakers (see the acoustic-bleed limitation elsewhere in this
doc) -- it genuinely contains two voices, just not two *clean* voices.
0.9 collapsing that to one dominant cluster could mean it correctly
recognized the bled-through voice as too degraded/quiet to confidently
call a second speaker, or could mean 0.9 is too high and merging real
distinct voices together -- there's no way to tell which from this test
alone, since bleed-through audio (quiet, filtered, re-recorded through
air) isn't a fair stand-in for how a genuinely separate second participant
will sound on `system.wav`, which is what `DiarizationRunner` actually
runs against in the app. An earlier version of this doc stated the 0.9
test ran against `system.wav` and drew conclusions accordingly (including
a specific "92.4% of speech" figure attributed to one real participant) --
that was wrong and has been corrected here. The default is still 0.9,
since 0.5 is definitively worse, but 0.9 should be treated as "better than
the alternative that's proven broken", not as validated correct.

**Still fully open: a real test against `system.wav` with more than one
real other participant.** Nothing tested so far -- against either file --
confirms the harder, more important half of this feature's actual job:
correctly keeping two or more genuinely different real voices apart on the
channel this feature actually uses, instead of merging them into one
cluster or fracturing one voice into many. `Scripts/inspect_diarization.py`
(added specifically to make this kind of check easy -- see below) is meant
to make that test fast to run and easy to judge by eye once a real
multi-participant `system.wav` is available.

**Otherwise untested end-to-end as of this writing.** The CLI flags and
model download URLs are confirmed against real usage; the default
threshold is not yet properly validated (see above). What's also still
unverified is the full app-level path: Preferences → `DiarizationRunner`
(via `ProcessRunner`) → `applyLabels` time-matching against whisper's
"Other" segments → the merged transcript actually showing "Other
1"/"Other 2" correctly. That code was written and reviewed carefully but
not yet built or exercised inside the actual app, on top of the general
"first build is the real first compile" caveat that already applies to the
rest of the project.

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
                         ┌─────────────────────┐          ┌──────────────────────┐
                         │  WhisperTranscriber   │          │  DiarizationRunner     │
                         │  (one whisper.cpp run │          │  (optional -- sherpa-  │
                         │   per file, in        │          │   onnx on system.wav   │
                         │   parallel)            │          │   only, concurrently)  │
                         └──────────┬───────────┘          └───────────┬────────────┘
                                    │  "Other" segments +               │ voice clusters
                                    │  timestamps                       │ + timestamps
                                    └───────────────┬───────────────────┘
                                                    ▼
                                    DiarizationRunner.applyLabels
                                    (time-overlap match -> otherSpeakerIndex)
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

`DiarizationRunner` only ever touches the "Other" channel, and only ever adds
an `otherSpeakerIndex` on top of segments `WhisperTranscriber` already
produced -- it can't move anything between Me and Other, reorder segments, or
drop any of whisper's output. If it's not configured, fails, or can't
confidently label a given segment, that segment just stays plain "Other",
exactly as if this whole feature didn't exist. See "Speaker separation for
Other" further down for the full story.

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
  the channel's `Speaker`. Invoked with `-nth 0.3` (lowered no-speech
  threshold, default 0.60) -- confirmed by testing that a short, real speech
  burst surrounded by long silence (a one-sided test call, or the normal
  gaps between someone else's utterances on a live call) can get
  transcribed as a literal `[Music]`/`[Silence]` token instead of the actual
  words, even when the raw WAV clearly has speech in it. Since
  `isNonSpeechPlaceholder` (below) then correctly drops those bracketed
  tokens as non-speech, the net effect without this fix was real dialogue
  silently disappearing from a channel entirely -- on a test where the "Me"
  channel also had acoustic bleed of the same content, that made the
  transcript look like everything was attributed to "Me", when actually
  "Other" had just gone empty and its bled copy on "Me" was all that
  survived.

  **Tried and reverted: `-sns` (suppress non-speech tokens).** Added
  alongside `-nth 0.3` on the theory above -- forcing whisper to attempt
  real words instead of a bracketed non-speech guess. It does the opposite
  on real content: on a real, ~51-minute two-way call, `-sns` collapsed
  nearly the entire mic channel into a wall of literal `"."` segments
  (~473 of 476) instead of transcribing audible, back-and-forth dialogue --
  confirmed both by inspecting the raw JSON and by directly listening to
  `mic.wav`, which was full of real conversation the whole way through. A
  controlled A/B/C comparison of the same WAV -- stock whisper.cpp
  defaults, `-nth 0.3` alone, and `-sns -nth 0.3` together -- isolated
  `-sns` as the sole cause: the first two produced matching, correct
  transcripts; only the one with `-sns` produced the `"."` wall. It has been
  removed from the invocation. `isNonSpeechPlaceholder` now also has a
  defensive `isPunctuationOnly()` check as a backstop against this specific
  failure shape reappearing, but the real fix is simply not passing this
  flag.

  **Known bug, fixed:** `run()` (the private helper that shells out to
  whisper.cpp) piped `standardOutput` into a `Pipe()` that nothing ever read
  from. whisper.cpp prints progress/segment text to stdout as it works --
  harmless on a short test clip whose total output stays under the OS pipe
  buffer (64KB on macOS), which is exactly why every short test passed. On a
  real, long call there's enough printed output to fill that buffer; once
  full, whisper.cpp blocks on its next `write()` and can never terminate,
  which meant `run()` -- awaiting `terminationHandler` -- waited forever.
  Confirmed by testing: a 30+ minute real call left `whisper-cli` alive in
  Activity Monitor but essentially idle (a few seconds of real CPU time over
  40+ minutes of wall clock, `S` sleeping state rather than `R` running) --
  the exact signature of a process blocked on a full pipe, not one still
  genuinely transcribing. Fixed by continuously draining both `stdout` and
  `stderr` via `FileHandle.readabilityHandler` as data arrives, discarding
  stdout (the `-oj` JSON file is the real result) and accumulating stderr
  only for the error-reporting path. Also added `-np` (no-prints) to reduce
  how much whisper.cpp writes to stdout in the first place, as a secondary
  defense on top of the actual fix. Recordings are never at risk from this
  bug either way -- `mic.wav`/`system.wav` are fully written to disk before
  transcription starts, so a hung transcription can always be recovered by
  re-running whisper.cpp against those files directly.
- **`ProcessRunner`** (`Utilities/ProcessRunner.swift`) — the shared,
  pipe-safe subprocess runner both `WhisperTranscriber` and
  `DiarizationRunner` shell out through, so the pipe-drain fix above lives
  in exactly one place instead of being reimplemented (and potentially
  re-broken) per subprocess integration.
- **`DiarizationRunner`** (`Transcription/DiarizationRunner.swift`) —
  optional, local speaker separation for the "Other" channel only. See
  "Speaker separation for Other" above for the full design and its accuracy
  limits; in short, it shells out to a local `sherpa-onnx` CLI binary
  against `system.wav`, in parallel with `WhisperTranscriber`'s own run on
  that same file, and the two results are matched up by time overlap
  (`applyLabels`) to attach an `otherSpeakerIndex` onto whichever "Other"
  segments diarization could confidently attribute to a specific voice.
  Never throws -- a missing/broken diarizer setup just means no
  `otherSpeakerIndex` gets attached anywhere, which is indistinguishable
  from this feature not existing at all.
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
