import Foundation
import Testing
@testable import Rune

@Suite("SVG image rendering and layer allocation")
struct SVGImageRenderingTests {
    private func document(_ body: String) -> Data {
        Data("<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'>\(body)</svg>".utf8)
    }

    private func rendered(_ body: String) throws -> [UInt8] {
        try ImageCache.svgRgba(document(body), px: 16).rgba
    }

    private func pixel(_ data: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let start = 4 * (y * 16 + x)
        return Array(data[start..<(start + 4)])
    }

    private func nested(_ body: String, xlink: Bool = false) -> String {
        let key = xlink ? "xlink:href" : "href"
        let encoded = document(body).base64EncodedString()
        return "<image width='16' height='16' \(key)='data:image/svg+xml;base64,\(encoded)'/>"
    }

    @Test func stylesheetAndNestedMasks() throws {
        let image = try rendered("""
        <style>
          @media screen { .unused { fill: blue; } }
          .card rect.target { mask: url(#outer); }
        </style>
        <defs>
          <mask id='inner' maskUnits='userSpaceOnUse' maskContentUnits='userSpaceOnUse'>
            <rect width='8' height='16' fill='white'/>
          </mask>
          <mask id='outer'><rect width='16' height='16' fill='white' style='mask: url(#inner)'/></mask>
        </defs>
        <g class='card'><rect class='target' width='16' height='16' fill='lime'/></g>
        """)
        #expect(pixel(image, 4, 8) == [0, 255, 0, 255])
        #expect(pixel(image, 12, 8)[3] == 0)
    }

    @Test func markersUsePathVerticesAndStyles() throws {
        let image = try rendered("""
        <style>.arrow { marker-end: url(#tip); }</style>
        <defs>
          <marker id='dot' markerWidth='4' markerHeight='4' refX='2' refY='2'>
            <rect width='4' height='4' fill='red'/>
          </marker>
          <marker id='tip' markerWidth='4' markerHeight='4' refX='2' refY='2'>
            <rect width='4' height='4' fill='blue'/>
          </marker>
        </defs>
        <path class='arrow' d='M2 8 L8 8 L14 8' stroke='lime' stroke-width='2'
              marker-start='url(#dot)' marker-mid='url(#dot)'/>
        """)
        #expect(pixel(image, 2, 8) == [255, 0, 0, 255])
        #expect(pixel(image, 8, 8) == [255, 0, 0, 255])
        #expect(pixel(image, 14, 8) == [0, 0, 255, 255])
    }

    @Test func inheritedGradientClipPatternAndFilterTarget() throws {
        let image = try rendered("""
        <style type='text/xsl'>this is not css {{{{{ @@@@@</style>
        <defs>
          <linearGradient id='g0'><stop offset='0' stop-color='lime'/></linearGradient>
          <linearGradient id='g1' href='#g0'/>
          <clipPath id='cp'><rect width='12' height='16'/></clipPath>
          <pattern id='pat' width='4' height='4' patternUnits='userSpaceOnUse'>
            <rect width='3' height='4' fill='url(#g1)'/>
          </pattern>
          <rect id='src' width='4' height='4' fill='red'/>
          <filter id='flt'><feImage href='#src'/></filter>
          <text id='lbl'>Hello</text>
        </defs>
        <text><tref href='#lbl'/></text>
        <rect width='16' height='16' fill='url(#pat)' clip-path='url(#cp)' shape-rendering='crispEdges'/>
        <rect width='4' height='4' filter='url(#flt)'/>
        """)
        #expect(pixel(image, 1, 1) == [255, 0, 0, 255])
        #expect(pixel(image, 8, 8) == [0, 255, 0, 255])
        #expect(pixel(image, 11, 8)[3] == 0)
        #expect(pixel(image, 13, 8)[3] == 0)
    }

    @Test func deepGroupsAndUseChains() throws {
        let groups = String(repeating: "<g>", count: 399)
        let closings = String(repeating: "</g>", count: 399)
        let image = try rendered("""
        <style>.root .leaf { fill: #00ff00; }</style><g class='root'>\(groups)
        <rect class='leaf' width='100%' height='100%'/>\(closings)</g>
        """)
        #expect(pixel(image, 8, 8) == [0, 255, 0, 255])
        var body = "<defs><rect id='s0' width='6' height='6'/>"
        for i in 1...140 { body += "<use id='s\(i)' href='#s\(i - 1)'/>" }
        body += "</defs><use x='5' y='5' href='#s140' fill='blue'/>"
        let chain = try rendered(body)
        #expect(pixel(chain, 8, 8) == [0, 0, 255, 255])
        #expect(pixel(chain, 1, 1)[3] == 0)
    }

    @Test func groupOpacityCompositesOnce() throws {
        let image = try rendered("""
        <g opacity='.5'>
          <rect width='16' height='16' fill='red'/>
          <rect width='8' height='16' fill='blue'/>
        </g>
        """)
        #expect(pixel(image, 4, 8) == [0, 0, 255, 128])
        #expect(pixel(image, 12, 8) == [255, 0, 0, 128])
    }

    @Test func wideGamutGradientAndNestedSVG() throws {
        let mark = nested("<rect x='4' y='4' width='8' height='8' fill='white'/>")
        let image = try rendered("""
        <defs><linearGradient id='bg' x1='0' y1='0' x2='0' y2='1'>
          <stop offset='0%' stop-color='color(display-p3 0 0.02615 0.10459 / 1)'/>
          <stop offset='100%' stop-color='color(display-p3 0.05 0.18 0.45 / 1)'/>
        </linearGradient></defs>
        <rect width='16' height='16' fill='url(#bg)'/>\(mark)
        """)
        let top = pixel(image, 0, 0), bottom = pixel(image, 0, 15)
        #expect(top[2] >= 25 && top[3] == 255)
        #expect(bottom[2] > 100 && bottom[1] > 35 && bottom[3] == 255)
        #expect(pixel(image, 8, 8) == [255, 255, 255, 255])

        let xlink = nested("<rect width='16' height='16' fill='color(display-p3 0.9 0.85 0.2 / 1)'/>", xlink: true)
        let solid = try rendered(xlink)
        let (r, g, b) = ImageSVGColor.displayP3ToSRGB(r: 0.9, g: 0.85, b: 0.2)
        #expect(pixel(solid, 8, 8) == [r, g, b, 255])
    }

    @Test func nestedImagesHaveARecursionLimitAndNoExternalAccess() throws {
        let third = nested("<rect x='6' y='6' width='4' height='4' fill='white'/>")
        let second = nested("<rect x='4' y='4' width='8' height='8' fill='lime'/>" + third)
        let first = nested("<rect x='2' y='2' width='12' height='12' fill='blue'/>" + second)
        let image = try rendered("<rect width='16' height='16' fill='red'/>" + first)
        #expect(pixel(image, 1, 1) == [255, 0, 0, 255])
        #expect(pixel(image, 3, 3) == [0, 0, 255, 255])
        #expect(pixel(image, 5, 5) == [0, 255, 0, 255])
        #expect(pixel(image, 8, 8) == [0, 255, 0, 255])

        let remote = "<image width='16' height='16' href='https://example.com/remote.svg'/>"
        let local = "<image width='16' height='16' href='file:///etc/passwd'/>"
        let empty = try rendered(remote + local + nested(remote + local))
        #expect(empty.allSatisfy { $0 == 0 })
    }

    @Test func extremeLayerCoordinatesAreCheckedBeforeCanvasIntersection() throws {
        let base = "<rect width='16' height='16' fill='lime'/>"
        let path = try rendered("<g opacity='.5'><path d='M-1e30 0 L-1e30 1e20'/></g>" + base)
        #expect(pixel(path, 8, 8) == [0, 255, 0, 255])
        for xy in ["-3000000000,0", "0,-3000000000", "3000000000,3000000000"] {
            let group = "transform='translate(\(xy))'><rect width='4096' height='4096' fill='red'/></g>"
            #expect(throws: ImageLoadError.self) { try rendered("<g opacity='.5' " + group + base) }
            let blur = "<filter id='f'><feGaussianBlur stdDeviation='1'/></filter><g filter='url(#f)' "
            if xy.hasPrefix("300") {
                #expect(throws: ImageLoadError.self) { try rendered(blur + group + base) }
            } else {
                let result = try rendered(blur + group + base)
                #expect(pixel(result, 8, 8) == [0, 255, 0, 255])
            }
        }
        let offscreen = "<g opacity='.5' transform='translate(-2000000000,0)'><rect width='4096' height='4096'/></g>"
        let image = try rendered(offscreen + base)
        #expect(pixel(image, 8, 8) == [0, 255, 0, 255])
    }

    @Test func oversizedPatternTilesAreRefusedBeforePixelsAreRequested() {
        for (side, scale) in [(20_000, 1), (10, 2_000)] {
            let pattern = """
            <defs><pattern id='p' width='\(side)' height='\(side)' patternUnits='userSpaceOnUse'
                    patternTransform='scale(\(scale))'><rect width='1' height='1'/></pattern></defs>
            <rect width='16' height='16' fill='url(#p)'/>
            """
            #expect(throws: ImageLoadError.self) { try rendered(pattern) }
            #expect(throws: ImageLoadError.self) {
                try ImageCache.svgPreflightDimensions(document(pattern), limits: .new())
            }
        }
    }

    @Test func radialGradientsUseEllipticalBoundsAndTheFocalCircle() throws {
        let stops = """
        <linearGradient id='stops'>
          <stop offset='0' stop-color='#ff0000'/>
          <stop offset='1' stop-color='#0000ff'/>
        </linearGradient>
        """
        let ellipse = try rendered("""
        <defs>\(stops)<radialGradient id='ellipse' href='#stops'/></defs>
        <rect x='0' y='4' width='16' height='8' fill='url(#ellipse)'/>
        """)
        #expect(pixel(ellipse, 7, 7)[0] > 200)
        #expect(pixel(ellipse, 7, 4)[2] > 200)
        #expect(pixel(ellipse, 0, 7)[2] > 200)
        #expect(pixel(ellipse, 7, 3)[3] == 0)

        let focal = try rendered("""
        <defs>\(stops)
          <radialGradient id='focus' href='#stops' gradientUnits='userSpaceOnUse'
            gradientTransform='translate(2 0)' cx='8.5' cy='8.5' r='50%' fx='4.5' fy='8.5' fr='1.5'/>
        </defs>
        <rect width='16' height='16' fill='url(#focus)'/>
        """)
        #expect(pixel(focal, 6, 8) == [255, 0, 0, 255])
        #expect(pixel(focal, 7, 8) == [255, 0, 0, 255])
        #expect(pixel(focal, 2, 8)[2] > 250)
        #expect(pixel(focal, 10, 8)[0] < 220)
    }

    @Test func gradientSpreadMethodsUseTheViewportAndPreserveSharpStopEdges() throws {
        func strip(_ method: String) throws -> [UInt8] {
            try rendered("""
            <defs><linearGradient id='band' x1='25%' x2='50%' gradientUnits='userSpaceOnUse' spreadMethod='\(method)'>
                <stop offset='0' stop-color='#ff0000'/><stop offset='.5' stop-color='#ff0000'/>
                <stop offset='.5' stop-color='#0000ff'/><stop offset='1' stop-color='#0000ff'/>
            </linearGradient></defs>
            <rect width='16' height='16' fill='url(#band)'/>
            """)
        }
        let pad = try strip("pad"), repeated = try strip("repeat"), reflected = try strip("reflect")
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        for x in 0..<16 {
            #expect(pixel(pad, x, 6) == (x < 6 ? red : blue))
            #expect(pixel(repeated, x, 6) == (x % 4 < 2 ? red : blue))
            #expect(pixel(reflected, x, 6) == ((2...5).contains(x % 8) ? red : blue))
        }
    }

    @Test func inheritedDashSpacingAndCrispEdgeCoverage() throws {
        let image = try rendered("""
        <g stroke='#ff0000' stroke-width='2' fill='none' stroke-dasharray='2 2'>
          <path d='M0 4H16' pathLength='8'/>
          <path d='M0 12H16' stroke-dasharray='25% 25%' stroke-dashoffset='25%'/>
        </g>
        """)
        for x in 0..<16 {
            #expect(pixel(image, x, 4)[3] == (x % 8 < 4 ? 255 : 0))
            #expect(pixel(image, x, 12)[3] == (x % 8 < 4 ? 0 : 255))
        }
        let edges = try rendered("""
        <g shape-rendering='crispEdges'><rect x='.75' width='8' height='16' fill='#ff0000'/></g>
        """)
        for x in 0..<16 {
            #expect(pixel(edges, x, 5)[3] == ((1...8).contains(x) ? 255 : 0))
        }
    }

    @Test func functionalColorsNamesAndPaintFallbacksRetainAlpha() throws {
        let image = try rendered("""
        <defs><linearGradient id='named'>
          <stop stop-color='hsla(240,100%,50%,.5)'/>
        </linearGradient></defs>
        <rect width='4' height='16' fill='rgb(100% 0% 0% / 25%)'/>
        <rect x='4' width='4' height='16' fill='url("#named") red'/>
        <rect x='8' width='4' height='16' fill='url(#missing) rebeccapurple'/>
        <rect x='12' width='4' height='16' fill='rgba(255,255,255,0)'/>
        """)
        #expect(pixel(image, 1, 5) == [255, 0, 0, 64])
        #expect(pixel(image, 5, 5) == [0, 0, 255, 128])
        #expect(pixel(image, 9, 5) == [102, 51, 153, 255])
        #expect(pixel(image, 13, 5) == [0, 0, 0, 0])
    }
}
