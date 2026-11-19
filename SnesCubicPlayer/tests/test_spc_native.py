import sys
import unittest
from pathlib import Path
import tempfile
import argparse
import os
import re
import random
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import spc_native
import build_rom
import spc_accurate


class Ports:
    def __init__(self, ready=False):
        self.writes = []
        self.ready = ready

    def write_port(self, port, value):
        self.writes.append((port, value))

    def frame(self):
        pass

    def read_port(self, port):
        return (0xAA, 0xBB)[port] if self.ready else 0


class NativeControls(unittest.TestCase):
    def setUp(self):
        self.adapter = spc_native.Adapter(spc_native.FF6, "test", 240)

    def test_snapshot_receiver_waits_for_complete_packets_despite_host_stalls(self):
        source = (build_rom.ROOT / "asm" / "spc_transplant.s").read_text()
        receiver = source.split("\nspc_transfer:\n")[1].split("\nspc_transfer_end:")[0]
        code = bytes(int(value, 16) for value in re.findall(r"\$([0-9a-f]{2})", receiver))
        ram = bytearray(65536)
        ram[2:2 + len(code)] = code
        ram[0xF1] = 0x80
        dsp = bytearray(128)
        dsp[0x6C] = 0x60
        rng = random.Random(402)
        payload = rng.randbytes(0xFE00)
        with spc_accurate.Emulator(spc_accurate.file_from_parts(
                bytes(ram), bytes(dsp), bytes.fromhex("020000000000ef"))) as emu:
            emu.frame(128)
            for packet in range(len(payload) // 2):
                old, token = packet & 255, (packet + 1) & 255
                for port in (0, 1):
                    emu.write_port(port, payload[packet * 2 + port])
                    emu.frame(32 + 64 * (packet % 3))
                    self.assertEqual(emu.read_port(3), old)
                emu.write_port(3, token)
                for _ in range(16):
                    emu.frame(16)
                    if emu.read_port(3) == token:
                        break
                self.assertEqual(emu.read_port(3), token, f"packet {packet}")
            self.assertEqual(emu.state()[0x300:0x10100], payload)
            emu.write_port(3, 1)
            emu.frame(8192)
            self.assertEqual((emu.read_port(0), emu.read_port(1)), (0xAA, 0xBB))

    def test_unknown_code_is_never_given_native_commands(self):
        self.assertIsNone(spc_native.identify(bytes(65536)))
        with self.assertRaises(ValueError):
            spc_native.identify(bytes(65535))

    def test_volume_is_relative_and_parameters_precede_command(self):
        ports = Ports()
        spc_native.set_volume(ports, self.adapter, 8)
        self.assertEqual(ports.writes, [(1, 0), (2, 120), (0, 0x81)])
        with self.assertRaises(ValueError):
            spc_native.set_volume(ports, self.adapter, 17)
        self.assertEqual(len(ports.writes), 3)

    def test_reset_requires_bootloader_handshake(self):
        ports = Ports(ready=True)
        self.assertEqual(spc_native.reset(ports, self.adapter), 1)
        self.assertEqual(ports.writes, [(1, 0xF0), (0, 0xFF)])
        with self.assertRaises(TimeoutError):
            spc_native.reset(Ports(), self.adapter, frames=2)

    @unittest.skipUnless(os.environ.get("SPC_NATIVE_FF6"), "optional user-owned FF6 snapshot")
    def test_native_pause_freezes_music_duration_and_resumes_without_reloading(self):
        data = Path(os.environ["SPC_NATIVE_FF6"]).read_bytes()
        import spc_archive
        import ff4_gain
        ram, _ = spc_archive.snapshot(data)
        adapter = spc_native.identify(ram)
        self.assertIsNotNone(adapter)
        image = spc_accurate.file_from_parts(ram, data[0x10100:0x10180], data[0x25:0x2C])
        with spc_accurate.Emulator(image) as emu:
            for _ in range(180):
                emu.frame()
            for _ in range(2):
                spc_native.set_pause(emu, adapter, True)
                emu.frame(8192)
                before = emu.state()
                self.assertNotEqual(before[0x1D9:0x1DB], bytes(2))
                for _ in range(300):
                    emu.frame()
                after = emu.state()
                self.assertEqual(after[0x125:0x135], before[0x125:0x135])
                self.assertEqual(after[0x147], before[0x147])
                spc_native.set_pause(emu, adapter, False)
                audio = b"".join(emu.frame_audio() for _ in range(60))
                self.assertGreater(ff4_gain.rms(audio), 32.768)
                self.assertEqual(emu.state()[0x1D9:0x1DB], bytes(2))

    def test_adaptive_native_path_keeps_ram_unpatched_and_records_controls(self):
        ram = bytes(65536)
        data = spc_accurate.file_from_parts(ram, bytes(128), bytes(7))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "native.spc"
            path.write_bytes(data)
            with mock.patch.object(spc_native, "identify", return_value=self.adapter), \
                    mock.patch.object(build_rom.spc_hook, "install_driver_hook") as hook, \
                    mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)):
                info = build_rom.parse_spc(path, "adaptive")
            hook.assert_not_called()
            self.assertEqual(info.apu[:65536], ram)
            song = build_rom.Song(
                path, info.title, info.regs, [(0, b"")] * 65,
                game=info.game, artist=info.artist,
                native=info.native, native_volume=info.native_volume)
            records, _ = build_rom.layout([song], build_rom.HIROM)
        self.assertEqual(records[0][7], 0)
        self.assertEqual(records[0][build_rom.REC_NATIVE_OFFSET], spc_native.FF6)
        self.assertEqual(records[0][build_rom.REC_NATIVE_VOL_OFFSET], 240)

    def test_adaptive_unknown_driver_is_not_given_an_unsafe_hot_site_hook(self):
        ram = bytes(65536)
        data = spc_accurate.file_from_parts(ram, bytes(128), bytes(7))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "unknown.spc"
            path.write_bytes(data)
            with mock.patch.object(build_rom.spc_hook, "install_driver_hook", return_value=0) as hook, \
                    mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)):
                build_rom.parse_spc(path, "adaptive")
        hook.assert_not_called()

    @unittest.skipUnless(os.environ.get("SPC_FAMILIES_FF4"), "optional user-owned FF4 snapshot")
    def test_ff4_service_policy_is_explicit_and_encodes_fixed_gain_and_slow_telemetry(self):
        path = Path(os.environ["SPC_FAMILIES_FF4"])
        with mock.patch.object(build_rom.spc_services, "install", return_value=3) as service:
            info = build_rom.parse_spc(path, "ff4-experimental")
        self.assertTrue(service.call_args.kwargs["experimental"])
        self.assertEqual((info.hook, info.native, info.control_path),
                         (3, spc_native.FF4_SERVICE, "ff4-service-fixed"))
        song = build_rom.Song(path, info.title, info.regs, [(0, b"")] * 65,
                             game=info.game, artist=info.artist, native=info.native,
                             hook=info.hook, control_path=info.control_path)
        records, _ = build_rom.layout([song], build_rom.HIROM)
        self.assertEqual(records[0][7], 7)
        self.assertEqual(records[0][build_rom.REC_NATIVE_OFFSET], 4)
        with mock.patch.object(build_rom.spc_services, "install", return_value=0) as service, \
                mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)):
            info = build_rom.parse_spc(path, "native-experimental")
        self.assertNotIn("experimental", service.call_args.kwargs)
        self.assertEqual((info.native, info.hook), (0, 0))
        with mock.patch.object(build_rom.spc_services, "install", return_value=0), \
                mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)):
            rejected = build_rom.parse_spc(path, "ff4-experimental")
        self.assertEqual((rejected.native, rejected.hook, rejected.control_path),
                         (0, 0, "uncontrolled"))

    def check_reset_fixture(self, variable, identifier):
        data = Path(os.environ[variable]).read_bytes()
        ram = bytearray(data[0x100:0x10100])
        ram[0xFFC0:] = data[0x101C0:0x10200]
        self.assertIsNone(spc_native.identify(ram))
        adapter = spc_native.identify(ram, experimental=True)
        self.assertEqual(adapter.identifier, identifier)
        with mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)), \
                mock.patch.object(build_rom.spc_services, "install") as service, \
                mock.patch.object(build_rom.spc_hook, "install_driver_hook") as hook:
            info = build_rom.parse_spc(Path(os.environ[variable]), "native-experimental")
        service.assert_not_called()
        hook.assert_not_called()
        self.assertEqual(info.apu[:65536], bytes(ram))
        self.assertEqual((info.hook, info.native, info.control_path), (0, identifier, "native-reset"))
        with self.assertRaises(ValueError):
            spc_native.set_volume(Ports(), adapter, 8)
        profile = build_rom.spc_services.identify(ram)
        ram[profile.start] ^= 1
        self.assertIsNone(spc_native.identify(ram, experimental=True))

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_KART"), "optional user-owned Kart snapshot")
    def test_kart_reset_is_opt_in_revision_locked_and_does_not_patch_playback(self):
        self.check_reset_fixture("SPC_SERVICES_KART", spc_native.KART)

    @unittest.skipUnless(os.environ.get("SPC_SERVICES_FOX"), "optional user-owned Fox snapshot")
    def test_fox_reset_is_opt_in_revision_locked_and_does_not_patch_playback(self):
        self.check_reset_fixture("SPC_SERVICES_FOX", spc_native.FOX)

    def test_experimental_unknown_does_not_fall_back_to_hot_site_hooks(self):
        data = spc_accurate.file_from_parts(bytes(65536), bytes(128), bytes(7))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "unknown.spc"
            path.write_bytes(data)
            with mock.patch.object(build_rom.spc_timeline, "build", return_value=bytes(4)), \
                    mock.patch.object(build_rom.spc_services, "install", return_value=0), \
                    mock.patch.object(build_rom.spc_hook, "install_driver_hook") as hook:
                info = build_rom.parse_spc(path, "native-experimental")
        hook.assert_not_called()
        self.assertEqual((info.hook, info.native, info.control_path), (0, 0, "uncontrolled"))

    def test_adaptive_common_runtime_retains_controls_without_an_extra_hook(self):
        ram = bytearray(65536)
        code = build_rom.spc_replay.player_code(0x1000, 0x200)
        ram[0x200:0x200 + len(code)] = code
        ram[0x1000:0x1003] = bytes([0xFE, 0, 0])
        regs = bytes([0, 2, 0, 0, 0, 0, 0xEF])
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "common.spc"
            path.write_bytes(spc_accurate.file_from_parts(ram, bytes(128), regs))
            with mock.patch.object(build_rom.spc_hook, "install_driver_hook") as hook:
                info = build_rom.parse_spc(path, "adaptive")
        hook.assert_not_called()
        self.assertEqual(info.control_path, "common-runtime")
        self.assertEqual(info.hook, 3)
        self.assertEqual(info.apu[:65536], bytes(ram))

    def test_require_controls_excludes_uncontrolled_and_reports_them(self):
        args = argparse.Namespace(
            inputs=["unused"], hook_policy="adaptive", ocp_font="font", mode="exhirom",
            codec="none", exomizer=None, tass=None, require_controls=True,
            fit_first=True, dry_run=True, json=True, out=None)
        controlled = build_rom.SpcInfo(bytes(7), bytes(65 * 1024), "native", "", "",
                                       0, 0, 10, b"", native=1, control_path="native")
        uncontrolled = build_rom.SpcInfo(bytes(7), bytes(65 * 1024), "unknown", "", "",
                                         0, 0, 10, b"")
        with mock.patch.object(build_rom, "collect_files",
                               return_value=[Path("native.spc"), Path("unknown.spc")]), \
                mock.patch.object(build_rom, "ProcessPoolExecutor") as pool:
            pool.return_value.__enter__.return_value.map.return_value = [
                (controlled, None), (uncontrolled, None)]
            report = build_rom.build(args)
            self.assertEqual(report["songs_included"], 1)
            self.assertEqual(report["uncontrolled_excluded"], ["unknown.spc"])
            self.assertEqual(report["control_paths"]["uncontrolled"], 0)
            pool.return_value.__enter__.return_value.map.return_value = [
                (uncontrolled, None), (uncontrolled, None)]
            with self.assertRaisesRegex(build_rom.BuildError, "no songs passed"):
                build_rom.build(args)


if __name__ == "__main__":
    unittest.main()
