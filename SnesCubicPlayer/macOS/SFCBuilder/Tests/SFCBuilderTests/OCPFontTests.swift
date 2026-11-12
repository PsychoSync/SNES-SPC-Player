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
        let chosen = URL(fileURLWithPath: "/tmp/my-font8x8.inc.c")
        model.ocpFont = chosen
        defer { model.ocpFont = nil }
        XCTAssertEqual(model.activeOCPFont, chosen)
        model.ocpFont = nil
        XCTAssertEqual(model.activeOCPFont, bundled)
    }
}
