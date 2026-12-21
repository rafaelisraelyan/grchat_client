"""Run with python -B -m unittest discover -s test/profile/windows."""
import unittest

import window_summary as metrics


class WindowProfileTests(unittest.TestCase):
    def test_combine_only_measured_intervals(self):
        ordered = ("switch", "resize", "seed", "historyLoad", "history",
                   "mediaLoad", "media", "soak", "idle")
        profile = {
            "marks": {name: 100 * i for i, name in enumerate(ordered)},
            "frames": [[i * 100, 1, 2, 3] for i in range(len(ordered))],
        }
        combined = metrics.frames(profile, "combined")
        self.assertEqual([x[0] for x in combined], [0, 100, 300, 400, 500, 600])
        self.assertEqual(metrics.frames(profile, "resize"), [[100, 1, 2, 3]])

    def test_stage_budget_is_distinct_from_total_span(self):
        rows = [
            [1, 16666, 1000, 22000],
            [2, 16667, 1, 16668],
            [3, 1, 40000, 40001],
            [4, 51000, 52000, 103000],
        ]
        result = metrics.stage(rows, 300)
        self.assertEqual(result["n"], 4)
        self.assertEqual(result["miss60"], 3)
        self.assertEqual(result["missBuild60"], 2)
        self.assertEqual(result["missRaster60"], 2)
        self.assertEqual(result["missSpan60"], 4)
        self.assertEqual(result["over2x"], 2)
        self.assertEqual(result["over3x"], 1)
        self.assertEqual(result["pct60"], 75)
        self.assertEqual(result["stage"]["p99Ms"], 52)

    def test_nearest_rank_includes_last_percentile_spike(self):
        result = metrics.time_stats(range(100, 10100, 100))
        self.assertEqual(result["p50Ms"], 5)
        self.assertEqual(result["p95Ms"], 9.5)
        self.assertEqual(result["p99Ms"], 9.9)
        self.assertEqual(result["maximumMs"], 10)
        self.assertEqual(metrics.time_stats([]), {"n": 0})

    def test_run_validation_rejects_short_scroll_and_flags_overlap(self):
        meta = {"cycles": 4, "seconds": 30, "diagnostic": False,
                "buildOverlap": 0, "otherChanged": False, "otherCpu": 0.1}
        profile = {
            "fixture": "local-synthetic", "errors": [], "rss": [1] * 4,
            "sizeCalls": [1] * 96,
            "details": {"nativeWidths": 25, "c:routes": 1000, "c:journal": 32,
                        "history distance": 16000, "media distance": 7000},
        }
        self.assertTrue(metrics.valid_run(meta, profile))
        self.assertFalse(metrics.valid_run(dict(meta, buildOverlap=1), profile))
        self.assertFalse(metrics.valid_run(dict(meta, otherCpu=12), profile))
        profile["details"]["history distance"] = 6036
        with self.assertRaisesRegex(ValueError, "Insufficient scrolling"):
            metrics.valid_run(meta, profile)

    def test_native_clock_conversion_and_single_process_present(self):
        profile = {
            "marks": {"resize": 1000, "seed": 50000},
            "frames": [[2000, 3100, 19000, 22500]],
            "metrics": [[1500, 1200, 900, 1.5]],
            "layout": [[2500, 2200]],
            "paint": [[4800, 100]],
            "sizeCalls": [[1100, 25100]],
            "details": {"nativeWidths": 1},
            "qpc": [[998, 40000, 1002]],
            "etwRequested": True,
        }
        native = {
            "qpcFrequency": 10000000,
            "events": [
                [41000, 241000, 5, 1200, 900, 144],
                [44200, 0, 10042, 0, 0, 0],
                [124200, 0, 10043, 0, 0, 0],
            ],
            "samples": [[i] + [0] * 24 for i in (9001, 9002)],
            "etw": [0] * 5, "accepted": 2, "lost": 0,
        }
        result = metrics.correlate(profile, native)
        self.assertEqual(result["wmSize"]["maximumMs"], 20)
        self.assertEqual(result["lastWMSizeToMetrics"]["maximumMs"], 0.4)
        self.assertEqual(result["dxgiPresent"]["maximumMs"], 8)
        self.assertEqual(result["slow"][0]["width"], 800)
        self.assertEqual(result["slow"][0]["layoutUs"], 2200)
        self.assertEqual(result["slow"][0]["sinceWMSizeUs"], 900)

    def test_heap_summary_excludes_probe_and_gc_samples(self):
        indices = [0, 9900, 20, 40, 9901, 9902, 9903, 9904]
        profile = {
            "cycles": 40,
            "rss": [[i, i * 1048576] for i in range(1, 41)],
            "memory": [{"index": i, "heapUsage": 2 * i} for i in indices],
        }
        native = {"samples": [[i] + [0] * 24 for i in indices]}
        result = metrics.memory(profile, native)
        self.assertEqual(result["first20MiB"], 10.5)
        self.assertEqual(result["last20MiB"], 30.5)
        self.assertEqual(result["sampled20ToLast"]["heapUsage"]["delta"], 40)


if __name__ == "__main__":
    unittest.main()
