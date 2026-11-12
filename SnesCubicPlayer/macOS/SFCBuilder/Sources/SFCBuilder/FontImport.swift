import CoreGraphics
import CoreText
import Foundation

/// Makes the 512x224 player's 8x8 font from a chosen file. Accepts a TrueType or OpenType outline font, which
/// is rendered glyph by glyph, or a font8x8.inc.c table, which is used as it is. build_rom.py reads the result.
enum FontImport {
    enum Failure: LocalizedError {
        case notAFont(String)
        case noGlyphs(String)
        case notATable(String)

        var errorDescription: String? {
            switch self {
            case .notAFont(let name):
                return "\(name) is not a TrueType or OpenType font. Collections (.ttc) are not supported; use a .ttf or .otf file."
            case .noGlyphs(let name):
                return "No glyphs could be drawn from \(name). Check that it is a font with outlines."
            case .notATable(let name):
                return "\(name) is not a font8x8.inc.c table (plFont88[256][8])."
            }
        }
    }

    static let outlineExtensions = ["ttf", "otf"]
    static let tableExtension = "c"
    private static let tableMark = "plFont88[256][8]"

    /// Unicode code point each CP437 display code shows, as in tools/ocp_font.py cp437_codepoint().
    static let cp437Unicode: [UInt32] = [
        0x0000, 0x263A, 0x263B, 0x2665, 0x2666, 0x2663, 0x2660, 0x2022, 0x25D8, 0x25CB, 0x25D9, 0x2642,
        0x2640, 0x266A, 0x266B, 0x263C, 0x25BA, 0x25C4, 0x2195, 0x203C, 0x00B6, 0x00A7, 0x25AC, 0x21A8,
        0x2191, 0x2193, 0x2192, 0x2190, 0x221F, 0x2194, 0x25B2, 0x25BC, 0x0020, 0x0021, 0x0022, 0x0023,
        0x0024, 0x0025, 0x0026, 0x0027, 0x0028, 0x0029, 0x002A, 0x002B, 0x002C, 0x002D, 0x002E, 0x002F,
        0x0030, 0x0031, 0x0032, 0x0033, 0x0034, 0x0035, 0x0036, 0x0037, 0x0038, 0x0039, 0x003A, 0x003B,
        0x003C, 0x003D, 0x003E, 0x003F, 0x0040, 0x0041, 0x0042, 0x0043, 0x0044, 0x0045, 0x0046, 0x0047,
        0x0048, 0x0049, 0x004A, 0x004B, 0x004C, 0x004D, 0x004E, 0x004F, 0x0050, 0x0051, 0x0052, 0x0053,
        0x0054, 0x0055, 0x0056, 0x0057, 0x0058, 0x0059, 0x005A, 0x005B, 0x005C, 0x005D, 0x005E, 0x005F,
        0x0060, 0x0061, 0x0062, 0x0063, 0x0064, 0x0065, 0x0066, 0x0067, 0x0068, 0x0069, 0x006A, 0x006B,
        0x006C, 0x006D, 0x006E, 0x006F, 0x0070, 0x0071, 0x0072, 0x0073, 0x0074, 0x0075, 0x0076, 0x0077,
        0x0078, 0x0079, 0x007A, 0x007B, 0x007C, 0x007D, 0x007E, 0x2302, 0x00C7, 0x00FC, 0x00E9, 0x00E2,
        0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2,
        0x00A3, 0x00A5, 0x20A7, 0x0192, 0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA,
        0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB, 0x2591, 0x2592, 0x2593, 0x2502,
        0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566,
        0x2560, 0x2550, 0x256C, 0x2567, 0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B,
        0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580, 0x03B1, 0x00DF, 0x0393, 0x03C0,
        0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A,
        0x207F, 0x00B2, 0x25A0, 0x00A0,
    ]

    static func isOutlineFont(_ url: URL) -> Bool {
        outlineExtensions.contains(url.pathExtension.lowercased())
    }

    /// Throws with the reason when the file cannot be used as the player font.
    static func validate(_ url: URL) throws {
        if isOutlineFont(url) {
            _ = try renderGlyphs(from: url)
        } else {
            try checkTable(url)
        }
    }

    /// The table file build_rom.py should read for this font. Outline fonts are rendered into `directory`.
    static func tableFile(for url: URL, in directory: URL) throws -> URL {
        guard isOutlineFont(url) else {
            try checkTable(url)
            return url
        }
        let glyphs = try renderGlyphs(from: url)
        let output = directory.appendingPathComponent("font8x8.inc.c")
        try tableText(glyphs).write(to: output, atomically: true, encoding: .utf8)
        return output
    }

    private static func checkTable(_ url: URL) throws {
        let text = try? String(contentsOf: url, encoding: .utf8)
        guard let text, text.contains(tableMark) else {
            throw Failure.notATable(url.lastPathComponent)
        }
    }

    /// Returns 256 glyphs of 8 row bytes, indexed by CP437 code. Bit 7 of each byte is the leftmost pixel.
    /// Glyphs the font lacks, and code 0, stay blank.
    static func renderGlyphs(from url: URL) throws -> [[UInt8]] {
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else {
            throw Failure.notAFont(url.lastPathComponent)
        }
        let ctFont = CTFontCreateWithGraphicsFont(font, 8, nil, nil)
        var glyphs: [[UInt8]] = []
        var drawn = 0
        for code in 0..<256 {
            let rows = drawGlyph(cp437Unicode[code], font: ctFont)
            if rows.contains(where: { $0 != 0 }) { drawn += 1 }
            glyphs.append(rows)
        }
        guard drawn > 0 else { throw Failure.noGlyphs(url.lastPathComponent) }
        return glyphs
    }

    /// Draws one character at 8 pixels with no antialiasing, centred in the 8x8 cell.
    private static func drawGlyph(_ unicode: UInt32, font: CTFont) -> [UInt8] {
        let blank = [UInt8](repeating: 0, count: 8)
        guard unicode != 0, unicode <= 0xFFFF else { return blank }
        var character = UniChar(unicode)
        var glyph = CGGlyph(0)
        guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1), glyph != 0 else { return blank }

        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        var origin = CGPoint(x: floor((8 - advance.width) / 2),
                             y: floor((8 - (ascent + descent)) / 2 + descent))

        var pixels = [UInt8](repeating: 0, count: 64)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 8, height: 8,
                                          bitsPerComponent: 8, bytesPerRow: 8,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setShouldAntialias(false)
            context.setShouldSmoothFonts(false)
            context.setFillColor(gray: 1, alpha: 1)
            CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
        }
        var rows = blank
        for row in 0..<8 {
            for column in 0..<8 where pixels[row * 8 + column] >= 128 {
                rows[row] |= UInt8(0x80 >> column)
            }
        }
        return rows
    }

    /// The table in the layout tools/ocp_font.py reads: one labelled entry per CP437 code.
    static func tableText(_ glyphs: [[UInt8]]) -> String {
        var text = "/* Generated by SFCBuilder from a TrueType or OpenType font, drawn at 8 pixels. */\n"
        text += "unsigned char \(tableMark) =\n{\n"
        for (code, rows) in glyphs.enumerated() {
            text += String(format: "\t/* U+%04X */\n\t{ ", cp437Unicode[code])
            text += rows.map { String(format: "0x%02x", $0) }.joined(separator: ", ")
            text += " },\n"
        }
        text += "};\n"
        return text
    }
}
