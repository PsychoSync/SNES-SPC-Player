"""Checks the bars that tests/mesen/spectrum_bars.lua reads back from Mesen against the spectrum
timeline stored in the ROM for song 0.

Usage: python3 tests/mesen/check_spectrum_bars.py ROM.sfc MESEN_LOG.txt [SONG_INDEX]
Exit code 0 when every logged band target matches the timeline entry the engine used.
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

import build_rom as br  # noqa: E402
import spc_timeline  # noqa: E402

BANDS = 29
TIMELINE_ENTRY = spc_timeline.ENTRY_BYTES


def band_voice(band: int) -> int:
    """Same table as BAND_VOICE in asm/ocp_spec.s."""
    return band * 8 // BANDS


def file_offset(cpu: int) -> int:
    bank, addr = cpu >> 16, cpu & 0xFFFF
    return ((bank - 0xC0) << 16 | addr) if bank >= 0xC0 else (bank << 16 | addr)


def expected_targets(timeline: bytes, idx: int, kind: int = 0, att: int = 0) -> tuple[list[int], list[int]]:
    """Band targets (TGT_L = TGT_R) the engine must set for timeline entry idx."""
    stride = spc_timeline.SPECTRUM_BYTES if kind == 1 else TIMELINE_ENTRY
    entries = len(timeline) // stride
    if idx >= entries:
        return [0] * BANDS, [0] * BANDS
    entry = timeline[idx * stride:(idx + 1) * stride]
    if kind == 1:
        return ([max(0, spc_timeline.SPECTRUM_STEPS[v >> 4] - att) for v in entry],
                [max(0, spc_timeline.SPECTRUM_STEPS[v & 15] - att) for v in entry])
    levels = []
    for byte in entry:
        levels += [byte >> 4, byte & 0x0F]
    target = [levels[band_voice(b)] * 2 for b in range(BANDS)]
    return target, target


def main() -> int:
    rom = Path(sys.argv[1]).read_bytes()
    song = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    rec = br.REC_BASE + br.REC_SIZE * song
    ptr = int.from_bytes(rom[rec + br.REC_SPEC_OFFSET:rec + br.REC_SPEC_OFFSET + 3], "little")
    count = int.from_bytes(rom[rec + br.REC_SPEC_N_OFFSET:rec + br.REC_SPEC_N_OFFSET + 2], "little")
    if not ptr or not count:
        print("CHECK_FAIL song has no timeline")
        return 1
    start = file_offset(ptr)
    kind = rom[rec + br.REC_SPEC_KIND_OFFSET]
    stride = spc_timeline.SPECTRUM_BYTES if kind == 1 else TIMELINE_ENTRY
    timeline = rom[start:start + count * stride]

    checked = bad = skipped = 0
    last_idx = -1
    for line in Path(sys.argv[2]).read_text().splitlines():
        if not line.startswith("TL frame="):
            continue
        fields = dict(part.split("=", 1) for part in line.split()[1:] if "=" in part)
        frame, idx = int(fields["frame"]), int(fields["idx"])
        if frame < 2:
            # Before the first bar update of this song the registers still hold the previous song's values.
            skipped += 1
            continue
        values = line.split("L=")[1].split(" R=")
        left = [int(v) for v in values[0].split(",")]
        right = [int(v) for v in values[1].split(",")]
        want_l, want_r = expected_targets(timeline, idx, kind, int(fields.get("att", 0)))
        checked += 1
        if left != want_l or right != want_r:
            bad += 1
            if bad <= 3:
                print(f"CHECK_MISMATCH idx={idx} want L={want_l[:6]} R={want_r[:6]} got L={left[:6]} R={right[:6]}")
        if idx not in (frame // 4, max(frame - 2, 0) // 4, max(frame - 1, 0) // 4) and frame > 2:
            print(f"CHECK_INDEX frame={frame} idx={idx}")
        last_idx = max(last_idx, idx)
    if checked == 0:
        print("CHECK_FAIL no bar readings in the log")
        return 1
    print(f"checked {checked} readings ({skipped} at song start skipped), {bad} mismatches, last entry {last_idx} of {count}")
    if bad:
        print("CHECK_FAIL bars do not follow the timeline")
        return 1
    print("CHECK_PASS bars follow the ROM timeline")
    return 0


if __name__ == "__main__":
    sys.exit(main())
