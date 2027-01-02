"""Offline #12 baseline. Synthetic isolated tones only, no recordings or models."""
import json
from pathlib import Path
import resource
import sys
import tempfile
import time
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "engine"))
import singing

RATE = singing.n.RATE
# Non-melodic calibration trials separated by silence.
TRUTH = [(i + .2, midi, .6) for i, midi in enumerate([57, 57, 69, 69, 48, 48])]
HIGH = [(i + .2, midi, .6) for i, midi in enumerate([69, 71, 72, 76, 81])]


def tones(truth):
    t = np.arange(len(truth) * RATE) / RATE
    guide = np.zeros_like(t)
    for start, pitch, duration in truth:
        phase = 2 * np.pi * 440 * 2 ** ((pitch - 69) / 12) * (t - start)
        envelope = np.clip(np.minimum(t - start, start + duration - t) / .025, 0, 1)
        guide += .25 * envelope * (np.sin(phase) + .3 * np.sin(2 * phase))
    return guide


def fixtures():
    guide = tones(TRUTH)
    t = np.arange(len(guide)) / RATE
    bleed = sum(np.sin(2 * np.pi * hz * t) for hz in (98, 147, 196, 294))
    bleed *= np.linalg.norm(guide) / np.linalg.norm(bleed)
    yield "clean", guide, TRUTH
    for db in (10, 3):
        yield f"guide_plus_{db}dB", guide + bleed * 10 ** (-db / 20), TRUTH
    yield "bleed_only", bleed, []
    yield "upper_range", tones(HIGH), HIGH
    # Challenge the assumption that interference persists and the guide has gaps.
    varying = sum(np.sin(2 * np.pi * (hz * t + 2 * t**2)) for hz in (110, 165, 247))
    varying *= np.linalg.norm(guide) / np.linalg.norm(varying) * 10 ** (-3 / 20)
    yield "moving_plus_3dB", guide + varying, TRUTH
    yield "moving_only", varying, []
    yield "sustained", .2 * np.sin(2 * np.pi * 220 * t), [(0, 57, len(t) / RATE)]


def challenges():
    """Independent synthetic stress cases. Keep separate from filter calibration."""
    rng = np.random.default_rng(413)
    t = np.arange(5 * RATE) / RATE
    # Repeated single-pitch probes with vibrato, variable lengths and breath noise.
    starts = [.17, .81, 1.65, 2.19, 3.28, 4.12]
    widths = [.37, .62, .28, .84, .55, .66]
    envelope = sum(np.clip(np.minimum(t - a, a + width - t) / .025, 0, 1)
                   for a, width in zip(starts, widths))
    disturbance = sum(np.sin(2 * np.pi * hz * t) * (.55 + .45 * np.cos(2 * np.pi * mod * t))
                      for hz, mod in [(123, .71), (185, 1.23), (370, 1.86)])
    disturbance += .07 * rng.standard_normal(len(t))
    disturbance /= np.sqrt(np.mean(disturbance**2))
    yield "modulated_only", .08 * disturbance, []
    # Alternating loud and quiet events expose gates that erase real notes.
    levels = np.repeat([1., .2, 1., .2, 1., .2], RATE)
    yield "dynamic_range", tones(TRUTH) * levels, TRUTH
    for pitch in (45, 63, 75):
        frequency = 440 * 2 ** ((pitch - 69 + .28 * np.sin(2 * np.pi * 5.3 * t)) / 12)
        phase = np.cumsum(2 * np.pi * frequency / RATE)
        guide = .17 * envelope * (np.sin(phase) + .43 * np.sin(2 * phase)
                                  + .22 * np.sin(3 * phase) + .055 * rng.standard_normal(len(t)))
        truth = [(start, pitch, width) for start, width in zip(starts, widths)]
        yield f"vibrato_{pitch}", guide, truth
        rms = np.sqrt(np.mean(guide**2))
        for db in (6, 0):
            mix = guide + disturbance * rms * 10 ** (-db / 20)
            yield f"vibrato_{pitch}_{db}dB", mix, truth


def score(notes, truth):
    """Match MIDI and onset within 50 ms, once per isolated reference event."""
    # Isolated references have disjoint onset windows. Count duplicate
    # predictions as extras, keeping the best end match regardless of order.
    remaining = list(notes)
    missed = []
    end_errors = []
    for start, pitch, length in truth:
        candidates = [(abs(onset + duration - (start + length)), onset, i)
                      for i, (onset, midi, duration) in enumerate(remaining)
                      if pitch == midi and abs(start - onset) <= .050000001]
        if candidates:
            error, _, index = min(candidates)
            end_errors.append(error)
            remaining.pop(index)
        else:
            missed.append((start, pitch, length))
    hits = len(end_errors)
    accurate = sum(bool(error <= .050000001) for error in end_errors)
    # A leftover that overlaps a missed event at its pitch found the note at
    # the wrong time. Count one per event, closest onset first.
    errors = dict(outside_reference=0, mistimed_onset=0, same_pitch_extra=0, octave_extra=0, other_pitch_extra=0)
    extra_seconds = float(sum(duration for _, _, duration in remaining))
    for start, pitch, length in missed:
        candidates = [(abs(start - onset), onset, duration, i)
                      for i, (onset, midi, duration) in enumerate(remaining)
                      if midi == pitch and onset < start + length and onset + duration > start]
        if candidates:
            remaining.pop(min(candidates)[-1])
            errors["mistimed_onset"] += 1
    # Attribute the rest by onset only. A late fragment can start within a
    # reference even though its pitch is correct. Where the end of one event
    # meets the onset window of the next, use the closest pitch relation.
    for onset, midi, _ in remaining:
        pitches = [p for start, p, length in truth
                   if start - .050000001 <= onset < start + length]
        if not pitches:
            errors["outside_reference"] += 1
        elif midi in pitches:
            errors["same_pitch_extra"] += 1
        elif any((midi - pitch) % 12 == 0 for pitch in pitches):
            errors["octave_extra"] += 1
        else:
            errors["other_pitch_extra"] += 1
    return dict(**errors, found=len(notes), matched=hits, false_positives=len(notes) - hits,
                false_positive_seconds=extra_seconds,
                onset_f1=2 * hits / (len(notes) + len(truth)) if truth else None,
                matched_both_edges=accurate,
                mean_end_error_ms=float(np.mean(end_errors) * 1000) if hits else None)


def current(path):
    # At 60 bpm beats equal seconds. Include production decode and segmentation.
    try:
        result = singing.detect_melody(path, 60, 0)
    except ValueError as error:
        if str(error).startswith("No clear melody found."):
            return []
        raise
    return [(n["beat"], n["midi"], n["beats"]) for p in result["phrases"] for n in p["notes"]]


def expanded(path):
    """Serial experiment only. Leave room above A5 for local peak detection."""
    original = singing._frame_pitch

    def wider(frame, low, high):
        return original(frame, RATE // 950, high)

    with patch.object(singing, "_frame_pitch", wider):
        return current(path)


def attenuate_stationary(audio):
    """Estimate a noise floor from bounded samples and filter in overlapping blocks."""
    size, hop = 2048, 512
    window = np.hanning(size + 1)[:-1]
    padded = np.pad(audio, size)
    frames = np.lib.stride_tricks.sliding_window_view(padded, size)[::hop]
    complete = frames[size // hop:len(audio) // hop + 1]
    if len(complete) < 10:
        return audio.copy()
    # Deterministic sampling without a fixed stride that could follow the beat.
    if len(complete) > 512:
        indices = np.random.default_rng(12).choice(len(complete), 512, replace=False)
        complete = complete[indices]
    profile = np.abs(np.fft.rfft(complete * window))
    quiet, loud = np.percentile(np.linalg.norm(profile, axis=1), [15, 85])
    if quiet >= loud * 10 ** (-3 / 20):
        return audio.copy()
    floor = np.percentile(profile, 15, axis=0)
    out = np.zeros_like(padded, dtype=np.float64)
    for start in range(0, len(frames), 128):
        spectra = np.fft.rfft(frames[start:start + 128] * window)
        spectra *= np.maximum(0, 1 - 1.15 * floor / np.maximum(np.abs(spectra), 1e-12))
        for i, frame in enumerate(np.fft.irfft(spectra), start):
            out[i * hop:i * hop + size] += frame * window
    # Four overlapping squared periodic Hann windows sum to 1.5.
    return (out[size:size + len(audio)] / 1.5).astype(np.float32)


def filtered(path):
    """Use the same decode, wide search and note segmentation as expanded."""
    read = singing.n.read_wav
    with patch.object(singing.n, "read_wav", lambda wav: attenuate_stationary(read(wav))):
        return expanded(path)


def gate_quiet_frames(audio):
    """Benchmark only. Suppress low-level residuals relative to typical loud frames."""
    if not len(audio):
        return audio.copy()
    hop = RATE // 100
    padded = np.pad(audio, (0, -len(audio) % hop))
    rms = np.sqrt(np.mean(padded.reshape(-1, hop) ** 2, axis=1))
    reference = np.percentile(rms, 90)
    if reference <= 0:
        return audio.copy()
    # Transition between -9 and -6 dB, smoothing gain between frame centers.
    gain = np.clip((rms / reference - .35) / .15, 0, 1)
    centers = np.arange(len(gain)) * hop + hop / 2
    return (audio * np.interp(np.arange(len(audio)), centers, gain)).astype(np.float32)


def gated(path):
    read = singing.n.read_wav
    def preprocess(wav):
        return gate_quiet_frames(attenuate_stationary(read(wav)))
    with patch.object(singing.n, "read_wav", preprocess):
        return expanded(path)


def benchmark(trackers, cases=fixtures):
    rows = []
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "trial.wav"
        for case, audio, truth in cases():
            singing.n.write_wav(path, [audio])
            for name, detect in trackers.items():
                start = time.perf_counter()
                notes = detect(path)
                elapsed = time.perf_counter() - start
                rows.append(dict(case=case, tracker=name, seconds=elapsed, expected=len(truth),
                                 detected_midi=[pitch for _, pitch, _ in notes],
                                 **score(notes, truth)))
    return rows


def totals(rows):
    """Pool events, including false positives on no-guide controls."""
    result = {}
    for name in sorted({row["tracker"] for row in rows}):
        trials = [row for row in rows if row["tracker"] == name]
        counts = {key: sum(row[key] for row in trials)
                  for key in ("expected", "found", "matched", "matched_both_edges", "false_positives",
                              "false_positive_seconds", "outside_reference", "mistimed_onset", "same_pitch_extra", "octave_extra", "other_pitch_extra")}
        denominator = counts["expected"] + counts["found"]
        for key in ("matched", "matched_both_edges"):
            counts[key + "_f1"] = 2 * counts[key] / denominator if denominator else None
        result[name] = counts
    return result


def by_condition(rows):
    """Separate clean and accompanied vibrato from non-vocal controls."""
    groups = {}
    for row in rows:
        case = row["case"]
        if case.startswith("vibrato_"):
            parts = case.split("_")
            case = parts[2] if len(parts) == 3 else "clean"
        groups.setdefault(case, []).append(row)
    return {name: totals(group) for name, group in groups.items()}


if __name__ == "__main__":
    trackers = {"current": current, "expanded": expanded, "filtered": filtered, "gated": gated}
    rows = benchmark(trackers)
    stress = benchmark(trackers, challenges)
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    print(json.dumps(dict(rows=rows, challenges=stress, calibration_totals=totals(rows),
                          challenge_totals=totals(stress), conditions=by_condition(stress), python_process_peak_bytes=peak if sys.platform == "darwin" else peak * 1024,
                          untested=["SwiftF0", "RMVPE"]), indent=2))
