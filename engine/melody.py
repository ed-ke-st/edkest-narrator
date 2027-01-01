"""Harmony analysis, automatic melody composition and tone preview from a backing track."""
import math
import re
import tempfile
import wave
from pathlib import Path

import numpy as np

import narrator as n
import singing

PITCH_CLASSES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
NOTE_ALIASES = {
    "C": 0, "B#": 0, "C#": 1, "DB": 1, "D": 2, "D#": 3, "EB": 3, "E": 4, "FB": 4,
    "F": 5, "E#": 5, "F#": 6, "GB": 6, "G": 7, "G#": 8, "AB": 8, "A": 9,
    "A#": 10, "BB": 10, "B": 11, "CB": 11,
}

# Krumhansl-Schmuckler key profiles (normalized inside correlation)
MAJOR_PROFILE = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR_PROFILE = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])

ALL_KEYS = [f"{pc} major" for pc in PITCH_CLASSES] + [f"{pc} minor" for pc in PITCH_CLASSES]

CHORD_TEMPLATES = {
    "": [0, 4, 7],
    "maj": [0, 4, 7],
    "m": [0, 3, 7],
    "min": [0, 3, 7],
    "dim": [0, 3, 6],
    "aug": [0, 4, 8],
    "7": [0, 4, 7, 10],
    "maj7": [0, 4, 7, 11],
    "m7": [0, 3, 7, 10],
    "sus2": [0, 2, 7],
    "sus4": [0, 5, 7],
    "5": [0, 7],
}

MAJOR_SCALE = {0, 2, 4, 5, 7, 9, 11}
MINOR_SCALE = {0, 2, 3, 5, 7, 8, 10, 11}


def beat_to_seconds(beat, bpm, offset=0.0, beat_grid=None):
    """Convert beat position to seconds relative to the trimmed backing start."""
    bpm = max(30.0, min(300.0, float(bpm)))
    offset = max(0.0, float(offset or 0.0))
    if beat_grid and len(beat_grid) >= 2:
        grid = np.asarray(beat_grid, dtype=float)
        idx = max(0, min(math.floor(beat), len(grid) - 2))
        rel = float(grid[idx] + (beat - idx) * (grid[idx + 1] - grid[idx]))
        return offset + rel
    return offset + float(beat) * (60.0 / bpm)


def _decode_trimmed_mono(backing_path, backing_start=0.0, backing_end=None):
    source = Path(backing_path)
    if not source.is_file():
        raise ValueError("Backing track file is missing.")
    with tempfile.TemporaryDirectory() as work:
        wav_path = Path(work) / "backing.wav"
        singing.decode(source, wav_path, 1)
        audio = n.read_wav(wav_path)
    a = max(0, min(len(audio) - 1, round(max(0.0, float(backing_start or 0.0)) * n.RATE)))
    b = len(audio) if backing_end is None else max(a + 1, min(len(audio), round(float(backing_end) * n.RATE)))
    trimmed = audio[a:b]
    if len(trimmed) < n.RATE:
        raise ValueError("Choose at least one second of backing audio.")
    return trimmed


def _resolve_grid(audio, bpm, offset, beat_grid=None):
    if beat_grid and len(beat_grid) >= 2:
        grid = np.asarray(beat_grid, dtype=float)
        return float(bpm), grid, max(0.0, float(offset or 0.0))
    try:
        est_bpm, grid = singing.backing_grid(audio)
        if len(grid) >= 4:
            est_offset = max(0.0, float(grid[0]))
            rel_grid = grid - grid[0]
            return float(est_bpm), rel_grid, est_offset
    except ValueError:
        pass
    period = 60.0 / max(30.0, min(300.0, float(bpm or 90.0)))
    off = max(0.0, float(offset or 0.0))
    ticks = np.arange(0.0, max(period * 2, len(audio) / n.RATE - off + period), period)
    return float(bpm or 90.0), ticks, off


def _chroma_vector(segment):
    if len(segment) < 256:
        return np.zeros(12, dtype=float)
    win = np.hanning(len(segment))
    spec = np.abs(np.fft.rfft(segment * win))
    freqs = np.fft.rfftfreq(len(segment), 1.0 / n.RATE)
    mask = (freqs >= 65.0) & (freqs <= 2000.0)
    if not mask.any():
        return np.zeros(12, dtype=float)
    f_sel = freqs[mask]
    mags = spec[mask]
    # Gentle midrange emphasis around 130-1000 Hz where bass/chord roots and triads sit
    weights = np.where((f_sel >= 130.0) & (f_sel <= 1000.0), 1.25, 0.85)
    mags = mags * weights
    midis = np.round(69.0 + 12.0 * np.log2(f_sel / 440.0)).astype(int) % 12
    chroma = np.bincount(midis, weights=mags ** 1.5, minlength=12).astype(float)
    norm = np.linalg.norm(chroma)
    return chroma / norm if norm > 1e-9 else np.zeros(12, dtype=float)


def parse_key_name(key_name):
    """Parse 'C major', 'A minor', 'Bb major', etc. into (root_pc, mode, canonical)."""
    text = str(key_name or "").strip()
    m = re.fullmatch(r"([A-Ga-g][#bB]?)\s*(major|minor|maj|min)", text, re.IGNORECASE)
    if not m:
        raise ValueError(f"Unknown key '{key_name}'. Use a name like 'C major' or 'A minor'.")
    note_tok = m.group(1)[0].upper() + (m.group(1)[1:].lower() if len(m.group(1)) > 1 else "")
    root = NOTE_ALIASES.get(note_tok.upper())
    if root is None:
        raise ValueError(f"Unknown key '{key_name}'.")
    mode = "minor" if m.group(2).lower().startswith("min") else "major"
    return root, mode, f"{PITCH_CLASSES[root]} {mode}"


def parse_chord_symbol(symbol):
    """Parse a chord symbol like 'Am', 'F#m7', 'Bb', 'G7', 'Bdim' -> (root_pc, quality, tones_set, canonical)."""
    raw = str(symbol or "").strip()
    m = re.fullmatch(r"([A-Ga-g][#b]?)(maj7|maj|min|dim|aug|sus2|sus4|m7|m|7|5)?(?:/[A-Ga-g][#b]?)?", raw)
    if not m:
        raise ValueError(f"Could not read chord '{raw}'. Try symbols like C, Am, F, G7, Bb.")
    root = NOTE_ALIASES.get(m.group(1).upper())
    if root is None:
        raise ValueError(f"Could not read chord '{raw}'.")
    qual = m.group(2) or ""
    if qual == "maj":
        qual = ""
    elif qual == "min":
        qual = "m"
    intervals = CHORD_TEMPLATES[qual]
    tones = {(root + iv) % 12 for iv in intervals}
    canonical = f"{PITCH_CLASSES[root]}{qual}"
    return root, qual, tones, canonical


def _diatonic_chords(root, mode):
    if mode == "major":
        specs = [(0, ""), (2, "m"), (4, "m"), (5, ""), (7, ""), (9, "m"), (11, "dim")]
    else:
        specs = [(0, "m"), (2, "dim"), (3, ""), (5, "m"), (7, "m"), (7, ""), (8, ""), (10, "")]
    out = []
    for offset, qual in specs:
        r = (root + offset) % 12
        _, _, tones, canonical = parse_chord_symbol(f"{PITCH_CLASSES[r]}{qual}")
        vec = np.zeros(12, dtype=float)
        for pc in tones:
            vec[pc] = 1.0
        vec[(r) % 12] = 1.35
        vec /= np.linalg.norm(vec)
        out.append((r, qual, tones, canonical, vec))
    return out


def analyze_harmony(audio, bpm=90.0, offset=0.0, beat_grid=None, key_override=None, chords_override=None):
    """Detect key and 2-beat chord progression from a mono backing track."""
    est_bpm, grid, est_offset = _resolve_grid(audio, bpm, offset, beat_grid)
    total_beats = max(2, len(grid) - 1)
    window_beats = 2
    windows = []
    chromas = []
    for b in range(0, total_beats, window_beats):
        t0 = est_offset + float(grid[min(b, len(grid) - 1)])
        b_end = min(b + window_beats, len(grid) - 1)
        t1 = est_offset + float(grid[b_end])
        s0 = max(0, min(len(audio) - 1, round(t0 * n.RATE)))
        s1 = max(s0 + 1, min(len(audio), round(t1 * n.RATE)))
        if s1 - s0 >= 256:
            windows.append((float(b), float(b_end - b)))
            chromas.append(_chroma_vector(audio[s0:s1]))
    if not chromas:
        chromas = [_chroma_vector(audio)]
        windows = [(0.0, float(max(2, total_beats)))]

    avg_chroma = np.mean(chromas, axis=0)
    scored_keys = []
    for pc in range(12):
        for mode, prof in (("major", MAJOR_PROFILE), ("minor", MINOR_PROFILE)):
            rolled = np.roll(prof, pc)
            if np.std(avg_chroma) < 1e-8:
                corr = 0.0
            else:
                corr = float(np.corrcoef(avg_chroma, rolled)[0, 1])
            scored_keys.append((corr, f"{PITCH_CLASSES[pc]} {mode}", pc, mode))
    scored_keys.sort(key=lambda x: x[0], reverse=True)
    candidates = [item[1] for item in scored_keys[:4]]

    if key_override:
        key_root, key_mode, key_name = parse_key_name(key_override)
        if key_name not in candidates:
            candidates = [key_name] + candidates[:3]
    else:
        _, key_name, key_root, key_mode = scored_keys[0]

    if chords_override:
        if isinstance(chords_override, str):
            tokens = [tok for tok in re.split(r"[\s,|]+", chords_override.strip()) if tok]
        else:
            tokens = [str(tok).strip() for tok in chords_override if str(tok).strip()]
        if not tokens:
            raise ValueError("Enter at least one chord symbol, or clear the chords box to auto-detect.")
        parsed_overrides = [parse_chord_symbol(tok) for tok in tokens]
        chords = []
        n_win = len(windows)
        n_ch = len(parsed_overrides)
        for i, (wb, wlen) in enumerate(windows):
            r, q, tones, sym = parsed_overrides[(i * n_ch) // n_win]
            chords.append({"beat": wb, "beats": wlen, "root": r, "quality": q, "tones": sorted(tones), "symbol": sym})
    else:
        palette = _diatonic_chords(key_root, key_mode)
        n_states = len(palette)
        n_win = len(chromas)
        dp = np.zeros((n_win, n_states), dtype=float)
        back = np.zeros((n_win, n_states), dtype=int)
        for s_idx, (_, _, _, _, vec) in enumerate(palette):
            dp[0, s_idx] = -float(np.dot(chromas[0], vec))
        switch_penalty = 0.28
        for t in range(1, n_win):
            for s_idx, (_, _, _, _, vec) in enumerate(palette):
                emiss = -float(np.dot(chromas[t], vec))
                costs = dp[t - 1] + switch_penalty
                costs[s_idx] -= switch_penalty
                best_prev = int(np.argmin(costs))
                dp[t, s_idx] = costs[best_prev] + emiss
                back[t, s_idx] = best_prev
        seq = [0] * n_win
        seq[-1] = int(np.argmin(dp[-1]))
        for t in range(n_win - 2, -1, -1):
            seq[t] = int(back[t + 1, seq[t + 1]])
        chords = []
        for i, s_idx in enumerate(seq):
            r, q, tones, sym, _ = palette[s_idx]
            wb, wlen = windows[i]
            chords.append({"beat": wb, "beats": wlen, "root": r, "quality": q, "tones": sorted(tones), "symbol": sym})

    # Collapse consecutive identical chords for display
    collapsed = []
    for ch in chords:
        if collapsed and collapsed[-1]["symbol"] == ch["symbol"]:
            collapsed[-1]["beats"] += ch["beats"]
        else:
            collapsed.append(dict(ch))
    chord_text = " ".join(c["symbol"] for c in collapsed)
    return {
        "key": key_name,
        "keyRoot": key_root,
        "keyMode": key_mode,
        "keyCandidates": candidates,
        "chords": collapsed,
        "chordText": chord_text,
        "bpm": round(est_bpm, 2),
        "offset": round(est_offset, 3),
        "beatGrid": grid.tolist(),
    }


def _chord_at_beat(chords, beat):
    for ch in chords:
        if ch["beat"] <= beat < ch["beat"] + ch["beats"]:
            return ch
    return chords[-1] if chords else {"root": 0, "quality": "", "tones": [0, 4, 7], "symbol": "C"}


def _line_rhythms(line_text, start_beat, max_beat, dictionaries=None):
    if dictionaries is None:
        dictionaries = singing._lyric_dictionaries()
    words = singing._split_line_words(line_text, dictionaries)
    if not words:
        return []
    # Flatten to syllable tokens with word-position metadata
    tokens = []
    for w_idx, syls in enumerate(words):
        for s_idx, syl in enumerate(syls):
            is_last_in_word = s_idx == len(syls) - 1
            tokens.append((syl, w_idx, is_last_in_word))
    if not tokens:
        return []

    raw_durs = []
    for i, (syl, _, is_word_end) in enumerate(tokens):
        is_line_end = i == len(tokens) - 1
        if is_line_end:
            raw_durs.append(2.0)
        elif is_word_end and len(syl) >= 3:
            raw_durs.append(1.0)
        elif is_word_end:
            raw_durs.append(0.75)
        else:
            raw_durs.append(0.5)

    total = sum(raw_durs)
    avail = max(0.5 * len(tokens), max_beat - start_beat)
    if total > avail and avail > 0:
        scale = avail / total
        raw_durs = [max(0.25, round((d * scale) * 4) / 4) for d in raw_durs]

    beat = start_beat
    notes = []
    for (syl, _, _), dur in zip(tokens, raw_durs):
        notes.append({"beat": round(beat, 3), "beats": round(dur, 3), "lyric": syl})
        beat += dur
    return notes


def _compose_phrase_pitches(
    notes,
    chords,
    key_root,
    key_mode,
    low_midi,
    high_midi,
    variation=0,
    motif_intervals=None,
    locked_pitches=None,
    is_final_line=False,
):
    """Viterbi search over pitches balancing chord fit, arch contour, motif reuse and step variety."""
    n_notes = len(notes)
    if n_notes == 0:
        return []
    scale_pcs = MAJOR_SCALE if key_mode == "major" else MINOR_SCALE
    # A hand-edited pitch may sit outside the range chosen for generated notes.
    pitches = sorted(set(range(low_midi, high_midi + 1)).union((locked_pitches or {}).values()))
    n_p = len(pitches)
    home_pc = key_root
    home_tones = set(_chord_at_beat(chords, 0.0)["tones"])
    home_tones.add(home_pc)

    def node_cost(i, midi):
        if locked_pitches and i in locked_pitches:
            return 0.0 if midi == locked_pitches[i] else 1e6
        if not low_midi <= midi <= high_midi:
            return 1e6
        pc = midi % 12
        note = notes[i]
        ch = _chord_at_beat(chords, note["beat"])
        ch_tones = set(ch["tones"])
        strong = (note["beat"] % 2.0) < 0.25 or note["beats"] >= 1.0
        cost = 0.0
        if pc in ch_tones:
            cost -= 1.8 if strong else 1.0
            if pc == ch["root"] and strong:
                cost -= 0.4
        elif pc in scale_pcs:
            cost += 0.35 if strong else 0.0
        else:
            cost += 3.5  # strongly avoid out-of-key notes

        # Phrase arch: rise toward middle, settle toward end
        pos = i / max(1, n_notes - 1)
        arch = math.sin(math.pi * pos)
        center = (low_midi + high_midi) * 0.5 + 3.0 * arch - 1.5 * (1.0 - arch)
        # Variation shifts the target arch center slightly for distinct alternatives
        if variation:
            var_shift = ((variation % 5) - 2) * 1.6 * (1.0 if pos < 0.5 else -0.6)
            center += var_shift
        cost += 0.08 * abs(midi - center)

        # Phrase and song ending resolution
        if i == n_notes - 1:
            if is_final_line:
                if pc == home_pc:
                    cost -= 2.2
                elif pc in home_tones:
                    cost -= 0.8
            elif pc in ch_tones:
                cost -= 0.9

        # Deterministic variation jitter so "Try another" explores fresh chord tones
        if variation:
            jitter = math.sin((i + 1) * 1.7 + midi * 0.9 + variation * 2.3)
            cost += 0.55 * jitter
        return cost

    dp = np.full((n_notes, n_p), 1e9, dtype=float)
    back = np.zeros((n_notes, n_p), dtype=int)
    for j, m in enumerate(pitches):
        dp[0, j] = node_cost(0, m)

    for i in range(1, n_notes):
        nc = [node_cost(i, m) for m in pitches]
        target_iv = None
        if motif_intervals and i - 1 < len(motif_intervals):
            target_iv = motif_intervals[i - 1]
        for j, m in enumerate(pitches):
            best_cost = 1e9
            best_prev = 0
            for k, prev_m in enumerate(pitches):
                diff = m - prev_m
                adiff = abs(diff)
                trans = 0.0
                if adiff == 0:
                    trans += 1.9  # discourage chanting the same pitch
                elif 1 <= adiff <= 3:
                    trans -= 0.65  # reward singable stepwise motion
                elif adiff <= 5:
                    trans += 0.15
                elif adiff <= 7:
                    trans += 0.9
                else:
                    trans += 2.6 + 0.35 * (adiff - 7)

                # Discourage A -> B -> A oscillation
                if i >= 2:
                    prev2_m = pitches[int(back[i - 1, k])]
                    if m == prev2_m and m != prev_m:
                        trans += 1.6

                if target_iv is not None:
                    trans += 0.35 * abs(diff - target_iv)

                total = dp[i - 1, k] + trans + nc[j]
                if total < best_cost:
                    best_cost = total
                    best_prev = k
            dp[i, j] = best_cost
            back[i, j] = best_prev

    seq = [0] * n_notes
    seq[-1] = int(np.argmin(dp[-1]))
    for i in range(n_notes - 2, -1, -1):
        seq[i] = int(back[i + 1, seq[i + 1]])
    return [pitches[idx] for idx in seq]


def compose_melody(payload):
    """Analyze backing harmony and compose an editable vocal melody for the lyrics."""
    backing_path = payload.get("backing")
    if not backing_path:
        raise ValueError("Import a backing track first.")
    text = str(payload.get("text") or "").strip()
    if not text:
        raise ValueError("Enter lyrics first, one line per phrase.")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if not lines:
        raise ValueError("Enter lyrics first, one line per phrase.")

    backing_start = float(payload.get("backingStart", 0.0) or 0.0)
    backing_end = payload.get("backingEnd")
    audio = _decode_trimmed_mono(backing_path, backing_start, backing_end)
    bpm = float(payload.get("bpm") or 90.0)
    offset = float(payload.get("offset") or 0.0)
    beat_grid = payload.get("beatGrid")
    variation = int(payload.get("variation") or 0)
    key_override = payload.get("key") or None
    chords_override = payload.get("chords") or None

    harmony = analyze_harmony(
        audio,
        bpm=bpm,
        offset=offset,
        beat_grid=beat_grid,
        key_override=key_override,
        chords_override=chords_override,
    )
    est_bpm = harmony["bpm"]
    est_offset = harmony["offset"]
    used_grid = beat_grid if (beat_grid and len(beat_grid) >= 2) else harmony["beatGrid"]

    timeline = singing.BeatTimeline(dict(bpm=est_bpm, beatGrid=used_grid))
    trimmed_sec = len(audio) / n.RATE
    total_beats = timeline.beat(trimmed_sec - est_offset)

    # Respect marked instrumental regions if present
    instrumentals = payload.get("instrumentals") or []
    blocked_ranges = []
    for reg in instrumentals:
        if isinstance(reg, (list, tuple)) and len(reg) == 2:
            a, b = float(reg[0]) - backing_start, float(reg[1]) - backing_start
            if b > a:
                ba = max(0.0, timeline.beat(a - est_offset))
                bb = max(ba, timeline.beat(b - est_offset))
                blocked_ranges.append((ba, bb))

    # Comfortable singer range
    center_midi = int(payload.get("midi") or 64)
    low_midi = max(48, min(72, int(payload.get("rangeLow") or (center_midi - 5))))
    high_midi = max(low_midi + 9, min(81, int(payload.get("rangeHigh") or (low_midi + 14))))

    existing_phrases = payload.get("existingPhrases") or []

    # Build rhythmic phrases with breaths between lines
    dictionaries = singing._lyric_dictionaries()
    n_lines = len(lines)
    breath = 0.75
    usable_beats = max(2.0 * n_lines, total_beats - breath * max(0, n_lines - 1))
    line_syllables = [sum(len(w) for w in singing._split_line_words(line, dictionaries)) for line in lines]
    total_syls = max(1, sum(line_syllables))

    cursor = 0.0
    # Skip leading instrumental intro if beat 0 is blocked
    for ba, bb in sorted(blocked_ranges):
        if ba <= cursor < bb:
            cursor = bb + 0.25

    phrases_out = []
    motif_by_len = {}
    has_locks = False
    for p_idx, line in enumerate(lines):
        share = usable_beats * (max(1, line_syllables[p_idx]) / total_syls)
        line_end = min(total_beats, cursor + max(1.5, share))
        # Avoid stepping into an instrumental break if avoidable
        for ba, bb in sorted(blocked_ranges):
            if cursor < ba < line_end and (bb + 0.5) < total_beats:
                if line_end - ba > (ba - cursor):
                    cursor = bb + 0.25
                    line_end = min(total_beats, cursor + max(1.5, share))
        raw_notes = _line_rhythms(line, cursor, line_end, dictionaries)
        if not raw_notes:
            continue

        # Collect user-edited locked pitches by matching index inside existing phrase
        locked = {}
        existing_p = existing_phrases[p_idx] if p_idx < len(existing_phrases) else None
        existing_notes = (existing_p or {}).get("notes") or []
        # A hand-edited boundary also changes the adjacent note. Keep the whole
        # rhythm on a variation when the syllables still correspond one to one.
        if (variation and len(existing_notes) == len(raw_notes)
                and any(note.get("userEdited") for note in existing_notes)
                and all(old.get("lyric") == new["lyric"] and "beat" in old and "beats" in old
                        for old, new in zip(existing_notes, raw_notes))):
            for old, new in zip(existing_notes, raw_notes):
                new["beat"] = float(old["beat"])
                new["beats"] = float(old["beats"])
        for i, note in enumerate(raw_notes):
            if i < len(existing_notes) and existing_notes[i].get("userEdited"):
                locked[i] = int(existing_notes[i].get("midi", center_midi))
                if "beat" in existing_notes[i]:
                    note["beat"] = float(existing_notes[i]["beat"])
                if "beats" in existing_notes[i]:
                    note["beats"] = float(existing_notes[i]["beats"])

        # Look for an earlier phrase with a matching syllable pattern (+/- 1) for motif reuse
        motif = None
        for prev_len, prev_intervals in motif_by_len.items():
            if abs(prev_len - len(raw_notes)) <= 1:
                motif = prev_intervals
                break

        pitches = _compose_phrase_pitches(
            raw_notes,
            harmony["chords"],
            harmony["keyRoot"],
            harmony["keyMode"],
            low_midi,
            high_midi,
            variation=variation,
            motif_intervals=motif,
            locked_pitches=locked,
            is_final_line=(p_idx == n_lines - 1),
        )
        if len(pitches) >= 2 and len(raw_notes) not in motif_by_len:
            motif_by_len[len(raw_notes)] = [pitches[k + 1] - pitches[k] for k in range(len(pitches) - 1)]

        notes_out = []
        for i, (note, midi) in enumerate(zip(raw_notes, pitches)):
            item = {
                "beat": note["beat"],
                "beats": note["beats"],
                "midi": int(midi),
                "lyric": note["lyric"],
            }
            if i in locked:
                item["userEdited"] = True
            notes_out.append(item)

        phrase_item = {"notes": notes_out, "lyrics": line}
        if existing_p and existing_p.get("voice"):
            phrase_item["voice"] = existing_p["voice"]
        phrases_out.append(phrase_item)
        cursor = notes_out[-1]["beat"] + notes_out[-1]["beats"] + breath

        has_locks = has_locks or bool(locked)

    result = {
        "phrases": phrases_out,
        "key": harmony["key"],
        "keyCandidates": harmony["keyCandidates"],
        "chords": harmony["chords"],
        "chordText": harmony["chordText"],
        "bpm": est_bpm,
        "offset": est_offset,
        "beatGrid": used_grid,
        "variation": variation,
    }
    if variation and has_locks:
        # A changed lyric or trim can make the old edits incompatible. Reject
        # the variation before it replaces the previous score.
        for _ in singing.schedule({**result, "defaultVoice": "default"}, len(audio)):
            pass
    return result


def render_melody_preview(payload):
    """Synthesize a fast musical tone-over-backing WAV to audition a melody."""
    backing_path = payload.get("backing")
    if not backing_path:
        raise ValueError("Import a backing track first.")
    phrases = payload.get("phrases") or []
    notes = [note for p in phrases for note in (p.get("notes") or [])]
    if not notes:
        raise ValueError("Add or create a melody first.")
    output_path = Path(payload["output"])
    output_path.parent.mkdir(parents=True, exist_ok=True)

    backing_start = float(payload.get("backingStart", 0.0) or 0.0)
    backing_end = payload.get("backingEnd")
    bpm = float(payload.get("bpm") or 90.0)
    offset = float(payload.get("offset") or 0.0)
    beat_grid = payload.get("beatGrid")
    backing_gain = float(payload.get("backingGain", 0.65) if payload.get("backingGain") is not None else 0.65)

    with tempfile.TemporaryDirectory(dir=output_path.parent) as work:
        back_wav = Path(work) / "back.wav"
        singing.decode(Path(backing_path), back_wav, 2)
        with wave.open(str(back_wav), "rb") as wf:
            raw = np.frombuffer(wf.readframes(wf.getnframes()), dtype="<i2").reshape(-1, 2).astype(np.float32) / 32768.0
        a = max(0, min(len(raw) - 1, round(max(0.0, backing_start) * n.RATE)))
        b = len(raw) if backing_end is None else max(a + 1, min(len(raw), round(float(backing_end) * n.RATE)))
        stereo = raw[a:b] * backing_gain

        melody_buf = np.zeros(len(stereo), dtype=np.float32)
        for note in notes:
            beat = float(note.get("beat", 0.0))
            beats = max(0.08, float(note.get("beats", 1.0)))
            midi = int(note.get("midi", 60))
            t0 = beat_to_seconds(beat, bpm, offset, beat_grid)
            t1 = beat_to_seconds(beat + beats, bpm, offset, beat_grid)
            i0 = max(0, round(t0 * n.RATE))
            i1 = min(len(melody_buf), max(i0 + 1, round(t1 * n.RATE)))
            if i0 >= len(melody_buf) or i1 <= i0:
                continue
            dur_n = i1 - i0
            t = np.arange(dur_n, dtype=np.float32) / n.RATE
            freq = 440.0 * (2.0 ** ((midi - 69) / 12.0))
            tone = (
                0.70 * np.sin(2.0 * np.pi * freq * t)
                + 0.22 * np.sin(4.0 * np.pi * freq * t)
                + 0.08 * np.sin(6.0 * np.pi * freq * t)
            )
            env = np.ones(dur_n, dtype=np.float32)
            att = min(int(0.015 * n.RATE), dur_n // 3)
            rel = min(int(0.035 * n.RATE), dur_n // 2)
            if att > 1:
                env[:att] = np.linspace(0.0, 1.0, att, dtype=np.float32)
            if rel > 1:
                env[-rel:] = np.linspace(1.0, 0.0, rel, dtype=np.float32)
            melody_buf[i0:i1] += 0.32 * tone * env

        mix = np.clip(stereo + melody_buf[:, None], -0.98, 0.98)
        tmp = Path(work) / "preview.wav"
        with wave.open(str(tmp), "wb") as out_wf:
            out_wf.setparams((2, 2, n.RATE, 0, "NONE", "not compressed"))
            out_wf.writeframes((mix * 32767.0).round().astype("<i2").tobytes())
        tmp.replace(output_path)
    return {"file": str(output_path), "seconds": round(len(stereo) / n.RATE, 3)}
