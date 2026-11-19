# Headless SPC execution-evidence archive

The [scanner](../tools/spc_archive.py) runs unmodified snapshots in the accurate
SPC700/S-DSP core and stores bounded observations in SQLite. The
[inspector](../tools/spc_inspect.py) adds conservative candidate clustering and
local, observation-seeded Ghidra disassembly/decompilation. Neither is a
compatibility gate.
Default scans do not patch drivers or send experimental commands. Opt-in
[native-command experiments](spc-native-experiments.md) are now available; they
do not change ROM builds or authorize player controls.

## Run and resume

```sh
python3 tools/spc_archive.py scan "/path/to/spc collection" \
  --db build/spc-evidence.sqlite --seconds 3 --jobs 2 \
  --out build/spc-evidence-report.json

# The same inputs/configuration reuse completed observations.
python3 tools/spc_archive.py scan "/path/to/spc collection" \
  --db build/spc-evidence.sqlite --seconds 3 --jobs 2 \
  --out build/spc-evidence-resume.json

python3 tools/spc_archive.py report --db build/spc-evidence.sqlite \
  --out build/spc-evidence-all-configurations.json
```

Multiple input files/directories are accepted; directory discovery is recursive.
The accurate core builds on demand using `c++`. Like existing accurate-core
tools, it requires the local, ignored 64-byte IPL fixture described by
[`ipl_rom()`](../tools/spc_accurate.py). Do not redistribute that fixture or
user-owned SPC files.

Exact file SHA256 deduplicates identical files across paths. All source paths
remain recorded. Different headers/states remain separate snapshots; neither a
whole-RAM hash nor a song title establishes an engine revision. Known revisions
use existing exact code fingerprints; structural family hints stay separate.

Duration, warmup, observation cap, implementation-source hashes and IPL hash
identify each configuration. Changes create new analyses rather than erase old
results. Each worker verifies the input hash and checks implementation/IPL hashes
before and after capture. A changed input is an explicit error.

`--warmup-seconds` runs before tracing. `--max-sites` defaults to 20,000 distinct
observation/context keys. Every executed PC has a separate fixed-size counter.
`--timeout` defaults to 30 wall-clock seconds per worker; `--jobs` accepts 1-8.
Use one scanner process per database; its workers never write SQLite directly.
Workers are isolated subprocesses, **not an OS security sandbox**. There is no
OS memory quota; do not assume arbitrary native-emulator inputs are safe.

`--service-probes` separately opts into the isolated FF4 scheduler-service
[study](spc-native-experiments.md#isolated-ff4-scheduler-service). It performs a
six-minute CPU RAM-usage probe, 120-second paired active-audio check, timed live
DSP reads and executed IPL/uploaded-canary checks. Use a larger per-worker
timeout (for example 90 seconds). This flag never adds FF4 to default player
profiles; unknown revisions receive a skipped experiment without patching or
sending commands. `--native-probes` and `--service-probes` are independent and
both participate in configuration hashing.

## Status is not compatibility

* `complete`: the requested bounded traces finished without discarded observations.
  Silence, unsupported controls or previously rejected audio gates do not change
  that meaning. Opt-in experiment hypotheses can still be rejected/inconclusive.
* `truncated`: observations were discarded, including cap overflow. Partial
  evidence remains available.
* `error`: malformed input, changed source, timeout or failed worker. Invalid
  files are recorded separately before an analysis can start.
* `running`: an unfinished queued/in-flight attempt. A later scan retries it.

Completed configurations resume automatically. Errors/truncations stay visible
and are skipped unless `--retry-errors` is supplied. Retrying appends an attempt.
CLI exit status is nonzero for invalid inputs or latest error/truncated/unfinished
analyses. `scan` assesses its configuration; `report` includes all configurations,
so historical incomplete configurations can still make that command nonzero.

`control_authorized` is always false, enforced by a database constraint. The
archive never adds an engine to the player's compatible list. Existing
[native/service acceptance gates](spc-compatibility.md), full-ROM integration
tests and actual-hardware validation remain separate.

## Evidence and queries

Schema version 2 preserves and upgrades version-1 archives. It separates:

* `snapshots`, `sources`: file/RAM hashes, initial PC, first identification and
  source provenance. Every analysis also retains its own identification.
* `analyses`: configuration, attempt status, PCM peak/RMS, silence flag, dropped
  observations and call-context reset count.
* `execution`: actual executed PCs, hit counts and first/last instruction bytes.
  These are not recursive static disassembly or complete code/data boundaries.
* `observations`: DSP reads/writes, ignored high-address DSP writes, CPU I/O
  reads/writes, CPU RAM writes and observed call/return edges. Rows aggregate
  count, first/last absolute SPC clock, largest observed inter-event gap and
  distinct byte values, keyed by PC/address/caller/context.
* `profile_expectations`: separately sourced, exact-revision routine expectations
  and their actual observed hit counts. Zero means not reached in this window;
  it is not silently discarded or treated as a disproven routine.
* `experiments`: opt-in, allowlisted command hypotheses, outcomes, metrics, host
  writes and raw aggregated traces. See the [experiment guide](spc-native-experiments.md)
  for protocol, gain and latency evidence. Both analysis and experiment tables
  enforce `control_authorized=0`.

```sql
-- Actual mixer writer sites, not automatically semantic volume handlers.
SELECT analysis_id, printf('%04X',pc) AS pc, address, context_entry, hits
FROM observations
WHERE kind='dsp-write' AND address IN (12,28,44,60)
ORDER BY analysis_id,pc;

-- A source-labelled routine that this capture did not reach.
SELECT analysis_id,label,printf('%04X',pc) AS pc,provenance
FROM profile_expectations WHERE observed_hits=0;
```

PC/address values are decimal integers in JSON/SQLite. Caller/context sentinel
65536 means unknown. A context entry is the latest tracked CALL/PCALL/TCALL
target, not a proven function boundary. Capture can start mid-function; custom
stack use, tail jumps and unmatched returns limit this best-effort call context.
Call/return edge timestamps are next-admitted-instruction boundary observations,
not exact bus cycles. Timer reads retain their native clear-on-read behavior.

RAM writes include CPU stack activity, not DSP echo writes. General CPU RAM reads
are not traced. First/last instruction windows do not retain all intermediate
self-modifying versions. `observed_code_sha256` is only a coverage-dependent
similarity hint. A DSP writer PC is not automatically a note-on handler; cadence
is observed spacing, not a guaranteed maximum response time. RMS is measured
baseline output, not proof of correct playback or acceptable patched audio.

## Verified first milestone

A three-second baseline batch covered 240 user-owned snapshots: the original
135-song collection, 52 Mario Kart files and 53 Star Fox files.

* 240 complete, zero errors/truncations/dropped observations.
* 159,614 executed-PC records and 168,456 aggregated observation/context records.
* 345 configured routine expectations actually reached, including FF6
  `CheckInterrupts` at `$09E1`, Kart timer `$08AA`/service `$08AF`, and Fox
  timer `$0480`/service `$0485` and independent SFX reader `$2981`.
* 109 snapshots had no exact recognized revision. One-byte mutations of the
  three target engines are also regression-tested as unrecognized.
* Known-but-rejected controls, including Kart Bowser's Castle and the original
  Corneria snapshot, remained unapproved despite successfully traced code.
* A repeat scan queued zero analyses and resumed all 240.

Tests additionally cover content deduplication across source paths, changed
configurations, append-only retries, invalid files, worker timeouts/source
changes, bounded capture, context attribution and hidden IPL-underlay RAM.
The full 205-test Python suite passed with all optional local fixtures.
Independent three-second tracing-on/off runs produced identical PCM and exact
emulator state for FF6, Mario Kart, Star Fox, rejected Kart Bowser's Castle and
Chrono Trigger. These checks do not certify every song or every playback window.

The next milestone's [native experiments](spc-native-experiments.md) exercised
the same corpus at two song ages, including an experimental Kart/Fox return-to-IPL
escape. They remain separate from compatibility promotion.

## Conservative engine clustering

```sh
python3 tools/spc_inspect.py cluster --db build/spc-evidence.sqlite \
  --config-sha256 770dd15bd50612977b88efd5a01c81a6f13f36109d34987a8b16ebaddd026de7 \
  --out build/spc-inspector-clusters.json
```

Select an explicit capture configuration; duration/coverage differences must not
be silently mixed. The latest attempt for each snapshot is used; a failed latest
attempt never falls back to an older success. Source files are rehashed before
their normalized RAM is used. Missing/changed duplicate paths are reported.

Existing exact-revision/code fingerprints form separate groups. Other groups
are **candidate-only**, requiring byte equality at every shared observed PC,
at least 128 shared instruction starts, and 80% overlap relative to the smaller
coverage set. Matching must hold against every existing member, preventing
subset/transitive bridges. Conflicting known family/revision hints cannot merge;
unknown snapshots cannot join exact-signature groups.

Only first/last-equal instruction windows matching the saved image are used.
Changing/generated/mapped code is excluded explicitly. Intermediate changes
that return to their initial bytes are not detected by this bounded trace.
Shared addresses/bytes are evidence of similarity, not proof of engine identity,
complete code/data separation, or compatible controls.
Clustering currently loads selected evidence in memory; full-collection
memory/runtime behavior has not been benchmarked.

## Local Ghidra setup and execution

The verified setup uses Intel macOS, Ghidra 12.0.4, the matching SPCdra extension,
and a private JDK 21. These dependencies are installed under ignored
`build/inspector-runtime`, without replacing system Java. Downloads:

| Package | Verified SHA256 |
| --- | --- |
| [Ghidra 12.0.4](https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_12.0.4_build/ghidra_12.0.4_PUBLIC_20260303.zip) | `c3b458661d69e26e203d739c0c82d143cc8a4a29d9e571f099c2cf4bda62a120` |
| [Matching SPCdra](https://github.com/qwertymodo/SPCdra/releases/download/ghidra_12.0.4_PUBLIC_20260303/ghidra_12.0.4_PUBLIC_20260303_SPCdra.zip) | `77294e0ff2f161443fa728615fb16fc3cef112e373e63b996839d4423fd992d1` |
| [Temurin 21 Intel macOS JDK](https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13%2B9/OpenJDK21U-jdk_x64_mac_hotspot_21.0.13_9.tar.gz) | `9aa1d1c17ae5467a022679e7e0af5c00797d94ac462ed1a46f4db07a8a34a6dd` |

Verify each download with `shasum -a 256` before extracting. Extract Ghidra and
the JDK under `build/inspector-runtime`, and SPCdra's extension directory under
`ghidra_12.0.4_PUBLIC/Ghidra/Extensions`. The runner currently requires the
Intel macOS native decompiler; other platforms are not validated.

### Local SPCdra addressing correction

The 305-snapshot expansion exposed concrete C/p-code errors, not merely warnings.
The exact FF4 `$10E9` DSP writer was rendered as writes through pointers read
from `$F2/$F3`, rather than direct register writes. The upstream `ADDR8/ADDR16`
constructors exported dereferenced contents where the native instruction
constructors expected addresses; unindexed `MOV dp,X/Y` also added X/Y to their
destination addresses.

The [small local patch](../tools/ghidra/spcdra-addressing.patch) corrects those
specific address exports and unindexed stores. Apply it once to a fresh matching
SPCdra installation, then rebuild the native language:

```sh
export JAVA_HOME="$PWD/build/inspector-runtime/jdk-21.0.13+9/Contents/Home"
SPCDRA_LANG="$PWD/build/inspector-runtime/ghidra_12.0.4_PUBLIC/Ghidra/Extensions/SPCdra/data/languages"
patch -l -p1 -d "$SPCDRA_LANG" < tools/ghidra/spcdra-addressing.patch
build/inspector-runtime/ghidra_12.0.4_PUBLIC/support/sleigh \
  "$SPCDRA_LANG/spc700-native.slaspec" "$SPCDRA_LANG/spc700-native.sla"
```

Do not blindly reapply the patch or suppress a failed patch/compile. Original
local definitions/compiled language and failed fixture evidence are preserved
in `build/spcdra-original` and `build/spc-semantic-audit/upstream-result.json`.
Runtime hashes distinguish corrected results from upstream historical results.
Only the native SPC700 language was rebuilt; the 65816-mapped language is not
validated by this correction.

The patch keeps a separate RAM-address operand for direct JMP/CALL targets;
using the data-address temporary as a direct branch target would incorrectly
branch into Ghidra's `unique` temporary space. The initial address-export-only
trial exposed this regression and is retained separately, not used as the final
decompiler result.

The [semantic audit](../tools/ghidra/SpcSemanticAudit.java) executes eight actual
single-instruction MOV fixtures plus absolute JMP/CALL target fixtures with
Ghidra's p-code emulator: ordinary ARAM,
direct page zero, distinctive pointed-to memory, all three byte registers,
and direct/absolute reads and writes. Upstream failed all eight; the corrected
language passes all ten fixtures with zero execution errors. A separate
synthetic import also preserves correct byte lengths for all 256 opcodes.
Neither is an all-ISA semantic, flag, stack, indexed-wrap, direct-page-one or
DSP/hardware correctness proof.

```sh
mkdir -p build/spc-semantic-audit
python3 -c 'from pathlib import Path; Path("build/spc-semantic-audit/fixture.bin").write_bytes(bytes(65536))'
rm -f build/spc-semantic-audit/result.json
build/inspector-runtime/ghidra_12.0.4_PUBLIC/support/analyzeHeadless \
  build/spc-semantic-audit audit-project \
  -import "$PWD/build/spc-semantic-audit/fixture.bin" -loader BinaryLoader \
  -processor spc700:LE:16:default -cspec default -loader-baseAddr 0 \
  -noanalysis -max-cpu 1 -scriptPath "$PWD/tools/ghidra" \
  -postScript SpcSemanticAudit.java "$PWD/build/spc-semantic-audit/result.json" \
  -deleteProject
```

Require a fresh result with ten matching cases and zero execution errors;
Ghidra can exit zero even when a script throws. Generated C remains unverified
semantic evidence after this bounded repair, not permission to install gain hooks.

```sh
export JAVA_HOME="$PWD/build/inspector-runtime/jdk-21.0.13+9/Contents/Home"
python3 tools/spc_inspect.py ghidra --db build/spc-evidence.sqlite \
  --analysis-id 1327 1336 \
  --ghidra-home build/inspector-runtime/ghidra_12.0.4_PUBLIC \
  --work build/spc-inspector --out build/spc-inspector-ghidra-report.json \
  --max-functions 32 --timeout 180
```

Analysis IDs are local to this archive. Obtain current representative IDs from
the clustering report rather than assuming these example numbers apply to a
different database.

The [Java script](../tools/ghidra/SpcEvidence.java) imports normalized 64 KB RAM
with language `spc700:LE:16:default`. It names direct-page, volatile hardware,
stack, ARAM and hidden IPL-underlay regions. It seeds only stable observed PCs
and observed call targets, not hypothetical reset vectors. Default speculative
autoanalysis is disabled. Observed hardware-access call contexts are prioritized
for the bounded function cap; contexts still are not proven semantic handlers.

Each observed instruction must independently agree with the dynamic core's bytes
and length. Real overlapping starts are decoded with Ghidra's
`PseudoDisassembler` when its persistent listing cannot represent both. They
remain marked `outside_listing`/`listing_overlap`; no preceding instruction is
cleared to force success. Function/C listings may therefore remain incomplete.

`status=complete` means the requested instruction-byte checks passed, **not that
every function decompiled or the C is correct**. Function completion flags,
errors, diagnostics and C warnings remain visible. SPCdra is experimental:
direct-page/PSW and stack semantics are unverified. Generated C/p-code is research
evidence, never a safe patch or control-protocol proof.

Outputs retain normalized RAM, seeds, raw logs, disassembly and bounded C in
provenance-keyed case directories. Hashes cover seeds, runner/script, instruction
formatter, language definitions and native decompiler. Implementation changes
during a run reject its result. Identical successful cases resume without
launching Ghidra; incomplete/error attempts remain visible and are retried.
Temporary Ghidra projects are deleted. Processing is local, not a remote service
or an OS security sandbox. The launcher has a 2 GiB Java heap, one analysis CPU
and a bounded process timeout; that is not a total OS memory quota.

## Verified pipeline advancement

The corrected three-second baseline still covers **240 unique snapshots**, not
the entire approximately 35,000-file collection:

* Ghidra cross-checking exposed two instruction-formatter errors:
  `$98 ADC dp,#imm` is three bytes; `$99 ADC (X),(Y)` is one. An independent
  isolated audit now agrees on all 256 opcode lengths.
* The accurate emulator was unchanged. All 240 snapshots were recaptured under
  a new configuration; peak/RMS, sample counts, clocks, initial/final PCs and
  complete PC/hit-count lists match their original baseline. This comparison
  is not a whole-corpus sample-by-sample PCM equality test.
* Historical captures remain intact. Old malformed instruction windows are
  rejected by the inspector with an explicit recapture instruction, not repaired
  using potentially changed saved operands.
* Clustering produced 31 groups: seven exact-signature and 24 candidate-only.
* Ghidra checked all 31 representatives, four additional known/rejected-control
  snapshots and four longer captures: 39 cases, 27,945 seeded instruction starts,
  zero unexplained byte discrepancies. Two real overlapping starts in CT/FF6
  remain explicitly marked.
* 748 bounded function attempts produced 745 C outputs. Three functions failed
  (one native decompiler process death, two volatile-memory errors); 517 C outputs
  contain warnings. These failures/warnings are retained, not counted as
  validated semantics. All 39 instruction-complete cases resumed from cache.
* Four passive 30-second captures added observed coverage without sending any
  commands:

| Snapshot | Three-second PCs | Thirty-second PCs | Added PCs |
| --- | ---: | ---: | ---: |
| Castlevania Bloodlines | 581 | 723 | 142 |
| Chrono Trigger, To Far Away Times | 693 | 710 | 17 |
| DKC2, Forest Interlude | 400 | 532 | 132 |
| FF4, The Final Battle | 596 | 730 | 134 |

At that milestone, the archive retained 1,444 complete analyses and 1,416 experiment
hypotheses (484 supported, 428 rejected, 504 skipped). All authorization fields
remain false. The corrected baseline resumed all 240 with zero queued captures.
The current regression suite ran 230 tests: 229 passed and one optional
original-source-ROM test was skipped because that file was no longer present.
All available real-SPC fixtures ran.

Reports are `build/spc-inspector-clusters.json`,
`build/spc-inspector-ghidra-report.json`, and
`build/spc-inspector-validation.json`; raw SQLite and case evidence stay local
and ignored. Do not distribute their user-owned snapshot/RAM contents.

Next: source-verified protocol research and controlled, isolated experiments on
the observed port-reader/mixer-writer sites, followed by adapter-specific audio,
timing, full-ROM and hardware gates. Broad command fuzzing, function naming,
complete sequence-opcode recovery, general RAM-read/taint tracking, symbolic
execution and a GUI remain deferred. This inspector adds no new ROM adapters,
universal control hooks or persistent echo-safe gain.

The subsequent [source-verified FF4 study](spc-native-experiments.md#source-verified-ff4-experiments)
expanded the archive to 305 unique snapshots, 2,054 analyses and 2,398 hypotheses.
It verified native stop and bounded fixed-gain behavior while rejecting
reset-to-IPL: the native `$AA/$BB` reply is a discard receiver, not a working
song-switching adapter. Its separate report preserves negative and inconclusive
audio cases; no new ROM compatibility was authorized.

## Expanded driver decompilation: 305 snapshots

The latest single-configuration corpus clusters all **305** archived snapshots
into **36 trace/revision groups**: seven exact-signature and 29 candidate-only.
This is not 36 proven engines. The source-identical 72 FF4 snapshots occupy six
coverage-based candidate groups; differing observed paths can split one engine.

All 36 representatives plus four existing longer captures were processed locally
with the corrected native language and a 64-function cap. The final 40 cases
verify **28,697 seeded instruction starts with zero byte discrepancies**.
Two genuine overlapping starts remain explicit. There were 730 function attempts,
724 C outputs, six retained failures (five bounded function timeouts and one
native decompiler process death), and 201 C outputs with warnings. None of these
counts establishes semantic correctness.

The six FF4 representatives produced all 68 requested function outputs, including
the tiny `$10E9` writer now expressed as direct `DSP_ADDR`/`DSP_DATA` assignments,
consistent with pinned source and the bounded MOV fixtures. Actual traces also
distinguish its echo writes from the direct voice-volume write at `$1379`; see
[the FF4 gain research](spc-native-experiments.md#volume-research-two-observed-ff4-write-paths).

Upstream outputs and the intermediate control-flow regression are preserved
separately. Final results use the repaired compiled-language hash, and all 40
instruction-complete cases resume from provenance-checked cache without losing
function diagnostics. Existing 2,664 analyses and 3,008 experiments remain intact,
with zero authorized controls; synthetic semantic/opcode fixtures never enter
the production archive.

Summary: `build/spc-decompilation-305-validation.json`. Detailed corrected output:
`build/spc-decompilation-305-corrected-ghidra.json`. Clusters:
`build/spc-decompilation-305-clusters.json`. The approximately 35,000-file
collection has not been fully traced/decompiled. Flag, stack, direct-page-one,
indexed wrap and remaining ISA semantics still need independent validation;
successful C generation must not promote gain/reset adapters automatically.

## Passive 120-second control-site follow-up

Three existing snapshots now have fresh, passive 120-second traces and seeded
Ghidra exports (128-function cap). Comparisons are keyed by snapshot hash, not
argument/report order:

| Snapshot | Analysis | Stable PCs | Newly observed PCs | Functions / C |
| --- | ---: | ---: | ---: | ---: |
| FF6, The Fierce Battle | 2665 | 1,193 | 301 | 27 / 27 |
| Rare, Stickerbrush Symphony | 2666 | 609 | 113 | 12 / 12 |
| Nintendo/Mother 2, In Winters There is a Genius | 2667 | 1,022 | 28 | 41 / 40 |

All 2,824 seeded starts match their observed bytes. Five additional function
entries were reached (four FF6, one Mother 2). Of 79 C outputs, 21 retain warnings;
Mother 2 `$11BA` retains a real native-decompiler timeout. These are not validated
C semantics or control adapters.

Observed candidate locations, specific to these snapshots:

* FF6: global mixer/echo writes at `$028F`, timer polling at `$0275`,
  voice-volume writes at `$0905`, port accesses at `$02A4/$02AA/$09E1`.
* Rare: timer polling at `$078E`, port access at `$0685`, and voice-volume
  writers at `$08FF/$0909`. No global mixer write appeared in this bounded
  window; that absence does not prove the engine lacks a fade command.
* Mother 2: global mixer/echo queue writes at `$0565`, timer polling at `$0579`,
  voice-volume writes at `$074C`, and port accesses across `$0627..$0644`.
  Observed use of several ports is another reason not to borrow a supposedly
  unused port for a universal monitor.

`build/spc-driver-control-candidates.json` retains exact register addresses,
hit counts, observed call contexts, source hashes, new function entries and
failures. Unknown/top-level call context is `null`, not a fabricated function
address. Raw exports are in `build/spc-driver-controls-long-ghidra.json`.
The archive remains at 305 unique snapshots, now 2,667 analyses, with **zero
authorized controls**. No command fuzzing, new hardware gain or compatibility
promotion was performed.

## Whole-collection deployment scope

The intended destination is a local evidence archive spanning the user's
30,000+ snapshots, not 30,000 supposedly distinct drivers and not a public
upload of proprietary music/RAM. Expand in resumable, resource-bounded batches:

1. Validate/hash/deduplicate the collection, retaining errors and source paths.
2. Capture short unmodified playback and available family signatures for unique
   snapshots. Unsupported families remain explicitly unknown.
3. Group candidate engine/revision similarities, keeping exact fingerprints and
   provisional clusters separate.
4. Run seeded Ghidra on representatives and variants whose evidence disagrees,
   not redundantly on every song from the same apparent engine.
5. Prioritize longer traces and source-verified, opt-in control/service studies.
6. Promote only through separate audio, memory, protocol, complete-load, ROM and
   actual-hardware gates, with per-song exclusions.

The database schema and resumable scanner already support this direction.
The full collection has not yet been traced, clustered or benchmarked, and
signature support does not cover every family. Clustering's current in-memory,
complete-link implementation and large aggregate reports need scale measurements
before assuming acceptable full-collection CPU/RAM usage. An engine cluster is
not proof that all its songs or driver revisions tolerate the same service.
