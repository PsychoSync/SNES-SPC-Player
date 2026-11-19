import array
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))

import spc_accurate as accurate
import spc_sequence as seq


def native_fixture():
    """Original test composition in actual standard N-SPC bytecode, not a new format."""
    ram = bytearray(65536)
    ram[0x1000:0x1004] = bytes.fromhex("00 11 00 00")  # section, song end
    ram[0x1100:0x1102] = bytes.fromhex("00 12")  # one of eight native tracks
    ram[0x1200:0x1211] = bytes.fromhex(
        "e7 80 e0 00 ed c8 0c 7f b0 ef 00 13 02 c9 00 00 00")
    ram[0x1300:0x1303] = bytes.fromhex("b4 b7 00")  # repeatable native pattern
    ram[0x1800:0x1806] = bytes.fromhex("03 8f e0 00 01 00")
    ram[0x200C:0x2010] = bytes.fromhex("00 25 09 25")
    ram[0x2500:0x2512] = b"\x80" + b"\x17" * 8 + b"\x83" + b"\x71" * 8
    return bytes(ram)


def polyphonic_fixture():
    """Two original N-SPC parts; slot 3 controls the shared tempo during slot 0's note."""
    ram = bytearray(native_fixture())
    ram[0x1106:0x1108] = bytes.fromhex("00 14")
    first = bytes.fromhex("e0 00 ed c8 18 7f b0 c9 00")
    second = bytes.fromhex("e7 80 e0 01 ed 64 0c 7f b7 e7 40 b9 c9 c9 00")
    ram[0x1200:0x1200 + len(first)] = first
    ram[0x1400:0x1400 + len(second)] = second
    ram[0x1806:0x180C] = bytes.fromhex("04 8f e0 00 01 00")
    ram[0x2010:0x2014] = bytes.fromhex("00 26 00 26")
    ram[0x2600:0x2609] = b"\x83" + b"\x8e" * 8
    return bytes(ram)


def snapshot(ram):
    return accurate.file_from_parts(ram, bytes(128), bytes(7))


def decode(ram=None, **kwargs):
    return seq.decode_nspc(native_fixture() if ram is None else ram,
                           0x1100, 0x1800, 0x2000, **kwargs)


def convert(ram=None):
    return seq.convert_nspc(snapshot(native_fixture() if ram is None else ram),
                            song_addr=0x1000, instrument_table=0x1800, directory_addr=0x2000)


class NativeDecoderTest(unittest.TestCase):
    def test_native_notes_rest_and_finite_pattern_calls(self):
        song = decode()
        notes = [e for e in song.events if e.kind == seq.Kind.NOTE]
        self.assertEqual([e.values[0] for e in notes], [48, 52, 55, 52, 55])
        self.assertEqual([e.tick for e in notes], [0, 12, 24, 36, 48])
        self.assertEqual(notes[0].values[1:], (12, 10, 252))
        self.assertEqual(song.ticks, 72)
        self.assertEqual(song.instruments[0].tuning, 256)
        self.assertEqual(song.samples[0].brr, native_fixture()[0x2500:0x2512])
        self.assertEqual(song.samples[0].loop_offset, 9)

    def test_unsupported_features_and_implicit_state_fail_closed(self):
        for opcode in (0xC8, 0xCA, 0xE1, 0xE3, 0xE8, 0xF5, 0xFF):
            with self.subTest(opcode=opcode):
                ram = bytearray(native_fixture())
                ram[0x1208] = opcode
                with self.assertRaisesRegex(seq.SequenceError, "unsupported"):
                    decode(ram)
        for address, value, message in (
            (0x1200, 0xB0, "missing explicit duration"),
            (0x1201, 0, "zero tempo"),
            (0x1203, 0x80, "remapping"),
            (0x1206, 2, "duration below"),
        ):
            with self.subTest(message=message):
                ram = bytearray(native_fixture())
                ram[address] = value
                with self.assertRaisesRegex(seq.SequenceError, message):
                    decode(ram)
        ram = bytearray(native_fixture())
        ram[0x1200:0x1207] = bytes.fromhex("e7 80 e0 00 ed ff b0")
        ram[0x1206:0x1209] = bytes.fromhex("0c b0 00")
        with self.assertRaisesRegex(seq.SequenceError, "missing note/instrument/volume setup"):
            decode(ram)
        ram[0x1200:0x1209] = bytes.fromhex("e0 00 ed ff 0c 7f b0 00 00")
        with self.assertRaisesRegex(seq.SequenceError, "missing explicit tempo"):
            decode(ram)

    def test_misaligned_tracks_and_multi_section_songs_are_not_silently_truncated(self):
        ram = bytearray(native_fixture())
        ram[0x1102:0x1104] = bytes.fromhex("00 13")
        setup = bytes.fromhex("e0 00 ed c8 0c 7f b0 00")
        ram[0x1300:0x1300 + len(setup)] = setup
        with self.assertRaisesRegex(seq.SequenceError, "ends must align"):
            decode(ram)
        ram = bytearray(native_fixture())
        ram[0x1002:0x1004] = bytes.fromhex("00 11")
        with self.assertRaisesRegex(seq.SequenceError, "exactly one section"):
            convert(ram)

    def test_nested_zero_count_and_bounded_pattern_calls(self):
        ram = bytearray(native_fixture())
        ram[0x1300:0x1304] = bytes.fromhex("ef 00 13 01")
        with self.assertRaisesRegex(seq.SequenceError, "nested"):
            decode(ram)
        ram = bytearray(native_fixture())
        ram[0x120C] = 0
        with self.assertRaisesRegex(seq.SequenceError, "zero-count"):
            decode(ram)
        with self.assertRaisesRegex(seq.SequenceError, "budget"):
            decode(max_commands=3)
        with self.assertRaisesRegex(seq.SequenceError, "budget"):
            decode(max_ticks=12)

    def test_invalid_brr_loop_and_ram_wrap_fail(self):
        ram = bytearray(native_fixture())
        ram[0x200E:0x2010] = bytes.fromhex("01 25")
        with self.assertRaisesRegex(seq.SequenceError, "loop"):
            decode(ram)
        ram[0x200C:0x200E] = bytes.fromhex("fc ff")
        with self.assertRaisesRegex(seq.SequenceError, "outside"):
            decode(ram)
        with self.assertRaisesRegex(seq.SequenceError, "64 KiB"):
            decode(b"short")


class CommonRuntimeTest(unittest.TestCase):
    def test_tempo_changes_instrument_tuning_envelopes_and_relocated_brr(self):
        result = convert()
        self.assertEqual(result.duration_ms, 288)
        self.assertEqual(len(result.spc), 0x10200)
        ram = result.spc[0x100:0x10100]
        entry = (result.spc[0x1015D] << 8) + 12
        start = int.from_bytes(ram[entry:entry + 2], "little")
        loop = int.from_bytes(ram[entry + 2:entry + 4], "little")
        self.assertEqual(ram[start:start + 18], native_fixture()[0x2500:0x2512])
        self.assertEqual(loop - start, 9)
        writes = result.writes
        self.assertEqual([v for _, r, v in writes if r == 5], [0x8F] * 5)
        self.assertEqual([v for _, r, v in writes if r == 6], [0xE0] * 5)
        self.assertEqual([v for _, r, v in writes if r == 4], [3] * 5)
        self.assertEqual([t for t, r, _ in writes if r == 0x4C],
                         [1024 * ms for ms in (0, 48, 96, 144, 192)])
        self.assertIn("linear centered", json.dumps(result.report()))
        # A second native instrument with double tuning changes pitch, not sample bytes.
        ram2 = bytearray(native_fixture())
        ram2[0x1804] = 2
        doubled = convert(ram2)
        def pitch(result):
            return next(v for _, r, v in result.writes if r == 2) + 256 * next(
                v for _, r, v in result.writes if r == 3)
        self.assertLessEqual(abs(pitch(doubled) - 2 * pitch(result)), 1)
        self.assertEqual(doubled.sequence.samples, result.sequence.samples)
        # Explicit tempo change between notes: note 1 remains 48 ms long; later ticks double.
        ram2 = bytearray(native_fixture())
        ram2[0x1300:0x1305] = bytes.fromhex("e7 40 b4 b7 00")
        changed = convert(ram2)
        self.assertEqual(changed.duration_ms, 528)

    def test_program_changes_preserve_mapping_and_native_gain_mode(self):
        ram = bytearray(native_fixture())
        ram[0x1806:0x180C] = bytes.fromhex("03 00 00 7f 01 00")
        ram[0x1300:0x1305] = bytes.fromhex("e0 01 b4 b7 00")
        result = convert(ram)
        self.assertEqual(len(result.sequence.instruments), 2)
        self.assertEqual(len(result.sequence.samples), 1)
        self.assertEqual([v for _, r, v in result.writes if r == 5], [0x8F, 0, 0, 0, 0])
        self.assertEqual([v for _, r, v in result.writes if r == 7], [0, 127, 127, 127, 127])

    def test_spc_ram_log_overflow_is_rejected(self):
        # Repeat a large native pattern until its expanded common log no longer fits.
        ram = bytearray(native_fixture())
        ram[0x1209:0x120D] = bytes.fromhex("ef 00 30 ff")
        ram[0x3000:0x3021] = b"\xB0" * 32 + b"\0"
        with self.assertRaisesRegex(seq.SequenceError, "does not fit"):
            convert(ram)

    def test_actual_snes_spc_playback_observes_notes_and_audible_pcm(self):
        result = convert()
        # The common player never invokes IPL; no external boot-ROM fixture is needed.
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(result.spc) as emu:
                emu.log_start()
                try:
                    audio = b"".join(emu.frame_audio() for _ in range(30))
                    writes = emu.log_dsp()
                finally:
                    emu.log_stop()
        kon = [t for t, reg, value in writes if reg == 0x4C and value == 1]
        self.assertEqual(len(kon), 5)
        for actual, expected_ms in zip(kon, (1, 48, 96, 144, 192)):
            self.assertLess(abs(actual / 1024 - expected_ms), 2)
        pcm = array.array("h", audio)
        self.assertGreater(max(abs(v) for v in pcm), 100)
        self.assertTrue(all(v == 0 for v in pcm[-2000:]))

    def test_polyphony_uses_one_global_tempo_and_per_voice_state(self):
        result = convert(polyphonic_fixture())
        self.assertEqual(result.report()["voices"], 2)
        self.assertEqual(result.duration_ms, 336)
        self.assertEqual([(t // 1024, value) for t, reg, value in result.writes if reg == 0x4C],
                         [(0, 9), (48, 8)])
        # Both gates finish at tick 22, after the slot-3 tempo change at tick 12.
        self.assertIn((128 * 1024, 0x5C, 9), result.writes)
        self.assertIn((0, 0x04, 3), result.writes)
        self.assertIn((0, 0x34, 4), result.writes)
        self.assertGreater(next(v for _, r, v in result.writes if r == 0),
                           next(v for _, r, v in result.writes if r == 0x30))
        self.assertEqual({e.voice for e in result.sequence.events}, {0, 3})

    def test_conflicting_global_tempos_and_total_command_budget_reject(self):
        ram = bytearray(polyphonic_fixture())
        first = bytes.fromhex("e7 40 e0 00 ed c8 18 7f b0 c9 00")
        ram[0x1200:0x1200 + len(first)] = first
        with self.assertRaisesRegex(seq.SequenceError, "ambiguous"):
            convert(ram)
        # Equal commands on different tracks are unambiguous and permitted.
        ram[0x1201] = 0x80
        self.assertEqual(convert(ram).duration_ms, 336)
        with self.assertRaisesRegex(seq.SequenceError, "budget"):
            decode(polyphonic_fixture(), max_commands=12)

    def test_polyphonic_snes_spc_has_overlapping_active_voices(self):
        result = convert(polyphonic_fixture())
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(result.spc) as emu:
                emu.log_start()
                audio = emu.frame_audio(1024 * 16)
                dsp = emu.state()[0x10100:0x10180]
                self.assertGreater(dsp[0x08], 0)
                self.assertGreater(dsp[0x38], 0)
                self.assertEqual((dsp[0x04], dsp[0x34]), (3, 4))
                audio += b"".join(emu.frame_audio() for _ in range(25))
                writes = emu.log_dsp()
                emu.log_stop()
        self.assertEqual([v for _, r, v in writes if r == 0x4C], [9, 8])
        pcm = array.array("h", audio)
        self.assertGreater(max(abs(v) for v in pcm), 100)
        self.assertTrue(all(v == 0 for v in pcm[-2000:]))

    def test_all_eight_native_slots_map_to_distinct_dsp_voices(self):
        ram = bytearray(native_fixture())
        for voice in range(8):
            address = 0x3000 + voice * 32
            ram[0x1100 + voice * 2:0x1102 + voice * 2] = address.to_bytes(2, "little")
            data = (bytes.fromhex("e7 80") if voice == 7 else b"") + bytes(
                (0xE0, 0, 0xED, 32, 24, 0x7F, 0xA8 + voice, 0xC9, 0))
            ram[address:address + len(data)] = data
        result = convert(ram)
        self.assertEqual(result.report()["voices"], 8)
        self.assertEqual([v for _, r, v in result.writes if r == 0x4C], [255])
        with patch.object(accurate, "ipl_rom", return_value=bytes(64)):
            with accurate.Emulator(result.spc) as emu:
                audio = emu.frame_audio(1024 * 20)
                dsp = emu.state()[0x10100:0x10180]
        self.assertTrue(all(dsp[voice * 16 + 8] > 0 for voice in range(8)))
        self.assertEqual(len({(dsp[v * 16 + 2], dsp[v * 16 + 3]) for v in range(8)}), 8)
        self.assertGreater(max(abs(v) for v in array.array("h", audio)), 100)

    def test_player_growth_relocates_directory_without_overwriting_code(self):
        original = seq.spc_replay.player_code
        def grown(log_addr, origin):
            return original(log_addr, origin) + bytes(300)
        with patch.object(seq.spc_replay, "player_code", side_effect=grown):
            result = convert()
        directory = result.spc[0x1015D] << 8
        code = original(0, 0x200)
        self.assertGreaterEqual(directory, 0x200 + len(code) + 300)
        ram = result.spc[0x100:0x10100]
        self.assertEqual(ram[0x200 + len(code):0x200 + len(code) + 300], bytes(300))
        entry = directory + 12
        start = int.from_bytes(ram[entry:entry + 2], "little")
        self.assertEqual(ram[start:start + 18], native_fixture()[0x2500:0x2512])
        def unexpected_growth(log_addr, origin):
            return original(log_addr, origin) + (bytes(300) if log_addr else b"")
        with patch.object(seq.spc_replay, "player_code", side_effect=unexpected_growth):
            with self.assertRaisesRegex(seq.SequenceError, "overlaps sample directory"):
                convert()


if __name__ == "__main__":
    unittest.main()
