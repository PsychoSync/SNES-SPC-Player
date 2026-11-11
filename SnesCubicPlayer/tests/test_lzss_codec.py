import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

from lzss_codec import BLOCK_SIZE, lzss_decode_block, lzss_encode_block  # noqa: E402


class LzssRoundTrip(unittest.TestCase):
    def check(self, data: bytes) -> None:
        stream = lzss_encode_block(data)
        out, used = lzss_decode_block(stream, len(data))
        self.assertEqual(out, data)
        self.assertEqual(used, len(stream))

    def test_zeros(self):
        self.check(bytes(BLOCK_SIZE))

    def test_random(self):
        rng = random.Random(1)
        for _ in range(5):
            self.check(bytes(rng.randrange(256) for _ in range(BLOCK_SIZE)))

    def test_repeating_pattern(self):
        self.check(bytes((i % 7) for i in range(BLOCK_SIZE)))

    def test_short_tail(self):
        self.check(b"abcabcabcabcabcabc")

    def test_full_length_matches(self):
        self.check(b"\x55" * 3 + bytes(range(256)) * 3 + bytes(range(253)))


if __name__ == "__main__":
    unittest.main()
