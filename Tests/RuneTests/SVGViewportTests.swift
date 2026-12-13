import Foundation
import Testing
@testable import Rune

@Suite("Nested SVG viewports and compositing")
struct SVGViewportTests {
    private let red = "<rect width='8' height='8' fill='red'/>"
    private let overfill = "<rect x='-8' y='-8' width='24' height='24' fill='red'/>"

    private func draw(_ body: String, defs: String = "") throws -> [UInt8] {
        let doc = Data("""
        <svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'>
          <defs>\(defs)</defs>\(body)
        </svg>
        """.utf8)
        return Array(try ImageCache.svgRgba(doc, px: 16).rgba)
    }

    private func pixel(_ rgba: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let i = 4 * (16 * y + x)
        return Array(rgba[i..<i + 4])
    }

    private func checkBox(
        _ bytes: [UInt8], _ x: Range<Int>, _ y: Range<Int>, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for row in 0..<16 {
            for column in 0..<16 {
                let expected: [UInt8] = x.contains(column) && y.contains(row) ? [255, 0, 0, 255] : [0, 0, 0, 0]
                let got = pixel(bytes, column, row)
                if got != expected {
                    Issue.record("Pixel (\(column), \(row)) expected \(expected), got \(got)", sourceLocation: sourceLocation)
                    return
                }
            }
        }
    }

    @Test func localViewportPercentagesAndClipping() throws {
        let nested = "<svg x='2' y='3' width='8' height='8'><svg x='1' y='2' width='3' height='3'>\(overfill)</svg></svg>"
        checkBox(try draw(nested), 3..<6, 5..<8)
        let percent = """
        <svg x='25%' y='25%' width='50%' height='50%' viewBox='2 2 8 8'>
          <rect x='2' y='2' width='50%' height='50%' fill='red'/>
        </svg>
        """
        checkBox(try draw(percent), 4..<8, 4..<8)
        let visible = "<svg x='4' y='4' width='6' height='6' style='overflow:visible'>\(overfill)</svg>"
        checkBox(try draw(visible), 0..<16, 0..<16)
        let rotated = "<svg x='4' y='3' width='6' height='5' transform='rotate(90 8 8)'>\(overfill)</svg>"
        checkBox(try draw(rotated), 8..<13, 4..<10)
    }

    @Test func preserveAspectRatioForNestedSVGAndSymbolInstances() throws {
        for (aspect, columns) in [
            ("xMidYMid meet", 5..<9), ("none", 3..<11), ("xMidYMid slice", 3..<11),
            ("xMaxYMax meet", 7..<11), ("xMinYMin meet", 3..<7),
        ] {
            let box = "viewBox='0 0 8 8' preserveAspectRatio='\(aspect)'"
            let position = "x='3' y='3' width='8' height='4'"
            checkBox(try draw("<svg \(position) \(box)>\(red)</svg>"), columns, 3..<7)
            let defs = "<symbol id='s' \(box)>\(red)</symbol>"
            checkBox(try draw("<use \(position) href='#s'/>", defs: defs), columns, 3..<7)
        }
        let image = try draw("<use href='#s' x='5' y='4' width='4' height='4'/>",
                             defs: "<svg id='s' viewBox='0 0 8 8'>\(red)</svg>")
        checkBox(image, 5..<9, 4..<8)
    }

    @Test func patternAndMarkerViewports() throws {
        let target = "<rect width='16' height='16' fill='url(#p)'/>"
        for (size, box, rect) in [
            ("4", "viewBox='0 0 8 8'", "width='4' height='8'"),
            ("25%", "", "width='2' height='4'"),
        ] {
            let defs = """
            <pattern id='p' width='\(size)' height='\(size)' patternUnits='userSpaceOnUse' \(box)>
              <rect fill='red' \(rect)/>
            </pattern>
            """
            let output = try draw(target, defs: defs)
            for x in 0..<16 {
                #expect(pixel(output, x, 11)[3] == (x % 4 < 2 ? 255 : 0))
            }
        }
        let marker = "<path d='M2 4L6 4' stroke='blue' marker-end='url(#m)'/>"
        let defs = "<marker id='m' markerWidth='4' markerHeight='4' viewBox='0 0 8 8' refX='4' refY='4'>\(red)</marker>"
        let output = try draw(marker, defs: defs)
        #expect(pixel(output, 4, 2) == [255, 0, 0, 255])
        #expect(pixel(output, 7, 5) == [255, 0, 0, 255])
        #expect(pixel(output, 8, 5)[3] == 0)
    }

    @Test func physicalLengthsLanguageAndFeatureFallback() throws {
        for length in ["0.125in", "9pt", "0.75pc", "0.3175cm", "3.175mm", "1em", "2ex"] {
            let box = "<rect width='\(length)' height='\(length)' x='1' y='2' fill='red'/>"
            checkBox(try draw(box), 1..<13, 2..<14)
        }
        let selected = try draw("""
        <switch>
          <rect width='16' height='16' fill='green' systemLanguage='zz'/>
          <rect width='16' height='16' fill='green' requiredExtensions='unknown'/>
          <rect width='4' height='4' fill='red' requiredFeatures='http://www.w3.org/TR/SVG11/feature#Shape' systemLanguage='de, en-US'/>
          <rect width='16' height='16' fill='green'/>
        </switch>
        <rect width='16' height='16' fill='blue' visibility='collapse'/>
        """)
        checkBox(selected, 0..<4, 0..<4)
    }

    @Test func maskAreaRespectsBoundingBoxAndUserUnits() throws {
        let source = "<rect x='3' y='4' width='8' height='8' fill='red' mask='url(#m)'/>"
        for (attrs, rows) in [
            ("maskUnits='objectBoundingBox' x='25%' y='50%' width='50%' height='50%'", 8..<12),
            ("maskUnits='userSpaceOnUse' x='5' y='8' width='4' height='3'", 8..<11),
        ] {
            let mask = "<mask id='m' \(attrs)><rect width='16' height='16' fill='white'/></mask>"
            checkBox(try draw(source, defs: mask), 5..<9, rows)
        }
    }

    @Test func blendModesIsolationAndPaintOrder() throws {
        let back = "<rect width='16' height='16' fill='#e066a8'/>"
        for (mode, expected) in [
            ("multiply", [161, 65, 65]), ("screen", [237, 154, 176]), ("soft-light", [226, 101, 138]),
            ("hue", [191, 134, 89]), ("color-burn", [210, 31, 50]), ("difference", [117, 46, 146]),
        ] {
            let shape = "<rect width='8' height='8' fill='#997c20' opacity='.7' style='mix-blend-mode:\(mode)'/>"
            let sample = pixel(try draw(back + shape), 5, 6)
            for i in 0..<3 { #expect(abs(Int(sample[i]) - expected[i]) <= 1) }
            #expect(sample[3] == 255)
        }
        let isolated = try draw("""
        <rect width='16' height='16' fill='red'/>
        <g style='isolation:isolate'><rect width='8' height='8' fill='green' style='mix-blend-mode:multiply'/></g>
        """)
        #expect(pixel(isolated, 2, 2) == [0, 128, 0, 255])
        let painted = try draw("<rect x='4' y='4' width='8' height='8' fill='red' stroke='blue' stroke-width='4' paint-order='stroke fill'/>")
        #expect(pixel(painted, 3, 4) == [0, 0, 255, 255])
        #expect(pixel(painted, 4, 4) == [255, 0, 0, 255])
    }

    @Test func referenceBoundsIncludeTranslationsAndForwardUses() throws {
        let target = "<use href='#t2' id='t'/><rect id='t2' x='1' y='1' width='4' height='4' fill='red'/>"
        let filter = "<filter id='f'><feFlood flood-color='red'/></filter>"
        let source = "<use x='4' y='6' href='#t' filter='url(#f)'/>"
        checkBox(try draw(source, defs: filter + target), 4..<9, 6..<11)
        checkBox(try draw(source + "<defs>\(target)</defs>", defs: filter), 4..<9, 6..<11)

        let mask = "<mask id='m' maskContentUnits='objectBoundingBox'><rect fill='white' width='.5' height='1'/></mask>"
        checkBox(try draw("<use x='4' y='6' href='#t' mask='url(#m)'/>", defs: mask + target), 5..<7, 7..<11)
        let grouped = try draw("""
        <g opacity='.5'><rect x='2' y='2' width='4' height='4' fill='blue'/><use x='9' y='9' href='#t'/></g>
        """, defs: "<rect id='t' width='4' height='4' fill='red'/>")
        #expect(pixel(grouped, 12, 12) == [255, 0, 0, 128])
    }

    @Test func markerTangentAndSubpathPlacement() throws {
        func marker(_ glyph: String, _ kind: String = "end", _ angle: String = "auto") throws -> [UInt8] {
            let path = "<path d='\(glyph)' marker-\(kind)='url(#m)' fill='none' stroke='blue'/>"
            let mark = """
            <marker id='m' markerWidth='4' markerHeight='2' orient='\(angle)'>
              <rect width='4' height='2' fill='red'/>
            </marker>
            """
            return try draw(path, defs: mark)
        }
        for path in ["M2 4C8 4 8 6 8 10", "M2 4Q8 4 8 10", "M2 4C8 4 8 10 8 10"] {
            let curve = try marker(path)
            #expect(pixel(curve, 6, 12) == [255, 0, 0, 255])
            #expect(pixel(curve, 9, 12)[3] == 0)
        }
        for angle in ["90", "90deg", "1.570796327rad"] {
            let rotated = try marker("M2 8L8 8", "end", angle)
            #expect(pixel(rotated, 7, 11) == [255, 0, 0, 255])
        }
        let reversed = try marker("M8 8L12 8", "start", "auto-start-reverse")
        #expect(pixel(reversed, 4, 7) == [255, 0, 0, 255])
        let separated = "M2 4L8 4M4 8L8 8"
        let first = try marker(separated, "start"), middle = try marker(separated, "mid")
        let last = try marker(separated)
        #expect(pixel(first, 3, 5) == [255, 0, 0, 255] && pixel(first, 4, 9)[3] == 0)
        #expect(pixel(middle, 9, 5) == [255, 0, 0, 255] && pixel(middle, 5, 9) == [255, 0, 0, 255])
        #expect(pixel(last, 10, 9) == [255, 0, 0, 255] && pixel(last, 10, 5)[3] == 0)
    }

    @Test func independentCornerRadiiAndInheritedLengths() throws {
        let attrs = "width='12' height='8' fill='red' x='2' y='3' rx='5' ry='2'"
        let shape = try draw("<rect shape-rendering='crispEdges' \(attrs)/>")
        #expect(pixel(shape, 2, 3)[3] == 0)
        #expect(pixel(shape, 3, 3)[3] == 0)
        #expect(pixel(shape, 4, 3) == [255, 0, 0, 255])
        #expect(pixel(shape, 2, 6) == [255, 0, 0, 255])
        #expect(pixel(shape, 8, 3) == [255, 0, 0, 255])
        // Swift retains the stock path renderer's continuous edge coverage.
        let antialiased = try draw("<rect \(attrs)/>")
        let corner = (2...7).map { pixel(antialiased, $0, 3)[3] }
        #expect(corner == corner.sorted())
        #expect(corner[0] < 32 && corner[2] > 128 && corner[5] == 255)
        let verticalOnly = try draw("<rect width='12' height='8' fill='red' x='2' y='3' ry='3'/>")
        #expect(pixel(verticalOnly, 2, 3)[3] < 64)
        #expect(pixel(verticalOnly, 2, 7)[3] == 255)
        let negative = try draw("<rect width='12' height='8' fill='red' x='2' y='3' ry='3' rx='-1'/>")
        #expect(negative == verticalOnly)
        let ellipse = try draw("<ellipse fill='red' cx='6' cy='6' rx='4'/>")
        #expect(pixel(ellipse, 6, 6) == [255, 0, 0, 255])
        #expect(pixel(ellipse, 1, 6)[3] == 0)
        let em = "<g font-size='12'><g font-size='50%'><rect width='1em' height='2ex' x='1' y='2' fill='red'/></g></g>"
        checkBox(try draw(em), 1..<7, 2..<8)
    }
}
