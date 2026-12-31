"""Fit supplied syllables to a timed vocal score over a local backing track."""
import argparse
import json
import math
import re
import fcntl
import os
import signal
import sys
import shutil
import subprocess
import tempfile
import time
import uuid
import wave
from pathlib import Path

import numpy as np

import narrator as n


class Cancelled(Exception):
    pass


def _check_cancel(cancel_check):
    if cancel_check and cancel_check():
        raise Cancelled()


def trim_suggestion(audio, kind):
    """Keep the first and last audible frames, with room for quiet consonants."""
    hop = n.RATE // 100
    levels = np.sqrt(np.mean(np.pad(audio, (0, -len(audio) % hop)).reshape(-1, hop) ** 2, axis=1))
    threshold = max(.001, float(np.percentile(levels, 95)) * .035)
    audible = np.flatnonzero(levels > threshold)
    if not len(audible):
        raise ValueError("No clear audio found. Check the recording level.")
    padding = 3 if kind == "clip" else 8
    start = max(0, int(audible[0]) - padding) / 100
    end = min(len(audio) / n.RATE, (int(audible[-1]) + 1 + padding) / 100)
    minimum = {"clip": .15, "voice": 3, "backing": 1}[kind]
    if end - start < minimum:
        start = max(0, min(start, end - minimum))
        end = min(len(audio) / n.RATE, start + minimum)
    return start, end


def estimate_tempo(audio):
    """Estimate a steady beat from positive energy changes at 100 frames per second."""
    hop = n.RATE // 100
    frames = audio[:len(audio)//hop*hop].reshape(-1, hop)
    energy = np.sqrt(np.mean(frames**2, axis=1))
    onset = np.maximum(0, np.diff(energy, prepend=0))
    if len(onset) < 200 or np.count_nonzero(onset > onset.max() * .15) < 3:
        return {}
    onset -= onset.mean()
    size = 1 << (2 * len(onset) - 1).bit_length()
    spectrum = np.fft.rfft(onset, size)
    correlation = np.fft.irfft(abs(spectrum)**2, size)[:201]
    if correlation[0] <= 0:
        return {}
    strength = correlation / correlation[0]
    peaks = np.flatnonzero((strength[20:200] > strength[19:199]) &
                           (strength[20:200] >= strength[21:201])) + 20
    if not len(peaks):
        return {}
    lag = int(peaks[np.argmax(strength[peaks])])
    if strength[lag] < .16:
        return {}
    # Prefer the shortest strong interval over a near-identical bar-length peak.
    lag = int(peaks[strength[peaks] >= .9 * strength[lag]][0])
    # Refine the coarse 10 ms lag with the timing of individual onsets.
    hits = np.flatnonzero((onset > onset.max() * .15) &
                          (onset > np.roll(onset, 1)) & (onset >= np.roll(onset, -1)))
    if len(hits) < 3:
        return {}
    distances = np.diff(hits)
    regular = distances[abs(distances - lag) < .15 * lag]
    if len(regular) >= 2:
        lag = float(regular.mean())
    phase = np.angle(np.sum(onset[hits] * np.exp(2j*np.pi*hits/lag))) / (2*np.pi)
    offset = (phase % 1) * lag / 100
    if offset > lag / 100 - .01:
        offset = 0
    return {"bpm": round(6000 / lag, 1), "offset": round(float(offset), 3),
            "confidence": round(float(strength[round(lag)]), 2)}


def analyze_audio(audio, kind):
    if kind not in ("clip", "voice", "backing"):
        raise ValueError("Unknown audio type.")
    if not len(audio):
        raise ValueError("Empty audio.")
    start, end = trim_suggestion(audio, kind)
    peak = float(np.max(np.abs(audio)))
    result = {"start": start, "end": end, "peak": round(peak, 3),
              "clipping": bool(np.any(np.abs(audio) >= .999))}
    if kind == "backing":
        trimmed = audio[round(start*n.RATE):round(end*n.RATE)]
        try:
            bpm, grid = backing_grid(trimmed)
            result.update(bpm=bpm, offset=round(float(grid[0]), 3), beatGrid=(grid-grid[0]).tolist(),
                          instrumentals=[[a+start, b+start] for a,b in suggest_instrumentals(trimmed, grid)])
        except ValueError:
            result.update(estimate_tempo(trimmed))
    else:
        periods = []
        window = n.RATE // 20
        for i in range(0, len(audio)-window+1, n.RATE//50):
            estimate = _frame_pitch(audio[i:i+window], n.RATE//500, n.RATE//75)
            if estimate and estimate[0] > .65:
                periods.append(estimate[1])
        if len(periods) >= 3:
            hz = n.RATE / np.median(periods)
            result.update(hz=round(float(hz), 1), midi=max(40, min(81, round(69 + 12 * math.log2(hz / 440)))))
    return result


def analyze_file(source, kind):
    with tempfile.TemporaryDirectory() as work:
        wav = Path(work) / "analysis.wav"
        decode(source, wav, 1)
        return analyze_audio(n.read_wav(wav), kind)


def suggest_clip_regions(audio):
    """Find audible regions for manual review, without guessing their text."""
    audio = np.asarray(audio, dtype=np.float64)
    if len(audio) > 180*n.RATE:
        raise ValueError("Use a recording up to three minutes long.")
    if not len(audio) or not np.isfinite(audio).all():
        raise ValueError("No valid audio found.")
    hop = n.RATE // 100
    samples = np.pad(audio, (0, -len(audio) % hop)).reshape(-1, hop)
    levels = np.sqrt(np.mean(samples ** 2, axis=1))
    peak = float(levels.max())
    if peak < .001:
        raise ValueError("No clear audio found. Check the recording level.")
    active = levels >= max(.001, peak * .04)
    # Bridge pauses under 80 ms, then pad each candidate by 20 ms.
    regions = []
    start = None
    last = None
    for i, heard in enumerate(active):
        if heard:
            if start is None: start = i
            last = i
        elif start is not None and i - last > 8:
            if last - start >= 5: regions.append((start, last + 1))
            start = last = None
    if start is not None and last - start >= 5:
        regions.append((start, last + 1))
    result = []
    for i, (start, end) in enumerate(regions):
        left = max(0, start - 2)
        right = min(len(levels), end + 2)
        if i and left < regions[i-1][1] + 2:
            left = (regions[i-1][1] + start) // 2
        result.append({"start": left / 100, "end": min(len(audio)/n.RATE, right / 100)})
    if not result:
        raise ValueError("No clear audio found. Check the recording level.")
    return {"regions": result}


def suggest_clip_regions_file(source):
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "recording.wav"
        decode(source, path, 1)
        return suggest_clip_regions(n.read_wav(path))


def suggest_transcript(source):
    """Transcribe locally. Return text only because word timestamps may be unreliable."""
    cli = shutil.which("whisper-cli")
    model = n.ROOT / "Models" / "ggml-base.bin"
    if not cli or not model.is_file():
        raise ValueError("Local transcription needs whisper-cli and the Whisper base model.")
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        audio = work / "input.wav"
        n.ffmpeg("-protocol_whitelist", "file,pipe", "-i", str(source), "-t", "181", "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(audio))
        with wave.open(str(audio), "rb") as decoded:
            if decoded.getnframes() > 180 * decoded.getframerate():
                raise ValueError("Use a recording up to three minutes long.")
        result = subprocess.run([cli, "-m", str(model), "-f", str(audio), "-l", "auto", "-oj", "-of", str(work / "result"), "-ng"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
        output = work / "result.json"
        if result.returncode or not output.is_file():
            raise ValueError("Local transcription failed. Check the audio and try again.")
        data = json.loads(output.read_text())
    text = " ".join(x.get("text", "").strip() for x in data.get("transcription", [])).strip()
    if not text:
        raise ValueError("No speech was detected. Try a clearer recording.")
    return {"text": text}


def detect_melody(source, bpm, offset, beat_grid=None):
    """Estimate monophonic guide pitches and durations on the backing timeline."""
    bpm, offset = float(bpm), float(offset)
    if not 30 <= bpm <= 300 or not math.isfinite(offset) or offset < 0:
        raise ValueError("Set a valid tempo and beat zero first.")
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "guide.wav"
        # Bound decoded audio even for compressed guides with misleading metadata.
        decode(source, path, 1, end=181)
        audio = n.read_wav(path)
    if len(audio) > 180*n.RATE:
        raise ValueError("Use a guide recording up to three minutes long.")
    timeline = BeatTimeline(dict(bpm=bpm, beatGrid=beat_grid or []))
    hop, window = n.RATE // 100, n.RATE // 20
    frames = np.arange(0, len(audio), hop)
    pitches = np.full(len(frames), np.nan)
    levels = np.zeros(len(frames))
    padded = np.pad(audio, (window // 2, window // 2))
    for i, start in enumerate(frames):
        frame = padded[start:start + window]
        levels[i] = np.linalg.norm(frame)
        estimate = _frame_pitch(frame, n.RATE // 500, n.RATE // 75)
        if estimate and estimate[0] >= .75:
            midi = 69 + 12 * math.log2(n.RATE / estimate[1] / 440)
            if 39.5 <= midi <= 81.5:
                pitches[i] = midi

    voiced = np.isfinite(pitches)
    tuning = 0.0
    if voiced.any() and len(pitches) >= 17:
        # Average over a vibrato cycle before wrapping to fractional semitones.
        # Otherwise a wide oscillation can concentrate near the half-step boundary.
        windows = np.lib.stride_tricks.sliding_window_view(pitches, 17)
        steady = windows[np.isfinite(windows).all(axis=1)]
        steady = steady[np.ptp(steady, axis=1) < 1.5]
        centers = steady.mean(axis=1) if len(steady) else pitches[voiced]
        phase = np.exp(2j * np.pi * centers).mean()
        tuning = np.angle(phase) / (2 * np.pi)
    path = _guide_note_path(pitches - tuning)
    notes = []
    boundaries = np.flatnonzero(np.diff(path)) + 1
    for start, end in zip(np.r_[0, boundaries], np.r_[boundaries, len(path)]):
        pitch = int(path[start])
        if pitch:
            for left, right in _guide_repeats(levels, start, end):
                a = max(offset, left * hop / n.RATE)
                b = min(len(audio) / n.RATE, right * hop / n.RATE)
                if b - a >= .1 - 1e-9:
                    beat = timeline.beat(a-offset)
                    notes.append(dict(beat=beat, beats=timeline.beat(min(a+12,b)-offset)-beat, midi=pitch, lyric=""))
    if not notes:
        raise ValueError("No clear melody found. Try a solo guide vocal with steady pitches.")
    if len(notes) > 500:
        raise ValueError("Too many detected notes. Use a shorter or clearer guide.")
    return {"phrases": [{"notes": notes}], "tuningCents": round(tuning * 100)}


def _guide_note_path(pitches):
    """Minimum-cost pitch sequence with a fixed penalty for changing notes."""
    states = np.r_[0, 40:82]
    costs = np.minimum(abs(pitches[:, None] - states), 2)
    costs[np.isnan(pitches)] = 1.2
    costs[:, 0] = np.where(np.isnan(pitches), 0, 1.2)
    previous = np.empty(costs.shape, dtype=np.uint8)
    for i in range(1, len(costs)):
        best = costs[i-1].argmin()
        switch = costs[i-1, best] + 3.5
        previous[i] = np.where(costs[i-1] > switch, best, np.arange(len(states)))
        costs[i] += np.minimum(costs[i-1], switch)
    path = np.empty(len(pitches), dtype=int)
    state = costs[-1].argmin()
    for i in range(len(path)-1, -1, -1):
        path[i] = states[state]
        if i:
            state = previous[i, state]
    return path


def _guide_repeats(levels, start, end):
    """Split at a 6 dB dip with a recovery on both sides."""
    left = start
    for i in range(start + 10, end - 9):
        if i - left < 10 or not levels[i-1] > levels[i] <= levels[i+1]:
            continue
        if 2 * levels[i] <= min(levels[i-10:i].max(), levels[i+1:i+11].max()):
            yield left, i
            left = i
    yield left, end


def _lyric_dictionaries():
    try:
        import pyphen
    except ImportError:
        raise ValueError("Lyric splitting needs the updated runtime. Run setup again.") from None
    return {"en": pyphen.Pyphen(lang="en_US", left=1, right=1),
            "ru": pyphen.Pyphen(lang="ru_RU", left=1, right=1)}


def _split_line_words(line, dictionaries):
    """Return one list of syllables per word, respecting explicit hyphens."""
    words = []
    for word in re.findall(r"[^\W_]+(?:[’'\-][^\W_]+)*", line):
        if "-" in word:
            parts = [p for p in word.split("-") if p]
        elif "'" in word or "’" in word:
            parts = [word]
        else:
            language = "ru" if re.search(r"[А-Яа-яЁё]", word) else "en"
            parts = [p for p in dictionaries[language].inserted(word).split("-") if p]
        if parts:
            words.append(parts)
    return words


def fit_lyrics(text, phrases, midi=60):
    """Suggest syllable-like spelling divisions, respecting explicit hyphens."""
    dictionaries = _lyric_dictionaries()
    lines = [[s for word in _split_line_words(line, dictionaries) for s in word]
             for line in text.splitlines()]
    lines = [line for line in lines if line]
    if not lines:
        raise ValueError("Enter lyrics first.")
    if sum(map(len, lines)) > 500:
        raise ValueError("Use up to 500 words or syllables at a time.")
    template = [note for phrase in phrases for note in phrase["notes"]]
    result = []
    beat = 0
    index = 0
    for line_index, line in enumerate(lines):
        phrase = {"notes": []}
        if line_index < len(phrases) and phrases[line_index].get("voice"):
            phrase["voice"] = phrases[line_index]["voice"]
        for word in line:
            if index < len(template):
                note = dict(template[index], lyric=word)
            else:
                note = {"beat": beat, "beats": 1, "midi": int(midi), "lyric": word}
            phrase["notes"].append(note)
            beat = note["beat"] + note["beats"]
            index += 1
        result.append(phrase)
    return {"phrases": result}


def _validate_trim(start, end):
    if start is not None:
        start = float(start)
        if not math.isfinite(start) or start < 0:
            raise ValueError("Trim start must be a non-negative number of seconds.")
    if end is not None:
        end = float(end)
        if not math.isfinite(end) or end <= 0:
            raise ValueError("Trim end must be a positive number of seconds.")
    if start is not None and end is not None and end <= start:
        raise ValueError("Trim end must be after trim start.")
    return start, end


def decode(source, target, channels, start=None, end=None):
    start, end = _validate_trim(start, end)
    args = ["-protocol_whitelist", "file,pipe", "-i", str(source)]
    if start is not None and start > 0:
        args.extend(["-ss", f"{start:.4f}"])
    if end is not None:
        duration = end - (start or 0.0)
        args.extend(["-t", f"{duration:.4f}"])
    args.extend(["-vn", "-ac", str(channels), "-ar", str(n.RATE), "-c:a", "pcm_s16le", str(target)])
    n.ffmpeg(*args)


def _frame_pitch(frame, low, high):
    window = len(frame)
    centered = frame.astype(np.float64) - frame.mean()
    energy = float(np.dot(centered, centered))
    if energy < 0.001:
        return None
    correlation = np.correlate(centered, centered, "full")[window - 1:]
    lags = np.arange(low, high + 1)
    strengths = correlation[lags] / (energy * (1 - lags / window))
    peaks = np.flatnonzero((strengths[1:-1] > strengths[:-2]) &
                           (strengths[1:-1] >= strengths[2:])) + 1
    if not len(peaks):
        return None
    strongest = float(strengths[peaks].max())
    if strongest < 0.50:
        return None
    peak = int(peaks[strengths[peaks] >= max(0.50, 0.92 * strongest)][0])
    return float(strengths[peak]), int(lags[peak]), math.sqrt(energy)


def periodic_region(audio):
    """Find a strong periodic vowel and its pitch period in a spoken syllable."""
    window = n.RATE // 20
    low, high = n.RATE // 500, n.RATE // 75
    best = None
    for start in range(0, len(audio) - window + 1, window // 4):
        result = _frame_pitch(audio[start:start + window], low, high)
        if result is None:
            continue
        strength, period, amp = result
        if strength < 0.55:
            continue
        score = strength * amp
        if best is None or score > best[0]:
            best = (score, start + window // 2, period)
    if best is None:
        raise ValueError("The syllable needs a clear, sustained vowel.")
    return best[1:]


def _epoch_marks(audio, v_start, v_end, anchor, base_period):
    """Find consistent-polarity pitch-synchronous glottal epoch marks across the vowel."""
    search = max(4, int(0.25 * base_period))
    half_win = max(6, int(0.6 * base_period))
    lo = max(0, anchor - half_win)
    hi = min(len(audio), anchor + half_win + 1)
    seg = audio[lo:hi]
    if not len(seg):
        return [anchor]
    if abs(float(seg.min())) > abs(float(seg.max())):
        polarity = -1.0
    else:
        polarity = 1.0
    sig = audio * polarity

    def snap(pos):
        a = max(v_start, int(round(pos)) - search)
        b = min(v_end, int(round(pos)) + search + 1)
        if b <= a:
            return max(0, min(len(audio) - 1, int(round(pos))))
        return a + int(np.argmax(sig[a:b]))

    first = snap(anchor)
    marks = [first]
    pos = first + base_period
    while pos < v_end:
        nxt = snap(pos)
        if nxt <= marks[-1] + max(4, base_period // 2):
            pos += base_period
            continue
        marks.append(nxt)
        pos = nxt + base_period
    pos = first - base_period
    while pos >= v_start:
        prv = snap(pos)
        if prv >= marks[0] - max(4, base_period // 2):
            pos -= base_period
            continue
        marks.insert(0, prv)
        pos = prv - base_period
    return marks


def analyze_vowel(audio):
    """Locate the strongest contiguous voiced vowel run and its pitch marks."""
    window = n.RATE // 25  # 40 ms
    hop = n.RATE // 100    # 10 ms
    low, high = n.RATE // 500, n.RATE // 75
    if len(audio) < window:
        raise ValueError("The syllable needs a clear, sustained vowel.")

    frames = []
    for start in range(0, len(audio) - window + 1, hop):
        res = _frame_pitch(audio[start:start + window], low, high)
        center = start + window // 2
        if res is None:
            frames.append((center, 0.0, 0, 0.0))
        else:
            strength, period, amp = res
            frames.append((center, strength, period, amp))

    # Build contiguous voiced runs allowing a 1-frame bridge.
    runs = []
    cur = []
    gaps = 0
    for idx, (_, strength, _, _) in enumerate(frames):
        if strength >= 0.50:
            cur.append(idx)
            gaps = 0
        elif cur and gaps == 0:
            gaps = 1
        elif cur:
            runs.append(cur)
            cur = []
            gaps = 0
    if cur:
        runs.append(cur)

    best_run = None
    best_score = -1.0
    for run in runs:
        peak_strength = max(frames[i][1] for i in run)
        if peak_strength < 0.55:
            continue
        score = sum(frames[i][1] * frames[i][3] for i in run)
        if score > best_score:
            best_score = score
            best_run = run

    if best_run is None:
        raise ValueError("The syllable needs a clear, sustained vowel.")

    strong_idx = max(best_run, key=lambda i: frames[i][1] * frames[i][3])
    anchor = frames[strong_idx][0]
    periods = [frames[i][2] for i in best_run if frames[i][2] > 0]
    base_period = int(round(float(np.median(periods))))
    v_start = max(0, frames[best_run[0]][0] - hop)
    v_end = min(len(audio), frames[best_run[-1]][0] + hop)
    if v_end - v_start < base_period * 2:
        v_start = max(0, anchor - base_period * 2)
        v_end = min(len(audio), anchor + base_period * 2)
    marks = _epoch_marks(audio, v_start, v_end, anchor, base_period)
    return v_start, v_end, base_period, marks


def _mark_position(progress, n_marks, stretch_ratio):
    """Traverse real vowel epochs linearly on short notes, or slow down through the core on long notes."""
    if n_marks <= 1:
        return 0
    if stretch_ratio <= 1.25 or n_marks < 6:
        pos = progress * (n_marks - 1)
    else:
        lo = max(0, int(round(0.20 * (n_marks - 1))))
        hi = min(n_marks - 1, int(round(0.80 * (n_marks - 1))))
        if hi <= lo:
            pos = progress * (n_marks - 1)
        else:
            enter = 0.18
            exit_ = 0.82
            if progress < enter:
                pos = (progress / enter) * lo
            elif progress > exit_:
                pos = hi + ((progress - exit_) / (1.0 - exit_)) * (n_marks - 1 - hi)
            else:
                phase = (progress - enter) / (exit_ - enter)
                # Traverse vowel changes once. Reversing them repeats diphthongs.
                wave_pos = 0.5 * (1.0 - math.cos(math.pi * phase))
                pos = lo + wave_pos * (hi - lo)
    return max(0, min(n_marks - 1, pos))


def _mark_index(progress, n_marks, stretch_ratio):
    return round(_mark_position(progress, n_marks, stretch_ratio))


def _crossfade_join(left, right, fade):
    if fade <= 0 or len(left) == 0 or len(right) == 0:
        return np.concatenate((left, right))
    f = min(fade, len(left), len(right))
    if f <= 0:
        return np.concatenate((left, right))
    t = np.linspace(0.0, 1.0, f, dtype=np.float64)
    w_out = np.cos(0.5 * np.pi * t)
    w_in = np.sin(0.5 * np.pi * t)
    overlap = left[-f:] * w_out + right[:f] * w_in
    return np.concatenate((left[:-f], overlap, right[f:]))


def _vowel_signature(audio):
    """Compare broad spectral bands, independent of recording level."""
    size = n.RATE // 25
    if len(audio) < size:
        return None
    windows = np.lib.stride_tricks.sliding_window_view(audio, size)[::size//2]
    power = np.median(abs(np.fft.rfft(windows * np.hanning(size)))**2, axis=0)
    bands = np.sqrt(np.add.reduceat(power[:160], [3, 14, 22, 32, 44, 60, 80, 104, 132]))
    return bands / max(1e-10, np.linalg.norm(bands))


def _singer_vowels(clips, base_dir, work):
    """Load only dedicated profile clips for this singer, once per render."""
    result = []
    for label in ("ah", "eh", "ee", "oh", "oo"):
        entry = _lookup_clip(clips, "sustain-" + label)
        if not entry:
            continue
        try:
            path, start, end = _resolve_clip(entry, base_dir)
            decode(path, work / "profile.wav", 1, start, end)
            audio = n.read_wav(work / "profile.wav")
            a, b, _, _ = analyze_vowel(audio)
            if b-a >= .45*n.RATE:
                core = audio[a:b]
                result.append((_vowel_signature(core), core))
        except (ValueError, OSError, subprocess.CalledProcessError):
            continue
    return result


def _blend_sustain(vowel, source, profile, midi, prev_midi):
    """Reinforce a stretched vowel only when a singer sample has similar tone."""
    signature = _vowel_signature(source)
    if signature is None:
        return
    similarity, sample = max(((float(signature @ sig), clip) for sig, clip in profile),
                             key=lambda pair: pair[0])
    if similarity < .85:
        return
    try:
        sung = sing_syllable(sample, len(vowel), midi, prev_midi)
    except ValueError:
        return
    # Align one pitch cycle near the center before mixing. Do not wrap either edge.
    period = round(n.RATE / (440 * 2**((midi-69)/12)))
    mid = len(vowel)//2
    a, b = mid-1200, mid+1200
    lags = np.correlate(sung[a-period:b+period], vowel[a:b], mode="valid")
    shift = int(np.argmax(lags))-period
    target = vowel[period:-period]
    donor = sung[period+shift:len(sung)-period+shift]
    gain = min(2., np.std(target) / max(np.std(donor), 1e-6))
    ramp = .38 * np.sin(np.linspace(0, np.pi, len(target)))**2
    target += ramp * (gain * donor - target)


def sing_syllable(audio, frames, midi, prev_midi=None, profile=None):
    """Formant-preserving multi-frame TD-PSOLA with vowel-anchored consonant transitions."""
    audio = np.asarray(audio, dtype=np.float64)
    peak_in = float(np.max(np.abs(audio))) if len(audio) else 0.0
    if peak_in < 1e-6:
        raise ValueError("Silent syllable.")
    hop = n.RATE // 100
    if len(audio) >= 2 * hop:
        n_frames = len(audio) // hop
        levels = np.sqrt(np.mean(audio[:n_frames * hop].reshape(n_frames, hop) ** 2, axis=1))
        rms_peak = float(levels.max())
        if rms_peak < 1e-5:
            raise ValueError("Silent syllable.")
        active_frames = np.flatnonzero(levels > max(0.001, rms_peak * 0.04))
        if not len(active_frames):
            raise ValueError("Silent syllable.")
        # Keep the strongest run (bridging short <=60 ms stop closures) so stray clicks before silence don't delay the vowel.
        runs = []
        run_start = int(active_frames[0])
        run_end = run_start
        for f in active_frames[1:]:
            fi = int(f)
            if fi - run_end <= 6:
                run_end = fi
            else:
                runs.append((run_start, run_end))
                run_start = run_end = fi
        runs.append((run_start, run_end))
        # A louder breath or fricative can precede the usable vowel. Prefer
        # the strongest run that actually contains a voiced section.
        for best_start, best_end in sorted(runs, key=lambda r: float(np.sum(levels[r[0]:r[1] + 1] ** 2)), reverse=True):
            start_idx = max(0, (best_start - 2) * hop)
            end_idx = min(len(audio), (best_end + 3) * hop)
            candidate = audio[start_idx:end_idx]
            try:
                analyze_vowel(candidate)
            except ValueError:
                continue
            audio = candidate
            break
        else:
            raise ValueError("The syllable needs a clear, sustained vowel.")
    else:
        active = np.flatnonzero(np.abs(audio) > peak_in * 0.025)
        if not len(active):
            raise ValueError("Silent syllable.")
        audio = audio[active[0]:active[-1] + 1]
    v_start, v_end, period, marks = analyze_vowel(audio)
    base_target = n.RATE / (440.0 * 2.0 ** ((midi - 69) / 12.0))

    max_edge = min(frames // 3, int(0.22 * n.RATE))
    attack = min(max_edge, v_start)
    release = min(max_edge, max(0, len(audio) - v_end))
    onset = audio[v_start - attack:v_start]
    coda = audio[v_end:v_end + release]

    fade = min(n.RATE // 60, max(0, frames // 10))
    fade_in_len = min(fade, attack) if attack > 0 else 0
    fade_out_len = min(fade, release) if release > 0 else 0
    # Crossfades shorten total length by fade_in_len + fade_out_len, so compensate in sustain.
    sustain = frames - attack - release + fade_in_len + fade_out_len
    if sustain < max(16, frames // 4):
        attack = min(attack, frames // 5)
        release = min(release, frames // 5)
        onset = audio[v_start - attack:v_start]
        coda = audio[v_end:v_end + release]
        fade_in_len = min(fade, attack) if attack > 0 else 0
        fade_out_len = min(fade, release) if release > 0 else 0
        sustain = frames - attack - release + fade_in_len + fade_out_len

    # Keep formant structure intact: never resample the grain on upward shifts.
    if base_target < period:
        radius = max(16, min(period, math.ceil(base_target)))
    else:
        # Keep adjacent windows overlapping even on large downward shifts.
        radius = max(period, math.ceil(.75 * base_target))
    window = np.hanning(2 * radius)
    win_len = len(window)
    padded = np.zeros(sustain + 2 * radius + 2, dtype=np.float64)
    weights = np.zeros_like(padded)

    vowel_span = max(1, marks[-1] - marks[0]) if len(marks) > 1 else period
    stretch_ratio = sustain / vowel_span
    note_seconds = frames / n.RATE
    use_vibrato = note_seconds > 0.55
    glide_semitones = 0.0
    glide_sec = 0.0
    if prev_midi is not None and prev_midi != midi:
        glide_semitones = max(-2.0, min(2.0, 0.35 * (prev_midi - midi)))
        glide_sec = min(0.055, note_seconds * 0.14)

    extended = np.pad(audio, radius)
    grains = [extended[pos:pos+win_len] for pos in marks]
    position = 0.0
    while position < sustain:
        progress = position / max(1.0, float(sustain))
        mark = _mark_position(progress, len(marks), stretch_ratio)
        left = int(mark)
        grain = grains[left]
        if mark > left:
            # Interpolate aligned epochs rather than repeating one then jumping.
            grain = grain + (mark-left) * (grains[left+1] - grain)

        weighted = grain * window
        start = int(position)
        fraction = position - start
        region = slice(start, start + win_len)
        following = slice(start + 1, start + win_len + 1)
        padded[region] += weighted * (1.0 - fraction)
        padded[following] += weighted * fraction
        weights[region] += window * (1.0 - fraction)
        weights[following] += window * fraction

        step = base_target
        t_sec = position / n.RATE
        cents = 0.0
        if glide_sec > 0.0 and t_sec < glide_sec:
            cents += glide_semitones * 100.0 * 0.5 * (1.0 + math.cos(math.pi * t_sec / glide_sec))
        if use_vibrato and t_sec > 0.28:
            ramp = min(1.0, (t_sec - 0.28) / 0.20)
            elapsed = t_sec - 0.28
            cents += ramp * (10.0 * math.sin(2.0 * math.pi * 5.1 * elapsed)
                             + 2.5 * math.sin(2.0 * math.pi * 3.3 * elapsed))
        if cents != 0.0:
            step = base_target * (2.0 ** (-cents / 1200.0))
        position += step

    region = slice(radius, radius + sustain)
    vowel = padded[region] / np.maximum(weights[region], 0.5)

    if profile and stretch_ratio > 1.5 and sustain >= .55*n.RATE:
        _blend_sustain(vowel, audio[v_start:v_end], profile, midi, prev_midi)

    result = _crossfade_join(onset, vowel, fade_in_len)
    result = _crossfade_join(result, coda, fade_out_len)
    if len(result) > frames:
        result = result[:frames]
    elif len(result) < frames:
        result = np.pad(result, (0, frames - len(result)))

    fade_in = min(n.RATE // 75, frames // 8)
    fade_out = min(n.RATE // 45, frames // 6)
    if fade_in > 1:
        result[:fade_in] *= np.linspace(0.0, 1.0, fade_in)
    if fade_out > 1:
        result[-fade_out:] *= np.linspace(1.0, 0.0, fade_out)
    peak = float(np.max(np.abs(result)))
    if peak < 0.001:
        raise ValueError("The syllable has no usable vowel.")
    return (result * (0.28 / peak)).astype(np.float32)


def _lookup_clip(clips, lyric):
    """Exact match first, then case-insensitive fallback for assigned singer clips."""
    if not isinstance(clips, dict):
        return None
    if lyric in clips:
        return clips[lyric]
    target = str(lyric).strip().casefold()
    for key, value in clips.items():
        if str(key).strip().casefold() == target:
            return value
    return None


def refine_attacks(audio, grid, period):
    """Align isolated attacks without pulling the grid toward unrelated notes."""
    refined = grid.copy()
    radius = round(min(.08, period / 6) * n.RATE)
    for i, beat in enumerate(grid):
        center = round(beat * n.RATE)
        start = max(0, center - radius)
        window = np.abs(audio[start:center + radius])
        peak = window.max(initial=0)
        if peak < .001:
            continue
        hits = np.flatnonzero(window > peak * .1)
        if hits[-1] - hits[0] < .04 * n.RATE and hits[0] > 0:
            refined[i] = (start + hits[0]) / n.RATE
    # Keep the smooth phase estimate for dense or irregular material.
    if np.count_nonzero(refined != grid) < .8 * len(grid):
        return grid
    return refined if np.all(np.diff(refined) > 0) else grid


def backing_grid(audio):
    """Estimate a dominant pulse, then track slow phase drift in overlapping windows."""
    hop = n.RATE // 100
    if len(audio) < 6 * n.RATE:
        raise ValueError("Choose at least six seconds of backing with a clear pulse.")
    frames = np.lib.stride_tricks.sliding_window_view(audio, 4 * hop)[::hop]
    window = np.hanning(4 * hop)
    flux = []
    for i in range(0, len(frames)-1, 512):
        spectrum = np.log1p(2 * abs(np.fft.rfft(frames[i:i+513] * window)))
        flux.extend(np.maximum(0, np.diff(spectrum, axis=0)).mean(axis=1))
    onset = np.asarray(flux)
    onset -= onset.mean()
    size = 1 << (8 * len(onset) - 1).bit_length()
    power = abs(np.fft.rfft(onset, size))
    freq = np.fft.rfftfreq(size, .01)
    band = np.flatnonzero((freq >= 1) & (freq <= 190/60))
    peak = band[np.argmax(power[band])]
    if power[peak] < max(.01, 4 * np.median(power[band]), 2.8 * np.linalg.norm(onset)):
        raise ValueError("No clear steady pulse found. Set BPM manually or import a guide melody.")
    bpm = round(float(freq[peak] * 60), 2)
    period = 60 / bpm
    times = (np.arange(len(onset)) + 3) / 100
    carrier = onset * np.exp(2j * np.pi * times / period)
    centers = np.arange(0, len(audio)/n.RATE + 1, 1.)
    phases = []
    for center in centers:
        lo, hi = max(0, int((center-5)*100)), int((center+5)*100)
        segment = carrier[lo:hi]
        pulse = np.sum(segment * (1 + np.cos(np.pi * (times[lo:hi]-center)/5)))
        phases.append(np.angle(pulse) if abs(pulse) > 1.5*np.linalg.norm(segment) else np.nan)
    valid = np.isfinite(phases)
    if not valid.any():
        raise ValueError("Pulse is too irregular. Try a guide melody.")
    shifts = np.unwrap(np.array(phases)[valid]) / (2*np.pi)
    shifts -= np.floor(shifts[0])
    ticks = np.arange(0, len(audio)/n.RATE, period)
    grid = ticks + period * np.interp(ticks, centers[valid], shifts)
    grid = grid[grid <= len(audio)/n.RATE]
    return bpm, refine_attacks(audio, grid, period)


def suggest_instrumentals(audio, grid):
    """Suggest quiet edges and a contrasting internal break in source seconds."""
    if len(grid) < 33:
        return []
    bars = grid[::4]
    levels = np.array([np.std(audio[round(a*n.RATE):round(b*n.RATE)])
                       for a, b in zip(bars, bars[1:])])
    typical = np.median(levels)
    if typical < .0001:
        return []
    regions = []
    if levels[:2].mean() < .8 * typical:
        regions.append([0., round(float(bars[2]), 3)])
    dips = []
    for i in range(3, len(levels)-3):
        nearby = min(levels[i-2:i].mean(), levels[i+1:i+3].mean())
        if levels[i] < .65 * nearby:
            dips.append((levels[i]/nearby, i))
    if dips:
        _, i = min(dips)
        regions.append([round(float(bars[i]), 3), round(float(bars[i+1]), 3)])
    if levels[-2:].mean() < .8 * levels[-5:-2].mean():
        regions.append([round(float(bars[-3]), 3), len(audio)/n.RATE])
    return regions


def vocal_windows(score, grid, first):
    """Keep only whole beat intervals outside all marked source-time ranges."""
    trim = float(score.get("backingStart", 0))
    allowed = np.arange(len(grid)-1) >= first
    for region in score.get("instrumentals", []):
        if not isinstance(region, list) or len(region) != 2:
            raise ValueError("Each instrumental needs a start and end time.")
        a, b = map(float, region)
        if not math.isfinite(a+b) or not 0 <= a < b:
            raise ValueError("Instrumental end must be after its non-negative start.")
        allowed &= (grid[1:] <= a-trim) | (grid[:-1] >= b-trim)
    edges = np.flatnonzero(np.diff(np.r_[False, allowed, False]))
    return [grid[a:b+1] for a, b in edges.reshape(-1, 2)]


class BeatTimeline:
    """Map fractional beats to seconds relative to beat zero, including beyond the grid."""

    def __init__(self, score):
        self.period = 60 / float(score["bpm"])
        self.grid = np.asarray(score.get("beatGrid", []), dtype=float)
        if self.grid.ndim != 1 or (self.grid.size and (
                self.grid.size < 2 or self.grid[0] != 0 or
                not np.isfinite(self.grid).all() or np.any(np.diff(self.grid) <= 0))):
            raise ValueError("Beat times must start at zero and increase.")

    def seconds(self, beat):
        if not self.grid.size:
            return beat * self.period
        index = max(0, min(math.floor(beat), len(self.grid)-2))
        return float(self.grid[index] + (beat-index) * (self.grid[index+1]-self.grid[index]))

    def beat(self, seconds):
        if not self.grid.size:
            return seconds / self.period
        index = max(0, min(np.searchsorted(self.grid, seconds)-1, len(self.grid)-2))
        return float(index + (seconds-self.grid[index]) / (self.grid[index+1]-self.grid[index]))


def match_backing(score, audio):
    """Place lines near four-beat boundaries, retaining the requested lead-in."""
    bpm, grid = backing_grid(audio)
    phrases = [p for p in score["phrases"] if p["notes"]]
    if not phrases or len(grid) < 2:
        raise ValueError("Add lyrics and allow more backing time.")
    lead = float(score.get("offset", 0)) + BeatTimeline(score).seconds(float(phrases[0]["notes"][0]["beat"]))
    first = int(np.argmin(abs(grid - lead)))
    windows = vocal_windows(score, grid, first)
    notes = [note for phrase in phrases for note in phrase["notes"]]
    if not windows:
        raise ValueError("No beats available for singing. Shorten the instrumental regions.")
    # Assign lines to available sections, preferring nearby phrase breaks.
    if len(windows) > len(notes):
        windows = sorted(sorted(windows, key=len, reverse=True)[:len(notes)], key=lambda w: w[0])
    boundaries = np.cumsum([len(p["notes"]) for p in phrases])
    spans = np.cumsum([len(w)-1 for w in windows])
    left = 0
    origin = float(grid[0])
    beat_grid = (grid-origin).tolist()
    timeline = BeatTimeline(dict(bpm=bpm, beatGrid=beat_grid))
    for i, window in enumerate(windows):
        target = len(notes)*spans[i]/spans[-1]
        nearest = int(boundaries[np.argmin(abs(boundaries-target))])
        right = nearest if abs(nearest-target) <= 2 else round(target)
        right = min(len(notes)-len(windows)+i+1, max(left+1, right))
        cuts = [left, *(int(k) for k in boundaries if left < k < right), right]
        groups = [dict(notes=notes[a:b]) for a,b in zip(cuts, cuts[1:])]
        if len(groups) >= len(window):
            groups = [dict(notes=notes[left:right])]
        _fit_window(groups, window, timeline, origin)
        left = right
    last = notes[-1]
    finish = origin + timeline.seconds(last["beat"] + last["beats"])
    return dict(phrases=score["phrases"], bpm=bpm, offset=origin, beatGrid=beat_grid,
                entrance=round(float(windows[0][0]), 2), finish=round(float(finish), 2))


def _fit_window(phrases, grid, timeline, origin):
    first = 0
    span = len(grid)-1
    counts = np.array([len(p["notes"]) for p in phrases])
    if span < len(phrases) or grid[-1]-grid[first] < counts.sum()*.11:
        raise ValueError("Allow more time after the first note or shorten the lyrics.")
    stride = 4 if span >= 4*len(phrases) else 1
    cuts = [first]
    for i, fraction in enumerate(np.cumsum(counts)[:-1]/counts.sum()):
        target = first + stride * round(span * fraction / stride)
        cuts.append(min(grid.size-1-(len(phrases)-1-i)*stride, max(cuts[-1]+stride, target)))
    cuts.append(len(grid)-1)
    for phrase, a, b in zip(phrases, cuts, cuts[1:]):
        notes = phrase["notes"]
        weights = np.array([_syllable_weight(note.get("lyric")) for note in notes])
        units = 4*(b-a)
        # Keep a breath between lines and round syllable entrances to subdivisions.
        if units >= 4*len(notes):
            units -= 2
        edges = np.rint(units * np.r_[0, np.cumsum(weights)] / weights.sum())
        if np.min(np.diff(edges)) * np.min(np.diff(grid)) / 4 < .101:
            edges = np.linspace(0, units, len(notes)+1)
        stamps = np.interp(a + edges/4, np.arange(len(grid)), grid)
        for note, start, end in zip(notes, stamps, stamps[1:]):
            if end-start < .101:
                raise ValueError("Lyrics are too dense for this backing. Try fewer syllables.")
            beat = timeline.beat(start-origin)
            note.update(beat=beat, beats=timeline.beat(min(start+12, end)-origin)-beat)


def fit_timing(score):
    """Repair timing globally or for a single phraseIndex. Preserve internal rests."""
    bpm = float(score["bpm"])
    offset = float(score.get("offset", 0))
    seconds = float(score["seconds"])
    if not 30 <= bpm <= 300 or not 0 <= offset < seconds or not math.isfinite(seconds):
        raise ValueError("Set BPM to 30–300 and place beat zero inside the trimmed track.")
    if score.get("gridOnly") or score.get("matchBacking"):
        start = float(score.get("backingStart", 0))
        with tempfile.TemporaryDirectory() as work:
            wav = Path(work) / "grid.wav"
            decode(score["backing"], wav, 1, start, start + seconds)
            audio = n.read_wav(wav)[:round(seconds*n.RATE)]
            if score.get("gridOnly"):
                bpm, grid = backing_grid(audio)
                return dict(bpm=bpm, offset=float(grid[0]), beatGrid=(grid-grid[0]).tolist())
            if score.get("suggestOnly"):
                _, grid = backing_grid(audio)
                return {"instrumentals": [[a+start, b+start] for a,b in suggest_instrumentals(audio, grid)]}
            result = match_backing(score, audio)
            if score.get("timingOnly"):
                result["phrases"] = [{"notes": [dict(beat=x["beat"], beats=x["beats"]) for x in p["notes"]]}
                                     for p in result["phrases"]]
            return result
    timeline = BeatTimeline(score)
    if "tempoFactor" in score:
        factor = score["tempoFactor"]
        if factor not in (.5, 2) or not 30 <= bpm * factor <= 300:
            raise ValueError("The adjusted tempo must be between 30 and 300 BPM.")
        grid = timeline.grid
        if grid.size and factor == .5:
            grid = grid[::2]
            if len(grid) < 2:
                grid = np.array([0, timeline.seconds(2)])
        elif grid.size:
            grid = np.interp(np.arange(2*len(grid)-1)/2, np.arange(len(grid)), grid)
        return dict(bpm=bpm*factor, offset=offset, beatGrid=grid.tolist())
    available = round(seconds * n.RATE) - round(offset * n.RATE)
    minimum = n.RATE // 10
    phrases = score["phrases"]
    phrase_index = score.get("phraseIndex")
    if phrase_index is not None:
        if isinstance(phrase_index, bool) or not isinstance(phrase_index, int) or not 0 <= phrase_index < len(phrases):
            raise ValueError("Invalid phrase index for timing.")
        notes = phrases[phrase_index]["notes"]
        min_cursor = 0
        if phrase_index > 0 and phrases[phrase_index - 1]["notes"]:
            prev_last = phrases[phrase_index - 1]["notes"][-1]
            min_cursor = max(0, round(timeline.seconds(float(prev_last["beat"]) + float(prev_last["beats"])) * n.RATE))
        max_cursor = available
        if phrase_index + 1 < len(phrases) and phrases[phrase_index + 1]["notes"]:
            next_first = phrases[phrase_index + 1]["notes"][0]
            max_cursor = min(available, round(timeline.seconds(float(next_first["beat"])) * n.RATE))
        span = max_cursor - min_cursor
        if not notes or span < minimum * len(notes):
            if phrase_index + 1 < len(phrases):
                raise ValueError(
                    f"Not enough room before Phrase {phrase_index + 2}. "
                    "Move later phrases later or use Repair timing."
                )
            raise ValueError(
                f"Allow at least {len(notes)*.1:.2f} s after beat zero. "
                "Extend the trim or shorten the lyrics."
            )
        _repair_notes(notes, timeline, min_cursor, max_cursor)
        return {"phrases": phrases}
    notes = [note for phrase in phrases for note in phrase["notes"]]
    if not notes or available < minimum * len(notes):
        raise ValueError(f"Allow at least {len(notes)*.1:.2f} s after beat zero. Extend the trim or shorten the lyrics.")
    _repair_notes(notes, timeline, 0, available)
    return {"phrases": phrases}


def _repair_notes(notes, timeline, start, end):
    minimum = n.RATE // 10
    lengths, rests = [], []
    cursor = start
    for note in notes:
        beat = float(note["beat"])
        onset = timeline.seconds(beat)
        duration = timeline.seconds(beat + float(note["beats"])) - onset
        rest = max(0, round(onset * n.RATE) - cursor)
        length = max(minimum, min(12*n.RATE, round(duration * n.RATE)))
        rests.append(rest)
        lengths.append(length)
        cursor += rest + length
    if cursor > end:
        required = minimum * len(notes)
        factor = (end - start - required) / (cursor - start - required)
        lengths = [minimum + int((value-minimum)*factor) for value in lengths]
        rests = [int(value*factor) for value in rests]
    cursor = start
    for note, rest, length in zip(notes, rests, lengths):
        cursor += rest
        beat = timeline.beat(cursor / n.RATE)
        cursor += length
        note.update(beat=beat, beats=timeline.beat(cursor / n.RATE)-beat)


def schedule(score, length):
    bpm = float(score["bpm"])
    offset = float(score.get("offset", 0))
    if not 30 <= bpm <= 300 or not math.isfinite(offset):
        raise ValueError("Use a tempo of 30–300 BPM and a finite offset.")
    timeline = BeatTimeline(score)
    previous = 0
    for p, phrase in enumerate(score["phrases"], 1):
        voice = phrase.get("voice", score["defaultVoice"])
        for i, note in enumerate(phrase["notes"], 1):
            beat, duration = float(note["beat"]), float(note["beats"])
            midi = note["midi"]
            if not math.isfinite(beat + duration) or type(midi) is not int or not 40 <= midi <= 81:
                raise ValueError("Use finite beat positions and MIDI pitches from 40 to 81.")
            if not isinstance(note["lyric"], str) or not note["lyric"].strip():
                raise ValueError("Each note needs a syllable.")
            start = round((offset + timeline.seconds(beat)) * n.RATE)
            end = round((offset + timeline.seconds(beat + duration)) * n.RATE)
            label = f'Phrase {p}, note {i} “{note["lyric"]}”'
            if start < 0:
                raise ValueError(f"{label} starts before the track. Move beat zero or use Fit timing.")
            if start < previous:
                raise ValueError(f"{label} overlaps the previous note by {(previous-start)/n.RATE:.3f} s. Use Fit timing for non-overlapping notes.")
            if not .1 * n.RATE <= end - start <= 12 * n.RATE:
                raise ValueError(f"{label} lasts {(end-start)/n.RATE:.3f} s. Use Fit timing or set its length to 0.1–12 s.")
            if end > length:
                raise ValueError(f"{label} ends at {end/n.RATE:.3f} s. The trim lasts {length/n.RATE:.3f} s. Extend it or use Fit timing.")
            previous = end
            yield start, end, midi, voice, note["lyric"]


def _resolve_clip(entry, base_dir):
    if isinstance(entry, str):
        path = Path(entry)
        return (path if path.is_absolute() else base_dir / path), None, None
    if isinstance(entry, dict) and isinstance(entry.get("file"), str):
        path = Path(entry["file"])
        start, end = _validate_trim(entry.get("start"), entry.get("end"))
        return (path if path.is_absolute() else base_dir / path), start, end
    raise ValueError("Each voice lyric entry must be a file path or {file, start, end} object.")


class MissingSyllable(ValueError):
    pass


def recording_hint(lyric):
    text = lyric.strip()
    if text.casefold() == "i":
        return "Sing “eye” and hold the vowel before closing the sound."
    if not re.search("[aeiouyаеёиоуыэюя]", text.casefold()):
        return f"Sing “{text}ah” with a short ah to give the sound pitch."
    return f"Sing “{text}” and hold its vowel for about a second."


def spoken_lyric(reader, reference, lyric, work, cancel_check=None):
    """Use the local narration model for pronunciation, then fit its vowel to the note."""
    _check_cancel(cancel_check)
    source = Path(reference["audio"])
    transcript = n.clean(reference["text"])
    if not transcript:
        raise ValueError("A singing voice needs the exact transcript of its reference.")
    language = "ru" if re.search(r"[А-Яа-яЁё]", lyric) else "en"
    key = n.digest(n.REV, "sing-word-v1", source.read_bytes(), transcript, language, lyric)
    path = n.CACHE / ("sing-" + key + ".wav")
    if path.exists():
        return n.read_wav(path)
    sample = work / "reference.wav"
    decode(source, sample, 1)
    reader.ref, reader.script = sample, transcript
    if reader.model is None:
        reader.load(local_only=True)
    for attempt in range(2):
        _check_cancel(cancel_check)
        try:
            audio = reader(language, lyric, (int(key[:8], 16) + attempt) % 2**32)
            analyze_vowel(audio)
        except ValueError as exc:
            if str(exc) != "The model returned no audio." and "clear, sustained vowel" not in str(exc):
                raise
            continue
        n.write_wav(path, [audio])
        return n.read_wav(path)
    raise MissingSyllable(f"Could not generate usable audio for “{lyric}” after two attempts. Try a longer syllable or supply a clip.")


def phrase_parts(audio, count):
    """Use quiet valleys near expected syllable boundaries, rejecting weak matches."""
    hop = n.RATE // 100
    rms = np.sqrt(np.mean(np.pad(audio, (0, -len(audio) % hop)).reshape(-1, hop)**2, axis=1))
    envelope = np.convolve(rms, [.25, .5, .25], mode="same")
    active = np.flatnonzero(envelope > max(.001, envelope.max() * .04))
    if not len(active):
        return []
    lo, hi = int(active[0]), int(active[-1])+1
    spacing = (hi-lo)/count
    if not 8 <= spacing <= 100:
        return []
    cuts = [max(0, lo-3)]
    for i in range(1, count):
        center = lo+i*spacing
        candidates = np.arange(round(center-.4*spacing), round(center+.4*spacing)+1)
        candidates = candidates[candidates >= cuts[-1]+7]
        if not len(candidates):
            return []
        cost = envelope[candidates]/envelope.max() + .5*((candidates-center)/spacing)**2
        cut = int(candidates[np.argmin(cost)])
        radius = round(spacing*.55)
        peak = min(envelope[cuts[-1]:cut].max(), envelope[cut:cut+radius].max())
        if envelope[cut] > .75*peak:
            return []
        cuts.append(cut)
    cuts.append(hi+3)
    parts = [audio[a*hop:b*hop] for a,b in zip(cuts, cuts[1:])]
    for part in parts:
        try:
            analyze_vowel(part)
        except ValueError:
            return []
    return parts


def _syllable_weight(label):
    """Estimate relative duration weight for a syllable in [0.65, 2.5]."""
    text = re.sub(r"[^\w]", "", str(label or "").casefold())
    if not text:
        return 1.0
    vowels = re.findall(r"[aeiouyаеёиоуыэюя]+", text)
    vowel_len = sum(len(v) for v in vowels)
    consonants = max(0, len(text) - vowel_len)
    weight = 0.45 + 0.35 * len(vowels) + 0.12 * min(consonants, 6) + 0.12 * max(0, vowel_len - 1)
    return max(0.65, min(2.5, weight))


def _speech_features(audio):
    """Compute 10 ms RMS, vocal-band spectral flux, and voicing strength."""
    hop = n.RATE // 100  # 240 samples = 10 ms
    win = 512
    n_frames = len(audio) // hop
    if n_frames < 4:
        return None
    rms_raw = np.sqrt(np.mean(audio[:n_frames * hop].reshape(n_frames, hop) ** 2, axis=1))
    rms = np.convolve(rms_raw, [0.25, 0.5, 0.25], mode="same")

    # Hann-windowed log-magnitude spectral flux over ~150-4500 Hz
    hann = np.hanning(win)
    freqs = np.fft.rfftfreq(win, 1.0 / n.RATE)
    band = (freqs >= 150.0) & (freqs <= 4500.0)
    padded = np.pad(audio[:n_frames * hop], (win // 2, win // 2))
    idx = np.arange(n_frames)[:, None] * hop + np.arange(win)[None, :]
    frames = padded[idx] * hann
    mag = np.log1p(np.abs(np.fft.rfft(frames, axis=1)[:, band]))
    flux = np.zeros(n_frames, dtype=np.float64)
    if n_frames > 1:
        flux[1:] = np.sum(np.abs(np.diff(mag, axis=0)), axis=1)

    # Voicing strength sampled every 20 ms with a 40 ms window, interpolated to 10 ms
    pitch_win = n.RATE // 25  # 960 samples = 40 ms
    low, high = n.RATE // 500, n.RATE // 75
    sample_positions = list(range(0, max(1, n_frames - 1), 2))
    sample_vals = []
    for f in sample_positions:
        center = f * hop + hop // 2
        a = center - pitch_win // 2
        b = a + pitch_win
        if a < 0 or b > len(audio):
            sample_vals.append(0.0)
            continue
        est = _frame_pitch(audio[a:b], low, high)
        sample_vals.append(est[0] if est is not None else 0.0)
    voiced = np.interp(np.arange(n_frames), sample_positions, sample_vals)
    return rms, flux, voiced, hop


def _align_cut_frames(audio, labels):
    """Find DP syllable boundaries in 10 ms frames, or return None if unclear."""
    audio = np.asarray(audio, dtype=np.float64)
    count = len(labels)
    if count < 1 or not len(audio) or not np.isfinite(audio).all():
        return None
    feats = _speech_features(audio)
    if feats is None:
        return None
    rms, flux, voiced, hop = feats
    rms_max = float(rms.max())
    if rms_max < 0.001:
        return None
    active = np.flatnonzero(rms > max(0.001, 0.03 * rms_max))
    if not len(active):
        return None
    lo, hi = int(active[0]), int(active[-1]) + 1
    span = hi - lo
    if count == 1:
        return [lo, hi], hop

    if not (7 * count <= span <= 130 * count):
        return None

    # Normalize flux and RMS inside active region using 95th percentile as scale
    flux_seg = flux[lo:hi]
    rms_seg = rms[lo:hi]
    flux_scale = float(np.percentile(flux_seg, 95)) or 1.0
    rms_scale = float(np.percentile(rms_seg, 95)) or 1.0
    flux_norm = np.clip(flux / flux_scale, 0.0, 2.0)
    rms_norm = np.clip(rms / rms_scale, 0.0, 1.5)
    boundary = 0.55 * flux_norm + 0.35 * (1.0 - np.clip(rms_norm, 0.0, 1.0)) + 0.20 * (1.0 - voiced)

    voiced_flag = (voiced >= 0.45).astype(np.int32)
    voiced_prefix = np.zeros(len(voiced_flag) + 1, dtype=np.int32)
    voiced_prefix[1:] = np.cumsum(voiced_flag)

    weights = np.array([_syllable_weight(lbl) for lbl in labels], dtype=np.float64)
    exp_lens = span * (weights / weights.sum())
    min_lens = [max(7, int(round(0.40 * e))) for e in exp_lens]
    max_lens = [min(130, max(12, int(round(2.20 * e)))) for e in exp_lens]

    # Exact DP partitioning [lo, hi] into `count` segments
    neg_inf = -1e18
    dp = np.full((count + 1, hi + 1), neg_inf, dtype=np.float64)
    back = np.full((count + 1, hi + 1), -1, dtype=np.int32)
    dp[0, lo] = 0.0

    for k in range(count):
        e_k = float(exp_lens[k])
        denom = max(e_k, 8.0)
        lo_len = min_lens[k]
        hi_len = max_lens[k]
        # Remaining minimum length after segment k
        rem_min = sum(min_lens[k + 1:])
        rem_max = sum(max_lens[k + 1:])
        end_min = max(lo + sum(min_lens[:k + 1]), hi - rem_max)
        end_max = min(hi - rem_min, lo + sum(max_lens[:k + 1]))
        if k == count - 1:
            end_min = end_max = hi
        for cur in range(end_min, end_max + 1):
            p_start = max(lo, cur - hi_len)
            p_end = min(cur - lo_len, hi)
            if p_end < p_start:
                continue
            b_score = float(boundary[cur]) if (k < count - 1 and cur < len(boundary)) else 0.0
            best_val = neg_inf
            best_prev = -1
            for prev in range(p_start, p_end + 1):
                if dp[k, prev] <= neg_inf * 0.5:
                    continue
                seg_len = cur - prev
                dur_pen = 1.35 * (((seg_len - e_k) / denom) ** 2)
                has_voice = voiced_prefix[cur] > voiced_prefix[prev]
                v_pen = 0.0 if has_voice else 2.5
                score = dp[k, prev] + b_score - dur_pen - v_pen
                if score > best_val:
                    best_val = score
                    best_prev = prev
            dp[k + 1, cur] = best_val
            back[k + 1, cur] = best_prev

    if dp[count, hi] <= neg_inf * 0.5:
        return None

    cuts = [hi]
    pos = hi
    for k in range(count, 0, -1):
        prev = int(back[k, pos])
        if prev < 0:
            return None
        cuts.append(prev)
        pos = prev
    cuts.reverse()

    # Uniform-signal honesty guard: verify interior cuts sit on genuine transitions
    interior = cuts[1:-1]
    if interior:
        median_flux = float(np.median(flux_seg))
        flux_max = float(flux_seg.max())
        strong = 0
        for i, cut in enumerate(interior, 1):
            left_start = max(cuts[i - 1], cut - 12)
            right_end = min(cuts[i + 1], cut + 12)
            left_peak = float(rms[left_start:cut].max()) if cut > left_start else float(rms[cut])
            right_peak = float(rms[cut:right_end].max()) if right_end > cut else float(rms[cut])
            has_dip = rms[cut] < 0.88 * min(left_peak, right_peak)
            has_flux = flux[cut] > 0.08 * flux_max and (
                (median_flux > 1e-4 and flux[cut] > 1.35 * median_flux)
                or (median_flux <= 1e-4 and flux[cut] > 0.25)
            )
            has_voicing_drop = voiced[cut] < 0.45
            if has_dip or has_flux or has_voicing_drop:
                strong += 1
        if strong < math.ceil(len(interior) / 2):
            return None

    return cuts, hop


def align_syllable_bounds(audio, labels):
    """Return [{start, end, lyric}, ...] in seconds using connected-speech alignment."""
    audio = np.asarray(audio, dtype=np.float64)
    if not labels:
        return []
    res = _align_cut_frames(audio, labels)
    if res is None:
        return []
    cuts, hop = res
    n_samples = len(audio)
    bounds = []
    for i, (a, b) in enumerate(zip(cuts, cuts[1:])):
        pad_a = max(0, (a - 2) * hop) if i == 0 else max(0, a * hop)
        pad_b = min(n_samples, (b + 2) * hop) if i == len(labels) - 1 else min(n_samples, b * hop)
        part = audio[pad_a:pad_b]
        try:
            analyze_vowel(part)
        except ValueError:
            return []
        bounds.append({
            "start": round(pad_a / n.RATE, 3),
            "end": round(pad_b / n.RATE, 3),
            "lyric": labels[i],
        })
    return bounds


def align_syllables(audio, labels):
    """Split connected speech audio into validated per-syllable arrays."""
    audio = np.asarray(audio, dtype=np.float64)
    if not labels:
        return []
    if len(labels) == 1:
        try:
            analyze_vowel(audio)
        except ValueError:
            return []
        return [audio]
    bounds = align_syllable_bounds(audio, labels)
    if len(bounds) != len(labels):
        return []
    parts = [audio[round(b["start"] * n.RATE):round(b["end"] * n.RATE)] for b in bounds]
    return parts


def align_clip_regions_file(source, text):
    """Align a reviewed transcript to syllable regions in a local audio file."""
    text = str(text or "").strip()
    if not text:
        raise ValueError("Enter or suggest a transcript first.")
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "recording.wav"
        decode(source, path, 1)
        audio = n.read_wav(path)
    if len(audio) > 180 * n.RATE:
        raise ValueError("Use a recording up to three minutes long.")
    fitted = fit_lyrics(text, [])["phrases"]
    labels = [note["lyric"] for phrase in fitted for note in phrase["notes"]]
    if not labels:
        raise ValueError("Enter or suggest a transcript first.")
    if len(labels) > 64:
        raise ValueError("Align up to 64 syllables at a time.")
    try:
        silence_regions = suggest_clip_regions(audio)["regions"]
        if len(silence_regions) == len(labels):
            return {
                "regions": [
                    {"start": round(r["start"], 3), "end": round(r["end"], 3), "lyric": label}
                    for r, label in zip(silence_regions, labels)
                ]
            }
    except ValueError:
        pass
    bounds = align_syllable_bounds(audio, labels)
    if not bounds:
        raise ValueError(
            "Could not align that transcript to clear syllable boundaries. "
            "Check the transcript or use Suggest regions and adjust manually."
        )
    return {"regions": bounds}


def _align_phrase_audio(audio, word_syllables):
    """Align a spoken/sung phrase into syllable slices using word pauses and phonetic DP."""
    audio = np.asarray(audio, dtype=np.float64)
    flat = [s for w in word_syllables for s in w]
    if not flat:
        return []
    if len(flat) == 1:
        try:
            analyze_vowel(audio)
        except ValueError:
            return []
        return [audio]
    try:
        regions = suggest_clip_regions(audio)["regions"]
    except ValueError:
        regions = []
    if len(regions) == len(flat):
        parts = [audio[round(r["start"] * n.RATE):round(r["end"] * n.RATE)] for r in regions]
        try:
            for part in parts:
                analyze_vowel(part)
            return parts
        except ValueError:
            pass
    if len(word_syllables) > 1 and len(regions) == len(word_syllables):
        out = []
        ok = True
        for region, syls in zip(regions, word_syllables):
            word_audio = audio[round(region["start"] * n.RATE):round(region["end"] * n.RATE)]
            if len(syls) == 1:
                try:
                    analyze_vowel(word_audio)
                    out.append(word_audio)
                except ValueError:
                    ok = False
                    break
            else:
                sub = align_syllables(word_audio, syls)
                if not sub:
                    sub = phrase_parts(word_audio, len(syls))
                if len(sub) != len(syls):
                    ok = False
                    break
                out.extend(sub)
        if ok and len(out) == len(flat):
            return out
    parts = align_syllables(audio, flat)
    if parts:
        return parts
    return phrase_parts(audio, len(flat))


def recorded_parts(reference, text, count_or_labels, work, word_syllables=None):
    """Reuse the actual performance only when the complete words match."""
    def words(value):
        return re.findall(r"[^\W_]+(?:'[^\W_]+)*", value.casefold().replace("’", "'"))

    expected = words(text)
    if not expected or words(reference["text"]) != expected:
        return []
    if isinstance(count_or_labels, int):
        labels = [f"s{i}" for i in range(count_or_labels)]
    else:
        labels = list(count_or_labels)
    if word_syllables is None:
        word_syllables = [[lbl] for lbl in labels]
    if not labels:
        return []
    path = work / f"performance-{uuid.uuid4().hex}.wav"
    try:
        decode(reference["audio"], path, 1)
        audio = n.read_wav(path)
    finally:
        path.unlink(missing_ok=True)
    return _align_phrase_audio(audio, word_syllables)


def phrase_samples(score, reader, work, cancel_check=None, progress=None):
    _check_cancel(cancel_check)
    text = score.get("phraseText")
    if not text or not score.get("references"):
        return {}
    lines = [line.strip() for line in text.splitlines() if re.search(r"[^\W_]", line)]
    dicts = _lyric_dictionaries()
    line_words_list = [_split_line_words(line, dicts) for line in lines]
    fitted = fit_lyrics(text, [])["phrases"]
    samples = {}
    offset = 0
    phrases = score["phrases"]
    singers = {p.get("voice", score["defaultVoice"]) for p in phrases}
    # A single recording may cover several lines. Never carry it across singers.
    if len(phrases) == len(lines) == len(fitted) and len(lines) > 1 and len(singers) == 1:
        singer = next(iter(singers))
        ref = score["references"].get(singer)
        labels = [[n["lyric"] for n in p["notes"]] for p in phrases]
        flat = [label for line in labels for label in line]
        exact = {} if singer in score.get("phraseVoices", []) else score.get("voices", {}).get(singer, {})
        if (ref and len(flat) <= 24 and any(_lookup_clip(exact, label) is None for label in flat)
                and labels == [[n["lyric"] for n in p["notes"]] for p in fitted]):
            all_words = [w for lw in line_words_list for w in lw]
            parts = recorded_parts(ref, re.sub(r"(?<=\w)-(?=\w)", "", text), flat, work, word_syllables=all_words)
            if parts:
                return {i: (part, "recording") for i, part in enumerate(parts) if _lookup_clip(exact, flat[i]) is None}
    for phrase_index, (line, line_words, expected, phrase) in enumerate(zip(lines, line_words_list, fitted, phrases)):
        _check_cancel(cancel_check)
        if progress: progress(phrase_index, len(phrases), "Preparing phrases")
        labels = [note["lyric"] for note in phrase["notes"]]
        voice = phrase.get("voice", score["defaultVoice"])
        reference = score["references"].get(voice)
        start = offset
        offset += len(labels)
        if not reference or not 1 <= len(labels) <= 24 or len(line) > 250:
            continue
        if labels != [note["lyric"] for note in expected["notes"]]:
            continue
        clips = {} if voice in score.get("phraseVoices", []) else score.get("voices", {}).get(voice, {})
        if all(_lookup_clip(clips, label) is not None for label in labels):
            continue
        spoken = re.sub(r"(?<=\w)-(?=\w)", "", line)
        parts = recorded_parts(reference, spoken, labels, work, word_syllables=line_words)
        source_kind = "recording"
        if not parts:
            if len(labels) == 1:
                continue
            try:
                audio = spoken_lyric(reader, reference, spoken, work, cancel_check=cancel_check)
            except ValueError as exc:
                if "Could not generate usable audio" in str(exc):
                    continue
                raise
            parts = _align_phrase_audio(audio, line_words)
            source_kind = "tts-phrase"
        for index, part in enumerate(parts, start):
            if _lookup_clip(clips, labels[index-start]) is None:
                samples[index] = (part, source_kind)
    return samples


def render_score(score, base_dir, backing, output, reader=None, cancel_check=None, progress=None, request_clip=None):
    if not score.get("references"):
        return _render_score(score, base_dir, backing, output, reader, cancel_check=cancel_check, progress=progress, request_clip=request_clip)
    n.CACHE.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (n.ROOT / "running").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another narration is already running.") from None
        return _render_score(score, base_dir, backing, output, reader or n.Reader(None, None), cancel_check=cancel_check, progress=progress, request_clip=request_clip)


def _render_score(score, base_dir, backing, output, reader, cancel_check=None, progress=None, request_clip=None):
    base_dir = Path(base_dir)
    backing = Path(backing)
    output = Path(output)
    backing_start = score.get("backingStart", 0)
    backing_end = score.get("backingEnd")
    backing_gain = float(score.get("backingGain", 0.7))
    vocal_gain = float(score.get("vocalGain", 1.0))
    if not math.isfinite(backing_gain) or not 0.0 <= backing_gain <= 1.0:
        raise ValueError("Backing level must be between 0 and 1.")
    if not math.isfinite(vocal_gain) or not 0.0 <= vocal_gain <= 2.0:
        raise ValueError("Vocal level must be between 0 and 2.")
    backing_start, backing_end = _validate_trim(backing_start, backing_end)

    _check_cancel(cancel_check)
    existed = output.exists()
    output.mkdir(parents=True, exist_ok=True)
    stem, mix = output / "Vocal.wav", output / "Mix.wav"
    if stem.exists() or mix.exists():
        raise ValueError("Choose a new output folder to keep previous takes.")
    try:
        with tempfile.TemporaryDirectory(dir=output) as work:
            work = Path(work)
            _check_cancel(cancel_check)
            decode(backing, work / "backing.wav", 2, start=backing_start, end=backing_end)
            with wave.open(str(work / "backing.wav"), "rb") as track:
                length = track.getnframes()
                notes = list(schedule(score, length))
                if not notes:
                    raise ValueError("Add at least one note.")
                vocal = np.zeros(length, dtype=np.float32)
                samples = {}
                profiles = {}
                note_sources = []
                if progress: progress(0, len(notes), "Preparing phrases")
                contextual = phrase_samples(score, reader, work, cancel_check=cancel_check, progress=progress)
                prev_end, prev_midi, prev_voice = None, None, None
                for index, (start, end, midi, voice, lyric) in enumerate(notes):
                    _check_cancel(cancel_check)
                    if progress: progress(index, len(notes), "Rendering notes")
                    glide_from = (
                        prev_midi
                        if (prev_voice == voice and prev_end is not None and 0 <= start - prev_end <= int(0.25 * n.RATE))
                        else None
                    )
                    # Only overlap directly touching notes by the same singer.
                    following = notes[index+1] if index+1 < len(notes) else None
                    overlap = n.RATE//60 if following and following[0] == end and following[3] == voice else 0
                    frames = end - start + overlap
                    if score.get("useSungVowels") and voice not in profiles:
                        profiles[voice] = _singer_vowels(score.get("voices", {}).get(voice, {}), base_dir, work)
                    profile = profiles.get(voice)
                    if index in contextual:
                        ctx_audio, ctx_kind = contextual[index]
                        try:
                            vocal[start:end+overlap] += sing_syllable(ctx_audio, frames, midi, glide_from, profile if ctx_kind == "tts-phrase" else None)
                            note_sources.append(ctx_kind)
                            prev_end, prev_midi, prev_voice = end, midi, voice
                            continue
                        except ValueError:
                            pass  # A trimmed slice can lose its usable vowel. Retry individually.
                    while True:
                        try:
                            if (voice, lyric) not in samples:
                                entry = _lookup_clip(score.get("voices", {}).get(voice, {}), lyric)
                                reference = score.get("references", {}).get(voice)
                                if entry:
                                    source, clip_start, clip_end = _resolve_clip(entry, base_dir)
                                    decode(source, work / "sample.wav", 1, start=clip_start, end=clip_end)
                                    samples[voice, lyric] = (n.read_wav(work / "sample.wav"), "clip")
                                elif reference:
                                    samples[voice, lyric] = (spoken_lyric(reader, reference, lyric, work, cancel_check=cancel_check), "tts-word")
                                else:
                                    raise MissingSyllable(f"No clip for “{lyric}”. Choose a singer with a voice reference.")
                            sample_audio, source_kind = samples[voice, lyric]
                            try:
                                vocal[start:end+overlap] += sing_syllable(sample_audio, frames, midi, glide_from, profile if source_kind == "tts-word" else None)
                            except ValueError as exc:
                                raise MissingSyllable(f'Could not sing “{lyric}” at {start/n.RATE:.2f} seconds. {exc}') from exc
                            break
                        except MissingSyllable:
                            if request_clip is None:
                                raise
                            _check_cancel(cancel_check)
                            path = request_clip(dict(voice=voice, lyric=lyric, midi=midi,
                                                     index=index, total=len(notes), hint=recording_hint(lyric)))
                            if not path:
                                raise Cancelled()
                            _check_cancel(cancel_check)
                            decode(path, work / "replacement.wav", 1)
                            samples[voice, lyric] = (n.read_wav(work / "replacement.wav"), "clip")
                    note_sources.append(source_kind)
                    prev_end, prev_midi, prev_voice = end, midi, voice
                if progress: progress(len(notes), len(notes), "Mixing audio")
                n.write_wav(work / stem.name, [vocal])
                with wave.open(str(work / mix.name), "wb") as result:
                    result.setparams(track.getparams())
                    for start in range(0, length, n.RATE):
                        _check_cancel(cancel_check)
                        audio = np.frombuffer(track.readframes(n.RATE), dtype="<i2").reshape(-1, 2)
                        block = audio * backing_gain + (vocal[start:start + len(audio), None] * vocal_gain * 32767.0)
                        result.writeframes(np.clip(block.round(), -32767, 32767).astype("<i2").tobytes())
            _check_cancel(cancel_check)
            (work / stem.name).replace(stem)
            (work / mix.name).replace(mix)
    except (Cancelled, BaseException):
        if not existed and not stem.exists() and not mix.exists():
            shutil.rmtree(output, ignore_errors=True)
        raise
    return {"vocal": str(stem), "mix": str(mix), "seconds": length / n.RATE, "noteSources": note_sources}


def render(score_path, backing, output):
    score_path = Path(score_path)
    score = json.loads(score_path.read_text(encoding="utf-8-sig"))
    return render_score(score, score_path.parent, backing, output)


def _terminate_process_group(proc):
    if proc is None or proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        return
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        proc.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        pass


# Older Seed-VC fits the source and the voice reference into one 30-second window.
# Sections of at most 20 seconds leave at least 10 seconds for the reference.
SEEDVC_SECTION = 20.0
SEEDVC_JOIN = 0.2  # half of the crossfade between neighbouring sections


# Runs inside Seed-VC's own Python: load the models once, then convert every section.
SEEDVC_BATCH = """
import argparse, gc, json, sys
sys.path.insert(0, ".")
import inference
load, models = inference.load_models, []
def once(args):
    if not models:
        models.append(load(args))
    return models[0]
inference.load_models = once
for job in json.load(open(sys.argv[1], encoding="utf-8")):
    inference.main(argparse.Namespace(**job))
    gc.collect()
    torch = sys.modules.get("torch")
    if torch is not None and torch.backends.mps.is_available():
        torch.mps.empty_cache()
"""


def _quiet_cuts(audio, rate):
    """Sample positions splitting audio into sections, each cut in the quietest nearby spot."""
    hop = rate // 20
    pad = int(SEEDVC_JOIN * rate)
    longest = int(SEEDVC_SECTION * rate) - 2 * pad
    shortest = int(longest * 0.7)
    cuts = [0]
    while len(audio) - cuts[-1] > longest:
        low = cuts[-1] + shortest
        high = min(cuts[-1] + longest, len(audio) - rate)
        spots = range(low, max(high - hop, low) + 1, hop)
        quietest = min(spots, key=lambda i: float(np.mean(np.square(audio[i:i + hop]))))
        cuts.append(quietest + hop // 2)
    return cuts + [len(audio)]


def refine_with_seedvc(
    source_vocal,
    target_voice,
    backing,
    output,
    seedvc_python,
    seedvc_dir,
    steps=35,
    semi_tone_shift=0,
    cfg_rate=0.7,
    backing_start=0.0,
    backing_end=None,
    backing_gain=0.7,
    vocal_gain=1.0,
    offline=True,
    cancel_check=None,
):
    """Run an optional external Seed-VC install to refine a vocal stem and remix."""
    if not seedvc_python or not seedvc_dir:
        raise ValueError("Choose your external Seed-VC folder and Python executable first.")
    seedvc_python = Path(seedvc_python)
    seedvc_dir = Path(seedvc_dir)
    inference_py = seedvc_dir / "inference.py"
    if not seedvc_python.is_file() or not os.access(seedvc_python, os.X_OK):
        raise ValueError("Seed-VC Python executable was not found or is not executable.")
    if not seedvc_dir.is_dir() or not inference_py.is_file():
        raise ValueError("Selected Seed-VC folder does not contain inference.py.")

    source_vocal = Path(source_vocal)
    target_voice = Path(target_voice)
    backing = Path(backing)
    output = Path(output)
    if not source_vocal.is_file():
        raise ValueError("Source vocal audio file is missing.")
    if not target_voice.is_file():
        raise ValueError("Target voice reference audio file is missing.")
    if not backing.is_file():
        raise ValueError("Backing track audio file is missing.")

    if isinstance(steps, bool):
        raise ValueError("Diffusion steps must be an integer between 4 and 100.")
    steps = int(steps)
    if not 4 <= steps <= 100:
        raise ValueError("Diffusion steps must be between 4 and 100.")
    if isinstance(semi_tone_shift, bool):
        raise ValueError("Pitch shift must be an integer between -12 and 12.")
    semi_tone_shift = int(semi_tone_shift)
    if not -12 <= semi_tone_shift <= 12:
        raise ValueError("Pitch shift must be between -12 and 12 semitones.")
    cfg_rate = float(cfg_rate)
    if not math.isfinite(cfg_rate) or not 0.0 <= cfg_rate <= 1.0:
        raise ValueError("CFG rate must be between 0 and 1.")
    backing_gain = float(backing_gain)
    vocal_gain = float(vocal_gain)
    if not math.isfinite(backing_gain) or not 0.0 <= backing_gain <= 1.0:
        raise ValueError("Backing level must be between 0 and 1.")
    if not math.isfinite(vocal_gain) or not 0.0 <= vocal_gain <= 2.0:
        raise ValueError("Vocal level must be between 0 and 2.")
    backing_start, backing_end = _validate_trim(backing_start, backing_end)

    _check_cancel(cancel_check)
    existed = output.exists()
    output.mkdir(parents=True, exist_ok=True)
    stem, mix = output / "Vocal.wav", output / "Mix.wav"
    if stem.exists() or mix.exists():
        raise ValueError("Choose a new output folder to keep previous takes.")

    proc = None
    try:
        with tempfile.TemporaryDirectory(dir=output) as work:
            work = Path(work)
            vc_out = work / "vc_out"
            vc_out.mkdir(parents=True, exist_ok=True)

            for source, label in ((source_vocal, "Vocal"), (target_voice, "Voice reference")):
                probe_path = work / ("probe-" + label.replace(" ", "-") + ".wav")
                try:
                    decode(source, probe_path, 1, start=0, end=0.25)
                    with wave.open(str(probe_path), "rb") as decoded:
                        if decoded.getnframes() < decoded.getframerate() * 0.1:
                            raise ValueError(f"{label} is empty or too short. Choose audio at least 0.1 seconds long.")
                except (OSError, wave.Error) as exc:
                    raise ValueError(f"{label} could not be opened as audio.") from exc
                finally:
                    probe_path.unlink(missing_ok=True)

            env = {k: v for k, v in os.environ.items() if k not in ("PYTHONHOME", "PYTHONPATH")}
            env["HF_HUB_DISABLE_TELEMETRY"] = "1"
            env["DO_NOT_TRACK"] = "1"
            hf_cache = seedvc_dir / "checkpoints" / "hf_cache"
            if hf_cache.is_dir():
                env["HF_HUB_CACHE"] = str(hf_cache.resolve())
            if offline:
                env["HF_HUB_OFFLINE"] = "1"
                env["TRANSFORMERS_OFFLINE"] = "1"

            script = inference_py.read_text(encoding="utf-8", errors="replace")
            legacy = "sr * 30 - source_audio.size(-1)" in script
            # Older scripts declare this flag with type=bool, which reads "False" as True.
            # That moved the melody to the pitch of the voice reference. Empty means off.
            auto_f0 = "" if re.search(r'"--auto-f0-adjust",\s*type=bool\b', script) else "False"

            # A small Mac short of memory can need ten minutes for one section.
            per_section = 1800.0

            def run(cmd, out_dir, limit):
                nonlocal proc
                stderr_path = out_dir / "seedvc.stderr"
                deadline = time.monotonic() + limit
                with (out_dir / "seedvc.stdout").open("wb") as out_fh, stderr_path.open("wb") as err_fh:
                    proc = subprocess.Popen(
                        cmd,
                        cwd=str(seedvc_dir),
                        env=env,
                        stdout=out_fh,
                        stderr=err_fh,
                        start_new_session=True,
                    )
                    try:
                        while proc.poll() is None:
                            if cancel_check and cancel_check():
                                _terminate_process_group(proc)
                                raise Cancelled()
                            if time.monotonic() >= deadline:
                                _terminate_process_group(proc)
                                raise ValueError(f"Seed-VC refinement timed out after {round(limit / 60)} minutes.")
                            time.sleep(0.15)
                    except BaseException:
                        _terminate_process_group(proc)
                        raise

                returncode = proc.returncode
                proc = None
                if returncode != 0:
                    tail = ""
                    try:
                        err_text = stderr_path.read_text(encoding="utf-8", errors="replace").strip()
                        if err_text:
                            tail = err_text[-600:]
                    except OSError:
                        pass
                    msg = f"Seed-VC refinement failed (exit {returncode})."
                    if tail:
                        msg += f" {tail}"
                    raise ValueError(msg)

            def newest(out_dir):
                wavs = sorted(out_dir.glob("*.wav"))
                if not wavs:
                    raise ValueError("Seed-VC finished without creating a WAV file.")
                return max(wavs, key=lambda p: p.stat().st_mtime_ns)

            def infer(source, out_dir):
                out_dir.mkdir(parents=True, exist_ok=True)
                run([
                    str(seedvc_python),
                    str(inference_py),
                    "--source", str(source),
                    "--target", str(target_voice),
                    "--output", str(out_dir),
                    "--f0-condition", "True",
                    "--diffusion-steps", str(steps),
                    "--inference-cfg-rate", f"{cfg_rate:.2f}",
                    "--length-adjust", "1.0",
                    "--semi-tone-shift", str(semi_tone_shift),
                    "--auto-f0-adjust", auto_f0,
                ], out_dir, per_section)
                _check_cancel(cancel_check)
                return newest(out_dir)

            full = None
            if legacy:
                decode(source_vocal, work / "source.wav", 1)
                full = n.read_wav(work / "source.wav")

            if full is None or len(full) <= SEEDVC_SECTION * n.RATE:
                decode(infer(source_vocal, vc_out), work / "refined.wav", 1)
            else:
                cuts = _quiet_cuts(full, n.RATE)
                pad = int(SEEDVC_JOIN * n.RATE)
                fade = np.linspace(0.0, 1.0, 2 * pad, dtype=np.float32)
                joined = np.zeros(len(full), dtype=np.float32)
                sections = []
                for index, (left, right) in enumerate(zip(cuts, cuts[1:])):
                    begin, finish = max(0, left - pad), min(len(full), right + pad)
                    piece = full[begin:finish]
                    if float(np.max(np.abs(piece))) < 0.003:
                        continue  # a rest: nothing to convert
                    section = work / f"section-{index:02}"
                    (section / "out").mkdir(parents=True)
                    n.write_wav(section / "source.wav", [piece])
                    sections.append((section, begin, finish))

                batch = bool(sections) and "def load_models(" in script and "def main(args)" in script
                if batch:
                    jobs = [{
                        "source": str((section / "source.wav").resolve()),
                        "target": str(target_voice.resolve()),
                        "output": str((section / "out").resolve()),
                        "f0_condition": True, "auto_f0_adjust": False,
                        "diffusion_steps": steps, "inference_cfg_rate": round(cfg_rate, 2),
                        "length_adjust": 1.0, "semi_tone_shift": semi_tone_shift,
                    } for section, _, _ in sections]
                    (work / "jobs.json").write_text(json.dumps(jobs), encoding="utf-8")
                    run([str(seedvc_python), "-c", SEEDVC_BATCH, str((work / "jobs.json").resolve())],
                        work, per_section * len(sections))

                for section, begin, finish in sections:
                    _check_cancel(cancel_check)
                    wav = newest(section / "out") if batch else infer(section / "source.wav", section / "out")
                    decode(wav, section / "refined.wav", 1)
                    audio = n.read_wav(section / "refined.wav")[:finish - begin]
                    audio = np.pad(audio, (0, finish - begin - len(audio))).astype(np.float32)
                    if begin > 0:
                        audio[:2 * pad] *= fade
                    if finish < len(full):
                        audio[-2 * pad:] *= fade[::-1]
                    joined[begin:finish] += audio
                n.write_wav(work / "refined.wav", [np.clip(joined, -1.0, 1.0)])

            _check_cancel(cancel_check)
            decode(backing, work / "backing.wav", 2, start=backing_start, end=backing_end)

            refined = n.read_wav(work / "refined.wav")
            if not len(refined) or not np.isfinite(refined).all():
                raise ValueError("Seed-VC produced empty or invalid audio.")
            peak = float(np.max(np.abs(refined)))
            if peak <= 0.001:
                raise ValueError("Seed-VC produced silent audio.")
            if peak > 0.95:
                refined = (refined * (0.95 / peak)).astype(np.float32)

            with wave.open(str(work / "backing.wav"), "rb") as track:
                length = track.getnframes()
                if len(refined) > length:
                    vocal = refined[:length].astype(np.float32, copy=False)
                elif len(refined) < length:
                    vocal = np.pad(refined, (0, length - len(refined))).astype(np.float32, copy=False)
                else:
                    vocal = refined.astype(np.float32, copy=False)

                n.write_wav(work / stem.name, [vocal])
                with wave.open(str(work / mix.name), "wb") as result:
                    result.setparams(track.getparams())
                    for start in range(0, length, n.RATE):
                        _check_cancel(cancel_check)
                        audio = np.frombuffer(track.readframes(n.RATE), dtype="<i2").reshape(-1, 2)
                        block = audio * backing_gain + (vocal[start:start + len(audio), None] * vocal_gain * 32767.0)
                        result.writeframes(np.clip(block.round(), -32767, 32767).astype("<i2").tobytes())

            _check_cancel(cancel_check)
            (work / stem.name).replace(stem)
            (work / mix.name).replace(mix)
    except (Cancelled, BaseException):
        if proc is not None:
            _terminate_process_group(proc)
        if not existed and not stem.exists() and not mix.exists():
            shutil.rmtree(output, ignore_errors=True)
        raise
    return {"vocal": str(stem), "mix": str(mix), "seconds": length / n.RATE, "refined": True}


def clean_clip_audio(audio):
    """Trim silence, remove DC/sub-bass rumble, validate vowel, fade edges and normalize."""
    audio = np.asarray(audio, dtype=np.float64)
    if not len(audio) or not np.isfinite(audio).all():
        raise ValueError("No valid audio found.")
    if len(audio) > 30 * n.RATE:
        raise ValueError("Keep syllable recordings under 30 seconds.")
    clipped = np.abs(audio) >= 0.9999
    if len(clipped) >= 6 and np.any(np.convolve(clipped.astype(np.int8), np.ones(6, dtype=np.int8), mode="valid") == 6):
        raise ValueError("The recording may be clipped. Lower the input level and record again.")
    centered = audio - float(np.mean(audio))
    if len(centered) >= 64:
        spec = np.fft.rfft(centered)
        freqs = np.fft.rfftfreq(len(centered), 1.0 / n.RATE)
        gain = np.ones_like(freqs)
        low_cut, high_cut = 45.0, 85.0
        gain[freqs <= low_cut] = 0.0
        mid = (freqs > low_cut) & (freqs < high_cut)
        gain[mid] = 0.5 * (1.0 - np.cos(math.pi * (freqs[mid] - low_cut) / (high_cut - low_cut)))
        filtered = np.fft.irfft(spec * gain, len(centered))
    else:
        filtered = centered
    start, end = trim_suggestion(filtered, "clip")
    end = min(end, start + 10.0)
    a = max(0, min(len(filtered) - 1, round(start * n.RATE)))
    b = max(a + 1, min(len(filtered), round(end * n.RATE)))
    trimmed = filtered[a:b].copy()
    if len(trimmed) < int(0.15 * n.RATE):
        raise ValueError("No clear vowel detected. Hold the syllable steadily and try again.")
    try:
        voiced_start, voiced_end, _, _ = analyze_vowel(trimmed)
    except ValueError:
        raise ValueError("No clear vowel detected. Hold the syllable steadily and try again.") from None
    fade_in = min(int(0.008 * n.RATE), len(trimmed) // 6)
    fade_out = min(int(0.012 * n.RATE), len(trimmed) // 5)
    if fade_in > 1:
        trimmed[:fade_in] *= np.linspace(0.0, 1.0, fade_in)
    if fade_out > 1:
        trimmed[-fade_out:] *= np.linspace(1.0, 0.0, fade_out)
    peak = float(np.max(np.abs(trimmed)))
    if peak <= 0.001:
        raise ValueError("No clear audio found. Check the recording level.")
    cleaned = trimmed * (0.794 / peak)  # -2 dBFS
    info = analyze_audio(cleaned, "clip")
    meta = {
        "start": round(start, 3),
        "end": round(end, 3),
        "duration": round(len(cleaned) / n.RATE, 3),
        "voicedSeconds": (voiced_end-voiced_start)/n.RATE,
        "peak": round(float(np.max(np.abs(cleaned))), 3),
    }
    if "hz" in info and "midi" in info:
        meta["hz"] = info["hz"]
        meta["midi"] = info["midi"]
    return cleaned.astype(np.float32), meta


def clean_clip_file(source, output):
    """Decode, clean, trim and write a syllable clip WAV atomically."""
    source = Path(source)
    output = Path(output)
    if not source.is_file():
        raise ValueError("Source clip audio file is missing.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        decoded = Path(work) / "input.wav"
        decode(source, decoded, 1)
        cleaned, meta = clean_clip_audio(n.read_wav(decoded))
        tmp = Path(work) / "cleaned.wav"
        n.write_wav(tmp, [cleaned])
        tmp.replace(output)
    return {"file": str(output), **meta}


def export_audio(source, dest, title="", author=""):
    source = Path(source)
    dest = Path(dest)
    if not source.is_file():
        raise ValueError("Audio file is missing.")
    ext = dest.suffix.lower()
    if ext not in (".wav", ".mp3"):
        raise ValueError("Export to a WAV or MP3 file.")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".singing-{uuid.uuid4().hex}{ext}")
    try:
        if ext == ".mp3":
            n.ffmpeg("-protocol_whitelist", "file,pipe", "-i", str(source),
                     "-c:a", "libmp3lame", "-b:a", "128k", "-ar", str(n.RATE),
                     "-id3v2_version", "3", "-metadata", "artist=" + (author or ""),
                     "-metadata", "title=" + (title or ""), "-metadata", "genre=Vocal",
                     str(tmp))
        else:
            n.ffmpeg("-protocol_whitelist", "file,pipe", "-i", str(source),
                     "-ar", str(n.RATE), "-c:a", "pcm_s16le", str(tmp))
        tmp.replace(dest)
    finally:
        tmp.unlink(missing_ok=True)
    return {"file": str(dest)}


if __name__ == "__main__":
    def _handle_term(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, _handle_term)
    if sys.argv[1:] in (["--analyze"], ["--lyrics"], ["--timing"], ["--melody"], ["--transcript"], ["--clip-regions"], ["--align-regions"], ["--clean-clip"], ["--compose"], ["--melody-preview"]):
        try:
            payload = json.load(sys.stdin)
            if sys.argv[1] == "--analyze":
                result = analyze_file(payload["source"], payload["kind"])
            elif sys.argv[1] == "--clean-clip":
                result = clean_clip_file(payload["source"], payload["output"])
            elif sys.argv[1] == "--clip-regions":
                result = suggest_clip_regions_file(payload["source"])
            elif sys.argv[1] == "--align-regions":
                result = align_clip_regions_file(payload["source"], payload["text"])
            elif sys.argv[1] == "--transcript":
                result = suggest_transcript(payload["source"])
            elif sys.argv[1] == "--melody":
                result = detect_melody(payload["source"], payload["bpm"], payload.get("offset", 0), payload.get("beatGrid"))
            elif sys.argv[1] == "--timing":
                result = fit_timing(payload)
            elif sys.argv[1] == "--compose":
                import melody
                result = melody.compose_melody(payload)
            elif sys.argv[1] == "--melody-preview":
                import melody
                result = melody.render_melody_preview(payload)
            else:
                result = fit_lyrics(payload["text"], payload["phrases"], payload.get("midi", 60))
            print(json.dumps(result, ensure_ascii=False), flush=True)
        except Exception as exc:
            print(json.dumps({"error": str(exc) or type(exc).__name__}), flush=True)
            sys.exit(1)
    elif sys.argv[1:] in (["--stdin"], ["--interactive"]):
        def ask_clip(info):
            token = uuid.uuid4().hex
            print(json.dumps(dict(event="needClip", token=token, **info)), flush=True)
            answer = json.loads(sys.stdin.readline())
            if answer.get("token") != token:
                raise Cancelled()
            return answer.get("path")

        try:
            interactive = sys.argv[1] == "--interactive"
            payload = json.loads(sys.stdin.readline()) if interactive else json.load(sys.stdin)
            result = render_score(
                payload["score"],
                payload.get("baseDir") or ".",
                payload["backing"],
                payload["output"],
                request_clip=ask_clip if interactive else None,
            )
            print(json.dumps(result, ensure_ascii=False), flush=True)
        except Exception as exc:
            print(json.dumps({"error": str(exc) or type(exc).__name__}, ensure_ascii=False), flush=True)
            sys.exit(1)
    elif sys.argv[1:] == ["--refine-seedvc"]:
        try:
            payload = json.load(sys.stdin)
            result = refine_with_seedvc(
                payload["sourceVocal"],
                payload["targetVoice"],
                payload["backing"],
                payload["output"],
                payload["seedvcPython"],
                payload["seedvcDir"],
                steps=payload.get("steps", 35),
                semi_tone_shift=payload.get("semiToneShift", 0),
                cfg_rate=payload.get("cfgRate", 0.7),
                backing_start=payload.get("backingStart", 0.0),
                backing_end=payload.get("backingEnd"),
                backing_gain=payload.get("backingGain", 0.7),
                vocal_gain=payload.get("vocalGain", 1.0),
                offline=payload.get("offline", True),
            )
            print(json.dumps(result, ensure_ascii=False), flush=True)
        except Cancelled:
            print(json.dumps({"error": "Cancelled", "cancelled": True}), flush=True)
            sys.exit(1)
        except Exception as exc:
            print(json.dumps({"error": str(exc) or type(exc).__name__}, ensure_ascii=False), flush=True)
            sys.exit(1)
    elif sys.argv[1:] == ["--export"]:
        try:
            payload = json.load(sys.stdin)
            result = export_audio(
                payload["source"],
                payload["dest"],
                payload.get("title", ""),
                payload.get("author", ""),
            )
            print(json.dumps(result, ensure_ascii=False), flush=True)
        except Exception as exc:
            print(json.dumps({"error": str(exc) or type(exc).__name__}, ensure_ascii=False), flush=True)
            sys.exit(1)
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("score", type=Path, help="JSON melody and syllable samples")
        parser.add_argument("backing", type=Path, help="Local instrumental track")
        parser.add_argument("output", type=Path, help="Folder for the vocal stem and stereo mix")
        args = parser.parse_args()
        try:
            render(args.score, args.backing, args.output)
        except (ValueError, KeyError, OSError, TypeError, wave.Error) as exc:
            parser.error(str(exc))
