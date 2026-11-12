import Foundation

/// One input file for the bank compiler.
public struct SPCInput {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

/// Summary numbers shown in the app. Sizes are in bytes.
public struct BankStats: Equatable {
    public var fileCount = 0
    public var originalBytes = 0
    public var sampleReferences = 0
    public var uniqueSamples = 0
    public var poolBytes = 0
    public var outputBytes = 0
    public var unresolvedVoices = 0

    /// Fraction of the original bytes removed by stripping and deduplication.
    public var savedFraction: Double {
        guard originalBytes > 0 else { return 0 }
        return 1 - Double(outputBytes) / Double(originalBytes)
    }
}

public struct BankBuildResult {
    public let bank: Data
    public let stats: BankStats
    /// Files that were rejected, each with a reason.
    public let skipped: [String]
}

public enum BankBuilderError: Error, CustomStringConvertible {
    case noValidSongs
    case verificationFailed(String)

    public var description: String {
        switch self {
        case .noValidSongs:
            return "no input file could be compiled"
        case let .verificationFailed(reason):
            return "verification failed: \(reason)"
        }
    }
}

/// Runs the full compile pipeline: parse, resolve samples, deduplicate,
/// strip, pack, then decode and verify the packed bank.
///
/// This is synchronous and does not touch UI state. Call it from a
/// background queue and forward `log` and `progress` to the main thread.
public enum BankBuilder {
    public static func build(
        _ inputs: [SPCInput],
        codec: PackCodec = .lzss,
        keepTags: Bool = false,
        log: (String) -> Void = { _ in },
        progress: (Double) -> Void = { _ in },
        packProgress: (_ phase: String, _ completed: Int, _ total: Int) -> Void = { _, _, _ in }
    ) throws -> BankBuildResult {
        // Fail before parsing if the chosen codec's tool is missing.
        _ = try Packer(codec: codec)

        log("Checking ID666 durations before compilation (warning threshold: 2:30).")
        for input in inputs {
            do {
                let snapshot = try SPCSnapshot.parse(input.data)
                if let seconds = snapshot.durationSeconds {
                    let duration = String(format: "%d:%02d", seconds / 60, seconds % 60)
                    log("\(seconds > 150 ? "WARN" : "TIME") \(input.name): \(duration)\(seconds > 150 ? " exceeds 2:30" : ""). Per-song timing \(keepTags ? "kept with tags" : "kept without text tags").")
                } else {
                    log("WARN \(input.name): no usable ID666 duration (missing, zero, invalid, or unsupported). Player displays the 2:30 fallback; actual song end is unknown.")
                }
            } catch {
                log("WARN \(input.name): duration check failed: \(error)")
            }
        }

        var library = SampleLibrary()
        var compiled: [CompiledSong] = []
        var skipped: [String] = []
        var stats = BankStats()

        for (index, input) in inputs.enumerated() {
            progress(0.8 * Double(index) / Double(max(inputs.count, 1)))
            do {
                let song = try compile(input, library: &library, keepTags: keepTags)
                compiled.append(song)
                stats.fileCount += 1
                stats.originalBytes += input.data.count
                stats.unresolvedVoices += song.analysis.unresolvedVoices.count
                log("OK  \(input.name) \"\(song.title)\": \(song.analysis.samples.count) samples, \(song.analysis.unresolvedVoices.count) unresolved voices")
            } catch {
                let reason = "\(input.name): \(error)"
                skipped.append(reason)
                log("SKIP \(reason)")
            }
        }

        guard !compiled.isEmpty else { throw BankBuilderError.noValidSongs }

        let (pool, slots) = library.layout()
        let bank = SampleBank(pool: pool, slots: slots, songs: compiled.map(\.record))
        progress(0.85)

        log("Packing sample pool and \(bank.songs.count) song(s) with \(codec.title). \(keepTags ? "ID666 tags kept." : "ID666 text tags stripped; per-song timing retained when available.") Exomizer can take minutes on repetitive data.")
        log("Comparing per-song RAM with shared 256-byte RAM pages; keeping the smaller packed bank.")
        packProgress("Packing", 0, 1)
        let encoded = try BankContainer.encode(bank, codec: codec, progress: { done, total in
            packProgress("Packing", done, total)
            progress(0.85 + 0.07 * Double(done) / Double(total))
        })
        progress(0.92)
        log(encoded[4] == 3 ? "Using shared RAM pages (bank version 3)." : "Using per-song RAM (bank version 2); shared pages were not smaller.")

        log("Verifying the packed bank by decoding it again")
        packProgress("Verifying", 0, 1)
        let decoded = try BankContainer.decode(encoded, progress: { done, total in
            packProgress("Verifying", done, total)
            progress(0.92 + 0.06 * Double(done) / Double(total))
        })
        try verify(decoded, against: bank, compiled: compiled)
        log("Verified bank round-trip (\(encoded.count) bytes, \(codec.title))")

        stats.sampleReferences = library.scannedCount
        stats.uniqueSamples = library.samples.count
        stats.poolBytes = pool.count
        stats.outputBytes = encoded.count
        progress(1.0)

        return BankBuildResult(bank: encoded, stats: stats, skipped: skipped)
    }

    /// One song after compilation, kept in memory for verification.
    struct CompiledSong {
        let record: SongRecord
        let analysis: SongAnalysis
        let originalRAM: Data
        let title: String
    }

    /// Compiles a single file. Validation runs before any sample is interned,
    /// so a rejected file leaves the shared pool unchanged.
    static func compile(_ input: SPCInput, library: inout SampleLibrary, keepTags: Bool = false) throws -> CompiledSong {
        let snapshot = try SPCSnapshot.parse(input.data)
        let analysis = SampleDirectory.analyze(snapshot)
        try validate(analysis)

        var ram = snapshot.ram
        var relocations: [RelocationEntry] = []
        for sample in analysis.samples {
            let index = library.intern(sample.data)
            relocations += Relocation.entries(for: sample, libraryIndex: index)
            ram.replaceSubrange(sample.start..<(sample.start + sample.data.count),
                                with: Data(count: sample.data.count))
        }

        let name = (input.name as NSString).deletingPathExtension
        let record = SongRecord(
            name: name,
            pc: snapshot.pc,
            a: snapshot.a,
            x: snapshot.x,
            y: snapshot.y,
            psw: snapshot.psw,
            sp: snapshot.sp,
            dsp: snapshot.dsp,
            extraRAM: snapshot.extraRAM,
            ram: ram,
            relocations: relocations,
            header: keepTags ? snapshot.header : snapshot.timingHeader
        )
        return CompiledSong(record: record, analysis: analysis, originalRAM: snapshot.ram, title: snapshot.title)
    }

    /// Overlapping samples share bytes from the same RAM image, so restoring
    /// them is order-independent. Directory words must remain outside stripped data.
    static func validate(_ analysis: SongAnalysis) throws {
        var ranges: [Range<Int>] = []
        for sample in analysis.samples {
            let range = sample.start..<(sample.start + sample.data.count)
            if !ranges.contains(range) {
                ranges.append(range)
            }
        }
        for sample in analysis.samples {
            let entry = sample.directoryAddress..<(sample.directoryAddress + 4)
            if ranges.contains(where: { $0.overlaps(entry) }) {
                throw FormatError.invalid("directory entry lies inside sample data")
            }
        }
    }

    /// Checks the packed bank against the in-memory result:
    /// 1. the decoded bank equals the encoded bank,
    /// 2. putting sample bytes back at their original addresses reproduces the original RAM,
    /// 3. each relocation resolves to the same bytes the song had originally.
    static func verify(_ decoded: SampleBank, against bank: SampleBank, compiled: [CompiledSong]) throws {
        guard decoded == bank else {
            throw BankBuilderError.verificationFailed("decoded bank differs from encoded bank")
        }
        for song in compiled {
            var restored = song.record.ram
            for sample in song.analysis.samples {
                restored.replaceSubrange(sample.start..<(sample.start + sample.data.count), with: sample.data)
            }
            guard restored == song.originalRAM else {
                throw BankBuilderError.verificationFailed("\(song.record.name): RAM differs after restore")
            }
            for sample in song.analysis.samples {
                let start = song.record.relocations.first {
                    !$0.isLoopWord && Int($0.ramAddress) == sample.directoryAddress
                }
                guard let start, Int(start.sampleIndex) < bank.slots.count else {
                    throw BankBuilderError.verificationFailed("\(song.record.name): missing start relocation")
                }
                let slot = bank.slots[Int(start.sampleIndex)]
                let resolved = bank.pool[slot.offset..<(slot.offset + slot.length)]
                guard resolved.elementsEqual(sample.data) else {
                    throw BankBuilderError.verificationFailed("\(song.record.name): sample bytes differ")
                }
                if let loopOffset = sample.loopOffset {
                    let loop = song.record.relocations.first {
                        $0.isLoopWord && Int($0.ramAddress) == sample.directoryAddress + 2
                    }
                    guard let loop, loop.addend == UInt16(truncatingIfNeeded: loopOffset) else {
                        throw BankBuilderError.verificationFailed("\(song.record.name): loop relocation wrong")
                    }
                }
            }
        }
    }
}
