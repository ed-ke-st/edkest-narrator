"""Tests for automatic harmony analysis, melody composition and tone preview."""
import sys
import tempfile
import wave
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "engine"))
import melody
import narrator as n
import singing


def _synth_chords(path, chord_roots_quals, bpm=120.0, beats_per_chord=4):
    """Synthesize a clean polyphonic chord backing with a gentle pulse."""
    beat_sec = 60.0 / bpm
    total_beats = len(chord_roots_quals) * beats_per_chord
    total_samples = int(round(total_beats * beat_sec * n.RATE))
    t = np.arange(total_samples, dtype=np.float64) / n.RATE
    audio = np.zeros(total_samples, dtype=np.float64)

    for idx, (root_midi, qual) in enumerate(chord_roots_quals):
        i0 = int(round(idx * beats_per_chord * beat_sec * n.RATE))
        i1 = min(total_samples, int(round((idx + 1) * beats_per_chord * beat_sec * n.RATE)))
        seg_t = t[i0:i1] - t[i0]
        intervals = [0, 3, 7] if qual == "m" else [0, 4, 7]
        # Bass + triad
        freqs = [440.0 * (2.0 ** ((root_midi - 12 - 69) / 12.0))]
        freqs += [440.0 * (2.0 ** ((root_midi + iv - 69) / 12.0)) for iv in intervals]
        block = np.zeros(i1 - i0, dtype=np.float64)
        for f in freqs:
            block += 0.16 * np.sin(2.0 * np.pi * f * seg_t)
        # Quarter-note pulse envelope
        pulse = 0.7 + 0.3 * np.maximum(0.0, np.cos(2.0 * np.pi * seg_t / beat_sec))
        audio[i0:i1] = block * pulse
    n.write_wav(path, [audio.astype(np.float32)])


def test():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        c_maj_track = root / "cmaj.wav"
        # I - vi - IV - V in C major (C4, A3m, F3, G3), repeated twice = 32 beats = 16 s at 120 BPM
        prog = [(60, ""), (57, "m"), (53, ""), (55, "")] * 2
        _synth_chords(c_maj_track, prog, bpm=120.0, beats_per_chord=4)

        lyrics = (
            "Morning light across the floor\n"
            "Open up the quiet door\n"
            "Morning light across the sky\n"
            "Watch the silver clouds go by"
        )
        res = melody.compose_melody({
            "backing": str(c_maj_track),
            "bpm": 120.0,
            "offset": 0.0,
            "text": lyrics,
            "midi": 64,
            "variation": 0,
        })
        assert res["key"] in ("C major", "A minor"), res["key"]
        assert len(res["phrases"]) == 4, len(res["phrases"])
        all_notes = [note for p in res["phrases"] for note in p["notes"]]
        assert len(all_notes) >= 24, len(all_notes)

        pitches = [note["midi"] for note in all_notes]
        distinct = len(set(pitches))
        repeats = sum(1 for a, b in zip(pitches, pitches[1:]) if a == b)
        repeat_ratio = repeats / max(1, len(pitches) - 1)
        assert distinct >= 5, f"Expected varied melody, got {distinct} pitches: {pitches}"
        assert repeat_ratio < 0.35, f"Too many repeated steps ({repeat_ratio:.2f}): {pitches}"
        assert min(pitches) >= 55 and max(pitches) <= 78, pitches

        # Check strong-beat chord tone alignment
        chords = res["chords"]
        strong_total = 0
        strong_on_chord = 0
        for note in all_notes:
            if (note["beat"] % 2.0) < 0.25 or note["beats"] >= 1.0:
                strong_total += 1
                ch = melody._chord_at_beat(chords, note["beat"])
                if (note["midi"] % 12) in ch["tones"]:
                    strong_on_chord += 1
        assert strong_total > 0 and (strong_on_chord / strong_total) >= 0.75, (strong_on_chord, strong_total)

        # Variation produces a different melody while preserving user-edited notes
        existing = res["phrases"]
        existing[0]["notes"][1]["midi"] = 79
        existing[0]["notes"][1]["userEdited"] = True
        res_var = melody.compose_melody({
            "backing": str(c_maj_track),
            "bpm": 120.0,
            "offset": 0.0,
            "text": lyrics,
            "midi": 64,
            "variation": 1,
            "key": "C major",
            "chords": "C Am F G C Am F G",
            "existingPhrases": existing,
        })
        assert res_var["key"] == "C major"
        assert res_var["phrases"][0]["notes"][1]["midi"] == 79
        assert res_var["phrases"][0]["notes"][1].get("userEdited") is True
        var_pitches = [note["midi"] for p in res_var["phrases"] for note in p["notes"]]
        assert var_pitches != pitches, "Try another variation should change unlocked pitches"

        # A valid edited boundary must not overlap the next unlocked note on Try another.
        first, second = existing[0]["notes"][:2]
        first["beats"] += 0.25
        first["userEdited"] = True
        second["beat"] += 0.25
        second["beats"] -= 0.25
        second.pop("userEdited")
        score = dict(bpm=120, offset=0, defaultVoice="default", phrases=existing)
        list(singing.schedule(score, 16 * n.RATE))
        varied = melody.compose_melody({
            "backing": str(c_maj_track), "bpm": 120, "offset": 0, "text": lyrics,
            "variation": 1, "existingPhrases": existing,
        })
        list(singing.schedule({**score, **varied}, 16 * n.RATE))
        changed = varied["phrases"][0]["notes"]
        assert changed[0] == first
        assert changed[1]["beat"] == second["beat"]

        # Explicit #10-style beatGrid compatibility + A minor detection
        a_min_track = root / "amin.wav"
        _synth_chords(a_min_track, [(57, "m"), (53, ""), (60, ""), (55, "")] * 2, bpm=120.0, beats_per_chord=4)
        grid = [i * 0.5 for i in range(33)]
        res_min = melody.compose_melody({
            "backing": str(a_min_track),
            "bpm": 120.0,
            "offset": 0.0,
            "beatGrid": grid,
            "text": "Shadow falls upon the street\nEchoes under quiet feet",
            "midi": 64,
        })
        assert res_min["beatGrid"] == grid
        assert res_min["key"] in ("A minor", "C major"), res_min["key"]

        # Fast tone-over-backing preview renders finite stereo WAV
        preview_wav = root / "preview.wav"
        prev_res = melody.render_melody_preview({
            "backing": str(c_maj_track),
            "bpm": 120.0,
            "offset": 0.0,
            "backingGain": 0.65,
            "phrases": res_var["phrases"],
            "output": str(preview_wav),
        })
        assert preview_wav.is_file() and prev_res["seconds"] > 10.0
        with wave.open(str(preview_wav), "rb") as wf:
            assert wf.getnchannels() == 2 and wf.getframerate() == n.RATE
            samples = np.frombuffer(wf.readframes(wf.getnframes()), dtype="<i2")
            assert len(samples) > 0 and np.max(np.abs(samples)) > 500

    print("Harmony analysis, automatic melody composition and tone preview passed.")


if __name__ == "__main__":
    test()
