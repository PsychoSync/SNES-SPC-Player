import copy
import math
import os
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_accurate as accurate
import spc_archive as archive
import spc_experiments as experiments
from tests.test_spc_archive import fixture


def measurements():
    rows = []
    for level, power in ((None, 10**12), (0, 10**9), (8, 25 * 10**10), (16, 10**12)):
        target = 240 * level // 16 if level is not None else 240
        rows.append({"power": power, "sample_values": 32000,
                     "rms_dbfs": 10 * math.log10(power / 32000 / 32768**2),
                     "expected_volume": target, "driver_volumes": [target],
                     "acknowledged": True, "command_reader_seen": level is not None})
    return rows


class NativeExperiments(unittest.TestCase):
    @mock.patch.object(accurate, "ipl_rom", return_value=bytes(64))
    def test_small_frames_keep_rebased_ram_and_dsp_write_events(self, _ipl):
        ram = bytearray(65536)
        ram[0x200:0x20B] = bytes.fromhex("ab 08 e4 08 8f 0c f2 c4 f3 2f f5")
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        image = accurate.file_from_parts(ram, dsp, bytes((0, 2, 0, 0, 0, 0, 0xEF)))
        captured = []
        for step in (1, 32, 1024):
            with accurate.Emulator(image) as emu:
                emu.log_start()
                for _ in range(1024 // step):
                    emu.frame(step)
                self.assertEqual(emu.log_dropped, 0)
                captured.append([(kind, address, value)
                                 for _, kind, address, value in emu.log_events()
                                 if kind != "ram-diff"])
        self.assertEqual(captured[0], captured[1])
        self.assertEqual(captured[1], captured[2])

    def test_short_executed_instruction_ignores_following_instruction_bytes(self):
        trace = {"execution": [[0x1742, 1, 0x3EF4D8, 0x3EF4D8]]}
        self.assertTrue(experiments.executed(trace, 0x1742, bytes.fromhex("d8 f4")))
        self.assertFalse(experiments.executed(trace, 0x1742, bytes.fromhex("d8 f5")))

    def test_unknown_revision_never_instantiates_an_emulator_or_sends_commands(self):
        with mock.patch.object(accurate, "Emulator") as emu:
            result = experiments.run(fixture())
        emu.assert_not_called()
        self.assertEqual(result[0]["outcome"], "skipped")
        self.assertEqual(result[0]["host_writes"], [])

    def test_baseline_does_not_run_experiments_without_explicit_opt_in(self):
        with mock.patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                mock.patch.object(experiments, "run") as probe:
            result = archive.analyze(fixture(), 1024)
        probe.assert_not_called()
        self.assertEqual(result["experiments"], [])

    def test_volume_evaluation_requires_measured_audio_not_only_ack_or_state(self):
        rows = measurements()
        self.assertEqual(experiments.evaluate_volume(rows)[0], "supported")
        rows[1]["power"] = 10**11
        self.assertEqual(experiments.evaluate_volume(rows)[0], "rejected")
        rows = measurements()
        rows[2]["power"] = 0
        self.assertEqual(experiments.evaluate_volume(rows)[0], "rejected")
        rows = measurements()
        rows[3]["power"] *= 2
        self.assertEqual(experiments.evaluate_volume(rows)[0], "rejected")

    def test_stale_ack_transient_gain_and_silent_baseline_are_not_promoted(self):
        rows = measurements()
        rows[1]["command_reader_seen"] = False
        self.assertEqual(experiments.evaluate_volume(rows)[0], "rejected")
        rows = measurements()
        rows[1]["driver_volumes"] = [0, 240]
        self.assertEqual(experiments.evaluate_volume(rows)[0], "rejected")
        rows = measurements()
        rows[0].update(power=0, rms_dbfs=None)
        self.assertEqual(experiments.evaluate_volume(rows)[0], "inconclusive")

    def test_ff4_fixed_gain_requires_handler_state_and_paired_audio(self):
        rows = measurements()
        for row, target in zip(rows, (255, 0, 64, 255)):
            row.update(driver_volumes=[target], expected_volume=target, handler_seen=True,
                       fade_rates=[0], code_image_unchanged=True)
        rows[2]["power"] = rows[0]["power"] / 16
        self.assertEqual(experiments.evaluate_ff4_volume(copy.deepcopy(rows))[0], "supported")
        rows[2]["driver_volumes"] = [64, 255]
        self.assertEqual(experiments.evaluate_ff4_volume(copy.deepcopy(rows))[0], "rejected")
        rows[2]["driver_volumes"] = [64]
        rows[1]["power"] = rows[0]["power"]
        checked = copy.deepcopy(rows)
        self.assertEqual(experiments.evaluate_ff4_volume(checked)[0], "rejected")
        self.assertEqual(checked[1]["gain_check"], "rejected")
        self.assertEqual(checked[2]["gain_check"], "supported")
        rows[1]["power"] = rows[0]["power"] / 1000
        rows[3]["handler_seen"] = False
        self.assertEqual(experiments.evaluate_ff4_volume(rows)[0], "rejected")

    def test_transport_timeout_is_bounded_and_archived_as_rejected(self):
        with mock.patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            result = experiments.transport(fixture(), "fox", escape=False, start=0, max_sites=1000)
        self.assertEqual(result["outcome"], "rejected")
        self.assertIn("no acknowledgement", result["reason"])
        self.assertEqual(result["host_writes"], [[experiments.IDLE_CLOCKS, 0, 0xFF]])
        self.assertTrue(result["traces"]["command"]["execution"])

    def test_dropped_trace_invalidates_even_a_supported_experiment(self):
        result = {"outcome": "supported", "reason": "old conclusion",
                  "traces": {"command": {"dropped": 1}}}
        result = experiments.finish(copy.deepcopy(result))
        self.assertEqual(result["outcome"], "truncated")
        self.assertIn("no conclusion", result["reason"])

    def test_incomplete_probe_prevents_a_complete_archive_attempt(self):
        incomplete = {"name": "probe", "outcome": "truncated"}
        with mock.patch.object(accurate, "ipl_rom", return_value=bytes(64)), \
                mock.patch.object(experiments, "run", return_value=[incomplete]):
            result = archive.analyze(fixture(), 1024, native_probes=True)
        self.assertEqual(result["status"], "truncated")
        self.assertEqual(result["trace_dropped"], 0)

    def known(self, variable):
        data = Path(os.environ[variable]).read_bytes()
        ram, _ = archive.snapshot(data)
        image = accurate.file_from_parts(ram, data[0x10100:0x10180], data[0x25:0x2C])
        results = experiments.run(image)
        self.assertTrue(all(result["trace_dropped"] == 0 for result in results))
        return data, results

    @unittest.skipUnless(os.environ.get("SPC_FAMILIES_FF6"), "optional user-owned FF6 fixture")
    def test_ff6_saved_upload_state_resumes_before_native_gain_and_reset_probes(self):
        _, results = self.known("SPC_FAMILIES_FF6")
        self.assertEqual([r["outcome"] for r in results], ["supported", "supported"])
        self.assertTrue(results[0]["metrics"]["real_ipl_seen"])

    @unittest.skipUnless(os.environ.get("SPC_FAMILIES_FF4"), "optional user-owned FF4 fixture")
    def test_ff4_reset_discards_transfer_and_fixed_gain_is_not_a_rom_adapter(self):
        data, results = self.known("SPC_FAMILIES_FF4")
        self.assertEqual([r["outcome"] for r in results], ["rejected", "supported"])
        reset = results[0]["metrics"]
        self.assertTrue(reset["native_stop_verified"])
        self.assertFalse(reset["real_ipl_seen"])
        self.assertFalse(reset["canary_executed"])
        self.assertEqual(reset["stopped_pcm"]["peak"], 0)
        self.assertEqual([r["driver_volumes"] for r in results[1]["metrics"]["measurements"]],
                         [[255], [0], [64], [255]])
        for address in (experiments.FF4_CODE_START, 0x1782, experiments.FF4_CODE_END - 1):
            changed = bytearray(data)
            changed[0x100 + address] ^= 1
            ram, _ = archive.snapshot(changed)
            image = accurate.file_from_parts(ram, changed[0x10100:0x10180], changed[0x25:0x2C])
            with mock.patch.object(accurate, "Emulator") as emu:
                self.assertEqual(experiments.run(image)[0]["outcome"], "skipped")
            emu.assert_not_called()

    def check_returning_uploader(self, variable):
        data, results = self.known(variable)
        self.assertEqual([r["outcome"] for r in results], ["rejected", "supported"])
        self.assertFalse(results[0]["metrics"]["canary_executed"])
        self.assertTrue(results[1]["metrics"]["real_ipl_seen"])
        trace = results[1]["traces"]["command"]
        overwritten = {r[2] for r in trace["sites"]
                       if r[0] == 4 and 0x100 <= r[2] < 0x200 and 2 in r[-1]}
        self.assertEqual(overwritten, set(range(0x100, 0x200)))
        ram, _ = archive.snapshot(data)
        profile = archive.spc_services.identify(ram)
        changed = bytearray(data)
        changed[0x100 + profile.start] ^= 1
        ram, _ = archive.snapshot(changed)
        image = accurate.file_from_parts(ram, changed[0x10100:0x10180], changed[0x25:0x2C])
        with mock.patch.object(accurate, "Emulator") as emu:
            self.assertEqual(experiments.run(image)[0]["outcome"], "skipped")
        emu.assert_not_called()

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_KART"), "optional user-owned Kart fixture")
    def test_kart_requires_return_escape_not_just_uploader_handshake(self):
        self.check_returning_uploader("SPC_SERVICES_KART")

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_FOX"), "optional user-owned Fox fixture")
    def test_fox_requires_return_escape_not_just_uploader_handshake(self):
        self.check_returning_uploader("SPC_SERVICES_FOX")


if __name__ == "__main__":
    unittest.main()
