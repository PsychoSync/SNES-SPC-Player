import math
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import spc_bands as bands  # noqa: E402


def brr_block(header: int, nibbles: list[int]) -> bytes:
    data = bytearray([header])
    for i in range(0, 16, 2):
        data.append(((nibbles[i] & 15) << 4) | (nibbles[i + 1] & 15))
    return bytes(data)


class Tables(unittest.TestCase):
    def test_attenuation_counts_steps_below_full_level(self):
        att = bands.attenuation_table()
        self.assertEqual(att[255], 0)
        self.assertEqual(att[127], round(20 * math.log10(2) / bands.STEP_DB))
        self.assertTrue(all(a >= b for a, b in zip(att, att[1:])))
        self.assertEqual(att[0], att[1])

    def test_pitch_4096_is_no_shift_and_an_octave_is_three_bands(self):
        table = bands.shift_table()
        index = lambda pitch: pitch // bands.SHIFT_STEP
        self.assertEqual(table[index(0x1000)], bands.SHIFT_BIAS)
        self.assertEqual(table[index(0x2000)], bands.SHIFT_BIAS + 3)
        self.assertEqual(table[index(0x0800)], bands.SHIFT_BIAS - 3)
        self.assertEqual(len(table), 0x4000 // bands.SHIFT_STEP)

    def test_edges_are_the_29_third_octave_bands(self):
        self.assertEqual(len(bands.EDGES), bands.BANDS + 1)
        ratios = [b / a for a, b in zip(bands.EDGES, bands.EDGES[1:])]
        self.assertTrue(all(1.24 < r < 1.29 for r in ratios))

    def test_generic_profile_is_a_valid_profile(self):
        profile = bands.generic_profile()
        self.assertEqual(len(profile), bands.PROFILE_SIZE)
        self.assertEqual(profile[bands.EXTENT_OFFSET:], bytes([0, 28]))
        self.assertTrue(all(0 < s <= bands.BAR_STEPS for s in profile[:bands.BANDS]))


class Analysis(unittest.TestCase):
    def test_brr_filter_0_shifts_the_nibbles(self):
        samples = bands.decode_brr(brr_block(0x40 | 0x01, [1, -1, 2, -2] + [0] * 12), 0, 0)
        self.assertEqual(samples[:4], [8, -8, 16, -16])
        self.assertEqual(len(samples), 16)

    def test_looping_sample_is_followed_around_its_loop(self):
        ram = brr_block(0x40, [1] * 16) + brr_block(0x40 | 0x03, [2] * 16)
        samples = bands.decode_brr(ram, 0, 9)
        self.assertEqual(len(samples), bands.MAX_SAMPLES)
        self.assertEqual(samples[16], 16)                # second block
        self.assertEqual(samples[32], 16)                # back in the loop

    def test_one_shot_sample_stops_at_its_end_block(self):
        ram = brr_block(0x40 | 0x01, [1] * 16) + bytes(9)
        self.assertEqual(len(bands.decode_brr(ram, 0, 0)), 16)

    def test_a_sine_lands_in_its_band_at_the_right_level(self):
        freq = 1000                                      # band 16: 898 Hz to 1.12 kHz
        samples = [round(4096 * math.sin(2 * math.pi * freq * n / bands.SAMPLE_RATE))
                   for n in range(bands.FFT_SIZE)]
        profile = bands.analyse(samples)
        steps = list(profile[:bands.BANDS])
        self.assertEqual(steps.index(max(steps)), 16)
        self.assertAlmostEqual(max(steps), bands.BAR_STEPS, delta=2)   # a quarter of full scale fills the bar
        self.assertLess(steps[10], steps[16] - 15)       # far bands are quiet
        self.assertEqual(profile[bands.EXTENT_OFFSET] <= 16 <= profile[bands.EXTENT_OFFSET + 1], True)

    def test_silence_has_no_profile(self):
        self.assertIsNone(bands.analyse([0] * 2000))

    def test_blob_maps_sample_numbers_to_profiles(self):
        ram = bytearray(0x10000)
        base = 0x0300
        sample = 0x0400
        ram[base:base + 4] = bytes([sample & 255, sample >> 8, sample & 255, sample >> 8])
        loop_block = brr_block(0x80 | 0x03, [4, 7, 4, -7] * 4)
        ram[sample:sample + 9] = loop_block
        dsp = bytearray(128)
        dsp[0x5D] = base >> 8
        blob = bands.song_profiles(bytes(ram), bytes(dsp))
        self.assertEqual(len(blob), 256 + bands.PROFILE_SIZE)
        self.assertEqual(blob[0], 1)
        self.assertEqual(sum(blob[:256]), 1)


if __name__ == "__main__":
    unittest.main()
