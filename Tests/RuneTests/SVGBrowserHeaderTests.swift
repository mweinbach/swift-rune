import Foundation
import Testing
@testable import Rune

@Suite("Bounded browser SVG root preflight")
struct SVGBrowserHeaderTests {
    private func parse(_ xml: String) throws -> SVGBrowserHeader {
        try SVGBrowserHeader(Data(xml.utf8))
    }

    private func markup(_ header: SVGBrowserHeader, _ px: UInt32) throws -> String {
        let target = try header.target(px)
        return String(decoding: header.sized(to: target), as: UTF8.self)
    }

    @Test func exactSizeRetainsBytesAndUpscalingPreservesTheCoordinateSystem() throws {
        let xml = #"<svg xmlns="http://www.w3.org/2000/svg" height='8' width = '16'><rect width="16" height="8"/></svg>"#
        let bytes = Data(("lead" + xml).utf8).dropFirst(4)
        let h = try SVGBrowserHeader(bytes)
        #expect(h.intrinsic == SIMD2(16, 8))
        #expect(try h.target(16) == SIMD2(16, 8))
        #expect(h.sized(to: SIMD2(16, 8)) == bytes)
        let large = try markup(h, 64)
        #expect(large.contains(#"height="32" width="64" viewBox="0 0 16 8""#))
        #expect(large.hasSuffix(#"><rect width="16" height="8"/></svg>"#))
        let half = try markup(h, 0)
        #expect(half.contains(#"height="16" width="32""#))

        let huge = try parse("<svg width='50000' height='50000'/>")
        #expect(try huge.target(64) == SIMD2(64, 64))
        #expect(try markup(huge, 64).contains(#"viewBox="0 0 50000 50000""#))
        #expect(try parse("<svg width='5000' height='1'/>").target(0) == SIMD2(4096, 1))
        #expect(try parse("<svg viewBox='0 0 16.5 8.25'/>").target(0) == SIMD2(33, 17))
    }

    @Test func intrinsicUnitsAxisInferenceAndPercentages() throws {
        let h = try parse("<svg width='1in' height='36pt'/>")
        #expect(h.intrinsic == SIMD2(96, 48))
        #expect(try h.target(0) == SIMD2(192, 96))
        #expect(try parse("<svg width='1PC' height='4PX'/>").intrinsic == SIMD2(16, 4))
        #expect(try parse("<svg height='6' viewBox='0,0,16,8'/>").intrinsic == SIMD2(12, 6))
        #expect(try parse("<svg width='16' viewBox='0 0 16 8'/>").intrinsic == SIMD2(16, 8))
        #expect(try parse("<svg width='100%' height='2em'/>").intrinsic == SIMD2(300, 150))
        #expect(try parse("<svg width='auto' height='auto'/>").intrinsic == SIMD2(300, 150))

        let percent = try parse("<svg width='50%' height='100%' viewBox='0 0 100 80'/>")
        #expect(percent.intrinsic == SIMD2(50, 80))
        let result = try markup(percent, 0)
        #expect(!result.contains("%"))
        #expect(result.contains(#"xmlns="http://www.w3.org/2000/svg""#))
        #expect(result.contains(#"width="100" height="160" viewBox='0 0 100 80'"#))
    }

    @Test func compressedXMLPrologAndNamespace() throws {
        let gzip = try #require(Data(base64Encoded:
            "H4sIHgAAAAAA/wQAUlUAAGV4YW1wbGUuc3ZnAFJ1bmUAsYxNzEkKgDAMQNGrlLg3oQUX0vYyageoA20wHl9dCK7f59t2RnWtZWsOEvMxIopIL6bfa0RNRPgUoCTPnBwMoNKSY2IHGryty8QfmT+pkEtx0BGFQATo7bvxN2fyGONuAAAA"
        ))
        let compressed = try SVGBrowserHeader(gzip)
        #expect(try compressed.target(0) == SIMD2(12, 4))
        #expect(compressed.sized(to: SIMD2(6, 2)) == compressed.source)
        let prolog = "\u{feff}<?xml version='1.0'?>\n<!-- > -->\n<!DOCTYPE svg PUBLIC 'a>' 'b' [<!ENTITY x '>'><!-- ]> --><?x ?>]>\n"
        let header = try parse(prolog + "<svg:svg viewBox='-4, -2, 24, 12'/>")
        let result = try markup(header, 48)
        #expect(header.intrinsic == SIMD2(24, 12))
        #expect(result.hasPrefix(prolog))
        #expect(result.hasSuffix(#" xmlns:svg="http://www.w3.org/2000/svg" width="48" height="24"/>"#))
    }

    @Test func malformedRootsAndIndependentBudgets() throws {
        let bad = [
            "", "<svg", "<svg width='16'", "<html><svg/></html>", "<svgfoo/>", "<svg / >",
            "<svg width='1' width='2'/>", "<svg height=8/>", "<svg viewBox='0 0 0 16'/>",
            "<svg width='NaN'/>", "<svg width='-8'/>", "<svg width='0%'/>", "<svg width='bogus'/>",
            "<svg viewBox='0,,0 4 5'/>", "<svg viewBox='0 0 4 5,'/>", "<svg viewBox='0 Inf 4 5'/>",
            "<!-- unclosed", "<?xml version='1.0'", "<!DOCTYPE svg [<!ENTITY x 'unclosed",
            "<!DOCTYPE svg><!DOCTYPE svg><svg/>", "<!DOCTYPE svg [<a/>]><svg/>",
            String(repeating: " ", count: 65_536) + "<svg/>",
            "<svg " + (0...128).map { "k\($0)='v'" }.joined(separator: " ") + "/>",
        ]
        for item in bad {
            #expect(throws: ImageLoadError.self) { _ = try parse(item) }
        }
        for invalid in [[UInt8](arrayLiteral: 255, 254, 253), [31, 139, 0, 0]] {
            #expect(throws: ImageLoadError.self) { _ = try SVGBrowserHeader(Data(invalid)) }
        }
        let h = try parse("<svg width='16' height='8'/>")
        let limits = ImageLimits(maxSide: 16)
        #expect(throws: ImageLoadError.self) { try h.target(0, limits: limits) }
        #expect(try h.target(16, limits: limits) == SIMD2(16, 8))
    }

    @Test func browserReceivesSanitizedMarkupAndRestoredViewport() throws {
        let source = Data("""
        <svg width="50%" height="40%" onload="bad()"><script>bad()</script>
        <rect x="50%" width="50%" height="50%" fill="red"/></svg>
        """.utf8)
        let prepared = try SVGBrowserHeader.prepare(source, px: 20, limits: .new())
        #expect(prepared.target == SIMD2(20, 8))
        #expect(prepared.intrinsic == SIMD2(50, 20))
        let text = String(decoding: prepared.markup, as: UTF8.self)
        #expect(!text.contains("bad()"))
        #expect(!text.contains("script"))
        let prefixed = try SVGBrowserHeader.prepare(
            Data("<svg:svg viewBox='0 0 8 4'/>".utf8), px: 32, limits: .new()
        )
        #expect(prefixed.target == SIMD2(32, 16))
        let attrs = (0..<128).map { "a\($0)='x'" }.joined(separator: " ")
        let crowded = try SVGBrowserHeader.prepare(
            Data("<svg \(attrs)/>".utf8), px: 8, limits: .new()
        )
        #expect(crowded.target == SIMD2(8, 8))
        #expect(text.contains(#"width="20" height="8""#))
        #expect(text.contains(#"viewBox="0 0 50.0 20.0""#))
        #expect(text.contains(#"width="50%""#))
    }
}
