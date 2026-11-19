import random
import array
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import hook_audio as audio  # noqa: E402
import spc_hook as hook  # noqa: E402


def passing(**changes) -> dict:
    metrics = {"level_db": 0.2, "corr": 0.99, "stall_s": 0.0, "drift_ms": 0.0, "silent_plain": False}
    metrics.update(changes)
    return metrics


class VerdictTest(unittest.TestCase):
    def test_matching_audio_passes(self):
        self.assertTrue(audio.verdict(passing()))

    def test_each_limit_rejects(self):
        self.assertFalse(audio.verdict(passing(level_db=audio.LEVEL_MAX_DB + 0.5)))
        self.assertFalse(audio.verdict(passing(corr=audio.CORR_MIN - 0.05)))
        self.assertFalse(audio.verdict(passing(stall_s=0.5)))
        self.assertFalse(audio.verdict(passing(drift_ms=audio.DRIFT_MAX_MS + 10)))

    def test_silent_plain_song_is_not_accepted(self):
        self.assertFalse(audio.verdict(passing(silent_plain=True)))

    def test_pcm_silence_and_stalls_use_dbfs_not_unnormalized_integer_power(self):
        quiet = audio.envelope(bytes(audio.BLOCK * 2 * 20))
        audible = audio.envelope(array.array("h", [1000] * audio.BLOCK * 20).tobytes())
        self.assertTrue(all(level < audio.FLOOR_DB for level in quiet))
        self.assertTrue(audio.similarity(quiet, quiet)["silent_plain"])
        metrics = audio.similarity(audible, quiet)
        self.assertEqual(metrics["stall_s"], 0.2)
        self.assertFalse(audio.verdict(metrics))


class DriftTest(unittest.TestCase):
    def envelope(self) -> list[float]:
        rng = random.Random(3)
        return [rng.uniform(-40, 0) for _ in range(3000)]

    def test_identical_runs_have_no_drift(self):
        plain = self.envelope()
        self.assertEqual(audio.drift_ms(plain, list(plain)), 0.0)

    def test_five_block_shift_is_fifty_ms(self):
        plain = self.envelope()
        hooked = [plain[0]] * 5 + plain[:-5]
        self.assertEqual(audio.drift_ms(plain, hooked), 50.0)


class HotSitesTest(unittest.TestCase):
    def test_executed_instructions_most_frequent_first(self):
        probe = {"exec_sites": [[0x0500, 3], [0x0400, 90], [0x0600, 3]]}
        self.assertEqual(hook.hot_sites(bytearray(0x10000), probe), [0x0400, 0x0500, 0x0600])


class BuildTableTest(unittest.TestCase):
    def test_first_passing_candidate_per_key_is_kept(self):
        rows = [
            {"file": "a.spc", "candidates": [
                {"site": 0x1000, "key": "k1", "fit": True, "pass": False, "level_db": 9.0,
                 "corr": 0.2, "drift_ms": 0.0},
                {"site": 0x1003, "key": "k1", "fit": True, "pass": True, "level_db": 0.1,
                 "corr": 0.99, "drift_ms": 0.0},
            ]},
            {"file": "b.spc", "candidates": [
                {"site": 0x2000, "key": "k2", "fit": True, "pass": True, "level_db": 0.3,
                 "corr": 0.98, "drift_ms": 10.0},
                {"site": 0x2001, "key": "k2", "fit": True, "pass": True, "level_db": 0.2,
                 "corr": 0.99, "drift_ms": 0.0},
            ]},
            {"file": "c.spc", "candidates": [
                {"site": 0x3000, "key": "k3", "fit": True, "pass": False, "level_db": 5.0,
                 "corr": 0.5, "drift_ms": 0.0},
            ]},
        ]
        table = audio.build_table(rows)
        self.assertEqual(sorted(table), ["k1", "k2"])
        self.assertTrue(table["k1"]["read"].startswith("$1003"))
        self.assertTrue(table["k2"]["read"].startswith("$2000"))


if __name__ == "__main__":
    unittest.main()
