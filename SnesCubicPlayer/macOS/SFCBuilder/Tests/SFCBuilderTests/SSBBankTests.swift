import XCTest
@testable import SFCBuilder

final class SSBBankTests: XCTestCase {
    private func append(_ value: Int, bytes: Int, to data: inout Data) {
        for shift in 0..<bytes {
            data.append(UInt8(truncatingIfNeeded: value >> (shift * 8)))
        }
    }

    private func packed(_ data: Data) -> Data {
        var result = Data()
        append(data.count, bytes: 4, to: &result)
        for offset in stride(from: 0, to: data.count, by: 8) {
            result.append(0xFF)
            result.append(data[offset..<min(offset + 8, data.count)])
        }
        return result
    }

    private func bank(version: Int, badIndex: Bool = false, pageCount: Int = 1, songCount: Int = 1) -> Data {
        let page = Data((0..<256).map { UInt8($0) })
        var song = Data()
        append(4, bytes: 2, to: &song)
        song.append(Data("test".utf8))
        append(0x0400, bytes: 2, to: &song)
        song.append(contentsOf: [1, 2, 3, 4, 0xEF])
        song.append(Data(count: 128 + 64))
        if version >= 3 {
            for index in 0..<256 {
                append(badIndex && index == 255 ? Int(UInt32.max) : 0, bytes: 4, to: &song)
            }
        } else {
            for _ in 0..<256 { song.append(page) }
        }
        append(0, bytes: 4, to: &song)
        if version >= 2 { song.append(0) }
        var result = Data("SBK1".utf8)
        append(version, bytes: 2, to: &result)
        append(0, bytes: 2, to: &result)
        append(0, bytes: 4, to: &result)
        append(0, bytes: 4, to: &result)
        let emptyPool = packed(Data())
        append(emptyPool.count, bytes: 4, to: &result)
        result.append(emptyPool)
        if version >= 3 {
            append(pageCount, bytes: 4, to: &result)
            let pool = packed(page)
            append(pool.count, bytes: 4, to: &result)
            result.append(pool)
        }
        append(songCount, bytes: 4, to: &result)
        let record = packed(song)
        for _ in 0..<songCount {
            append(record.count, bytes: 4, to: &result)
            result.append(record)
        }
        return result
    }

    func testAllVersionsReconstructSameSPCState() throws {
        let legacy = try SSBBank.parse(bank(version: 1))
        let expected = try legacy.spcImage(for: XCTUnwrap(legacy.songs.first))
        XCTAssertEqual(expected[0x25], 0)
        XCTAssertEqual(expected[0x26], 4)
        XCTAssertEqual(expected[0x27], 1)
        let expectedRAM = Data((0..<65536).map { UInt8(truncatingIfNeeded: $0) })
        XCTAssertEqual(Data(expected[0x100..<0x10100]), expectedRAM)
        for version in [2, 3] {
            let decoded = try SSBBank.parse(bank(version: version))
            XCTAssertEqual(try decoded.spcImage(for: XCTUnwrap(decoded.songs.first)), expected)
        }
    }

    func testRejectsOutOfRangeRAMPageIndex() {
        XCTAssertThrowsError(try SSBBank.parse(bank(version: 3, badIndex: true))) { error in
            XCTAssertEqual(String(describing: error), "RAM page index outside pool in song test")
        }
    }

    func testRejectsWrongRAMPoolSize() {
        XCTAssertThrowsError(try SSBBank.parse(bank(version: 3, pageCount: 2))) { error in
            XCTAssertEqual(String(describing: error), "RAM page pool size mismatch")
        }
    }

    func testRejectsTruncatedVersionThreeBank() {
        XCTAssertThrowsError(try SSBBank.parse(Data(bank(version: 3).dropLast())))
    }

    func testTimingOnlyHeadersReachPlaybackMetadataWithoutTextTags() throws {
        let decoded = try SSBBank.parse(bank(version: 3))
        let original = try XCTUnwrap(decoded.songs.first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for seconds in [5, 150, 151, 240, 1200, 8190] {
            var header = Data(try decoded.spcImage(for: original).prefix(256))
            header[0x23] = 0x1A
            if seconds <= 999 {
                header.replaceSubrange(0xA9..<0xAC, with: Data(String(format: "%03d", seconds).utf8))
            } else {
                header[0xA9] = UInt8(truncatingIfNeeded: seconds)
                header[0xAA] = UInt8(truncatingIfNeeded: seconds >> 8)
            }
            let song = SSBSong(
                name: original.name, pc: original.pc, a: original.a, x: original.x,
                y: original.y, psw: original.psw, sp: original.sp, dsp: original.dsp,
                extraRAM: original.extraRAM, ram: original.ram,
                relocations: original.relocations, header: header
            )
            let url = folder.appendingPathComponent("\(seconds).spc")
            try decoded.spcImage(for: song).write(to: url)
            let info = try XCTUnwrap(SongInfo.read(from: url))
            XCTAssertEqual(info.lengthMs, seconds * 1000)
            XCTAssertEqual(info.title, "")
            XCTAssertEqual(info.artist, "")
            XCTAssertEqual(info.game, "")
        }
    }

    func testWholeBankAndSubsetSurviveClosingBrowserStaging() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("synthetic.ssb")
        try bank(version: 3, songCount: 6).write(to: url)
        let playlist = Playlist()
        defer { playlist.tearDown() }
        let whole = playlist.add([url])
        XCTAssertEqual(whole.added, 6)
        XCTAssertEqual(whole.errors, [])
        XCTAssertEqual(playlist.add([url]).duplicates, 6)
        playlist.remove(at: IndexSet(integersIn: 0..<6))
        let browserRoot = root.appendingPathComponent("browser")
        let files = try SSBBank.load(from: url).writeSongFiles(to: browserRoot)
        let selected = playlist.add(Array(files.prefix(5)))
        XCTAssertEqual(selected.added, 5)
        try FileManager.default.removeItem(at: browserRoot)
        for song in playlist.songs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: song.url.path))
            XCTAssertNotNil(SongInfo.read(from: song.url))
        }
        XCTAssertEqual(playlist.songs.count, 5)
        if ROMBuilder.findProjectDirectory() != nil {
            let report = try ROMBuilder.estimate(
                songs: playlist.songs, hirom: true,
                compression: CompressionSettings(enabled: true), font: ROMBuilder.bundledOCPFont()
            )
            let used = try XCTUnwrap(report.romBytesUsed)
            let free = try XCTUnwrap(report.romBytesFree)
            let capacity = try XCTUnwrap(report.romBytesCapacity)
            XCTAssertEqual(used + free, capacity)
            XCTAssertLessThan(used, 5 * 0x20000)
            XCTAssertEqual(report.songsIncluded, 5)
            XCTAssertGreaterThan(free, 0)
            XCTAssertTrue(report.fits)
        }
    }

    func testBadBankReportsErrorRatherThanSilentSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("broken.ssb")
        try Data([1, 2, 3]).write(to: url)
        let playlist = Playlist()
        defer { playlist.tearDown() }
        XCTAssertEqual(playlist.add([url]).errors.count, 1)
        XCTAssertTrue(playlist.songs.isEmpty)
    }
}
