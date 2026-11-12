"""Band profiles for the player's live spectrum.

The S-DSP output cannot be read by the SNES, so the player estimates it from
the DSP's live voice state (envelope, pitch, volume, sample number). This
module supplies the static half of that model: for every BRR sample of a song,
the strength of the sample in each of the 29 third-octave bands (edges from
the EQ table the user supplied) when it plays at the native 32 kHz rate.
At run time a voice playing at another pitch simply shifts its profile along
the band axis (3 bands per octave).

Everything is in "steps" of LOG_RANGE_DB / 36 dB, the height of two bar lines,
so the player only adds small integers: a band's level is the profile step
plus the voice's loudness in steps, and the loudest voice wins.

Blob layout (one per song):
    0x000  256 bytes  SRCN -> profile number (0 = no profile, use the generic one)
    0x100  32 bytes per profile: 29 band levels (steps, 36 = a band at FULL_SCALE_AMP,
           0 = silent), one unused byte, the first and the last band that is not 0.
"""

from __future__ import annotations

import cmath
import hashlib
import math
from pathlib import Path

BANDS = 29
SAMPLE_RATE = 32000
FFT_SIZE = 2048
MAX_SAMPLES = 4096          # at most this much of a sample is analysed
PROFILE_SIZE = 32
EXTENT_OFFSET = 30
PROFILE_VERSION = "2"
CACHE_DIR = Path(__file__).resolve().parent.parent / "build" / "cache"

# Band edges in Hz: 22.3 Hz .. 17.96 kHz, 29 bands of one third of an octave.
EDGES = (22.3, 28.1, 35.4, 44.9, 56.1, 70.7, 89.8, 112.2, 140.3, 179.6, 224.5,
         280.6, 353.6, 449.0, 561.2, 707.1, 898.0, 1120.0, 1400.0, 1800.0, 2250.0,
         2810.0, 3540.0, 4490.0, 5610.0, 7070.0, 8980.0, 11220.0, 14030.0, 17960.0)

# Run-time tables.
SHIFT_BIAS = 64
SHIFT_STEP = 32             # pitch units per shift table entry
SHIFT_ENTRIES = 0x4000 // SHIFT_STEP
BAR_STEPS = 36              # a bar is 72 lines, two per step
RANGE_DB = 42.0             # dynamic range of the bars
STEP_DB = RANGE_DB / BAR_STEPS
FULL_SCALE_AMP = 0.25       # band amplitude (1.0 = full-scale sine) that fills a bar


def amp_to_steps(amp: float) -> int:
    """Bar steps (0..BAR_STEPS) of a band amplitude relative to FULL_SCALE_AMP."""
    if amp <= 0:
        return 0
    steps = BAR_STEPS + 20 * math.log10(amp / FULL_SCALE_AMP) / STEP_DB
    return max(0, min(BAR_STEPS, round(steps)))


def _profile_bytes(steps: list[int]) -> bytes:
    used = [b for b, s in enumerate(steps) if s > 0]
    return bytes(steps + [0, used[0], used[-1]])


def generic_profile() -> bytes:
    """Broad, gently falling spectrum for samples without a profile."""
    return _profile_bytes([round(27 - 9 * b / (BANDS - 1)) for b in range(BANDS)])


def shift_table() -> bytes:
    """Band shift (biased by SHIFT_BIAS) for a DSP pitch value, per SHIFT_STEP units."""
    out = bytearray()
    for i in range(SHIFT_ENTRIES):
        pitch = max(i * SHIFT_STEP + SHIFT_STEP / 2, 1)
        shift = round(3 * math.log2(pitch / 4096))
        out.append(max(-SHIFT_BIAS, min(SHIFT_BIAS, shift)) + SHIFT_BIAS)
    return bytes(out)


def attenuation_table() -> bytes:
    """Steps below full level of a value x/255, for x = 0..255 (x = 0 counts as 1)."""
    return bytes(min(255, round(-20 * math.log10(max(x, 1) / 255) / STEP_DB)) for x in range(256))


def decode_brr(ram: bytes, start: int, loop: int) -> list[int]:
    """Decode up to MAX_SAMPLES samples, following the loop point."""
    out: list[int] = []
    p1 = p2 = 0
    pos = start
    while len(out) < MAX_SAMPLES and pos + 9 <= len(ram):
        header = ram[pos]
        rng, filt = header >> 4, (header >> 2) & 3
        for i in range(16):
            byte = ram[pos + 1 + i // 2]
            n = (byte >> 4) if i % 2 == 0 else (byte & 15)
            if n >= 8:
                n -= 16
            s = ((n << rng) >> 1) if rng <= 12 else (-2048 if n < 0 else 0)
            if filt == 1:
                s += p1 + ((-p1) >> 4)
            elif filt == 2:
                s += (p1 << 1) + ((-(p1 * 3)) >> 5) - p2 + (p2 >> 4)
            elif filt == 3:
                s += (p1 << 1) + ((-(p1 * 13)) >> 6) - p2 + ((p2 * 3) >> 4)
            s = max(-32768, min(32767, s))
            s = ((s * 2 + 0x8000) & 0xFFFF) - 0x8000        # 16-bit wrap as on hardware
            s >>= 1
            p2, p1 = p1, s
            out.append(s)
        pos += 9
        if header & 1:
            if not header & 2:
                break
            pos = loop
    return out


def fft(x: list[complex]) -> list[complex]:
    n = len(x)
    bits = n.bit_length() - 1
    a = [x[int(format(i, f"0{bits}b")[::-1], 2)] for i in range(n)]
    size = 2
    while size <= n:
        half = size // 2
        step = cmath.exp(-2j * math.pi / size)
        for start in range(0, n, size):
            w = 1 + 0j
            for k in range(half):
                u = a[start + k]
                v = a[start + k + half] * w
                a[start + k] = u + v
                a[start + k + half] = u - v
                w *= step
        size *= 2
    return a


def analyse(samples: list[int]) -> bytes | None:
    """Return a 32-byte profile for decoded samples, or None when they are silent."""
    n = min(len(samples), FFT_SIZE)
    if n < 32:
        return None
    x = [s / 16384.0 for s in samples[:n]]
    mean = sum(x) / n
    win = [0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1)) for i in range(n)]
    buf = [(x[i] - mean) * win[i] for i in range(n)] + [0.0] * (FFT_SIZE - n)
    spec = fft([complex(v) for v in buf])
    norm = 2.0 / sum(win)
    df = SAMPLE_RATE / FFT_SIZE
    amps = []
    for b in range(BANDS):
        lo, hi = EDGES[b], EDGES[b + 1]
        power = 0.0
        for k in range(max(0, int(lo / df - 1)), min(FFT_SIZE // 2, int(hi / df + 2)) + 1):
            overlap = min(hi, (k + 0.5) * df) - max(lo, (k - 0.5) * df)
            if overlap > 0:
                power += (abs(spec[k]) * norm) ** 2 * overlap / df
        amps.append(math.sqrt(power))
    peak = max(amps)
    if peak < 0.004:
        return None
    # Real third-octave filters leak into their neighbours.
    spread = [max([amps[b]] + [amps[b + d] * k for d, k in ((-1, 0.25), (1, 0.25), (-2, 0.06), (2, 0.06))
                              if 0 <= b + d < BANDS]) for b in range(BANDS)]
    steps = [amp_to_steps(a) for a in spread]
    if not any(steps):
        return None
    return _profile_bytes(steps)


def _profile_for(ram: bytes, start: int, loop: int) -> bytes | None:
    key = hashlib.sha1(
        f"{FULL_SCALE_AMP}:{RANGE_DB}".encode()
        + bytes([start & 255, start >> 8, loop & 255, loop >> 8]) + ram[start:start + 2400]
    ).hexdigest()
    path = CACHE_DIR / f"{key}.prof.v{PROFILE_VERSION}"
    if path.exists():
        data = path.read_bytes()
        return data if data else None
    prof = analyse(decode_brr(ram, start, loop))
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    path.write_bytes(prof or b"")
    return prof


def sample_directory(ram: bytes, dsp: bytes) -> list[tuple[int, int]]:
    """(start, loop) of each plausible directory entry."""
    base = dsp[0x5D] << 8
    count = 256
    entries = []
    for i in range(256):
        a = base + 4 * i
        if a + 4 > len(ram):
            count = min(count, i)
            break
        start = ram[a] | ram[a + 1] << 8
        loop = ram[a + 2] | ram[a + 3] << 8
        entries.append((start, loop))
        if start > base:
            count = min(count, (start - base) // 4)
    return entries[:count]


def song_profiles(ram: bytes, dsp: bytes) -> bytes:
    """Blob for one song, or b"" when no sample could be analysed."""
    table = bytearray(256)
    profiles: list[bytes] = []
    by_start: dict[tuple[int, int], int] = {}
    for srcn, (start, loop) in enumerate(sample_directory(ram, dsp)):
        if start < 0x200 or start + 9 > len(ram):
            continue
        if (start, loop) not in by_start:
            prof = _profile_for(ram, start, loop)
            if prof is None:
                continue
            by_start[(start, loop)] = len(profiles) + 1
            profiles.append(prof)
        table[srcn] = by_start[(start, loop)]
    if not profiles:
        return b""
    return bytes(table) + b"".join(profiles)
