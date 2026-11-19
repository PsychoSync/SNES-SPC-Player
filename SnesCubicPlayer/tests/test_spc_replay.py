import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import spc700_asm as asm  # noqa: E402
import spc_replay as rp  # noqa: E402


class AssemblerTest(unittest.TestCase):
    def test_immediate_and_direct_page_forms(self):
        code, _ = asm.assemble("mov a,#$12\nmov $E0,#1\nmov $E4,a\nmov a,$E2", 0x0200)
        self.assertEqual(code, bytes([0xE8, 0x12, 0x8F, 0x01, 0xE0, 0xC4, 0xE4, 0xE4, 0xE2]))

    def test_branch_offset_is_relative_to_the_next_instruction(self):
        code, _ = asm.assemble("loop:\nnop\nbne loop", 0x0200)
        self.assertEqual(code, bytes([0x00, 0xD0, 0xFD]))

    def test_instruction_sizes_match_encoded_register_and_indirect_forms(self):
        code, _ = asm.assemble("mov a,x\nmov a,[$E2]+y\ncmp a,$E5", 0x0200)
        self.assertEqual(code, bytes([0x7D, 0xF7, 0xE2, 0x64, 0xE5]))

    def test_rejects_bad_operands_ranges_and_duplicate_labels(self):
        for source in ("mov a,#$100", "mov a,$10000", "mov a,a", "bad-op"):
            with self.subTest(source=source), self.assertRaises(ValueError):
                asm.assemble(source, 0x0200)
        with self.assertRaisesRegex(ValueError, "duplicate label"):
            asm.assemble("again:\nnop\nagain:\nnop", 0x0200)

    def test_forward_label_addressing_converges_on_absolute_instruction_size(self):
        source = "mov a,target\n" + "nop\n" * 255 + "target:\nnop"
        code, labels = asm.assemble(source, 0x0100)
        self.assertEqual(labels["target"], 0x0202)
        self.assertEqual(code[:3], bytes([0xE5, 0x02, 0x02]))


class ReplayLogTest(unittest.TestCase):
    def test_owned_runtime_recognition_requires_full_code_and_terminated_valid_log(self):
        ram = bytearray(65536)
        regs = bytes([0, 2, 0, 0, 0, 0, 0xEF])
        code = rp.player_code(0x1000, 0x200)
        ram[0x200:0x200 + len(code)] = code
        ram[0x1000:0x1006] = bytes([0x0C, 0x70, 5, rp.END, 0, 0])
        self.assertTrue(rp.identify_player(bytes(ram), regs))
        ram[0x1000] = 0x81
        self.assertFalse(rp.identify_player(bytes(ram), regs))
        ram[0x1000] = 0x0C
        ram[0x1003:0x1006] = bytes(3)
        self.assertFalse(rp.identify_player(bytes(ram), regs))
        ram[0x1003:0x1006] = bytes([rp.END, 0, 0])
        ram[0x200 + len(code) - 1] ^= 1
        self.assertFalse(rp.identify_player(bytes(ram), regs))
        self.assertFalse(rp.identify_player(bytes(65536), bytes(7)))

    def test_end_marker_and_writes_in_order(self):
        log = rp.encode_log([(1024 * 3, 0x4C, 0x01), (1024 * 3, 0x05, 0x7F)])
        self.assertEqual(log[-3:], bytes([rp.END, 0, 0]))
        self.assertEqual(log[3:6], bytes([0x4C, 0x01, 0]))

    def test_gap_longer_than_a_wait_is_filled_with_no_op_entries(self):
        log = rp.encode_log([(0, 0x00, 0x01), (1024 * 600, 0x01, 0x02)])
        entries = [log[i:i + 3] for i in range(0, len(log), 3)]
        waits = [e[2] for e in entries if e[0] == rp.NOP]
        self.assertTrue(all(w <= rp.MAX_WAIT for w in waits))
        self.assertIn(bytes([0x01, 0x02]), [e[:2] for e in entries])

    def test_lossless_capture_encoding_round_trips_absolute_clocks_and_ram(self):
        events = [(7, "dsp", 0x4C, 1), (7, "dsp", 0x05, 0x7F),
                  (90000, "ram-diff", 0x1234, 0xA5)]
        encoded = rp.encode_lossless_events(events)
        self.assertEqual(rp.decode_lossless_events(encoded), events)
        stats = rp.lossless_compression_stats(events)
        self.assertEqual(stats["event_count"], len(events))
        self.assertLess(stats["encoded_bytes"], stats["raw_fixed_records_bytes"])
        self.assertFalse(rp.encode_log([(1000, 0x4C, 1)]) == encoded)

    def test_static_sample_assessment_rejects_observed_sample_memory_change(self):
        spc = bytearray(0x10200)
        spc[0x10100 + 0x5D] = 0x20
        spc[0x100 + 0x2000:0x100 + 0x2004] = bytes([0x00, 0x30, 0, 0])
        spc[0x100 + 0x3000] = 1
        spc[0x10100 + 4] = 0
        assessment = rp.assess_static_samples(
            bytes(spc), [], [(123, "ram-diff", 0x3000, 2)])
        self.assertEqual(assessment.status, "unsupported")
        self.assertIn("BRR sample byte", assessment.reasons[0])

    def test_static_assessment_checks_separate_loop_and_wrapped_directory(self):
        spc = bytearray(0x10200)
        spc[0x10100 + 0x5D] = 0xFF
        for voice in range(8):
            spc[0x10100 + voice * 16 + 4] = 0x40
        spc[0x100:0x104] = bytes.fromhex("00 30 00 31")
        spc[0x100 + 0x3000] = 3
        spc[0x100 + 0x3100] = 1
        assessment = rp.assess_static_samples(
            bytes(spc), [], [(123, "ram-write", 0x3105, 0xA5)])
        self.assertEqual(assessment.status, "unsupported")
        self.assertTrue(any("BRR sample byte $3105" in reason for reason in assessment.reasons))
        self.assertIn((0, 4), assessment.directory_ranges)

    def test_bounded_duration_cannot_truncate_a_later_event_and_fit_is_required(self):
        with self.assertRaisesRegex(ValueError, "precedes"):
            rp.encode_log([(4096, 0x4C, 1)], duration_clocks=1024)
        spc = bytearray(0x10200)
        spc[0x10100 + 0x5D] = 0x20
        spc[0x100 + 0x2000:0x100 + 0x2004] = bytes([0x00, 0x30, 0, 0])
        spc[0x100 + 0x3000] = 1
        spc[0x10100 + 4] = 0
        self.assertIsNone(rp.find_safe_region(bytes(spc), [], 0x10000))

    def test_exact_loop_detection_uses_full_state_values(self):
        self.assertEqual(rp.exact_loop_period([b"state-a", b"state-b", b"state-a"]), (0, 2))
        self.assertIsNone(rp.exact_loop_period([b"state-a", b"state-b"]))


if __name__ == "__main__":
    unittest.main()
