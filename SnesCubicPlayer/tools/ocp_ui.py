"""Static UI assets for the experimental 512x224 player.

The screen is a 64x28 grid of 8x8 characters drawn on BG1/BG2 (see
ocp_font.py). This module builds everything that does not depend on the song
list: palettes, the shaded spectrum-bar tiles, and the fixed text rows.
"""

from __future__ import annotations

COLS = 64
ROWS = 28

# Text styles. Each is (foreground, background) as RGB.
S_NORMAL, S_TEAL, S_SEL, S_TITLE, S_BLUE, S_WHITE, S_CYAN, S_DIM = range(8)
STYLE_RGB = (
    ((214, 214, 214), (0, 0, 0)),     # NORMAL: song titles
    ((0, 173, 173), (0, 0, 0)),       # TEAL: playing song, GFX hint
    ((214, 214, 214), (84, 84, 84)),  # SEL: cursor row
    ((0, 0, 0), (0, 173, 173)),       # TITLE: header band
    ((0, 0, 231), (0, 0, 0)),         # BLUE: labels
    ((255, 255, 255), (0, 0, 0)),     # WHITE: values
    ((0, 252, 255), (0, 0, 0)),       # CYAN: ZIP value
    ((84, 84, 84), (0, 0, 0)),        # DIM: separators, graph labels
)
# (BG1 palette, BG2 palette) per style. BG2's 2bpp palette p lives at CGRAM
# 4p..4p+3 and BG1's 4bpp palette q at 16q..16q+15, so BG1 palettes 0 and 1
# overlap BG2 palettes 0..7. Text only uses colours 1 and 2, so the pairs below
# never collide: style 0 shares entries 1,2 and style 1 shares entries 17,18.
STYLE_PALETTES = ((0, 0), (1, 4), (2, 1), (3, 2), (4, 3), (5, 5), (6, 6), (7, 7))

BAR_PALETTE = 2          # BG1 palette holding the gradient (colours 3..15)
BAR_TILE0 = 512          # first BG1 tile used by bars; font owns 0..511
BAR_ROWS = 9
BAR_LINES = BAR_ROWS * 8
GRAD_FLAT_LINES = 24     # the top of the gradient stays cyan
GRAD_STEPS = 11          # colours after the flat top; indices 3..14
RED_INDEX = 15
CAP_STATE = 5

ROW_STATUS0 = 2
ROW_PLAY = 4
ROW_SONGS = 6
ROW_LIST_END = 15
ROW_BARS = 18
VOLUME_BLOCKS = 16
VOLUME_COL = 11


def bgr555(rgb: tuple[int, int, int]) -> int:
    r, g, b = rgb
    return (r >> 3) | ((g >> 3) << 5) | ((b >> 3) << 10)


def gradient_rgb() -> list[tuple[int, int, int]]:
    """Flat cyan top followed by a cyan-to-green ramp, as in the mockup."""
    colours = [(0, 255, 235)]
    for k in range(1, GRAD_STEPS + 1):
        t = k / GRAD_STEPS
        colours.append((round(17 * t), 255, round(235 + (20 - 235) * t)))
    return colours


def gradient_index(line: int) -> int:
    """Palette index (3..14) of a bar line, 0 = top of the bars."""
    if line < GRAD_FLAT_LINES:
        return 3
    return 4 + (line - GRAD_FLAT_LINES) * GRAD_STEPS // (BAR_LINES - GRAD_FLAT_LINES)


def cgram_words() -> list[int]:
    words = [0] * 256
    for style, (q, p) in enumerate(STYLE_PALETTES):
        fg, bg = (bgr555(c) for c in STYLE_RGB[style])
        for base in (16 * q, 4 * p):
            words[base + 1] = fg
            words[base + 2] = bg
    base = 16 * BAR_PALETTE
    for k, rgb in enumerate(gradient_rgb()):
        words[base + 3 + k] = bgr555(rgb)
    words[base + RED_INDEX] = bgr555((255, 0, 0))
    return words


def cgram_bytes() -> bytes:
    return b"".join(w.to_bytes(2, "little") for w in cgram_words())


def style_palette_words() -> tuple[list[int], list[int]]:
    """Tilemap palette bits (palette << 10) for BG1 and BG2, per style."""
    return ([q << 10 for q, _ in STYLE_PALETTES],
            [p << 10 for _, p in STYLE_PALETTES])


def _encode_tile(rows: list[list[int]]) -> bytes:
    """8x8 pixels (values 0..15) to a 32-byte SNES 4bpp tile."""
    out = bytearray(32)
    for y, row in enumerate(rows):
        for plane in range(4):
            byte = 0
            for x, value in enumerate(row):
                byte |= ((value >> plane) & 1) << (7 - x)
            out[(plane >> 1) * 16 + y * 2 + (plane & 1)] = byte
    return bytes(out)


def bar_states(row: int) -> int:
    return 6 if row == 0 else 5


def bar_pair_base(row: int) -> int:
    """First tile pair of a screen row in the bar tile set."""
    return 0 if row == 0 else 36 + 25 * (row - 1)


def bar_tile(row: int, state: int) -> bytes:
    """One 8-pixel-wide bar column for a tile row and fill state.

    States 0..4 fill 0,2,4,6,8 lines from the bottom; state 5 (top row only)
    is a full tile whose first line is the red peak cap.
    """
    fill = 8 if state == CAP_STATE else state * 2
    rows = []
    for j in range(8):
        if j < 8 - fill:
            rows.append([0] * 8)
        elif state == CAP_STATE and j == 0:
            rows.append([RED_INDEX] * 8)
        else:
            rows.append([gradient_index(row * 8 + j)] * 8)
    return _encode_tile(rows)


def build_bar_tiles() -> bytes:
    """BG1 tiles 512..1023: a left/right tile for every (row, left, right) state."""
    data = bytearray(16384)
    for row in range(BAR_ROWS):
        n = bar_states(row)
        for left in range(n):
            for right in range(n):
                pair = bar_pair_base(row) + left * n + right
                offset = pair * 64
                data[offset:offset + 32] = bar_tile(row, left)
                data[offset + 32:offset + 64] = bar_tile(row, right)
    if (bar_pair_base(BAR_ROWS - 1) + 25) * 64 > len(data):
        raise ValueError("spectrum tiles exceed the 8 KB allocation")
    return bytes(data)


def bar_tables() -> tuple[bytes, bytes]:
    """Per-row tilemap word of the first pair, and the state count."""
    words = b"".join(
        ((BAR_TILE0 + 2 * bar_pair_base(r)) | (BAR_PALETTE << 10)).to_bytes(2, "little")
        for r in range(BAR_ROWS))
    return words, bytes(bar_states(r) for r in range(BAR_ROWS))


def bar_multipliers(states: int) -> list[int]:
    """left * states for every left-bar state, so pair = base + table[left] + right."""
    return [left * states for left in range(states)]


def with_ui_glyphs(glyphs: list[bytes]) -> list[bytes]:
    """Font with the volume block (4x6 pixels) in the code reserved for it."""
    glyphs = list(glyphs)
    glyphs[VOLUME_GLYPH] = bytes([0x00, 0x3C, 0x3C, 0x3C, 0x3C, 0x3C, 0x3C, 0x00])
    return glyphs


def _blank_row(style: int) -> tuple[bytearray, bytearray]:
    return bytearray(b" " * COLS), bytearray([style] * COLS)


def _put(row: tuple[bytearray, bytearray], col: int, text: str, style: int) -> None:
    chars, attrs = row
    if col < 0 or col + len(text) > COLS:
        raise ValueError(f"text does not fit: {text!r} at column {col}")
    for i, ch in enumerate(text):
        code = ord(ch)
        if not 1 <= code <= 255:
            raise ValueError(f"unsupported character {ch!r}")
        chars[col + i] = code
        attrs[col + i] = style


LINE_CHAR = chr(196)
DOT_CHAR = chr(250)
VOLUME_GLYPH = 1


def _separator(row, spans, labels) -> None:
    for start, end in spans:
        _put(row, start, LINE_CHAR * (end - start + 1), S_DIM)
    for col, text in labels:
        _put(row, col, text, S_DIM)


LEFT_FADE = ((2, 2), (4, 5), (7, 9), (11, 13))
RIGHT_FADE = ((54, 56), (58, 59), (61, 61))

# Fixed rows, taken from the 512x448 mockup (one tile row = 16 mockup lines).
TEMPLATE_ROWS = (0, 1, 2, 3, 4, 5, 16, 17)


def template_row(row: int) -> tuple[bytes, bytes]:
    r = _blank_row(S_NORMAL)
    if row in (0, 1):
        r = _blank_row(S_TITLE)
        if row == 1:
            _put(r, 2, "Snes SPC Player", S_TITLE)
            _put(r, 43, "(C) 2026 PsychoSync", S_TITLE)
    elif row == 2:
        _put(r, 4, "volume:", S_BLUE)
        _put(r, 28, "skip:", S_BLUE)
        _put(r, 33, "L/R", S_WHITE)
        _put(r, 50, "zip:", S_BLUE)
    elif row == 3:
        _put(r, 4, "shuffle", S_BLUE)
        _put(r, 12, "X", S_WHITE)
        _put(r, 13, ":", S_BLUE)
        _put(r, 24, "add to playlist:", S_BLUE)
        _put(r, 40, "Y", S_WHITE)
        _put(r, 50, "gfx:", S_BLUE)
        _put(r, 54, "X+START", S_TEAL)
    elif row == 4:
        _put(r, 4, "playing:", S_BLUE)
        _put(r, 50, "time:", S_BLUE)
    elif row == 5:
        _separator(r, LEFT_FADE + ((19, 42), (51, 52)) + RIGHT_FADE,
                   ((14, "SONGS"), (43, "PLAYLIST")))
    elif row == 16:
        _separator(r, LEFT_FADE[:3] + ((11, 52),) + RIGHT_FADE, ())
    elif row == 17:
        _put(r, 15, "LEFT", S_DIM)
        _put(r, 44, "RIGHT", S_DIM)
    else:
        raise ValueError(f"row {row} has no template")
    return bytes(r[0]), bytes(r[1])


def template_bytes() -> bytes:
    out = bytearray()
    for row in TEMPLATE_ROWS:
        chars, attrs = template_row(row)
        out += chars + attrs
    return bytes(out)
