import Foundation

/// One directory-word patch applied when a song is loaded.
///
/// At load time the word at `ramAddress` is set to
/// `poolBase + slots[sampleIndex].offset + addend` (mod 65536).
public struct RelocationEntry: Equatable {
    /// The addend holds a loop address, so the word is the loop start.
    public static let flagLoopWord: UInt16 = 0x0001
    /// The sample's end block loops.
    public static let flagLooped: UInt16 = 0x0002

    public let ramAddress: UInt16
    public let sampleIndex: UInt32
    public let addend: UInt16
    public let flags: UInt16

    public var isLoopWord: Bool { flags & RelocationEntry.flagLoopWord != 0 }
}

/// Builds the relocation entries that connect a song's directory to the pool.
public enum Relocation {
    /// Returns the start-word patch for one sample use, plus a loop-word patch
    /// when the sample loops. The loop addend is stored modulo 65536, so
    /// negative offsets still resolve correctly after the base is added.
    public static func entries(for sample: ResolvedSample, libraryIndex: Int) -> [RelocationEntry] {
        let index = UInt32(libraryIndex)
        var result = [
            RelocationEntry(
                ramAddress: UInt16(sample.directoryAddress),
                sampleIndex: index,
                addend: 0,
                flags: 0
            )
        ]
        if let loopOffset = sample.loopOffset {
            result.append(RelocationEntry(
                ramAddress: UInt16(sample.directoryAddress + 2),
                sampleIndex: index,
                addend: UInt16(truncatingIfNeeded: loopOffset),
                flags: RelocationEntry.flagLoopWord | RelocationEntry.flagLooped
            ))
        }
        return result
    }
}
