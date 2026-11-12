import XCTest
@testable import SFCBuilder

final class OCPFontTests: XCTestCase {
    func testBundledFontIsTheOpenCubicPlayerTable() throws {
        let url = try XCTUnwrap(ROMBuilder.bundledOCPFont(), "run the tests from a checkout that has assets/fonts")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("unsigned char plFont88[256][8]"))
    }

    func testChosenFontOverridesBundledFont() throws {
        let model = AppModel()
        let bundled = try XCTUnwrap(model.activeOCPFont)
        let chosen = FileManager.default.temporaryDirectory.appendingPathComponent("my-font-\(UUID().uuidString).c")
        try "unsigned char plFont88[256][8] = {}".write(to: chosen, atomically: true, encoding: .utf8)
        defer {
            model.ocpFont = nil
            try? FileManager.default.removeItem(at: chosen)
        }
        model.ocpFont = chosen
        XCTAssertEqual(model.activeOCPFont, chosen)
        try FileManager.default.removeItem(at: chosen)
        XCTAssertEqual(model.activeOCPFont, bundled, "a replacement that was deleted falls back to the built-in font")
    }
}
