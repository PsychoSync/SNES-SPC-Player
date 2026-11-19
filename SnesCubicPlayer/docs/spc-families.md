# SNES driver families: source-verified catalogue and bounded detector

## Provenance and purpose

This catalogue follows the **20 SNES scanner families** in official
[`vgmtrans/vgmtrans`](https://github.com/vgmtrans/vgmtrans) at commit
[`00aa7fff8c0307a4d6d3f5611b25e6d6656091e4`](https://github.com/vgmtrans/vgmtrans/commit/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4).
It is a pinned source inventory, not a promise about later upstream revisions.
The inventory comes from `src/main/formats/*Snes/*Scanner.cpp` registrations,
their `*Format.h` version definitions, sequence decoders and instrument loaders.
Nintendo now defines its detailed profiles in `NinSnesTypes.h`.

`tools/spc_families.py` is an **altered Python adaptation**, not VGMTrans itself.
Its signatures and AKAO operand-count tables are adapted from the VGMTrans
Team's zlib-licensed source. The complete upstream copyright/permission notice
is retained in the module; see the pinned
[upstream LICENSE](https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/LICENSE).
No game dumps, song data, or extracted proprietary driver images are included.

## What the catalogue means

**Sequence** means interpretation of native sequence headers, track streams,
notes, timing, and the commands implemented by that family's decoder.
**Bank** means instrument parameters and DSP-directory/BRR sample discovery,
through `*Instr.cpp` and `SNESSampColl`. Samples are decoded only when present
and structurally valid in the snapshot; this does not recover an entire ROM's
assets. A listed version is an upstream format classification, not a guarantee
that every command in every game is implemented.

Each linked directory contains the cited scanner, format and sequence sources;
families marked “sequence + bank” also have instrument loaders. These links
are pinned to the same commit, rather than a changing branch.

| Upstream family | Upstream versions/profiles (excluding unknown sentinels) | Data decoded upstream | Local detector |
|---|---|---|---|
| [AkaoSnes][akao] (Square AKAO) | V1 FF4; V2 RS1; V3 FF5/SD2/FFMQ; V4 RS2/LAL/FF6/FM/CT/RS3/GH/BSGAME | Sequence + bank; relocatable sequence headers in later engines, command-length/address tables, tuning/ADSR/percussion tables where applicable | V1/V3/V4; FF4, SD2, FF6 and CT minor variants |
| [AsciiShuichiSnes][ascii] | No named version enum in `Format.h` | Sequence + bank | Catalogue only |
| [CapcomSnes][capcom] | V1 BGM-in-list; V2 BGM-usually-fixed; V3 BGM-fixed | Sequence + bank; version-dependent BGM location | Catalogue only |
| [ChunSnes][chun] | SUMMER_V2; WINTER_V1/V2/V3 | Sequence + bank | Catalogue only |
| [CompileSnes][compile] | ALESTE, JAKICRUSH, SUPERPUYO, STANDARD | Sequence + bank | Catalogue only |
| [FalcomSnes][falcom] | YS5 | Sequence + bank; **not** the N-SPC Ys IV profile | Catalogue only |
| [GraphResSnes][graphres] | STANDARD | Sequence + bank | Catalogue only |
| [HeartBeatSnes][heartbeat] | STANDARD | Sequence + bank | Catalogue only |
| [HudsonSnes][hudson] | V0, V1, V2 (broad engine generations, not every embedded version string) | Sequence + bank | Catalogue only |
| [ItikitiSnes][itikiti] | No named version enum in `Format.h` | Sequence + bank | Catalogue only |
| [KonamiSnes][konami] | V1–V6 | Sequence + bank; **not** the Konami-derived N-SPC profile | Catalogue only |
| [MoriSnes][mori] | STANDARD | Sequence + bank | Catalogue only |
| [NamcoSnes][namco] | STANDARD | Sequence + bank | Catalogue only |
| [NeverlandSnes][neverland] | SFC, S2C | Sequence; this scanner does not load an instrument bank | Catalogue only |
| [NinSnes][nin] (Nintendo N-SPC and derivatives) | Earlier, Standard, Rd1, Rd2, Hal, Konami, Lemmings, IntelliFe3, IntelliTa, IntelliFe4, Human, Tose, QuintetActR, QuintetActR2, QuintetIog, QuintetTs, FalcomYs4 | Sequence sections/playlists, profile-dependent events, instrument layouts/program mapping, bank | Standard-compatible signature subset; derived profile unclassified |
| [PandoraBoxSnes][pandora] | V1, V2 | Sequence + bank | Catalogue only |
| [PrismSnes][prism] | CGV, DO, DO2 (DO2 also groups slightly different engines) | Sequence + bank | Catalogue only |
| [RareSnes][rare] | DKC, KI, DKC2 (includes DKC3), WNRN | Sequence + bank; instrument-to-SRCN map and instrument hints from sequence parsing | Bounded DKC/DKC2-style signatures and command-slot classification |
| [SoftCreatSnes][soft] | V1–V5 | Sequence; this scanner does not load an instrument bank | Catalogue only |
| [SuzukiSnes][suzuki] | SD3, BL, SMR (BL/SMR mostly identical per upstream) | Sequence + bank | Catalogue only |

This is **not an exact-fidelity guarantee for any row**. A sequence decoder
models implemented musical events; it does not reproduce the original SPC700
program's instruction timing, current stack/voice state, CPU-port protocol,
runtime uploads, game logic or all modulation/echo behavior. Instrument-bank
export and MIDI/SoundFont playback also do not reproduce the SNES DSP's BRR
interpolation, envelopes, noise, pitch modulation, echo and mixing exactly.
Snapshot-based discovery can omit unloaded tracks or banks. Unsupported
commands, hacks and engine revisions remain possible in every family.

## API and supported detection

```python
from tools.spc_families import CATALOGUE, detect

result = detect(spc_file_bytes[0x100:0x10100])
if result.family == "AkaoSnes" and result.revision == "AKAOSNES_V4_FF6":
    pass  # Identifies an upstream format variant, NOT permission to patch RAM.
```

`detect(ram: bytes) -> Detection` takes **exactly 65,536 ARAM bytes**, not an
entire SPC file. Bytearrays are also accepted without modification.
The frozen result contains:

* `family`: upstream ID (`AkaoSnes`, `NinSnes`, `RareSnes`) or explicit `unknown`.
* `revision`: labels below, or `None` for unknown.
* `evidence`: tuple of frozen `Evidence(signature, offset, detail, source)`.
  Offsets are **ARAM addresses**, not file offsets. Sources are commit-pinned
  scanner URLs. Details include extracted table/header addresses.
* `reason`: limitations or explanation for unknown/ambiguity.
* `control_capability`: always **`"unverified"`**, including exact format matches.

`CATALOGUE` contains frozen `Family` records: `family`, `revisions`, `decodes`,
`detector_scope` and computed scanner/format `sources`. Nintendo's additional
profile definitions are linked [here][nin-types].

No metadata, filenames or game-title guesses enter detection. Unsupported
families remain unknown even if described in the catalogue. A lone short
signature is insufficient. Required signatures must have unique eligible
matches; extracted table spans and paired byte-load addresses must agree and
fit ARAM without wrapping. Multiple complete family candidates return unknown
with their evidence, rather than selecting whichever scanner runs first.
These deliberately conservative constraints can reject snapshots accepted by
VGMTrans. Conversely, bytes can occur in data rather than executable code:
matching is structural evidence, not proof of executable reachability or
authenticity. This is not a security or firmware-identity boundary.

### Square AKAO V1/V3: FF4 and Seiken Densetsu 2 (Secret of Mana)

Source: [AkaoSnesScanner.cpp][akao-scanner], the same pinned revision as V4.
All note-reader generations and supported sequence-header forms are considered
together: conflicting or duplicate matches return unknown, rather than relying
on upstream's first-match search order.

* **`AKAOSNES_V1_FF4`** requires `ptnReadNoteLengthV1`
  (`CD 0F 8D 00 9E F8 ?? F6 ?? ??`), `ptnReadSeqHeaderV1` (nonrelocatable),
  a unique command dispatcher starting at **`$D2`**, and all **46 bytes** of
  upstream `FF4_VCMD_LEN_TABLE` at its recovered length-table address.
* **`AKAOSNES_V3_SD2`** requires `ptnReadNoteLengthV2`
  (`8D 00 CD 0F 9E F8 ?? F6 ?? ??`), `ptnReadSeqHeaderV4` (relocatable),
  a unique **`$D2`** command dispatcher, and all **46 bytes** of upstream
  `SD2_VCMD_LEN_TABLE` at its recovered address. SD2 is not inferred just from
  using the V2 note reader: the relocatable-header combination establishes V3.
  The closely related FF5 length table differs at command `$FD` (index 43);
  it does not yield SD2.

Both use the same upstream `ptnVCmdExecFF4` / `ptnVCmdExecRS3` dispatcher
forms as the V4 detector. Paired dispatch/header byte-load addresses must
agree; the 92-byte command-address table, 46-byte length table, note table
and header must fit ARAM. A structurally consistent V1/V3 combination with
an unrecognized length table returns only **`AKAOSNES_V1`** /
**`AKAOSNES_V3`**, never an exact minor label. V2/RS1 and FFMQ's distinct
header form remain unsupported. These labels still grant no native-control
permission and identify neither a driver code hash nor a ROM region.

### Square AKAO V4: FF6 versus Chrono Trigger

Source: [AkaoSnesScanner.cpp][akao-scanner], particularly
`searchForAkaoSnesFromARAM`, its byte patterns, and minor-version classification.

The local detector requires:

1. `ptnReadNoteLengthV4`: `CD 0E 9E F8 ?? F6 ?? ??`.
2. Exactly one of upstream `ptnVCmdExecFF4` / `ptnVCmdExecRS3`, with first command
   **`$C4`**, paired high/low dispatch-table loads, bounded dispatch/length tables.
3. `ptnReadSeqHeaderV4`, with paired sequence-header loads, bounded header and
   note-length table. These establish the V4 relocatable format, not a title.

Minor identification then follows upstream:

* **`AKAOSNES_V4_FF6`** requires **all 60 bytes** of upstream
  `FF6_VCMD_LEN_TABLE` at the address recovered from the dispatcher. It is not
  inferred from an arbitrary occurrence of that table elsewhere in RAM.
* **`AKAOSNES_V4_CT`** requires the different 60-byte `FM_VCMD_LEN_TABLE`
  **and** `ptnVCmdF9CT` (`28 0F C4 ?? 6F`) at the handler address read from
  **dispatch-table entry 53**. Finding those five bytes elsewhere is insufficient.
  The operand wildcard is upstream's direct-page storage address.
* Otherwise a structurally identified V4 driver reports **`AKAOSNES_V4`** with
  **no exact minor classification**. Unlike upstream's fallback, a missing CT
  handler does not positively identify Front Mission here.

This reliably separates the **upstream FF6 versus CT format variants** in the
verified examples. It does **not** identify a byte-identical FF6 driver build,
region, command handler or reset entry point. A native reset adapter must
separately validate the actual port-command handler, instruction operands,
state locations, entry/exit conditions and audio/control behavior. Never use
this label alone to install an unchecked address-specific patch.

### Nintendo N-SPC

Sources: [scanner patterns][nin-patterns], [scanner logic][nin-scanner] and
[profile IDs][nin-types].

The bounded subset combines `ptnIncSectionPtr` (including agreement between
all four section-pointer operands), `makeInitSectionPtrPattern` or its Yoshi
variant tied to that pointer, `ptnJumpToVcmd`, and `ptnBranchForVcmd`.
The branch must compare against `$E0` and CALL the discovered dispatcher.
Paired song-list/dispatch table operands and spans must be consistent.

The result is **`NinSnes` / `standard-compatible`**, not a claim that the
upstream profile is exactly `Standard`. Upstream subsequently distinguishes
many derivatives using more signatures, command tables and program mappings.
Earlier/SMW, custom dispatches and many derived N-SPC layouts are intentionally
not covered. There is no generic N-SPC CPU-port command or reset protocol.

### Rare

Source: [RareSnesScanner.cpp][rare-scanner].

The detector combines matching DKC or DKC2 song-load and command-dispatch
patterns with `ptnReadSRCNTable` and `ptnLoadDIR`. It checks paired song pointers
or the DKC2 direct-page pointer, bounded sequence header, command slots and
256-byte SRCN mapping. The two loader forms must not coexist ambiguously.

The DKC form yields **`RARESNES_DKC`**. The DKC2-style form uses upstream's
command-pointer slots: null `$0C` gives **`RARESNES_KI`**; otherwise null `$11`
gives **`RARESNES_DKC2`**; otherwise **`RARESNES_WNRN`**. DKC2 does not mean an
exact game/release (upstream also includes DKC3). Slots reflect snapshot data;
modified tables may defeat the classification. None implies reset capability.

## Validation and limitations

Run the focused synthetic suite:

```sh
python3 -m unittest discover -s tests -p test_spc_families.py -v
```

Synthetic fixtures are original minimal scanner examples and upstream
operand-count specifications, not copied game dumps. Tests cover both AKAO
dispatcher forms, every FF4/SD2/FF6 table-byte mutation, mismatched early
generations, CT's referenced-handler distinction, Nintendo operand
relationships, Rare command-slot splits, truncation, invalid pointers,
duplicate signatures and cross-family ambiguity.

Optional **read-only**, user-supplied SPC fixtures can be selected with
`SPC_FAMILIES_FF4`, `SPC_FAMILIES_SD2`, `SPC_FAMILIES_FF6`, `SPC_FAMILIES_CT`,
`SPC_FAMILIES_NINTENDO` and `SPC_FAMILIES_RARE`. No fixture bytes are copied
or committed.
`SPC_FAMILIES_SOURCE_ROM` additionally selects the existing 135-song
`OCP_SPC-Player.sfc` corpus: records 128 (FF4), 63 (SD2), 20 (CT), 27 (FF6),
6 (N-SPC-compatible) and 109 (Rare DKC2) are decoded and checked **in memory**. That optional test
is specific to this source ROM's record ordering; it is not ROM identification.
Unset fixture variables produce explicit test skips.

During implementation, a read-only scan of that existing 135-song source ROM
found 7 FF4-format, 15 SD2-format, 7 CT-format, 7 FF6-format,
27 standard-compatible N-SPC and 4 Rare DKC2-format matches: **67/135**
identified; 68 remained unknown (previous V4-only scope: 45/135).
These are bounded detector results,
not universal coverage statistics or control-test results. Positive family
checks do not validate the song's sequence conversion or audio fidelity.

No builder, Makefile, runtime, native adapter, converter or playback policy is
changed by this module.

[akao]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/AkaoSnes
[ascii]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/AsciiShuichiSnes
[capcom]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/CapcomSnes
[chun]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/ChunSnes
[compile]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/CompileSnes
[falcom]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/FalcomSnes
[graphres]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/GraphResSnes
[heartbeat]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/HeartBeatSnes
[hudson]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/HudsonSnes
[itikiti]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/ItikitiSnes
[konami]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/KonamiSnes
[mori]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/MoriSnes
[namco]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NamcoSnes
[neverland]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NeverlandSnes
[nin]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes
[pandora]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/PandoraBoxSnes
[prism]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/PrismSnes
[rare]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/RareSnes
[soft]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/SoftCreatSnes
[suzuki]: https://github.com/vgmtrans/vgmtrans/tree/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/SuzukiSnes
[akao-scanner]: https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/AkaoSnes/AkaoSnesScanner.cpp
[nin-patterns]: https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesScannerPatterns.cpp
[nin-scanner]: https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesScanner.cpp
[nin-types]: https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/NinSnes/NinSnesTypes.h
[rare-scanner]: https://github.com/vgmtrans/vgmtrans/blob/00aa7fff8c0307a4d6d3f5611b25e6d6656091e4/src/main/formats/RareSnes/RareSnesScanner.cpp
