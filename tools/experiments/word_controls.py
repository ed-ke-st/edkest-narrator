#!/usr/bin/env python3
"""Offline experiment: adjust a manually marked region in a copy of a mono WAV.

This changes level and duration, not linguistic stress. Listen before drawing
conclusions about pronunciation or emphasis. No alignment is performed.
"""
import argparse
import hashlib
import json
import math
import os
import tempfile
import subprocess
import wave
from pathlib import Path

import numpy as np


def bind_region(selection, text, pcm, rate, first, last):
    """Bind a Swift TextOccurrence to manually marked frames of one PCM16 take."""
    _validate_region(selection, text, pcm, rate, first, last)
    return dict(selection=dict(selection), sample_rate=rate, first=first, last=last,
                pcm_digest=hashlib.sha256(pcm.tobytes()).hexdigest())


def _validate_region(selection, text, pcm, rate, first, last):
    if not isinstance(selection, dict) or not isinstance(text, str) or selection.get("source") != text:
        raise ValueError("The script changed. Select the word again.")
    start, spelling = selection.get("scalarStart"), selection.get("spelling")
    location, length = selection.get("location"), selection.get("length")
    if (any(type(x) is not int for x in (start, location, length))
            or not isinstance(spelling, str) or not spelling.strip() or start < 0
            or text[start:start + len(spelling)] != spelling
            or len(text[:start].encode("utf-16-le")) != 2 * location
            or len(spelling.encode("utf-16-le")) != 2 * length):
        raise ValueError("The selected word and its offsets disagree.")
    if (any(type(x) is not int for x in (rate, first, last)) or rate <= 0
            or pcm.dtype != np.dtype("<i2") or pcm.ndim != 1
            or not 0 <= first < last <= len(pcm) or last - first < math.ceil(.1 * rate)):
        raise ValueError("Choose valid manual bounds in a mono PCM16 take.")


def apply_regions(edits, text, pcm, rate):
    """Render a JSON list of edits in original frame coordinates. An empty list resets."""
    return render_regions(edits, text, pcm, rate)[0]


def render_regions(edits, text, pcm, rate):
    """Return audio and actual output frame bounds in input edit order."""
    if (not isinstance(edits, list) or type(rate) is not int or rate <= 0
            or pcm.dtype != np.dtype("<i2") or pcm.ndim != 1):
        raise ValueError("Expected an edit list and a mono PCM16 take.")
    pending = []
    digest = hashlib.sha256(pcm.tobytes()).hexdigest()
    for index, edit in enumerate(edits):
        if (not isinstance(edit, dict) or "region" not in edit
                or edit.keys() - {"region", "duration", "gain_db", "stretch"}
                or any(type(edit[k]) not in (int, float) for k in ("gain_db", "duration") if k in edit)):
            raise ValueError("Invalid word controls.")
        region = edit["region"]
        if (not isinstance(region, dict) or type(region.get("sample_rate")) is not int
                or region.get("pcm_digest") != digest or region["sample_rate"] != rate):
            raise ValueError("The source take changed. Mark the word again.")
        first, last = region.get("first"), region.get("last")
        _validate_region(region.get("selection"), text, pcm, rate, first, last)
        controls = {k: v for k, v in edit.items() if k != "region"}
        _validate_controls(**controls)
        pending.append((first, last, controls, index))
    pending.sort(key=lambda item: item[0])
    if any(left[1] > right[0] for left, right in zip(pending, pending[1:])):
        raise ValueError("Marked regions overlap.")
    audio = pcm.astype(np.float64) / 32768
    pieces, cursor, shift = [], 0, 0
    bounds = [None] * len(pending)
    for first, last, controls, index in pending:
        pieces.append(audio[cursor:first])
        adjusted = transform(audio[first:last], rate, 0, (last - first) / rate, **controls)
        pieces.append(adjusted)
        start = first + shift
        bounds[index] = (start, start + len(adjusted))
        shift += len(adjusted) - (last - first)
        cursor = last
    pieces.append(audio[cursor:])
    return np.concatenate(pieces), bounds


def apply_region(region, text, pcm, rate, **controls):
    return apply_regions([dict(controls, region=region)], text, pcm, rate)


def _validate_controls(gain_db=0.0, duration=1.0, stretch="atempo"):
    if stretch not in ("atempo", "rubberband"):
        raise ValueError("Choose atempo or rubberband.")
    if not (-18 <= gain_db <= 12 and .5 <= duration <= 2):
        raise ValueError("Check gain (-18 to 12 dB) and duration (0.5 to 2).")


def transform(audio, rate, start, end, gain_db=0.0, duration=1.0, ffmpeg="ffmpeg", *, stretch="atempo"):
    _validate_controls(gain_db, duration, stretch)
    audio = np.asarray(audio, dtype=np.float64)
    if audio.ndim != 1 or not np.isfinite(audio).all() or not isinstance(rate, (int, np.integer)) or rate <= 0:
        raise ValueError("Use finite mono audio and a positive sample rate.")
    if not all(math.isfinite(x) for x in (start, end)):
        raise ValueError("Controls must be finite numbers.")
    if not (0 <= start < end <= len(audio) / rate):
        raise ValueError("Check the marked region.")
    first, last = round(start * rate), round(end * rate)
    if last - first < math.ceil(.1 * rate):
        raise ValueError("Mark at least 0.1 seconds.")
    if gain_db == 0 and duration == 1:
        return audio.copy()
    original = audio[first:last]
    adjusted = original
    if duration != 1:
        effect = "rubberband=tempo" if stretch == "rubberband" else "atempo"
        command = [ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "f32le", "-ar", str(rate),
                   "-ac", "1", "-i", "pipe:0", "-af", f"{effect}={1 / duration:.12g}",
                   "-f", "f32le", "-acodec", "pcm_f32le", "pipe:1"]
        result = subprocess.run(command, input=original.astype("<f4").tobytes(),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        adjusted = np.frombuffer(result.stdout, dtype="<f4").astype(np.float64)
        if not np.isfinite(adjusted).all():
            raise ValueError("Time stretching returned non-finite samples.")
        if not len(adjusted):
            raise ValueError("Time stretching returned no audio.")
        if abs(len(adjusted) - len(original) * duration) > .02 * rate:
            raise ValueError("The stretched region missed the requested duration by more than 20 ms.")
        # A small requested change can be inside the absolute tolerance yet
        # run in the wrong direction. Do not present that as a successful edit.
        if (len(adjusted) - len(original)) * (duration - 1) <= 0:
            raise ValueError("The duration did not change as requested. Try a larger adjustment.")
        if np.any(original) and not np.any(adjusted):
            raise ValueError("Time stretching erased the selected audio.")
    adjusted = adjusted * (10 ** (gain_db / 20))
    # Blend each end with the corresponding original edge without changing the surroundings.
    fade = min(round(.02 * rate), len(original) // 2, len(adjusted) // 2)
    if fade:
        ramp = np.linspace(0, 1, fade)
        adjusted[:fade] = original[:fade] * (1 - ramp) + adjusted[:fade] * ramp
        adjusted[-fade:] = adjusted[-fade:] * ramp[::-1] + original[-fade:] * (1 - ramp[::-1])
    out = np.concatenate((audio[:first], adjusted, audio[last:]))
    # PCM16 can represent -1 exactly, but +1 would round to 32768.
    if np.min(out) < -1 or np.max(out) >= 32767.5 / 32768:
        raise ValueError("The edit would clip. Reduce gain or choose a quieter source.")
    return out


def comparison(before, after, rate, first, last):
    """Compare actual PCM samples without returning audio, paths or script text."""
    new_last = last + len(after) - len(before)
    if not (0 <= first < last <= len(before) and first < new_last <= len(after)):
        raise ValueError("Invalid comparison bounds.")
    if not (np.array_equal(before[:first], after[:first]) and
            np.array_equal(before[last:], after[new_last:])):
        raise ValueError("Samples outside the marked region changed.")

    def metrics(pcm):
        values = pcm.astype(np.float64) / 32768
        rms = np.sqrt(np.mean(values ** 2))
        return dict(frames=len(pcm), seconds=len(pcm) / rate,
                    rms_dbfs=20 * math.log10(rms) if rms else None,
                    peak=float(np.max(np.abs(values))))

    return dict(sample_rate=rate, start_frame=first, before=metrics(before[first:last]),
                after=metrics(after[first:new_last]), unchanged_prefix_frames=first,
                unchanged_suffix_frames=len(before) - last)


def comparison_preview(before, after, rate, first, last, context):
    """Return original then edited excerpts, sharing the same surrounding samples."""
    if not math.isfinite(context) or not 0 <= context <= 30:
        raise ValueError("Choose 0 to 30 seconds of context per side.")
    pad = round(context * rate)
    left = max(0, first - pad)
    right = min(len(before), last + pad)
    original = before[left:right]
    edited = after[left:right + len(after) - len(before)]
    gap = np.zeros(round(.5 * rate), dtype=before.dtype)
    return np.concatenate((original, gap, edited)), dict(
        original_frames=len(original), separator_frames=len(gap), edited_frames=len(edited),
        edited_start_frame=len(original) + len(gap), source_start_frame=left)


def preview_edit(edits, index, text, pcm, rate, context):
    """Compare one word with its edit bypassed and applied. Keep neighboring edits identical."""
    if not isinstance(edits, list) or type(index) is not int or not 0 <= index < len(edits):
        raise ValueError("Choose an edit to compare.")
    rendered, bounds = render_regions(edits, text, pcm, rate)
    start, end = bounds[index]
    region = edits[index]["region"]
    original = pcm[region["first"]:region["last"]]
    after = np.rint(rendered * 32768).astype("<i2")
    before = np.concatenate((after[:start], original, after[end:]))
    return comparison_preview(before, after, rate, start, start + len(original), context)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--start", type=float, required=True, help="marked start in seconds")
    parser.add_argument("--end", type=float, required=True, help="marked end in seconds")
    parser.add_argument("--gain-db", type=float, default=0)
    parser.add_argument("--duration", type=float, default=1, help="duration multiplier")
    parser.add_argument("--stretch", choices=("atempo", "rubberband"), default="atempo",
                        help="Optional FFmpeg time-stretch filter. Rubber Band requires a compatible FFmpeg build.")
    parser.add_argument("--compare-context", type=float, metavar="SECONDS",
                        help="Write an A/B preview instead of the full edit. Include this much context "
                             "on each side (0–30 s), with 0.5 s between original and edited excerpts.")
    parser.add_argument("--report", action="store_true",
                        help="Print JSON measurements of the original and edited spans.")
    args = parser.parse_args()
    try:
        process(args, parser)
    except (wave.Error, EOFError):
        parser.error("Cannot read the WAV header. Use a complete mono 16-bit PCM WAV file.")
    except FileExistsError:
        parser.error("The output already exists. Choose a new filename.")
    except OSError as exc:
        parser.error(f"Cannot complete the audio edit: {exc.strerror or exc}")


def process(args, parser):
    if args.source.resolve() == args.destination.resolve():
        parser.error("Choose a separate output file.")
    with wave.open(str(args.source), "rb") as source:
        if source.getnchannels() != 1 or source.getsampwidth() != 2 or source.getcomptype() != "NONE":
            parser.error("Use a mono 16-bit PCM WAV file.")
        rate = source.getframerate()
        frames = source.getnframes()
        data = source.readframes(frames)
        if len(data) != 2 * frames:
            parser.error("The WAV file ends before its declared frame count.")
        original = np.frombuffer(data, dtype="<i2")
        samples = original.astype(np.float64) / 32768
    try:
        result = transform(samples, rate, args.start, args.end, args.gain_db, args.duration, stretch=args.stretch)
    except FileNotFoundError:
        parser.error("FFmpeg is required for duration changes. Check that it is installed and on PATH.")
    except subprocess.CalledProcessError:
        parser.error(f"FFmpeg could not stretch the selection. Check that it supports {args.stretch}.")
    except ValueError as exc:
        parser.error(str(exc))
    pcm = np.clip((result * 32768).round(), -32768, 32767).astype("<i2")
    first, last = round(args.start * rate), round(args.end * rate)
    report = comparison(original, pcm, rate, first, last)
    report["stretch_filter"] = args.stretch if args.duration != 1 else None
    if args.compare_context is not None:
        try:
            pcm, report["preview"] = comparison_preview(original, pcm, rate, first, last, args.compare_context)
        except ValueError as exc:
            parser.error(str(exc))
    # Stage beside the destination so readers can only see a complete WAV.
    # A hard link fails atomically if another export already owns the name.
    with tempfile.NamedTemporaryFile(dir=args.destination.parent, prefix=".word-edit-") as output:
        with wave.open(output, "wb") as target:
            target.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            target.writeframes(pcm.tobytes())
        output.flush()
        os.fsync(output.fileno())
        os.link(output.name, args.destination)
    if args.report:
        print(json.dumps(report, allow_nan=False))


if __name__ == "__main__":
    main()
