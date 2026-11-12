import XCTest
@testable import SFCBuilder

final class FontImportTests: XCTestCase {
    /// BlockZone is an 8-pixel font in the repository, so it is the fixture for outline conversion.
    private func blockZone() throws -> URL {
        let project = try XCTUnwrap(ROMBuilder.findProjectDirectory(), "run the tests from a checkout")
        return project.appendingPathComponent("assets/fonts/BlockZone.ttf")
    }

    private func rows(_ glyph: [UInt8]) -> [String] {
        glyph.map { byte in String((0..<8).map { bit in byte & (0x80 >> bit) != 0 ? "#" : "." }) }
    }

    func testOutlineFontRendersCP437Table() throws {
        let glyphs = try FontImport.renderGlyphs(from: try blockZone())
        XCTAssertEqual(glyphs.count, 256)
        XCTAssertTrue(glyphs[0].allSatisfy { $0 == 0 }, "code 0 is blank")
        XCTAssertTrue(glyphs[32].allSatisfy { $0 == 0 }, "space is blank")
        XCTAssertTrue(glyphs[65].contains { $0 != 0 }, "'A' is drawn")
    }

    func testConvertedTableIsReadableByTheBuilder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try FontImport.tableFile(for: try blockZone(), in: directory)
        let text = try String(contentsOf: table, encoding: .utf8)
        XCTAssertTrue(text.contains("unsigned char plFont88[256][8] ="))
        XCTAssertEqual(text.components(separatedBy: "/* U+").count - 1, 256)
        XCTAssertTrue(text.contains("/* U+0041 */"))
    }

    func testRejectsFileThatIsNotAFont() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).ttf")
        try "not a font".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try FontImport.validate(file))
    }

    func testRejectsTextThatIsNotATable() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("font-\(UUID().uuidString).c")
        try "int main(void) { return 0; }".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try FontImport.validate(file))
    }

    func testAcceptsBuiltInTable() throws {
        let table = try XCTUnwrap(ROMBuilder.bundledOCPFont())
        XCTAssertNoThrow(try FontImport.validate(table))
    }
}
