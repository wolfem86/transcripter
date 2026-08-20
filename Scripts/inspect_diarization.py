#!/usr/bin/env python3
"""
inspect_diarization.py -- see WHAT each detected speaker cluster actually
said, so you can judge whether sherpa-onnx's speaker separation is doing
something real (distinct clusters really are distinct people) or just
noise (a cluster is really the same person, mis-split), and tune
--clustering.cluster-threshold accordingly.

This exists because a raw cluster COUNT (e.g. "27 speakers detected") tells
you almost nothing on its own -- a two-person call correctly showing 2
clusters and a two-person call incorrectly showing 27 clusters both just
look like "some number of speakers" until you can see what was actually
said in each one. This prints the real transcribed text per cluster so
that judgment call is easy instead of guesswork.

Usage:
  python3 inspect_diarization.py --system-json system.json --diarization-txt diarization_output.txt

  system.json         : whisper.cpp's -oj output for system.wav (the "Other" channel)
  diarization-txt      : sherpa-onnx-offline-speaker-diarization's stdout, saved to a file
                          (see docs/SETUP.md step 1b for the exact command)

No dependencies beyond the Python 3 standard library -- this runs with the
`python3` already on your Mac, nothing to install.
"""
import argparse
import json
import re
from collections import defaultdict


def is_punctuation_only(text: str) -> bool:
    stripped = text.strip()
    if not stripped:
        return False
    return not any(c.isalpha() or c.isdigit() for c in stripped)


def is_non_speech_placeholder(text: str) -> bool:
    is_bracketed = (text.startswith("[") and text.endswith("]")) or (text.startswith("(") and text.endswith(")"))
    return is_bracketed or is_punctuation_only(text)


def normalized(text: str) -> str:
    return "".join(c for c in text.lower() if c.isalnum())


def load_whisper_segments(path):
    """Same filtering WhisperTranscriber.swift applies: drop non-speech
    placeholders ([Music]/[Silence]/etc, and bare-punctuation artifacts),
    then collapse immediate duplicate repeats."""
    raw = json.load(open(path)).get("transcription", [])
    segments = []
    for seg in raw:
        text = seg["text"].strip()
        if not text or is_non_speech_placeholder(text):
            continue
        segments.append({
            "start": seg["offsets"]["from"] / 1000.0,
            "end": seg["offsets"]["to"] / 1000.0,
            "text": text,
        })
    deduped = []
    for seg in segments:
        if deduped and normalized(deduped[-1]["text"]) == normalized(seg["text"]):
            continue
        deduped.append(seg)
    return deduped


LINE_RE = re.compile(r'([\d.]+)\s*--\s*([\d.]+)\s*speaker_(\d+)')


def load_diarized(path):
    out = []
    for line in open(path):
        m = LINE_RE.search(line)
        if m:
            out.append({"start": float(m.group(1)), "end": float(m.group(2)), "speaker_index": int(m.group(3))})
    return out


def rank_by_duration(diarized):
    """Same re-ranking DiarizationRunner.applyLabels does in the app:
    raw sherpa-onnx cluster IDs are arbitrary, so rank them by total
    speaking time (most speech = "Other 1") instead of using them directly."""
    dur_by_raw = defaultdict(float)
    for d in diarized:
        dur_by_raw[d["speaker_index"]] += max(0, d["end"] - d["start"])
    ranked_raw = sorted(dur_by_raw, key=lambda k: -dur_by_raw[k])
    rank_by_raw = {raw: i + 1 for i, raw in enumerate(ranked_raw)}
    return rank_by_raw, dur_by_raw


def assign_cluster(segment, diarized, rank_by_raw):
    best_raw, best_overlap = None, 0.0
    for d in diarized:
        overlap = min(segment["end"], d["end"]) - max(segment["start"], d["start"])
        if overlap > best_overlap:
            best_overlap, best_raw = overlap, d["speaker_index"]
    if best_raw is None:
        return None
    return rank_by_raw[best_raw]


def fmt_ts(seconds):
    total = round(seconds)
    return f"{total // 60:02d}:{total % 60:02d}"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--system-json", required=True, help="whisper.cpp -oj output for system.wav")
    ap.add_argument("--diarization-txt", required=True, help="saved stdout from sherpa-onnx-offline-speaker-diarization")
    args = ap.parse_args()

    segments = load_whisper_segments(args.system_json)
    diarized = load_diarized(args.diarization_txt)

    if not diarized:
        print("No diarized segments parsed from --diarization-txt -- check the file has lines like '12.340 -- 15.670 speaker_00'.")
        return

    rank_by_raw, dur_by_raw = rank_by_duration(diarized)
    total_dur = sum(dur_by_raw.values())
    call_span = max(d["end"] for d in diarized)

    for seg in segments:
        seg["cluster"] = assign_cluster(seg, diarized, rank_by_raw)

    by_cluster = defaultdict(list)
    unassigned = []
    for seg in segments:
        if seg["cluster"] is None:
            unassigned.append(seg)
        else:
            by_cluster[seg["cluster"]].append(seg)

    print("=" * 72)
    print(f"Detected {len(dur_by_raw)} distinct voice cluster(s) across {call_span/60:.1f} min of audio")
    print(f"Total detected speech: {total_dur:.1f}s ({100*total_dur/call_span:.1f}% of the audio span)")
    print("=" * 72)
    print()
    print("Read through each cluster below and ask: does this actually sound")
    print("like one consistent person, distinct from the other clusters? If a")
    print("cluster's lines sound like they belong with a bigger cluster nearby")
    print("in time, the threshold is too low (raise --clustering.cluster-threshold).")
    print("If two real people's lines are showing up merged into one cluster,")
    print("it's too high (lower it).")
    print()

    for rank in range(1, len(dur_by_raw) + 1):
        raw_indices = [raw for raw, r in rank_by_raw.items() if r == rank]
        raw_index = raw_indices[0] if raw_indices else None
        dur = dur_by_raw.get(raw_index, 0.0)
        segs = sorted(by_cluster.get(rank, []), key=lambda s: s["start"])
        print("-" * 72)
        print(f"OTHER {rank}  --  {dur:.1f}s total speech, {len(segs)} transcribed line(s), raw cluster id speaker_{raw_index:02d}")
        print("-" * 72)
        if not segs:
            print("  (no whisper text overlapped this cluster -- likely a very short")
            print("   fragment, e.g. a cough or breath, with nothing transcribable)")
        for seg in segs:
            print(f"  [{fmt_ts(seg['start'])}] {seg['text']}")
        print()

    if unassigned:
        print("-" * 72)
        print(f"UNMATCHED  --  {len(unassigned)} whisper line(s) that didn't overlap any diarized cluster")
        print("-" * 72)
        for seg in unassigned:
            print(f"  [{fmt_ts(seg['start'])}] {seg['text']}")
        print()

    print("=" * 72)
    print("Chronological view, marking every point the label CHANGES")
    print("(useful for spotting mid-sentence flips, which usually mean the")
    print(" threshold is splitting one person into two clusters)")
    print("=" * 72)
    prev_cluster = None
    for seg in segments:
        label = f"Other {seg['cluster']}" if seg["cluster"] else "Other (unmatched)"
        marker = "  <-- SPEAKER CHANGE" if seg["cluster"] != prev_cluster else ""
        print(f"[{fmt_ts(seg['start'])}] {label:14s} {seg['text']}{marker}")
        prev_cluster = seg["cluster"]


if __name__ == "__main__":
    main()
