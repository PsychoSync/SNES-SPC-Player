import XCTest
@testable import SFCBuilder

final class ROMBuilderCommandLineTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/tmp/SnesCubicPlayer")
    private let font = URL(fileURLWithPath: "/tmp/font8x8.inc.c")
    private let output = URL(fileURLWithPath: "/tmp/out.sfc")

    private func commandLine(hirom: Bool = true, compression: CompressionSettings = CompressionSettings(),
                             font: URL? = nil, output: URL? = nil) -> [String] {
        ROMBuilder.commandLine(project: project, songPaths: ["/spc/a.spc"], hirom: hirom,
                               compression: compression, font: font, output: output, fitFirst: false,
                               exomizer: "/bin/exomizer", tass: nil)
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    func testCompressionOffSendsCodecNone() {
        let arguments = commandLine(compression: CompressionSettings(enabled: false, codec: "exomizer"))
        XCTAssertEqual(value(after: "--codec", in: arguments), "none")
    }

    func testEnabledCompressionSendsSelectedCodec() {
        for codec in ["auto", "lzss", "exomizer"] {
            let arguments = commandLine(compression: CompressionSettings(enabled: true, codec: codec))
            XCTAssertEqual(value(after: "--codec", in: arguments), codec)
        }
    }

    func testFontIsPassedToBuilder() {
        let arguments = commandLine(font: font, output: output)
        XCTAssertEqual(value(after: "--ocp-font", in: arguments), font.path)
        XCTAssertEqual(value(after: "--hook-policy", in: arguments), "release")
    }

    func testNoFontMeansNoFontFlag() {
        XCTAssertNil(value(after: "--ocp-font", in: commandLine(output: output)))
    }

    func testHiROMAndExHiROMSelectMode() {
        XCTAssertEqual(value(after: "--mode", in: commandLine(hirom: true)), "hirom")
        XCTAssertEqual(value(after: "--mode", in: commandLine(hirom: false)), "exhirom")
    }

    func testDryRunOmitsOutputAndSongsFollowSeparator() {
        let arguments = commandLine(font: font, output: nil)
        XCTAssertEqual(value(after: "--hook-policy", in: arguments), "release")
        XCTAssertTrue(arguments.contains("--dry-run"))
        XCTAssertFalse(arguments.contains("--out"))
        XCTAssertEqual(Array(arguments.suffix(2)), ["--", "/spc/a.spc"])
    }
}
