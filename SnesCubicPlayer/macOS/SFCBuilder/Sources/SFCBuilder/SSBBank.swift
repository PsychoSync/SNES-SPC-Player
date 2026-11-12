import Foundation

/// Reads `.ssb` (Snes Sample Bank) files written by spc-bank-compiler.
///
/// This is a standalone reader that mirrors `BankContainer`, `LZSS`, `PackCodec`
/// and the restore step in `BankBuilder.verify` from spc-bank-compiler. The two
/// projects do not share code, so keep this file in step with that format.
///
/// Each song comes back as a standard SPC image: the header is kept when the
/// bank stores it, and otherwise a no-tag header is written. Sample bytes are
/// put back at the addresses in the sample directory, which is kept in RAM.

enum SSBError: Error, CustomStringConvertible {
    case invalid(String)
    case truncated
    case toolNotFound
    case toolFailed(String)

    var description: String {
        switch self {
        case let .invalid(message):
            return message
        case .truncated:
            return "the bank file ends early"
        case .toolNotFound:
            return "Exomizer was not found in the app bundle or on this Mac. Install it with: brew install exomizer"
        case let .toolFailed(message):
            return "exomizer failed: \(message)"
        }
    }
}

enum SSBCodec: Int {
    case lzss = 0
    case exomizer = 1
}

/// The layout of an SPC image, as in SPCLayout of spc-bank-compiler.
enum SSBLayout {
    static let signature = Array("SNES-SPC700 Sound File Data v0.30".utf8)
    static let headerSize = 0x100
    static let ramSize = 0x10000
    static let dspSize = 0x80
    static let extraRAMSize = 0x40
    static let fileSize = 0x10200
    static let ramOffset = 0x100
    static let dspOffset = 0x10100
    static let extraRAMOffset = 0x101C0
    static let registersOffset = 0x25
    static let tagFlagOffset = 0x23
    static let noTagFlag: UInt8 = 0x1B
    static let formatVersionMinor: UInt8 = 30
}

struct SSBSlot {
    let offset: Int
    let length: Int
}

struct SSBRelocation {
    let ramAddress: Int
    let sampleIndex: Int
    let addend: Int
    let flags: Int

    /// Set on the loop-address word of a directory entry. Start-word entries have flags 0.
    var isLoopWord: Bool { flags & 0x0001 != 0 }
}

struct SSBSong {
    let name: String
    let pc: Int
    let a: UInt8
    let x: UInt8
    let y: UInt8
    let psw: UInt8
    let sp: UInt8
    let dsp: Data
    let extraRAM: Data
    let ram: Data
    let relocations: [SSBRelocation]
    /// The 256-byte SPC header, present when the bank was built with ID666 tags kept.
    let header: Data?
}

struct SSBBank {
    let pool: Data
    let slots: [SSBSlot]
    let songs: [SSBSong]

    /// Reads and fully decodes a bank. Blobs are unpacked in parallel.
    static func load(from url: URL) throws -> SSBBank {
        try parse(Data(contentsOf: url))
    }

    static func parse(_ data: Data) throws -> SSBBank {
        var r = SSBByteReader(data)
        guard try r.bytes(4) == Data("SBK1".utf8) else {
            throw SSBError.invalid("not an SSB bank (bad magic)")
        }
        let version = try r.u16()
        guard (1...3).contains(version) else {
            throw SSBError.invalid("unsupported bank version \(version)")
        }
        let codecID = try r.u16()
        guard let codec = SSBCodec(rawValue: codecID) else {
            throw SSBError.invalid("unknown packing codec \(codecID)")
        }
        let tool: URL?
        if codec == .exomizer {
            guard let found = SSBExomizer.locate() else { throw SSBError.toolNotFound }
            tool = found
        } else {
            tool = nil
        }

        let poolSize = try r.u32()
        let slotCount = try r.u32()
        var slots: [SSBSlot] = []
        for _ in 0..<slotCount {
            let offset = try r.u32()
            let length = try r.u32()
            slots.append(SSBSlot(offset: offset, length: length))
        }
        let poolLength = try r.u32()
        let poolPacked = try r.bytes(poolLength)
        var pageCount = 0
        var blobs = [poolPacked]
        if version >= 3 {
            pageCount = try r.u32()
            let length = try r.u32()
            blobs.append(try r.bytes(length))
        }
        let songCount = try r.u32()
        for _ in 0..<songCount {
            let length = try r.u32()
            blobs.append(try r.bytes(length))
        }
        guard r.remaining == 0 else {
            throw SSBError.invalid("trailing bytes after the last song")
        }

        let unpacked = try parallelMap(blobs.count) { try unpack(blobs[$0], codec: codec, tool: tool) }
        let pool = unpacked[0]
        guard pool.count == poolSize else {
            throw SSBError.invalid("sample pool is \(pool.count) bytes, expected \(poolSize)")
        }
        for slot in slots {
            guard slot.offset >= 0, slot.length >= 0, slot.offset + slot.length <= pool.count else {
                throw SSBError.invalid("sample slot lies outside the pool")
            }
        }
        let ramPool: Data? = version >= 3 ? unpacked[1] : nil
        if let ramPool, ramPool.count != pageCount * 256 {
            throw SSBError.invalid("RAM page pool size mismatch")
        }
        let songs = try unpacked.dropFirst(version >= 3 ? 2 : 1).map {
            try parseSong($0, version: version, ramPool: ramPool)
        }
        return SSBBank(pool: pool, slots: slots, songs: songs)
    }

    /// Writes each song as a standard .spc file under `<directory>/<index>/<name>.spc`
    /// and returns the URLs in song order. A per-song folder avoids name clashes.
    func writeSongFiles(to directory: URL) throws -> [URL] {
        var urls: [URL] = []
        for (index, song) in songs.enumerated() {
            let folder = directory.appendingPathComponent("\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(Self.fileName(for: song, index: index) + ".spc")
            try spcImage(for: song).write(to: url)
            urls.append(url)
        }
        return urls
    }

    /// Rebuilds the SPC image for one song.
    func spcImage(for song: SSBSong) throws -> Data {
        var ram = [UInt8](song.ram)
        for relocation in song.relocations where !relocation.isLoopWord {
            guard relocation.sampleIndex < slots.count else {
                throw SSBError.invalid("\(song.name): relocation points past the sample table")
            }
            guard relocation.ramAddress + 1 < ram.count else {
                throw SSBError.invalid("\(song.name): relocation address is out of range")
            }
            let slot = slots[relocation.sampleIndex]
            let start = Int(ram[relocation.ramAddress]) | Int(ram[relocation.ramAddress + 1]) << 8
            guard start + slot.length <= ram.count else {
                throw SSBError.invalid("\(song.name): sample would be written past the end of RAM")
            }
            ram.replaceSubrange(start..<(start + slot.length), with: pool[slot.offset..<(slot.offset + slot.length)])
        }

        var file = [UInt8](repeating: 0, count: SSBLayout.fileSize)
        if let header = song.header {
            file.replaceSubrange(0..<SSBLayout.headerSize, with: header)
        } else {
            file.replaceSubrange(0..<SSBLayout.signature.count, with: SSBLayout.signature)
            file[0x21] = 0x1A
            file[0x22] = 0x1A
            file[SSBLayout.tagFlagOffset] = SSBLayout.noTagFlag
            file[SSBLayout.tagFlagOffset + 1] = SSBLayout.formatVersionMinor
            let registers = SSBLayout.registersOffset
            file[registers] = UInt8(song.pc & 0xFF)
            file[registers + 1] = UInt8(song.pc >> 8)
            file[registers + 2] = song.a
            file[registers + 3] = song.x
            file[registers + 4] = song.y
            file[registers + 5] = song.psw
            file[registers + 6] = song.sp
        }
        file.replaceSubrange(SSBLayout.ramOffset..<(SSBLayout.ramOffset + SSBLayout.ramSize), with: ram)
        file.replaceSubrange(SSBLayout.dspOffset..<(SSBLayout.dspOffset + SSBLayout.dspSize), with: song.dsp)
        file.replaceSubrange(
            SSBLayout.extraRAMOffset..<(SSBLayout.extraRAMOffset + SSBLayout.extraRAMSize),
            with: song.extraRAM
        )
        return Data(file)
    }

    /// A file-system-safe name for a song, based on its stored name.
    static func fileName(for song: SSBSong, index: Int) -> String {
        let cleaned = song.name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\\0"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Song \(index + 1)" : cleaned
    }

    private static func parseSong(_ data: Data, version: Int, ramPool: Data?) throws -> SSBSong {
        var r = SSBByteReader(data)
        let name = try r.string()
        let pc = try r.u16()
        let a = try r.u8()
        let x = try r.u8()
        let y = try r.u8()
        let psw = try r.u8()
        let sp = try r.u8()
        let dsp = try r.bytes(SSBLayout.dspSize)
        let extraRAM = try r.bytes(SSBLayout.extraRAMSize)
        let ram: Data
        if version >= 3 {
            guard let ramPool, ramPool.count % 256 == 0 else {
                throw SSBError.invalid("missing or invalid RAM page pool")
            }
            var restored = Data(capacity: SSBLayout.ramSize)
            for _ in 0..<(SSBLayout.ramSize / 256) {
                let index = try r.u32()
                guard index < ramPool.count / 256 else {
                    throw SSBError.invalid("RAM page index outside pool in song \(name)")
                }
                restored.append(ramPool[(index * 256)..<((index + 1) * 256)])
            }
            ram = restored
        } else {
            ram = try r.bytes(SSBLayout.ramSize)
        }
        let count = try r.u32()
        var relocations: [SSBRelocation] = []
        for _ in 0..<count {
            let ramAddress = try r.u16()
            let sampleIndex = try r.u32()
            let addend = try r.u16()
            let flags = try r.u16()
            relocations.append(SSBRelocation(
                ramAddress: ramAddress, sampleIndex: sampleIndex, addend: addend, flags: flags
            ))
        }
        var header: Data?
        if version >= 2 {
            let flag = try r.u8()
            switch flag {
            case 0:
                break
            case 1:
                header = try r.bytes(SSBLayout.headerSize)
            default:
                throw SSBError.invalid("bad header flag \(flag) in song \(name)")
            }
        }
        guard r.remaining == 0 else {
            throw SSBError.invalid("trailing bytes in song \(name)")
        }
        return SSBSong(name: name, pc: pc, a: a, x: x, y: y, psw: psw, sp: sp,
                       dsp: dsp, extraRAM: extraRAM, ram: ram, relocations: relocations,
                       header: header)
    }

    private static func unpack(_ blob: Data, codec: SSBCodec, tool: URL?) throws -> Data {
        switch codec {
        case .lzss:
            return try SSBLZSS.decompress(blob)
        case .exomizer:
            var r = SSBByteReader(blob)
            let size = try r.u32()
            let rest = r.remaining
            let stream = try r.bytes(rest)
            if size == 0 {
                guard stream.isEmpty else { throw SSBError.invalid("stray bytes after an empty Exomizer blob") }
                return Data()
            }
            guard let tool else { throw SSBError.toolNotFound }
            let output = try SSBExomizer.decompress(stream, tool: tool)
            guard output.count == size else {
                throw SSBError.invalid("Exomizer output is \(output.count) bytes, expected \(size)")
            }
            return output
        }
    }

    /// Runs `transform` for every index on all cores and returns the results in order.
    /// The first error is thrown after all work finishes.
    private static func parallelMap<T>(_ count: Int, _ transform: (Int) throws -> T) throws -> [T] {
        guard count > 0 else { return [] }
        var results = [T?](repeating: nil, count: count)
        var failure: Error?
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
        }
        if let failure { throw failure }
        return results.map { $0! }
    }
}

/// Little-endian reader over a `Data` value. Every read is bounds-checked.
/// Returned `Data` values are zero-based copies.
private struct SSBByteReader {
    private let data: Data
    private var offset = 0

    init(_ data: Data) {
        self.data = data
    }

    var remaining: Int { data.count - offset }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw SSBError.truncated }
        let start = data.startIndex + offset
        offset += count
        return Data(data[start..<(start + count)])
    }

    mutating func u8() throws -> UInt8 {
        try bytes(1)[0]
    }

    mutating func u16() throws -> Int {
        let b = try bytes(2)
        return Int(b[0]) | Int(b[1]) << 8
    }

    mutating func u32() throws -> Int {
        let b = try bytes(4)
        return Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
    }

    mutating func string() throws -> String {
        let count = try u16()
        guard let text = String(data: try bytes(count), encoding: .utf8) else {
            throw SSBError.invalid("song name is not valid UTF-8")
        }
        return text
    }
}

/// Decoder for the LZSS stream written by spc-bank-compiler.
///
/// Stream layout: a u32 little-endian uncompressed size, then groups of 8 tokens.
/// Each group starts with a flag byte, where bit i = 1 means token i is a literal
/// byte, and bit i = 0 means token i is a 2-byte match:
///   byte 0: low 8 bits of (distance - 1)
///   byte 1: high 4 bits of (distance - 1) in bits 4-7, length - 3 in bits 0-3
private enum SSBLZSS {
    static func decompress(_ data: Data) throws -> Data {
        var r = SSBByteReader(data)
        let size = try r.u32()
        let rest = r.remaining
        let src = [UInt8](try r.bytes(rest))

        var out: [UInt8] = []
        // A match token expands to at most 18 bytes, so the input bounds the useful reservation.
        out.reserveCapacity(min(size, src.count * 9))
        var i = 0
        while out.count < size {
            guard i < src.count else { throw SSBError.truncated }
            let flags = src[i]
            i += 1
            for bit in 0..<8 where out.count < size {
                if flags & (1 << bit) != 0 {
                    guard i < src.count else { throw SSBError.truncated }
                    out.append(src[i])
                    i += 1
                } else {
                    guard i + 1 < src.count else { throw SSBError.truncated }
                    let b0 = Int(src[i])
                    let b1 = Int(src[i + 1])
                    i += 2
                    let distance = (((b1 >> 4) << 8) | b0) + 1
                    let length = (b1 & 0x0F) + 3
                    guard distance <= out.count else { throw SSBError.invalid("LZSS distance reaches before the start") }
                    guard out.count + length <= size else { throw SSBError.invalid("LZSS match runs past the output") }
                    let start = out.count - distance
                    for k in 0..<length {
                        out.append(out[start + k])
                    }
                }
            }
        }
        return Data(out)
    }
}

/// Runs the `exomizer` command-line tool in raw mode.
private enum SSBExomizer {
    /// Exomizer ships inside the app bundle, so no install or PATH lookup is needed.
    static func locate() -> URL? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let path = resources.appendingPathComponent("exomizer").path
        return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    static func decompress(_ stream: Data, tool: URL) throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sfc-builder-ssb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let inputURL = directory.appendingPathComponent("in.bin")
        let outputURL = directory.appendingPathComponent("out.bin")
        try stream.write(to: inputURL)

        let process = Process()
        process.executableURL = tool
        process.arguments = ["raw", "-d", "-B", "-q", "-o", outputURL.path, inputURL.path]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSBError.toolFailed(text.isEmpty ? "exit status \(process.terminationStatus)" : text)
        }
        return try Data(contentsOf: outputURL)
    }
}
