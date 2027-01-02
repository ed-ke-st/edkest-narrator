"""Synthetic checks for the manual-span experiment; these do not assess speech quality."""
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import wave
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np

root = Path(__file__).resolve().parents[1]
script = root / "tools/experiments/word_controls.py"
spec = importlib.util.spec_from_file_location("word_controls", script)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def run():
    rate = 24000
    audio = .1 * np.sin(2 * np.pi * 220 * np.arange(3 * rate) / rate)
    with np.testing.assert_raises_regex(ValueError, "Choose atempo"):
        module.transform(audio, rate, .5, 2.5, duration=1.5, stretch="unknown")
    filters = subprocess.check_output(["ffmpeg", "-hide_banner", "-filters"])
    if b" rubberband " in filters:
        for factor in (.5, .995, 1.005, 2):
            changed = module.transform(audio, rate, .5, 2.5, duration=factor, stretch="rubberband")
            assert abs(len(changed) - rate * (1 + 2 * factor)) <= 1
            assert np.array_equal(changed[:rate // 2], audio[:rate // 2])
            assert np.array_equal(changed[-rate // 2:], audio[-rate // 2:])
            central = changed[rate * 3 // 4:rate * 5 // 4]
            assert abs(2 * np.argmax(abs(np.fft.rfft(central))) - 220) <= 4
    # Same spelling twice. Manual bounds belong only to the original take.
    text = "🙂 now now"
    selection = dict(source=text, location=7, length=3, spelling="now", scalarStart=6)
    pcm = (audio * 32768).round().astype("<i2")
    region = module.bind_region(selection, text, pcm, rate, rate, 2 * rate)
    restored = json.loads(json.dumps(region))
    gain = module.apply_region(restored, text, pcm, rate, gain_db=-6)
    assert np.array_equal(gain[:rate], pcm[:rate] / 32768.)
    assert np.array_equal(gain[2 * rate:], pcm[2 * rate:] / 32768.)
    assert np.array_equal(module.apply_region(restored, text, pcm, rate), pcm / 32768.)
    earlier = module.bind_region(dict(selection, location=3, scalarStart=2), text, pcm, rate, 0, rate)
    edits = [dict(region=region, gain_db=-6), dict(region=earlier, duration=1.5)]
    saved = json.dumps(edits)
    combined = module.apply_regions(json.loads(saved), text, pcm, rate)
    # Use measured lengths, including FFmpeg rounding, for subsequent playback.
    rendered, bounds = module.render_regions(edits, text, pcm, rate)
    assert np.array_equal(rendered, combined)
    split = len(rendered) - 2 * rate
    assert bounds == [(split, split + rate), (0, split)]
    assert np.array_equal(rendered[slice(*bounds[0])], gain[rate:2 * rate])
    assert module.render_regions([], text, pcm, rate)[1] == []
    # Simulate a valid stretch that ends 13 samples short of the ideal.
    short_result = np.full(rate // 2 - 13, .1, dtype="<f4")
    with patch.object(module.subprocess, "run", return_value=SimpleNamespace(stdout=short_result.tobytes())):
        shrunk, spans = module.render_regions([dict(edits[1], duration=.5), edits[0]], text, pcm, rate)
        assert spans == [(0, len(short_result)), (len(short_result), len(short_result) + rate)]
        assert np.array_equal(shrunk[slice(*spans[1])], gain[rate:2 * rate])
    for index in (0, 1):
        pair, info = module.preview_edit(edits, index, text, pcm, rate, 30)
        bypass = module.apply_regions([edits[1 - index]], text, pcm, rate)
        assert np.array_equal(pair[:info["original_frames"]], np.rint(bypass * 32768))
        assert np.array_equal(pair[info["edited_start_frame"]:], np.rint(combined * 32768))
        assert not pair[info["original_frames"]:info["edited_start_frame"]].any()
        isolated, meta = module.preview_edit(edits, index, text, pcm, rate, 0)
        assert meta["source_start_frame"] == bounds[index][0]
        assert meta["original_frames"] == rate
        assert np.array_equal(isolated[meta["edited_start_frame"]:],
                              np.rint(combined[slice(*bounds[index])] * 32768))
    for invalid_index in (-1, 2, False):
        with np.testing.assert_raises(ValueError):
            module.preview_edit(edits, invalid_index, text, pcm, rate, 1)
    assert len(combined) > len(pcm)
    assert np.array_equal(combined[-2 * rate:], gain[rate:])
    assert np.array_equal(combined, module.apply_regions(edits[::-1], text, pcm, rate))
    assert np.array_equal(module.apply_regions(edits[:1], text, pcm, rate), gain)
    assert np.array_equal(module.apply_regions([], text, pcm, rate), pcm / 32768.)
    assert json.dumps(edits) == saved
    for bad in (edits[0], dict(region=dict(earlier, last=rate + 1)), dict(region=earlier, duration=True),
                dict(region=earlier, ffmpeg="other"), dict(region=earlier, gain_db=float("nan")),
                dict(region=dict(earlier, pcm_digest="stale"))):
        with np.testing.assert_raises(ValueError):
            module.apply_regions([edits[0], bad], text, pcm, rate)
    # Invalid later settings must fail before stretching the first word.
    with patch.object(module.subprocess, "run") as process:
        for invalid in (dict(duration=10**400), dict(gain_db=float("nan")),
                        dict(duration=.49), dict(stretch="unknown")):
            with np.testing.assert_raises(ValueError):
                module.apply_regions([edits[1], dict(region=region, **invalid)], text, pcm, rate)
        process.assert_not_called()
    double_db = 20 * np.log10(2)
    for value in (1., 32767.5 / 32768):
        with np.testing.assert_raises_regex(ValueError, "clip"):
            module.transform(np.full(rate, value / 2), rate, 0, 1, gain_db=double_db)
    for value in (-1., 32767 / 32768):
        result = module.transform(np.full(rate, value / 2), rate, 0, 1, gain_db=double_db)
        assert result[rate // 2] == value
    changed_pcm = pcm.copy()
    changed_pcm[0] += 1
    for script_text, take, hz in ((text + "!", pcm, rate), (text, changed_pcm, rate), (text, pcm, 22050)):
        with np.testing.assert_raises(ValueError):
            module.apply_region(restored, script_text, take, hz)
    for bad_selection in (dict(selection, location=3), dict(selection, scalarStart=2), dict(selection, length=True)):
        with np.testing.assert_raises(ValueError):
            module.bind_region(bad_selection, text, pcm, rate, rate, 2 * rate)
    neutral = module.transform(audio, rate, .5, 2.5)
    assert np.array_equal(neutral, audio)
    louder = module.transform(audio, rate, .5, 2.5, gain_db=6)
    assert np.array_equal(louder[:rate // 2], audio[:rate // 2])
    assert np.array_equal(louder[rate * 5 // 2:], audio[rate * 5 // 2:])
    middle = slice(rate, 2 * rate)
    assert np.allclose(louder[middle], audio[middle] * 10**(.3))
    longer = module.transform(audio, rate, .5, 2.5, duration=1.5)
    assert abs(len(longer) - 4 * rate) < .1 * rate
    assert np.array_equal(longer[:rate // 2], audio[:rate // 2])
    assert np.array_equal(longer[-rate // 2:], audio[-rate // 2:])
    pitch_window = longer[rate:2 * rate]
    peak_hz = np.fft.rfftfreq(len(pitch_window), 1 / rate)[np.argmax(np.abs(np.fft.rfft(pitch_window)))]
    assert abs(peak_hz - 220) < 3
    with patch.object(module.subprocess, "run", return_value=SimpleNamespace(stdout=np.zeros(rate, dtype="<f4").tobytes())):
        try:
            module.transform(audio, rate, .5, 2.5, duration=1.5)
        except ValueError as exc:
            assert "duration" in str(exc)
        else:
            raise AssertionError("Accepted an incorrectly stretched span")
    # A 10 ms request can miss in the opposite direction and still land
    # inside the old 20 ms absolute tolerance. Reject unchanged output too.
    for factor, delta in ((1.005, -100), (.995, 100), (1.005, 0), (.995, 0)):
        fake = np.full(2 * rate + delta, .1, dtype="<f4")
        with patch.object(module.subprocess, "run", return_value=SimpleNamespace(stdout=fake.tobytes())):
            with np.testing.assert_raises_regex(ValueError, "did not change"):
                module.transform(audio, rate, .5, 2.5, duration=factor)
    erased = np.zeros(3 * rate, dtype="<f4").tobytes()
    with patch.object(module.subprocess, "run", return_value=SimpleNamespace(stdout=erased)):
        with np.testing.assert_raises_regex(ValueError, "erased"):
            module.transform(audio, rate, .5, 2.5, duration=1.5)
        silence = module.transform(np.zeros_like(audio), rate, .5, 2.5, duration=1.5)
        assert not np.any(silence) and len(silence) == 4 * rate
    shorter = module.transform(audio, rate, .5, 2.5, gain_db=-6, duration=.75)
    assert abs(len(shorter) - 2.5 * rate) <= .02 * rate
    assert np.array_equal(shorter[:rate // 2], audio[:rate // 2])
    assert np.array_equal(shorter[-rate // 2:], audio[-rate // 2:])
    segment = shorter[rate:2 * rate]
    assert np.argmax(abs(np.fft.rfft(segment))) == 220
    assert abs(np.sqrt(np.mean(segment**2)) - .1 * 10**(-.3) / np.sqrt(2)) < .002
    bad = np.zeros(3 * rate, dtype="<f4")
    bad[rate] = np.nan
    with patch.object(module.subprocess, "run", return_value=SimpleNamespace(stdout=bad.tobytes())):
        with np.testing.assert_raises_regex(ValueError, "non-finite"):
            module.transform(audio, rate, .5, 2.5, duration=1.5)
    for args in ((2, 1, 0, 1), (.5, .51, 0, 1), (.5, 2.5, 13, 1)):
        try:
            module.transform(audio, rate, *args)
        except ValueError:
            pass
        else:
            raise AssertionError(f"Accepted invalid controls: {args}")
    try:
        module.transform(audio * 9, rate, .5, 2.5, gain_db=6)
    except ValueError:
        pass
    else:
        raise AssertionError("Accepted clipping output")
    with tempfile.TemporaryDirectory() as folder:
        source, target = Path(folder) / "source.wav", Path(folder) / "out.wav"
        with wave.open(str(source), "wb") as w:
            w.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            w.writeframes((audio * 32768).round().astype("<i2").tobytes())
        before = source.read_bytes()
        cmd = [sys.executable, str(script), str(source), str(target), "--start", ".5", "--end", "2.5"]
        subprocess.run(cmd, check=True)
        assert target.read_bytes() == before and source.read_bytes() == before
        assert subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0
        assert target.read_bytes() == before
        measured = Path(folder) / "measured.wav"
        args = [*cmd[:3], str(measured), *cmd[4:], "--gain-db", "-6", "--duration", ".75", "--report"]
        report = json.loads(subprocess.check_output(args))
        assert report["unchanged_prefix_frames"] == report["unchanged_suffix_frames"] == rate // 2
        assert report["before"]["frames"] == rate * 2
        with wave.open(str(measured), "rb") as wav:
            assert report["after"]["frames"] == wav.getnframes() - rate
            rendered = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2")
        rms = np.sqrt(np.mean((rendered[rate//2:-rate//2] / 32768.) ** 2))
        assert abs(report["after"]["rms_dbfs"] - 20 * np.log10(rms)) < 1e-8
        assert abs(report["after"]["rms_dbfs"] - report["before"]["rms_dbfs"] + 6) < .3
        with wave.open(str(source), "rb") as wav:
            raw = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2")
        for context in (0, .125, 10):
            preview = Path(folder) / f"compare-{context}.wav"
            command = [*args[:3], str(preview), *args[4:], "--compare-context", str(context)]
            info = json.loads(subprocess.check_output(command))["preview"]
            with wave.open(str(preview), "rb") as wav:
                pair = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2")
            trim = max(0, rate // 2 - round(context * rate))
            one = raw[trim:len(raw) - trim]
            two = rendered[trim:len(rendered) - trim]
            assert info["source_start_frame"] == trim
            assert info["edited_start_frame"] == len(one) + rate // 2
            assert info["edited_frames"] == len(two)
            assert np.array_equal(pair, np.concatenate((one, np.zeros(rate // 2), two)))
        for invalid in ("nan", "-1", "31"):
            bad_path = Path(folder) / "invalid.wav"
            command = [*cmd[:3], str(bad_path), *cmd[4:], "--compare-context", invalid]
            assert subprocess.run(command, capture_output=True).returncode != 0 and not bad_path.exists()
        silent = np.zeros(20, dtype="<i2")
        assert module.comparison(silent, silent, rate, 1, 19)["after"]["rms_dbfs"] is None
        for index in (0, -1):
            changed = silent.copy()
            changed[index] = 1
            with np.testing.assert_raises_regex(ValueError, "outside"):
                module.comparison(silent, changed, rate, 1, 19)
        partial = Path(folder) / "partial.wav"
        with patch.object(sys, "argv", [str(script), str(source), str(partial), *cmd[4:]]):
            with patch.object(wave.Wave_write, "writeframes", side_effect=KeyboardInterrupt):
                with np.testing.assert_raises(KeyboardInterrupt):
                    module.main()
        assert not partial.exists() and source.read_bytes() == before
        assert not list(Path(folder).glob(".word-edit-*"))
        with patch.object(sys, "argv", [str(script), str(source), str(partial), *cmd[4:]]):
            with patch.object(module.os, "fsync", side_effect=OSError("disk full")):
                with patch.object(sys, "stderr", io.StringIO()) as errors, np.testing.assert_raises(SystemExit):
                    module.main()
                assert "disk full" in errors.getvalue()
            assert not partial.exists() and not list(Path(folder).glob(".word-edit-*"))
            real_link = module.os.link
            def race(staged, destination):
                assert Path(staged).read_bytes() == before and not destination.exists()
                destination.write_bytes(b"other export")
                real_link(staged, destination)
            with patch.object(module.os, "link", side_effect=race):
                with patch.object(sys, "stderr", io.StringIO()) as errors, np.testing.assert_raises(SystemExit):
                    module.main()
                assert "already exists" in errors.getvalue()
            assert partial.read_bytes() == b"other export"
            assert not list(Path(folder).glob(".word-edit-*"))
        partial = Path(folder) / "invalid-source-output.wav"
        truncated = Path(folder) / "truncated.wav"
        truncated.write_bytes(before[:-100])
        failed = subprocess.run([*cmd[:2], str(truncated), str(partial), *cmd[4:]], capture_output=True)
        assert failed.returncode != 0 and b"frame count" in failed.stderr and not partial.exists()
        for header in (b"", b"RIFF", b"not a wav file"):
            truncated.write_bytes(header)
            failed = subprocess.run([*cmd[:2], str(truncated), str(partial), *cmd[4:]], capture_output=True)
            assert failed.returncode == 2 and b"WAV header" in failed.stderr and not partial.exists()
        cmd[2] = str(source)
        failed = subprocess.run(cmd, capture_output=True)
        assert failed.returncode == 2 and b"already exists" in failed.stderr
        failed = subprocess.run([*cmd[:3], str(partial), *cmd[4:], "--duration", "1.5"],
                                env=dict(module.os.environ, PATH=folder), capture_output=True)
        assert failed.returncode == 2 and b"FFmpeg is required" in failed.stderr and not partial.exists()
        assert source.read_bytes() == before
    print("Manual-span neutral, gain, duration, preservation and error checks passed.")


if __name__ == "__main__":
    run()
