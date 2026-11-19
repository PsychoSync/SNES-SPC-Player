"""Original synthetic scanner examples; optional user-owned SPC fixtures stay read-only."""

import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_families as families  # noqa: E402


def put(ram, offset, hex_bytes):
    data = bytes.fromhex(hex_bytes)
    ram[offset:offset + len(data)] = data


def akao(variant="ff6"):
    ram = bytearray(0x10000)
    put(ram, 0x600, "CD 0E 9E F8 A2 F6 00 30")
    put(ram, 0x700, "A8 C4 1C FD F6 01 20 2D F6 00 20 2D DD 5C FD F6 00 21 F0 0A")
    put(ram, 0x800, "E5 00 24 C4 00 E5 01 24 C4 01 E8 24 8D 24 9A 00 DA 00")
    # Upstream operand-count specification, not extracted song or game program bytes.
    counts = (
        [1, 2, 1, 2, 2, 3, 0, 3, 0, 2, 0, 1, 0, 0, 0]
        + [0, 0, 0, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 0]
        + [1, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 1]
        + [2, 1, 2, 1, 3, 2, 2, 2, 0, 0, 0, 2, 0, 0, 0]
    )
    if variant in ("ct", "fm"):
        counts[53:] = [1, 3, 0, 0, 1, 0, 0]
    ram[0x2100:0x213C] = bytes(counts)
    if variant == "ct":
        put(ram, 0x2000 + 53 * 2, "00 09")
        put(ram, 0x900, "28 0F C4 7B 6F")
    return ram


def early_akao(variant="ff4"):
    ram = bytearray(0x10000)
    put(ram, 0x700, "A8 D2 1C FD F6 01 20 2D F6 00 20 2D DD 5C FD F6 00 21 F0 0A")
    if variant == "ff4":
        put(ram, 0x600, "CD 0F 8D 00 9E F8 27 F6 00 30")
        put(ram, 0x800, "8D 01 CB 8D CD 00 F5 00 24 D4 02 F5 01 24 D4 03 F0 0A DB 48")
        counts = (
            [3, 3, 1, 2, 3, 3, 3, 3, 1, 1, 1, 1, 1, 1, 1]
            + [0] * 17 + [3, 3, 2, 3] + [0] * 10
        )
    else:
        put(ram, 0x600, "8D 00 CD 0F 9E F8 06 F6 00 30")
        put(ram, 0x800, "E5 00 24 C4 00 E5 01 24 C4 01 E8 24 8D 24 9A 00 DA 00")
        counts = (
            [1, 2, 1, 2, 2, 3, 0, 3, 0, 2, 0, 1]
            + [0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1, 1]
            + [1, 1, 1, 1, 1, 0, 1, 0, 0, 1, 2, 1]
            + [2, 2, 1, 3, 2, 2, 0, 1, 0, 0]
        )
    ram[0x2100:0x212E] = bytes(counts)
    return ram


def nintendo():
    ram = bytearray(0x10000)
    put(ram, 0x500, "8D 00 F7 40 3A 40 2D F7 40 3A 40 FD AE")
    put(ram, 0x600, "F5 01 30 FD F5 00 30 DA 40")
    put(ram, 0x700, "1C FD F6 01 20 2D F6 00 20 2D DD 5C FD F6 00 21")
    put(ram, 0x800, "68 E0 90 05 3F 00 07 2F 00")
    return ram


def rare(dkc2=False):
    ram = bytearray(0x10000)
    if dkc2:
        put(ram, 0x1000, "E8 01 D4 34 D5 10 01 F7 E5 D4 44 FC F7 E5 D4 54")
        put(ram, 0x1100, "8D 00 F7 00 30 06 4D 1C 5D 1F 00 50")
        put(ram, 0xE5, "00 40")
        put(ram, 0x5000 + 0x0C * 2, "00 17")
    else:
        put(ram, 0x1000, "E8 01 D4 3C D5 10 01 F6 00 40 D4 4C F6 01 40 D4 5C")
        put(ram, 0x1100, "8D 00 F7 01 68 00 30 06 4D 1C 5D 1F 00 50")
    put(ram, 0x1200, "4D F7 01 5D F5 00 60 CE")
    put(ram, 0x1300, "8F 5D F2 8F 32 F3")
    return ram


class DetectorTests(unittest.TestCase):
    def test_ff4_and_sd2_need_their_major_format_and_exact_referenced_table(self):
        for variant, revision in (("ff4", "AKAOSNES_V1_FF4"), ("sd2", "AKAOSNES_V3_SD2")):
            with self.subTest(variant=variant):
                ram = early_akao(variant)
                before = bytes(ram)
                result = families.detect(ram)
                self.assertEqual((result.family, result.revision), ("AkaoSnes", revision))
                self.assertEqual(result.control_capability, "unverified")
                self.assertEqual(ram, before)
                self.assertIn(0x2100, [e.offset for e in result.evidence])
                # An exact table elsewhere must not rescue a mismatched reference.
                ram[0x3100:0x312E] = ram[0x2100:0x212E]
                ram[0x2100] ^= 1
                self.assertNotEqual(families.detect(ram).revision, revision)

    def test_every_early_command_count_is_required_for_minor_identification(self):
        for variant, major in (("ff4", "AKAOSNES_V1"), ("sd2", "AKAOSNES_V3")):
            for index in range(46):
                with self.subTest(variant=variant, index=index):
                    ram = early_akao(variant)
                    ram[0x2100 + index] ^= 1
                    self.assertEqual(families.detect(ram).revision, major)

    def test_early_format_mismatch_duplicate_and_out_of_bounds_fail_closed(self):
        for variant in ("ff4", "sd2"):
            for mutation in ("first", "paired", "lengths", "note", "header", "duplicate"):
                with self.subTest(variant=variant, mutation=mutation):
                    ram = early_akao(variant)
                    if mutation == "first":
                        ram[0x701] = 0xC4
                    elif mutation == "paired":
                        ram[0x705] ^= 1
                    elif mutation == "lengths":
                        put(ram, 0x710, "D3 FF")  # 46 bytes would wrap past $FFFF.
                    elif mutation == "note":
                        put(ram, 0x608, "FF FF")
                    elif mutation == "header":
                        ram[0x80C if variant == "ff4" else 0x806] ^= 1
                    else:
                        ram[0xA00:0xA0A] = ram[0x600:0x60A]
                    self.assertEqual(families.detect(ram).family, "unknown")

    def test_conflicting_akao_note_generations_do_not_use_priority(self):
        ram = early_akao()
        put(ram, 0xA00, "CD 0E 9E F8 A2 F6 00 30")
        self.assertEqual(families.detect(ram).family, "unknown")

    def test_ff6_exact_format_variant_and_read_only_evidence(self):
        ram = akao()
        before = bytes(ram)
        result = families.detect(ram)
        self.assertEqual((result.family, result.revision), ("AkaoSnes", "AKAOSNES_V4_FF6"))
        self.assertEqual(result.control_capability, "unverified")
        self.assertIn(0x2100, [e.offset for e in result.evidence])
        self.assertEqual(ram, before)

    def test_all_operand_counts_are_needed_for_ff6_identification(self):
        for i in range(60):
            with self.subTest(index=i):
                ram = akao()
                ram[0x2100 + i] ^= 0x01
                self.assertNotEqual(families.detect(ram).revision, "AKAOSNES_V4_FF6")

    def test_ct_requires_fm_table_and_referenced_f9_handler(self):
        self.assertEqual(families.detect(akao("ct")).revision, "AKAOSNES_V4_CT")
        ram = akao("fm")
        put(ram, 0x900, "28 0F C4 7B 6F")
        self.assertEqual(families.detect(ram).revision, "AKAOSNES_V4")
        put(ram, 0x2000 + 53 * 2, "FF FF")
        self.assertEqual(families.detect(ram).revision, "AKAOSNES_V4")

    def test_routing_pointers_must_be_consistent_and_bounded(self):
        for offset, value in ((0x705, 2), (0x806, 2)):
            with self.subTest(offset=offset):
                ram = akao()
                ram[offset] = value
                self.assertEqual(families.detect(ram).family, "unknown")
        ram = akao()
        put(ram, 0x710, "FF FF")
        self.assertEqual(families.detect(ram).family, "unknown")

    def test_rs3_dispatch_form_can_identify_ff6_table_without_title(self):
        ram = akao()
        ram[0x700:0x714] = bytes(20)
        put(ram, 0x700, "A8 C4 C4 A6 1C FD F6 01 20 2D F6 00 20 2D EB A6 F6 00 21 D0 01")
        self.assertEqual(families.detect(ram).revision, "AKAOSNES_V4_FF6")

    def test_nintendo_shared_section_pointer_and_linked_dispatch(self):
        self.assertEqual(families.detect(nintendo()).family, "NinSnes")
        for offset in (0x505, 0x608, 0x805):
            with self.subTest(offset=offset):
                ram = nintendo()
                ram[offset] ^= 1
                self.assertEqual(families.detect(ram).family, "unknown")

    def test_nintendo_yoshi_style_initializer(self):
        ram = nintendo()
        ram[0x600:0x609] = bytes(9)
        put(ram, 0x600, "1C 5D F5 01 30 FD D0 03 C4 04 6F F5 00 30 DA 40")
        self.assertEqual(families.detect(ram).revision, "standard-compatible")

    def test_rare_command_slot_variants(self):
        self.assertEqual(families.detect(rare()).revision, "RARESNES_DKC")
        ram = rare(True)
        self.assertEqual(families.detect(ram).revision, "RARESNES_DKC2")
        put(ram, 0x5000 + 0x11 * 2, "00 18")
        self.assertEqual(families.detect(ram).revision, "RARESNES_WNRN")
        put(ram, 0x5000 + 0x0C * 2, "00 00")
        self.assertEqual(families.detect(ram).revision, "RARESNES_KI")

    def test_rare_needs_instrument_evidence_and_consistent_loader(self):
        for offset in (0x100D, 0x1200, 0x1300):
            with self.subTest(offset=offset):
                ram = rare()
                ram[offset] ^= 1
                self.assertEqual(families.detect(ram).family, "unknown")

    def test_isolated_signature_and_duplicate_signature_are_not_enough(self):
        ram = bytearray(0x10000)
        ram[0x600:0x608] = akao()[0x600:0x608]
        self.assertEqual(families.detect(ram).family, "unknown")
        ram = akao()
        ram[0xA00:0xA08] = ram[0x600:0x608]
        self.assertEqual(families.detect(ram).family, "unknown")

    def test_cross_family_ambiguity_is_explicit_unknown(self):
        ram = akao()
        other = rare()
        ram[0x1000:0x1400] = other[0x1000:0x1400]
        result = families.detect(ram)
        self.assertEqual(result.family, "unknown")
        self.assertIn("Ambiguous", result.reason)
        self.assertTrue(result.evidence)

    def test_truncation_wrong_size_and_unrecognized_data(self):
        for ram in (b"", bytes(0xFFFF), bytes(0x10001), bytes(0x10200),
                    bytes(0x10000), bytes([0xFF]) * 0x10000, bytes(range(256)) * 256):
            with self.subTest(length=len(ram)):
                self.assertEqual(families.detect(ram).family, "unknown")
        ram = bytearray(0x10000)
        ram[-7:] = bytes.fromhex("CD 0E 9E F8 A2 F6 00")
        self.assertEqual(families.detect(ram).family, "unknown")


class LocalCorpusTests(unittest.TestCase):
    """Set individual paths; no proprietary fixtures are copied into this repository."""

    def check_fixture(self, env, family, revision=None):
        name = os.environ.get(env)
        if not name:
            self.skipTest(f"{env} not set (optional read-only fixture)")
        data = Path(name).read_bytes()
        self.assertTrue(data.startswith(b"SNES-SPC700 Sound File Data"))
        self.assertGreaterEqual(len(data), 0x10100)
        result = families.detect(data[0x100:0x10100])
        self.assertEqual(result.family, family, result)
        if revision is not None:
            self.assertEqual(result.revision, revision, result)

    def test_real_ff6(self):
        self.check_fixture("SPC_FAMILIES_FF6", "AkaoSnes", "AKAOSNES_V4_FF6")

    def test_real_ct(self):
        self.check_fixture("SPC_FAMILIES_CT", "AkaoSnes", "AKAOSNES_V4_CT")

    def test_real_ff4(self):
        self.check_fixture("SPC_FAMILIES_FF4", "AkaoSnes", "AKAOSNES_V1_FF4")

    def test_real_sd2(self):
        self.check_fixture("SPC_FAMILIES_SD2", "AkaoSnes", "AKAOSNES_V3_SD2")

    def test_real_nintendo(self):
        self.check_fixture("SPC_FAMILIES_NINTENDO", "NinSnes")

    def test_real_rare(self):
        self.check_fixture("SPC_FAMILIES_RARE", "RareSnes")

    def test_existing_source_rom_examples(self):
        name = os.environ.get("SPC_FAMILIES_SOURCE_ROM")
        if not name:
            self.skipTest("SPC_FAMILIES_SOURCE_ROM not set (optional read-only fixture)")
        import rom_unpack

        rom = Path(name).read_bytes()
        # Indices in the existing 135-song source ROM; labels are assertions,
        # never detector inputs. Decode directly in memory without writing SPCs.
        examples = ((20, "AkaoSnes", "AKAOSNES_V4_CT"),
                    (27, "AkaoSnes", "AKAOSNES_V4_FF6"),
                    (63, "AkaoSnes", "AKAOSNES_V3_SD2"),
                    (128, "AkaoSnes", "AKAOSNES_V1_FF4"),
                    (6, "NinSnes", "standard-compatible"),
                    (109, "RareSnes", "RARESNES_DKC2"))
        self.assertEqual(rom_unpack.song_count(rom), 135)
        for index, family, revision in examples:
            with self.subTest(index=index):
                start = rom_unpack.REC_BASE + index * rom_unpack.REC_SIZE
                rec = rom[start:start + rom_unpack.REC_SIZE]
                result = families.detect(rom_unpack.decode_song(rom, rec)[:0x10000])
                self.assertEqual((result.family, result.revision), (family, revision), result)


if __name__ == "__main__":
    unittest.main()
