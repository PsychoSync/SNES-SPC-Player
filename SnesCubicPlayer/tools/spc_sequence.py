"""Bounded standard Nintendo N-SPC -> common events -> standalone SPC conversion.

Addresses are explicit, not guessed from a driver fingerprint. See docs/spc-sequence.md.
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
from enum import Enum
import json
import math
from pathlib import Path

import spc_replay


class SequenceError(ValueError):
    """The input is outside the explicitly supported native subset."""


class Kind(str, Enum):
    NOTE = "note"
    REST = "rest"
    INSTRUMENT = "instrument"
    VOLUME = "volume"
    TEMPO = "tempo"
    LOOP = "loop"
    END = "end"


@dataclass(frozen=True)
class Event:
    tick: int
    kind: Kind
    values: tuple[int, ...]
    source: int
    voice: int = 0


@dataclass(frozen=True)
class Instrument:
    program: int
    srcn: int
    adsr1: int
    adsr2: int
    gain: int
    tuning: int


@dataclass(frozen=True)
class Sample:
    srcn: int
    brr: bytes
    loop_offset: int


@dataclass(frozen=True)
class Sequence:
    events: tuple[Event, ...]
    instruments: tuple[Instrument, ...]
    samples: tuple[Sample, ...]
    ticks: int
    commands: int


@dataclass(frozen=True)
class Converted:
    spc: bytes
    sequence: Sequence
    writes: tuple[tuple[int, int, int], ...]
    log_bytes: int
    duration_ms: float

    def report(self) -> dict:
        return {
            "adapter": "nspc-standard-polyphonic-v2",
            "events": [asdict(event) for event in self.sequence.events],
            "native_commands": self.sequence.commands,
            "voices": len({e.voice for e in self.sequence.events}),
            "ticks": self.sequence.ticks,
            "duration_ms": self.duration_ms,
            "samples": len(self.sequence.samples),
            "brr_bytes": sum(len(s.brr) for s in self.sequence.samples),
            "dsp_writes": len(self.writes),
            "log_bytes": self.log_bytes,
            "limits": [
                "one section, up to eight tracks with aligned ends; explicit addresses",
                "pitch uses equal temperament with native 16-bit instrument tuning",
                "linear centered gain, not native squared/panned volume law",
                "1 ms replay timing, no echo/modulation or native CPU state",
            ],
        }


DURATION_RATES = (0x33, 0x66, 0x7F, 0x99, 0xB2, 0xCC, 0xE5, 0xFC)
VELOCITIES = (0x19, 0x33, 0x4C, 0x66, 0x72, 0x7F, 0x8C, 0x99,
              0xA5, 0xB2, 0xBF, 0xCC, 0xD8, 0xE5, 0xF2, 0xFC)


def _read(ram: bytes, address: int, length: int) -> bytes:
    if address < 0 or address + length > 0x10000:
        raise SequenceError(f"RAM read outside 64 KiB at ${address:04X} (+{length})")
    return ram[address:address + length]


def _word(ram: bytes, address: int) -> int:
    return int.from_bytes(_read(ram, address, 2), "little")


def decode_nspc(
    ram: bytes, section_addr: int, instrument_table: int, directory_addr: int, *,
    max_commands: int = 10000, max_ticks: int = 100000,
) -> Sequence:
    """Decode one explicitly located standard N-SPC section (eight native pointers).

    Active native slots retain their S-DSP voice numbers. Tracks must have aligned
    ends, avoiding native section-end clipping and ordering-dependent partial notes.
    """
    if len(ram) != 0x10000:
        raise SequenceError("expected exactly 64 KiB native SPC RAM")
    if directory_addr & 0xFF or not 0 <= directory_addr <= 0xFC00:
        raise SequenceError("sample directory must be page aligned and fit in RAM")
    _read(ram, instrument_table, 6)
    if not 1 <= max_commands <= 100000 or not 1 <= max_ticks <= 1000000:
        raise SequenceError("invalid bounded decode limits")
    pointers = [_word(ram, section_addr + i * 2) for i in range(8)]
    active = [(voice, p) for voice, p in enumerate(pointers) if p >= 0x100]
    if not active:
        raise SequenceError("requires at least one active track")
    events, used_programs, ends, commands = [], set(), set(), 0
    for voice, pc in active:
        track, programs, tick, count = _decode_track(
            ram, pc, voice, max_commands - commands, max_ticks)
        events.extend(track)
        used_programs.update(programs)
        ends.add(tick)
        commands += count
    if len(ends) != 1:
        raise SequenceError("native track ends must align; section-end clipping is unsupported")
    events.sort(key=lambda event: (event.tick, event.voice))
    _tempos(events)
    if not used_programs:
        raise SequenceError("sequence contains no notes")
    instruments, samples = [], {}
    for program in sorted(used_programs):
        data = _read(ram, instrument_table + program * 6, 6)
        srcn, adsr1, adsr2, gain = data[:4]
        tuning = int.from_bytes(data[4:], "big")
        if not tuning:
            raise SequenceError(f"instrument {program} has zero tuning")
        instruments.append(Instrument(program, srcn, adsr1, adsr2, gain, tuning))
        if srcn in samples:
            continue
        start = _word(ram, directory_addr + srcn * 4)
        loop = _word(ram, directory_addr + srcn * 4 + 2)
        end = start
        while True:
            block = _read(ram, end, 9)
            end += 9
            if block[0] & 1:
                break
        loop_offset = 0
        if block[0] & 2:
            if not start <= loop < end or (loop - start) % 9:
                raise SequenceError(f"SRCN {srcn} loop is outside/aligned incorrectly in BRR")
            loop_offset = loop - start
        samples[srcn] = Sample(srcn, ram[start:end], loop_offset)
    return Sequence(tuple(events), tuple(instruments), tuple(samples.values()), ends.pop(), commands)


def _decode_track(ram, pc, voice, max_commands, max_ticks):
    tick, commands = 0, 0
    length = rate = velocity = program = volume = None
    # Native EF has one return slot, so nested calls must not be interpreted as a stack.
    call = None
    events = []
    used_programs = set()
    while True:
        commands += 1
        if commands > max_commands or tick > max_ticks:
            raise SequenceError("native sequence exceeds command/tick budget")
        source = pc
        op = _read(ram, pc, 1)[0]
        pc += 1
        if op == 0:
            if call is not None:
                target, remaining, resume = call
                remaining -= 1
                pc = target if remaining else resume
                call = (target, remaining, resume) if remaining else None
                continue
            events.append(Event(tick, Kind.END, (), source, voice))
            break
        if op <= 0x7F:
            if op < 3:
                raise SequenceError(f"duration below 3 at ${source:04X}")
            length = op
            if _read(ram, pc, 1)[0] <= 0x7F:
                param = ram[pc]
                pc += 1
                rate, velocity = DURATION_RATES[param >> 4], VELOCITIES[param & 15]
            continue
        if 0x80 <= op <= 0xC7 or op == 0xC9:
            if length is None:
                raise SequenceError(f"missing explicit duration at ${source:04X}")
            if op == 0xC9:
                events.append(Event(tick, Kind.REST, (length,), source, voice))
            else:
                if None in (rate, velocity, program, volume):
                    raise SequenceError(f"missing note/instrument/volume setup at ${source:04X}")
                gate = min(max((length * rate) >> 8, 1), length - 2)
                events.append(Event(tick, Kind.NOTE, (op - 0x80, length, gate, velocity),
                                    source, voice))
                used_programs.add(program)
            tick += length
            continue
        if op in (0xE0, 0xE7, 0xED):
            arg = _read(ram, pc, 1)[0]
            pc += 1
            if op == 0xE0:
                if arg >= 0x80:
                    raise SequenceError("percussion/program remapping is unsupported")
                program, kind = arg, Kind.INSTRUMENT
            elif op == 0xE7:
                if not arg:
                    raise SequenceError("zero tempo cannot advance the sequence")
                kind = Kind.TEMPO
            else:
                volume, kind = arg, Kind.VOLUME
            events.append(Event(tick, kind, (arg,), source, voice))
            continue
        if op == 0xEF:
            target = _word(ram, pc)
            count = _read(ram, pc + 2, 1)[0]
            pc += 3
            if call is not None or not count or target < 0x100:
                raise SequenceError(f"nested/zero-count/invalid pattern call at ${source:04X}")
            events.append(Event(tick, Kind.LOOP, (target, count), source, voice))
            call, pc = (target, count, pc), target
            continue
        raise SequenceError(f"unsupported N-SPC opcode ${op:02X} at ${source:04X}")
    return events, used_programs, tick, commands


def _tempos(events):
    tempos = {}
    for event in events:
        if event.kind == Kind.TEMPO:
            value = event.values[0]
            if not value or (event.tick in tempos and tempos[event.tick] != value):
                raise SequenceError(f"ambiguous/zero global tempo at tick {event.tick}")
            tempos[event.tick] = value
    if 0 not in tempos:
        raise SequenceError("missing explicit tempo at global tick zero")
    return tempos


def emit_dsp(sequence: Sequence) -> tuple[list[tuple[int, int, int]], float]:
    """Lower typed events to eight-voice writes at 1.024 MHz SPC clock timestamps.

    Native tempo advances by tempo/256 ticks per 2 ms. Pitch is approximate;
    BRR/envelopes and instrument tuning stay native, with no MIDI intermediary.
    """
    instruments = {i.program: i for i in sequence.instruments}
    tempos = _tempos(sequence.events)
    by_tick, offs = {}, {}
    for event in sequence.events:
        by_tick.setdefault(event.tick, []).append(event)
        if event.kind == Kind.NOTE:
            off = event.tick + event.values[2]
            offs[off] = offs.get(off, 0) | (1 << event.voice)
    writes, programs, volumes = [], {}, {}
    previous_tick, ms, tempo, koff = 0, 0.0, tempos[0], 0
    for tick in sorted(by_tick.keys() | offs.keys()):
        ms += (tick - previous_tick) * 512 / tempo
        previous_tick = tick
        clock = round(ms * 1024)
        tempo = tempos.get(tick, tempo)
        if tick in offs:
            koff |= offs[tick]
            writes.append((clock, 0x5C, koff))
        notes, ended = [], False
        for event in by_tick.get(tick, ()):
            if not 0 <= event.voice < 8:
                raise SequenceError("common event voice is outside 0..7")
            if event.kind == Kind.INSTRUMENT:
                programs[event.voice] = event.values[0]
            elif event.kind == Kind.VOLUME:
                volumes[event.voice] = event.values[0]
            elif event.kind == Kind.NOTE:
                notes.append((event, programs[event.voice], volumes[event.voice]))
            elif event.kind == Kind.END:
                ended = True
        starting = sum(1 << event.voice for event, _, _ in notes)
        if starting:
            koff |= starting
            writes.append((clock, 0x5C, koff))
        for event, program, volume in notes:
            key, _, gate, velocity = event.values
            inst = instruments[program]
            # VGMTrans's reference pitch at native key 72 is 4286, with scale /256.
            pitch = round(4286 * math.exp2((key - 72) / 12) * inst.tuning / 256)
            if not 1 <= pitch <= 0x3FFF:
                raise SequenceError(f"pitch outside S-DSP range at ${event.source:04X}")
            gain = round(127 * (volume / 255) * (velocity / 256))
            writes.extend((clock, (event.voice << 4) + reg, value) for reg, value in (
                (0x00, gain), (0x01, gain),
                (0x02, pitch & 255), (0x03, pitch >> 8),
                (0x04, inst.srcn), (0x05, inst.adsr1),
                (0x06, inst.adsr2), (0x07, inst.gain),
            ))
        if starting:
            koff &= ~starting
            writes.extend(((clock, 0x5C, koff), (clock, 0x4C, starting)))
        if ended:
            writes.append((clock, 0x5C, 0xFF))
    return writes, ms


def package_spc(sequence: Sequence) -> Converted:
    """Relocate native BRR and its directory into clean RAM with the common player.

    The output contains no original driver code or old CPU/DSP runtime state.
    The common player's log is bounded by the remaining SPC RAM, never truncated.
    """
    writes, duration_ms = emit_dsp(sequence)
    if duration_ms > 600000:
        raise SequenceError("converted duration exceeds ten-minute package limit")
    origin = 0x200
    code_size = len(spc_replay.player_code(0, origin))
    directory = (origin + code_size + 255) & ~255
    if directory + 0x400 >= 0xFF00:
        raise SequenceError("common replay player leaves no room for sample directory")
    ram = bytearray(0x10000)
    cursor = directory + 0x400
    for sample in sequence.samples:
        end = cursor + len(sample.brr)
        if end > 0xFF00:
            raise SequenceError("BRR sample data does not fit common runtime RAM")
        ram[cursor:end] = sample.brr
        entry = directory + sample.srcn * 4
        ram[entry:entry + 4] = cursor.to_bytes(2, "little") + (
            cursor + sample.loop_offset).to_bytes(2, "little")
        cursor = end
    log_addr = (cursor + 255) & ~255
    log = spc_replay.encode_log(writes)
    if log_addr + len(log) > 0xFF00:
        raise SequenceError("common event log does not fit SPC RAM; no truncation performed")
    code = spc_replay.player_code(log_addr, origin)
    if origin + len(code) > directory:
        raise SequenceError("common replay player overlaps sample directory")
    ram[origin:origin + len(code)] = code
    ram[log_addr:log_addr + len(log)] = log
    dsp = bytearray(128)
    dsp[0x0C] = dsp[0x1C] = 127
    dsp[0x5D], dsp[0x6C] = directory >> 8, 0x20  # DIR after code, echo writes disabled
    header = bytearray(0x100)
    signature = b"SNES-SPC700 Sound File Data v0.30\x1a\x1a"
    header[:len(signature)] = signature
    header[0x23], header[0x24] = 0x1B, 30  # no ID666, SPC version 0.30
    header[0x25:0x2C] = bytes((0, 2, 0, 0, 0, 0, 0xFF))
    spc = bytes(header + ram + dsp + bytes(0x80))
    return Converted(spc, sequence, tuple(writes), len(log), duration_ms)


def convert_nspc(spc: bytes, *, song_addr: int, instrument_table: int,
                 directory_addr: int, **limits) -> Converted:
    """Convert a native song list containing exactly one section followed by $0000.

    Lists with repetitions, jumps, or further sections fail rather than exporting a
    partial song. Mid-song snapshots are treated as data banks, not resumable state.
    """
    if len(spc) < 0x10180 or not spc.startswith(
            b"SNES-SPC700 Sound File Data v0.30\x1a\x1a"):
        raise SequenceError("expected an SPC snapshot")
    ram = spc[0x100:0x10100]
    section = _word(ram, song_addr)
    if section < 0x100 or _word(ram, song_addr + 2) != 0:
        raise SequenceError("song list must contain exactly one section then $0000")
    return package_spc(decode_nspc(ram, section, instrument_table, directory_addr, **limits))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    for name in ("song", "instruments", "directory"):
        parser.add_argument("--" + name, type=lambda s: int(s, 0), required=True)
    args = parser.parse_args()
    try:
        converted = convert_nspc(args.input.read_bytes(), song_addr=args.song,
                                 instrument_table=args.instruments, directory_addr=args.directory)
    except SequenceError as exc:
        parser.exit(2, f"not converted: {exc}\n")
    args.output.write_bytes(converted.spc)
    print(json.dumps(converted.report(), indent=2))


if __name__ == "__main__":
    main()
