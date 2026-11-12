import Foundation

/// One track as stored in a bank: the S-SMP state needed to resume playback,
/// the stripped RAM image, and the relocation patches for its sample directory.
///
/// Sample bytes are removed from `ram` and supplied from the shared pool at load time.
/// `header` holds the original header or a timing-only header without ID666 text.
public struct SongRecord: Equatable {
    public static let ramSize = SPCLayout.ramSize
    public static let dspSize = SPCLayout.dspSize
    public static let extraRAMSize = SPCLayout.extraRAMSize

    public var name: String
    public var pc: UInt16
    public var a: UInt8
    public var x: UInt8
    public var y: UInt8
    public var psw: UInt8
    public var sp: UInt8
    public var dsp: Data
    public var extraRAM: Data
    public var ram: Data
    public var relocations: [RelocationEntry]
    /// Original or timing-only 0x100-byte SPC header; nil when neither is kept.
    public var header: Data?
}

/// A compiled bank: one shared sample pool plus the song records.
public struct SampleBank: Equatable {
    public var pool: Data
    public var slots: [SampleSlot]
    public var songs: [SongRecord]
}

/// Binary `.ssb` (Snes Sample Bank) container.
///
/// Layout (all integers little-endian):
///   magic        4 bytes  "SBK1"
///   version      u16      2 or 3
///   codec        u16      PackCodec raw value (0 = LZSS, 1 = Exomizer)
///   poolSize     u32      uncompressed pool size in bytes
///   slotCount    u32
///   slots        slotCount x (offset u32, length u32)
///   poolPacked   u32 length, then the pool packed with `codec`
///   RAM pool     version 3 only: pageCount u32, packed length u32, packed pages
///   songCount    u32
///   songs        songCount x (packed length u32, then the SongRecord packed with `codec`)
///
/// Banks written before the codec field existed have 0 there, so they decode as LZSS.
///
/// A SongRecord is: name (u16 length + UTF-8), pc u16, a, x, y, psw, sp u8,
/// dsp (128 bytes), extraRAM (64 bytes), ram (65536 bytes), relocationCount u32,
/// then relocationCount x (ramAddress u16, sampleIndex u32, addend u16, flags u16).
/// Version 2 adds hasHeader u8 (0 or 1) after the relocations, followed by the
/// 256-byte SPC header when it is 1. Version 1 records have no such field.
/// Version 3 replaces the 65536 RAM bytes with 256 u32 indices into a shared
/// pool of 256-byte RAM pages. All other song fields remain unchanged.
public enum BankContainer {
    public static let magic = Data("SBK1".utf8)
    /// The newest version written by `encode` (version 2 is kept when smaller).
    public static let version: UInt16 = 3
    /// Versions `decode` accepts.
    public static let readableVersions: ClosedRange<UInt16> = 1...3
    static let ramPageSize = 256

    /// Packs both RAM layouts and keeps the smaller bank. `progress` starts at
    /// zero, then reports completed blobs across both candidates.
    public static func encode(
        _ bank: SampleBank,
        codec: PackCodec = .lzss,
        progress: (_ completed: Int, _ total: Int) -> Void = { _, _ in }
    ) throws -> Data {
        let packer = try Packer(codec: codec)
        let legacySongs = try bank.songs.map { try encodeSong($0) }
        var pages = Data()
        var indices: [Data: UInt32] = [:]
        let sharedSongs = try bank.songs.map { song in
            var map: [UInt32] = []
            for offset in stride(from: 0, to: SongRecord.ramSize, by: ramPageSize) {
                let page = song.ram.subdata(in: offset..<(offset + ramPageSize))
                if let index = indices[page] {
                    map.append(index)
                } else {
                    let index = UInt32(pages.count / ramPageSize)
                    indices[page] = index
                    pages.append(page)
                    map.append(index)
                }
            }
            return try encodeSong(song, ramPages: map)
        }
        let blobs = [bank.pool] + legacySongs + [pages] + sharedSongs
        progress(0, blobs.count)
        let packed = try parallelMap(blobs.count, progress: progress) { try packer.pack(blobs[$0]) }
        let legacy = serialize(bank, codec: codec, packedPool: packed[0],
                               packedSongs: Array(packed[1..<(1 + bank.songs.count)]))
        let shared = serialize(bank, codec: codec, packedPool: packed[0],
                               packedSongs: Array(packed[(2 + bank.songs.count)...]),
                               ramPool: (indices.count, packed[1 + bank.songs.count]))
        return shared.count < legacy.count ? shared : legacy
    }

    static func serialize(
        _ bank: SampleBank, codec: PackCodec, packedPool: Data, packedSongs: [Data],
        ramPool: (count: Int, packed: Data)? = nil
    ) -> Data {
        var w = ByteWriter()
        w.bytes(magic)
        w.u16(ramPool == nil ? 2 : version)
        w.u16(codec.rawValue)
        w.u32(UInt32(bank.pool.count))
        w.u32(UInt32(bank.slots.count))
        for slot in bank.slots {
            w.u32(UInt32(slot.offset))
            w.u32(UInt32(slot.length))
        }
        w.u32(UInt32(packedPool.count))
        w.bytes(packedPool)
        if let ramPool {
            w.u32(UInt32(ramPool.count))
            w.u32(UInt32(ramPool.packed.count))
            w.bytes(ramPool.packed)
        }

        w.u32(UInt32(bank.songs.count))
        for blob in packedSongs {
            w.u32(UInt32(blob.count))
            w.bytes(blob)
        }
        return w.data
    }

    public static func decode(
        _ data: Data,
        progress: (_ completed: Int, _ total: Int) -> Void = { _, _ in }
    ) throws -> SampleBank {
        var r = ByteReader(data)
        guard try r.bytes(4) == magic else {
            throw FormatError.badMagic("expected SBK1")
        }
        let version = try r.u16()
        guard readableVersions.contains(version) else {
            throw FormatError.unsupportedVersion(version)
        }
        let codecID = try r.u16()
        guard let codec = PackCodec(rawValue: codecID) else {
            throw FormatError.invalid("unknown packing codec \(codecID)")
        }
        let packer = try Packer(codec: codec)

        let poolSize = Int(try r.u32())
        let slotCount = Int(try r.u32())
        var slots: [SampleSlot] = []
        slots.reserveCapacity(slotCount)
        for _ in 0..<slotCount {
            slots.append(SampleSlot(offset: Int(try r.u32()), length: Int(try r.u32())))
        }
        let poolPacked = try r.bytes(Int(try r.u32()))
        var pageCount = 0
        var blobs = [poolPacked]
        if version >= 3 {
            pageCount = Int(try r.u32())
            blobs.append(try r.bytes(Int(try r.u32())))
        }
        let songCount = Int(try r.u32())
        for _ in 0..<songCount {
            blobs.append(try r.bytes(Int(try r.u32())))
        }
        guard r.remaining == 0 else {
            throw FormatError.invalid("trailing bytes after last song")
        }

        progress(0, blobs.count)
        let unpacked = try parallelMap(blobs.count, progress: progress) { try packer.unpack(blobs[$0]) }
        let pool = unpacked[0]
        guard pool.count == poolSize else {
            throw FormatError.invalid("pool size mismatch")
        }
        let ramPool: Data? = version >= 3 ? unpacked[1] : nil
        if let ramPool, ramPool.count != pageCount * ramPageSize {
            throw FormatError.invalid("RAM page pool size mismatch")
        }
        let songs = try unpacked.dropFirst(version >= 3 ? 2 : 1).map {
            try decodeSong($0, version: version, ramPool: ramPool)
        }
        return SampleBank(pool: pool, slots: slots, songs: songs)
    }

    /// Runs `transform` for every index on all cores and returns the results in order.
    /// Each Exomizer call is its own process with its own temporary folder, so the
    /// calls do not interfere. The first error is rethrown after all work finishes.
    private static func parallelMap<T>(
        _ count: Int,
        progress: (_ completed: Int, _ total: Int) -> Void,
        _ transform: (Int) throws -> T
    ) throws -> [T] {
        guard count > 0 else { return [] }
        var results = [T?](repeating: nil, count: count)
        var failure: Error?
        var completed = 0
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let outcome = Result { try transform(index) }
            lock.lock()
            defer { lock.unlock() }
            switch outcome {
            case let .success(value):
                results[index] = value
            case let .failure(error):
                if failure == nil { failure = error }
            }
            completed += 1
            progress(completed, count)
        }
        if let failure { throw failure }
        return results.map { $0! }
    }

    static func encodeSong(_ song: SongRecord, ramPages: [UInt32]? = nil) throws -> Data {
        guard song.dsp.count == SongRecord.dspSize,
              song.extraRAM.count == SongRecord.extraRAMSize,
              song.ram.count == SongRecord.ramSize else {
            throw FormatError.invalid("song \(song.name) has wrong state sizes")
        }
        var w = ByteWriter()
        try w.string(song.name)
        w.u16(song.pc)
        w.u8(song.a)
        w.u8(song.x)
        w.u8(song.y)
        w.u8(song.psw)
        w.u8(song.sp)
        w.bytes(song.dsp)
        w.bytes(song.extraRAM)
        if let ramPages {
            guard ramPages.count == SongRecord.ramSize / ramPageSize else {
                throw FormatError.invalid("song \(song.name) has wrong RAM page count")
            }
            for index in ramPages { w.u32(index) }
        } else {
            w.bytes(song.ram)
        }
        w.u32(UInt32(song.relocations.count))
        for entry in song.relocations {
            w.u16(entry.ramAddress)
            w.u32(entry.sampleIndex)
            w.u16(entry.addend)
            w.u16(entry.flags)
        }
        if let header = song.header {
            guard header.count == SPCLayout.headerSize else {
                throw FormatError.invalid("song \(song.name) has wrong header size")
            }
            w.u8(1)
            w.bytes(header)
        } else {
            w.u8(0)
        }
        return w.data
    }

    static func decodeSong(_ data: Data, version: UInt16, ramPool: Data? = nil) throws -> SongRecord {
        var r = ByteReader(data)
        let name = try r.string()
        let pc = try r.u16()
        let a = try r.u8()
        let x = try r.u8()
        let y = try r.u8()
        let psw = try r.u8()
        let sp = try r.u8()
        let dsp = try r.bytes(SongRecord.dspSize)
        let extraRAM = try r.bytes(SongRecord.extraRAMSize)
        let ram: Data
        if version >= 3 {
            guard let ramPool, ramPool.count % ramPageSize == 0 else {
                throw FormatError.invalid("missing or invalid RAM page pool")
            }
            var restored = Data(capacity: SongRecord.ramSize)
            for _ in 0..<(SongRecord.ramSize / ramPageSize) {
                let index = Int(try r.u32())
                guard index < ramPool.count / ramPageSize else {
                    throw FormatError.invalid("RAM page index outside pool in song \(name)")
                }
                restored.append(ramPool[(index * ramPageSize)..<((index + 1) * ramPageSize)])
            }
            ram = restored
        } else {
            ram = try r.bytes(SongRecord.ramSize)
        }
        let count = Int(try r.u32())
        var relocations: [RelocationEntry] = []
        relocations.reserveCapacity(count)
        for _ in 0..<count {
            relocations.append(RelocationEntry(
                ramAddress: try r.u16(),
                sampleIndex: try r.u32(),
                addend: try r.u16(),
                flags: try r.u16()
            ))
        }
        var header: Data?
        if version >= 2 {
            switch try r.u8() {
            case 0:
                break
            case 1:
                header = try r.bytes(SPCLayout.headerSize)
            case let flag:
                throw FormatError.invalid("bad header flag \(flag) in song \(name)")
            }
        }
        guard r.remaining == 0 else {
            throw FormatError.invalid("trailing bytes in song \(name)")
        }
        return SongRecord(name: name, pc: pc, a: a, x: x, y: y, psw: psw, sp: sp,
                          dsp: dsp, extraRAM: extraRAM, ram: ram, relocations: relocations,
                          header: header)
    }
}
