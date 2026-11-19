"""Build-time spectrum timelines rendered locally with snes_spc.

Legacy build() packs eight ENVX levels into four bytes per entry. OCP build_spectrum()
instead measures 29 independent stereo PCM FFT bands, one L/R nibble pair per byte.
Both use nominal 60 Hz timing, four frames per entry. The 65816 reads these ROM tables;
it does not have direct access to the S-DSP audio stream.
"""

from __future__ import annotations

import spc_accurate
import hashlib
import os
import uuid
from pathlib import Path
import spc_bands

TIMELINE_FRAMES = 4                               # NMI frames per entry (60 Hz / 4 = 15 entries a second)
ENTRY_BYTES = 4
MAX_SECS = 300                                    # recorded window only; playback is not truncated
VOICES = 8
ENVX_REG = 8                                      # per-voice register offset of ENVX
DSP_OFFSET = 0x10100                              # DSP registers inside spc_accurate.state()
SPECTRUM_BYTES = spc_bands.BANDS
SPECTRUM_STEPS = tuple(round(level * 36 / 15) for level in range(16))
SPECTRUM_KIND = 1
SPECTRUM_VERSION = "1"
CACHE = spc_accurate.TOOLS.parent / "build" / "cache"


def build_spectrum(ram: bytes, dsp: bytes, regs: bytes, secs: int) -> bytes:
    """FFT of the rendered dry+echo stereo mix; no synthetic voice duplication."""
    if secs < 1:
        raise ValueError("spectrum duration must be positive")
    entries = min(secs, MAX_SECS) * 60 // TIMELINE_FRAMES
    identity = (ram + dsp + regs + entries.to_bytes(4, "little")
                + repr((spc_bands.EDGES, spc_bands.FULL_SCALE_AMP, spc_bands.RANGE_DB)).encode()
                + b"".join(path.read_bytes() for path in spc_accurate.SOURCES + spc_accurate.HEADERS)
                + Path(__file__).read_bytes() + Path(spc_accurate.__file__).read_bytes()
                + Path(spc_bands.__file__).read_bytes()
                + hashlib.sha256(spc_accurate.ipl_rom()).digest())
    key = hashlib.sha256(identity).hexdigest()
    cache = CACHE / f"{key}.spectrum.v{SPECTRUM_VERSION}"
    if cache.exists():
        result = cache.read_bytes()
        if len(result) == entries * SPECTRUM_BYTES:
            return result
        raise ValueError(f"invalid cached spectrum: {cache}")
    result = bytearray()
    with spc_accurate.Emulator(spc_accurate.file_from_parts(ram, dsp, regs)) as emu:
        for _ in range(entries):
            pcm = b"".join(emu.frame_audio() for _ in range(TIMELINE_FRAMES))
            result.extend(spc_accurate.spectrum(
                pcm, spc_bands.EDGES, spc_bands.FULL_SCALE_AMP, spc_bands.RANGE_DB))
    cache.parent.mkdir(parents=True, exist_ok=True)
    candidate = cache.with_name(f".{cache.name}-{os.getpid()}-{uuid.uuid4().hex}")
    try:
        candidate.write_bytes(result)
        os.replace(candidate, cache)
    finally:
        candidate.unlink(missing_ok=True)
    return bytes(result)


def pack_entry(levels: list[int]) -> bytes:
    """One timeline entry from the 8 voice levels (0..15)."""
    return bytes((levels[2 * j] << 4) | levels[2 * j + 1] for j in range(ENTRY_BYTES))


def build(ram: bytes, dsp: bytes, regs: bytes, secs: int) -> bytes:
    """The timeline for a song whose plain (unhooked) RAM image is `ram`. Empty on failure."""
    entries = min(secs, MAX_SECS) * 60 // TIMELINE_FRAMES
    out = bytearray()
    try:
        with spc_accurate.Emulator(spc_accurate.file_from_parts(ram, dsp, regs)) as emu:
            for k in range(entries):
                if k:
                    for _ in range(TIMELINE_FRAMES):
                        emu.frame()
                dsp_now = emu.state()[DSP_OFFSET:DSP_OFFSET + 128]
                levels = [dsp_now[v * 16 + ENVX_REG] >> 3 for v in range(VOICES)]
                out += pack_entry(levels)
    except ValueError:
        return b""
    return bytes(out)
