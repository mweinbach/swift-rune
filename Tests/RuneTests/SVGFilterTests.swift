import Foundation
import Testing
@testable import Rune

@Suite("SVG image filter chains")
struct SVGFilterTests {
    private func svg(_ primitives: String, options: String = "", css: Bool = false) -> Data {
        let defs = css ? "" : "<defs><filter id='filter' \(options)>\(primitives)</filter></defs>"
        let chain = css ? primitives : "url(#filter)"
        return Data("""
        <svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'>\(defs)
        <g filter='\(chain)'>
          <rect width='8' height='8' x='4' y='4' fill='#c06030'/>
          <rect width='8' height='8' x='8' y='6' fill='#10aaff' opacity='.65'/>
        </g></svg>
        """.utf8)
    }

    private func sample(
        _ primitives: String, _ x: Int, _ y: Int, _ expected: [Int],
        options: String = "", css: Bool = false, tolerance: Int = 2,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let data = try ImageCache.svgRgba(svg(primitives, options: options, css: css), px: 16).rgba
        let offset = 4 * (y * 16 + x)
        let actual = data[offset..<offset + 4].map(Int.init)
        let error = zip(expected, actual).map { abs($0 - $1) }.max() ?? 0
        #expect(error <= tolerance, "At (\(x), \(y)) expected \(expected), got \(actual)", sourceLocation: sourceLocation)
    }

    @Test func namedInputsMergeOriginalAndDisplacedAlpha() throws {
        let merge = """
        <feOffset in='SourceAlpha' dx='2' dy='2' result='shade'/>
        <feMerge><feMergeNode in='shade'/><feMergeNode in='SourceGraphic'/></feMerge>
        """
        try sample(merge, 12, 6, [13, 139, 211, 255])
        try sample(merge, 14, 10, [13, 148, 223, 224])
        let offset = "<feOffset dx='.25' dy='.2'/>"
        try sample(offset, 5, 5, [0, 0, 0, 0], options: "primitiveUnits='objectBoundingBox'")
        try sample(offset, 12, 6, [192, 96, 48, 255], options: "primitiveUnits='objectBoundingBox'")
        let tile = "<feFlood x='2' y='3' width='3' height='5' flood-color='blue'/><feTile/>"
        try sample(tile, 14, 10, [0, 0, 255, 255])
    }

    @Test func fractionalSubregionsAndAutomaticResultNames() throws {
        let partial = "<feFlood x='5.7' y='4.8' width='2.7' height='2.4' flood-color='red'/>"
        try sample(partial, 5, 4, [255, 0, 0, 255])
        try sample(partial, 7, 6, [255, 0, 0, 255])
        try sample(partial, 8, 6, [0, 0, 0, 0])
        try sample(partial, 7, 7, [0, 0, 0, 0])
        let named = """
        <feFlood flood-color='red' result='result2'/><feFlood flood-color='green'/>
        <feFlood flood-color='yellow'/><feOffset in='result3'/>
        """
        try sample(named, 5, 4, [0, 128, 0, 255])
    }

    @Test func linkedImageUsesPrimitiveViewportAndScale() throws {
        let contents = Data("""
        <svg width='16' height='16' xmlns='http://www.w3.org/2000/svg'>
          <defs>
            <rect id='child' width='3' height='3' fill='red'/>
            <filter id='f'><feImage href='#child'/></filter>
          </defs>
          <rect transform='scale(2)' x='2' y='2' width='8' height='8' filter='url(#f)'/>
        </svg>
        """.utf8)
        let rgba = try ImageCache.svgRgba(contents, px: 16).rgba
        for y in 0..<16 {
            for x in 0..<16 {
                let expected: [UInt8] = (2...7).contains(x) && (2...7).contains(y) ? [255, 0, 0, 255] : [0, 0, 0, 0]
                let i = 4 * (y * 16 + x)
                #expect(Array(rgba[i..<i + 4]) == expected)
            }
        }
        let shifted = """
        <feFlood x='5' y='5' width='3' height='3' flood-color='red' result='patch'/>
        <feOffset in='patch' dx='2' dy='3'/>
        """
        try sample(shifted, 7, 8, [255, 0, 0, 255])
        try sample(shifted + "<feTile/>", 7, 8, [0, 0, 0, 0])
    }

    @Test func channelTransferAndFilterInterpolation() throws {
        let curve = """
        <feComponentTransfer><feFuncR type='linear' slope='.3' intercept='.7'/>
          <feFuncG type='table' tableValues='1 0 .5'/><feFuncB type='discrete' tableValues='.5 .7 1'/>
          <feFuncA type='gamma' exponent='2'/></feComponentTransfer>
        """
        try sample(curve, 5, 5, [238, 227, 187, 255])
        try sample(curve, 12, 6, [217, 125, 255, 108], tolerance: 4)
        let color = "<feColorMatrix type='saturate' values='0'/>"
        try sample(color, 5, 5, [122, 122, 122, 255])
        try sample(color, 5, 5, [113, 113, 113, 255], options: "color-interpolation-filters='sRGB'")
        try sample("<feColorMatrix type='luminanceToAlpha'/>", 5, 5, [0, 0, 0, 50])
        try sample("<feColorMatrix type='hueRotate' values='120'/>", 5, 5, [0, 151, 0, 255])
        let swap = "<feColorMatrix values='0 0 1 0 0 0 1 0 0 0 1 0 0 0 0 0 0 0 .5 0'/>"
        try sample(swap, 5, 5, [50, 96, 193, 127])
        try sample(swap, 12, 6, [255, 169, 28, 83])
        let consecutive = """
        <feColorMatrix type='saturate' values='0.4'/><feColorMatrix type='hueRotate' values='90'/>
        <feComponentTransfer><feFuncB type='linear' slope='0.8'/></feComponentTransfer>
        """
        try sample(consecutive, 12, 6, [206, 141, 167, 166], tolerance: 4)
    }

    @Test func intermediateColorSpaceIsRetainedBetweenPrimitives() throws {
        let turn = "<feColorMatrix type='hueRotate' values='12'/>"
        try sample(String(repeating: turn, count: 18), 8, 6, [136, 134, 0, 255])
        let rgb = "<feColorMatrix type='saturate' values='0.4' color-interpolation-filters='sRGB'/>"
        let turns = String(repeating: turn, count: 3)
        try sample(turns + rgb + turns, 12, 6, [181, 138, 181, 166])
        try sample(turn + "<feOffset dx='2'/>" + turn, 12, 6, [117, 134, 192, 255])
        try sample(turn + "<feTile/>" + turn, 8, 6, [59, 59, 130, 255])
    }

    @Test func blendAndCompositeRespectPartialCoverage() throws {
        for (mode, color) in [
            ("color", [71, 136, 230, 255]), ("hue", [98, 131, 194, 255]),
            ("screen", [120, 169, 239, 255]), ("soft-light", [83, 113, 220, 255]),
        ] {
            let filter = "<feFlood flood-color='#7777cc' result='back'/><feBlend in='SourceGraphic' in2='back' mode='\(mode)'/>"
            try sample(filter, 12, 6, color, tolerance: 4)
        }
        for (operation, color) in [
            ("arithmetic", [111, 163, 213, 210]), ("in", [22, 169, 255, 166]),
            ("out", [0, 0, 0, 0]), ("atop", [50, 161, 233, 255]), ("xor", [80, 146, 183, 89]),
        ] {
            let filter = """
            <feOffset dx='3' dy='-1' result='back'/>
            <feComposite in='SourceGraphic' in2='back' operator='\(operation)' k1='.2' k2='.3' k3='.4' k4='.1'/>
            """
            try sample(filter, 12, 6, color, tolerance: 4)
        }
    }

    @Test func blurMorphologyConvolutionAndDisplacement() throws {
        try sample("<feGaussianBlur stdDeviation='1'/>", 5, 5, [192, 95, 50, 225])
        try sample("<feGaussianBlur stdDeviation='3'/>", 5, 5, [175, 110, 105, 102], tolerance: 4)
        try sample("<feMorphology operator='erode' radius='1 2'/>", 5, 5, [0, 0, 0, 0])
        try sample("<feMorphology operator='dilate' radius='1 2'/>", 12, 6, [192, 144, 211, 255])
        let kernel = "kernelMatrix='1 2 1 2 4 2 1 2 1'"
        try sample("<feConvolveMatrix \(kernel)/>", 12, 6, [81, 154, 224, 157], tolerance: 4)
        try sample("<feConvolveMatrix \(kernel) preserveAlpha='true'/>", 12, 6, [66, 144, 210, 166], tolerance: 4)
        let displacement = "<feDisplacementMap in='SourceGraphic' in2='SourceGraphic' scale='6' xChannelSelector='B' yChannelSelector='G'/>"
        try sample(displacement, 5, 5, [0, 0, 0, 0])
    }

    @Test func lightingAndSeededNoiseAreDeterministic() throws {
        let diffuse = "<feDiffuseLighting surfaceScale='3' lighting-color='#ff8800'>"
        try sample(diffuse + "<feDistantLight azimuth='50' elevation='45'/></feDiffuseLighting>", 12, 6, [139, 104, 0, 255])
        try sample(diffuse + "<fePointLight x='7' y='6' z='7'/></feDiffuseLighting>", 14, 10, [192, 145, 0, 255])
        let spot = """
        <feSpecularLighting surfaceScale='3' lighting-color='#ff8800' specularExponent='8'>
          <feSpotLight x='7' y='6' z='7' pointsAtX='4' pointsAtY='4' limitingConeAngle='45'/>
        </feSpecularLighting>
        """
        try sample(spot, 5, 5, [255, 194, 0, 195], tolerance: 4)
        try sample(spot, 14, 10, [0, 0, 0, 0])
        let noise = "<feTurbulence seed='42' numOctaves='3' baseFrequency='.2 .04'"
        try sample(noise + " type='fractalNoise' stitchTiles='stitch'/>", 12, 6, [162, 217, 218, 146], tolerance: 4)
        try sample(noise + "/>", 14, 10, [188, 199, 132, 114], tolerance: 4)
    }

    @Test func cssFilterOrderAndShadowWorkingSpace() throws {
        try sample("invert(100%) brightness(50%)", 5, 5, [31, 79, 103, 255], css: true)
        try sample("sepia(100%)", 5, 5, [158, 140, 109, 255], css: true)
        try sample("drop-shadow(1px 2px 0 rgb(0,0,255))", 12, 6, [10, 110, 255, 255], css: true)
        try sample("<feDropShadow dx='1' dy='2' stdDeviation='0' flood-color='blue'/>", 12, 6, [13, 139, 255, 255])
    }

    @Test func filterAllocationAndWorkLimitsAreCheckedBeforeRasterization() throws {
        let tiny = ImageLimits.new().withMaxAlloc(16 * 16 * 4)
        let flood = svg("<feFlood flood-color='lime'/>")
        #expect(throws: ImageLoadError.self) { try ImageCache.svgPreflightDimensions(flood, limits: tiny) }
        let kernel = String(repeating: "1 ", count: 64 * 64)
        let oversized = Data("""
        <svg width='512' height='512' xmlns='http://www.w3.org/2000/svg'>
          <filter id='f'><feConvolveMatrix order='64' kernelMatrix='\(kernel)'/></filter>
          <rect width='512' height='512' filter='url(#f)'/>
        </svg>
        """.utf8)
        #expect(throws: ImageLoadError.self) { try ImageCache.svgPreflightDimensions(oversized, limits: .new()) }
        try sample("<feConvolveMatrix order='1e36' kernelMatrix='1'/>", 6, 5, [0, 0, 0, 0])
        try sample("<feOffset dx='1e31'/>", 5, 5, [0, 0, 0, 0])
    }
}
