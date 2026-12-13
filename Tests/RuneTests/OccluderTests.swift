import RuneMotion
import Testing
@testable import Rune

@Suite("Surfaces painted above a presented element")
struct OccluderTests {
    private let red = Color(r: 1, g: 0, b: 0, a: 1)
    private let green = Color(r: 0, g: 1, b: 0, a: 1)
    private let blue = Color(r: 0, g: 0, b: 1, a: 1)

    private func window(_ children: [El<Int>], render: Bool = false, zoom: Float = 1) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(600, 360), pixelScale: 1) { _, cx in
            cx.zoom(zoom)
            return el().wFull().hFull().children(children)
        }
        if render { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        return rt
    }

    private var page: El<Int> { el().key("page").absolute(x: 0, y: 0).size(600, 360) }

    @Test(arguments: [false, true])
    func mountedUnkeyedViewUsesClippedEdgeCoordinates(render: Bool) throws {
        let rt = window([
            el().absolute(x: 60, y: 40).size(120, 80).bg(.white),
            el().absolute(x: 65, y: 45).size(20, 20).bg(red),
            el().absolute(x: 145, y: 45).size(20, 20).bg(green)
        ], render: render)
        let target = try #require(rt.flatNodes.firstIndex { $0.parentIndex == 0 })
        #expect(rt.flatNodes[target].key == nil)
        let visible = SIMD4<Float>(60, 40, 120, 120)
        #expect(rt.drawnAboveNode(target, visible).count == 1)
        #expect(rt.drawnAboveNode(target, SIMD4(60, 40, 180, 120)).count == 2)
        #expect(rt.drawnAboveNode(-1, visible).isEmpty)
        #expect(rt.drawnAboveNode(target, SIMD4(.nan, 0, 120, 120)).isEmpty)
        #expect(rt.drawnAboveNode(target, SIMD4(90, 110, 120, 110)).isEmpty)
    }

    @Test func missingUnbuiltEmptyClippedAndOffscreenTargetsHaveNoSurfaces() {
        let unbuilt = Runtime(state: 0, viewport: Vec2(400, 300)) { _, _ in
            el().wFull().hFull().children([page, el().size(100, 100).bg(.white)])
        }
        #expect(unbuilt.drawnAbove("page").isEmpty)
        let rt = window([
            el().key("zero").absolute(x: 10, y: 10).size(0, 50),
            el().key("outside").absolute(x: 650, y: 20).size(80, 40),
            el().size(50, 50).clip().child(el().key("clipped").absolute(x: 100, y: 0).size(40, 40)),
            el().sizeFull().bg(.white)
        ])
        for key in ["", "missing", "zero", "outside", "clipped"] {
            #expect(rt.drawnAbove(key).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func excludesEarlierSiblingsDescendantsBordersAndEdgeTouches(render: Bool) {
        let rt = window([
            el().absolute(x: 10, y: 10).size(30, 30).bg(green),
            el().key("target").absolute(x: 10, y: 10).size(80, 60).child(el().size(10, 20).bg(red)),
            text("hello").absolute(x: 20, y: 20),
            el().absolute(x: 15, y: 15).size(35, 35).border(2, .white),
            el().absolute(x: 90, y: 10).size(60, 60).bg(.white),
            el().absolute(x: 60, y: 60).size(70, 70).bg(blue)
        ], render: render)
        let result = rt.drawnAbove("target")
        #expect(result.map(\.rect) == [[60, 60, 70, 70]])
        #expect(result.map(\.color) == [blue])
    }

    @Test(arguments: [false, true])
    func paintOrderFollowsRaisedLayersAndAnchoredOverlays(render: Bool) {
        let rt = window([
            el().key("raised").absolute(x: 20, y: 20).size(60, 40).bg(red).raise(),
            el().absolute(x: 100, y: 20).size(60, 40).bg(green).paintOrder(10),
            el().size(80, 40).bg(blue).anchored("trigger", side: .bottom, align: .start, gap: 4),
            page,
            el().absolute(x: 180, y: 20).size(60, 40).bg(.white).paintOrder(-5),
            el().key("trigger").absolute(x: 200, y: 40).size(40, 20)
        ], render: render)
        let surfaces = rt.drawnAbove("page")
        let colors = surfaces.map(\.color)
        #expect(colors == [green, red, blue], "order \(rt.elements().map(\.path)), boxes \(surfaces.map(\.rect))")
        #expect(rt.drawnAbove("raised").isEmpty)
    }

    @Test(arguments: [false, true])
    func opaquePanelCullsItsInteriorButPreservesTheVisibleScrimAndCornerOverlap(render: Bool) {
        let scrim = Color.black.alpha(0.3)
        let rt = window([
            page,
            el().absolute(x: 0, y: 0).wFull().hFull().bg(scrim),
            el().absolute(x: 100, y: 80).size(240, 140).bg(.white).rounded(24).children([
                el().absolute(x: 50, y: 40).size(90, 30).bg(blue),
                el().absolute(x: 0, y: 0).size(6, 6).bg(red)
            ])
        ], render: render)
        let surfaces = rt.drawnAbove("page")
        #expect(surfaces.map(\.color) == [scrim, .white, red])
        #expect(surfaces.map { $0.isOpaque() } == [false, true, true])
    }

    @Test(arguments: [false, true])
    func opacityAndScaleComposeAndClipsSquareOnlyTheCutCorners(render: Bool) {
        let rt = window([
            page,
            el().absolute(x: 80, y: 90).size(100, 60).opacity(0.5).layerOpacity(0.8).scale(2)
                .child(el().size(100, 60).corners(10, 6, 0, 0).bg(red.alpha(0.5))),
            el().absolute(x: 300, y: 60).size(80, 80).clip()
                .child(el().absolute(x: -20, y: 10).size(90, 100).rounded(12).bg(green))
        ], render: render)
        let surfaces = rt.drawnAbove("page")
        #expect(surfaces.map(\.radii) == [[20, 12, 0, 0], [0, 12, 0, 0]])
        #expect(abs((surfaces.first?.alpha ?? -1) - 0.2) < 0.001)
        #expect(abs((surfaces.first?.color?.a ?? -1) - 0.2) < 0.001)
        #expect(surfaces.last?.rect == [300, 70, 70, 70])
    }

    @Test func nonuniformSurfaceAlphaUsesGradientEndpointsAndBlurUsesTransparencySettings() throws {
        let small: El<Int> = el().absolute(x: 10, y: 10).size(20, 20).bg(red)
        let rt = window([
            page,
            el().absolute(x: 10, y: 10).size(80, 80).gradient(.white, .black).child(small),
            el().absolute(x: 110, y: 10).size(80, 80).gradient(.black, .transparent).child(small),
            el().absolute(x: 210, y: 10).size(80, 80)
                .radialGradient(stops: [GradientStop(.white.alpha(0.8), at: 0), GradientStop(.transparent, at: 1)]),
            el().absolute(x: 310, y: 10).size(80, 80).backdropBlur(12),
            el().absolute(x: 410, y: 10).size(80, 80).backdropBlur(12).bg(blue.alpha(0.6)),
            el().absolute(x: 10, y: 120).size(80, 80).systemMaterial(.popover),
            el().absolute(x: 110, y: 120).size(80, 80).effect(1)
        ])
        let surfaces = rt.drawnAbove("page")
        try #require(surfaces.count == 8)
        #expect(surfaces[0].isOpaque() && surfaces[0].color == nil)
        #expect(abs(surfaces[1].alpha - 0.5) < 0.001 && surfaces[1].color == nil)
        #expect(surfaces[2].color == red)
        #expect(abs(surfaces[3].alpha - 0.4) < 0.001 && surfaces[3].color == nil)
        #expect(surfaces[4].alpha == 1 && surfaces[4].color == nil)
        #expect(surfaces[5].color == blue.alpha(0.6))
        #expect(surfaces[6].color != nil)
        #expect(surfaces[7].alpha == 1 && surfaces[7].color == nil)
        rt.setSystemReducedTransparency(true)
        _ = rt.frame(at: 0.2)
        #expect(rt.drawnAbove("page").count == 7)
    }

    @Test func turnsAndCutoutsNeverClaimSolidCoverage() {
        let child: El<Int> = el().absolute(x: 20, y: 20).size(25, 25).bg(blue)
        let rt = window([
            page,
            el().absolute(x: 40, y: 50).size(100, 80).bg(red).rotate(0.4).child(child),
            el().absolute(x: 240, y: 50).size(100, 80).bg(green)
                .cutoutCircle(cx: 0.5, cy: 0.5, radius: 20).child(child)
        ])
        #expect(rt.drawnAbove("page").map(\.color) == [red, blue, green, blue])
    }

    @Test func stickyHeaderMovesAboveTheScrolledPage() {
        let rt = window([
            col().key("list").size(300, 200).scrollY().children([
                el().key("header").size(300, 40).shrink(0).bg(red).stickyTop(),
                el().key("page").size(300, 400).shrink(0)
            ])
        ])
        #expect(rt.drawnAbove("page").isEmpty)
        rt.wheelXY(150, 100, dx: 0, dy: -80, at: 0.01)
        rt.settleAll()
        _ = rt.frame(at: 0.2)
        #expect(rt.drawnAbove("page").map(\.rect) == [[0, 0, 300, 40]])
    }

    @Test func viewCoordinatesMatchPresentedEvenUnderZoom() throws {
        let rt = window([page, el().absolute(x: 40, y: 20).size(100, 60).key("card").bg(red)], zoom: 2)
        let card = try #require(rt.presented("card"))
        #expect(rt.drawnAbove("page").map(\.rect) == [card.rect])
    }

    @Test func helpTooltipReportsItsOwnSurfaceDuringVisibility() {
        let rt = window([
            el().key("button").absolute(x: 40, y: 10).size(60, 24).help("Save changes"),
            el().key("page").absolute(x: 0, y: 36).size(300, 200)
        ])
        #expect(rt.drawnAbove("page").isEmpty)
        rt.pointerMove(to: Vec2(70, 22), at: 0.01)
        _ = rt.frame(at: 0.02)
        _ = rt.frame(at: 1)
        _ = rt.frame(at: 1.5)
        #expect(rt.helpTooltip() != nil)
        #expect(rt.drawnAbove("page").count == 1)
        #expect(rt.drawnAbove("page").first?.color != nil)
        rt.pointerMove(to: Vec2(280, 220), at: 1.6)
        _ = rt.frame(at: 1.7)
        _ = rt.frame(at: 3.7)
        #expect(rt.drawnAbove("page").isEmpty)
    }
}
