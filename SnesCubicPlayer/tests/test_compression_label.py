import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import build_rom as br  # noqa: E402


class CompressionLabel(unittest.TestCase):
    def test_counts_each_mode_in_fixed_order(self):
        blocks = [(br.MODE_EXO, b"a")] * 40 + [(br.MODE_LZSS, b"b")] * 22 + [(br.MODE_RAW, b"c")] * 2
        self.assertEqual(br.compression_label(blocks), "EXOMIZER 40  LZSS 22  RAW 2")

    def test_zero_blocks_are_not_counted(self):
        blocks = [(br.MODE_ZERO, b"")] * 5 + [(br.MODE_RAW, b"x")]
        self.assertEqual(br.compression_label(blocks), "RAW 1")

    def test_empty_song_reads_none(self):
        self.assertEqual(br.compression_label([]), "NONE")
        self.assertEqual(br.compression_label([(br.MODE_ZERO, b"")]), "NONE")

    def test_omits_modes_that_are_absent(self):
        blocks = [(br.MODE_LZSS, b"x")] * 3
        self.assertEqual(br.compression_label(blocks), "LZSS 3")

    def test_display_codec_uses_dominant_compressed_mode(self):
        self.assertEqual(
            br.display_codec([(br.MODE_LZSS, b"x")] * 3 + [(br.MODE_EXO, b"y")]),
            br.MODE_LZSS,
        )
        self.assertEqual(br.display_codec([(br.MODE_RAW, b"x")]), br.MODE_ZERO)


class LabelOffset(unittest.TestCase):
    def test_label_follows_block_table(self):
        self.assertEqual(br.REC_LABEL_OFFSET, br.REC_TABLE_OFFSET + 4 * br.APU_BLOCKS)
        self.assertEqual(br.REC_LABEL_OFFSET, 300)

    def test_label_fits_inside_record(self):
        self.assertLessEqual(br.REC_LABEL_OFFSET + br.REC_LABEL_LEN, br.REC_SIZE)


class RamOffset(unittest.TestCase):
    def test_ram_text_follows_label(self):
        self.assertEqual(br.REC_RAM_OFFSET, br.REC_LABEL_OFFSET + br.REC_LABEL_LEN)
        self.assertEqual(br.REC_RAM_OFFSET, 0x14C)

    def test_ram_text_fits_inside_record(self):
        self.assertLessEqual(br.REC_RAM_OFFSET + br.REC_RAM_LEN, br.REC_SIZE)


if __name__ == "__main__":
    unittest.main()
