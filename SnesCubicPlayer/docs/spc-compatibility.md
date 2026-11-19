# Adaptive SPC compatibility

This is an opt-in experimental pipeline, not universal compatibility. The safe
and previous audio-hook policies remain selectable and use separate ROM outputs.
The [family catalogue](spc-families.md) records upstream knowledge separately from
the much smaller set of control methods validated locally.
The [hardware/control audit and driver-analysis assessment](spc-analysis-audit.md)
separates shared DSP hardware from safe access, documents a rendered-audio echo
test, and identifies the missing automated-inspector capabilities.

**Hooked volume is not yet echo-safe gain.** The current ROM path writes MVOL,
not EVOL. An actual Mario Circuit PCM test remains audible with MVOL zero;
native code also undoes acknowledged one-shot EVOL-zero writes. Register-level
volume acknowledgements or MVOL assertions do not establish complete audible
muting. Persistent mixer shadowing/scaling is not implemented.

## Implemented selection

`build_rom.py --hook-policy adaptive --ocp-font assets/fonts/font8x8.inc.c`:

1. Recognize an explicitly converted common-runtime image by its complete code
   and bounded, terminated event log. Do not install a second hook.
2. Match the exact validated native-control revision. No driver code is changed.
3. Try a known scheduler service, with per-song memory, audio and command gates.
4. Keep unsupported originals uncontrolled, with explicitly precomputed envelope
   timelines, or exclude them with `--require-controls`. A song being audible
   does not imply it can be left.

Generic hot-site hooking is deliberately **not** an adaptive fallback. It
remains available under the separate, riskier `audio` policy. Actual full-ROM
tests found reset failures despite host audio/exchange acceptance, including
Paladin's Quest and Secret of Mana. A frequent instruction is not necessarily
a permanent service point.

Native conversion and replay are **explicit preprocessing tools**, not automatic
lossy replacements for rejected songs. Their exported SPCs can be packed by the
ordinary builder. Consult [conversion limits](spc-sequence.md) before conversion;
the [replay report and limits](spc-replay.md) distinguish observed events,
lossless offline storage and the millisecond-quantized executable player.

## Native FF6 adapter

`tools/spc_native.py` matches SHA-256 of the entire `$0200..$19B6` code/table image,
not metadata, a short signature, or VGMTrans's broader AKAO classification.
Unrecognized revisions never receive these commands.

Protocol source: [FF6 SPC disassembly, pinned revision](https://github.com/everything8215/ff6/blob/813013276c952fdd27edcf7b8b86f17291542cbf/src/spc/spc_main.asm).
`CheckInterrupts`, `Interrupt_81`, `Interrupt_ff` and the SNES-side `InitSound`
establish parameter ordering and the reset operation.

* Reset: parameter `$F0` on port 1, then command `$FF` on port 0. Require IPL
  acknowledgement `$AA/$BB` before uploading another snapshot.
* Music volume: duration zero on port 1, scaled initial `$A6` music volume on
  port 2, then `$81` on port 0. Parameters precede command publication.
* The ROM waits for native command acknowledgement with a finite polling budget.
  A timeout leaves the request dirty for retry, records error 4 and displays
  `ERR4`. A successful retry clears the error.
* Volume is a native envelope assignment. Later native sequence fades may
  change it. Echo decays naturally; sound effects have a separate volume.
  It is not a faithful independent post-mix gain control.
* Native controls and DSP telemetry are independent capabilities. FF6 native
  records use timeline bars; they are not labelled as having live DSP reads.

ROM record extensions: byte `$1BD` adapter ID (0 none, 1 FF6, 2 Kart reset-only,
3 Fox reset-only), byte `$1BE` initial
native music volume. The existing hook byte remains independent. Zero-filled
legacy records require no adapter. New state at WRAM `$07D4..$07DF` does not
overlap the CUBIC scene or timeline buffers.

## Opt-in Kart/Fox native resets

`--hook-policy native-experimental` additionally enables exact-revision native
uploader adapters, without the continuously running Kart/Fox service patches.
The uploader's final `RET` is redirected through a temporary stack/trampoline
to the real IPL; the normal full-SPC loader then restores the incoming song.
See [protocol, full-ROM evidence and limitations](spc-native-experiments.md#opt-in-complete-spc-rom-integration).

These adapters provide switching and timeline bars, **not live DSP reads or
adjustable gain**. Reset-only records show `FIXED VOLUME` and do not inherit a
previous controllable track's user-volume scaling. All new reset waits are
bounded and surface `ERR5`/`ERR6`/`ERR7`; a failed reset does not enter the full
upload path. The default adaptive policy and its service gates are unchanged.
Native FF6 scaling now treats the music envelope as unsigned; signed DSP mixer
scaling for hooked services is preserved. FF6's initial DSP master volumes remain
unscaled to avoid applying user gain twice when switching between quieter tracks.

## Family-specific scheduler services

`tools/spc_services.py` contains exact revision fingerprints and scheduler-boundary
service points for the observed 7th Saga, Actraiser, Cardmaster, Paladin's
Quest, Super Mario Kart and Star Fox revisions.
The isolated archive study now runs all recognized exact profiles and carries
the requested playback age through its long audio comparison. Twenty new
3-/30-second studies and seeded decompilation of the first three drivers are
documented in the [follow-up evidence](spc-native-experiments.md#visible-transfers-manual-fades-and-other-game-research).
Four exact snapshots pass both aged service studies; none is thereby approved
for echo-safe gain, pause or a new hardware ROM.
Names identify observed implementations, not a claim that every game from the
same developer uses an identical driver.
The [Mario Kart / Star Fox study](spc-kart-fox.md) records pinned disassemblies,
native protocols, exact revisions, measured coverage and exclusions.

For the first three profiles, the timer read and wait branch execute in place;
service follows the completed wait. Paladin's Quest uses the timer-0 poll at
`$088B`, after the command queue is drained; the timer read is relocated.
The old generic queue-head hook at `$087C` could acknowledge requests and then
become unreachable when its queue emptied, preventing reset. Relocation,
register/PSW/DSP-address preservation and protected allocation reuse
`spc_hook.py`. The allocator reserves directory/sample/echo/code ranges and
uses RAM unaccessed during the six-minute CPU probe. Finite observation cannot
prove that a later song section never uses that RAM.

### Port isolation matters

The original driver still interprets its own port reads. Cardmaster's saved
idle command is `$33`, not zero. Clearing port 0 for our exchange otherwise
looks like a new native command and can silence music. The family adapter
redirects the verified native polling routine's reads/comparisons to its own
last-command cache (`$04+X`); 7th Saga uses `$0015`. The original game-command
channel is deliberately disabled in these standalone snapshot services.
Actraiser's verified auxiliary input reads become neutral zero values.
These are address- and revision-specific patches, not global opcode rewriting.
Paladin's Quest reads port 1 through its `$06` command cache and treats port 0
as idle zero (its verified handler skips nonnegative input). This isolates both
native command channels from our exchange.

The gate compares the **unmodified original** against the fully patched copy,
including command-port isolation, not against an already-modified baseline.
Every candidate must pass:

* 120 seconds of audio while 30 Hz DSP reads exercise the service;
* mean audible level error at most 1 dB, smoothed envelope correlation at least
  0.95, no new silent stall, measured drift at most 50 ms;
* 40 acknowledged DSP exchanges and return-to-IPL check;
* zero missed requests within 16,384 SPC clocks (approximately 16 ms), polled
  every 32 clocks and released immediately on response or timeout. This
  replaces the older frame-boundary echo diagnostic: native output writes
  can overwrite transient replies, and holding requests for a frame can
  execute the same exchange repeatedly. Subframe runs preserve total time.

Bit 2 in a service record's hook byte selects a longer bounded ROM exchange
wait, spanning a scheduler tick. Generic hook timing is unchanged.

**Envelope similarity is not bit-exact audio fidelity.** The audio gate now uses
normalized dBFS: previously integer PCM power was not normalized, making its
`-60 dBFS` silence threshold ineffective. A PCM-based regression checks actual
silence and an audible-to-silent stall.

Of nineteen matching snapshots in the 135-song source ROM, eight pass the active
120-second service gate: records 0, 4, 7, 11, 56, 57, 60 and 61.
The other eleven are rejected, including both newly recognized Star Fox records;
sharing a driver fingerprint does not waive per-song testing.

## Earlier collection results and current gate

The structural detector recognizes 67/135 snapshots: 36 AKAO, 27 standard-
compatible N-SPC and four Rare. This is format knowledge, not control coverage.

The earlier adaptive control paths accepted **17/135**: seven native FF6 and ten
family services. All seventeen passed the earlier full-ROM Mesen test: repeated cross-path
transitions, post-upload voice activity, nonzero bars and leaving every included
record. All ten service records use live DSP-derived bars; the seven native
records use explicitly precomputed timelines. This is not hardware certification
or a full-song fidelity test.

The stronger bounded-response gate now accepts **15/135**: seven native and
eight services. Paladin's Quest records 58 and 62 miss bounded requests and are
excluded. `make ocp-controlled-rom SPC_DIR=build/compat-songs` writes the separate
`build/OCP_Adaptive_Controlled_ExHiROM.sfc` containing those fifteen records.
The JSON names the 120 exclusions rather than silently discarding them.
The ordinary adaptive build still includes all 135 and **can trap playback on
an unsupported record**. Use the controls-only collection for switching tests.
The previous 78-hook count predates both corrected silence detection and the
stronger integration checks; it is not reliable compatibility coverage.

An original four-second N-SPC test sequence also passes the actual ROM path:
the builder recognizes the common runtime without re-hooking, bars respond,
and transitions to/from a native FF6 record succeed. This demonstrates converter
integration, not commercial-song conversion coverage.

## Reproducible checks

```sh
python3 tools/spc_native_report.py /path/to/original-player.sfc \
  --out build/native-control-report.json
python3 tools/spc_compatibility.py /path/to/original-player.sfc \
  --service-seconds 120 --out build/service-report.json
python3 tools/rom_unpack.py /path/to/original-player.sfc build/compat-songs
make ocp-adaptive-rom SPC_DIR=build/compat-songs
make ocp-controlled-rom SPC_DIR=build/compat-songs
Mesen --testRunner tests/mesen/adaptive_controls.lua \
  build/OCP_Adaptive_Controlled_ExHiROM.sfc --timeout=300 --enableStdout \
  --snes.disableFrameSkipping=true --doNotSaveSettings
make test
```

The adaptive Lua test reads the compiled song count and control metadata. It
checks every accepted record, native/service transitions, post-upload voice
activity and nonzero bars, in either the full or filtered collection. The
separate `native_controls.lua` test expects four native FF6 records and covers
forward/backward cursor navigation and native volume acknowledgements.

Measured native results: all seven source-ROM FF6 snapshots accept mute,
half-volume, restore and reset in `snes_spc`; all seven return to IPL within
one emulated frame after reset. A four-record Mesen ROM passes the sequence
`0 -> 1 -> 0 -> 2 -> 3`, including native volume acknowledgements. This is
emulator evidence, not actual-hardware certification.

The earlier Python run passed all 185 tests with the optional local family
fixtures enabled; none were skipped. Separate Mesen runs passed the earlier
17-record collection, native volume/navigation, and common-runtime/native
cross-switching.
