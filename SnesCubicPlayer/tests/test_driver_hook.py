import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import spc700  # noqa: E402
import spc_hook as hook  # noqa: E402

POLL = 0x0B96
POLL_SIG = bytes([0xF8, 0xF4, 0xD0, 0x03, 0x6F])     # MOV X,$F4; BNE +3; RET
REGS = bytes([0x00, 0x04, 0, 0, 0, 0, 0xEF])         # PCl PCh A X Y PSW SP: PC $0400, SP $EF


def chrono_like_driver() -> bytearray:
    """A driver whose main loop CALLs the idle poll at POLL, and whose command path returns."""
    ram = bytearray(0x10000)
    ram[0x0400:0x0403] = bytes([0x3F, POLL & 0xFF, POLL >> 8])     # CALL poll
    ram[0x0403:0x0405] = bytes([0x2F, 0xFB])                       # BRA back to the CALL
    ram[POLL:POLL + len(POLL_SIG)] = POLL_SIG
    ram[POLL + 7] = 0x6F                                           # command path: RET
    return ram


class VerifiedTable(unittest.TestCase):
    def test_a_read_in_the_verified_table_is_hooked_with_a_jump_into_a_zero_run(self):
        ram = chrono_like_driver()
        table = {hook.site_key(ram, POLL): {}}
        with mock.patch.object(hook, "verified_sites", return_value=table):
            self.assertEqual(hook.install_driver_hook(ram, None, REGS), hook.HOOK_FULL)
        self.assertEqual(ram[POLL], 0x5F)
        entry = ram[POLL + 1] | ram[POLL + 2] << 8
        self.assertFalse(0x0400 <= entry <= POLL + 7, hex(entry))

    def test_a_read_that_is_not_in_the_table_is_left_alone(self):
        ram = chrono_like_driver()
        before = bytes(ram)
        with mock.patch.object(hook, "verified_sites", return_value={}):
            self.assertEqual(hook.install_driver_hook(ram, None, REGS), hook.HOOK_NONE)
        self.assertEqual(bytes(ram), before)

    def test_nothing_is_installed_without_the_saved_pc(self):
        ram = chrono_like_driver()
        table = {hook.site_key(ram, POLL): {}}
        with mock.patch.object(hook, "verified_sites", return_value=table):
            self.assertEqual(hook.install_driver_hook(ram), hook.HOOK_NONE)

    def test_the_key_depends_on_the_code_around_the_read(self):
        ram = chrono_like_driver()
        key = hook.site_key(ram, POLL)
        ram[POLL + 9] ^= 0xFF
        self.assertNotEqual(hook.site_key(ram, POLL), key)


class GenericSite(unittest.TestCase):
    def read_driver(self) -> bytearray:
        """MOV A,$F4 at $0400, BNE +3 to a return at $0407, RET after the branch."""
        ram = bytearray(0x10000)
        ram[0x0400:0x0405] = bytes([0xE4, 0xF4, 0xD0, 0x03, 0x6F])
        ram[0x0407] = 0x6F
        return ram

    def test_a_requested_site_is_hooked(self):
        ram = self.read_driver()
        self.assertEqual(hook.install_driver_hook(ram, None, REGS, site=0x0400), hook.HOOK_FULL)
        self.assertEqual(ram[0x0400], 0x5F)

    def test_unrequested_reads_are_not_hooked(self):
        ram = self.read_driver()
        with mock.patch.object(hook, "verified_sites", return_value={}):
            self.assertEqual(hook.install_driver_hook(ram, None, REGS), hook.HOOK_NONE)

    def test_the_branch_after_the_read_is_relocated_with_a_skip(self):
        ram = self.read_driver()
        hook.install_driver_hook(ram, None, REGS, site=0x0400)
        self.assertGreaterEqual(ram.find(bytes([0xD0, 0x03, 0x5F])), 0x0405)


class SplitPlacement(unittest.TestCase):
    """The trampoline may be split across free runs that are each too small for it."""

    def units(self) -> list:
        ram = bytearray(0x10000)
        ram[0x0400:0x0404] = bytes([0xE4, 0xF4, 0xD0, 0x03])     # MOV A,$F4; BNE +3
        return hook._trampoline(ram, [(0x0400, 2), (0x0402, 2)])

    def test_a_large_enough_run_holds_the_whole_trampoline(self):
        placed, entry = hook._place(self.units(), [(0x2000, 400)])
        self.assertEqual(len(placed), 1)
        self.assertEqual(placed[0][0], 0x2000)
        self.assertTrue(0x2000 <= entry < 0x2000 + len(placed[0][1]))

    def test_small_runs_are_joined_with_a_jump_to_the_next_piece(self):
        placed, entry = hook._place(self.units(), [(0x2000, 60), (0x3000, 60), (0x4000, 60)])
        self.assertGreater(len(placed), 1)
        for (addr, data), (next_addr, _) in zip(placed, placed[1:]):
            self.assertLessEqual(len(data), 60)
            self.assertEqual(data[-3:], bytes([hook.JMP, next_addr & 0xFF, next_addr >> 8]))
        self.assertTrue(any(addr <= entry < addr + len(data) for addr, data in placed))

    def test_placement_fails_when_no_run_can_hold_a_piece(self):
        self.assertIsNone(hook._place(self.units(), [(0x2000, 4)]))


class Walk(unittest.TestCase):
    def test_calls_and_branches_are_followed(self):
        walk = spc700.Walk(chrono_like_driver(), [0x0400])
        self.assertIn(POLL, walk.starts)
        self.assertIn(POLL + 7, walk.starts)

    def test_return_addresses_come_from_calls(self):
        stack_ram = bytearray(0x10000)
        stack_ram[0x0400:0x0403] = bytes([0x3F, 0x00, 0x05])        # CALL $0500 from $0400
        stack_ram[0x01EE:0x01F0] = bytes([0x03, 0x04])              # return to $0403
        stack_ram[0x01F0:0x01F2] = bytes([0x20, 0x02])              # no CALL before $0220
        self.assertEqual(spc700.return_addresses(stack_ram, 0xED), [0x0403])


if __name__ == "__main__":
    unittest.main()
