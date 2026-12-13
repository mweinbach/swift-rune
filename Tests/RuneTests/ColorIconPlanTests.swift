import Foundation
import Testing
@testable import Rune

@Suite("Synchronous browser color icon plans")
struct ColorIconPlanTests {
    @Test func nonSquareViewportCurrentAndEvenOdd() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <svg viewBox="-4 0 32 16">
              <rect width="16" height="16" fill="currentColor"/>
              <path d="M16 0h16v16h-16z" fill="#ff0000" fill-rule="evenodd"/>
            </svg>
            """, px: 32, current: .rgba8(51, 102, 204)))
        #expect(plan.px == 32)
        try #require(plan.ops.count == 2)
        #expect(plan.ops[0].path.ctm == [1, 0, 0, 1, 4, 8])
        #expect(plan.ops[0].fill?.color == "rgba(51,102,204,1.0)")
        #expect(plan.ops[0].clips.isEmpty)
        #expect(!plan.ops[0].evenOdd)
        #expect(plan.ops[1].path.d == "M16 0h16v16h-16z")
        #expect(plan.ops[1].fill?.color == "rgba(255,0,0,1.0)")
        #expect(plan.ops[1].evenOdd)
        #expect(try !JSONEncoder().encode(plan).isEmpty)
    }

    @Test func unicodeSeparatorsAndAdjacentSignedCoordinatesShareTokenization() throws {
        let values = " 2.5e-2-3,+4\u{2003}7.5E+1\u{00a0}0.0"
        #expect(GaneshIcon.numbers(values) == [0.025, -3, 4, 75, 0])
        #expect(SVGIconRenderer.parseNumbers(values) == [0.025, -3, 4, 75, 0])
        #expect(SVGIconRenderer.parseNumbers("1,NaN,2,inf,3") == [1, 2, 3])
        let mono = try #require(GaneshIcon.parseSVGTransform("translate(4\u{2003}-9)"))
        #expect(mono.tx == 4 && mono.ty == -9)
    }

    @Test func inheritedStrokeStyleAndNonScaling() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <g stroke="#ef5350" stroke-width="2" stroke-linecap="round" stroke-linejoin="bevel"
               stroke-miterlimit="6" opacity="0.5" transform="translate(2 4)">
              <path d="M2 6H22" style="fill:none;stroke-dasharray:4 2;stroke-dashoffset:1"/>
              <path d="M2 18H22" fill="none" vector-effect="non-scaling-stroke" stroke-opacity=".5"/>
            </g>
            """, px: 48, strokeScale: 1.5))
        try #require(plan.ops.count == 2)
        let first = try #require(plan.ops[0].stroke)
        #expect(plan.ops[0].fill == nil)
        #expect(first.paint.color == "rgba(239,83,80,1.0)")
        #expect(first.paint.alpha == 0.5)
        #expect(first.width == 3 && first.cap == "round" && first.join == "bevel")
        #expect(first.miter == 6 && first.dash == [4, 2] && first.offset == 1)
        #expect(!first.nonScaling)
        let last = try #require(plan.ops[1].stroke)
        #expect(last.nonScaling && last.width == 2 && last.paint.alpha == 0.25)
        // Canvas maps the original segment into device space before applying its stroke.
        #expect(plan.ops[1].path.ctm == [2, 0, 0, 2, 4, 8])
        #expect(plan.ops[1].path.d == "M2 18H22")
    }

    @Test func transformsStopsAndGradientUnits() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <defs>
              <linearGradient id="line" gradientUnits="userSpaceOnUse" x1="1" y1="2" x2="11" y2="12"
                              gradientTransform="translate(2 3)scale(.5)">
                <stop offset="0" stop-color="white" stop-opacity="0"/>
                <stop offset="50%" stop-color="rgb(10, 20, 30)" stop-opacity=".5"/>
                <stop offset="100%" stop-color="#ef5350" stop-opacity="NaN"/>
              </linearGradient>
              <linearGradient id="bb" x1=".25" y1="1" x2="0" y2="0">
                <stop offset="0%" stop-color="#ab47bc"/><stop offset="100%" stop-color="#ffa726"/>
              </linearGradient>
              <radialGradient id="rad" cx="50%" cy="50%" r="50%" fx="25%" fy="25%">
                <stop offset="0" stop-color="white"/><stop offset="1" stop-color="black"/>
              </radialGradient>
            </defs>
            <path fill="url(#line)" d="M2 2h20v20h-20z"/>
            <rect x="4" y="4" width="16" height="8" rx="2" fill="url(#bb)"/>
            <circle cx="12" cy="12" r="6" fill="url(#rad)"/>
            """, px: 24))
        try #require(plan.ops.count == 3)
        let first = try #require(plan.ops[0].fill)
        #expect(first.gradient == [2.5, 4, 7.5, 9])
        #expect(first.stops.map(\.offset) == [0, 0.5, 1])
        #expect(first.stops.map(\.color) == ["rgba(255,255,255,0.0)", "rgba(10,20,30,0.5)", "rgba(239,83,80,1.0)"])
        #expect(plan.ops[1].fill?.gradient == [8, 12, 4, 4])
        #expect(plan.ops[2].fill?.gradient == [9, 9, 0, 12, 12, 6])
    }

    @Test func groupedClipMaskAndEmptyCoverage() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <defs>
              <clipPath id="half"><rect width="8" height="16"/></clipPath><clipPath id="empty"/>
              <mask id="m">
                <rect x="2" y="2" width="12" height="12" fill="white"/>
                <rect width="2" height="2" fill="black"/>
              </mask>
            </defs>
            <g clip-path="url(#half)"><rect width="16" height="16" fill="red" mask="url(#m)"/></g>
            <rect width="16" height="16" fill="green" clip-path="url(#empty)"/>
            """, px: 32, view: 16))
        try #require(plan.ops.count == 1 && plan.clips.count == 2)
        #expect(plan.ops[0].clips == [0, 1])
        #expect(!plan.clips[0].evenOdd)
        #expect(plan.clips[0].paths.first?.ctm == [2, 0, 0, 2, 0, 0])
        #expect(plan.clips[1].paths.count == 1)
    }

    @Test func rasterizerKeepsTheSameGradientUseAndClipOnNative() throws {
        let icon = SVGIcon(viewBox: 16, body: """
            <defs>
              <linearGradient id="g">
                <stop offset="0" stop-color="red"/><stop offset="1" stop-color="#0000ff"/>
              </linearGradient>
              <rect id="tile" width="16" height="12" fill="url(#g)"/>
              <clipPath id="c"><rect width="12" height="12"/></clipPath>
              <mask id="m"><rect y="1" width="16" height="10" fill="white"/></mask>
            </defs>
            <g clip-path="url(#c)"><use href="#tile" mask="url(#m)"/></g>
            """)
        let raster = ColorIconRasterizer()
        let pixels = try #require(raster.rasterize(icon, pixelSize: 32)?.mips.first?.rgba)
        func rgba(_ x: Int, _ y: Int) -> [UInt8] {
            let start = 4 * (y * 32 + x)
            return Array(pixels[start..<(start + 4)])
        }
        let left = rgba(6, 10)
        let right = rgba(20, 10)
        #expect(left[0] > 180 && left[2] > 20 && left[3] == 255)
        #expect(right[0] > 50 && right[2] > 135 && right[3] == 255)
        #expect(rgba(26, 10)[3] == 0 && rgba(4, 1)[3] == 0)
    }

    @Test func usePrecedenceGroupAndCycles() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <defs>
              <path id="fixed" fill="#d1c4e9" d="M2 2h4v4h-4z"/><path id="inherit" d="M2 2h4v4h-4z"/>
              <g id="grp" opacity=".5">
                <rect width="4" height="4" fill="#112233"/>
                <path display="none" fill="red" d="M0 0h4v4h-4z"/>
              </g>
              <g id="cycle"><use href="#cycle"/></g>
            </defs>
            <use xlink:href="#fixed" fill="#7e57c2" x="4" y="6"/><use href="#inherit" fill="#7e57c2"/>
            <use href="#grp" x="10" y="2"/><use href="#cycle"/>
            """, px: 32, view: 32))
        try #require(plan.ops.count == 3)
        #expect(plan.ops[0].path.ctm == [1, 0, 0, 1, 4, 6])
        #expect(plan.ops[0].fill?.color == "rgba(209,196,233,1.0)")
        #expect(plan.ops[1].fill?.color == "rgba(126,87,194,1.0)")
        #expect(plan.ops[2].path.ctm == [1, 0, 0, 1, 10, 2])
        #expect(plan.ops[2].fill?.alpha == 0.5)
        #expect(plan.ops[2].fill?.color == "rgba(17,34,51,1.0)")
    }

    @Test func rejectsNonfiniteGeometryEmptyAndOutOfBudget() {
        let rect = #"<rect width="16" height="16" fill="red"/>"#
        #expect(ColorIconPlan.compile(rect, px: 0) == nil)
        #expect(ColorIconPlan.compile(rect, px: 5000) == nil)
        #expect(ColorIconPlan.compile(String(repeating: rect, count: 1025), px: 16) == nil)
        #expect(ColorIconPlan.compile(#"<svg viewBox="0 0 0 16">\#(rect)</svg>"#, px: 16) == nil)
        #expect(ColorIconPlan.compile(#"<rect width="16" height="16" fill="none"/>"#, px: 16) == nil)
        #expect(ColorIconPlan.compile("""
            <rect width="8" height="8" rx="NaN" fill="red"/><circle cx="NaN" cy="8" r="4" fill="red"/>
            <ellipse cx="8" cy="8" rx="inf" ry="4" fill="red"/><line x1="NaN" y1="0" x2="8" y2="8" stroke="red"/>
            """, px: 16) == nil)
    }

    @Test func strokeTypesAndInheritedTransparentGradient() throws {
        let plan = try #require(ColorIconPlan.compile("""
            <defs>
              <linearGradient id="base">
                <stop offset="0" stop-color="#112233"/><stop offset="1" stop-color="transparent"/>
              </linearGradient>
              <linearGradient id="copy" href="#base" x2="24" gradientUnits="userSpaceOnUse"/>
            </defs>
            <line x1="2" y1="4" x2="22" y2="4" stroke="#112233"/>
            <polyline points="2,12 12,20 22,12" fill="none" stroke="url(#copy)"
                      stroke-linecap="square" stroke-linejoin="round"/>
            <ellipse cx="12" cy="12" rx="4" ry="2" fill="#445566"/>
            """, px: 24))
        try #require(plan.ops.count == 3)
        #expect(plan.ops[0].fill == nil)
        let first = try #require(plan.ops[0].stroke)
        #expect(first.cap == "butt" && first.join == "miter")
        let edge = try #require(plan.ops[1].stroke)
        #expect(edge.cap == "square" && edge.join == "round")
        #expect(edge.paint.stops.last?.color == "rgba(0,0,0,0.0)")
        #expect(plan.ops[2].fill?.color == "rgba(68,85,102,1.0)")
    }
}
