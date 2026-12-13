import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Lifted matched clips and element reports")
struct MatchedFlightClipTests {
    private typealias Edges = SIMD4<Float>
    private let grid = Edges(60, 60, 400, 300)
    private let window = Vec2(400, 300)

    @Test func overshootAndNonfiniteTravelCannotInvertOrShrinkTheViewport() {
        func blend(_ from: Edges, _ to: Edges, _ travel: Vec2) -> Edges {
            MatchedFlightClip.blend(from: from, to: to, travel: travel, viewport: window)
        }
        let half = Vec2(0.5, 0.5)
        #expect(blend(NO_CLIP, grid, .zero) == Edges(0, 0, 400, 300))
        #expect(blend(NO_CLIP, grid, half) == Edges(30, 30, 400, 300))
        #expect(blend(NO_CLIP, grid, Vec2(1, 1)) == grid)
        #expect(blend(NO_CLIP, grid, Vec2(1.2, -0.1)) == Edges(60, 0, 400, 300))
        #expect(blend(NO_CLIP, grid, Vec2(.infinity, .nan)) == grid)
        #expect(blend(NO_CLIP, NO_CLIP, half) == NO_CLIP)
        #expect(blend(grid, grid, half) == grid)
        #expect(blend(grid, NO_CLIP, .zero) == Edges(60, 60, NO_CLIP.z, NO_CLIP.w))
        #expect(blend(grid, NO_CLIP, half) == Edges(30, 30, NO_CLIP.z, NO_CLIP.w))
        #expect(blend(grid, NO_CLIP, Vec2(1, 1)) == NO_CLIP)
        #expect(blend(Edges(0, 0, 200, 300), Edges(200, 0, 400, 300), half) == Edges(100, 0, 300, 300))
        #expect(MatchedFlightClip.pixels(NO_CLIP, scale: 2) == NO_CLIP)
        #expect(MatchedFlightClip.points(NO_CLIP, scale: 2) == NO_CLIP)
        #expect(MatchedFlightClip.pixels(grid, scale: 2) == grid * 2)
        #expect(MatchedFlightClip.points(grid * 2, scale: 2) == grid)
    }

    @Test func destinationFadesTrackMovingEdgesAndKeepUnmovedEdgesExact() {
        let dest = grid * 2
        var widths = Edges(STOP_FADE_BIAS + 48, -16, 25, 11)
        var origin = dest + Edges(-8, 0, 0, 1)
        let result = MatchedFlightClip.apply(from: NO_CLIP, destination: dest, scale: 2,
            travel: Vec2(0.25, 0.5), viewport: window, width: &widths, origin: &origin)
        #expect(result == Edges(30, 60, 800, 600))
        #expect(widths == Edges(STOP_FADE_BIAS + 12, -8, 25, 11))
        #expect(origin == Edges(28, 60, 800, 601))
        let saved = widths, previous = origin
        let unchanged = MatchedFlightClip.apply(from: grid, destination: dest, scale: 2,
            travel: .zero, viewport: window, width: &widths, origin: &origin)
        #expect(unchanged == dest && saved == widths && previous == origin)
    }

    private struct Gallery {
        var open = true
        var active = 0
        var inPlace = false
        var linear = false
    }

    private func gallery(_ initial: Gallery, scale: Float = 1, offset: Float = 120) -> Runtime<Gallery> {
        let rt = Runtime(state: initial, viewport: window, pixelScale: scale) { state, _ in
            func pic(_ key: String, _ w: Float, _ h: Float) -> El<Gallery> {
                var image: El<Gallery> = el().key(key).matched("pic").size(w, h)
                    .bg(Color(r: 0.9, g: 0.2, b: 0.4, a: 1))
                if state.linear { image = image.matchedMotion(.tween(duration: 0.24, easing: .linear)) }
                if state.inPlace { image = image.matchedInPlace() }
                return image
            }
            var cells: El<Gallery> = row().key("grid-row").wFull().h(80)
            for i in 0...1 {
                var cell: El<Gallery> = el().key("cell-\(i)").size(80, 80)
                if !state.open && state.active == i { cell = cell.child(pic("pic-\(i)", 80, 80)) }
                cells = cells.child(cell)
            }
            let content: El<Gallery> = col().key("grid-content").wFull()
                .child(el().wFull().h(120)).child(cells).child(el().wFull().h(400))
            let grid: El<Gallery> = col().key("grid").absolute(x: 60, y: 60).size(340, 240)
                .scrollY(stickBottom: false).child(content)
            var root: El<Gallery> = el().key("root").size(400, 300).child(grid)
            if state.open { root = root.child(pic("pic-open", 400, 300).absolute(x: 0, y: 0)) }
            return root
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in
            tx.instant()
            tx.scrollToInstant("grid", x: 0, y: offset)
        }
        _ = rt.renderFrame(at: 1.0 / 60)
        _ = rt.renderFrame(at: 0.5)
        return rt
    }

    private func picture(_ frame: RenderFrame) throws -> RenderInstance {
        try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.fill.w > 0.01 })
    }

    private func visible(_ picture: RenderInstance) -> Edges {
        let r = picture.rect, c = picture.clip
        let x0 = max(r.x, c.x), y0 = max(r.y, c.y)
        return Edges(x0, y0, max(0, min(r.x + r.z, c.z) - x0), max(0, min(r.y + r.w, c.w) - y0))
    }

    private func checkReports(_ rt: Runtime<Gallery>, picture: RenderInstance, scale: Float, key: String) throws {
        let expected = visible(picture) / scale
        let reported = try #require(rt.element(byKey: key))
        let motion = try #require(rt.motionElements().first { rt.elementPath($0.id)?.key == key })
        for i in 0..<4 {
            #expect(abs(expected[i] - reported.visible[i]) < 1)
            #expect(abs(motion.visible[i] - reported.visible[i]) < 0.5)
        }
    }

    @Test(arguments: [Float(1), 2])
    func closingToAScrolledCellClampsOnlyAsFarAsTheMovingClip(scale: Float) throws {
        let rt = gallery(Gallery(), scale: scale, offset: scale == 1 ? 120 : 160)
        rt.update(at: 0.5) { state, _ in state.open = false }
        var previous: Edges?
        for f in 0...180 {
            let item = try picture(rt.renderFrame(at: 0.5 + Double(f) / 60))
            if let prior = previous {
                #expect(item.clip.x >= prior.x - 0.001 && item.clip.y >= prior.y - 0.001)
                #expect(item.clip.z <= prior.z + 0.001 && item.clip.w <= prior.w + 0.001)
                if rt.activeFlightIds.isEmpty { #expect(abs(item.clip.y - prior.y) < 4) }
            } else {
                #expect(!rt.activeFlightIds.isEmpty)
                let area = visible(item)
                #expect(area.z * area.w >= 0.97 * item.rect.z * item.rect.w)
                #expect(item.clip.x < 10 * scale && item.clip.y < 10 * scale)
            }
            try checkReports(rt, picture: item, scale: scale, key: "pic-0")
            previous = item.clip
            if rt.activeFlightIds.isEmpty { break }
        }
        #expect(rt.activeFlightIds.isEmpty)
        #expect(previous == grid * scale)
        let landed = try #require(rt.element(byKey: "pic-0"))
        let expected = Edges(60, 60, 80, scale == 1 ? 80 : 40)
        for i in 0...3 { #expect(abs(landed.visible[i] - expected[i]) < 0.5) }
    }

    @Test func movingBetweenCellsNeverChangesTheCommonClip() throws {
        let rt = gallery(Gallery(open: false))
        rt.update(at: 0.5) { state, _ in state.active = 1 }
        for f in 0...180 {
            let item = try picture(rt.renderFrame(at: 0.5 + Double(f) / 60))
            if f == 0 { #expect(!rt.activeFlightIds.isEmpty) }
            #expect(item.clip == grid)
            if rt.activeFlightIds.isEmpty { break }
        }
        #expect(rt.activeFlightIds.isEmpty)
    }

    @Test func reversingATweenStartsFromTheLastDrawnClip() throws {
        let rt = gallery(Gallery(open: false, linear: true))
        rt.update(at: 0.5) { state, _ in state.open = true }
        let start = try picture(rt.renderFrame(at: 0.5))
        #expect(abs(start.clip.x - 60) < 0.5 && abs(start.clip.y - 60) < 0.5)
        let mid = try picture(rt.renderFrame(at: 0.62))
        #expect(abs(mid.clip.x - 30) < 1.5 && abs(mid.clip.y - 30) < 1.5)
        rt.update(at: 0.62) { state, _ in state.open = false }
        let reverse = try picture(rt.renderFrame(at: 0.62))
        #expect(abs(reverse.clip.x - mid.clip.x) < 1.5 && abs(reverse.clip.y - mid.clip.y) < 1.5)
        let back = try picture(rt.renderFrame(at: 0.74))
        #expect(abs(back.clip.x - 45) < 2 && abs(back.clip.y - 45) < 2)
        let landed = try picture(rt.renderFrame(at: 1.12))
        #expect(rt.activeFlightIds.isEmpty && landed.clip == grid)
        rt.update(at: 1.12) { state, _ in state.open = true }
        _ = rt.renderFrame(at: 1.12)
        let open = try picture(rt.renderFrame(at: 1.62))
        #expect(rt.activeFlightIds.isEmpty && open.clip == NO_CLIP)
    }

    @Test(arguments: [false, true])
    func explicitClipPolicyWins(inPlace: Bool) throws {
        let rt = gallery(Gallery(inPlace: inPlace, linear: true))
        rt.update(at: 0.5) { state, tx in
            state.open = false
            tx.unclippedFlights()
        }
        _ = rt.renderFrame(at: 0.5)
        let mid = try picture(rt.renderFrame(at: 0.62))
        #expect(!rt.activeFlightIds.isEmpty)
        #expect(mid.clip == (inPlace ? grid : NO_CLIP))
        let landed = try picture(rt.renderFrame(at: 1.1))
        #expect(rt.activeFlightIds.isEmpty && landed.clip == grid)
    }

    @Test func theReferenceFrameSharesTheMovingClip() throws {
        let rt = gallery(Gallery(linear: true), scale: 2)
        _ = rt.frame(at: 0.5)
        rt.update(at: 0.5) { state, _ in state.open = false }
        _ = rt.frame(at: 0.5)
        let mid = rt.frame(at: 0.62)
        let tile = try #require(mid.primitives.first { $0.kind == .roundedRect && $0.fill.w > 0.01 })
        #expect(abs(tile.clip.x - 60) < 1.5 && abs(tile.clip.y - 60) < 1.5)
        let info = try #require(rt.element(byKey: "pic-0"))
        #expect(abs(info.visible[0] - max(tile.clip.x, tile.rect.x) / 2) < 1)
        #expect(abs(info.visible[1] - max(tile.clip.y, tile.rect.y) / 2) < 1)
    }

    @Test func instantChangesNeverLiftOrRetainAMatch() throws {
        let rt = gallery(Gallery())
        rt.update(at: 0.5) { state, tx in
            tx.instant()
            state.open = false
        }
        let tile = try picture(rt.renderFrame(at: 0.5))
        #expect(rt.activeFlightIds.isEmpty)
        #expect(tile.clip == grid)
    }

    @Test func aSourceThatRemainsMountedDoesNotTransferToAnotherArrival() {
        let rt = Runtime(state: false, viewport: window) { extra, _ in
            var root: El<Bool> = row().size(400, 300)
                .child(el().key("source").matched("item").size(60, 60).bg(.white))
            if extra { root = root.child(el().key("another").matched("item").size(80, 80).bg(.black)) }
            return root
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.3) { state, _ in state = true }
        _ = rt.renderFrame(at: 0.3)
        #expect(rt.activeFlightIds.isEmpty)
        #expect(rt.element(byKey: "source") != nil && rt.element(byKey: "another") != nil)
        #expect(rt.keyWarnings.contains { $0.contains("duplicate matched id") })
    }
}
