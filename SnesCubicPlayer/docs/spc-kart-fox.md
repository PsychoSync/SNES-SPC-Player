# Super Mario Kart and Star Fox services

These are experimental **exact-revision, per-snapshot** adapters, not blanket
support for either game, every region, or the Nintendo N-SPC family.
The original sequencer, instruments, samples, effects and engine synthesis
remain in charge of playback. This is not a conversion to a generic driver.

## References studied

* [MrL314/smk-spc700-disassembly](https://github.com/MrL314/smk-spc700-disassembly/tree/d4b8226e9b7d75a9206f46eed9edf2a0d5a1fc07),
  pinned to `d4b8226e9b7d75a9206f46eed9edf2a0d5a1fc07`.
  Its symbol map, RAM definitions, command definitions and disassembler were
  used to interpret the local, user-owned snapshots. Its annotated driver
  patch is an extraction/build format, not a standalone text disassembly.
  The project's regional build support does not establish regional coverage
  for our fingerprint.
* [phonymike/starfox_spc_driver](https://github.com/phonymike/starfox_spc_driver/tree/ffbde594d2bce3d34f98a2c366b47b790b4cc584),
  pinned to `ffbde594d2bce3d34f98a2c366b47b790b4cc584`.
  `SGSOUND0.asm` documents the timer loop, music/SFX input routines,
  engine synthesis and custom uploader.

Neither proprietary snapshots nor copies of these drivers are distributed
with the adapter. Tests can use optional local `SPC_SERVICES_KART` and
`SPC_SERVICES_FOX` fixture paths.

## Shared design

Both revisions use timer 0 at roughly 2 ms intervals. Service runs **after**
the timer counter read and completed wait, before the original `PUSH Y` and
immediate instruction. This retains the sampled tick count and native
scheduling rather than depending on a song-command routine staying reachable.

Native CPU input readers are redirected to verified internal caches. Original
output writes remain intact. This is intentional isolation for a standalone
snapshot player: injecting in-game commands, SFX and radio traffic is no
longer supported through those ports.

The service preserves A, X, Y, PSW and the DSP address, exchanges DSP registers
over ports 1-3, and handles `$A5` on port 0 by mapping the real IPL and jumping
to `$FFC0`. Only these two profiles opt into a flag/register-preserving idle
bit-branch shortcut. Their scheduler entries use direct page zero. Each
relative branch and following jump is an indivisible allocation unit, including
when the trampoline spans separate RAM runs.

Whole code/table SHA-256 fingerprints, exact patch bytes, protected RAM
allocation and the six-minute access probe remain mandatory. An unknown
revision is not patched, and a failed gate rolls back the entire trial.

## Super Mario Kart

Profile: `super-mario-kart-timer0`.

* Fingerprinted range: `$0800..$1FFF`.
  SHA-256: `0bfc3830467a2a73f0010495c8713164e6c2a561f6d4fc0a59e2ec40cdd62bc0`.
* Timer wait: `$08AA`; service site: `$08AF`.
* `$00..$03` are the input mirrors; `$04..$07` are output/current-state mirrors.
* The transfer routine at `$08F2` includes both an unindexed port-0 read and
  indexed reads/comparisons. All three are isolated to the **input** mirrors.
  Substituting the output mirrors is wrong: the current song ID is not a
  neutral new command and can cause repeated restarts.
* Native music commands `$1D`, `$1E`, `$1F` respectively stop, fade and enter
  the game's upload path. These are not a validated arbitrary-gain/true-IPL
  replacement for the player's snapshot loader.
* Racing engines and sound effects share native scheduling and DSP voices;
  retaining the original engine avoids discarding these game-specific parts.

All 52 local snapshots match the same code/table revision. Matching does not
make every song safe to instrument.

## Star Fox

Profile: `star-fox-timer0`.

* Fingerprinted range: `$0400..$2BFE`.
  SHA-256: `5d8038c377d86a74752e68a5575f5cc8f7dcaa226fc86bcb111a94514f164823`.
* Timer wait: `$0480`; service site: `$0485`.
* The shared indexed input routine at `$04ED` uses the output-state cache
  `$04+X` for its stable idle value.
* Music command edge detection at `$04FE` instead uses the last-command
  cache `$08+X`.
* SFX also have a **separate direct port-3 reader** at `$2981`. Its read and
  comparison must use `$0B`; isolating only the common indexed routine leaves
  our service commands visible as native sound effects.
* Native `$F0/$F1` stop/fade; `$F2/$F3` select special volume states, not
  arbitrary host gain. Other commands affect tempo/transposition.
* The native `$FF` uploader emits `$AA/$BB` but eventually **returns to the
  game driver**. That handshake alone does not mean a full snapshot can be
  started at its uploaded PC. The adapter instead returns to the real IPL.
* Engine sounds include dynamic sample synthesis. Native code and its RAM
  remain reserved; a static sequence/DSP-write extraction would miss this.

All 53 local snapshots and the two Star Fox records in the original 135-song
collection match this revision. Their different runtime state still requires
individual audio tests.

## Subsequent native-reset experiments

The [headless native-command experiments](spc-native-experiments.md) confirm that
both games' uploaders return rather than execute the requested uploaded entry.
They also demonstrate an experimental alternative: use the cooperative uploader
to disable DSP echo/mute, load a trampoline and redirect its final stack return
to the real IPL. All 52 Kart and 55 Fox snapshots passed IPL entry plus a second
uploaded canary at both 3 and 30 seconds, including the original collection's
Corneria and Asteroid/Venom.

A subsequent, explicitly opt-in `native-experimental` ROM policy now uses this
escape with the full snapshot loader. The first six-record mixed-driver ROM
passed 15 forward/backward/repeated playbacks plus automatic advance, including
Corneria, Asteroid/Venom and Bowser's Castle. Incoming code and active BRR data
were checked against the ROM, along with voice activity and moving bars.
See [native-reset integration](spc-native-experiments.md#opt-in-complete-spc-rom-integration).
These reset-only records retain unpatched playback code, use timeline bars and
show fixed volume. Live telemetry/arbitrary gain and hardware validation remain
separate work. The older service gates and counts below are unchanged.

## Measured service coverage and exclusions

The accurate `snes_spc` core checked every local snapshot:

| Collection | Fingerprint matches | Pass all host service gates |
| --- | ---: | ---: |
| Super Mario Kart | 52 | 29 |
| Star Fox | 53 | 20 |
| Original collection's Star Fox snapshots | 2 | 0 |

Each placed candidate was compared against its **unmodified** original for
120 seconds while issuing 30 DSP-read requests per second, with immediate
release after acknowledgement. Requests are polled every 32 SPC clocks and
must respond within 16,384 clocks, approximately 16 ms. Subframe chunks sum
to exactly the original frame duration. All accepted snapshots also pass
40 exchange checks and return to IPL.

The audio thresholds remain unchanged: at most 1 dB mean audible envelope
error, correlation at least 0.95, drift at most 50 ms, and no new silent
10 ms window. These are envelope checks, **not bit-exact fidelity**.
Three Star Fox snapshots had no acceptable placement. Other rejections include
audio changes and five Mario Kart snapshots with missed bounded requests;
failure reasons can overlap. No silent baseline was accepted.

In particular, the original collection's **Corneria** and
**Asteroid & Venom Orbital** remain excluded from the **service policy**.
They are now supported by the separate native-reset path above.
Corneria's port-isolation-only
comparison was unchanged, but the complete service exceeded the level limit
and introduced a silent window. Native-port understanding alone does not
remove instrumentation timing costs. Do not waive these failures just because
other songs from the game pass.

The separate 23-record demo selects nine Mario Kart and thirteen Star Fox
music/longer-jingle snapshots with tagged durations of at least ten seconds,
plus one native FF6 record for cross-driver switching. Short effects and
voices are not included even if their host gate passes. Full-ROM validation
passed all 23 unique records, 27 playback/transition observations and 75 actual
DSP master-volume assertions. A separate 37-record regression collection also
passed playback/bar/exit checks for all records, including the remaining eight
older services and all seven native FF6 snapshots. The host counts above are
not full-ROM coverage of all 49 accepted new snapshots or real-hardware certification.

Master-volume tests check actual DSP `$0C/$1C` at mute, half and full settings,
not merely command acknowledgement. This is the player's existing DSP master
volume control, not independent post-mix gain: echo and native sequence-driven
volume changes are separate limitations.
The subsequent [rendered-audio audit](spc-analysis-audit.md) confirms audible
echo with MVOL zero on Mario Circuit, and native restoration of one-shot
EVOL-zero writes. The earlier MVOL assertions must not be read as a full-mute
or echo-safe fade guarantee.

## Earlier profiles under the stronger request gate

Rechecking the original 135-song collection accepts eight scheduler services
and the seven native FF6 revisions, rather than the earlier ten services.
Paladin's Quest **Battle in the Darkness** and **Fated Confrontation** now
fail bounded-response testing (eight and three missed requests respectively).
The older Desktop ROMs are preserved, but their earlier results must not be
reported as passing this stronger gate.

Additional volume testing also found that The 7th Saga's **Fortress City**
acknowledges master-volume writes but restores the native value afterward.
Older service acknowledgement/switching results do not establish persistent
volume control. This revision does not change those older drivers' patches.

The full Python suite passed 189 tests with all optional local family and new
adapter fixtures enabled; none were skipped.

## Reproduce

```sh
python3 tools/spc_compatibility.py /path/to/smk --service-seconds 120 \
  --out build/kart-service-report.json
python3 tools/spc_compatibility.py /path/to/sf --service-seconds 120 \
  --out build/fox-service-report.json
SPC_SERVICES_KART=/path/to/smk-07.spc SPC_SERVICES_FOX=/path/to/sf-04.spc make test
Mesen --testRunner tests/mesen/adaptive_controls.lua /path/to/controlled-demo.sfc \
  --timeout=300 --enableStdout --snes.disableFrameSkipping=true --doNotSaveSettings
```

The integration test requires at least one native and one hooked record. It
tests every included record's playback/bars and departure, and checks actual
DSP master-volume values for the Mario Kart and Star Fox records.
