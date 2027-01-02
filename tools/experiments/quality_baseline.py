"""Offline Cycle 01 measurement harness. No inference or acceptance decisions."""
import argparse
import csv
import hashlib
import json
import math
import platform
import subprocess
import sys
from pathlib import Path

import numpy as np


def word_errors(reference, transcript):
    """Word errors per reference word. Ignores case, counts punctuation as spelling."""
    if not isinstance(reference, str) or not isinstance(transcript, str):
        raise ValueError("Expected reference and transcript text")
    words = reference.casefold().split()
    if not words:
        raise ValueError("Empty reference")
    previous = list(range(len(words) + 1))
    for i, spoken in enumerate(transcript.casefold().split(), 1):
        row = [i]
        for j, expected in enumerate(words, 1):
            row.append(min(row[-1] + 1, previous[j] + 1,
                           previous[j - 1] + (spoken != expected)))
        previous = row
    return previous[-1] / len(words)


def singing(reference_hz, observed_hz, onset_errors_ms):
    """Stable aligned frames, and one onset error per reference note, null if missed."""
    target = np.asarray(reference_hz, dtype=float)
    measured = np.asarray(observed_hz, dtype=float)
    errors = np.asarray([e for e in onset_errors_ms if e is not None], dtype=float)
    if (target.ndim != 1 or target.shape != measured.shape or not target.size
            or errors.ndim != 1 or not len(onset_errors_ms)
            or not all(np.isfinite(a).all() for a in (target, measured, errors))
            or (target <= 0).any() or (measured < 0).any()):
        raise ValueError("Invalid aligned stable frames or onset errors")
    voiced = measured > 0
    cents = np.abs(1200 * (np.log2(measured[voiced]) - np.log2(target[voiced])))
    return dict(frames=len(target), voiced_coverage=float(voiced.mean()),
                median_abs_cents=float(np.median(cents)) if cents.size else None,
                within_50_cents=float((cents <= 50).sum() / len(target)),
                onset_count=len(onset_errors_ms), onset_coverage=len(errors) / len(onset_errors_ms),
                median_onset_ms=float(np.median(abs(errors))) if errors.size else None,
                p95_onset_ms=float(np.percentile(abs(errors), 95)) if errors.size else None)


def guide_coverage(notes, truth, duration):
    """Union of detected intervals outside reference events, clipped to the guide."""
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError("Invalid guide duration")
    events = []
    for group, intervals in enumerate((notes, truth)):
        for start, _, length in intervals:
            if not math.isfinite(start + length) or length <= 0:
                raise ValueError("Invalid note interval")
            a, b = max(0, start), min(duration, start + length)
            if a < b:
                events.extend([(a, group, 1), (b, group, -1)])
    active = [0, 0]
    previous = outside = 0.0
    for time, group, change in sorted(events):
        if active[0] and not active[1]:
            outside += time - previous
        active[group] += change
        previous = time
    return outside / duration


def evaluate(case):
    suite = case["suite"]
    data = case["input"]
    if suite == "singing":
        return singing(**data)
    if suite == "narration":
        return dict(wer=word_errors(**data))
    if suite == "guide":
        return dict(outside_reference_fraction=guide_coverage(**data))
    raise ValueError("Unknown suite")


def run(manifest):
    rows = []
    seen = set()
    for case in manifest["cases"]:
        key = case["id"]
        if not key or key in seen or case["evidence"] != "synthetic":
            raise ValueError("Expected unique synthetic case IDs")
        seen.add(key)
        payload = json.dumps(case["input"], sort_keys=True, allow_nan=False).encode()
        rows.append(dict(id=key, suite=case["suite"], evidence="synthetic",
                         input_sha256=hashlib.sha256(payload).hexdigest(), **evaluate(case)))
    if not rows:
        raise ValueError("Empty manifest")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path, help="New directory for JSON and CSV")
    args = parser.parse_args()
    try:
        raw = args.manifest.read_bytes()
        rows = run(json.loads(raw))
        root = Path(__file__).resolve().parents[2]
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        # Results from edited files can't be reproduced from the revision alone.
        dirty = bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=root, text=True).strip())
        report = dict(revision=revision, uncommitted_changes=dirty, harness_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                      manifest_sha256=hashlib.sha256(raw).hexdigest(), python=platform.python_version(),
                      numpy=np.__version__, platform=platform.system(), architecture=platform.machine(),
                      rows=rows)
        args.output.mkdir()
        (args.output / "results.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
        with (args.output / "results.csv").open("w", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=sorted({k for row in rows for k in row}))
            writer.writeheader()
            writer.writerows(rows)
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
