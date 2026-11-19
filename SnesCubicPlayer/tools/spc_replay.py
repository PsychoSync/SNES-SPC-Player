"""Bounded SPC700 event replay helpers (see tools/spc700_asm.py).

The legacy player format remains available for compatibility. It replaces the song's driver and
reads DSP writes from RAM at timer 0 ticks (about 1 ms). A log entry is three bytes:

    reg, value, wait  -- write value to DSP register reg (reg $FF: no write), then wait `wait` ticks
                         before the next entry.
    $FE, 0, 0         -- end of the log: the player stops.

The legacy encoder rounds times to whole milliseconds. It is not cycle-exact. DP $E0..$E7 hold
player state. The player services the legacy APU port protocol while waiting, during batches,
and while idle. External MVOLL/MVOLR writes override subsequent logged writes to that channel
until playback stops; they do not rescale the song's later volume automation.
"""

from __future__ import annotations

import zlib
from bisect import bisect_right
from dataclasses import dataclass
from typing import Iterable

from spc700_asm import assemble

PLAYER_SOURCE = """
start:
    clrp
    mov a,#$08
    mov $FA,a
    mov a,#$01
    mov $F1,a
    mov a,#{lo}
    mov $E2,a
    mov a,#{hi}
    mov $E3,a
    mov $E0,#1
    mov $E5,#0
    mov $E6,#0
    mov $E7,#0
main:
    call commands
    mov a,$FD
    beq main
    mov $E1,a
tick:
    dec $E0
    bne notdue
    call svc
notdue:
    dbnz $E1,tick
    bra main
svc:
    call commands
    mov y,#0
    mov a,[$E2]+y
    cmp a,#$FE
    bne notend
    call mute
    jmp idle
notend:
    cmp a,#$FF
    beq nodsp
    cmp a,#$0C
    bne check_right
    mov a,$E6
    bne nodsp
    mov a,#$0C
    bra dsp_write
check_right:
    cmp a,#$1C
    bne dsp_write
    mov a,$E7
    bne nodsp
    mov a,#$1C
dsp_write:
    mov $F2,a
    mov y,#1
    mov a,[$E2]+y
    mov $F3,a
nodsp:
    mov y,#2
    mov a,[$E2]+y
    mov $E4,a
    mov a,$E2
    clrc
    adc a,#3
    mov $E2,a
    bcc adv
    inc $E3
adv:
    mov a,$E4
    bne setwait
    jmp svc
setwait:
    mov $E0,a
    ret
idle:
    call commands
    mov a,$FD
    beq idle
    bra idle
mute:
    mov a,#$5C
    mov $F2,a
    mov a,#$FF
    mov $F3,a
    mov a,#$0C
    mov $F2,a
    mov a,#0
    mov $F3,a
    mov a,#$1C
    mov $F2,a
    mov a,#0
    mov $F3,a
    ret
commands:
    mov a,$F4
    cmp a,#$A5
    bne check_exchange
    call mute
    mov a,#$80
    mov $F1,a
    jmp !$FFC0
check_exchange:
    cmp a,#0
    bne command_done
    mov a,$F7
    beq clear_command
    cmp a,#$C0
    bcc command_done
    cmp a,$E5
    beq command_done
    mov a,$F5
    mov $F2,a
    cmp a,#$80
    bcs read_first
    cmp a,#$0C
    bne volume_right
    mov $E6,#1
volume_right:
    cmp a,#$1C
    bne exchange_write
    mov $E7,#1
exchange_write:
    mov a,$F6
    mov $F3,a
read_first:
    mov a,$F3
    mov $F5,a
    mov a,$F6
    or a,#$80
    mov $F2,a
    mov a,$F3
    mov $F6,a
acknowledge:
    mov a,$F7
    mov $E5,a
    mov $F7,a
    ret
clear_command:
    mov $E5,#0
command_done:
    ret
"""

END = 0xFE
NOP = 0xFF
MAX_WAIT = 255


def player_code(log_addr: int, origin: int) -> bytes:
    """The player's machine code, assembled to run at origin with its log at log_addr."""
    source = PLAYER_SOURCE.format(lo=f"${log_addr & 0xFF:02X}", hi=f"${log_addr >> 8:02X}")
    code, _ = assemble(source, origin)
    return code


def identify_player(ram: bytes, regs: bytes) -> bool:
    """Recognize the complete owned runtime and a bounded, terminated event log."""
    if len(ram) != 65536 or len(regs) != 7:
        raise ValueError("player identification requires 65536 RAM bytes and seven CPU registers")
    origin = int.from_bytes(regs[:2], "little")
    size = len(player_code(0, 0x200))
    if not 0x200 <= origin <= 0xFFC0 - size:
        return False
    template = player_code(0, origin)
    alternate = player_code(0xFFFF, origin)
    operands = [i for i, (a, b) in enumerate(zip(template, alternate)) if a != b]
    if len(operands) != 2:
        raise RuntimeError("common player no longer has two log-address operands")
    code = ram[origin:origin + size]
    log_addr = code[operands[0]] | code[operands[1]] << 8
    if code != player_code(log_addr, origin) or not 0x200 <= log_addr < 0xFFC0:
        return False
    for pos in range(log_addr, 0xFFC0 - 2, 3):
        if pos < origin + size and pos + 3 > origin:
            return False
        reg, value, wait = ram[pos:pos + 3]
        if reg == END:
            return value == 0 and wait == 0
        if reg > 0x7F and reg != NOP:
            return False
    return False


def _split(gap: int) -> list[int]:
    """A gap in ms as waits of at most MAX_WAIT (the first is stored in the entry itself)."""
    if gap <= 0:
        return [0]
    parts = []
    while gap > MAX_WAIT:
        parts.append(MAX_WAIT)
        gap -= MAX_WAIT
    parts.append(gap)
    return parts


def encode_log(writes: list[tuple[int, int, int]], clocks_per_ms: int = 1024,
               duration_clocks: int | None = None) -> bytes:
    """Encode the legacy 3-byte, millisecond-resolution DSP log.

    This API is retained for existing callers. It is lossy in time and must not be used as evidence
    of cycle-exact replay. Starts with a no-op at 1 ms and ends with the END entry.
    """
    if clocks_per_ms <= 0:
        raise ValueError("clocks_per_ms must be positive")
    if any(clock < 0 or not 0 <= reg <= 0x7F or not 0 <= value <= 0xFF
           for clock, reg, value in writes):
        raise ValueError("DSP writes must have non-negative clocks and byte registers/values")
    if any(writes[i][0] > writes[i + 1][0] for i in range(len(writes) - 1)):
        raise ValueError("DSP writes must be in non-decreasing clock order")
    events = [(1, NOP, 0)]
    for clock, reg, value in writes:
        events.append((max(1, clock // clocks_per_ms), reg, value))
    if duration_clocks is not None:
        if duration_clocks < 0:
            raise ValueError("duration_clocks must be non-negative")
        end_ms = max(1, (duration_clocks + clocks_per_ms - 1) // clocks_per_ms)
        if events[-1][0] > end_ms:
            raise ValueError("duration_clocks precedes the final DSP write")
        events.append((end_ms, NOP, 0))
    out = bytearray()
    for i, (ms, reg, value) in enumerate(events):
        if i + 1 < len(events):
            gap = events[i + 1][0] - ms
        else:
            gap = 0
        chunks = _split(gap)
        out += bytes([reg, value, chunks[0]])
        for chunk in chunks[1:]:
            out += bytes([NOP, 0, chunk])
    out += bytes([END, 0, 0])
    return bytes(out)


@dataclass(frozen=True)
class ReplayAssessment:
    status: str
    reasons: tuple[str, ...]
    directory_ranges: tuple[tuple[int, int], ...]
    sample_ranges: tuple[tuple[int, int], ...]


def _brr_ranges(ram: bytes, start: int,
                max_blocks: int = 0x10000 // 9) -> tuple[list[tuple[int, int]], bool]:
    """Return BRR block byte-ranges through END, failing closed on malformed RAM."""
    ranges = []
    seen = set()
    address = start & 0xFFFF
    for _ in range(max_blocks):
        if address in seen:
            raise ValueError(f"BRR stream at ${start:04X} has no END block")
        seen.add(address)
        end = (address + 9) & 0xFFFF
        if address + 9 <= 0x10000:
            ranges.append((address, address + 9))
        else:
            ranges.extend(((address, 0x10000), (0, end)))
        header = ram[address]
        if header & 1:
            return ranges, bool(header & 2)
        address = end
    raise ValueError(f"BRR stream at ${start:04X} exceeds the scan bound")


def assess_static_samples(spc_file: bytes, dsp_writes: Iterable[tuple[int, int, int]],
                          ram_events: Iterable[tuple[int, str, int, int]] = ()) -> ReplayAssessment:
    """Conservatively check observed directory/sample RAM changes during a captured event log.

    ``ram-write`` captures CPU stores, including write-and-restore; stack writes have
    instruction-boundary timestamps. ``ram-diff`` contains frame-boundary observations of
    CPU/DSP changes. DSP echo writes that change and revert within a frame are not captured.
    An incomplete capture must be rejected separately using the emulator's ``log_dropped``.
    """
    if len(spc_file) < 0x10180:
        raise ValueError("expected an SPC file of at least 0x10180 bytes")
    ram = spc_file[0x100:0x10100]
    dsp = spc_file[0x10100:0x10180]
    directory_pages = {dsp[0x5D]}
    sample_ids = {dsp[voice * 0x10 + 4] for voice in range(8)}
    for _clock, reg, value in dsp_writes:
        if reg < 0x80:
            if (reg & 0x0F) == 4:
                sample_ids.add(value)
            elif reg == 0x5D:
                directory_pages.add(value)
    directory_ranges = tuple(((page * 0x100 + srcn * 4) & 0xFFFF,
                              ((page * 0x100 + srcn * 4) & 0xFFFF) + 4)
                             for page in sorted(directory_pages) for srcn in sorted(sample_ids))
    sample_ranges: list[tuple[int, int]] = []
    reasons = []
    try:
        for page in sorted(directory_pages):
            for srcn in sorted(sample_ids):
                entry = (page * 0x100 + srcn * 4) & 0xFFFF
                start = ram[entry] | (ram[entry + 1] << 8)
                ranges, loops = _brr_ranges(ram, start)
                sample_ranges.extend(ranges)
                if loops:
                    loop = ram[entry + 2] | (ram[entry + 3] << 8)
                    loop_ranges, _ = _brr_ranges(ram, loop)
                    sample_ranges.extend(loop_ranges)
    except (IndexError, ValueError) as exc:
        reasons.append(f"invalid or unbounded static BRR sample: {exc}")
    def merged_ranges(ranges):
        merged: list[tuple[int, int]] = []
        for lo, hi in sorted(ranges):
            if merged and lo <= merged[-1][1]:
                merged[-1] = (merged[-1][0], max(merged[-1][1], hi))
            else:
                merged.append((lo, hi))
        return merged

    directory_merged = merged_ranges(directory_ranges)
    sample_merged = merged_ranges(sample_ranges)
    directory_starts = [lo for lo, _ in directory_merged]
    sample_starts = [lo for lo, _ in sample_merged]

    def contains(ranges, starts, address):
        position = bisect_right(starts, address) - 1
        return position >= 0 and address < ranges[position][1]

    for _clock, kind, address, _value in ram_events:
        if kind not in ("ram-diff", "ram-write", "2", "1"):
            continue
        if contains(directory_merged, directory_starts, address):
            reasons.append(f"observed {kind} changed sample directory byte ${address:04X}")
        elif contains(sample_merged, sample_starts, address):
            reasons.append(f"observed {kind} changed BRR sample byte ${address:04X}")
    return ReplayAssessment("candidate" if not reasons else "unsupported",
                            tuple(dict.fromkeys(reasons)), directory_ranges,
                            tuple(sorted(set(sample_ranges))))


def _wrapped_range(start: int, length: int) -> list[tuple[int, int]]:
    if length <= 0:
        return []
    length = min(length, 0x10000)
    end = start + length
    if end <= 0x10000:
        return [(start, end)]
    return [(start, 0x10000), (0, end - 0x10000)]


def find_safe_region(spc_file: bytes, dsp_writes: Iterable[tuple[int, int, int]],
                     required_bytes: int) -> tuple[int, int] | None:
    """Find a contiguous RAM range unused by captured static samples, echo, stack, or IPL.

    The old driver code/data is intentionally reclaimable after replacement. This does not
    protect against unobserved, transient RAM writes; callers must retain that limitation.
    """
    if required_bytes <= 0:
        raise ValueError("required_bytes must be positive")
    writes = list(dsp_writes)
    assessment = assess_static_samples(spc_file, writes)
    if assessment.status != "candidate":
        return None
    dsp = spc_file[0x10100:0x10180]
    pages = {dsp[0x6D]}
    lengths = {dsp[0x7D] & 0x0F}
    for _clock, reg, value in writes:
        if reg == 0x6D:
            pages.add(value)
        elif reg == 0x7D:
            lengths.add(value & 0x0F)
    occupied = [
        (0x0000, 0x0200),     # zero page and stack
        (0xFFC0, 0x10000),    # mapped IPL / non-addressable snapshot tail
        *assessment.directory_ranges,
        *assessment.sample_ranges,
    ]
    for esa in pages:
        for edl in lengths:
            occupied.extend(_wrapped_range(esa * 0x100, edl * 0x800))
    merged = []
    for lo, hi in sorted((max(0, lo), min(0x10000, hi)) for lo, hi in occupied if lo < hi):
        if merged and lo <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], hi))
        else:
            merged.append((lo, hi))
    cursor = 0x0200
    for lo, hi in merged:
        if cursor + required_bytes <= lo:
            return cursor, cursor + required_bytes
        cursor = max(cursor, hi)
    if cursor + required_bytes <= 0xFFC0:
        return cursor, cursor + required_bytes
    return None


def encode_lossless_events(events: Iterable[tuple[int, str | int, int, int]]) -> bytes:
    """Serialize absolute capture events using exact clock deltas and canonical varints.

    Each item is ``(clock, kind, address, value)``; kind 0/``dsp``, 1/``ram-write`` and
    2/``ram-diff`` are supported. This format is for bounded offline analysis, not the legacy
    three-byte SPC player.
    """
    kinds = {"dsp": 0, "ram-write": 1, "ram-diff": 2}

    def varint(value: int) -> bytes:
        if value < 0:
            raise ValueError("event clocks must be non-negative")
        out = bytearray()
        while value >= 0x80:
            out.append((value & 0x7F) | 0x80)
            value >>= 7
        out.append(value)
        return bytes(out)

    out = bytearray()
    previous = 0
    for clock, kind, address, value in events:
        if isinstance(kind, str):
            if kind not in kinds:
                raise ValueError(f"unknown event kind: {kind}")
            kind = kinds[kind]
        if kind not in (0, 1, 2) or not 0 <= address <= 0xFFFF or not 0 <= value <= 0xFF:
            raise ValueError("event kind/address/value is outside the supported range")
        if clock < previous:
            raise ValueError("events must be in non-decreasing clock order")
        out += varint(clock - previous)
        out += bytes((kind, address & 0xFF, address >> 8, value))
        previous = clock
    return bytes(out)


def decode_lossless_events(data: bytes) -> list[tuple[int, str, int, int]]:
    """Decode and validate the bounded lossless event format."""
    names = {0: "dsp", 1: "ram-write", 2: "ram-diff"}
    result = []
    offset = 0
    clock = 0
    while offset < len(data):
        delta = shift = 0
        while True:
            if offset >= len(data) or shift > 63:
                raise ValueError("truncated or oversized event clock varint")
            byte = data[offset]
            offset += 1
            delta |= (byte & 0x7F) << shift
            shift += 7
            if byte < 0x80:
                break
        if offset + 4 > len(data):
            raise ValueError("truncated event record")
        kind = data[offset]
        if kind not in names:
            raise ValueError(f"unknown event kind code: {kind}")
        address = data[offset + 1] | (data[offset + 2] << 8)
        value = data[offset + 3]
        offset += 4
        clock += delta
        result.append((clock, names[kind], address, value))
    return result


def lossless_compression_stats(events: Iterable[tuple[int, str | int, int, int]]) -> dict[str, int | float]:
    """Measure exact delta-varint and zlib storage; no timing or payload data are discarded."""
    materialized = list(events)
    encoded = encode_lossless_events(materialized)
    compressed = zlib.compress(encoded, 9)
    return {
        "event_count": len(materialized),
        "encoded_bytes": len(encoded),
        "raw_fixed_records_bytes": len(materialized) * 12,
        "zlib_bytes": len(compressed),
        "zlib_ratio": round(len(compressed) / len(encoded), 6) if encoded else 0.0,
    }


def exact_loop_period(states: Iterable[bytes]) -> tuple[int, int] | None:
    """Return first repeated full-state indices, or None.

    Call only at equal-duration boundaries with identical external input history. The caller must
    use the native core's exact_state() serializer; SPC-file snapshots omit hidden DSP/timer state.
    """
    seen: dict[bytes, int] = {}
    for index, state in enumerate(states):
        previous = seen.get(state)
        if previous is not None:
            return previous, index
        seen[state] = index
    return None
