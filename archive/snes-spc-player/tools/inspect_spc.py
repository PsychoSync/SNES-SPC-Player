#!/usr/bin/env python3
"""Inspect standard SPC v0.30 snapshot sections and ID666 text metadata."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path

SIGNATURE = b"SNES-SPC700 Sound File Data v0.30"
HEADER_SIZE = 0x100
RAM_SIZE = 0x10000
DSP_SIZE = 0x80
RESERVED_SIZE = 0x80
STANDARD_SIZE = HEADER_SIZE + RAM_SIZE + DSP_SIZE + RESERVED_SIZE
ID666_TAG_OFFSET = 0x23
ID666_TITLE = (0x2E, 32)
ID666_GAME_TITLE = (0x4E, 32)
ID666_DUMPER = (0x6E, 16)
ID666_COMMENT = (0x7E, 32)
ID666_DATE = (0x9E, 11)
ID666_LENGTH = (0xA9, 3)
ID666_ARTIST = (0xB1, 32)


class SPCFormatError(ValueError):
    """Raised when an SPC file cannot safely be parsed."""


@dataclass(frozen=True)
class SPCImage:
    pc: int
    a: int
    x: int
    y: int
    psw: int
    sp: int
    ram: bytes
    dsp: bytes
    reserved: bytes
    trailing: bytes
    xid6_payload_size: int | None
    song_title: str | None
    game_title: str | None
    artist: str | None
    dumper: str | None = None
    comment: str | None = None
    date: str | None = None
    length_seconds: int | None = None


def _read_id666_text(data: bytes, start: int, size: int) -> str | None:
    raw = data[start : start + size].split(b"\0", 1)[0]
    text = raw.decode("latin-1").strip()
    return text or None


def _read_id666_length(data: bytes) -> int | None:
    """Return the song length in seconds, or None if absent or unreadable.

    The text ID666 form stores ASCII decimal digits; the binary form stores a
    little-endian 16-bit count at the same offset.
    """
    field = data[ID666_LENGTH[0] : ID666_LENGTH[0] + ID666_LENGTH[1]]
    digits = field.split(b"\0", 1)[0].strip(b" ")
    if digits and digits.isdigit():
        return int(digits)
    if field[:2] != b"\0\0" and not all(0x30 <= b <= 0x39 or b in (0, 0x20) for b in field):
        value = int.from_bytes(field[:2], "little")
        return value or None
    return None


def parse_spc(data: bytes) -> SPCImage:
    if len(data) < HEADER_SIZE:
        raise SPCFormatError(f"file is shorter than the {HEADER_SIZE}-byte header")
    if not data.startswith(SIGNATURE):
        raise SPCFormatError("unrecognized SPC signature (expected v0.30)")
    if len(data) < STANDARD_SIZE:
        raise SPCFormatError(
            f"file is {len(data)} bytes; at least {STANDARD_SIZE} bytes "
            "are required for the standard RAM and DSP sections"
        )

    trailing = data[STANDARD_SIZE:]
    xid6_payload_size = None
    if trailing.startswith(b"xid6"):
        if len(trailing) < 8:
            raise SPCFormatError("truncated xid6 extension header")
        xid6_payload_size = int.from_bytes(trailing[4:8], "little")
        available = len(trailing) - 8
        if xid6_payload_size > available:
            raise SPCFormatError(
                f"xid6 declares {xid6_payload_size} payload bytes, "
                f"but only {available} are present"
            )

    has_id666_tag = data[ID666_TAG_OFFSET] == 0x1A
    return SPCImage(
        pc=int.from_bytes(data[0x25:0x27], "little"),
        a=data[0x27],
        x=data[0x28],
        y=data[0x29],
        psw=data[0x2A],
        sp=data[0x2B],
        ram=data[HEADER_SIZE : HEADER_SIZE + RAM_SIZE],
        dsp=data[HEADER_SIZE + RAM_SIZE : HEADER_SIZE + RAM_SIZE + DSP_SIZE],
        reserved=data[
            HEADER_SIZE + RAM_SIZE + DSP_SIZE : STANDARD_SIZE
        ],
        trailing=trailing,
        xid6_payload_size=xid6_payload_size,
        song_title=_read_id666_text(data, *ID666_TITLE) if has_id666_tag else None,
        game_title=_read_id666_text(data, *ID666_GAME_TITLE) if has_id666_tag else None,
        artist=_read_id666_text(data, *ID666_ARTIST) if has_id666_tag else None,
        dumper=_read_id666_text(data, *ID666_DUMPER) if has_id666_tag else None,
        comment=_read_id666_text(data, *ID666_COMMENT) if has_id666_tag else None,
        date=_read_id666_text(data, *ID666_DATE) if has_id666_tag else None,
        length_seconds=_read_id666_length(data) if has_id666_tag else None,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spc", type=Path, help="SPC v0.30 file to inspect")
    args = parser.parse_args()

    try:
        image = parse_spc(args.spc.read_bytes())
    except (OSError, SPCFormatError) as exc:
        parser.error(str(exc))

    print(f"File: {args.spc}")
    print(f"CPU:  PC=${image.pc:04X} A=${image.a:02X} X=${image.x:02X} "
          f"Y=${image.y:02X} PSW=${image.psw:02X} SP=${image.sp:02X}")
    print(f"Sections: RAM={len(image.ram)} bytes, DSP={len(image.dsp)} bytes, "
          f"reserved={len(image.reserved)} bytes")
    print(f"Trailing data: {len(image.trailing)} bytes (ignored)")
    print(f"ID666 title: {image.song_title or '(not tagged)'}")
    print(f"ID666 game: {image.game_title or '(not tagged)'}")
    print(f"ID666 artist: {image.artist or '(not tagged)'}")
    if image.xid6_payload_size is not None:
        print(f"xid6 declared payload: {image.xid6_payload_size} bytes (length valid)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
