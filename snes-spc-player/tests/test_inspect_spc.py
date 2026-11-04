import re
import unittest
from pathlib import Path

from tools.build_rom import (
    ASSET_OFFSET,
    BASE_SIZE,
    CODE_OFFSET,
    HEADER_OFFSET,
    MIN_ROM_SIZE,
    TRACK_SLOT_SIZE,
    make_font,
    make_controller_info_assets,
    make_portal_fade_palette,
    make_portal_assets,
    make_portal_shape_maps,
    make_runtime_graphics_bundle,
    make_splash_constants,
    make_track_tables,
    pack_rom,
    supports_control_hooks,
)
from tools.inspect_spc import (
    DSP_SIZE,
    HEADER_SIZE,
    RAM_SIZE,
    RESERVED_SIZE,
    SIGNATURE,
    ID666_ARTIST,
    ID666_GAME_TITLE,
    ID666_TAG_OFFSET,
    ID666_TITLE,
    SPCFormatError,
    STANDARD_SIZE,
    parse_spc,
)


def make_spc(trailing=b"", metadata=None):
    data = bytearray(STANDARD_SIZE)
    data[: len(SIGNATURE)] = SIGNATURE
    data[0x25:0x27] = b"\x8e\x02"
    data[0x27:0x2C] = b"\xd1\xaf\x01\x81\xff"
    if metadata:
        data[ID666_TAG_OFFSET] = 0x1A
        for (offset, size), value in zip(
            (ID666_TITLE, ID666_GAME_TITLE, ID666_ARTIST), metadata
        ):
            encoded = value.encode("ascii")[:size]
            data[offset : offset + len(encoded)] = encoded
    return bytes(data) + trailing


class ParseSPCTests(unittest.TestCase):
    def test_both_browsers_use_shared_selection_updates(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        main_menu = source.split("menu_changed:", 1)[1].split(
            "update_menu_selection:", 1
        )[0]
        active_browser = source.split("active_browser_changed:", 1)[1].split(
            "active_browser_try_play:", 1
        )[0]

        self.assertIn("jsr update_menu_selection", main_menu)
        self.assertIn("jsr update_menu_selection", active_browser)
        self.assertNotIn("jsr draw_menu", active_browser)

    def test_same_page_selection_moves_cursor_without_blanking(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        block = source.split("update_menu_selection:", 1)[1].split(
            "update_menu_selection_page:", 1
        )[0]
        cursor = source.split("update_menu_cursor:", 1)[1].split(
            "write_tilemap_entry:", 1
        )[0]

        self.assertIn("MENU_TRACK_ROWS = 15", source)
        self.assertIn("jsr update_menu_cursor", block)
        self.assertNotIn("sta $2100", block)
        self.assertNotIn("jsr draw_menu", block)
        self.assertEqual(cursor.count("jsr write_tilemap_entry"), 2)
        self.assertEqual(cursor.count("lda #$00\n    sta UI_COL"), 2)
        self.assertNotIn("lda #$05", cursor)

    def test_dispatch_hook_routes_controls_and_chains_other_commands(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        patch = source.split("patch_track_hooks:", 1)[1].split(
            "patch_dispatch_hook_loop:", 1
        )[0]
        block = source.split("dispatch_hook_code:", 1)[1].split(
            "dispatch_hook_code_end:", 1
        )[0]
        code = bytes(int(value, 16) for value in re.findall(r"\$([0-9a-fA-F]{2})", block))

        self.assertIn("APU_DISPATCH_84 = $14ba", source)
        self.assertIn("APU_DISPATCH_85 = $14bc", source)
        self.assertIn("APU_CONTROL_DISPATCH = $fa00", source)
        self.assertIn("sta APU_RAM+$fa00,x", source)
        self.assertIn("sta APU_RAM+$fa20,x", source)
        self.assertIn("sta APU_RAM+$fac2,x", source)
        self.assertIn("sta APU_RAM+$fae8,x", source)
        self.assertIn("sta APU_RAM+APU_DISPATCH_84", patch)
        self.assertIn("sta APU_RAM+APU_DISPATCH_85", patch)
        self.assertIn("sta APU_RAM+APU_DISPATCH_84+1", patch)
        self.assertIn("sta APU_RAM+APU_DISPATCH_85+1", patch)
        self.assertNotIn("APU_RAM+$14d2", patch)
        self.assertEqual(
            code,
            bytes(
                (
                    0xE4, 0xB4, 0x68, 0x84, 0xD0, 0x06, 0x8F, 0xD1, 0xF4,
                    0x5F, 0xE8, 0xFA, 0x68, 0x85, 0xD0, 0x06, 0x8F, 0xD1,
                    0xF4, 0x5F, 0x20, 0xFA, 0x5F, 0x2C, 0x11,
                )
            ),
        )

    def test_pause_hook_reads_state_and_uses_valid_branch_and_ack(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        block = source.split("pause_hook_code:", 1)[1].split(
            "pause_hook_code_end:", 1
        )[0]
        code = bytes(int(value, 16) for value in re.findall(r"\$([0-9a-fA-F]{2})", block))

        self.assertEqual(len(code), 157)
        self.assertEqual(code[:5], bytes((0xE5, 0xF6, 0xFA, 0xD0, 0x5D)))
        self.assertEqual(5 + code[4], 98)
        for instruction in (
            bytes((0x08, 0x40)),
            bytes((0x8F, 0x00, 0xF1)),
            bytes((0xE5, 0xFC, 0xFA, 0xC4, 0xF1)),
            bytes((0xE8, 0x0C, 0xC4, 0xF2, 0xE4, 0xF3, 0xC5, 0xF7, 0xFA)),
            bytes((0xE8, 0x1C, 0xC4, 0xF2, 0xE4, 0xF3, 0xC5, 0xF8, 0xFA)),
            bytes((0xE8, 0x2C, 0xC4, 0xF2, 0xE4, 0xF3, 0xC5, 0xFA, 0xFA)),
            bytes((0xE8, 0x3C, 0xC4, 0xF2, 0xE4, 0xF3, 0xC5, 0xFB, 0xFA)),
            bytes((0xE8, 0x2C, 0xC4, 0xF2, 0xE8, 0x00, 0xC4, 0xF3)),
            bytes((0xE8, 0x3C, 0xC4, 0xF2, 0xE8, 0x00, 0xC4, 0xF3)),
            bytes((0xE8, 0x0C, 0xC4, 0xF2, 0xE8, 0x00, 0xC4, 0xF3)),
            bytes((0xE8, 0x1C, 0xC4, 0xF2, 0xE8, 0x00, 0xC4, 0xF3)),
            bytes((0xE8, 0x0C, 0xC4, 0xF2, 0xE5, 0xF7, 0xFA, 0xC4, 0xF3)),
            bytes((0xE8, 0x1C, 0xC4, 0xF2, 0xE5, 0xF8, 0xFA, 0xC4, 0xF3)),
            bytes((0xE8, 0x2C, 0xC4, 0xF2, 0xE5, 0xFA, 0xFA, 0xC4, 0xF3)),
            bytes((0xE8, 0x3C, 0xC4, 0xF2, 0xE5, 0xFB, 0xFA, 0xC4, 0xF3)),
            bytes((0x8F, 0xA5, 0xF4)),
            bytes((0x8F, 0x5A, 0xF4)),
        ):
            self.assertIn(instruction, code)

    def test_startup_silences_then_ramps_to_snapshot_master_volume(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        upload = source.split("upload_dsp:", 1)[1].split(
            "upload_high_ram:", 1
        )[0]
        restore = source.split("restore_final:", 1)[1].split(
            "ramp_dsp_master_volume:", 1
        )[0]
        ramp = source.split("ramp_dsp_master_volume:", 1)[1].split(
            "wait_vblank:", 1
        )[0]

        self.assertIn("cpx #$000c\n    beq silence_master_volume", upload)
        self.assertIn("cpx #$001c\n    beq silence_master_volume", upload)
        self.assertLess(
            restore.index("lda SPC_DSP+$4c"), restore.index("jsr ramp_dsp_master_volume")
        )
        self.assertLess(
            restore.index("jsr ramp_dsp_master_volume"),
            restore.index("lda APU_RAM+$f2"),
        )
        self.assertIn("cmp #$08\n    beq ramp_dsp_volume_last", ramp)
        self.assertIn("jsr wait_vblank", ramp)
        self.assertIn(
            "cmp #$09\n"
            "    beq ramp_dsp_volume_done\n"
            "    jmp ramp_dsp_volume_loop",
            ramp,
        )

    def test_apu_command_retries_until_a_stable_echo_then_acks(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        command = source.split("send_apu_command:", 1)[1].split(
            "spc_load:", 1
        )[0]

        self.assertIn(
            "lda APU_DEBUG_PORT0\n"
            "    cmp APU_COMMAND\n"
            "    bne send_apu_command_retry",
            command,
        )
        self.assertIn(
            "send_apu_command_retry:\n"
            "    lda APU_COMMAND\n"
            "    sta APUIO0",
            command,
        )
        self.assertIn(
            "send_apu_command_ack:\n"
            "    stz APUIO0",
            command,
        )

    def test_reset_hook_copies_ram_initializer_out_of_its_own_clear_range(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")

        def read_block(start, end):
            block = source.split(f"{start}:", 1)[1].split(f"{end}:", 1)[0]
            return bytes(
                int(value, 16) for value in re.findall(r"\$([0-9a-fA-F]{2})", block)
            )

        trampoline = read_block("reset_hook_code", "reset_hook_code_end")
        payload = read_block("reset_payload_code", "reset_payload_code_end")
        self.assertEqual(len(trampoline), 13)
        self.assertEqual(trampoline[:2], bytes((0xCD, 0x25)))
        self.assertIn(bytes((0xF5, 0xC2, 0xFA, 0xD4, 0x80)), trampoline)
        patch = source.split("patch_track_hooks:", 1)[1].split(
            "patch_track_hooks_done:", 1
        )[0]
        self.assertIn("lda APU_RAM+$f1\n    and #$07\n    sta APU_RAM+$fafc", patch)
        self.assertEqual(trampoline[-3:], bytes((0x5F, 0x80, 0x00)))
        self.assertEqual(len(payload), 38)
        self.assertEqual(payload[12:14], bytes((0xAB, 0x88)))
        self.assertEqual(payload[27:29], bytes((0xAB, 0x97)))
        self.assertIn(bytes((0x8F, 0x80, 0xF1, 0x5F, 0xC0, 0xFF)), payload)

    def test_extracts_fixed_sections_and_cpu_state(self):
        image = parse_spc(make_spc())
        self.assertEqual((image.pc, image.a, image.x, image.y), (0x028E, 0xD1, 0xAF, 1))
        self.assertEqual((image.psw, image.sp), (0x81, 0xFF))
        self.assertEqual(len(image.ram), RAM_SIZE)
        self.assertEqual(len(image.dsp), DSP_SIZE)
        self.assertEqual(len(image.reserved), RESERVED_SIZE)
        self.assertEqual(HEADER_SIZE + len(image.ram) + len(image.dsp) + len(image.reserved),
                         STANDARD_SIZE)

    def test_ignores_opaque_trailing_data(self):
        image = parse_spc(make_spc(b"vendor extension"))
        self.assertEqual(image.trailing, b"vendor extension")
        self.assertIsNone(image.xid6_payload_size)

    def test_extracts_id666_text_and_ignores_empty_fields(self):
        image = parse_spc(
            make_spc(metadata=("Song Name", "Game Name", "Artist Name"))
        )
        self.assertEqual(image.song_title, "Song Name")
        self.assertEqual(image.game_title, "Game Name")
        self.assertEqual(image.artist, "Artist Name")
        self.assertIsNone(parse_spc(make_spc()).song_title)

    def test_detects_compatible_apu_control_driver(self):
        spc = bytearray(make_spc())
        ram_start = HEADER_SIZE
        spc[ram_start + 0x0279 : ram_start + 0x027C] = b"\x3f\xaf\x0c"
        spc[ram_start + 0x027C : ram_start + 0x0280] = b"\xeb\xfd\xf0\xf9"
        spc[ram_start + 0x0CAF : ram_start + 0x0CB1] = b"\xf8\xf4"
        spc[ram_start + 0x0FF9 : ram_start + 0x100F] = (
            b"\xc8\xf0\xb0\x04\xc8\x90\xb0\x0d\x7d\x28\x1f\x1c"
            b"\xfd\xf6\xb3\x14\x2d\xf6\xb2\x14\x2d\x6f"
        )
        spc[ram_start + 0x14BA : ram_start + 0x14BE] = b"\xdd\x12\xdd\x12"
        spc[ram_start + 0x14D2 : ram_start + 0x14D4] = b"\x2c\x11"
        spc[ram_start + 0x1329 : ram_start + 0x132C] = b"\x8f\x03\xf1"
        self.assertTrue(supports_control_hooks(bytes(spc)))
        spc[ram_start + 0xFA00 : ram_start + 0xFAF7] = (
            b"\x00" * 128 + b"\xff" * (0xF7 - 128)
        )
        self.assertTrue(supports_control_hooks(bytes(spc)))
        spc[ram_start + 0x14BC] = 0x34
        self.assertFalse(supports_control_hooks(bytes(spc)))
        spc[ram_start + 0x14BC] = 0xdd
        spc[ram_start + 0xFA00] = 1
        self.assertFalse(supports_control_hooks(bytes(spc)))
        spc[ram_start + 0xFA00] = 0
        spc[ram_start + 0xFAF6] = 1
        self.assertFalse(supports_control_hooks(bytes(spc)))
        spc[ram_start + 0xFAF6] = 0
        dsp_start = HEADER_SIZE + RAM_SIZE
        spc[dsp_start + 0x6D] = 0xFA
        spc[dsp_start + 0x7D] = 1
        self.assertFalse(supports_control_hooks(bytes(spc)))
        spc[dsp_start + 0x6D] = 0xF8
        spc[dsp_start + 0x7D] = 4
        self.assertFalse(supports_control_hooks(bytes(spc)))

    def test_checks_xid6_length_and_ignores_payload(self):
        image = parse_spc(make_spc(b"xid6" + (3).to_bytes(4, "little") + b"abc"))
        self.assertEqual(image.xid6_payload_size, 3)
        with self.assertRaisesRegex(SPCFormatError, "declares 4 payload bytes"):
            parse_spc(make_spc(b"xid6" + (4).to_bytes(4, "little") + b"abc"))

    def test_rejects_short_or_unknown_files(self):
        with self.assertRaises(SPCFormatError):
            parse_spc(b"")
        with self.assertRaisesRegex(SPCFormatError, "signature"):
            parse_spc(bytes(STANDARD_SIZE))
        with self.assertRaisesRegex(SPCFormatError, "at least"):
            parse_spc(make_spc()[: STANDARD_SIZE - 1])


class PortalAssetTests(unittest.TestCase):
    def test_generated_art_fits_mode5_vram_and_has_dark_cycling_palette(self):
        tiles, tilemap, palette = make_portal_assets()
        pair_count = len(tiles) // 64

        self.assertGreater(pair_count, 0)
        self.assertLessEqual(pair_count, 512)
        self.assertEqual(len(tiles) % 64, 0)
        self.assertEqual(len(tilemap), 32 * 32 * 2)
        self.assertEqual(len(palette), 4 * 32 * 16 * 2)
        fade_palette = make_portal_fade_palette(palette)
        self.assertEqual(len(fade_palette), 9 * 16 * 2)
        self.assertEqual(fade_palette[:32], bytes(32))
        self.assertEqual(fade_palette[-32:], palette[8 * 32 : 9 * 32])
        for offset in range(0, len(tilemap), 2):
            entry = int.from_bytes(tilemap[offset : offset + 2], "little")
            tile_index = entry & 0x03ff
            self.assertEqual(entry & 0x3c00, 0x0400)
            self.assertEqual(tile_index & 1, 0)
            self.assertLess(tile_index, pair_count * 2)

        for offset in range(0, len(palette), 2):
            color = int.from_bytes(palette[offset : offset + 2], "little")
            self.assertLessEqual(color & 0x1f, 7)
            self.assertLessEqual((color >> 5) & 0x1f, 7)
            self.assertLessEqual((color >> 10) & 0x1f, 7)
        self.assertNotEqual(palette[:32], palette[32:64])
        pattern_size = 32 * 16 * 2
        self.assertEqual(
            len({palette[index : index + pattern_size] for index in range(0, len(palette), pattern_size)}),
            4,
        )

    def test_dpad_controls_cycle_patterns_and_randomize_scroll(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        controls = source.split("handle_portal_controls:", 1)[1].split(
            "send_apu_command:", 1
        )[0]

        self.assertIn("PORTAL_PATTERN_COUNT = 4", source)
        self.assertIn("PORTAL_PALETTE_SPEED_DIVISOR = 12", source)
        self.assertIn("PORTAL_SCROLL_SPEED_DIVISOR = 4", source)
        self.assertIn("cmp #PORTAL_PALETTE_SPEED_DIVISOR", source)
        self.assertIn("cmp #PORTAL_SCROLL_SPEED_DIVISOR", source)
        self.assertIn("jsr generate_portal_shape", controls)
        self.assertIn("and #$0040", controls)
        self.assertIn("and #$0200", controls)
        self.assertIn("sta PORTAL_PATTERN", controls)
        self.assertIn("and #$0100", controls)
        self.assertIn("lda PORTAL_RANDOM\n    lsr", controls)
        self.assertIn("eor #$b8", controls)
        self.assertIn("sta PORTAL_DIRECTION", controls)
        for loop in ("menu_loop:", "playing_loop:", "active_browser_loop:"):
            body = source.split(loop, 1)[1].split("\n", 1)[1]
            self.assertIn("jsr handle_portal_controls", body.split("jmp ", 1)[0])

    def test_browser_layout_reserves_heading_gap_and_right_aligns_controls(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        menu = source.split("draw_menu:", 1)[1].split("reserve_cursor_tiles:", 1)[0]

        self.assertIn("MENU_TRACK_ROW_START = 5", source)
        self.assertIn("lda #$03\n    sta UI_ROW\n    lda #$00\n    sta UI_COL", menu)
        self.assertIn("lda #$18\n    sta UI_ROW\n    lda #$18\n    sta UI_COL", menu)
        self.assertIn("lda #$19\n    sta UI_ROW\n    lda #$17\n    sta UI_COL", menu)
        self.assertIn("lda #$1a\n    sta UI_ROW\n    lda #$15\n    sta UI_COL", menu)
        self.assertIn("jsr draw_portal_control_prompt", menu)
        prompt = source.split("draw_portal_control_prompt:", 1)[1].split(
            "reserve_cursor_tiles:", 1
        )[0]
        self.assertIn("lda #$1b\n    sta UI_ROW\n    lda #$13\n    sta UI_COL", prompt)
        playing = source.split("draw_playing:", 1)[1].split(
            "draw_track_switch_unavailable:", 1
        )[0]
        self.assertIn("jsr draw_portal_control_prompt", playing)
        self.assertIn("lda #$01\n    sta UI_COL", source)
        self.assertIn("ldx #$0400", source)

    def test_splash_is_visible_immediately_and_times_out_without_input(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        splash_video = source.split("init_splash_video:", 1)[1].split(
            "init_video:", 1
        )[0]
        splash = source.split("draw_splash:", 1)[1].split(
            "wait_splash_frame:", 1
        )[0]
        splash_frame = source.split("wait_splash_frame:", 1)[1].split(
            "wait_controller:", 1
        )[0]
        reset = source.split("reset:", 1)[1].split("menu_loop:", 1)[0]
        fade = source.split("fade_in_portal:", 1)[1].split(
            "draw_splash:", 1
        )[0]

        self.assertIn("lda #$03\n    sta $2105", splash_video)
        self.assertIn("lda #$38\n    sta $2107", splash_video)
        self.assertIn("lda #$38\n    sta $2117", splash_video)
        self.assertIn("jsr upload_splash_tiles", splash_video)
        self.assertIn("jsr upload_splash_map", splash_video)
        self.assertIn("jsr upload_splash_palette", splash_video)
        self.assertIn("lda #$0f\n    sta $2100\n    ldx #$00b4", splash)
        self.assertNotIn("jsr clear_screen", splash)
        self.assertNotIn("jsr animate_portal", splash_frame)
        self.assertIn(
            "jsr init_splash_video\n    jsr draw_splash\n    jsr init_video",
            reset,
        )
        self.assertIn("jsr draw_menu\n    jsr fade_in_portal", reset)
        self.assertIn(
            "lda PORTAL_FADE_STEP\n    ina\n    sta PORTAL_FADE_STEP", fade
        )
        self.assertIn("jsr animate_portal", fade)
        self.assertIn("lda #$00\n    sta PORTAL_FADE_ACTIVE", fade)
        self.assertIn("sta PAD_CURRENT", reset)


class RomPackagingTests(unittest.TestCase):
    def test_generated_menu_tables_use_slot_banks_and_ascii_titles(self):
        banks, titles, games, artists, hooks = make_track_tables(
            [
                ("first_track", make_spc(metadata=("Song One", "Game One", "Artist One"))),
                ("Second Track!", make_spc()),
            ]
        )
        self.assertEqual(banks, "$c1, $c3")
        self.assertEqual(len(titles.splitlines()), 2)
        self.assertIn("$53, $6f, $6e, $67, $20", titles.splitlines()[0])
        self.assertIn("$47, $61, $6d, $65", games.splitlines()[0])
        self.assertIn("$41, $72, $74, $69", artists.splitlines()[0])
        self.assertIn("$53, $65, $63, $6f, $6e", titles.splitlines()[1])
        self.assertIn("$4e, $2f, $41", games.splitlines()[1])
        self.assertEqual(len(titles.splitlines()[0].split(", ")), 45)
        self.assertEqual(hooks, "$00, $00")
        self.assertEqual(len(make_font()), 96 * 16)

    def test_font_glyph_rows_use_the_low_plane_of_each_vram_word(self):
        font = make_font()
        glyph_a = font[(ord("A") - 0x20) * 16 : (ord("A") - 0x20 + 1) * 16]
        glyph_lower_a = font[(ord("a") - 0x20) * 16 : (ord("a") - 0x20 + 1) * 16]
        glyph_plus = font[(ord("+") - 0x20) * 16 : (ord("+") - 0x20 + 1) * 16]
        self.assertEqual(len(font), 96 * 16)
        self.assertEqual(glyph_a[0:4], bytes((0x38, 0, 0x44, 0)))
        self.assertEqual(glyph_a[1::2], bytes(8))
        self.assertNotEqual(glyph_lower_a, glyph_a)
        self.assertNotEqual(glyph_lower_a, bytes(16))
        self.assertNotEqual(glyph_plus, bytes(16))

    def test_splash_asset_bundle_fits_mode3_and_has_consistent_addresses(self):
        root = Path(__file__).resolve().parents[1]
        tiles = (root / "assets" / "splash_logo_tiles.bin").read_bytes()
        tilemap = (root / "assets" / "splash_logo_map.bin").read_bytes()
        palette = (root / "assets" / "splash_logo_palette.bin").read_bytes()
        payload, constants = make_splash_constants(11, tiles, tilemap, palette)

        self.assertEqual(len(tiles) % 64, 0)
        self.assertLessEqual(len(tiles) // 64, 448)
        self.assertEqual(len(tilemap), 0x800)
        self.assertEqual(len(palette), 512)
        self.assertEqual(payload, tiles + tilemap + palette)
        self.assertIn("splash_asset_bank = $d7", constants)
        self.assertIn("splash_map_addr = $5dc0", constants)
        self.assertIn("splash_palette_addr = $65c0", constants)
        self.assertEqual(tiles[:64], bytes(64))
        self.assertNotEqual(any(tiles[64:]), False)
        self.assertNotEqual(any(palette), False)

    def test_controller_info_is_monochrome_and_reveals_in_small_stages(self):
        tiles, tilemap, palette, reveal_count = make_controller_info_assets()

        self.assertEqual(len(tilemap), 0x800)
        self.assertEqual(len(palette), 512)
        self.assertLessEqual(len(tiles) // 64, 896)
        self.assertGreater(reveal_count, 30)
        self.assertLessEqual(reveal_count, 255)
        self.assertNotEqual(any(tiles), False)
        self.assertEqual(palette, bytes(512))
        for offset in range(0, len(tilemap), 2):
            self.assertLess(
                int.from_bytes(tilemap[offset : offset + 2], "little"),
                len(tiles) // 64,
            )

    def test_controller_info_uses_mode3_and_has_modifier_shortcuts(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        info_video = source.split("init_info_video:", 1)[1].split(
            "upload_info_tiles:", 1
        )[0]
        info_loop = source.split("show_controller_info:", 1)[1].split(
            "restore_ui_after_info:", 1
        )[0]
        controls = source.split("handle_portal_controls:", 1)[1].split(
            "is_info_combo_pressed:", 1
        )[0]

        self.assertIn("lda #$70\n    sta $2107", info_video)
        self.assertIn("lda #$70\n    sta $2117", info_video)
        self.assertIn("cmp #info_reveal_count", info_loop)
        self.assertIn("sta $2121", info_loop)
        self.assertIn("and #$8000", info_loop)
        self.assertIn("lda PAD_CURRENT\n    and #$2040", source)
        self.assertIn("and #$0800", controls)
        self.assertIn("and #$0040", controls)

    def test_portal_shape_maps_change_the_texture_mapping(self):
        base_map = make_portal_assets()[1]
        variants = make_portal_shape_maps(base_map)

        self.assertEqual(len(variants), 3 * 0x800)
        maps = [variants[index : index + 0x800] for index in range(0, len(variants), 0x800)]
        self.assertEqual(len(set(maps)), 3)
        self.assertTrue(all(variant != base_map for variant in maps))
        for variant in maps:
            for offset in range(0, len(variant), 2):
                entry = int.from_bytes(variant[offset : offset + 2], "little")
                self.assertEqual(entry & 0x03ff & 1, 0)
                self.assertEqual(entry & 0x0400, 0x0400)

    def test_runtime_graphics_fit_one_hirom_bank(self):
        splash_tiles = (Path(__file__).resolve().parents[1] / "assets" / "splash_logo_tiles.bin").read_bytes()
        splash_map = (Path(__file__).resolve().parents[1] / "assets" / "splash_logo_map.bin").read_bytes()
        splash_palette = (Path(__file__).resolve().parents[1] / "assets" / "splash_logo_palette.bin").read_bytes()
        info_tiles, info_map, info_palette, reveal_count = make_controller_info_assets()
        shape_maps = make_portal_shape_maps(make_portal_assets()[1])
        payload, constants = make_runtime_graphics_bundle(
            11,
            splash_tiles,
            splash_map,
            splash_palette,
            info_tiles,
            info_map,
            info_palette,
            shape_maps,
            reveal_count,
        )

        self.assertLessEqual(len(payload), 0x10000)
        self.assertIn("splash_asset_bank = $d7", constants)
        self.assertIn("info_map_size = $0800", constants)
        self.assertIn("portal_shape_map_count = $03", constants)
        self.assertIn(f"info_reveal_count = ${reveal_count:02x}", constants)

    def test_video_uses_mode5_text_over_palette_animated_bg1_art(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        init = source.split("init_video:", 1)[1].split("clear_screen:", 1)[0]
        clear = source.split("clear_screen:", 1)[1].split("upload_portal_tiles:", 1)[0]
        animation = source.split("animate_portal:", 1)[1].split(
            "draw_splash:", 1
        )[0]

        self.assertIn("lda #$05\n    sta $2105", init)
        self.assertIn("lda #$20\n    sta $2108", init)
        self.assertIn("lda #$24\n    sta $2107", init)
        self.assertIn("lda #$03\n    sta $210b", init)
        self.assertIn("lda #$02\n    sta $212c\n    lda #$03\n    sta $212d", init)
        self.assertIn("jsr upload_portal_tiles", init)
        self.assertIn("jsr upload_portal_map", init)
        self.assertIn("jsr upload_portal_palette", init)
        self.assertIn("jsr upload_portal_fade_palette", animation)
        self.assertIn("sta $210d", animation)
        self.assertIn("sta $210e", animation)
        self.assertIn("ldx #$0400", clear)
        self.assertIn(
            "ldx #$0400\n    sep #$20\n    .as\nclear_screen_loop:", clear
        )

    def test_text_parser_pairs_glyphs_for_mode5_tile_cells(self):
        assembly = Path(__file__).resolve().parents[1] / "asm" / "player.s"
        source = assembly.read_text(encoding="ascii")
        parser = source.split("draw_text_parser:", 1)[1].split(
            "draw_text_pair:", 1
        )[0]
        map_writer = source.split("set_tilemap_address:", 1)[1].split(
            "draw_text:", 1
        )[0]
        pair_writer = source.split("draw_text_pair:", 1)[1].split(
            "draw_playing:", 1
        )[0]
        menu_change = source.split("menu_changed:", 1)[1].split(
            "play_selected:", 1
        )[0]

        self.assertIn("TEXT_SCREEN_WIDTH_PIXELS = 512", source)
        self.assertIn("TEXT_SCREEN_HEIGHT_PIXELS = 224", source)
        self.assertIn("TEXT_GLYPH_WIDTH_PIXELS = 8", source)
        self.assertIn("TEXT_GLYPH_HEIGHT_PIXELS = 8", source)
        self.assertIn(
            "TEXT_MAP_COLUMNS = TEXT_SCREEN_WIDTH_PIXELS/(TEXT_GLYPH_WIDTH_PIXELS*2)",
            source,
        )
        self.assertIn(
            "TEXT_MAP_ROWS = TEXT_SCREEN_HEIGHT_PIXELS/TEXT_GLYPH_HEIGHT_PIXELS",
            source,
        )
        self.assertIn(
            "TEXT_CHARS_PER_LINE = TEXT_MAP_COLUMNS*2",
            source,
        )
        self.assertIn("TEXT_PAIR_CAPACITY = 384", source)
        self.assertIn(
            "TEXT_TITLE_COLUMN = ((TEXT_SCREEN_WIDTH_PIXELS-(15*TEXT_GLYPH_WIDTH_PIXELS))/2)/(TEXT_GLYPH_WIDTH_PIXELS*2)",
            source,
        )
        self.assertEqual(512 // 8, 64)
        self.assertEqual((512 - 15 * 8) // (2 * 16), 12)
        self.assertIn("cmp #TEXT_MAP_COLUMNS", parser)
        self.assertIn("cmp #TEXT_MAP_ROWS", parser)
        self.assertIn("cmp #$0a", parser)
        self.assertEqual(map_writer.count("    asl\n"), 5)
        self.assertIn("jsr draw_text_pair", parser)
        self.assertIn("cmp #TEXT_PAIR_CAPACITY", pair_writer)
        self.assertIn("sta TEXT_LAYOUT_FULL", pair_writer)
        self.assertIn("adc #$0010", pair_writer)
        self.assertIn("adc #$0100", pair_writer)
        self.assertIn("sbc #$0020", pair_writer)
        self.assertIn("jsr draw_menu", menu_change)
        self.assertNotIn("jsr draw_track_list", menu_change)

        self.assertEqual(512 // (8 * 2), 32)
        self.assertEqual((512 // (8 * 2)) * 2, 64)
        self.assertEqual(224 // 8, 28)
        self.assertLessEqual(4 * 16 + 44 * 8, 512)
        self.assertLessEqual(7 * 16 + 44 * 8, 512)
        tile_address = lambda row, column: 0x2000 + row * 32 + column
        self.assertEqual(tile_address(0, 0), 0x2000)
        self.assertEqual(tile_address(0, 31), 0x201F)
        self.assertEqual(tile_address(1, 0), 0x2020)
        self.assertEqual(tile_address(27, 31), 0x237F)

    def test_packs_multiple_untouched_snapshots_in_hirom_slots(self):
        source = make_spc(b"xid6" + (3).to_bytes(4, "little") + b"abc")
        second = make_spc(b"second track")
        base = bytearray(BASE_SIZE)
        title = b"SNES SPC PLAYLIST    "
        base[HEADER_OFFSET - CODE_OFFSET : HEADER_OFFSET - CODE_OFFSET + len(title)] = title
        base[HEADER_OFFSET - CODE_OFFSET + 0x15 : HEADER_OFFSET - CODE_OFFSET + 0x1C] = bytes(
            (0x21, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00)
        )
        base[0xFFFC - CODE_OFFSET : 0xFFFE - CODE_OFFSET] = b"\x00\x80"
        rom = pack_rom(bytes(base), [("alpha", source), ("beta", second)])

        self.assertEqual(len(rom), MIN_ROM_SIZE * 2)
        self.assertEqual(rom[ASSET_OFFSET : ASSET_OFFSET + len(source)], source)
        second_offset = ASSET_OFFSET + TRACK_SLOT_SIZE
        self.assertEqual(rom[second_offset : second_offset + len(second)], second)
        self.assertEqual(rom[HEADER_OFFSET : HEADER_OFFSET + 21], title)
        self.assertEqual(rom[HEADER_OFFSET + 0x17], 9)
        self.assertEqual(rom[0xFFFC:0xFFFE], b"\x00\x80")
        complement = int.from_bytes(rom[0xFFDC:0xFFDE], "little")
        checksum = int.from_bytes(rom[0xFFDE:0xFFE0], "little")
        self.assertEqual(complement ^ checksum, 0xFFFF)
        self.assertEqual(sum(rom) & 0xFFFF, checksum)

    def test_packs_splash_assets_after_the_last_track_slot(self):
        source = make_spc()
        base = bytearray(BASE_SIZE)
        title = b"SNES SPC PLAYLIST    "
        base[HEADER_OFFSET - CODE_OFFSET : HEADER_OFFSET - CODE_OFFSET + len(title)] = title
        base[HEADER_OFFSET - CODE_OFFSET + 0x15 : HEADER_OFFSET - CODE_OFFSET + 0x1C] = bytes(
            (0x21, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00)
        )
        base[0xFFFC - CODE_OFFSET : 0xFFFE - CODE_OFFSET] = b"\x00\x80"
        splash = b"logo assets"
        rom = pack_rom(bytes(base), [("track", source)], splash)
        splash_offset = ASSET_OFFSET + TRACK_SLOT_SIZE

        self.assertEqual(rom[splash_offset : splash_offset + len(splash)], splash)
        self.assertEqual(rom[splash_offset + len(splash)], 0)

    def test_rejects_invalid_assembler_image_or_spc(self):
        with self.assertRaisesRegex(ValueError, "assembler output"):
            pack_rom(b"", [("broken", make_spc())])
        with self.assertRaises(SPCFormatError):
            pack_rom(bytes(BASE_SIZE), [("broken", b"not an SPC")])
        with self.assertRaisesRegex(ValueError, "one HiROM bank"):
            pack_rom(bytes(BASE_SIZE), [("valid", make_spc())], bytes(0x10001))


if __name__ == "__main__":
    unittest.main()
