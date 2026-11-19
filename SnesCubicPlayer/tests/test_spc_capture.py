import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import spc_accurate as accurate  # noqa: E402
import spc_replay as replay  # noqa: E402


def _fixture() -> bytes:
    ram = bytearray(0x10000)
    # Repeatedly write DSP MVOLL, then update ordinary RAM, so both capture paths are exercised.
    ram[0x0200:0x020D] = bytes.fromhex("e8 0c c4 f2 e8 40 c4 f3 e8 01 c5 00 20")
    ram[0x020D:0x020F] = bytes.fromhex("2f f1")
    return accurate.file_from_parts(ram, bytes(128), bytes([0x00, 0x02, 0, 0, 0, 0, 0xEF]))


def _player(writes, *, duration_clocks=None) -> bytes:
    origin, log_addr = 0x0200, 0x1000
    code = replay.player_code(log_addr, origin)
    log = replay.encode_log(writes, duration_clocks=duration_clocks)
    ram = bytearray(0x10000)
    ram[origin:origin + len(code)] = code
    ram[log_addr:log_addr + len(log)] = log
    ram[0x300:0x304] = bytes.fromhex("00 07 00 07")
    ram[0x700:0x709] = bytes([3] + [0x11] * 8)
    dsp = bytearray(128)
    dsp[0x5D], dsp[0x6C] = 3, 0x20
    dsp[0x0C], dsp[0x1C] = 0x60, 0x50
    return accurate.file_from_parts(
        ram, dsp, bytes([origin & 0xFF, origin >> 8, 0, 0, 0, 0, 0xEF]))


def _exchange(emu, first: int, second: int, command: int) -> tuple[int, int]:
    emu.write_port(0, 0)
    emu.write_port(1, first)
    emu.write_port(2, second)
    emu.write_port(3, command)
    for _ in range(10):
        emu.frame(1024)
        if emu.read_port(3) == command:
            result = emu.read_port(1), emu.read_port(2)
            emu.write_port(3, 0)
            emu.frame(1024)
            return result
    raise AssertionError(f"exchange {command:02x} timed out")


class NativeCaptureTest(unittest.TestCase):
    def test_execution_trace_attributes_fast_and_slow_io_to_the_observed_caller(self):
        ram = bytearray(65536)
        ram[0x200:0x205] = bytes.fromhex("3f 20 02 2f fb")
        program = bytes.fromhex(
            "e4 fd e5 fe 00 e4 f4 e5 f5 00 8f 55 f6 e8 66 c4 f7 "
            "c5 f4 00 e8 0c c4 f2 e8 40 c4 f3 e4 f3 6f")
        ram[0x220:0x220 + len(program)] = program
        image = accurate.file_from_parts(ram, bytes(128), bytes([0, 2, 0, 0, 0, 0, 0xEF]))
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                accurate.Emulator(image) as emu:
            emu.write_port(0, 0x44)
            emu.write_port(1, 0x45)
            emu.trace_start()
            emu.frame(4096)
            emu.trace_stop()
            trace = emu.trace()
        self.assertEqual(trace["dropped"], 0)
        sites = trace["sites"]
        accesses = {(kind, pc, address): (caller, entry, values)
                    for kind, pc, address, caller, entry, *_counts, values in sites}
        self.assertEqual(accesses[(0, 0x23A, 0x0C)], (0x200, 0x220, [0x40]))
        self.assertEqual(accesses[(1, 0x23C, 0x0C)], (0x200, 0x220, [0x40]))
        for pc, addr in ((0x220, 0xFD), (0x222, 0xFE), (0x225, 0xF4), (0x227, 0xF5)):
            self.assertIn((2, pc, addr), accesses)
        for pc, addr in ((0x22A, 0xF6), (0x22F, 0xF7), (0x231, 0xF4)):
            self.assertIn((3, pc, addr), accesses)
        self.assertIn((5, 0x200, 0x220), accesses)
        self.assertIn((6, 0x23E, 0x203), accesses)
        executions = {pc: count for pc, count, *_ in trace["execution"]}
        for kind, pc, _address, _caller, _entry, hits, *_ in sites:
            if kind in (0, 1, 2, 3):
                self.assertEqual(hits, executions[pc])

    def test_execution_trace_distinguishes_ignored_high_dsp_writes(self):
        ram = bytearray(65536)
        code = bytes.fromhex("8f 8c f2 8f 40 f3 e4 f3 2f fe")
        ram[0x200:0x200 + len(code)] = code
        image = accurate.file_from_parts(ram, bytes(128), bytes([0, 2, 0, 0, 0, 0, 0xEF]))
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                accurate.Emulator(image) as emu:
            emu.trace_start()
            emu.frame(1024)
            sites = emu.trace()["sites"]
        self.assertIn((7, 0x203, 0x8C), {tuple(row[:3]) for row in sites})
        self.assertIn((1, 0x206, 0x0C), {tuple(row[:3]) for row in sites})
        self.assertFalse(any(row[0] == 0 for row in sites))

    def test_execution_trace_is_bounded_per_instance_and_does_not_change_pcm_or_state(self):
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                accurate.Emulator(_fixture()) as a, accurate.Emulator(_fixture()) as b:
            a.trace_start(1)
            for _ in range(3):
                self.assertEqual(a.frame_audio(), b.frame_audio())
            self.assertEqual(a.exact_state(), b.exact_state())
            self.assertGreater(a.trace()["dropped"], 0)
            self.assertEqual(b.trace()["execution"], [])
            a.trace_start()
            a.frame()
            self.assertEqual(a.trace()["dropped"], 0)
            self.assertTrue(a.trace()["execution"])

    def test_cpu_ram_capture_detects_transient_sample_writes_and_all_core_paths(self):
        ram = bytearray(0x10000)
        program = bytes.fromhex(
            "e8 55 c5 00 30 e8 01 c5 00 30 "
            "8f 66 40 e8 77 c4 41 cd 01 d5 ff 30 2d 3f 30 02 "
            "e8 80 c4 f1 e8 99 c5 c0 ff 2f fe")
        ram[0x200:0x200 + len(program)] = program
        ram[0x230] = 0x6F
        ram[0x2000:0x2004] = bytes.fromhex("00 30 00 30")
        ram[0x3000] = 1
        dsp = bytearray(128)
        dsp[0x5D] = 0x20
        spc = accurate.file_from_parts(ram, dsp, bytes([0, 2, 0, 0, 0, 0, 0xEF]))
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as emu:
                emu.log_start()
                emu.frame(1024)
                events = emu.log_events()
                self.assertEqual(emu.log_dropped, 0)
                self.assertEqual(emu.state()[0x100 + 0x3000], 1)
                writes = [(clock, addr, value) for clock, kind, addr, value in events
                          if kind == "ram-write"]
                restored = [(clock, value) for clock, addr, value in writes if addr == 0x3000]
                self.assertEqual([value for _, value in restored], [0x55, 1])
                self.assertLess(restored[0][0], restored[1][0])
                self.assertNotIn(0x3000, [address for _, kind, address, _ in events
                                          if kind == "ram-diff"])
                self.assertTrue({(0x40, 0x66), (0x41, 0x77), (0x3100, 0x77),
                                 (0x1EF, 0x77), (0xFFC0, 0x99)} <=
                                {(address, value) for _, address, value in writes})
                self.assertTrue(any(address == 0x1EE for _, address, _ in writes))
                self.assertTrue(any(address == 0x1ED for _, address, _ in writes))
                self.assertFalse(any(0xF0 <= address <= 0xFF for _, address, _ in writes))
                assessment = replay.assess_static_samples(spc, [], events)
                self.assertEqual(assessment.status, "unsupported")
                self.assertTrue(any("ram-write" in reason and "$3000" in reason
                                    for reason in assessment.reasons))

    def test_stack_wrap_and_call_writes_are_captured_once(self):
        ram = bytearray(0x10000)
        ram[0x200:0x208] = bytes.fromhex("e8 77 2d 3f 10 02 2f fe")
        ram[0x210] = 0x6F
        spc = accurate.file_from_parts(ram, bytes(128), bytes([0, 2, 0, 0, 0, 0, 0]))
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as emu:
                emu.log_start()
                emu.frame(1024)
                writes = [(address, value) for _, kind, address, value in emu.log_events()
                          if kind == "ram-write"]
                self.assertEqual(writes, [(0x100, 0x77), (0x1FF, 0x02), (0x1FE, 0x06)])

    def test_capture_overflow_is_per_emulator_and_detectable(self):
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(_fixture()) as a, accurate.Emulator(_fixture()) as b:
                a.log_start(2)
                b.log_start(10000)
                a.frame()
                b.frame()
                self.assertGreater(a.log_dropped, 0)
                self.assertEqual(b.log_dropped, 0)

    def test_logs_are_owned_by_each_emulator_and_clocks_are_absolute(self):
        spc = _fixture()
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as a, accurate.Emulator(spc) as b:
                a.log_start(10000)
                for _ in range(4):
                    a.frame()
                    b.frame()
                a.log_stop()
                writes = a.log_dsp()
                self.assertTrue(writes)
                self.assertTrue(all(writes[i][0] <= writes[i + 1][0]
                                    for i in range(len(writes) - 1)))
                self.assertGreater(max(clock for clock, _, _ in writes),
                                   accurate.CLOCKS_PER_FRAME)
                self.assertEqual(b.log_dsp(), [])

    def test_exact_state_matches_identical_instances_and_ram_diff_is_labeled(self):
        spc = _fixture()
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as a, accurate.Emulator(spc) as b:
                a.log_start(10000)
                for _ in range(2):
                    a.frame()
                    b.frame()
                events = a.log_events()
                self.assertEqual(a.exact_state(), b.exact_state())
                ram_events = [event for event in events if event[1] == "ram-diff"]
                self.assertTrue(ram_events)
                self.assertTrue(all(event[0] % accurate.CLOCKS_PER_FRAME == 0
                                    for event in ram_events))
                self.assertEqual(a.log_dropped, 0)

    def test_idle_player_services_volume_dsp_exchange(self):
        spc = _player([], duration_clocks=0)
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as emu:
                for _ in range(3):
                    emu.frame()
                self.assertEqual(_exchange(emu, 0x0C, 0x44, 0xC1), (0x44, 0))
                self.assertEqual(emu.state()[0x10100 + 0x0C], 0x44)
                emu.log_start()
                left, right = _exchange(emu, 0x8C, 0x9C, 0xC2)
                pitch, env = _exchange(emu, 0x82, 0x88, 0xC3)
                emu.log_stop()
                self.assertEqual((left, right, pitch, env), (0x44, 0, 0, 0))
                self.assertEqual(emu.log_dsp(), [])

    def test_active_exchange_reads_envx_pitch_and_volume_without_read_writes(self):
        initial = [(0, reg, value) for reg, value in (
            (0x02, 0x34), (0x03, 0x12), (0x04, 0), (0x05, 0), (0x07, 0x7F),
            (0x5C, 0), (0x4C, 1))]
        spc = _player(initial, duration_clocks=500 * 1024)
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as emu:
                for _ in range(4):
                    emu.frame()
                emu.log_start()
                env, pitch_high = _exchange(emu, 0x88, 0x83, 0xC1)
                pitch_low, volume = _exchange(emu, 0x82, 0x8C, 0xC2)
                emu.log_stop()
                self.assertGreater(env, 0)
                self.assertEqual((pitch_low, pitch_high, volume), (0x34, 0x12, 0x60))
                self.assertEqual(emu.log_dsp(), [])

    def test_external_volume_override_survives_later_replay_writes(self):
        spc = _player([(0, 0x0C, 0x70), (0, 0x1C, 0x50),
                       (80 * 1024, 0x0C, 0x65), (80 * 1024, 0x1C, 0x55)],
                      duration_clocks=200 * 1024)
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(spc) as emu:
                for _ in range(2):
                    emu.frame()
                self.assertEqual(_exchange(emu, 0x0C, 0x24, 0xC1)[0], 0x24)
                for _ in range(5):
                    emu.frame()
                left, right = _exchange(emu, 0x8C, 0x9C, 0xC2)
                self.assertEqual((left, right), (0x24, 0x55))

    def test_commands_run_inside_long_zero_wait_batch(self):
        writes = [(0, 0x02, i & 0xFF) for i in range(400)]
        spc = _player(writes, duration_clocks=100 * 1024)
        rom = bytearray(64)
        rom[:10] = bytes.fromhex("e8 aa c4 f4 e8 bb c4 f5 2f fe")
        with patch.object(accurate, "ipl_rom", return_value=bytes(rom)):
            with accurate.Emulator(spc) as emu:
                emu.frame(2048)
                pointer_before = int.from_bytes(emu.state()[0x1E2:0x1E4], "little")
                self.assertLess(pointer_before, 0x1000 + len(writes) * 3)
                result = _exchange(emu, 0x82, 0x83, 0xC1)
                pointer_after = int.from_bytes(emu.state()[0x1E2:0x1E4], "little")
                self.assertLess(pointer_after, 0x1000 + len(writes) * 3)
                self.assertEqual(result[1], 0)
                emu.write_port(0, 0xA5)
                emu.frame(1024)
                self.assertEqual((emu.read_port(0), emu.read_port(1)), (0xAA, 0xBB))

    def test_stop_maps_and_jumps_to_ipl_entry(self):
        rom = bytearray(64)
        # Handshake program exists only at $FFC0, not at $FF00.
        rom[:10] = bytes.fromhex("e8 aa c4 f4 e8 bb c4 f5 2f fe")
        with patch.object(accurate, "ipl_rom", return_value=bytes(rom)):
            for duration in (0, 200 * 1024):
                with self.subTest(duration=duration), accurate.Emulator(
                        _player([], duration_clocks=duration)) as emu:
                    emu.frame()
                    emu.write_port(0, 0xA5)
                    for _ in range(5):
                        emu.frame()
                        if (emu.read_port(0), emu.read_port(1)) == (0xAA, 0xBB):
                            break
                    self.assertEqual((emu.read_port(0), emu.read_port(1)), (0xAA, 0xBB))

    def test_stop_with_local_ipl_rom_handshakes(self):
        if not accurate.IPL_FILE.exists():
            self.skipTest("local IPL ROM fixture not installed")
        with accurate.Emulator(_player([], duration_clocks=200 * 1024)) as emu:
            emu.frame()
            emu.write_port(0, 0xA5)
            for _ in range(120):
                emu.frame()
                if (emu.read_port(0), emu.read_port(1)) == (0xAA, 0xBB):
                    break
            self.assertEqual((emu.read_port(0), emu.read_port(1)), (0xAA, 0xBB))


if __name__ == "__main__":
    unittest.main()
