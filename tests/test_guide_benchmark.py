import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools/experiments"))
import guide_benchmark as bench


class GuideBenchmarkTests(unittest.TestCase):
    def test_scoring(self):
        ref = [(1, 60, .4)]
        self.assertEqual(bench.score([(1.05, 60, .4)], ref)["matched"], 1)
        self.assertEqual(bench.score([(1.06, 60, .4), (1, 48, .4)], ref)["matched"], 0)
        self.assertEqual(bench.score(ref * 2, ref)["false_positives"], 1)
        self.assertIsNone(bench.score(ref, [])["onset_f1"])

    def test_duplicate_order_and_control_penalty(self):
        ref = [(1, 60, .4)]
        notes = [(1, 60, .8)] + ref
        result = bench.score(notes, ref)
        self.assertEqual(result, bench.score(notes[::-1], ref))
        self.assertEqual(result["matched_both_edges"], 1)
        rows = [dict(tracker="a", expected=1, **result),
                dict(tracker="a", expected=0, **bench.score(ref, [])),
                dict(tracker="b", expected=0, **bench.score([], []))]
        totals = bench.totals(rows)
        self.assertEqual(totals["a"]["matched_both_edges_f1"], .5)
        self.assertEqual(totals["a"]["false_positives"], 2)
        self.assertIsNone(totals["b"]["matched_f1"])

    def test_false_onset_categories(self):
        ref = [(1., 60, .5)]
        notes = ref + [(1.2, 60, .1), (1.3, 48, .1), (1.4, 61, .1), (1.5, 60, .1)]
        scored = bench.score(notes, ref)
        self.assertEqual(scored["false_positives"], 4)
        for key in ("outside_reference", "same_pitch_extra", "octave_extra", "other_pitch_extra"):
            self.assertEqual(scored[key], 1)
        self.assertEqual(bench.score(notes, [])["outside_reference"], len(notes))

    def test_mistimed_onset(self):
        ref = [(1., 60, .5)]
        for onset in (1.055, .9):
            result = bench.score([(onset, 60, .4)], ref)
            self.assertEqual((result["matched"], result["mistimed_onset"]), (0, 1))
            self.assertEqual((result["same_pitch_extra"], result["outside_reference"]), (0, 0))
        # One missed event explains one note. Later fragments stay extras.
        pieces = [(1.3, 60, .1), (1.1, 60, .1)]
        result = bench.score(pieces, ref)
        self.assertEqual((result["mistimed_onset"], result["same_pitch_extra"]), (1, 1))
        self.assertEqual(result, bench.score(pieces[::-1], ref))
        # A note that ends before the event, or has another pitch, did not find it.
        self.assertEqual(bench.score([(.5, 60, .5)], ref)["outside_reference"], 1)
        self.assertEqual(bench.score([(1.1, 72, .4)], ref)["octave_extra"], 1)

    def test_extras_between_adjacent_events(self):
        ref = [(1., 60, .5), (1.5, 62, .5)]
        for midi, key in ((60, "same_pitch_extra"), (62, "same_pitch_extra"),
                          (74, "octave_extra"), (65, "other_pitch_extra")):
            with self.subTest(midi=midi):
                self.assertEqual(bench.score(ref + [(1.47, midi, .1)], ref)[key], 1)

    def test_false_positive_length(self):
        ref = [(1., 60, .5)]
        short, long = (bench.score(ref + [(3., 60, length)], ref) for length in (.1, 60.))
        self.assertEqual(short["false_positives"], long["false_positives"])
        self.assertAlmostEqual(short["false_positive_seconds"], .1)
        self.assertAlmostEqual(long["false_positive_seconds"], 60)
        self.assertEqual(bench.score(ref, ref)["false_positive_seconds"], 0)
        rows = [dict(tracker="a", expected=1, **row) for row in (short, long)]
        self.assertAlmostEqual(bench.totals(rows)["a"]["false_positive_seconds"], 60.1)

    def test_empty_audio(self):
        for prepare in (bench.gate_quiet_frames, bench.attenuate_stationary):
            self.assertEqual(len(prepare(np.zeros(0, dtype=np.float32))), 0)

    def test_all_stress_events_accounted_for(self):
        def silent_detector(path):
            return []
        rows = bench.benchmark({"silent": silent_detector}, bench.challenges)
        result = bench.totals(rows)["silent"]
        self.assertEqual(len(rows), 11)
        self.assertEqual(result["expected"], 60)
        self.assertEqual(result["matched_both_edges_f1"], 0)
        self.assertEqual(result["false_positives"], 0)

    def test_mixes(self):
        cases = {key: audio for key, audio, _ in bench.fixtures()}
        clean = cases["clean"]
        for db in (3, 10):
            noise = cases[f"guide_plus_{db}dB"] - clean
            self.assertAlmostEqual(20 * np.log10(np.linalg.norm(clean) / np.linalg.norm(noise)), db)
        self.assertTrue(all(np.max(np.abs(x)) < 1 for x in cases.values()))

    def test_same_pcm_for_each_tracker(self):
        seen = []
        def record(path):
            seen.append(path.read_bytes())
            return []
        rows = bench.benchmark({"first": record, "second": record})
        self.assertEqual(len(rows), 16)
        self.assertEqual(seen[::2], seen[1::2])

    def test_expanded_range(self):
        original = bench.singing._frame_pitch
        rows = bench.benchmark({"expanded": bench.expanded})
        self.assertIs(bench.singing._frame_pitch, original)
        upper = next(row for row in rows if row["case"] == "upper_range")
        self.assertEqual(upper["detected_midi"], [pitch for _, pitch, _ in bench.HIGH])

    def test_filter_controls(self):
        for case, audio, _ in bench.fixtures():
            if case == "sustained":
                np.testing.assert_array_equal(bench.attenuate_stationary(audio), audio)
        read = bench.singing.n.read_wav
        rows = bench.benchmark({"filtered": bench.filtered})
        self.assertIs(bench.singing.n.read_wav, read)
        for row, (_, _, truth) in zip(rows, bench.fixtures()):
            with self.subTest(case=row["case"]):
                self.assertEqual(row["matched"], len(truth))
                self.assertEqual(row["false_positives"], 0)

    def test_long_filter_batches(self):
        mix = next(x for key, x, _ in bench.fixtures() if key == "guide_plus_3dB")
        audio = np.tile(mix.astype(np.float32), 3)[:-137]
        before = audio.copy()
        real_fft = np.fft.rfft
        sizes = []
        def measure(frames):
            sizes.append(len(frames))
            return real_fft(frames)
        with unittest.mock.patch.object(np.fft, "rfft", measure):
            result = bench.attenuate_stationary(audio)
        self.assertEqual(sizes[0], 512)
        self.assertLessEqual(max(sizes[1:]), 128)
        self.assertEqual(result.shape, audio.shape)
        self.assertTrue(np.all(np.isfinite(result)))
        np.testing.assert_array_equal(audio, before)
        np.testing.assert_array_equal(result, bench.attenuate_stationary(audio))

    def test_challenge_levels(self):
        cases = {key: audio for key, audio, _ in bench.challenges()}
        self.assertEqual(len(cases), 11)
        for key, audio, truth in bench.challenges():
            np.testing.assert_array_equal(audio, cases[key])
            self.assertLess(np.max(np.abs(audio)), 1)
            self.assertEqual(len(truth), 0 if key == "modulated_only" else 6)
        for pitch in (45, 63, 75):
            guide = cases[f"vibrato_{pitch}"]
            for db in (0, 6):
                noise = cases[f"vibrato_{pitch}_{db}dB"] - guide
                self.assertAlmostEqual(20 * np.log10(np.linalg.norm(guide) / np.linalg.norm(noise)), db)

    def test_gate_shape_silence_and_gain(self):
        silent = np.zeros(1031, dtype=np.float32)
        np.testing.assert_array_equal(bench.gate_quiet_frames(silent), silent)
        audio = np.ones(1031, dtype=np.float32)
        audio[:480] = .05
        result = bench.gate_quiet_frames(audio)
        self.assertEqual(len(result), len(audio))
        self.assertEqual(result[0], 0)
        self.assertEqual(result[-1], 1)
        np.testing.assert_allclose(bench.gate_quiet_frames(audio * .25), result * .25)
        self.assertTrue(np.all(result <= audio))

    def test_end_timing(self):
        ref = [(1., 60, .5)]
        for onset, duration, expected in [(1., .55, 1), (1.04, .54, 0), (.96, .54, 1)]:
            result = bench.score([(onset, 60, duration)], ref)
            self.assertEqual(result["matched_both_edges"], expected)
            self.assertAlmostEqual(result["mean_end_error_ms"], abs(onset + duration - 1.5) * 1000)
        self.assertIsNone(bench.score([(1., 61, .5)], ref)["mean_end_error_ms"])

    def test_conditions_partition_stress_events(self):
        rows = [dict(case=name, tracker="control", expected=len(truth),
                     **bench.score([], truth)) for name, _, truth in bench.challenges()]
        groups = bench.by_condition(rows)
        self.assertEqual({key: value["control"]["expected"] for key, value in groups.items()},
                         {"clean": 18, "6dB": 18, "0dB": 18, "dynamic_range": 6, "modulated_only": 0})
        self.assertIsNone(groups["modulated_only"]["control"]["matched_f1"])
