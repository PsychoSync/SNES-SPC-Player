import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_services as services
import spc_archive as archive
import ff4_gain


class SchedulerServices(unittest.TestCase):
    @mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64))
    def test_gain_reference_scales_native_rewrites_without_cpu_or_port_changes(self, _ipl):
        ram = bytearray(65536)
        ram[0x500:0x50B] = bytes.fromhex("8f 0c f2 8f 80 f3 8f ff f3 2f f5")
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        dsp[0x0C] = 0x7F
        image = services.spc_accurate.file_from_parts(
            ram, dsp, bytes((0, 5, 0, 0, 0, 0, 0xEF)))
        for level in range(17):
            with services.spc_accurate.Emulator(image) as reference, \
                    services.spc_accurate.Emulator(image) as plain:
                reference.gain_reference(level)
                reference.log_start()
                reference.frame(1024)
                plain.frame(1024)
                self.assertEqual(reference.elapsed_clocks, plain.elapsed_clocks)
                self.assertEqual(reference.state()[0x25:0x2C], plain.state()[0x25:0x2C])
                self.assertEqual([reference.read_port(p) for p in range(4)],
                                 [plain.read_port(p) for p in range(4)])
                values = {value for _, reg, value in reference.log_dsp() if reg == 0x0C}
                self.assertEqual(values, {ff4_gain.scaled(v, level) for v in (0x80, 0xFF)})
                with self.assertRaises(ValueError):
                    reference.gain_reference(17)

    def test_active_audio_uses_the_requested_age_for_both_runs(self):
        start = services.spc_accurate.CLOCKS_PER_FRAME * 2 + 19
        with mock.patch.object(services.hook_audio, "audio_envelope", return_value=[]) as reference, \
                mock.patch.object(services.hook_audio, "similarity", return_value={}), \
                mock.patch.object(services.spc_accurate, "Emulator") as emulator:
            services.measure_active(bytes(65536), bytes(65536), bytes(128), bytes(7), 0, start=start)
        reference.assert_called_once_with(bytes(65536), bytes(128), bytes(7), 0, start=start)
        frames = emulator.return_value.__enter__.return_value.frame.call_args_list
        self.assertEqual(sum(call.args[0] for call in frames), start)

    def test_placement_exposes_labels_only_on_success(self):
        addresses = {"retained": 7}
        code = [("label", "tramp"), ("raw", bytes(32))]
        self.assertIsNone(services.spc_hook._place(code, [(0x8000, 1)], addresses=addresses))
        self.assertEqual(addresses, {"retained": 7})
        self.assertIsNotNone(services.spc_hook._place(code, [(0x8000, 64)], addresses=addresses))
        self.assertEqual(addresses["tramp"], 0x8000)
    @mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64))
    def test_gain_commands_use_fresh_tokens_including_repeated_levels(self, _ipl):
        ram = bytearray(65536)
        ram[0x13C2:0x13C7] = bytes.fromhex("f8 00 d8 8f 6f")
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        for register, value in zip(ff4_gain.GLOBALS, (0x80, 0xFF, 0, 0x7F)):
            dsp[register] = value
        labels = {}
        placed = services.spc_hook._place(
            ff4_gain.units(bytes(ram), bytes(dsp), [(0x13C2, 2), (0x13C4, 2)]),
            [(0x8000, 0x7000)], addresses=labels)
        self.assertIsNotNone(placed)
        for base, code in placed[0]:
            ram[base:base + len(code)] = code
        ram[0x500:0x505] = bytes([0x3F]) + labels["tramp"].to_bytes(2, "little") + bytes.fromhex("2f fb")
        for register, value in zip(ff4_gain.GLOBALS, (0x7E, 0xFE, 0x80, 0)):
            dsp[register] = value
        with services.spc_accurate.Emulator(
                services.spc_accurate.file_from_parts(ram, dsp, bytes((0, 5, 0, 0, 0, 0, 0xEF)))) as emu:
            previous_token = emu.read_port(2)
            for level in (*range(17), 8, 8, 0, 16):
                ff4_gain.set_gain(emu, level)
                state = emu.state()
                self.assertNotEqual(emu.read_port(2), previous_token)
                previous_token = emu.read_port(2)
                self.assertEqual(state[0x100 + labels["gain_level"]], level)
                self.assertEqual([state[0x10100 + r] for r in ff4_gain.GLOBALS],
                                 [ff4_gain.scaled(dsp[r], level) for r in ff4_gain.GLOBALS])
                prefix = {16: "gain_writer", 8: "gain_writer_half", 0: "gain_writer_mute"}.get(
                    level, "gain_writer_partial")
                for site, index in ff4_gain.GLOBAL_CALLS:
                    self.assertEqual(int.from_bytes(state[0x100 + site + 1:0x100 + site + 3], "little"),
                                     ff4_gain.WRITER if level == 16 else labels[f"{prefix}_{index}"])

    def test_gain_unknown_revision_runs_no_probe_or_patch(self):
        with mock.patch.object(services.spc_hook.spc_probe, "run") as probe:
            self.assertIsNone(ff4_gain.candidate(bytes(65536), bytes(128), bytes(7)))
        probe.assert_not_called()

    @mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64))
    def test_gain_idle_preserves_native_effects_with_bounded_overhead(self, _ipl):
        ram = bytearray(65536)
        ram[0x13C2:0x13C7] = bytes.fromhex("f8 00 d8 8f 6f")
        ram[0x8F] = 0xA1
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        labels = {}
        placed = services.spc_hook._place(
            ff4_gain.units(bytes(ram), bytes(dsp), [(0x13C2, 2), (0x13C4, 2)]),
            [(0x8000, 0x7000)], addresses=labels)
        self.assertIsNotNone(placed)
        for base, code in placed[0]:
            ram[base:base + len(code)] = code
        for psw in (0, 0x81, 0x49):
            states, clocks = [], []
            for hooked in (False, True):
                trial = bytearray(ram)
                if hooked:
                    trial[0x13C2:0x13C5] = (bytes([services.spc_hook.JMP]) +
                                            labels["tramp"].to_bytes(2, "little"))
                trial[0x500:0x508] = bytes.fromhex("3f c2 13 c5 00 30 2f fe")
                regs = bytes((0, 5, 0x55, 0x2B, 0x77, psw, 0xEF))
                with services.spc_accurate.Emulator(
                        services.spc_accurate.file_from_parts(trial, dsp, regs)) as emu:
                    emu.write_port(0, 0)
                    emu.write_port(3, 0)
                    emu.log_start()
                    emu.frame(128)
                    states.append(emu.state())
                    clocks.append(next(clock for clock, kind, address, _ in emu.log_events()
                                       if kind == "ram-write" and address == 0x3000))
            with self.subTest(psw=psw):
                self.assertEqual(states[1][0x27:0x2C], states[0][0x27:0x2C])
                self.assertEqual(states[1][0x18F], 0)
                self.assertEqual(states[1][0x3100], 0x55)
                self.assertLessEqual(clocks[1] - clocks[0], 13)

    def test_gain_idle_rejects_a_different_displaced_entry(self):
        with self.assertRaisesRegex(ValueError, "exact neutralized"):
            ff4_gain.units(bytes(65536), bytes(128), [(0x13C2, 2), (0x13C4, 2)])

    def test_gain_rom_rejects_unvalidated_snapshots_before_probing(self):
        with mock.patch.object(ff4_gain, "candidate") as candidate:
            with self.assertRaisesRegex(ValueError, "both aged"):
                ff4_gain.install(b"unvalidated", bytes(65536), bytes(128), bytes(7))
        candidate.assert_not_called()

    @unittest.skipUnless(os.environ.get("SPC_FF4_GAIN"), "optional accepted user-owned FF4 snapshot")
    def test_gain_rom_muted_start_and_native_shadow_recovery(self):
        data = Path(os.environ["SPC_FF4_GAIN"]).read_bytes()
        ram, _ = archive.snapshot(data)
        dsp, regs = data[0x10100:0x10180], data[0x25:0x2C]
        patched, muted_dsp = ff4_gain.install(data, ram, dsp, regs)
        built = ff4_gain.candidate(ram, dsp, regs, muted=True)
        self.assertIsNotNone(built)
        labels = built[1]
        self.assertEqual(patched, built[0])
        with services.spc_accurate.Emulator(
                services.spc_accurate.file_from_parts(patched, muted_dsp, regs)) as emu:
            emu.write_port(0, 0)
            emu.write_port(3, 0)
            silence = b"".join(emu.frame_audio() for _ in range(180))
            self.assertEqual(set(silence), {0})
            for level in (*range(17), 0, 16, 8, 16):
                ff4_gain.set_gain(emu, level)
                state = emu.state()
                if level != 16:
                    self.assertEqual([state[0x10100 + r] for r in ff4_gain.GLOBALS],
                                     [ff4_gain.scaled(state[0x100 + labels[f"gain_shadow_{i}"]], level)
                                      for i in range(4)])
            recovered = b"".join(emu.frame_audio() for _ in range(60))
            self.assertGreater(ff4_gain.rms(recovered), 100)
        import build_rom
        song = build_rom.parse_spc(Path(os.environ["SPC_FF4_GAIN"]),
                                   "ff4-gain-experimental", pcm_spectrum=True)
        self.assertEqual(song.native, 5)
        self.assertEqual(song.control_path, "ff4-service-gain")
        self.assertTrue(any(song.timeline))
        with self.assertRaisesRegex(ValueError, "validated snapshot"):
            broken = bytearray(ram)
            broken[0x13C2] ^= 1
            ff4_gain.install(data, broken, dsp, regs)

    @mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64))
    def test_gain_refreshes_native_mixer_changes_after_full_bypass(self, _ipl):
        ram, dsp = bytearray(65536), bytearray(128)
        ram[0x13C2:0x13C7] = bytes.fromhex("f8 00 d8 8f 6f")
        ram[0x10E9:0x10EE] = bytes.fromhex("cb f2 c4 f3 6f")
        ram[0x0819:0x081D] = bytes.fromhex("3f e9 10 6f")
        dsp[0x6C], dsp[0x0C] = 0x60, 0x40
        labels = {}
        placed = services.spc_hook._place(
            ff4_gain.units(bytes(ram), bytes(dsp), [(0x13C2, 2), (0x13C4, 2)]),
            [(0x8000, 0x7000)], addresses=labels)
        self.assertIsNotNone(placed)
        for base, code in placed[0]:
            ram[base:base + len(code)] = code
        ram[0x500:0x50C] = (bytes([0x3F]) + labels["tramp"].to_bytes(2, "little") +
                            bytes.fromhex("e4 f7 8d 0c 3f 19 08 2f f4"))
        with services.spc_accurate.Emulator(
                services.spc_accurate.file_from_parts(ram, dsp, bytes((0, 5, 0, 0, 0, 0, 0xEF)))) as emu:
            for raw in (0x22, 0x44):
                ff4_gain.set_gain(emu, 16)
                emu.write_port(3, raw)
                emu.frame(1024)
                ff4_gain.set_gain(emu, 8)
                state = emu.state()
                self.assertEqual(state[0x100 + labels["gain_shadow_0"]], raw)
                self.assertEqual(state[0x1010C], raw // 2)

    @mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64))
    def test_gain_writer_scales_signed_extremes_and_preserves_native_registers(self, _ipl):
        ram = bytearray(65536)
        ram[0x13C2:0x13C6] = bytes.fromhex("f8 00 d8 8f")
        ram[0x10E9:0x10EE] = bytes.fromhex("cb f2 c4 f3 6f")
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        addresses = {}
        placed = services.spc_hook._place(
            ff4_gain.units(bytes(ram), bytes(dsp), [(0x13C2, 2), (0x13C4, 2)]),
            [(0x8000, 0x7000)], addresses=addresses)
        self.assertIsNotNone(placed)
        for base, code in placed[0]:
            ram[base:base + len(code)] = code
        for level in range(17):
            for value in (0, 1, 0x7F, 0x80, 0xFF):
                for register in ff4_gain.GLOBALS:
                    with self.subTest(level=level, value=value, register=register):
                        prefix = {16: "gain_writer", 8: "gain_writer_half", 0: "gain_writer_mute"}.get(
                            level, "gain_writer_partial")
                        destination = (ff4_gain.WRITER if level == 16 else
                                       addresses[f"{prefix}_{ff4_gain.GLOBALS.index(register)}"])
                        ram[0x500:0x505] = bytes([0x3F]) + destination.to_bytes(2, "little") + bytes.fromhex("2f fe")
                        ram[addresses["gain_level"]] = level
                        regs = bytes((0, 5, value, 0x2B, register, 0x81, 0xEF))
                        with services.spc_accurate.Emulator(
                                services.spc_accurate.file_from_parts(ram, dsp, regs)) as emu:
                            emu.frame(1024)
                            state = emu.state()
                        self.assertEqual(state[0x10100 + register], ff4_gain.scaled(value, level))
                        self.assertEqual(state[0x27:0x2C], regs[2:])

    def test_service_research_never_runs_in_a_default_archive_capture(self):
        from tests.test_spc_archive import fixture
        with mock.patch.object(services.spc_accurate, "ipl_rom", return_value=bytes(64)), \
                mock.patch.object(services, "study") as study:
            result = archive.analyze(fixture(), 1024)
        study.assert_not_called()
        self.assertEqual(result["experiments"], [])

    def test_unknown_service_research_sends_no_commands_and_does_not_run_emulator(self):
        from tests.test_spc_archive import fixture
        with mock.patch.object(services.spc_accurate, "Emulator") as emu, \
                mock.patch.object(services.spc_hook.spc_probe, "run") as probe:
            result = services.study(fixture(), start=0)
        emu.assert_not_called()
        probe.assert_not_called()
        self.assertEqual(result[0]["outcome"], "skipped")
        self.assertEqual(result[0]["host_writes"], [])

    def test_other_scheduler_research_attempts_protected_install_without_promoting_it(self):
        from tests.test_spc_archive import fixture
        profile = services.SCHEDULERS[0]
        with mock.patch.object(services, "identify", return_value=profile), \
                mock.patch.object(services.spc_hook.spc_probe, "run", return_value={}), \
                mock.patch.object(services, "install", return_value=0) as install, \
                mock.patch.object(services.spc_accurate, "Emulator") as emu:
            result = services.study(fixture(), start=30 * 1024000)[0]
        self.assertEqual(install.call_count, 1)
        emu.assert_not_called()
        self.assertEqual(result["name"], "7th-saga-timer1-scheduler-service")
        self.assertEqual(result["metrics"]["start_clocks"], 30 * 1024000)
        self.assertEqual(result["outcome"], "rejected")
        self.assertFalse(result["control_authorized"])

    def test_active_gate_observes_transient_replies_and_rejects_missing_replies(self):
        class Emulator:
            responds = True
            instances = []

            def __init__(self, _spc):
                self.reply = self.pending = 0
                self.clocks = 0
                self.instances.append(self)

            def __enter__(self):
                return self

            def __exit__(self, *_exc):
                pass

            def write_port(self, port, value):
                if port == 3:
                    self.pending = value

            def read_port(self, _port):
                return self.reply

            def frame_audio(self, clocks):
                self.clocks += clocks
                self.reply = self.pending if self.responds and clocks <= 128 else 0
                return bytes(4)

        with mock.patch.object(services.spc_accurate, "Emulator", Emulator), \
                mock.patch.object(services.hook_audio, "audio_envelope", return_value=[]), \
                mock.patch.object(services.hook_audio, "similarity", side_effect=lambda *_: {}):
            good = services.measure_active(bytes(65536), bytes(65536), bytes(128), bytes(7), 1)
            Emulator.responds = False
            bad = services.measure_active(bytes(65536), bytes(65536), bytes(128), bytes(7), 1)
        self.assertEqual(good["unacknowledged_requests"], 0)
        self.assertGreater(good["max_response_clocks"], 0)
        self.assertEqual(bad["unacknowledged_requests"], 30)
        for emu in Emulator.instances:
            self.assertEqual(emu.clocks, 60 * services.spc_accurate.CLOCKS_PER_FRAME)

    def test_unknown_revision_is_not_patched(self):
        ram = bytearray(65536)
        before = bytes(ram)
        with mock.patch.object(services.spc_hook, "install_driver_hook") as install:
            self.assertEqual(services.install(ram, bytes(128), bytes(7)), 0)
        install.assert_not_called()
        self.assertEqual(bytes(ram), before)
        with self.assertRaises(ValueError):
            services.identify(bytes(100))

    def test_matching_timer_bytes_alone_do_not_authorize_patch(self):
        ram = bytearray(65536)
        for profile in services.SCHEDULERS:
            ram[profile.timer:profile.site] = profile.wait
        self.assertIsNone(services.identify(bytes(ram)))

    def test_known_scheduler_requires_the_per_song_gate(self):
        ram = bytearray(65536)
        gate = mock.Mock(return_value=False)
        profile = services.SCHEDULERS[0]
        for address, expected, _ in profile.neutral_reads:
            ram[address:address + len(expected)] = expected
        original = bytes(ram)
        with mock.patch.object(services, "identify", return_value=profile), \
                mock.patch.object(services.spc_hook, "install_driver_hook", return_value=0) as install:
            self.assertEqual(services.install(ram, bytes(128), bytes(7), gate=gate, probe={}), 0)
        self.assertEqual(install.call_args.kwargs["site"], profile.site)
        install.call_args.kwargs["gate"](b"neutral", b"patched", bytes(128), bytes(7))
        gate.assert_called_once_with(original, b"patched", bytes(128), bytes(7))
        self.assertEqual(bytes(ram), original)

    def check_fixture(self, variable, name):
        data = Path(os.environ[variable]).read_bytes()
        ram = bytearray(data[0x100:0x10100])
        ram[0xFFC0:] = data[0x101C0:0x10200]
        original = bytes(ram)
        profile = services.identify(ram)
        self.assertIsNotNone(profile)
        self.assertEqual(profile.name, name)
        ram[profile.start] ^= 1
        self.assertIsNone(services.identify(ram))
        ram[:] = original
        checked = []

        def reject(plain, patched, _dsp, _regs):
            self.assertEqual(plain, original)
            for address, _, replacement in profile.neutral_reads:
                self.assertEqual(patched[address:address + len(replacement)], replacement)
            self.assertEqual(patched[profile.site], 0x5F)
            checked.append(True)
            return False

        self.assertEqual(services.install(ram, data[0x10100:0x10180], data[0x25:0x2C],
                                          gate=reject), 0)
        self.assertTrue(checked)
        self.assertEqual(bytes(ram), original)

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_KART"), "optional user-owned Kart snapshot")
    def test_kart_revision_port_isolation_and_rejection_rollback(self):
        self.check_fixture("SPC_SERVICES_KART", "super-mario-kart-timer0")

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_FOX"), "optional user-owned Fox snapshot")
    def test_fox_revision_port_isolation_and_rejection_rollback(self):
        self.check_fixture("SPC_SERVICES_FOX", "star-fox-timer0")

    @unittest.skipUnless(os.environ.get("SPC_FAMILIES_FF4"), "optional user-owned FF4 snapshot")
    def test_ff4_research_is_opt_in_and_failed_audio_gate_remains_rejected(self):
        data = Path(os.environ["SPC_FAMILIES_FF4"]).read_bytes()
        ram, _ = archive.snapshot(data)
        self.assertIsNone(services.identify(ram))
        self.assertEqual(services.identify(ram, experimental=True), services.FF4_SCHEDULER)
        changed = bytearray(ram)
        changed[0x13C2] ^= 1
        image = services.spc_accurate.file_from_parts(changed, data[0x10100:0x10180], data[0x25:0x2C])
        with mock.patch.object(services.spc_accurate, "Emulator") as emu:
            self.assertEqual(services.study(image, start=0)[0]["outcome"], "skipped")
        emu.assert_not_called()
        self.assertEqual(services.install(bytearray(ram), data[0x10100:0x10180], data[0x25:0x2C]), 0)
        image = services.spc_accurate.file_from_parts(ram, data[0x10100:0x10180], data[0x25:0x2C])
        with mock.patch.object(services, "measure_active", return_value={
                "silent_plain": False, "level_db": 0.0, "corr": 1.0,
                "stall_s": 0.0, "drift_ms": 0, "unacknowledged_requests": 1}) as active:
            result = services.study(image, start=3 * 1024000)[0]
        self.assertEqual(active.call_args.kwargs["start"], 3 * 1024000)
        self.assertEqual(result["outcome"], "rejected")
        self.assertTrue(result["metrics"]["control_gate"])
        self.assertFalse(result["metrics"]["audio_gate"])
        self.assertFalse(result["control_authorized"])
        self.assertEqual(len(result["metrics"]["telemetry"]), 32)
        self.assertTrue(result["metrics"]["canary_executed"])


if __name__ == "__main__":
    unittest.main()
