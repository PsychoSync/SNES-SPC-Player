# Replay experiments and present limits

Replay is an explicit research fallback, not an automatic replacement for an
unsupported original driver. No complete commercial-song replay is validated.
The [native-sequence converter](spc-sequence.md) also uses the common runtime,
but decodes musical instructions instead of recording an original driver.

## What is implemented

* Per-emulator bounded capture with absolute SPC clocks, DSP writes, CPU RAM
  stores, and separately labelled frame-boundary RAM differences.
* Optional, locally marked hooks in the LGPL `snes_spc` core capture ordinary,
  optimized direct-page/indexed, stack, and hidden IPL-shadow RAM stores.
  Stack timestamps are instruction boundaries, not exact bus cycles.
  Tests detect a sample byte changed and restored within one frame.
* Full serialized emulator-state comparisons for conservative loop detection.
  Matching DSP registers or repeated event substrings alone do not prove a loop.
* Lossless offline delta-varint encoding, zlib compression measurements and
  exact event round-trip checks. Overflow is explicit and rejects export.
* A RAM-resident common SPC player with DSP read/write replies, music telemetry,
  bounded command checks inside event batches, and return to the real `$FFC0`
  IPL entry. Controls work while playing and after the log ends.
* External master-volume writes override subsequent logged writes to that
  channel until stop. This is not a separate gain stage preserving native
  volume automation. The log end keys off voices and mutes output.

The runnable log quantizes timestamps to 1,024 SPC clocks (approximately 1 ms).
Lossless **offline storage** therefore does not imply lossless **playback**.
The report compares signed-16-bit PCM directly before accepting any bounded
export. An accepted prefix would establish only that prefix, not its song.

CPU RAM writes to referenced sample/directory memory reject the static-sample
fallback, including writes that restore the old byte before the next frame.
The player does not yet execute those captured RAM writes. DSP/echo changes
are only observed at frame boundaries, so transient DSP RAM changes are not
certified absent. Frame differences include CPU effects already present in
the store trace; the combined diagnostic trace is not an efficient streaming
format or a required streaming bandwidth estimate.

## Reproducible measurements

```sh
python3 tools/spc_replay_report.py --rom /path/to/original-player.sfc \
  --songs 0,7,30 --frames 180 --max-events 4000000 \
  --validate-frames 60 --output build/spc_replay_report.json
```

Final bounded measurements on the 135-song source ROM:

| Record | Three-second DSP writes | CPU RAM stores | DSP-only zlib bytes | One-second runnable replay |
|---|---:|---:|---:|---|
| 0, Fortress City | 15,302 | 176,240 | 2,801 | Reject: PCM mismatch |
| 7, Prologue to the Tale | 15,881 | 170,452 | 3,121 | Reject: insufficient safe RAM |
| 30, The Fierce Battle | 11,505 | 204,934 | 3,082 | Reject: PCM mismatch |

All three captures have zero dropped events and lossless event round trips.
No exact-state loop was found at the one-second checkpoints of these three-
second captures. This neither disproves musical looping nor estimates a
whole-song compression ratio. An earlier 50 ms matching prefix is not useful
full-song support and is not the final acceptance result.

The small DSP-only compressed sizes justify further streaming investigation.
They do **not** establish that the SPC can decompress zlib, meet event
deadlines, or receive cartridge data fast enough through the four CPU ports.
No cartridge-to-SPC streaming runtime or hardware decode-throughput measurement
exists yet. A practical next implementation needs bounded decompression and
buffering, an ownership/acknowledgement protocol, cycle-budget measurements,
dynamic sample updates where required, and substantially better replay timing.

## Local emulator dependency

The test wrapper requires a local 64-byte IPL fixture under
`build/spc_accurate/ipl_rom.hex` for real reset-handshake checks. That ignored
fixture is not distributed; its provenance/licence has not been verified.
Synthetic control tests use an original minimal handshake program instead.
