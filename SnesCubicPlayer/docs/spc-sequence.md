# Bounded native sequence conversion

`tools/spc_sequence.py` is an opt-in, eight-voice **standard Nintendo N-SPC**
adapter and common-runtime exporter, not a universal SPC or MIDI converter.
It decodes native sequence bytes, preserves the referenced native BRR samples,
and produces an independently playable `.spc` with `spc_replay`'s common player.
It does not record the original driver's execution.

## API and command line

```python
from spc_sequence import convert_nspc, SequenceError

result = convert_nspc(snapshot_bytes, song_addr=0x1000,
                      instrument_table=0x1800, directory_addr=0x2000)
converted_snapshot = result.spc
manifest = result.report()
```

```sh
python3 tools/spc_sequence.py input.spc converted.spc \
  --song 0x1000 --instruments 0x1800 --directory 0x2000
python3 -m unittest discover -s tests -p 'test_spc_sequence.py'
```

Those addresses illustrate the original synthetic fixture in the test, **not**
addresses to use for arbitrary songs. Driver detection alone cannot establish
them. A caller must identify the exact standard dialect and its native song-list,
six-byte instrument-table, and page-aligned S-DSP directory addresses.

`decode_nspc(ram, section_addr, instrument_table, directory_addr)` exposes a
lower-level section-only decoder. Its `Sequence` has typed `Event`s (`Kind`,
tick, values, source RAM address, voice), instruments and BRR assets. `voice`
defaults to zero for compatibility with existing four-argument `Event` callers. `emit_dsp`
lowers events to timestamped DSP writes; `package_spc` installs a clean runtime.
`convert_nspc` additionally verifies the **entire native song list** is one section
followed by `$0000`; it rejects further sections/repetitions rather than silently
exporting a fragment. A section-only export is not evidence a whole song converts.

## Deliberately narrow native subset

* One section header of eight little-endian track pointers; one to eight active
  pointers (high byte nonzero). Native track slots map directly to common S-DSP
  voices 0..7, including sparse allocations. All active tracks must end at the
  same sequence tick. The native driver's first track-end ends the whole section;
  mismatched ends reject rather than silently clip or prolong other parts.
* `$01..$7F` duration commands, constrained here to lengths 3..127; optional
  `$00..$7F` packed quantize/velocity byte. Standard eight-entry duration and
  sixteen-entry velocity tables only. Require explicit note parameters before
  notes, rather than inventing the snapshot driver's inherited state.
* `$80..$C7` pitched notes (native keys 0..71), `$C9` rest, `$00` track/pattern end.
  Gate is `min(max(length * quantize >> 8, 1), length - 2)`.
* `$E0 program`, `$E7 tempo`, `$ED volume`. Program must be below `$80` and tempo
  nonzero; explicit instrument and volume are required before each track's first
  note. Tempo is global, as described below, not separately inherited per track.
* `$EF address_lo address_hi count`: finite, nonnested pattern calls, expanded
  with each track's native single return slot. Count zero is deliberately rejected.
* Everything else raises `SequenceError`, including ties, percussion, pan,
  fades, transposition, echo, modulation, alternate dialects, nested calls and
  larger song lists. Missing setup, invalid sample loops, address overflow,
  command/tick budgets, excessive duration and SPC RAM exhaustion also reject.

An instrument's native bytes are SRCN, ADSR1, ADSR2, GAIN, tuning-high,
tuning-low. Referenced BRR chains are copied byte-for-byte through their END
block, with aligned in-chain loop targets relocated. Original SRCN identifiers,
ADSR/GAIN values and 16-bit tuning scales are retained. The clean output places
code at `$0200`, the directory at the next page boundary after the measured
player code, BRR after the full 1 KiB directory, and the bounded event log after
the BRR data. With a player up to 256 bytes the directory is `$0300` and BRR
starts at `$0700`; larger players move both upward. Final assembled length is
checked again before writing, so changing player size cannot overwrite the
directory. Stack/direct-page state belongs to the new player.
No native driver code, echo RAM state or CPU state is required.

## Shared tempo and deterministic event ordering

Each track is decoded in native sequence ticks. Common events are stably ordered
by `(tick, voice)`, retaining source command order within a track. A single shared
tempo map is then constructed, and **at least one explicit `$E7` at tick zero**
is required. It may appear on any active track; other tracks need not repeat it.
At a tick with multiple tempo commands, all values must agree, even within one
track; conflicting values reject as ambiguous instead of silently choosing a
track's value. This is intentionally narrower than a native driver's
order-dependent last-writer behavior.

The shared tick duration is `512 / tempo` milliseconds. A change at tick T
applies to the interval beginning at T on every voice, including gate durations
of notes already sounding. Elapsed time before T uses the previous tempo.
There are no independently running per-track tempo clocks.

At each timestamp, expired note gates update a shared KOFF bitmask first.
Per-voice instrument/volume events and note setup follow in native slot order.
All voices starting at that tick are configured before one combined KON write,
and their KOFF bits are cleared without disturbing other voices' bits. At the
aligned section end all voices are keyed off. Controls remain per-voice except
tempo. Unsupported commands on any active track reject the conversion.
Decoding budgets count commands across all active tracks, not once per voice.

## Fidelity and integration limits

This is **audible conversion, not native-bit-exact playback**. Pitch is equal
temperament using the VGMTrans reference pitch 4286 at native key 72, multiplied
by the native instrument tuning `/256`. It does not reproduce the driver's
integer pitch table/rounding. Output volume is centered linear
`127 * volume/255 * velocity/256`, not the original squared volume/pan law.
Master output is fixed; echo/noise/pitch modulation are disabled. Envelope and
sample contents remain native, but envelope phase, sample phase, release timing
and snapshot continuation are not preserved. Commands absent from the source
do not prove a native driver's inherited effects were off; users must validate
the selected isolated sequence and instrument data. Replay quantizes writes
to 1 ms and has a small startup delay. Tempo uses the average tick duration,
not the original driver's 2 ms fractional-accumulator phase. It is not a MIDI
round trip. Simultaneous voice configuration is serialized by the SPC700, so
large chords add setup latency before the combined key-on. Centered multivoice
mixing can clip; the prototype does not silently normalize native volumes.

The adaptive ROM builder recognizes the complete owned player and a bounded,
terminated log in `result.spc`; it retains DSP/switch controls without installing
another hook. An original four-second native-format test sequence also passes
full-ROM Mesen switching to/from a native FF6 record, with nonzero bars.
Conversion must be explicitly requested for a known supported dialect:
on `SequenceError`, report why and retain the original snapshot/native driver
or use the separate DSP-replay fallback. Never label that fallback “native
sequence conversion.” This module neither changes default builds nor chooses
fallback policy. Current practical output is bounded by the 64 KiB SPC address
space; it does not stream arbitrarily long logs from cartridge ROM.

## Sources and measured support

Format semantics were independently implemented from the official VGMTrans
decoder, pinned to commit
`00aa7fff8c0307a4d6d3f5611b25e6d6656091e4`:

* [NinSnesProfile.cpp: standard command map and parameter tables](https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesProfile.cpp)
* [NinSnesTrack.cpp: note parameters, note duration, pattern calls and controls](https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesTrack.cpp)
* [NinSnesSeq.cpp: section pointers and tempo relationship](https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesSeq.cpp)
* [NinSnesInstr.cpp: six-byte instrument layout and tuning reference](https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesInstr.cpp)

The original native-format test composition contains five notes, a twice-called
two-note pattern, a rest, and a two-block looping BRR instrument. Tests exercise
decoding, tuning, envelopes, tempo changes, relocation, fail-closed cases and
actual SPC700/S-DSP execution with `snes_spc`: all five KON writes must occur
near their scheduled times, PCM must be nonzero, and the final rest must be
silent. No commercial song compatibility or real-corpus coverage is claimed.
The fixture measures 14 decoded commands, 72 ticks / 288 ms, 18 preserved BRR
bytes, 61 DSP writes and a 189-byte common log in a 66,048-byte SPC file.
An additional original two-track fixture uses slots 0 and 3, separate instruments,
samples and volumes, and a slot-3 tempo change during slot 0's sustained note.
It measures 48 ticks / 336 ms; both gates ending at tick 22 key off at 128 ms,
not at independently computed per-track times. Emulator tests inspect both
voices' nonzero live envelopes and distinct sample mappings while they overlap,
then verify nonzero PCM and final silence. Another original native fixture
starts all eight slots together and verifies eight live envelopes and distinct
pitches. Conflicting tempo commands, mismatched ends and player-code growth
have focused rejection/relocation tests.
The existing local `snes_spc` toolchain is required for the execution test.
