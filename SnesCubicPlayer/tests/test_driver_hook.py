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


class InstructionBoundaries(unittest.TestCase):
    def test_adc_address_modes_preserve_the_following_call_boundary(self):
        ram = bytearray(65536)
        ram[0x400:0x408] = bytes.fromhex("98 88 14 99 3f 00 05 6f")
        ram[0x500] = 0x6f
        walk = spc700.Walk(ram, [0x400])
        self.assertEqual(walk.starts, {0x400: 3, 0x403: 1, 0x404: 3, 0x407: 1, 0x500: 1})
        self.assertIn(0x500, walk.targets)


class HookInstall(unittest.TestCase):
    """install_driver_hook: a hot read is hooked only when the DSP stream is unchanged."""

    FREE = bytes(range(1, 256))                                    # untouched and non-zero at $2000

    def read_driver(self) -> bytearray:
        """MOV A,$F4 at $0400, BNE +3 to a return at $0407, RET after the branch."""
        ram = bytearray(0x10000)
        ram[0x0400:0x0405] = bytes([0xE4, 0xF4, 0xD0, 0x03, 0x6F])
        ram[0x0407] = 0x6F
        ram[0x2000:0x2000 + len(self.FREE)] = self.FREE
        return ram

    def install(self, ram, same_stream: bool, accepted: bool = True) -> int:
        """Installs with the accurate transparency check passing (same_stream) or failing. The read is
        in the accepted table when accepted is True."""
        table = {hook.site_key(ram, 0x0400): {}} if accepted else {}
        with mock.patch.object(hook.spc_accurate, "transparent", return_value=same_stream), \
                mock.patch.object(hook, "verified_sites", return_value=table):
            return hook.install_driver_hook(ram, None, REGS, probe=self.probe())

    def test_a_read_that_is_not_in_the_accepted_table_is_left_alone(self):
        ram = self.read_driver()
        before = bytes(ram)
        self.assertEqual(self.install(ram, same_stream=True, accepted=False), hook.HOOK_NONE)
        self.assertEqual(bytes(ram), before)

    def probe(self) -> dict:
        return {"halted": 0, "port_sites": [[0x0400, 1000]], "targets": [], "dsp_hash": 5,
                "free": [[0x2000, len(self.FREE)]]}

    def test_a_hot_read_is_hooked_into_untouched_nonzero_ram(self):
        ram = self.read_driver()
        self.assertEqual(self.install(ram, same_stream=True), hook.HOOK_FULL)
        self.assertEqual(ram[0x0400], 0x5F)
        entry = ram[0x0401] | ram[0x0402] << 8
        self.assertTrue(0x2000 <= entry < 0x2000 + len(self.FREE), hex(entry))

    def test_a_hook_that_changes_the_dsp_stream_is_not_kept(self):
        ram = self.read_driver()
        before = bytes(ram)
        self.assertEqual(self.install(ram, same_stream=False), hook.HOOK_NONE)
        self.assertEqual(bytes(ram), before)

    def test_the_hooked_copy_is_checked_against_the_unhooked_copy(self):
        ram = self.read_driver()
        table = {hook.site_key(ram, 0x0400): {}}
        with mock.patch.object(hook.spc_accurate, "transparent", return_value=True) as check, \
                mock.patch.object(hook, "verified_sites", return_value=table):
            hook.install_driver_hook(ram, None, REGS, probe=self.probe())
        plain, hooked = check.call_args.args
        self.assertNotEqual(plain, hooked)

    def test_the_branch_after_the_read_is_relocated_with_a_skip(self):
        ram = self.read_driver()
        self.assertEqual(self.install(ram, same_stream=True), hook.HOOK_FULL)
        self.assertGreaterEqual(ram.find(bytes([0xD0, 0x03, 0x5F])), 0x2000)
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

    @mock.patch.object(hook.spc_accurate, "ipl_rom", return_value=bytes.fromhex("2f fe") + bytes(62))
    def test_ipl_handoff_mutes_the_dsp_even_with_page_one_selected(self, _ipl):
        accurate = hook.spc_accurate
        for fast_idle in (False, True):
            for psw in (0, 0x20):
                with self.subTest(fast_idle=fast_idle, psw=psw):
                    ram = chrono_like_driver()
                    labels = {}
                    pieces, _ = hook._place(hook._trampoline(
                        ram, [(POLL, 2), (POLL + 2, 2)], fast_idle=fast_idle),
                        [(0x2000, 400)], addresses=labels)
                    for address, data in pieces:
                        ram[address:address + len(data)] = data
                    pc = labels["service"]
                    regs = bytes((pc & 255, pc >> 8, 0, 0, 0, psw, 0xEF))
                    dsp = bytearray(128)
                    dsp[0x0C] = dsp[0x1C] = dsp[0x2C] = dsp[0x3C] = 0x7F
                    with accurate.Emulator(accurate.file_from_parts(ram, dsp, regs)) as emu:
                        emu.write_port(0, hook.HOOK_MAGIC)
                        emu.frame(1024)
                        state = emu.state()
                        self.assertEqual(state[0x1016C] & 0x60, 0x60)
                        self.assertEqual(state[0x2A] & 0x20, 0)
                        self.assertEqual(int.from_bytes(state[0x25:0x27], "little"), 0xFFC0)

    def test_fast_idle_preserves_registers_flags_and_still_services_commands(self):
        ram = bytearray(65536)
        program = bytes.fromhex(
            "e8 55 cd aa 8d 77 80 c5 00 30 7d c5 01 30 dd c5 02 30 "
            "0d ae c5 03 30 5f 00 04")
        ram[0x400:0x400 + len(program)] = program
        accurate = hook.spc_accurate
        for runs in ([(0x2000, 400)], [(0x2000 + i * 0x100, 64) for i in range(5)]):
            with self.subTest(runs=runs):
                trial = bytearray(ram)
                pieces, entry = hook._place(
                    hook._trampoline(ram, [(0x407, 3)], fast_idle=True), runs)
                for addr, data in pieces:
                    trial[addr:addr + len(data)] = data
                trial[0x407:0x40A] = bytes([0x5F, entry & 255, entry >> 8])
                with mock.patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                        accurate.Emulator(accurate.file_from_parts(trial, bytes(128), REGS)) as emu:
                    for idle in (0, 0x40, 0x80):
                        emu.write_port(3, idle)
                        emu.frame()
                        self.assertEqual(emu.state()[0x3100:0x3104],
                                         bytes.fromhex("55 aa 77 01"))
                    for port, value in ((1, 0x0C), (2, 0x44), (3, 0xC1)):
                        emu.write_port(port, value)
                    emu.frame(1024)
                    self.assertEqual(emu.read_port(3), 0xC1)
                    self.assertEqual(emu.read_port(1), 0x44)
                    emu.write_port(3, 0)
                    emu.frame()
                    self.assertEqual(emu.state()[0x3100:0x3104], bytes.fromhex("55 aa 77 01"))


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
