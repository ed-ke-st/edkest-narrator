"""Check timed vocal rendering, multi-frame traversal, trimming and export."""
import json
import os
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
import narrator as n
import singing


def test_clip_label_lookup():
    assert singing._lookup_clip({" S ": "file"}, "s") == "file"
    assert singing._lookup_clip({"S": "upper", "s": "exact"}, "s") == "exact"
    assert singing._lookup_clip({"s": "file"}, "z") is None


def check_guide_notes(guide):
    pitches = [57, 59, 62, 62, 64, 61, 58, 60, 65, 63] * 2
    t = np.arange(n.RATE // 2) / n.RATE
    rng = np.random.default_rng(9)
    for name, cents, vibrato in [
        ("steady", 0, 0), ("vibrato", 0, 50), ("sharp", 45, 20),
        ("flat", -40, 15), ("legato", 0, 50), ("breathy", 0, 50),
    ]:
        midi = np.repeat(pitches, len(t)) + (cents + vibrato * np.sin(2*np.pi*6*np.tile(t, len(pitches)))) / 100
        phase = np.cumsum(440 * 2**((midi-69)/12)) * (2*np.pi/n.RATE)
        audio = .2 * np.sin(phase)
        if name == "breathy":
            audio += rng.normal(0, .035, len(audio))
        for i in range(1, len(pitches)):
            if name != "legato" or pitches[i] == pitches[i-1]:
                start = i * len(t)
                audio[start:start+n.RATE//20] *= .12
        n.write_wav(guide, [audio])
        result = singing.detect_melody(guide, 120, 0)
        notes = result["phrases"][0]["notes"]
        assert [note["midi"] for note in notes] == pitches, (name, notes)
        assert all(abs(note["beat"] - i) <= .24 for i, note in enumerate(notes)), name
        assert abs(result["tuningCents"] - cents) <= 8, (name, result["tuningCents"])


def check_drifting_grid():
    audio = np.zeros(120*n.RATE, dtype=np.float32)
    clicks = np.cumsum(np.linspace(.49, .51, 240))
    for click in clicks:
        start = round(click*n.RATE)
        audio[start:start+100] = .8
    _, tracked = singing.backing_grid(audio)
    assert tracked[-1] > 119
    assert np.min(abs(clicks - tracked[-1])) < .05
    # Import uses the suggested trim and a rounded offset, unlike Update tempo.
    result = singing.analyze_audio(audio, "backing")
    imported = result["start"] + result["offset"] + np.array(result["beatGrid"])
    assert np.max(np.abs(imported - clicks[:len(imported)])) < .002

    grid = np.cumsum(np.r_[0, np.linspace(.48, .57, 240)]).tolist()
    score = dict(bpm=120, offset=.25, seconds=130, beatGrid=grid, defaultVoice="v",
                 phrases=[dict(notes=[dict(beat=230.5, beats=1, midi=60, lyric="ah")])])
    timeline = singing.BeatTimeline(score)
    for beat in [-1, 0, .25, 117.75, 240, 241.5]:
        assert abs(timeline.beat(timeline.seconds(beat)) - beat) < 1e-9
    expected = round((.25 + (grid[230] + grid[231])/2)*n.RATE)
    assert next(singing.schedule(score, 130*n.RATE))[0] == expected
    singing.fit_timing(score)
    assert next(singing.schedule(score, 130*n.RATE))[0] == expected
    assert singing.BeatTimeline(dict(bpm=120)).seconds(230.5) == 115.25
    half = singing.fit_timing(dict(score, tempoFactor=.5))
    assert half["bpm"] == 60 and half["beatGrid"] == grid[::2]
    double = singing.fit_timing(dict(score, tempoFactor=2))
    assert double["bpm"] == 240 and double["beatGrid"][::2] == grid
    assert singing.fit_timing(dict(score, beatGrid=[], tempoFactor=2))["beatGrid"] == []


def test():
    check_drifting_grid()
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        clock = np.arange(n.RATE // 2) / n.RATE
        n.write_wav(root / "a.wav", [.2 * np.sin(2*np.pi*200*clock)])
        n.write_wav(root / "b.wav", [.2 * np.sin(2*np.pi*160*clock + .5)])
        clicks = np.zeros(3*n.RATE)
        clicks[::n.RATE//2] = .5
        backing = root / "clicks.wav"
        n.write_wav(backing, [clicks])
        note = dict(beat=0, beats=1, midi=60, lyric="ah")
        score = dict(bpm=120, offset=.25, defaultVoice="a",
                     voices={"a": {"ah": "a.wav"}, "b": {"ah": "b.wav"}},
                     phrases=[dict(notes=[note]), dict(voice="b", notes=[dict(note, beat=2)])])
        path = root / "score.json"
        path.write_text(json.dumps(score))
        out = root / "take"
        singing.render(path, backing, out)
        stem = n.read_wav(out / "Vocal.wav")
        assert len(stem) == len(clicks)
        assert not stem[:6000].any() and not stem[18000:30000].any() and not stem[42000:].any()
        assert not np.array_equal(stem[6000:18000], stem[30000:42000])
        for start in [6000, 30000]:
            section = stem[start+3000:start+9000]
            period = round(n.RATE / 261.626)
            assert np.corrcoef(section[:-period], section[period:])[0, 1] > .98
        with wave.open(str(out / "Mix.wav")) as mix:
            assert mix.getnframes() == len(stem) and mix.getnchannels() == 2
            audio = np.frombuffer(mix.readframes(len(stem)), "<i2").reshape(-1, 2)
            assert audio[0, 0] > 0 and not audio[1:6000].any()
            assert np.max(np.abs(audio.astype(float))) < 32767

        n.write_wav(root / "silent.wav", [np.zeros(n.RATE//2)])
        broken = dict(score, voices={"a": {"ah": "silent.wav"}})
        try:
            singing.render_score(broken, root, backing, root / "bad-vowel")
        except ValueError as exc:
            assert "ah" in str(exc) and "0.25 seconds" in str(exc), exc
        else:
            raise AssertionError("Silent syllable accepted")

        # Regions are unlabeled silence-delimited suggestions, not forced alignment.
        audio = np.concatenate([np.zeros(n.RATE//5), .2*np.sin(2*np.pi*200*clock),
                                np.zeros(n.RATE//5), .2*np.sin(2*np.pi*200*clock)])
        regions = singing.suggest_clip_regions(audio)["regions"]
        assert len(regions) == 2 and regions[0]["start"] < .2 < regions[0]["end"]
        assert regions[0]["end"] < regions[1]["start"] and set(regions[0]) == {"start", "end"}
        try:
            singing.suggest_clip_regions(np.zeros(n.RATE))
        except ValueError:
            pass
        else:
            raise AssertionError("Silence must not produce candidates")

        # Overlap rejection
        score["phrases"][1]["notes"][0]["beat"] = .5
        path.write_text(json.dumps(score))
        try:
            singing.render(path, backing, root / "invalid")
        except ValueError as exc:
            assert "non-overlapping" in str(exc)
        else:
            raise AssertionError("Overlapping notes must be rejected")
        assert not list((root / "invalid").glob("*.wav"))
        score.update(seconds=1.1)
        score["phrases"][1]["notes"][0]["beats"] = 48
        singing.fit_timing(score)
        fixed = list(singing.schedule(score, round(1.1*n.RATE)))
        assert fixed[0][1] <= fixed[1][0] and fixed[1][1] <= 1.1*n.RATE
        assert fixed[1][2:] == (60, "b", "ah")
        singing.fit_timing(dict(score, seconds=.45))
        assert list(singing.schedule(score, 10800))[-1][1] == 10800
        try:
            singing.fit_timing(dict(score, seconds=.3))
        except ValueError as exc:
            assert "shorten the lyrics" in str(exc)
        else:
            raise AssertionError("Impossible trim accepted")

        guide = root / "guide.wav"
        segment = np.arange(n.RATE//2) / n.RATE
        n.write_wav(guide, [np.concatenate([.2*np.sin(2*np.pi*220*segment), np.zeros(n.RATE//4), .2*np.sin(2*np.pi*330*segment)])])
        detected = singing.detect_melody(guide, 120, 0)["phrases"][0]["notes"]
        assert len(detected) == 2 and [x["midi"] for x in detected] == [57, 64], detected
        assert detected[1]["beat"] > detected[0]["beat"] + detected[0]["beats"]

        check_guide_notes(guide)

        # Transient negative-autocorrelation prefix regression test
        prefix = 0.005 * np.sin(2 * np.pi * 300 * np.arange(1200) / n.RATE)
        prefix[500:540] += 0.5
        transient_and_vowel = np.concatenate([prefix, 0.2 * np.sin(2 * np.pi * 200 * clock)])
        sung = singing.sing_syllable(transient_and_vowel, n.RATE // 2, 60)
        assert len(sung) == n.RATE // 2 and np.isfinite(sung).all() and sung.any()

        # Soft onset pitch glide between consecutive notes settles onto target pitch
        glided = singing.sing_syllable(0.2 * np.sin(2 * np.pi * 200 * clock), n.RATE // 2, 64, prev_midi=57)
        assert len(glided) == n.RATE // 2 and np.isfinite(glided).all() and glided.any()
        assert not np.allclose(glided[:1000], singing.sing_syllable(0.2 * np.sin(2 * np.pi * 200 * clock), n.RATE // 2, 64)[:1000])
        mid = glided[5000:10000]
        target_period = round(n.RATE / (440.0 * 2.0 ** ((64 - 69) / 12.0)))
        assert np.corrcoef(mid[:-target_period], mid[target_period:])[0, 1] > .97

        for ratio in (1.5, 3, 5, 10):
            marks = [singing._mark_index(t, 70, ratio) for t in np.linspace(0, 1, 200)]
            assert marks == sorted(marks) and marks[0] == 0 and marks[-1] == 69

        # Louder unvoiced noise must not hide a quieter voiced syllable.
        rng = np.random.default_rng(42)
        noise = rng.normal(0, 0.3, n.RATE//2)
        vowel = .04*np.sin(2*np.pi*200*np.arange(n.RATE//2)/n.RATE)
        sample = np.concatenate([noise, np.zeros(n.RATE//5), vowel])
        voiced = singing.sing_syllable(sample, n.RATE//2, 60)
        assert len(voiced) == n.RATE//2 and np.isfinite(voiced).all() and np.max(np.abs(voiced)) > .01

        # Multi-frame vowel traversal: amplitude-modulated vowel should not loop one frozen cycle
        mod = 0.6 + 0.4 * np.sin(2 * np.pi * 3.0 * clock)
        vowel_mod = 0.22 * mod * (np.sin(2 * np.pi * 200 * clock) + 0.4 * np.sin(2 * np.pi * 400 * clock))
        long_sung = singing.sing_syllable(vowel_mod, int(0.8 * n.RATE), 60)
        assert len(long_sung) == int(0.8 * n.RATE) and np.isfinite(long_sung).all()
        first_half_rms = float(np.sqrt(np.mean(long_sung[2000:8000] ** 2)))
        second_half_rms = float(np.sqrt(np.mean(long_sung[8000:14000] ** 2)))
        assert abs(first_half_rms - second_half_rms) > 0.005

        # Trimmed clip object and trimmed backing track via render_score
        padded_clip = np.concatenate([np.zeros(4800), 0.2 * np.sin(2 * np.pi * 200 * clock), np.zeros(4800)])
        advice = singing.analyze_audio(padded_clip, "clip")
        assert advice["midi"] == 55 and abs(advice["hz"]-200) < 1
        assert .15 < advice["start"] < .2 and .7 < advice["end"] < .75
        assert not advice["clipping"]
        padded_clip[5000] = 1
        assert singing.analyze_audio(padded_clip, "clip")["clipping"]
        for bpm in (90, 120, 128, 175):
            pulse = np.zeros(16*n.RATE)
            pulse[np.arange(.23*n.RATE, len(pulse), 60*n.RATE/bpm).astype(int)] = .5
            timing = singing.analyze_audio(pulse, "backing")
            assert abs(timing["bpm"] - bpm) < .3
            assert abs(timing["start"] + timing["offset"] - .23) < .015
        assert "bpm" not in singing.analyze_audio(np.tile(np.sin(2*np.pi*200*clock), 6), "backing")
        n.write_wav(root/"pulse.wav", [pulse])
        plan = dict(matchBacking=True, backing=str(root/"pulse.wav"), backingStart=.1,
                    seconds=15, bpm=120, offset=0, defaultVoice="a",
                    phrases=[dict(voice=singer, notes=[dict(beat=2, beats=1, midi=60, lyric="la")
                                                       for _ in range(8)]) for singer in ("a", "b")])
        aligned = singing.fit_timing(plan)
        events = list(singing.schedule(dict(plan, **aligned), 15*n.RATE))
        assert abs(aligned["bpm"]-175) < .3
        assert len(events)==16 and events[0][3]=="a" and events[-1][3]=="b"
        assert abs(events[0][0]/n.RATE-1)<.2 and 14 < events[-1][1]/n.RATE <= 15
        assert events[8][0] > events[7][1]
        gaps = [[.1, 2.], [6.2, 7.5], [7., 8.], [13., 15.1]]
        protected = singing.fit_timing(dict(plan, instrumentals=gaps))
        events = list(singing.schedule(dict(plan, **protected), 15*n.RATE))
        assert len(events) == 16
        for start, end, *_ in events:
            assert all(end/n.RATE+.1 <= a or start/n.RATE+.1 >= b for a,b in gaps)
        for bad in ([[0, 16]], [[3, 1]]):
            with np.testing.assert_raises(ValueError):
                singing.fit_timing(dict(plan, instrumentals=bad))
        quiet = np.tile(np.array([.1, -.1]), 20*n.RATE)
        quiet[:8*n.RATE] *= .1
        quiet[16*n.RATE:20*n.RATE] *= .1
        assert singing.suggest_instrumentals(quiet, np.arange(41)) == [[0, 8], [16, 20]]
        with np.testing.assert_raises(ValueError):
            singing.backing_grid(np.zeros(10*n.RATE))
        fitted = singing.fit_lyrics("New day\nсве-т", [dict(voice="a", notes=[note])], 65)
        assert fitted["phrases"][0]["voice"] == "a"
        assert [x["lyric"] for p in fitted["phrases"] for x in p["notes"]] == ["New", "day", "све", "т"]
        assert fitted["phrases"][0]["notes"][0]["midi"] == 60
        assert fitted["phrases"][1]["notes"][1]["midi"] == 65
        assert note["lyric"] == "ah"
        pieces = singing.fit_lyrics("beautiful hel-lo", [], 60)["phrases"][0]["notes"]
        assert [p["lyric"] for p in pieces] == ["beau", "ti", "ful", "hel", "lo"]
        assert singing.fit_lyrics("can't", [], 60)["phrases"][0]["notes"][0]["lyric"] == "can't"
        padded_clip[5000] = 0.2 * np.sin(2 * np.pi * 200 * clock[200])
        n.write_wav(root / "padded.wav", [padded_clip])
        trim_score = dict(
            bpm=120, offset=0.0, backingStart=0.5, backingEnd=2.5, backingGain=0.6, vocalGain=0.9,
            defaultVoice="a",
            voices={"a": {"ah": {"file": "padded.wav", "start": 0.2, "end": 0.7}}},
            phrases=[dict(notes=[dict(beat=0, beats=1, midi=60, lyric="ah")])],
        )
        res = singing.render_score(trim_score, root, backing, root / "trimmed")
        assert abs(res["seconds"] - 2.0) < 0.05
        assert Path(res["vocal"]).is_file() and Path(res["mix"]).is_file()

        # Singing cancellation removes incomplete take folder and leaves no WAVs
        cancel_dir = root / "cancelled_take"
        try:
            singing.render_score(trim_score, root, backing, cancel_dir, cancel_check=lambda: True)
        except singing.Cancelled:
            pass
        else:
            raise AssertionError("Expected singing.Cancelled")
        assert not cancel_dir.exists()

        # Retry an empty model response, while preserving unrelated errors.
        class EmptyThenVoice:
            model = object()
            calls = 0
            def __call__(self, *args):
                self.calls += 1
                if self.calls == 1: raise ValueError("The model returned no audio.")
                return .2*np.sin(2*np.pi*200*clock)
        retry_reader = EmptyThenVoice()
        n.ROOT, n.CACHE = root, root / "retry-cache"
        n.CACHE.mkdir(exist_ok=True)
        retry_audio = singing.spoken_lyric(retry_reader, {"audio": str(root/"a.wav"), "text": "reference"}, "test", root)
        assert retry_reader.calls == 2 and len(retry_audio) > 0

        try:
            singing.clean_clip_audio(np.ones(n.RATE//2))
            raise AssertionError("Clipped recording accepted")
        except ValueError as exc:
            assert "clipped" in str(exc)

        # A typed lyric must request its own audio and reuse it on subsequent renders.
        n.ROOT, n.CACHE = root, root / "cache"
        class Reader:
            model = object()
            calls = []

            def __call__(self, language, lyric, seed):
                self.calls.append((language, lyric))
                return .2*np.sin(2*np.pi*200*clock)

        reader = Reader()
        typed = dict(bpm=120, defaultVoice="a", references={"a": {"audio": str(root/"a.wav"), "text": "ah"}})
        typed.update(singing.fit_lyrics("light свет", [], 60))
        for take in ("first", "repeat"):
            singing.render_score(typed, root, backing, root / take, reader=reader)
        assert reader.calls == [("en", "light"), ("ru", "свет")]
        class Empty(Reader):
            calls = 0
            def __call__(self, *args):
                self.calls += 1
                raise ValueError("The model returned no audio.")
        empty = Empty()
        repairs = []
        recovery = dict(typed, phrases=[dict(notes=[dict(note, beat=i, beats=1, lyric="I") for i in range(2)])])
        result = singing.render_score(recovery, root, backing, root/"recovered", reader=empty,
            request_clip=lambda data: repairs.append(data) or root/"a.wav")
        assert empty.calls == 2 and len(repairs) == 1 and repairs[0]["voice"] == "a"
        assert result["noteSources"] == ["clip", "clip"]
        assert "sah" in singing.recording_hint("s")

        # Desktop line protocol keeps the worker alive until a clip is supplied.
        with subprocess.Popen([sys.executable, "-u", singing.__file__, "--interactive"],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
            payload = dict(score=dict(recovery, references={}), backing=str(backing), output=str(root/"ipc"))
            proc.stdin.write(json.dumps(payload)+"\n")
            proc.stdin.flush()
            prompt = json.loads(proc.stdout.readline())
            assert prompt["event"] == "needClip" and prompt["lyric"] == "I"
            reply = dict(token=prompt["token"], path=str(root/"b.wav"))
            answer, _ = proc.communicate(json.dumps(reply)+"\n", timeout=15)
            assert proc.returncode == 0 and json.loads(answer)["noteSources"] == ["clip", "clip"]
        assert (root/"first"/"Vocal.wav").read_bytes() == (root/"repeat"/"Vocal.wav").read_bytes()

        # Same-singer notes overlap only at touching boundaries. Preserve trailing silence.
        joined = n.read_wav(root/"first"/"Vocal.wav")
        assert np.std(joined[11950:12050]) > .01
        assert not joined[24000:].any()
        switched = dict(score, bpm=120, offset=0, phrases=[
            dict(notes=[note]), dict(voice="b", notes=[dict(note, beat=1)])],
            voices={"a": {"ah": "a.wav"}, "b": {"ah": "b.wav"}})
        singing.render_score(switched, root, backing, root/"switch")
        boundary = n.read_wav(root/"switch"/"Vocal.wav")
        assert not boundary[11999:12001].any()

        # Only a matching singer profile changes the center of a long generated vowel.
        donor = .2*np.sin(2*np.pi*200*clock) + .05*np.sin(2*np.pi*400*clock)
        n.write_wav(root/"held.wav", [np.tile(donor, 2)])
        _, info = singing.clean_clip_audio(np.tile(donor, 2))
        assert info["voicedSeconds"] > .8
        profile = {"sustain-ah": "held.wav"}
        long_note = dict(typed, phrases=[dict(notes=[dict(note, lyric="light", beats=3)])])
        stems = []
        for label, enabled, singer in [("dry", False, "a"), ("other", True, "b"), ("blend", True, "a")]:
            request = dict(long_note, voices={singer: profile}, useSungVowels=enabled)
            singing.render_score(request, root, backing, root/label, reader=reader)
            stems.append(n.read_wav(root/label/"Vocal.wav"))
        assert np.array_equal(stems[0], stems[1])
        assert np.std(stems[0][14000:22000]-stems[2][14000:22000]) > .001
        assert not stems[2][36000:].any()
        assert np.max(abs(stems[2])) <= .281

        class PhraseReader(Reader):
            calls = []
            def __call__(self, language, lyric, seed):
                self.calls.append(lyric)
                return audio

        voice_reader = PhraseReader()
        audio = np.concatenate([.2*np.sin(2*np.pi*f*clock) if f else np.zeros_like(clock)
                                for f in (210, 0, 250)])
        assert len(singing.phrase_parts(audio, 2)) == 2
        assert not singing.phrase_parts(audio[:len(clock)], 2)
        contextual = dict(typed, phraseText="New day", **singing.fit_lyrics("New day", []))
        singing.render_score(contextual, root, backing, root/"phrase", reader=voice_reader)
        assert voice_reader.calls == ["New day"], voice_reader.calls
        contextual["voices"] = {"a": {"New": "a.wav"}}
        assert set(singing.phrase_samples(contextual, voice_reader, root)) == {1}
        assert set(singing.phrase_samples(dict(contextual, phraseVoices=["a"]), voice_reader, root)) == {0, 1}
        assert set(singing.phrase_samples(dict(contextual, phraseVoices=["b"]), voice_reader, root)) == {1}
        contextual["phrases"][0]["notes"][0]["lyric"] = "changed"
        assert not singing.phrase_samples(contextual, voice_reader, root)

        # Matching lyrics must work with no TTS model or cached synthesis.
        n.write_wav(root/"performance.wav", [audio])
        recorded = {"audio": str(root/"performance.wav"), "text": "NEW day!"}
        for index, text in enumerate(("New day", "New\nday")):
            direct = dict(typed, references={"a": recorded}, phraseText=text, **singing.fit_lyrics(text, []))
            assert set(singing.phrase_samples(direct, None, root)) == {0, 1}
            singing.render_score(direct, root, backing, root/f"direct-{index}", reader=object())
        direct["references"]["b"] = typed["references"]["a"]
        direct["phrases"][1]["voice"] = "b"
        assert not singing.phrase_samples(direct, None, root)
        assert not singing.recorded_parts(recorded, "New way", 2, root)
        separated = np.concatenate([audio[:5000], np.zeros(2*n.RATE), audio[-12000:]])
        n.write_wav(root/"performance.wav", [separated])
        parts = singing.recorded_parts(recorded, "New day", 2, root)
        assert len(parts) == 2 and len(parts[0]) < len(parts[1]) < n.RATE
        assert not list(root.glob("performance-*.wav"))

        # Connected-speech alignment: 7 seamless syllables with zero silence gaps
        seven_labels = ["I", "walked", "home", "in", "the", "soft", "light"]
        seven_text = " ".join(seven_labels)
        seven_durs = [0.18, 0.36, 0.30, 0.16, 0.15, 0.34, 0.34]
        seven_f0s = [190, 220, 175, 210, 200, 185, 235]
        seven_segs = []
        for idx_s, (dur, f0) in enumerate(zip(seven_durs, seven_f0s)):
            t = np.arange(int(dur * n.RATE)) / n.RATE
            # Distinct spectral timbre per syllable + gentle envelope (still no silence!)
            h2 = 0.45 if idx_s % 2 == 0 else 0.15
            h3 = 0.30 if idx_s % 3 == 0 else 0.08
            env = 0.72 + 0.28 * np.sin(np.pi * t / dur)
            seg = 0.22 * env * (np.sin(2*np.pi*f0*t) + h2*np.sin(2*np.pi*2*f0*t) + h3*np.sin(2*np.pi*3*f0*t))
            seven_segs.append(seg)
        continuous = np.concatenate(seven_segs)
        n.write_wav(root / "seven.wav", [continuous])
        seven_ref = {"audio": str(root / "seven.wav"), "text": seven_text}
        seven_parts = singing.recorded_parts(seven_ref, seven_text, seven_labels, root)
        assert len(seven_parts) == 7, f"Expected 7 aligned syllables, got {len(seven_parts)}"
        seven_score = dict(bpm=150, offset=0.0, defaultVoice="a", references={"a": seven_ref},
                           phraseText=seven_text, **singing.fit_lyrics(seven_text, []))
        # Give enough backing duration for 7 notes at 150 BPM (0.4s/beat -> 2.8s)
        long_backing = root / "long_clicks.wav"
        n.write_wav(long_backing, [np.zeros(4 * n.RATE)])
        seven_res = singing.render_score(seven_score, root, long_backing, root / "seven-take", reader=object())
        assert seven_res["noteSources"] == ["recording"] * 7, seven_res["noteSources"]

        # Uniform-signal honesty guard: flat steady sine wave must not be split into fake syllables
        flat_tone = 0.2 * np.sin(2 * np.pi * 200 * np.arange(n.RATE) / n.RATE)
        assert singing.align_syllables(flat_tone, ["a", "b", "c"]) == []

        # Mixed noteSources reporting: recording, clip, tts-phrase, tts-word
        mixed_notes = singing.fit_lyrics("New day\nlight\nred sky\nzoo", [], 60)
        mixed_score = dict(
            bpm=180, offset=0.0, defaultVoice="a",
            voices={"a": {"light": "a.wav"}},
            references={
                "a": {"audio": str(root / "performance.wav"), "text": "New day"},
                "b": {"audio": str(root / "a.wav"), "text": "other"},
            },
            phraseText="New day\nlight\nred sky\nzoo",
            phrases=[
                dict(voice="a", notes=mixed_notes["phrases"][0]["notes"]),
                dict(voice="a", notes=mixed_notes["phrases"][1]["notes"]),
                dict(voice="b", notes=mixed_notes["phrases"][2]["notes"]),
                dict(voice="b", notes=mixed_notes["phrases"][3]["notes"]),
            ],
        )
        # Use a fresh reader that returns the separable 2-syllable `audio` for "red sky"
        class MixedReader(Reader):
            calls = []
            def __call__(self, language, lyric, seed):
                self.calls.append(lyric)
                return audio if " " in lyric else .2*np.sin(2*np.pi*200*clock)
        mixed_res = singing.render_score(mixed_score, root, long_backing, root / "mixed-src", reader=MixedReader())
        assert mixed_res["noteSources"] == ["recording", "recording", "clip", "tts-phrase", "tts-phrase", "tts-word"], mixed_res["noteSources"]

        # --align-regions CLI mode
        ap = subprocess.run(
            [sys.executable, str(Path(__file__).resolve().parents[1] / "engine" / "singing.py"), "--align-regions"],
            input=json.dumps({"source": str(root / "seven.wav"), "text": seven_text}),
            text=True, capture_output=True, check=True,
        )
        aligned_cli = json.loads(ap.stdout.strip().splitlines()[-1])
        assert len(aligned_cli["regions"]) == 7
        assert [r["lyric"] for r in aligned_cli["regions"]] == seven_labels

        # --stdin and --export CLI modes (WAV and MP3)
        stdin_out = root / "stdin_take"
        proc = subprocess.run(
            [sys.executable, str(Path(__file__).resolve().parents[1] / "engine" / "singing.py"), "--stdin"],
            input=json.dumps({"score": trim_score, "baseDir": str(root), "backing": str(backing), "output": str(stdin_out)}),
            text=True, capture_output=True, check=True,
        )
        parsed = json.loads(proc.stdout.strip().splitlines()[-1])
        assert Path(parsed["mix"]).is_file()

        for ext in ("wav", "mp3"):
            dest = root / f"exported.{ext}"
            ep = subprocess.run(
                [sys.executable, str(Path(__file__).resolve().parents[1] / "engine" / "singing.py"), "--export"],
                input=json.dumps({"source": parsed["mix"], "dest": str(dest), "title": "Test", "author": "QA"}),
                text=True, capture_output=True, check=True,
            )
            assert json.loads(ep.stdout.strip().splitlines()[-1])["file"] == str(dest)
            assert dest.stat().st_size > 1000

        # --refine-seedvc mock subprocess tests (44.1 kHz IEEE float32 WAV output)
        mock_vc = root / "mock_seedvc"
        mock_vc.mkdir()
        (mock_vc / "checkpoints" / "hf_cache").mkdir(parents=True)
        mock_args_file = root / "mock_seedvc_args.json"
        mock_inf = mock_vc / "inference.py"
        mock_inf.write_text(
            "import argparse, json, math, os, struct, sys, time\n"
            "from pathlib import Path\n"
            "p = argparse.ArgumentParser()\n"
            "for a in ('--source','--target','--output','--f0-condition','--diffusion-steps','--inference-cfg-rate','--length-adjust','--semi-tone-shift','--auto-f0-adjust'):\n"
            "    p.add_argument(a)\n"
            "args = p.parse_args()\n"
            f"Path({str(mock_args_file)!r}).write_text(json.dumps(dict(vars(args), env_cache=os.environ.get('HF_HUB_CACHE'), env_offline=os.environ.get('HF_HUB_OFFLINE'), env_tf_offline=os.environ.get('TRANSFORMERS_OFFLINE'))))\n"
            "if os.environ.get('MOCK_SEEDVC_SLEEP'):\n"
            "    time.sleep(30)\n"
            "sr = 44100\n"
            "frames = sr // 2\n"
            "samples = [0.4 * math.sin(2.0 * math.pi * 440.0 * i / sr) for i in range(frames)]\n"
            "pcm = struct.pack(f'<{frames}f', *samples)\n"
            "header = struct.pack('<4sI4s4sIHHIIHH4sI', b'RIFF', 36 + len(pcm), b'WAVE', b'fmt ', 16, 3, 1, sr, sr * 4, 4, 32, b'data', len(pcm))\n"
            "out = Path(args.output) / 'vc_out.wav'\n"
            "out.write_bytes(header + pcm)\n"
        )
        vc_take = root / "vc_take"
        vc_res = singing.refine_with_seedvc(
            source_vocal=parsed["vocal"],
            target_voice=root / "a.wav",
            backing=backing,
            output=vc_take,
            seedvc_python=sys.executable,
            seedvc_dir=mock_vc,
            steps=35,
            semi_tone_shift=-2,
            cfg_rate=0.7,
            offline=True,
        )
        assert vc_res["refined"] is True
        assert Path(vc_res["vocal"]).is_file() and Path(vc_res["mix"]).is_file()
        recorded = json.loads(mock_args_file.read_text())
        assert recorded["f0_condition"] == "True"
        assert recorded["diffusion_steps"] == "35"
        assert recorded["semi_tone_shift"] == "-2"
        assert recorded["env_cache"] == str((mock_vc / "checkpoints" / "hf_cache").resolve())
        assert recorded["env_offline"] == "1" and recorded["env_tf_offline"] == "1"
        with wave.open(vc_res["vocal"], "rb") as wv:
            assert wv.getframerate() == n.RATE and wv.getnchannels() == 1
        with wave.open(vc_res["mix"], "rb") as wm:
            assert wm.getframerate() == n.RATE and wm.getnchannels() == 2

        # Cancellation kills sleeping mock Seed-VC and cleans up empty output dir
        cancel_dir = root / "vc_cancel"
        os.environ["MOCK_SEEDVC_SLEEP"] = "1"
        try:
            checks = {"n": 0}
            def cancel_soon():
                checks["n"] += 1
                return checks["n"] >= 3
            try:
                singing.refine_with_seedvc(
                    parsed["vocal"], root / "a.wav", backing, cancel_dir,
                    sys.executable, mock_vc, cancel_check=cancel_soon,
                )
                raise AssertionError("Expected Cancelled")
            except singing.Cancelled:
                pass
            assert not cancel_dir.exists()
        finally:
            os.environ.pop("MOCK_SEEDVC_SLEEP", None)

        # Invalid paths and parameters are rejected clearly
        for bad_kwargs in (
            dict(seedvc_dir=root / "nonexistent"),
            dict(steps=2),
            dict(semi_tone_shift=20),
            dict(cfg_rate=1.5),
        ):
            kw = dict(source_vocal=parsed["vocal"], target_voice=root / "a.wav", backing=backing,
                      output=root / "vc_bad", seedvc_python=sys.executable, seedvc_dir=mock_vc)
            kw.update(bad_kwargs)
            try:
                singing.refine_with_seedvc(**kw)
                raise AssertionError(f"Expected ValueError for {bad_kwargs}")
            except ValueError:
                pass

        empty_audio = root / "empty.wav"
        n.write_wav(empty_audio, [np.zeros(100)])
        for source, target, label in ((empty_audio, root/"a.wav", "Vocal"),
                                      (parsed["vocal"], empty_audio, "Voice reference")):
            try:
                singing.refine_with_seedvc(source, target, backing, root/"vc_empty", sys.executable, mock_vc)
                raise AssertionError("Expected empty audio rejection")
            except ValueError as exc:
                assert label in str(exc) and "too short" in str(exc), exc

        # Older Seed-VC: a long vocal is converted in sections and joined on the original timing.
        echo = root / "echo_seedvc"
        echo.mkdir()
        log = root / "echo_log.jsonl"
        (echo / "inference.py").write_text(
            "import argparse, json, shutil, sys, wave\n"
            "# sr * 30 - source_audio.size(-1)\n"
            f"log = {str(log)!r}\n"
            "def load_models(args):\n"
            "    open(log, 'a').write('\"load\"\\n'); return 1\n"
            "def main(args):\n"
            "    load_models(args)\n"
            "    w = wave.open(args.source); seconds = w.getnframes() / w.getframerate(); w.close()\n"
            "    open(log, 'a').write(json.dumps([seconds, args.auto_f0_adjust]) + '\\n')\n"
            "    shutil.copy(args.source, args.output + '/out.wav')\n")
        rate = singing.n.RATE
        t = np.arange(rate * 70) / rate
        tone = (0.3 * np.sin(2 * np.pi * 220 * t)).astype(np.float32)
        tone[rate * 17:rate * 18] = 0
        long_tone = root / "long_tone.wav"
        singing.n.write_wav(long_tone, [tone])
        long_res = singing.refine_with_seedvc(long_tone, root/"a.wav", long_tone, root/"vc_long", sys.executable, echo)
        lines = [json.loads(line) for line in log.read_text().splitlines()]
        calls = [line for line in lines if line != "load"]
        assert lines.count("load") == 1, lines
        assert len(calls) >= 4 and all(sec <= 20 and auto is False for sec, auto in calls), calls
        stitched = singing.n.read_wav(Path(long_res["vocal"]))
        source = singing.n.read_wav(long_tone)
        assert len(stitched) == len(source) and float(np.max(np.abs(stitched - source))) < 0.01

        # --refine-seedvc CLI stdin mode
        cli_vc_out = root / "vc_cli"
        rp = subprocess.run(
            [sys.executable, str(Path(__file__).resolve().parents[1] / "engine" / "singing.py"), "--refine-seedvc"],
            input=json.dumps({
                "sourceVocal": parsed["vocal"],
                "targetVoice": str(root / "a.wav"),
                "backing": str(backing),
                "output": str(cli_vc_out),
                "seedvcPython": sys.executable,
                "seedvcDir": str(mock_vc),
                "steps": 35,
                "semiToneShift": 0,
            }),
            text=True, capture_output=True, check=True,
        )
        cli_vc = json.loads(rp.stdout.strip().splitlines()[-1])
        assert cli_vc["refined"] is True and Path(cli_vc["mix"]).is_file()

        # Word-aware phrase alignment: 2-syllable word + pause + 1 long syllable word
        # Equal-spacing phrase_parts would mis-cut the pause/word lengths; word-aware split keeps exact slices.
        t_s1 = np.arange(int(0.22 * n.RATE)) / n.RATE
        t_s2 = np.arange(int(0.26 * n.RATE)) / n.RATE
        t_w2 = np.arange(int(0.75 * n.RATE)) / n.RATE
        w1 = np.concatenate([
            0.22 * (np.sin(2 * np.pi * 185 * t_s1) + 0.5 * np.sin(2 * np.pi * 370 * t_s1)),
            0.22 * (np.sin(2 * np.pi * 240 * t_s2) + 0.1 * np.sin(2 * np.pi * 720 * t_s2)),
        ])
        w2 = 0.22 * np.sin(2 * np.pi * 200 * t_w2)
        uneven_phrase = np.concatenate([w1, np.zeros(int(0.25 * n.RATE)), w2])
        n.write_wav(root / "uneven.wav", [uneven_phrase])
        uneven_ref = {"audio": str(root / "uneven.wav"), "text": "hello light"}
        uneven_parts = singing.recorded_parts(uneven_ref, "hello light", ["hel", "lo", "light"], root, word_syllables=[["hel", "lo"], ["light"]])
        assert len(uneven_parts) == 3, f"Expected 3 word-aware slices, got {len(uneven_parts)}"
        # The last slice ("light") must be substantially longer than the first two ("hel", "lo")
        assert len(uneven_parts[2]) > len(uneven_parts[0]) * 1.8

        # Leading click/silence RMS envelope trim in sing_syllable keeps vowel onset tight
        click_prefix = np.zeros(int(0.18 * n.RATE))
        click_prefix[200] = 0.9  # single-sample stray click before silence
        clicked = np.concatenate([click_prefix, 0.2 * np.sin(2 * np.pi * 200 * clock)])
        sung_clicked = singing.sing_syllable(clicked, n.RATE // 2, 60)
        assert np.max(np.abs(sung_clicked[:int(0.06 * n.RATE)])) > 0.05

        # Automatic clip cleanup: removes DC + low rumble, trims silence, normalizes peak to ~0.794
        raw_t = np.arange(int(1.2 * n.RATE)) / n.RATE
        rumble = 0.15 + 0.18 * np.sin(2 * np.pi * 25 * raw_t)
        raw_clip = rumble.copy()
        v_a, v_b = int(0.35 * n.RATE), int(0.85 * n.RATE)
        v_t = np.arange(v_b - v_a) / n.RATE
        raw_clip[v_a:v_b] += 0.2 * np.sin(2 * np.pi * 220 * v_t)
        cleaned, meta = singing.clean_clip_audio(raw_clip)
        assert 0.40 <= meta["duration"] <= 0.72, meta
        assert 0.76 <= meta["peak"] <= 0.82, meta
        assert meta.get("midi") == 57, meta
        try:
            singing.clean_clip_audio(np.zeros(n.RATE))
            raise AssertionError("Expected ValueError for silent clip")
        except ValueError:
            pass
        # --clean-clip CLI mode
        raw_clip_path = root / "raw_clip.wav"
        cleaned_clip_path = root / "cleaned_clip.wav"
        n.write_wav(raw_clip_path, [raw_clip])
        cp = subprocess.run(
            [sys.executable, str(Path(__file__).resolve().parents[1] / "engine" / "singing.py"), "--clean-clip"],
            input=json.dumps({"source": str(raw_clip_path), "output": str(cleaned_clip_path)}),
            text=True, capture_output=True, check=True,
        )
        cp_res = json.loads(cp.stdout.strip().splitlines()[-1])
        assert Path(cp_res["file"]).is_file() and cp_res["midi"] == 57, cp_res

        # Per-phrase fit_timing: moves only targeted phrase and guards overlap with next phrase
        def _two_phrase():
            return {
                "bpm": 60, "offset": 0.0, "seconds": 8.0,
                "phrases": [
                    {"notes": [{"beat": 0.0, "beats": 1.0}, {"beat": 0.5, "beats": 1.0}]},
                    {"notes": [{"beat": 4.0, "beats": 1.0}, {"beat": 4.2, "beats": 1.0}]},
                ],
            }
        p0_fixed = singing.fit_timing(dict(_two_phrase(), phraseIndex=0))["phrases"]
        assert p0_fixed[0]["notes"][1]["beat"] >= p0_fixed[0]["notes"][0]["beat"] + p0_fixed[0]["notes"][0]["beats"] - 1e-6
        assert p0_fixed[1]["notes"][0]["beat"] == 4.0 and p0_fixed[1]["notes"][1]["beat"] == 4.2
        p1_fixed = singing.fit_timing(dict(_two_phrase(), phraseIndex=1))["phrases"]
        assert p1_fixed[0]["notes"][1]["beat"] == 0.5
        assert p1_fixed[1]["notes"][0]["beat"] >= 4.0
        assert p1_fixed[1]["notes"][1]["beat"] >= p1_fixed[1]["notes"][0]["beat"] + p1_fixed[1]["notes"][0]["beats"] - 1e-6
        try:
            singing.fit_timing({
                "bpm": 60, "offset": 0.0, "seconds": 4.0, "phraseIndex": 0,
                "phrases": [
                    {"notes": [{"beat": 0.0, "beats": 1.0}, {"beat": 0.1, "beats": 1.0}]},
                    {"notes": [{"beat": 0.15, "beats": 1.0}]},
                ],
            })
            raise AssertionError("Expected ValueError for cramped phraseIndex=0")
        except ValueError as exc:
            assert "Phrase 2" in str(exc), exc

        # Case-insensitive clip lookup ("do" clip matches "Do" note lyric)
        ci_score = dict(
            bpm=120, offset=0.0, defaultVoice="v1",
            voices={"v1": {"do": str(root / "a.wav")}},
            phrases=[{"notes": [{"beat": 0, "beats": 1, "midi": 60, "lyric": "Do"}]}],
        )
        ci_res = singing.render_score(ci_score, root, backing, root / "ci_take", reader=object())
        assert ci_res["noteSources"] == ["clip"], ci_res

        print("Singing timing, pitch, singer changes, traversal, trimming, export, Seed-VC mock, word-aware alignment, per-phrase timing, clip lookup, clip cleanup and overlap checks passed.")


if __name__ == "__main__":
    test_clip_label_lookup()
    test()
