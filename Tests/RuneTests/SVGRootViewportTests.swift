import Foundation
import Testing
@testable import Rune

@Suite("SVG document dimensions and cover projection")
struct SVGRootViewportTests {
    private func svg(_ fields: String = "", body: String = "") -> Data {
        Data("<svg xmlns='http://www.w3.org/2000/svg' \(fields)>\(body)</svg>".utf8)
    }

    private func size(
        _ doc: Data, _ width: UInt32, _ height: UInt32, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let preflight = try ImageCache.svgPreflightDimensions(doc, limits: .new())
        let image = try ImageCache.svgRgba(doc, px: 0)
        #expect(preflight.0 == width && preflight.1 == height, sourceLocation: sourceLocation)
        #expect(image.width == width && image.height == height, sourceLocation: sourceLocation)
        #expect(image.rgba.count == Int(width * height * 4), sourceLocation: sourceLocation)
    }

    @Test func inferredCanvasUsesAbsoluteBoundsWithoutStroke() throws {
        try size(svg(), 200, 200)
        try size(svg(body: "<rect x='3' y='4' width='7' height='8' stroke='red' stroke-width='4'/>"), 20, 24)
        try size(svg("width='13'", body: "<rect width='8' height='8'/>"), 16, 16)
        try size(svg(body: "<g transform='translate(10,4) rotate(90)'><rect width='2' height='4'/></g>"), 20, 12)
        try size(svg(body: "<line x1='4' y1='3' x2='4' y2='12' stroke='blue'/>"), 8, 24)
        try size(svg(body: "<path d='M1 0 C1 12 7 12 7 0 Z'/>"), 14, 18)
        try size(svg(body: "<path d='M0 0 Q7 12 14 0'/>"), 28, 12)
        try size(svg(body: "<path d='M2 8 A6 6 0 0 0 14 8'/>"), 28, 28)
    }

    @Test func nestedViewportsMeasureContentBeforeClipping() throws {
        let small = "<svg width='12' height='12' x='3' y='1'><rect width='4' height='6'/></svg>"
        let large = "<svg width='12' height='12' x='3' y='1'><rect width='64' height='6'/></svg>"
        let symbol = """
        <defs><symbol id='box' viewBox='0 0 4 6'><rect width='4' height='6'/></symbol></defs>
        <use href='#box' x='3' y='1' width='8' height='6'/>
        """
        try size(svg(body: small), 14, 14)
        try size(svg(body: large), 134, 14)
        try size(svg(body: symbol), 18, 14)
        try size(svg("width='auto' height='9'", body: "<rect width='8' height='8'/>"), 16, 16)
        try size(svg("width='50% ' height='9'", body: "<rect width='8' height='8'/>"), 16, 16)
    }

    @Test func conditionalGeometryUsesTheRenderedBranch() throws {
        let small = "<rect width='2' height='2'/>"
        let large = "<rect width='8' height='8'/>"
        try size(svg(body: "\(small)<g display='none'>\(large)</g>"), 4, 4)
        try size(svg(body: "<switch>\(small)\(large)</switch>"), 4, 4)
        try size(svg(body: "<switch><g systemLanguage='xyz'>\(large)</g>\(small)</switch>"), 4, 4)
        try size(svg(body: "<switch><g display='none'>\(large)</g>\(small)</switch>"), 200, 200)
        try size(svg(body: "\(small)<g visibility='hidden'>\(large)</g>"), 16, 16)
    }

    @Test func percentageSizeHasSeparateResolutionAndOutputSteps() throws {
        try size(svg("viewBox='0 0 8 12' width='50%' height='100%'"), 8, 24)
        try size(svg("viewBox='0 0 8 12' width='100%' height='50%'"), 16, 12)
        try size(svg("viewBox='0 0 8 12' width='4'"), 8, 12)
        try size(svg("viewBox='0 0 8 12' height='24'"), 32, 48)
        let body = "<rect x='50%' width='50%' height='50%' fill='red'/>"
        let doc = svg("width='50%' height='40%'", body: body)
        try size(doc, 100, 40)
        let (_, _, intrinsic, bytes) = try ImageCache.rasterizeSVGWithIntrinsic(doc, targetMaxSide: 0)
        #expect(intrinsic.0 == 50 && intrinsic.1 == 20)
        #expect(bytes[4 * 49 + 3] == 0)
        #expect(bytes[4 * 50 + 3] == 255)
        #expect(bytes.last == 255)
    }

    @Test func browserDocumentKeepsTheInferredSizeAndRelativeLengths() throws {
        let body = "<rect x='50%' width='50%' height='50%' fill='red'/>"
        for document in [
            svg("width='50%' height='40%'", body: body),
            svg(body: "<rect x='3' y='2' width='5' height='2' fill='red'/>"),
            svg("width='8' height='4'", body: body),
            svg("viewBox='0 0 12 6'", body: body),
        ] {
            let markup = try SVGRootViewport(document).browserMarkup
            let original = try ImageCache.svgRgba(document, px: 20)
            let browser = try ImageCache.svgRgba(Data(markup.utf8), px: 20)
            #expect(browser.width == original.width && browser.height == original.height)
            #expect(browser.rgba == original.rgba)
        }
    }

    @Test func fontRelativeAndPhysicalSizes() throws {
        let body = "<rect width='100%' height='100%' fill='red'/>"
        let doc = svg("style='font-size:16px' width='1em' height='2ex'", body: body)
        try size(doc, 32, 32)
        #expect(try ImageCache.svgRgba(doc, px: 16).rgba.last == 255)
        try size(svg("width='0.125in' height='9pt'"), 24, 24)
        try size(svg("width='11pt' height='20pt'"), 30, 54)
        try size(svg("width='1pc' height='6px'"), 32, 12)
        try size(svg("width='25Q' height='96'"), 47, 192)
    }

    @Test func coverCropsTheAlignedViewport() throws {
        let body = "<rect width='4' height='8' fill='red'/><rect x='4' width='4' height='8' fill='blue'/>"
        let fields = "width='16' height='8' viewBox='0 0 8 8'"
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        let clear: [UInt8] = [0, 0, 0, 0]
        for (aspect, left, right) in [
            ("xMinYMin meet", blue, clear), ("xMidYMid meet", red, blue),
            ("xMaxYMax meet", clear, red), ("none", red, blue),
        ] {
            let doc = svg("\(fields) preserveAspectRatio='\(aspect)'", body: body)
            let rgba = try ImageCache.svgRgbaCover(doc, px: 16)
            #expect(Array(rgba.prefix(4)) == left)
            #expect(Array(rgba.suffix(4)) == right)
        }
    }

    @Test func rootProjectionAndBackground() throws {
        let body = "<rect width='4' height='8' fill='blue'/>"
        let base = "width='16' height='8' viewBox='0 0 8 8'"
        let doc = svg("\(base) transform='translate(1,2)'", body: body)
        let rgba = try ImageCache.svgRgba(doc, px: 16).rgba
        #expect(rgba[4 * (16 * 2 + 4) + 3] == 0)
        #expect(rgba[4 * (16 * 2 + 5) + 3] == 255)
        let bg = svg("width='16' height='16' background-color='red' opacity='0'", body: body)
        let bytes = try ImageCache.svgRgba(bg, px: 16).rgba
        #expect(Array(bytes.prefix(4)) == [255, 0, 0, 255])
        #expect(Array(bytes.suffix(4)) == [255, 0, 0, 255])
    }

    @Test func invalidGeometryIsRejectedBeforeAllocation() {
        for fields in ["width='1e39'", "height='NaN'", "width='0'", "width='-2px'",
                       "viewBox='0 0 -2 4'", "viewBox='inf 0 4 4'", "viewBox='0 0 4 1e39'"] {
            let doc = svg(fields)
            #expect(throws: ImageLoadError.self) { try ImageCache.svgPreflightDimensions(doc, limits: .new()) }
        }
    }
}
