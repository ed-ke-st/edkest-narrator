import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "tools/experiments/quality_baseline.py"
sys.path.insert(0, str(SCRIPT.parent))
import quality_baseline as baseline


class BaselineTests(unittest.TestCase):
    def test_pitch_and_timing(self):
        row = baseline.singing([440] * 4, [440, 440 * 2**(35/1200), 880, 0], [-20, 80])
        self.assertAlmostEqual(row["median_abs_cents"], 35)
        self.assertEqual(row["voiced_coverage"], .75)
        self.assertEqual(row["within_50_cents"], .5)
        self.assertEqual(row["median_onset_ms"], 50)
        self.assertIsNone(baseline.singing([440], [0], [0])["median_abs_cents"])

    def test_missed_onsets_are_reported(self):
        row = baseline.singing([440], [440], [-20, None, 80, None])
        self.assertEqual((row["onset_count"], row["onset_coverage"]), (4, .5))
        self.assertEqual(row["median_onset_ms"], 50)
        row = baseline.singing([440], [440], [None])
        self.assertEqual(row["onset_coverage"], 0)
        self.assertIsNone(row["median_onset_ms"])
        self.assertIsNone(row["p95_onset_ms"])
        with self.assertRaises(ValueError):
            baseline.singing([440], [440], [])

    def test_saved_report(self):
        case = dict(id="ok", suite="narration", evidence="synthetic",
                    input=dict(reference="one two", transcript="one"))
        with tempfile.TemporaryDirectory() as folder:
            source, dest = Path(folder) / "manifest.json", Path(folder) / "out"
            source.write_text(json.dumps(dict(cases=[case])))
            subprocess.run([sys.executable, SCRIPT, source, dest], check=True)
            report = json.loads((dest / "results.json").read_text())
            self.assertEqual(report["rows"][0]["wer"], .5)
            self.assertIsInstance(report["uncommitted_changes"], bool)
            self.assertIn("0.5", (dest / "results.csv").read_text())
            before = (dest / "results.json").read_bytes()
            again = subprocess.run([sys.executable, SCRIPT, source, dest], capture_output=True)
            self.assertEqual(again.returncode, 2)
            self.assertEqual((dest / "results.json").read_bytes(), before)

    def test_transcript(self):
        self.assertEqual(baseline.word_errors("One two three four", "one two five four"), .25)
        self.assertEqual(baseline.word_errors("one two", ""), 1)
        self.assertEqual(baseline.word_errors("one", "one two"), 1)

    def test_guide_duration(self):
        notes = [(1, 60, .6), (1.59, 60, 3), (2, 60, .5)]
        self.assertAlmostEqual(baseline.guide_coverage(notes, notes[:1], 5), 2.99 / 5)
        self.assertAlmostEqual(baseline.guide_coverage(notes, [], 5), 3.59 / 5)
        self.assertEqual(baseline.guide_coverage([], [], 5), 0)

    def test_failure_exits(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "manifest.json"
            dest = Path(folder) / "out"
            for cases in ([], [{"id": "bad", "suite": "singing", "evidence": "synthetic",
                                  "input": dict(reference_hz=[440], observed_hz=[-1], onset_errors_ms=[0])}],
                          [{"id": "bad", "suite": "narration", "evidence": "synthetic",
                                  "input": dict(reference=None, transcript="one")}],
                          [{"id": "real", "suite": "narration", "evidence": "recording",
                                  "input": dict(reference="one", transcript="one")}]):
                source.write_text(json.dumps(dict(cases=cases)))
                result = subprocess.run([sys.executable, SCRIPT, source, dest], capture_output=True)
                self.assertEqual(result.returncode, 2)
                self.assertFalse(dest.exists())


if __name__ == "__main__":
    unittest.main()
