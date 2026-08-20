# Transcripter — Setup

## Prerequisites

- macOS 13 (Ventura) or later — required for both `MenuBarExtra` and the
  `ScreenCaptureKit` audio tap.
- Xcode 15+ or Xcode Command Line Tools (`xcode-select --install`) — needed
  to compile Swift and to build whisper.cpp.
- [Homebrew](https://brew.sh) is the easiest way to get `cmake` (needed by
  whisper.cpp's build): `brew install cmake`.

This project was written outside of Xcode (no macOS toolchain was available
while building it), so **the first build on your Mac is the real first
compile.** Expect to fix a handful of small issues — an API name that
shifted between SDK versions, an import, a typo — rather than something
architecturally wrong. Open `Package.swift` in Xcode (File → Open) if you'd
rather iterate there than from the command line.

### What survives a rebuild, and what needed fixing

Since this app will likely get rebuilt a lot while it's actively developed,
here's exactly what's already durable across `Scripts/build_app.sh` runs,
and what wasn't until step 3 below:

| Thing | Where it lives | Survives a rebuild? |
|---|---|---|
| whisper.cpp binary + downloaded model(s) | `~/whisper.cpp` (outside the project entirely) | Always — `Scripts/install_whisper.sh` skips work it's already done |
| Preferences (whisper paths, output folder) | `~/Library/Preferences/com.wolfejmichael.transcripter.plist`, keyed by bundle ID | Always — unaffected by rebuilds or re-signing |
| Recordings + transcripts already made | `~/Library/Application Support/Transcripter/…` and your chosen output folder | Always |
| Signing identity | `~/.transcripter/build.local.env` (outside the project folder, machine-specific) | Always, **once you do step 3 below once** — including across a full project-folder replacement, since it deliberately lives outside `transcripter/` |
| Microphone / Screen Recording grants | macOS TCC, tied to the app's code signature | Only once the signing identity above is stable — **this is the one that needed fixing**, since ad-hoc signing (the default) gets a new signature every build |

> Earlier versions of this doc had the signing identity live in
> `Scripts/build.local.env`, *inside* the project folder. That worked for
> rebuilding in place, but broke the moment you replaced the whole folder
> with a freshly-unzipped copy (a completely normal way to pick up a code
> update) — the file would get deleted along with the old folder, silently
> reverting you to ad-hoc signing, with no obvious cause for the permission
> prompt that followed. It now lives in `~/.transcripter/`, outside the
> project folder entirely, so that can't happen again. `build_app.sh`
> auto-migrates an old `Scripts/build.local.env` the first time you run it
> if it finds one.

## 1. Build whisper.cpp + download a model

```bash
cd transcripter
Scripts/install_whisper.sh base.en
```

This clones and builds [whisper.cpp](https://github.com/ggerganov/whisper.cpp)
into `~/whisper.cpp` (Metal-accelerated automatically on Apple Silicon) and
downloads the `base.en` model (~140MB, good speed/accuracy default for
English calls). Swap `base.en` for `tiny.en` (fastest, least accurate),
`small.en`/`medium.en` (slower, more accurate), or `large-v3` (most accurate,
~3GB, slowest) any time — you can install multiple models side by side and
switch which one Transcripter points at in Preferences.

The script prints the two paths you'll need next.

## 1b. (Optional) Build local speaker separation for "Other"

Skip this entirely if you're fine with everyone besides you showing up as a
single "Other" -- that's the default, and nothing else in setup depends on
this step. If you want multiple other participants split into "Other 1",
"Other 2", etc. instead:

```bash
Scripts/install_diarizer.sh
```

This clones and builds [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
into `~/sherpa-onnx` and downloads two small models it needs. It reuses the
same `cmake`/Xcode Command Line Tools you already installed for step 1, but
the build itself takes noticeably longer than whisper.cpp's did (it pulls in
ONNX Runtime too) -- several minutes is normal, not stuck.

The script prints three paths at the end; you'll paste those into
Preferences in step 5 below. This is entirely local and offline once
installed -- no network calls, no per-call cost, nothing like a cloud API
subscription. It's a one-time model download, same story as whisper.cpp.

**Before trusting it inside the app, sanity-check it directly.** This is
worth doing once, and it's fast: run the diarizer binary by hand against a
`system.wav` you already have (e.g. from
`~/Library/Application Support/Transcripter/Recordings/<sessionId>/`)
instead of waiting on a full app rebuild to see if it's working:

```bash
~/sherpa-onnx/build/bin/sherpa-onnx-offline-speaker-diarization \
  --segmentation.pyannote-model=~/sherpa-onnx/models/sherpa-onnx-pyannote-segmentation-3-0/model.onnx \
  --embedding.model=~/sherpa-onnx/models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx \
  --clustering.cluster-threshold=0.9 \
  "/path/to/system.wav" \
  > ~/Desktop/diarization_check.txt
```

Each line of output looks like `112.300 -- 113.819 speaker_00` -- a
segment's start/end time and which voice cluster it was assigned to. On a
call with one other participant, you should see one cluster covering the
large majority of the total speech time, with at most a handful of small
stray fragments -- if you instead see dozens of different `speaker_NN`
labels each appearing once or twice, something's off (try raising
`--clustering.cluster-threshold` further, e.g. 0.95).

**Make sure that `"/path/to/system.wav"` is actually `system.wav`, not
`mic.wav`.** They sit side by side in the same session folder and the
command above only differs by filename -- easy to grab the wrong one by
habit, especially since `mic.wav` is usually the more recently-viewed file.
Run `ls -la` on the exact path first if there's any doubt, and double-check
the printed path in your terminal before hitting enter. This isn't a
hypothetical mix-up: it's exactly what happened during this feature's own
development testing (see the cluster-threshold doc comment in
`AppSettings.swift` and the "Known bug" section of `docs/ARCHITECTURE.md`
for the full story) -- both validation runs meant to sanity-check the
default threshold were accidentally run against `mic.wav`, which also
contains real acoustic bleed-through of the other participant's voice and
so isn't a fair stand-in for `system.wav`. That's why the app's current
default (0.9) should be treated as "better than 0.5, which is definitively
too low," not as a fully validated correct value -- and why running this
exact check yourself, against a confirmed `system.wav`, is genuinely useful
rather than redundant. It has not yet been tested against a call with more
than one real other participant, which is the harder and more important
case -- if you have one, running this check against it (ideally with
`Scripts/inspect_diarization.py`, below) is the most useful next test.

Once you have real diarization output, `Scripts/inspect_diarization.py`
shows you what was actually said in each cluster, not just timestamps --
useful for judging by eye whether the split is right, and for tuning
`--clustering.cluster-threshold` from something concrete instead of
guessing:

```bash
Scripts/inspect_diarization.py \
  --system-json "/path/to/system.json" \
  --diarization-txt ~/Desktop/diarization_check.txt
```

`system.json` is whisper's own transcription of that session's
`system.wav` (already sitting in the same recording folder if you've ever
recorded and transcribed that session through the app; otherwise produce
one with `whisper-cli ... -f system.wav -oj -of system`, see the
troubleshooting section below for the exact flags). The script prints, per
ranked cluster ("Other 1", "Other 2", ...), every line of transcribed
speech attributed to it, plus any whisper segments that didn't overlap any
diarized cluster, plus a chronological view flagging every point the
speaker assignment changes -- so you can read straight through and judge
"does this actually look like the same-vs-different person switching here"
rather than trusting cluster IDs blind.

## 2. Build the app

```bash
Scripts/build_app.sh release
```

This runs `swift build` and assembles a real `.app` bundle at
`build/Transcripter.app` (ad-hoc signed, fine for running on your own Mac).
Launch it:

```bash
open build/Transcripter.app
```

You should see a waveform icon appear in the menu bar.

## 3. Stop re-granting permissions on every rebuild

> **⚠️ Everything in this section 3 is ONE-TIME PER MAC — do it once, then
> never again.** In particular `tccutil reset` (step 3.3 below) *erases*
> your Microphone/Screen Recording grants; its only job is to clear out
> stale grants from old ad-hoc builds while you switch to the stable
> identity below. If you run it again later — e.g. because you're reusing
> this whole block as your routine for "I got new code from Claude" — you
> are the one deleting the permission, on purpose, every time. That's not a
> signing bug; it's this command doing exactly what it says. Section 8
> below ("Updating to a new version of the code") is the actual routine to
> follow for every new zip — it does not touch TCC at all.

Skip this once and save yourself a lot of repeat prompting. macOS ties
Microphone/Screen Recording grants to the app's code signature, not just its
name — an ad-hoc signature (the default) is different on *every rebuild*, so
each new build looks like a brand-new app to the permission system. That's
why you can see **Transcripter already toggled on** in System Settings while
simultaneously getting a fresh "would like to record this computer's screen
and audio" dialog for the build you just launched — they're two different
signatures wearing the same name.

Fix it with a one-time, free, local self-signed certificate:

1. Open **Keychain Access** → menu bar **Keychain Access → Certificate
   Assistant → Create a Certificate…**.
2. Name it (e.g. `TranscripterDevCert`), set **Identity Type** to
   **Self Signed Root**, **Certificate Type** to **Code Signing**, click
   **Create**, then **Done**.
3. **(One-time only — do not run this again after today.)** Clear out any
   stale permission grants from earlier ad-hoc builds so you start clean:
   ```bash
   tccutil reset ScreenCapture com.wolfejmichael.transcripter
   tccutil reset Microphone com.wolfejmichael.transcripter
   ```
4. Save that identity **outside the project folder**, in your home
   directory, so it survives every future build *and* every future time you
   replace this whole project folder with an updated copy:
   ```bash
   mkdir -p ~/.transcripter
   echo 'TRANSCRIPTER_SIGN_IDENTITY="TranscripterDevCert"' > ~/.transcripter/build.local.env
   Scripts/build_app.sh release
   ```
5. Launch the app and grant Microphone + Screen Recording one more time.
   Because the signature is now stable across rebuilds, macOS will recognize
   future builds as the same app and stop re-prompting.

From here on, `Scripts/build_app.sh release` alone keeps reusing this same
identity — no re-export, no re-grant, and no re-running this section, even
when you replace the whole project folder with a fresh copy (see section 8
below). If you ever see the Screen Recording dialog pop up over an
already-enabled toggle again, check the build output line
`==> Code signing with identity: ...` — if it says `-` instead of
`TranscripterDevCert`, `~/.transcripter/build.local.env` is missing or
wasn't picked up; re-run step 4 above (skip steps 1-3, your certificate is
still in Keychain Access and your grants are still in place — no need to
touch either).

## 4. First-run permission flow

The first time you click **Start Recording** (after doing step 3 above):

1. **Microphone** — a system dialog appears ("Transcripter would like to
   access the microphone"). Click **Allow**.
2. **Screen Recording** — this is the permission that gates the
   `ScreenCaptureKit` system-audio tap. macOS handles this less predictably
   than the mic prompt:
   - Sometimes you'll get a system dialog directly.
   - Sometimes nothing visibly happens and the system-audio channel just
     comes back silent. If that happens: open **System Settings → Privacy &
     Security → Screen Recording**, find **Transcripter** in the list (click
     `+` and browse to `build/Transcripter.app` if it's not listed yet),
     enable it, then **quit and relaunch the app** (macOS only re-checks
     this permission at process launch, not live).
3. Once both are granted, click **Start Recording** again.

## 5. Point Transcripter at whisper.cpp -- and pick your mic

Menu bar icon → **Preferences…**, paste in the two paths
`Scripts/install_whisper.sh` printed, e.g.:

- whisper.cpp binary path: `/Users/you/whisper.cpp/build/bin/whisper-cli`
- whisper.cpp model path: `/Users/you/whisper.cpp/models/ggml-base.en.bin`

While you're there, also check **Mic input device**. It defaults to
"System Default," which just means "whatever macOS currently considers the
default input" -- the same behavior as before this picker existed, including
the same risk: if your headset (or any non-built-in mic) isn't actually
selected as the system default in `System Settings > Sound > Input`, macOS
can silently keep using the built-in mic instead, and your "Me" channel ends
up picking up real acoustic bleed of the call audio along with your voice.
If you know which physical device you'll be talking into, pick it explicitly
here instead of leaving it on System Default -- it removes the guesswork
entirely rather than just detecting the mismatch after a bad recording. Hit
**Refresh** if a Bluetooth headset you just turned on isn't in the list yet.

If you ran step 1b above, also paste the three paths `Scripts/install_diarizer.sh`
printed into **Speaker separation for "Other"**: the diarizer binary path,
the segmentation model path, and the embedding model path. Leave all three
blank (the default) if you skipped 1b or want to keep "Other" as one
undifferentiated speaker -- this section is entirely optional and doesn't
affect anything else in Preferences.

Click **Save**.

## 6. Choose where transcripts get saved

Menu bar icon → **Choose Output Folder…**. Defaults to
`~/Documents/Transcripter` if you skip this.

## 7. Record a call

1. Join your Zoom/Meet/FaceTime/etc. call as normal, with audio actually
   playing through the Mac (not routed to a separate Bluetooth/AirPlay
   device — see the troubleshooting note below).
2. Click the Transcripter menu bar icon → **Start Recording**. The icon
   turns red — that's your recording indicator. **Check the status line
   right after**: it now shows `Recording… (mic: <device name>)`. Make sure
   that's actually the mic you intend to use (e.g. your headset), not the
   built-in mic. If you set an explicit device in Preferences → Mic input
   device (step 5), this is just confirmation it took effect. If you left it
   on System Default, Transcripter is still recording from whatever macOS's
   *system default* input device currently is (`System Settings > Sound >
   Input`) -- plugging in or pairing a headset doesn't always make it the
   default automatically. Either way, if the wrong device ends up in use,
   your "Me" channel will pick up real acoustic bleed of whatever's playing
   out of your actual listening device, mixed in with your voice --
   confirmed by testing, this is what a mislabeled-dialogue transcript from a
   real call turned out to be. Setting an explicit device in Preferences is
   the reliable fix; the status line is there to catch it either way.
3. Talk normally. Recording streams straight to disk; there's no practical
   time limit beyond available disk space.
4. Click **Stop Recording**. The status line shows "Transcribing…" while
   whisper.cpp runs on both channels (in parallel) — for a base.en model on
   Apple Silicon this typically runs several times faster than real-time, so
   a 30-minute call finishes in a few minutes.
5. When it says "Saved transcript to …", your `.md` and `.json` files are in
   the output folder from step 6.

Note: the system-audio ("Other") channel only captures what's actually
playing through the Mac's output. A test where you just talk into the mic
with nothing playing back will correctly produce an empty system-audio
channel — that's not a bug, there's nothing for it to capture. Test with a
real call or something audibly playing to exercise both channels.

## 8. Updating to a new version of the code

This is the routine for every time you get an updated zip — it's shorter
than it looks, and **none of it touches permissions or Keychain**. The
commands below use relative paths (`transcripter`, not a full path like
`/Users/you/dev/transcripter`), so the one thing that actually matters is
which directory you're in when you run them: it has to be the **parent**
folder of wherever you keep `transcripter/`, not `transcripter/` itself.

If you're not sure where that is, find it first:

```bash
find ~ -maxdepth 4 -type d -name transcripter 2>/dev/null
```

That prints something like `/Users/you/dev/transcripter` — the folder you
want to `cd` into is its *parent* (`/Users/you/dev` in that example, i.e.
drop the trailing `/transcripter`). Then:

```bash
cd ~/dev   # <- replace with your actual parent folder from above
rm -rf transcripter
unzip ~/Downloads/transcripter.zip -d .
cd transcripter
Scripts/build_app.sh release
open build/Transcripter.app
```

That's it — no `tccutil reset`, no re-creating the certificate, no
re-granting Microphone/Screen Recording. Your signing identity lives in
`~/.transcripter/build.local.env` (section 3), completely outside this
folder, so deleting and replacing `transcripter/` itself can't touch it.
whisper.cpp, your preferences, and your saved recordings all live outside
the project folder too (see the table near the top of this doc), so none of
that is affected either. If a permission prompt shows up anyway after an
update like this, check the `==> Code signing with identity: ...` line in
the build output first — see the note at the end of section 3.

## Troubleshooting

- **"No whisper model configured"** — you skipped step 5, or the path was
  mistyped. Re-check Preferences.
- **Transcript is full of `[silence]`, `[BLANK_AUDIO]`, `(indistinct)`, or
  similar bracketed entries that nobody said** — this is whisper.cpp's own
  way of labeling stretches of near-silence or non-speech noise; it doesn't
  emit empty text for those, it emits a placeholder token instead. This is
  filtered out automatically before the transcript is written, so if you're
  seeing it, check that you're on a build that includes this fix. It's most
  common on a channel that's mostly quiet — e.g. the "other" channel during
  a short or one-sided test — and isn't itself a sign anything is broken.
- **A real utterance is just missing from a channel entirely** (not shown
  as `[silence]`, just... not there) — confirmed by testing: a short speech
  burst surrounded by a lot of silence (very common for a one-sided test, or
  for the normal gaps between someone else's turns on a live call) can get
  whisper to transcribe it as `[Music]`/`[Silence]` instead of the actual
  words, even when the raw audio clearly has speech in it. Since that then
  gets filtered as a non-speech placeholder (the bullet above), the real
  words just silently disappear. Fixed by running whisper.cpp with a
  lowered `-nth 0.3` (no-speech threshold, down from whisper's default
  0.60, which was too conservative for short isolated bursts). Make sure
  you're on a build that includes this fix; if you still see a dropped
  utterance after that, check the raw per-channel JSON in the session's
  recording folder (`mic.json` / `system.json`) to confirm whether whisper
  produced *any* segment for that stretch of audio at all, and send that
  along for troubleshooting.
  (An earlier build also added `-sns`, suppress non-speech tokens, to push
  harder on this same problem. That was tested on a real, long call and
  found to backfire badly -- it caused whisper to collapse genuine
  back-and-forth dialogue into a wall of meaningless `"."` segments instead
  of transcribing it. `-sns` has been removed; `-nth 0.3` alone was
  confirmed safe via a controlled comparison and is the only flag change
  kept. If you're troubleshooting an older build and see a channel that's
  almost entirely `"."` characters instead of real text, that's this bug --
  update to a build without `-sns`.)
- **Screen Recording dialog keeps reappearing even though the toggle is
  already on in System Settings** — signature mismatch from ad-hoc signing;
  do step 3 (stable signing certificate) above.
- **System-audio channel is silent / "Other" has no text / `system.wav` is
  ~4KB (just a header, no data)** — first confirm something was actually
  playing through the Mac's output during the recording (see the note at the
  end of step 7 — silence in, silence out is correct behavior, not a bug).
  If audio *was* playing and it's still empty, check the Screen Recording
  permission (step 4.2) and confirm the call app isn't routed to a separate
  Bluetooth/AirPlay output device that ScreenCaptureKit doesn't see — test
  with the built-in speakers first. For a definitive answer, watch the logs
  live while recording:
  ```bash
  log stream --predicate 'subsystem == "com.wolfejmichael.transcripter"' --level info
  ```
  You should see "System audio: stream started" then "System audio: first
  sample buffer received" as soon as audio starts playing. If "stream
  started" never appears, the stream itself failed to start (check
  permissions again). If you instead see repeated lines like "System audio:
  CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer failed" or "System
  audio: AVAudioFormat init failed" for every buffer, that's the
  sample-buffer-to-PCM conversion failing even though ScreenCaptureKit *is*
  delivering audio — this was a real bug (an undersized `AudioBufferList`
  that couldn't hold the 2-buffer non-interleaved format ScreenCaptureKit
  actually sends) fixed in `CMSampleBuffer+PCM.swift`; make sure you're on a
  build that includes that fix. Full error text from a failed transcription
  is also always written to
  `~/Library/Application Support/Transcripter/last_error.txt`.
- **Transcript has near-duplicate or blended lines across Me and Other for
  the same moment** (e.g. "Hi, Kevin." / "Hi, Kevin.", or slightly reworded
  pairs like "Did your breath still stink?" / "Does your breath still
  stink?") — this is acoustic bleed, not a transcription bug: on a Mac
  without headphones, the other participant's voice plays out of your
  speakers and leaks straight back into the built-in mic, so the "me"
  channel ends up with a faint copy of what the "other" channel already
  captured, and whisper transcribes both independently (hence the slightly
  different wording each time). Automatic echo cancellation (macOS's
  built-in voice processing on the mic input) was tried as a fix for this
  and **reverted** — it turned out to suppress real, intended speech on the
  mic channel down to near-silence in testing, which is worse than the
  bleed it was meant to fix. It's disabled by default for now
  (`MicCaptureManager.voiceProcessingEnabled = false`). **Wearing
  headphones is the reliable fix today**, since there's no speaker output
  for the mic to pick back up in the first place.
- **A lot of dialogue is on the wrong speaker on a real call, even with a
  headset** — the reliable fix is Preferences → **Mic input device**: pick
  your headset (or whichever device you're actually talking into) explicitly
  instead of leaving it on "System Default." This pins `AVAudioEngine`'s
  input directly to that device at recording time, rather than trusting
  whatever CoreAudio's system default happens to be. If you're still seeing
  this after setting it explicitly, check which mic was actually used: the
  status line shows `Recording… (mic: <device name>)` when you hit Start,
  and it's also saved in that session's `session.json` (`micDeviceName`
  field, in
  `~/Library/Application Support/Transcripter/Recordings/<sessionId>/`) --
  if that name doesn't match the device you picked, the pin likely fell back
  to the default because the picked device wasn't connected at recording
  time (check the logs for "preferred input device ... is not currently
  connected"). Confirmed by testing (before this picker existed): on a real
  call, `mic.wav` ended up containing *both* the user's own voice and the
  remote participant's voice mixed together, while `system.wav` correctly
  had only the remote participant -- root cause was macOS's system default
  input device silently not being the headset (plugging in or pairing one
  doesn't always make it the default). The built-in mic, left as the
  default, picked up genuine acoustic bleed of whatever was playing out of
  the actual listening device (open air, no isolation), mixed with the
  user's own voice -- which looked exactly like a mislabeling bug in the
  transcript but was really a device-selection issue upstream of
  Transcripter entirely. The device picker addresses that directly instead
  of relying on `System Settings > Sound > Input` being set correctly.
- **"Transcribing…" never finishes on a real (long) call, even though
  short tests worked fine** — this was a real bug, fixed: whisper.cpp's
  output was piped into memory but nothing ever read it, and once that
  filled up (which only happens on long enough output -- i.e. a real call,
  not a short test), whisper.cpp would block forever and the app would wait
  on it forever. Make sure you're on a build that includes this fix. If you
  hit this on an older build, nothing is lost -- `mic.wav`/`system.wav` are
  fully written before transcription starts, so you can always get your
  transcript by killing the stuck process and running whisper.cpp directly:
  ```bash
  # find and kill the stuck one
  ps aux | grep whisper-cli
  kill <pid>
  # then transcribe each channel yourself
  cd ~/Library/Application\ Support/Transcripter/Recordings/<sessionId>
  /Users/mike/whisper.cpp/build/bin/whisper-cli -m /Users/mike/whisper.cpp/models/ggml-base.en.bin -f mic.wav -oj -of mic -l en -nth 0.3 -np
  /Users/mike/whisper.cpp/build/bin/whisper-cli -m /Users/mike/whisper.cpp/models/ggml-base.en.bin -f system.wav -oj -of system -l en -nth 0.3 -np
  ```
  That reproduces exactly what the app does per channel and leaves you with
  `mic.json`/`system.json` to read directly (they won't be merged into one
  speaker-labeled transcript without the app, but the content is all there).
- **whisper.cpp build fails** — most commonly a missing `cmake`
  (`brew install cmake`) or missing Xcode Command Line Tools
  (`xcode-select --install`).
- **`Scripts/install_diarizer.sh` fails, or "Other" never splits into
  "Other 1"/"Other 2" even with a second participant** — this is optional
  and brand new (see step 1b); if you skipped it, that's expected --
  nothing about speaker separation runs unless all three Preferences fields
  are filled in. If you did run it and it failed, send back the exact error
  from the script output. If it built fine and the paths are set in
  Preferences but "Other" still isn't splitting, check Console/the app log
  for a line starting with "Speaker separation for Other" -- it logs
  exactly why it skipped (not configured, model file missing, or the
  sherpa-onnx process itself failed) rather than failing silently. This
  feature only ever adds "Other 1"/"Other 2" labels on top of the existing
  transcript -- if it doesn't work, you're no worse off than before it
  existed, just back to plain "Other".
- **App won't open ("unidentified developer")** — right-click the `.app` →
  **Open** once to bypass Gatekeeper for local (non-notarized) builds.

## Distributing beyond your own Mac (later)

Neither ad-hoc signing nor the self-signed local certificate from step 3
work for handing this to someone else or running it on a second machine —
both are only trusted on the Mac that created them. For that: enroll in the
Apple Developer Program, sign with a Developer ID Application certificate,
and notarize with `xcrun notarytool submit` before distributing the
`.app`/`.dmg`. Sandboxing (App Store distribution) is a larger change — see
the note in `docs/ARCHITECTURE.md`.
