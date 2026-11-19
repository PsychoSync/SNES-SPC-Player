# Hardware-control claims and automated driver analysis

Audit of the supplied DSP/hooking suggestions and external references,
2026-11-15. This records implemented capabilities, experiments and remaining
work. The headless archive described below is now implemented; ROM behavior is
unchanged.

## What is already implemented, and what is not

| Suggestion | Current evidence and boundary |
| --- | --- |
| Read common DSP voice registers | Implemented through the SPC service protocol. The 65816 cannot read them directly. A common register layout does not provide a universally installable monitor. |
| Estimate live spectrum from envelopes and pitch | Implemented with live voice parameters and precomputed BRR band profiles. This is a visualization model, not an FFT of the actual mixed output. Uncontrolled records use explicitly precomputed timelines. |
| Return to IPL and load the next snapshot | Implemented through validated native commands or service patches. There is no general 65816 command that forces an arbitrary running SPC driver into IPL. |
| Hijack timer polling safely | Implemented for six exact scheduler revisions, with per-snapshot checks. Generic hot-site hooks were tried and deliberately removed as an adaptive fallback after full-ROM failures. |
| Find unused ARAM | Implemented with protected code/sample/directory/echo ranges and a six-minute CPU-access probe. Zero/FF scans alone are insufficient, and finite observations are not proof of future non-use. |
| Fade MVOL and EVOL together | Not implemented in the hooked ROM path. Current `spec_volume` writes only MVOL L/R. Simply adding occasional EVOL writes is insufficient for drivers that rewrite those registers. |
| Capture playback for offline investigation | Implemented: fast execution/site profiling plus accurate DSP/CPU-RAM-write capture, bounded logs, explicit overflow, and original/patched audio comparisons. |
| Archive dynamic execution evidence | Implemented: resumable headless SQLite archive with writer/reader PCs, best-effort observed call context, explicit overflow/errors and separately sourced known-routine expectations. |
| Isolated native-command experiments | Implemented opt-in for exact FF6/Kart/Fox revisions, including actual uploaded-code execution, a Kart/Fox stack-return IPL escape and paired FF6 gain checks. This is not a new ROM adapter. |
| Automatically recover all driver functions | Not implemented. The evidence archive is not a complete decompiler, sequence-semantic recovery system or automatic adapter generator. |

Implementation references:

* [Live spectrum model](../tools/spc_bands.py), [ROM DSP exchanges and volume](../asm/ocp_spec.s).
* [Scheduler profiles and active gates](../tools/spc_services.py),
  [instruction relocation and protected allocation](../tools/spc_hook.py).
* [Fast probe](../tools/spc_probe.c), [probe wrapper](../tools/spc_probe.py).
* [Accurate capture interface](../tools/spc_accurate.py),
  [capture implementation](../tools/snes_spc_shim.cpp).
* [Prior compatibility results and failures](spc-compatibility.md),
  [Mario Kart / Star Fox results](spc-kart-fox.md).

## Important corrections to the supplied explanation

### Common telemetry is not universal access or an exact spectrum

All eight voices share the hardware register layout, regardless of sequencer.
On a desktop emulator we can inspect DSP state without patching the song.
On an ordinary SNES the SPC700 must execute code that exports it. Safe placement,
reachable execution, port ownership and acceptable CPU/timer overhead remain
driver-dependent.

`ENVX` exposes the high seven bits of the envelope, not exact acoustic amplitude.
Sample energy, signed voice volumes, noise and the mixer also matter. `OUTX` is
an instantaneous, reduced-precision output sample before voice L/R volumes;
sparse UI-rate reads are not a waveform, RMS meter or FFT.

`P * 7.8125` is the nominal decoded-sample stepping rate in samples/second:
`32000 * P / 4096`. It is **not the sample's fundamental frequency**.
At `P=$1000`, a 100-sample-period waveform has a nominal 320 Hz fundamental,
not 32 kHz. Sample content/tuning, pitch modulation and noise must be considered.
The existing BRR-profile model already addresses more than a pitch-only meter.

`KON` reads are not a lossless queue of note-on events. `ENDX` is a sticky
sample-end/loop flag, not a general new-note indicator. Accurate trigger history
needs observations of the relevant writes/events, and repeated key-ons or short
events can be missed by low-rate register polling.

### A snapshot has no standardized subsong interface

An SPC captures one running machine state; it need not contain exactly one
song's assets. Some games keep several sequences resident, others require new
sequence/sample uploads. There is no justified universal "95%" figure here.
Missing ROM assets or future main-CPU traffic cannot be recovered from a
snapshot alone.

Loading another complete snapshot is our normal switching mechanism. The
difficult step is obtaining SPC cooperation to stop the old driver and enter
the real IPL. Writing `$2140..$2143` is communication, not an unconditional APU
reset. A stopped or uncooperative driver can require a system reset.

### Blank memory and a timer-read opcode are candidates, not proofs

Zero and FF bytes may be future sample buffers, data tables, stack space,
generated code or expanding/moving echo memory. An EDL value of zero still
requires care; the allocator conservatively reserves four echo bytes. A
sample-directory exclusion must also follow BRR sample/loop pointers.

A timer read clears its counter. A hook must preserve that side effect and
the driver's tick accounting, registers, flags, stack and DSP address.
Instruction boundaries, branch targets, direct page and relocatability matter.
A timer read found as raw bytes might be data, and not every playback system
must use a standard timer-polling scheduler. A tiny monitor's actual footprint
depends on preservation, protocol, scratch state and relocated instructions;
32-64 bytes is not a universal allowance for all requested controls.

### A cartridge FPGA cannot snoop the private APU bus

FXPAK Pro/SD2SNES is not a general solution for reading the console's internal
SPC700/DSP bus. The cartridge-facing bus and the APU's private bus are different.
At SD2SNES commit `24ae854c60207896f4fe87996e6bcded17b7d458`,
[`snes/spcplay.asm`](https://github.com/mrehkopf/sd2snes/blob/24ae854c60207896f4fe87996e6bcded17b7d458/snes/spcplay.asm)
loads SPC software with `spc700_load`. Its B-button exit requests an external
MCU/system reset to stop playback; it does not passively extract DSP telemetry.
This describes that inspected firmware path, not every firmware version.

## New rendered-audio experiment: echo and native rewrites

The existing service was installed normally on the local, user-owned
`smk-07.spc` (Mario Circuit), including its ordinary acceptance gate.
After three seconds of native playback, bounded service requests wrote mixer
registers and verified immediate readback. Audio windows were measured after
another half-second, not immediately at the acknowledgement.

| State | MVOL L/R | EVOL L/R at observation | One-second PCM RMS | PCM peak |
| --- | --- | --- | ---: | ---: |
| Baseline | 96 / 96 | 40 / 40 | -24.827 dBFS | 8425 |
| MVOL written to zero | 0 / 0 | 40 / 40 | -35.715 dBFS | 2842 |
| MVOL and EVOL all written to zero | 0 / 0 | **40 / 40 again** | -35.767 dBFS | 3035 |

The windows contain different musical passages, so this is not a controlled
gain-ratio measurement. It does establish audible output while MVOL stays zero.
Both EVOL-zero writes were acknowledged and initially read back as zero, but
native code restored them. A bounded DSP trace recorded one zero write and
1,080 nonzero writes to each EVOL register, with **zero dropped capture events**.
The final row is a failed mute attempt, not evidence that four persistently
zero mixer registers produce sound.

The accurate core's [mixer equation](../tools/snes_spc/SPC_DSP.cpp) independently
adds signed MVOL-scaled dry output and signed EVOL-scaled echo output.
The register-level volume tests in the earlier demo therefore establish MVOL
control, **not complete audible muting or echo-safe gain**.

The missing capability is persistent, signed four-register gain that preserves
native automation. A prospective adapter would retain the driver's unscaled
logical mixer values and apply user/fade gain to hardware values whenever
native writes occur. Native reads used in volume calculations may also need
logical-value shadowing to prevent double scaling. All relevant write paths,
including inline and indirect accesses, must be accounted for. Just decrementing
register bytes mishandles negative phase-inverted volumes and conflicts with
native updates. This has not been implemented or certified.

## How the supplied references help

* [SPC700 reference](https://wiki.superfamicom.org/spc700-reference):
  useful instruction/register documentation, especially clear-on-read timers,
  separate port directions and DSP access. It is not a proof that a particular
  hook or simplistic scheduling assumption is safe. Hardware-sensitive claims
  should also be checked against accurate-core behavior and hardware tests.
* [VGMPF driver list](https://vgmpf.com/Wiki/index.php?title=Super_Famicom/Super_NES_Sound_Driver_List):
  useful community provenance, branches and game associations, complementary
  to the [20-family VGMTrans catalogue](spc-families.md). It is not an
  executable signature database. Credits and some attributions are uncertain;
  neither developer name nor a version string establishes a byte-identical
  engine. This audit does not claim every list entry was imported or verified.
* [SPCdra](https://github.com/qwertymodo/SPCdra/tree/295b552f768eb23abf601c46e27a6d5d3e10a03b),
  inspected at `295b552f768eb23abf601c46e27a6d5d3e10a03b`, Apache-2.0:
  experimental Ghidra SPC loader and SPC700 Sleigh definitions, hardware
  symbols and manual indexing. Its README explicitly warns that a snapshot's
  saved PC is usually not the engine initialization entry point. It supplies
  a static-analysis workbench, not automatic playback tracing, sequence
  semantics, safe service installation or a universal driver recognizer.
  It was source-inspected here, not installed or validated against Ghidra.

## What an automated driver archive can realistically recover

The useful application is a **dynamic driver-analysis workbench**, not a
promise to decompile every function of every engine automatically.

There are two different kinds of "opcode":

1. The SPC700's fixed CPU instruction set, already emulated.
2. Engine-defined song/SFX commands read from data streams, whose dispatch,
   argument lengths and semantics differ between revisions.

The second category is what needs reconstruction. Execution can establish
which handler ran for an observed command and what it did; it cannot reveal
unexecuted command semantics or restore code/data missing from the snapshot.

### Reusable foundation

The existing fast probe reports executed PCs, branch targets, DSP-access and
port-read sites, recent instructions and observed untouched RAM runs. It is
not the accurate DSP: register-file emulation cannot resolve audio-dependent
behavior such as every DSP-status-driven path.

The accurate event capture records `(clock, kind, address, value)` for DSP writes,
CPU RAM writes and frame RAM changes, plus explicit overflow counts. A separate
opt-in [aggregated trace and archive](spc-archive.md) now attaches instruction PCs
and best-effort observed call context to DSP/I/O reads and writes and CPU RAM
writes, plus executed instruction windows and call/return edges. It does not
trace general RAM reads or prove complete function boundaries. Known-profile
expectations remain separate from observations, and no trace authorizes controls.

The macOS builder already has
[SPC playback](../macOS/SFCBuilder/Sources/SFCBuilder/SPCPlayer.swift) and an
[Inspect SPC report](../macOS/SFCBuilder/Sources/SPCBankCore/SPCInspector.swift).
The latter is snapshot inspection, not dynamic function discovery. The preview
uses Game_Music_Emu; research tracing currently uses the separate `snes_spc`
wrapper. A future UI needs to identify its backend and keep heavy analysis off
the audio callback.

### Archive contents and analysis flow

* Content-hash snapshots and retain provenance; exact duplicates need not be
  re-emulated. Cluster candidate related engines using executed code, structural
  signatures and behavior, not all 64 KB or developer names alone. Keep exact
  revisions and song states distinct, especially for self-modifying code.
* PC/context on DSP accesses, individual port/timer accesses, call/return edges
  and CPU RAM writes are implemented in the first archive milestone. General
  RAM reads and complete self-modifying-code history remain future work.
  Aggregate routine effects and cadence;
  bounded detailed traces should cover interesting windows rather than archive
  every instruction of every song.
* Infer scheduler boundaries, DSP-write helpers, all mixer-writer sites,
  native port handlers, sequence readers/dispatch tables, sample changes and
  potential uploaders. Classify labels as **observed** versus **inferred**.
* Combine evidence from multiple songs, sections and regions. One representative
  cannot cover all engine paths. Prioritize newly observed code/behavior rather
  than repeatedly analyzing the same revision's identical paths.
* Export trace-derived labels and entry points into SPCdra/Ghidra for static
  function analysis and annotations. Import observations back with their source
  hashes, addresses, execution windows and uncertainty, not as proven semantics.
* Keep resumable SQLite records for snapshots, candidate clusters, exact engine
  revisions, routines, effects, protocol hypotheses, experiments and results.
  Archive derived facts and references rather than redistribute the SPC corpus.
* Test proposed native commands or patches only in isolated, bounded emulator
  instances. Require original/patched audio checks, response timing, reset and
  full-ROM regression before promoting any exact revision to deployable support.

Capability records should distinguish `telemetry`, `reset`, `dry-master-gain`,
`echo-safe-gain` and `native-automation-preserved`, with separate observed,
host-validated, ROM-validated and hardware-validated evidence. Failed tests,
dropped events, timeouts and uncovered behavior remain first-class results.

**First milestone delivered:** the [headless scanner and evidence archive](spc-archive.md)
completed a 240-snapshot baseline, with all 345 configured routine expectations
observed and no dropped capture events. Browsing/playback, active experiments and
Ghidra integration were deferred at that milestone. The subsequent
[native experiment milestone](spc-native-experiments.md) now records positive and
negative command hypotheses and 214 successful Kart/Fox stack-return escapes at
two song ages. Full second-snapshot/ROM/hardware integration remains unverified.
Complete
function recovery and automatically safe universal patches remain out of reach
from arbitrary snapshots alone.
