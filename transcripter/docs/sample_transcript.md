# Call Transcript — Aug 14, 2026 at 2:32 PM

- Session ID: `2026-08-14_14-32-10`
- Duration: 4m 12s
- Whisper model: `ggml-base.en.bin`

## Known limitations

- Speaker separation is channel-based (mic vs. system audio), not voice diarization.
- If more than one other participant spoke, all of them appear as "Other" -- their voices are not separated from each other.

## Transcript

**Me** [00:00]: Hey, can you hear me okay?

**Other** [00:02]: Yeah, loud and clear. Can you see my screen?

**Me** [00:05]: Yep, looks good. So I wanted to walk through the Q3 numbers before we send this to the board.

**Other** [00:11]: Sounds good. I pulled the latest export this morning, so it should already reflect the correction we talked about last week.

**Me** [00:19]: Perfect. Let's start with revenue.

**Other** [00:21]: Revenue came in at four point two million, which is about six percent ahead of forecast.

**Me** [00:28]: Nice. What drove the beat?

**Other** [00:30]: Mostly the enterprise renewals that closed early. We'd modeled those for October.

**Me** [00:36]: Got it, that makes sense. Okay, moving to churn.

**Other** [00:40]: Churn's roughly flat quarter over quarter, sitting at two point one percent.

**Me** [00:45]: That's fine for now, but let's flag it as something to watch going into Q4.

**Other** [00:50]: Agreed, I'll add a note in the deck.

**Me** [03:58]: I think that covers everything. I'll send the updated deck around by end of day.

**Other** [04:03]: Sounds great, talk soon.

---

## With speaker separation for "Other" enabled

If local speaker separation is configured (`Scripts/install_diarizer.sh` +
Preferences -- see docs/SETUP.md), a call with more than one other
participant renders like this instead, and the limitations section reflects
that it actually ran:

```
## Known limitations

- Other-channel speakers were separated using local, fully offline acoustic
  voice clustering (DiarizationRunner) -- not the calling app's own
  participant identity, and not verified who's who. This clusters voices
  within a single already-mixed-down audio stream, so it's less reliable
  than a tool with per-participant platform access, especially with
  overlapping speech or similar-sounding voices. "Other 1"/"Other 2"/etc.
  are consistent within this one recording only -- they don't correspond to
  the same person across different calls.
- On a Mac without headphones, ...

## Transcript

**Me** [00:00]: Hey both, thanks for hopping on.

**Other 1** [00:02]: No problem, glad we could make it work.

**Other 2** [00:05]: Yeah, happy to be here.

**Me** [00:08]: So let's start with where we left off last time...
```

A single-other-participant call looks identical either way -- "Other 1" only
shows up once diarization actually distinguishes more than one voice on that
channel; otherwise segments stay plain "Other", same as always.
