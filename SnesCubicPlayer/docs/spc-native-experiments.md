# Archived native-command experiments

The [experiment runner](../tools/spc_experiments.py) extends the
[headless archive](spc-archive.md) with opt-in, exact-revision native probes.
The archive itself does not change player ROMs or automatically enable an
adapter. A separate opt-in ROM policy now implements the validated reset route.

## Run

```sh
python3 tools/spc_archive.py scan "/path/to/collection" \
  --db build/spc-evidence.sqlite --native-probes --jobs 2 \
  --probe-start-seconds 3 --out build/spc-native-probes-3s.json

python3 tools/spc_archive.py scan "/path/to/collection" \
  --db build/spc-evidence.sqlite --native-probes --jobs 2 \
  --probe-start-seconds 30 --out build/spc-native-probes-30s.json
```

Default scans remain observation-only. The research allowlist contains exact
FF6, Mario Kart, Star Fox and now FF4 fingerprints, not all Akao/N-SPC variants.
Other revisions receive a `skipped` record and no experimental commands.
FF4 is absent from the player's native-command adapter list. Its separate
experimental scheduler-service policy is described below; it does not use
the native discard receiver for reset.

Every probe/volume variant starts in a fresh emulator with the normalized
snapshot and hidden IPL-underlay RAM restored. Saved input-port values must
survive the initial warmup: some FF6 snapshots are still completing an upload.
Only after that warmup are all four input ports released to zero for 64 ms.
Commands therefore start at `probe-start + 0.064` seconds. Baseline scan
`--seconds`/`--warmup-seconds` are independent of this probe warmup.

Host writes carry absolute SPC-clock timestamps. Trace limits and per-worker
wall-clock timeouts still apply; large probe warmups may need a larger
`--timeout`. These subprocesses are not an OS security sandbox.

## The important finding: upload-ready is not arbitrary code execution

`native-upload-entry` sends only the allowlisted native request:

* FF6: port 1 = `$F0`, then port 0 = `$FF`.
* Mario Kart: port 0 = `$1F`.
* Star Fox: port 0 = `$FF`.

It polls for `$AA/$BB`, uploads an original nine-byte canary at `$0200`, then
requests execution of that address. A supported observation requires the native
command-reader PC, matching uploaded bytes, executed canary instructions and
the canary's output-port signature, not just an acknowledgement.

FF6 executes that canary through the real IPL. Both other engines accept data
but **return to their original driver instead of jumping to the uploaded
address**. The hypothesis is explicitly rejected even though `$AA/$BB` appeared.

## Experimental return-to-IPL escape

The two returning upload loops offer a different takeover route:

1. Use the uploader's indirect stores to write `$6C/$60` to hardware `$F2/$F3`.
   Verify DSP mute and echo-write-disable before uploading the scratch code.
2. Upload an original trampoline at `$0202`. It also disables echo/mutes, maps
   the real IPL and jumps to `$FFC0`.
3. Upload `$02` to all 256 stack bytes. The studied upload loops do not use the
   stack during transfer and end with `RET`. Any return-word alignment then
   points to `$0202`; the host does not need to discover the live stack pointer.
4. Finish the native transfer. Require actual trampoline execution, mapped IPL,
   execution of the real IPL's entry bytes, and its `$AA/$BB` response.
5. Through that IPL, upload a second canary at `$0300` and require both its
   execution and output signature.

This is deliberately destructive **only after a skip/reset request**. It
sacrifices the old stack and scratch RAM; it cannot resume the old song. It is
not an always-running hook and does not add steady-state playback CPU overhead.
The experimental instance is discarded afterward.

Sources are the pinned [Mario Kart and Star Fox studies](spc-kart-fox.md).
The uploader-to-I/O writes and uniform-stack return redirect are experiments,
not claims made by those reference projects.

## FF6 paired relative-volume experiment

`ff6-relative-volume` runs baseline, mute, half and full in four fresh instances.
It reuses the native adapter's `$81` command, checks the reply and observed
`CheckInterrupts` command read, then checks RAM `$A6` throughout the measurement
window. All variants measure exactly the same clock interval: 0.5-1.0 seconds
after their shared command time.

A supported result requires an audible baseline (at least -60 dBFS), sustained
expected driver-volume values, at least 12 dB mute attenuation, at least 3 dB
non-silent half attenuation, and full output within 1 dB of baseline.
These are bounded native-gain checks, **not bit-exact transformed-audio checks**.
Reply polling is in 32-clock chunks, not exact bus-write latency.

For Dancing Mad at the three-second warmup:

| Variant | RMS dBFS |
| --- | ---: |
| Paired baseline | -23.358 |
| Native mute | -45.824 |
| Native half | -29.561 |
| Native full | -23.350 |

The mute residual is not zero. Native volume replaces the driver's volume
envelope; this is not independent, automation-preserving, echo-safe global gain.
Silent baselines are inconclusive; insufficient attenuation, overwritten state
and missing command evidence are rejected rather than promoted.

## Verified corpus results

The 240-snapshot research collection was checked at both 3 and 30 seconds:

| Probe | Per warmup | Result |
| --- | ---: | --- |
| Kart direct native upload-and-execute | 52 | 52 rejected |
| Fox direct native upload-and-execute | 55 | 55 rejected |
| Kart stack-return IPL escape + second canary | 52 | 52 supported |
| Fox stack-return IPL escape + second canary | 55 | 55 supported |
| FF6 direct IPL/canary | 7 | 7 supported |
| FF6 paired relative volume | 7 | 7 supported |
| Other exact revisions / unknown controls | 126 | 126 skipped |

Each warmup produced 121 supported, 107 rejected and 126 skipped experiment
records, with no inconclusive or truncated records. All 240 baseline captures
also completed without errors/dropped observations. Of the 126 skipped
snapshots, 109 had no recognized exact revision.

Across both warmups, all **214** stack-return attempts reached the real IPL
and ran the second canary. Observed command-to-IPL-ready time ranged from
**17.125 to 61.969 ms**, including the native request and uploads, but excluding
the preceding 64 ms idle-port release. This is measured finite coverage, not
a universal latency bound.

The original collection's Corneria and Asteroid/Venom snapshots passed this
escape despite their rejection by the earlier continuously running service
audio gate. That does not retroactively validate those service patches.
The full Python suite passed **218 tests**, with all optional local fixtures.
Version-1 upgrade/rollback, no-command unknowns, mutation rejection, paired
audio thresholds, incomplete traces and bounded protocol timeouts are covered.

## Archive interpretation and remaining work

Schema version 2 transactionally adds `experiments` to version 1 without deleting
old analyses. Each experiment stores its outcome, metrics, provenance, all host
writes and per-variant raw aggregated traces. Reports omit bulky raw traces and
host-write journals; those remain in SQLite. Configurations/source versions
retain separate attempts, not additional unique snapshots.

```sql
SELECT a.id,e.name,e.outcome,e.result
FROM experiments e JOIN analyses a ON a.id=e.analysis_id
WHERE e.name='stack-return-ipl';
```

`supported`, `rejected`, `inconclusive`, `skipped` and `truncated` describe the
specific experimental hypothesis. Negative hypotheses are printed and archived,
not runtime failures. CLI success means research processing completed; rejected
or inconclusive hypotheses do not by themselves make it nonzero. Runtime errors
and incomplete/truncated traces do. A truncated experiment also makes its entire
attempt truncated, so existing `--retry-errors` semantics remain applicable.
Completed negative results resume normally.

Both analysis and experiment tables enforce `control_authorized=0`.
Archive completion remains distinct from the subsequent ROM integration below.
[Trace-seeded Ghidra integration](spc-archive.md#local-ghidra-setup-and-execution)
is now implemented. Automatic semantic recovery and arbitrary command fuzzing
remain deferred.

## Source-verified FF4 experiments

The next native-control study compared **1,894 mnemonic-labelled instructions**
from a [pinned FF4 disassembly][ff4-source] against 72 user-owned snapshots:
seven original-collection songs and 65 additional FF4 snapshots. All instruction
bytes agree. The source's RAM map identifies `$0800..$19A8` as program code;
the experiment runner requires SHA256
`ab639a6db0f2bf02b6d9f2b0966c2b9f85ef9b8fe5f4442900e7584390d49d75`
over that entire code/table image. Table rows are not misinterpreted as source
instructions. One-byte mutations at the beginning, reset handler and final
code/table byte are regression-tested as unapproved, with no emulator/commands.

[ff4-source]: https://github.com/everything8215/ff4/blob/a360e2ea7ddc0dc5223bea1db74ebd1a9967280b/notes/ff4-spc.asm

```sh
python3 tools/spc_archive.py scan /path/to/ff4 /path/to/other/collections \
  --db build/spc-evidence.sqlite --native-probes --probe-start-seconds 3 \
  --timeout 60 --jobs 2 --out build/ff4-research/probes-3s.json
# Repeat with --probe-start-seconds 30 and a different report path.
```

### `$FF` reset is not song switching

The source-defined reader at `$13C2` dispatches `$FF` to `$1782`, which keys
off voices and replies `$AA/$BB`. However, this is **not real IPL**. Its receiver
acknowledges `$CC`, then successive byte tokens, but reads/discards port-1 data
without an address or ARAM store. A nonconsecutive token with port 1 zero ends
the transfer; another host edge releases cleanup at `$17BD`. That cleanup clears
the sequence pointers and returns to the original driver.

The bounded experiment sends an original canary's bytes through this receiver,
completes its actual handshake, and independently requires observed command read,
discard instructions, cleanup execution, unchanged prospective canary destination,
cleared pointers and unchanged complete code image. It records real-IPL and
canary-execution evidence separately, not merely a reply.

All **144 attempts** (72 snapshots at two ages) verified native stop, zero PCM
after settling, no executed real IPL and no executed canary. The reset-to-IPL
hypothesis is therefore **rejected**, not promoted into a skip adapter. Initial
reset-ready latency ranged from 0.156 to 3.031 ms across these attempts, excluding
transfer/cleanup and the prior idle release; this is finite observed coverage.

### Native fixed gain and fade, not arbitrary volume

The source defines:

| Command | Handler | Effect |
| --- | --- | --- |
| `$86` | `$16F9` | Fast fade to zero song-volume envelope |
| `$8A` | `$1742` | Set song-volume envelope to `$4000` |
| `$88` | `$1729` | Set song-volume envelope to `$FFFF` |

Unlike FF6, these commands require the host to release port 0 after its matching
reply; the handler then clears the reply and changes state. Each variant starts
in a fresh normalized snapshot and measures the same 0.5-second PCM interval
three seconds after command time, allowing the native fade to settle.

Checks require command-reader and specific handler execution, acknowledgement,
unchanged code, expected volume and zero fade rate at every sampled frame.
An audible paired baseline must exceed -60 dBFS. Fade must attenuate at least
12 dB; quarter must remain non-silent and attenuate at least 6 dB; full must
match baseline within 1 dB. These thresholds do not establish sample-exact scaling,
perfect silence or continuous monitoring between sampled frames. Native echo
registers are recorded without assuming they follow the envelope.

| Start age | Supported gain hypotheses | Rejected | Inconclusive |
| --- | ---: | ---: | ---: |
| 3 seconds | 61 | 3 | 8 |
| 30 seconds | 57 | 2 | 13 |

56 snapshots passed at both ages. Quiet/completed windows remain inconclusive.
SFX snapshots `$s14/$s15/$s16` failed one or more paired gain checks at three
seconds; `$s14/$s16` still failed at thirty seconds. Setting a song envelope
does not necessarily attenuate SFX, and full-volume commands can revive music
whose baseline envelope was zero. Results retain these cases rather than
claiming universal FF4 volume. Commands replace native volume/fade state, not
an independent user-gain stage; no 17-level player volume mapping is supplied.

### Persistence and next gate

Both batches covered 305 unique snapshots including FF4 and the previous corpus:
610 complete analyses, zero errors/truncations/dropped observations. Each batch
retained the earlier FF6 gain/reset and Kart/Fox escape outcomes; 119 other
revisions received no commands. Both configurations resumed all 305 without
new captures. The archive now retains 2,054 analyses and 2,398 experimental
hypotheses; all 1,444 older analyses and 1,416 older experiment records remain.
All authorization fields remain false.

`build/ff4-research/validation.json` contains source provenance, per-snapshot
metrics, negative/inconclusive outcomes, resume checks and the next research
candidate. The suite ran 233 tests: 232 passed and one optional original-ROM
fixture was unavailable. Available real-SPC fixtures ran.

No player adapter, assembly, builder policy or delivered ROM changed. A useful
FF4 skipping adapter still needs a service/takeover route. The source-confirmed
post-timer boundary at `$089C` and native command reader `$13C2` are candidates
for an isolated scheduler-service study, not approved patch sites. Preserve
timer/PSW/displaced instructions, isolate native ports, protect actual RAM/sample/
echo usage and verify active telemetry/audio plus complete second-SPC loading
before experimental ROM and actual-hardware acceptance.

## Isolated FF4 scheduler service

```sh
python3 tools/spc_archive.py scan /path/to/ff4 /path/to/other/collections \
  --db build/spc-evidence.sqlite --service-probes --probe-start-seconds 3 \
  --timeout 90 --jobs 2 --out build/ff4-research/service-3s.json
# Repeat at --probe-start-seconds 30.
```

This is a separate opt-in research mode. `FF4_SCHEDULER` is excluded from default
`SCHEDULERS`; normal identification, native adapters and build policies do not
enable it. It matches the complete source-verified FF4 code/table fingerprint
and exact timer/polling bytes. Research identification/installation requires
`experimental=True`.

The isolated instance substitutes the `$13C2` input read with a read of the
source-defined zero byte `$00`, disabling original game-command dispatch.
The service intercepts the relocatable four-byte polling prefix at `$13C2`,
preserves displaced operations and uses the existing register/PSW/DSP-address
restoration and direct-page-zero fast-idle implementation. The timer read at
`$0893` and its saved PSW remain untouched. This is a custom player instance,
not a patch that retains the game's host command interface.

Placement reuses the existing six-minute CPU RAM-read/write probe, reachable
instruction/branch guards, sample/directory and echo reservations. It is finite
coverage, not proof that RAM will remain unused forever. The study compares
**original** versus patched audio, not merely a port-neutralized reference.
It uses the existing strict thresholds: at most 1 dB mean level error,
correlation at least 0.95, zero audible-to-silent stalls, at most 50 ms measured
drift, and no unacknowledged 30 Hz requests in the 120-second active window.

Independent control evidence includes 32 timed exchanges over all eight voices,
observed reads of each voice's ENVX/OUTX registers, actual mapped/executed IPL,
and an uploaded original canary with verified bytes, execution and output
signature. The canary is **not a complete second SPC**; full snapshot loading
and ROM/hardware integration remain separate gates. Raw traces and host writes
are archived, including unsuccessful attempts.

The post-timer boundary `$089C` was tried first and rejected. Tests of the timer
read itself, DSP writer and dual note/update boundaries likewise retained failed
audio/response evidence. A traced long sequence-processing burst delayed a
polling reply beyond the 16,384-clock budget; adding more frequent services
bounded response but could slow native timing beyond the audio gate. Those
gates were not relaxed to make candidates pass.

The final research profile uses the single polling boundary, with per-song
acceptance rather than blanket FF4 approval. No default ROM profile, assembler
code, continuous gain implementation or delivered ROM is changed by this
research mode.

The archived two-age study covered 305 unique snapshots. At each age, all 72 FF4
instances passed the control-only checks, but only **42 passed the combined
control/audio gate**; 30 were rejected. Passing sets were identical at 3 and
30 seconds. Of the seven original songs, Within the Giant, Illusionary World,
Land of Dwarves and The Dreadful Fight passed; The Final Battle, Dancing
Calcobrina and Mt. Ordeals remain excluded. Reaching IPL alone did not rescue
their failed audio/response gates.

All 144 FF4 attempts observed every voice's ENVX/OUTX reads and executed the
uploaded canary through real IPL. ENVX changed during the brief telemetry sample
for 68 snapshots at three seconds and 60 at thirty seconds; short or completed
effects need not show motion in that particular sample.

Both batches completed with zero errors/truncations/dropped observations, and
233 other revisions per batch received no patch/commands. All 610 baseline
statistics and executed-PC/hit lists matched the preceding captures. Both
service configurations resumed all 305 snapshots without new work. The archive
now retains 2,664 analyses and 3,008 experiment records; the prior 2,054 analyses
and 2,398 records remain intact with authorization false.

`build/ff4-research/service-validation.json` preserves per-snapshot gates,
rejected alternatives, telemetry, source provenance, resume checks and limits.
The suite ran 236 tests: 235 passed, one optional original-ROM fixture was
unavailable. The delivered 122-song native-reset ROM's hash is unchanged.

At this research milestone the next gate was complete second-SPC loading, not
merely canary execution. The experimental ROM results below now cover that
gate; actual-hardware tests and independent persistent gain remain separate.
Whole-collection
[deployment scope](spc-archive.md#whole-collection-deployment-scope) remains
resumable local research, with per-revision/per-song exclusions.

## Experimental FF4 complete-SPC ROM

```sh
make ocp-ff4-rom SPC_DIR=/path/to/spcs
# Multiple inputs are supported:
python3 tools/build_rom.py /path/to/ff4 /path/to/other/spcs \
  --mode hirom --codec none --hook-policy ff4-experimental \
  --require-controls --ocp-font assets/fonts/font8x8.inc.c \
  --out build/OCP_FF4_Service_Experimental_HiROM.sfc --json
```

This explicit policy extends `native-experimental`; safe, audio, adaptive and
native-experimental selection defaults remain unchanged. Each FF4 installation
still runs the memory/reachability and strict active audio/response gates.
The full collection reaccepted exactly 42 of the 72 studied FF4 snapshots and
excluded all 30 failures, including The Final Battle, Dancing Calcobrina and
Mt. Ordeals. Three cross-driver records (FF6, Kart and Fox) make 45 total.

Record adapter byte `$01BD` value **4** is a fixed-gain FF4 *service capability
marker*, not a native reset protocol. Hook byte 7 retains live telemetry and
bounded slow-scheduler waits. Outgoing FF4 sends the existing service's IPL
request; the normal transport uploads all snapshot RAM/DSP/CPU state.
The incoming FF4 snapshot preserves its natural mixer levels even after FF6
user-gain adjustment, starts without `LOAD_MUTE`, and does not receive DSP
volume writes or automatic fade-in/out. The UI renders `FIXED VOLUME` and ignores
volume input while retaining live, sample/pitch/envelope-derived bars (not FFT
or a precomputed spectrum timeline). Independent echo-safe gain is not claimed.

Headless Mesen validation uses the ROM blocks themselves as the incoming code/
BRR reference, not staging WRAM or a canary. It checks the source-verified
complete code/table span, active BRR bytes, actual voice activity, changing
live bars, absence of an FF4 timeline, complete-upload success, fixed-volume
text/input and FF6 gain across forward, reverse, automatic and repeated loads.
Consecutive same-track FF4 reloads are also exercised.
The final sweep passed **95 complete-load/playback checks and 94 transitions**,
including 5,764 active BRR checks and 5,474 FF4 sample-directory checks. Same-track
tests require the timer reset performed only after a successful upload, avoiding
a false pass from the previous track's unchanged playing index.

Two injected faults remain explicit and bounded:

- A hung, previously confirmed FF4 service fails the real IPL upload wait with
  `ERR3`, clears playback/transfer success and leaves cursor input responsive.
- Removing the FF4 polling service and rechecking it yields rendered `ERR8`,
  clears live capability, and prevents manual/automatic switching from treating
  marker 4 as a native reset adapter. Cursor/prefetch operation remains responsive.

Build/exclusion, ROM checks and hashes are retained in
`build/ff4-research/rom-validation.json`. The evidence archive's authorization
fields remain false. The prior 122-record native-reset ROM remains unchanged.

### Physical SNES / flashcart checklist

Physical hardware has **not** been tested. Use the replacement HiROM experimental
ROM; preserve the previous ROM. Test builds now default to HiROM because the
target flashcart cannot run 8 MB ExHiROM. Its 6 MB ExHiROM support is not support
for the builder's existing 8 MB mapping.

1. Start several FF4 tracks and verify music and moving bars in the text view.
2. Switch FF4 to FF4 and back, then across FF6/Kart/Fox; reload the same track.
3. Let an FF4 track reach its automatic transition, and try playlist/repeat modes.
4. Reduce FF6 volume, switch to FF4, and confirm natural volume, `FIXED VOLUME`
   and ignored FF4 volume input. Do not expect FF4 fades.
5. Listen for altered tempo, stalls, clicks or missing echo; test long playback.
   Record flashcart, console region, track/transition and any displayed `ERRn`.

These are user-run acceptance checks, not emulator evidence of hardware success.

### Independent global gain research

The expanded decompilation/trace work distinguishes two write paths in this
exact revision:

- `$10E9` is the shared register writer, with the actual `$F3` write at `$10EB`.
  The six FF4 cluster representatives all observed echo-volume `$2C/$3C` writes
  there during their baseline captures.
- Voice left/right volumes are written **directly at `$1379`**, outside that
  helper. Pinned source `$1377 MOV $F2,A` / `$1379 MOV $F3,Y` and all six
  representatives' actual DSP-write observations agree, including SFX voices.

A shared-helper intercept cannot own every **per-voice** volume register.
However, global output gain does not need to intercept those voice/SFX writes:
signed MVOL scales the dry mix, and signed EVOL independently scales echo.
Both must survive native rewrites; native voice envelopes remain untouched.

`tools/ff4_gain.py` implements a separate, revision-locked research kernel.
Its six-minute placement probe protects samples, directory, echo and the
entire known FF4 code/table image. Only the isolated scheduler boundary and
eight source-verified global-writer CALLs are patched:
`$0819/$081E/$0846/$084B/$087D/$0882/$10A6/$10AB`.
Other DSP writes still use the original helper. At the scheduler boundary,
gain commands atomically select full, half, mute or general signed-scaling
CALL targets. The original pilot recorded an unscaled shadow at full gain;
the current kernel instead restores native CALL destinations, avoiding that
overhead. Every transition from full gain refreshes shadows from the actual
DSP; optimized half/mute paths avoid unnecessary arithmetic.

Commands `$80..$90` on port 0 select levels 0..16. A fresh port-1 token must
also be returned on port 2; a stale acknowledgement is not enough. Telemetry
uses read-only port-3 exchanges. The generic raw DSP-write exchange bypasses
the shadows: the isolated ROM volume path uses gain commands, never raw
global mixer writes.

Run locally with a user-owned snapshot and the private IPL fixture:

```sh
python3 tools/ff4_gain.py /path/to/song.spc --seconds 120 \
  --start-seconds 3 --out build/ff4-research/gain-age3.json
# Repeat with --start-seconds 30 and a different output.
```

The final pilot covers four original music snapshots at ages 3 and 30:

| Snapshot | Age 3 | Age 30 |
| --- | --- | --- |
| Within the Giant | Rejected | Rejected |
| Illusionary World | Rejected | Rejected |
| Land of Dwarves | Supported research hypothesis | Supported research hypothesis |
| The Dreadful Fight | Supported research hypothesis | Rejected |

Land of Dwarves passed 120-second full/half/mute PCM gates at both ages:
half gain was approximately -6.060 dB, mute PCM was exactly zero, and measured
drift was at most 10 ms. The pilot retains the other tracks' full-gain or
half-gain audio/timing failures; thresholds were not relaxed.
Half-gain timing compares the envelope after compensating its expected
-6.0206 dB attenuation, so quieter output is not itself counted as a stall.
Active telemetry audio now starts at the requested age in both runs.

Across the eight cases, the short command/recovery audits retained 13,396
global writes with zero scaling discrepancies and zero dropped events.
All 17 levels had acknowledged, audited writes. Same-instance half/mute/full
recovery rendered audible PCM; all eight cases retained telemetry reads while
muted/attenuated, then actual IPL execution and canary upload/execution from
mute. The evidence includes source/image hashes, host writes, replayable
global-write events and aggregated control traces.

An instrumentation bug initially dropped valid writes with negative
frame-relative clocks. The shim now validates their rebased absolute clocks;
1-, 32- and 1024-clock synthetic runs retain identical RAM/DSP write sequences.
Invalid timestamps and capture overflow still invalidate evidence.

Results are in `build/ff4-research/gain-final-age3.json`,
`gain-final-age30.json` and the independently replay-checked
`gain-validation.json`. Directly dependent regression tests: 72 run,
64 passed, eight optional fixtures skipped.
This is **not** validation of all 72 FF4 snapshots, all SFX, long PCM at every
intermediate level, or an authorized adapter. The write audit spans the short
command/recovery run, not the entire 120-second PCM capture.
The fixed-volume HiROM test ROM was not rebuilt or changed. These are the
original pilot results; the current isolated gain ROM is described below.

### Isolated adjustable-gain HiROM

The new kernel leaves all eight native mixer CALLs untouched at level 16,
refreshing shadows when leaving full gain. Full/half PCM capture starts are
aligned to the same command-clock budget rather than different reply times.
No original audio thresholds were relaxed.

The half-gain comparison now uses a **cycle-free native DSP reference**:
the shim scales actual MVOL/EVOL writes with the same signed integer
rounding, without injected SPC instructions. This distinguishes coefficient
quantization from added driver timing overhead. Native full-volume PCM was
byte-identical with/without the reference for three 20-second captures.
The old ideal -6.0206 dB comparison is retained as `half_ideal_shape`.
The new reference still rejects the age-30 quiet-block/timing failures.

Initial isolated-kernel 120-second gates at ages 3 and 30 (historical):

| Snapshot | Age 3 | Age 30 |
| --- | --- | --- |
| Within the Giant | Rejected: half audio/timing | Rejected: full and half audio/timing |
| Illusionary World | Passed | Rejected: half timing |
| Land of Dwarves | Passed | Passed |
| The Dreadful Fight | Passed | Rejected: half timing |

At that stage, only Land of Dwarves was in the explicit snapshot allowlist:
`5095820d3e68846f73f1ffa381475878d72c501ded36315008d8b3bc3abd0456`.
Its half-reference level errors were 0.793/0.940 dB, correlations
0.9934/0.9591, drift 30 ms and zero stalled blocks. All 17 signed levels,
native rewrites, telemetry, exactly silent mute, audible recovery and actual
IPL/canary execution passed. Long audio at every intermediate level,
all SFX, other snapshots and hardware remain unvalidated.
The actual muted-start ROM kernel also passed separate 120-second full/half
comparisons after 3 and 30 seconds of mute: level errors 0.541..0.934 dB,
correlations 0.9601..0.9984, drift at most 30 ms, and zero stalled blocks.

`ff4-gain-experimental` stores capability ID 5; fixed FF4 remains ID 4.
Unaccepted exact-revision FF4 inputs fail explicitly. Accepted input parts
must match the validated snapshot, and protected placement is checked again.
The ROM image starts with all four global mixer registers muted and native
unscaled shadows intact. Mixer CALLs initially route through mute writers,
then fresh-token commands own dry/echo gain and fades. The loader must not
independently zero or rescale those shadows. FFT timelines use the original
snapshot DSP state, not the muted upload image.

The previous `build/deprecated/OCP_FF4_Gain_Refresh_LZSS_HiROM.sfc` is a genuine 4 MB
HiROM, LZSS-compressed, with Land of Dwarves and FF6/The Fierce Battle.
Mesen checks full incoming code/BRR restoration, all levels and repeated
mute/recovery, fresh tokens, muted cross-family skips, same-song reloads,
automatic switching and live-service confirmation. The Mode 7 check passed
six scroll wraps and three switches, with gain snapshots confirmed unmuted
after scene loads. Injected missing gain replies kept the command pending,
released the request at each timeout, rendered `ERR4`, allowed navigation
and recovered after the dispatcher was restored.
Older hardware-test ROMs retain their original bytes in `build/deprecated/`.
Research results still keep `control_authorized=false`; this opt-in,
emulator-tested ROM with reported hardware success is not blanket FF4 certification.

Evidence: `gain-quantized-age3.json`, `gain-quantized-age30.json`,
`gain-reference-transparency.json`, `gain-focused-tests.log`,
`gain-muted-start-audio.json`, `gain-hirom-controls.log`,
`gain-hirom-scene.log` and `gain-hirom-timeout.log`, all under
`build/ff4-research/`.

### Snapshot-gated gain expansion

The gain-specific idle path now reaches the native continuation directly,
preserving native X, flags and `$8F`; the complete installed detour adds at most
13 clocks in the focused idle regression. Partial/half writers restore A from
their raw shadows rather than redundant stack saves; mute uses a flag-neutral
immediate DSP zero write. The generic driver hook and fixed FF4 policy are unchanged.
Neither the experimental zero-timer gate nor the direct-caller patch was adopted.

Production-kernel 120-second gates, with unchanged thresholds:

| Snapshot | Age 3 | Age 30 | Adjustable-gain policy |
| --- | --- | --- | --- |
| Within the Giant | Rejected: half reference level error 1.036 dB | Passed | Excluded |
| Illusionary World | Passed | Rejected: 10 ms stalled block | Excluded |
| Land of Dwarves | Passed | Passed | Exact snapshot accepted |
| The Dreadful Fight | Passed | Passed | Exact snapshot accepted |

The Dreadful Fight adds only snapshot
`c6c30dc2502a2852a2c0440f6c7b863ff03c7fd99788a12724207613f0137638`;
Land of Dwarves retains the hash above. Dreadful Fight half-reference errors
were 0.079/0.080 dB, correlations 0.9999 and drift/stall zero. Both accepted
snapshots passed all 17 short level audits, native rewrite checks, live telemetry,
exact-zero mute, audible recovery and actual IPL/canary execution at both ages.
The actual muted-install images separately passed full/half 120-second captures
after 3/30 seconds of mute: errors at most 0.761 dB, correlation at least 0.9803,
drift at most 20 ms and no stalled blocks. All four mute captures had PCM peak zero.
No threshold, near-silence failure or delayed onset was waived.

`build/OCP_FF4_Gain_Expanded_LZSS_HiROM.sfc` is a separate 4 MB LZSS HiROM
containing the two accepted FF4 snapshots and FF6/The Fierce Battle.
All 195 decoded blocks match the installed snapshots. Mesen passed eleven
transitions, both gain records, repeated mute/recovery, sample/code restoration,
lost-reply error/navigation/recovery, FFT/codec checks and gradual spectrum release.
Mode 7 passed 7,533 frames, six wraps, three switches and 109 geometry checks
with no errors; rendered boundary change stayed below the existing threshold.
The focused suite passed 57 tests with three optional skips; the new snapshot's
muted-install regression also passed separately.

Evidence under `build/ff4-research/`: `gain-expansion-age3.json`,
`gain-expansion-age30.json`, `gain-expansion-muted-audio.json`,
`gain-expanded-validation.json` and the `gain-expanded-*.log` files.
The validation manifest binds final source/kernel/IPL provenance, emitted-image
hashes, exact snapshots and the delivered ROM. Research authorization remains
`control_authorized=false`.

Subsequent hardware feedback confirms adjustable volume on all three songs in
this expanded build. It also reports the new-song clock and FF6 wrap-fade bugs
addressed by the next batch below. Long PCM at every
intermediate level, all SFX and other FF4 snapshots remain unvalidated.
The 45-song fixed-service ROM is unchanged. Its hardware-confirmed two-song
gain companion is preserved byte-for-byte under `build/deprecated/`, not overwritten.

### Larger gain and native-pause batch

The next batch tests fourteen additional FF4 music snapshots with unchanged
120-second, age-3/age-30 ordinary gain gates. Seven pass those gates; Fight 2
then fails the separate age-30 muted-install gate and remains excluded.
Six additional exact snapshots pass both ordinary and muted-install ages:
The Prelude, Kingdom Baron, Theme of Love, Welcome to Our Town!, Main Theme,
and Another Moon. Together with Land of Dwarves and The Dreadful Fight, these
are the eight allowlisted hashes in `tools/ff4_gain.py`. Red Wings, Fight 1,
Into the Darkness, Rydia, Mystic Mysidia, The Airship and Somewhere in the World
remain excluded, as do Within the Giant and Illusionary World. No audio
threshold or exact-zero FF4 mute requirement was relaxed.

`build/OCP_Driver_Batch_LZSS_HiROM.sfc` contains those eight FF4 snapshots followed
by seven revision-locked FF6 snapshots: The Fierce Battle, Dancing Mad Full,
The Magic House, Searching for Friends, New Continent, Grand Finale part 2 and
The Wedding Waltz-Duel part 4. All fifteen support adjustable volume and complete
SPC switching. This is a genuine 4 MB HiROM/LZSS, not an ExHiROM.

Start issues native FF6 `$F5` musical-position pause/resume. At ages 3 and 30,
all seven snapshots preserve musical durations and the tempo accumulator, zero
their voice volumes and recover audible playback. The native paused DSP still
has a 1-2-count echo limit-cycle residue, below the existing -60 dBFS audible
floor; this is **not digital-zero PCM or a frozen DSP**. The failed digital-zero
diagnostic remains in `ff6-native-pause-digital-zero-diagnostic.json`; separate
musical-pause evidence is in `ff6-native-pause-batch.json`.

FF4 Start is explicitly mute-only: user gain is preserved, dry and echo outputs
are zero, spectrum clears, and the song clock continues. Native FF6 pause freezes
elapsed/auto-advance/fade and spectrum-timeline clocks. Unsupported generic and
reset-only paths still report an error; universal mute-only support is not claimed.
The batch includes only the two supported Start paths.

New loads reset elapsed seconds and exclude upload time. FF6 fade-out uses its
actual native volume capability, not unavailable live-spectrum capability,
including last-to-first wrap. D-pad Left/Right steers the Mode 7 floor through
nine bounded orientations using paired A/B and C/D HDMA tables. Staging remains
on DMA channel 6 and OAM on channel 7. Load-active remains set until the completed
snapshot is ready, including blocking upload; scene tests wait for playback/fade
readiness instead of sending a short button pulse during that upload.
The paired matrix tables exposed a real burst-transfer hazard: HDMA can steal
CPU cycles between the four APU port writes, corrupting incoming SPC code even
when the upload reports success. That batch briefly forced the scene blank with HDMA
disabled during the blocking transfer; HDMA and display resumed at vblank.
Staging remains animated. Scene gain/timeouts and incoming-kernel comparisons
guard this failure rather than accepting command acknowledgements alone.

The larger OCP code uses only the included songs' number labels rather than
reserving all 999, keeping the player below the bank-0 header. Graphics constants
are generated source assignments rather than many command-line definitions.
The original centered projection and non-OCP number table are unchanged.

Evidence is under `build/ff4-research/`: `gain-batch-age3.json`,
`gain-batch-age30.json`, `gain-batch-muted-age3.json`, `gain-batch-muted-age30.json`,
the native-pause reports and `driver-batch-*.log`. Final ROM validation is bound
in `driver-batch-validation.json`. Research authorization remains
`control_authorized=false`. Subsequent user hardware feedback on this batch:
"All is good. I did not find any major bugs." This does not validate later builds.

### Visible transfers, manual fades and other-game research

The fifteen-song `OCP_Driver_Progress_LZSS_HiROM.sfc` retains the same admitted
snapshots; it does not add unvalidated game drivers. L/R now fade controllable
playback and wait for an acknowledged zero before switching, including FF6 wrap.
Paused/muted skips take the immediate path. Explicit selection cancels a pending
skip. New gain/receiver timeouts stay visible and do not claim a successful load.

Hardware feedback on this progress ROM confirmed that manual skipping fades,
but reported that fading alongside prefetch left an avoidable silent interval.
The follow-up `OCP_Expanded_Lists_LZSS_HiROM.sfc` retains the same fifteen admitted
snapshots and changes manual skipping to **stage, then fade, then upload**.
The queued target must match `PF_IDX` with `PF_READY=1` before fade-out starts;
zero still requires acknowledgement. Repeated L/R presses are coalesced.
The cold-prefetch test kept full fade level throughout 540 staging frames;
the warmed FF6 path had no staging wait. The final zero-to-loaded handoff still
took 133 frames (about 2.2 seconds) for the acknowledged complete-SPC upload.
That remaining gap is not claimed to be eliminated. A failed prefetch cancels
the queued skip, preserves current playback, reports `ERR9` and permits explicit retry.

The first Select now expands both text lists from ten to twenty rows. Ten visible
steps move the divider and LEFT/RIGHT labels downward; list navigation uses the
current height. All 64 playlist-slot labels are generated even for smaller ROMs.
Returning from Mode 7 clears the expanded footer, restores the compact spectrum
layout and keeps both cursors visible. `expanded_lists.lua` checks each rendered
step, extra songs, playlist slot 64 and restoration; `manual_skip.lua` and
`skip_prefetch_failure.lua` check cold/warm readiness, acknowledged fades,
paused/muted skips and error recovery. Final evidence is in
`build/ff4-research/expanded-lists-validation.json`. This follow-up remains
**hardware pending**; feedback on the preceding ROM is recorded separately.

The four-byte burst receiver is replaced by two data bytes on ports 0/1 and a
publication token on port 3. The receiver acknowledges only after both stores;
the sender has a bounded acknowledgement wait. Token wrap and all 65,024 bytes
are tested with delays between individual writes. Mode 7 can retain HDMA and the
display during upload: 8,660 scene frames, three switches and zero forced-blank
writes passed, as did 35 song transitions and 22 incoming gain-kernel comparisons.
The blocking transfer still briefly holds scene motion. Hardware testing is pending.

Spectrum row-contribution lookups preserve every height/cap while reducing
render work. The same full-panel impulse reaches VRAM in three frames versus
four for the hardware-tested baseline. Release remains gradual and mute/idle
clear immediately; the 15 Hz prerecorded FFT is not a live FFT.

`spc_services.study()` now exercises every recognized exact scheduler profile,
not just FF4. Requested start age is also passed to the long audio comparison;
previously that comparison could silently start at zero. Twenty bounded studies
covered ten snapshots at ages 3 and 30, retaining the existing audio, telemetry,
real-IPL and executed-canary gates. Four passed at both ages: 7th Saga's Fortress
City, Actraiser's Bloodpool / Casandora, and Cardmaster's Prologue to the Tale and
Shrine for the Worship of Chaos. The other six remain rejected. These are service
results, **not echo-safe gain, pause or ROM/hardware approval**.

Observation-seeded Ghidra analysis completed for representatives of all three
drivers (analysis IDs 2668, 2672, 2677), with no seeded instruction mismatches.
Observed native mixer boundaries:

| Exact representative | Global DSP write PC | Native shadows seen | Separate voice writer |
| --- | --- | --- | --- |
| 7th Saga / Fortress City | `$1017` | MVOL `$0A/$0B`, EVOL `$11/$12` | `$1026` |
| Actraiser / Bloodpool | `$0458` | EVOL `$61/$63`; no MVOL writes in the bounded trace | `$05BA` |
| Cardmaster / Shrine | `$0853` | EVOL `$61/$63`; no MVOL writes in the bounded trace | `$0A6C` |

These are observed writer/shadow targets for controlled gain experiments, not
command addresses. The stable port readers at `$0D55`, `$04B6`, `$08DD` remain
native control boundaries. The 7th Saga control decompilation contains an
overlapping-instruction warning, so its switch-like output is not a verified
command map. No guessed pause or gain commands are sent. Reports and individual
results persist in `build/spc-evidence.sqlite` and
`build/ff4-research/other-games-service-age{3,30}.json`, with seeded analysis in
`other-games-ghidra.json`. Authorization remains `control_authorized=false`.

### Hardware-feedback refresh

`build/OCP_Player_Refresh_LZSS_HiROM.sfc` keeps the 45-song fixed-service
collection separate from the two-song gain test. Both use 4 MB HiROM and LZSS.
Driver-hook reset now mutes/disables echo before IPL; restoration no longer
plays keyed DSP voices for 24 vblanks while the driver PC is suspended.
Original FLG is released only near final execution. Hidden DSP state is not
reconstructible from SPC registers alone, so residual mid-note startup artifacts
cannot be ruled out universally.

Hardware feedback on 2026-11-15 reports testing both refreshed ROMs:
song startup is cleaner, Mode 7 is now fine, and volume adjustment works for
Land of Dwarves and the FF6 reference (The Fierce Battle). These are user-reported
results for the tested builds/setup, not an exhaustive hardware regression.
No additional FF4 snapshots are promoted; full-range gain, mute/recovery and
fades retain their separate emulator evidence unless explicitly tested on hardware.
The build hashes and reported observations are recorded separately from automated
checks in `build/ff4-research/hardware-refresh-validation.json`.

Spectrum natural release is two lines per update, including zero targets;
explicit idle/mute clears without a tail. Mode 7 keeps the signed 13-bit VOFS
offset across ten-bit texture wraps. `spectrum_release.lua` checks a synthetic
in-memory FFT impulse, exact falloff and immediate hard silence.
`cubic_scene.lua` checks actual PPU offsets and captures boundary frames;
`check_mode7_boundaries.py` rejects abrupt rendered floor changes in those logs.
The old ROM reproduces both the abrupt release and rendered squish, while the
refresh passes. Only current player/gain ROMs remain at the build-folder top
level; deprecated `.sfc` builds are archived without moving source collections,
caches or research evidence.

## Opt-in complete-SPC ROM integration

```sh
make ocp-native-rom SPC_DIR=/path/to/spcs
# Or pass multiple collections to tools/build_rom.py:
python3 tools/build_rom.py /path/to/original /path/to/smk /path/to/sf \
  --mode hirom --fit-first --codec none --hook-policy native-experimental \
  --require-controls --ocp-font assets/fonts/font8x8.inc.c \
  --out build/OCP_Native_Reset_Collection.sfc --json
```

The new policy leaves the safe, audio and adaptive defaults unchanged. It uses
the complete existing Kart/Fox revision fingerprints, stores native adapter IDs
2/3 and leaves their playback RAM/code unpatched. Unsupported revisions do not
fall back to generic hot-site hooks. `--require-controls` excludes them.

On a skip, [the 65816 transport](../asm/ocp_native.s) releases the ports for four
vblanks, requests the native uploader and performs the stack-return escape.
It then calls the existing full snapshot loader: DSP, low/high RAM, stack,
ports and saved CPU registers are restored for the next SPC. Nothing is injected
into the incoming Kart/Fox playback engine. FF6 and existing scheduler services
retain their own reset paths; automatic/playlist selection now recognizes
native-controlled records as well as hooks.

All new reset waits are bounded. `ERR5` means missing native upload-ready,
`ERR6` a transfer acknowledgement timeout and `ERR7` missing escaped IPL-ready.
Failure clears transfer success and stops the load before the full uploader,
rather than pretending a different song started. A simulated hung SPC reported
`ERR5` after 104-106 test frames, including staging, and the UI remained responsive.
Such a deliberately hung SPC still requires reset; an error is not recovery.

Kart/Fox are **reset-only**, not arbitrary-gain adapters. They use precomputed
envelope timelines, not live DSP telemetry. The UI displays `FIXED VOLUME`,
ignores unsupported volume adjustments and restores their natural DSP master
volume even after a quieter FF6 track. They do not gain automatic fades.
FF6 retains its native volume command; the ROM now scales its unsigned envelope
correctly (initial `$FF` at half volume becomes `$7F`, not zero). The loader also
preserves FF6's DSP mixer levels so user gain is not applied twice on a new load.

The initial six-record full-ROM test passed 15 forward/backward/repeated
playbacks, including Bowser's Castle, the original Corneria and Asteroid/Venom,
and FF6, plus automatic advance. Actual changing bar heights and rendered
`FIXED VOLUME`/`ERR5` text were checked through WRAM/VRAM. Checks compare the
incoming native code and
active BRR blocks against ROM data, not staging RAM that prefetch can replace.
They also require DSP voice activity, moving bars, successful uploads and
correct gain behavior. Short jingles are held by the test while checking them;
automatic advance is exercised separately. The existing adaptive policy also
passed a freshly assembled eleven-record FF6/Cardmaster/Kart/Fox-service regression,
including six actual DSP mute/half/full mixer assertions.

The final **122-record** collection contains all 52 Kart and 55 Fox snapshots,
seven FF6 snapshots and eight older scheduler services. All **247 playback
checks** passed in the prescribed forward/backward/repeat order (246 actual
song-to-song transitions). This includes 227 complete native code-image checks,
12,986 active BRR-block comparisons and at least five observed bar-height
changes per playback. Fixed-volume labels, gain gating and unscaled native DSP
mixers were checked too. The full Python suite passed **221 tests**, zero skipped,
with all optional local fixtures enabled.

The generated `build/native-reset-validation.json` records the checks and ROM
SHA-256. The delivered `OCP_Native_Reset_122songs.sfc` hash is
`60204779abc3de9f7ad456237c7dc42f193e9a38362a7c7a78c364ac1ca65998`.
The existing Desktop 23-song demo was verified unchanged.

```sh
Mesen --testRunner tests/mesen/native_reset_controls.lua \
  build/OCP_Native_Reset_Collection.sfc --timeout=1800 --enableStdout \
  --snes.disableFrameSkipping=true --doNotSaveSettings
Mesen --testRunner tests/mesen/native_reset_timeout.lua \
  build/OCP_Native_Reset_Experimental_HiROM.sfc --timeout=120 --enableStdout \
  --snes.disableFrameSkipping=true --doNotSaveSettings
```

The fault-injection test expects Kart as record zero and at least three records,
as in the six-record mixed-driver fixture; do not use an arbitrary record order.

These are emulator checks, not bit-exact PCM equivalence, complete-song fidelity
certification or real-hardware testing. Hardware validation and live telemetry/
persistent echo-safe gain remain outstanding.
