import Foundation

/// A BRR sample that one or more voices of a song reference through the
/// S-SMP source directory.
public struct ResolvedSample: Equatable {
    /// Source number (SRCN) the voice used to select this entry.
    public let srcn: UInt8
    /// Absolute RAM address of this entry in the source directory.
    public let directoryAddress: Int
    /// Absolute RAM address where the BRR data starts.
    public let start: Int
    /// BRR bytes from `start` up to and including the end block.
    public let data: Data
    /// Whether the sample's end block loops.
    public let loops: Bool
    /// Loop address minus `start`, in bytes. Set only when `loops` is true.
    /// The value may be negative or past the end, so relocation stores it modulo 65536.
    public let loopOffset: Int?
}

/// Result of inspecting one song's DSP state and RAM.
public struct SongAnalysis: Equatable {
    public var samples: [ResolvedSample]
    /// SRCN values used by voices that could not be resolved to valid BRR.
    public var unresolvedVoices: [UInt8]
}

/// Resolves the S-SMP sample directory (DIR) for a song.
///
/// The DSP register DIR ($5D) gives the directory page: entries are at
/// DIR * 256 + SRCN * 4. Each entry is two little-endian words: the BRR
/// start address, then the loop start address. Voice `n` selects its
/// sample with the SRCN register at DSP address n * 0x10 + 0x04.
public enum SampleDirectory {
    public static let dirRegister = 0x5D

    public static func analyze(_ snapshot: SPCSnapshot) -> SongAnalysis {
        let dir = Int(snapshot.dsp[snapshot.dsp.startIndex + dirRegister])
        let base = dir * 256

        var seen = Set<UInt8>()
        var samples: [ResolvedSample] = []
        var unresolved: [UInt8] = []

        for voice in 0..<8 {
            let srcn = snapshot.dsp[snapshot.dsp.startIndex + voice * 0x10 + 0x04]
            guard seen.insert(srcn).inserted else { continue }

            let entry = base + Int(srcn) * 4
            guard entry + 4 <= snapshot.ram.count else {
                unresolved.append(srcn)
                continue
            }

            let start = Int(word(snapshot.ram, entry))
            let loopAddress = Int(word(snapshot.ram, entry + 2))
            // An all-zero entry means this SRCN has no sample defined. Unused
            // voices default to SRCN 0, so skip these instead of reporting them.
            if start == 0 && loopAddress == 0 { continue }
            guard let scan = BRR.scan(snapshot.ram, from: start) else {
                unresolved.append(srcn)
                continue
            }

            let data = snapshot.ram.subdata(in: (snapshot.ram.startIndex + start)..<(snapshot.ram.startIndex + start + scan.length))
            let loopOffset: Int? = scan.loops ? loopAddress - start : nil

            samples.append(ResolvedSample(
                srcn: srcn,
                directoryAddress: entry,
                start: start,
                data: data,
                loops: scan.loops,
                loopOffset: loopOffset
            ))
        }

        return SongAnalysis(samples: samples, unresolvedVoices: unresolved)
    }

    private static func word(_ ram: Data, _ offset: Int) -> UInt16 {
        let i = ram.startIndex + offset
        return UInt16(ram[i]) | (UInt16(ram[i + 1]) << 8)
    }
}
