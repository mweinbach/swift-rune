// crates/rune/src/runtime/tests/matched_clip_fade.rs
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Matched soft edges follow each visible viewport")
struct MatchedSoftEdgesTests {
    private typealias P = SIMD4<Float>
    private enum Place { case first, second, list, open, turned }

    private func gallery(
        _ place: Place, scale: Float = 1, instant: Bool = false, linear: Bool = false, reduced: Bool = false
    ) -> Runtime<Place> {
        let rt = Runtime(state: place, viewport: Vec2(400, 300), pixelScale: scale) { place, _ in
            func pic(_ key: String, _ width: Float, _ height: Float) -> El<Place> {
                el().key(key).matched("pic").matchedInPlace(instant)
                    .size(width, height).bg(Color(r: 1, g: 0, b: 0, a: 1))
            }
            func cell(_ key: String, _ visible: Bool, _ size: Float) -> El<Place> {
                let container: El<Place> = el().key(key).size(size, size)
                return visible ? container.child(pic("pic-" + key, size, size)) : container
            }
            let rowView: El<Place> = row().key("grid-row").wFull().h(80)
                .child(cell("cell-0", place == .first, 80))
                .child(cell("cell-1", place == .second, 80))
            let content: El<Place> = col().key("grid-content").wFull()
                .child(el().wFull().h(120)).child(rowView).child(el().wFull().h(400))
            let grid: El<Place> = col().key("grid").absolute(x: 60, y: 60).size(340, 240)
                .scrollY(stickBottom: false).child(content)
            let list: El<Place> = col().key("list").absolute(x: 0, y: 60).size(60, 240)
                .clipFade(left: 8, top: 8, right: 8, bottom: 8).scrollY(stickBottom: false)
                .child(col().key("list-content").wFull()
                    .child(cell("list-row", place == .list, 40)).child(el().wFull().h(400)))
            let root: El<Place> = el().key("root").size(400, 300).child(list)
                .child(linear ? grid.clipFadeLinear(left: 16, top: 16, right: 16, bottom: 16)
                             : grid.clipFade(left: 16, top: 16, right: 16, bottom: 16))
            if place == .turned {
                return root.child(col().key("turned").absolute(x: 60, y: 60).size(160, 160)
                    .rotate(0.3).clipFade(left: 16, top: 16, right: 16, bottom: 16)
                    .child(pic("pic-turned", 80, 80)))
            }
            return place == .open ? root.child(pic("pic-open", 400, 300).absolute(x: 0, y: 0)) : root
        }
        if reduced { rt.setSystemReducedMotion(true) }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in tx.instant(); tx.scrollToInstant("grid", x: 0, y: 110) }
        _ = rt.renderFrame(at: 1.0 / 60)
        _ = rt.renderFrame(at: 0.5)
        return rt
    }

    private func pic(_ rt: Runtime<Place>, _ time: Double = 0.5) throws -> RenderInstance {
        let frame = rt.renderFrame(at: time)
        return try #require(frame.instances.first { q in q.primitiveKind == .rect && q.fill.x > 0.9 && q.fill.y < 0.01 })
    }

    private func land(_ rt: Runtime<Place>, at start: Double = 0.5, each: (RenderInstance) -> Void = { _ in }) throws -> RenderInstance {
        for step in 1...240 {
            let frame = try pic(rt, start + Double(step) / 60)
            each(frame)
            if rt.activeFlightIds.isEmpty { return frame }
        }
        Issue.record("Flight did not reach its destination")
        return try pic(rt, start + 4)
    }

    @Test(arguments: [Float(1), 2])
    func leavingGridReleasesAllFourEdges(_ scale: Float) throws {
        let rt = gallery(.first, scale: scale)
        let rest = try pic(rt)
        #expect(unpackFade(rest.fade).width == P(repeating: 16 * scale))
        #expect(rest.clip == P(60, 60, 400, 300) * scale)
        rt.update(at: 0.5) { state, _ in state = .open }
        let first = try pic(rt)
        #expect(!rt.activeFlightIds.isEmpty)
        let (width, offset) = unpackFade(first.fade)
        let origins = first.clip + offset * width * P(-1, -1, 1, 1)
        for edge in 0..<4 {
            #expect(width[edge] >= scale * 14)
            #expect(abs(origins[edge] - rest.clip[edge]) <= scale * 2)
        }
        var previous = width
        let landed = try land(rt) { sample in
            let current = unpackFade(sample.fade).width
            for edge in 0..<4 { #expect(current[edge] <= previous[edge] + 0.05 * scale) }
            previous = current
        }
        #expect(landed.clip == NO_CLIP)
        #expect(landed.fade == .zero)
    }

    @Test(arguments: [Float(1), 2])
    func sharedEdgesInterpolateAndLandExactly(_ scale: Float) throws {
        let rest = try pic(gallery(.first, scale: scale))
        for source in [Place.open, .list] {
            let rt = gallery(source, scale: scale)
            rt.update(at: 0.5) { state, _ in state = .first }
            let first = try pic(rt)
            #expect(!rt.activeFlightIds.isEmpty)
            var previous = unpackFade(first.fade).width
            for edge in 0..<4 {
                #expect(abs(previous[edge] / scale - (source == .open ? 0 : 8)) <= 2)
            }
            let landed = try land(rt) { sample in
                let current = unpackFade(sample.fade).width
                for edge in 0..<4 { #expect(current[edge] >= previous[edge] - 0.05 * scale) }
                previous = current
            }
            #expect(landed.clip == rest.clip)
            #expect(landed.fade == rest.fade)
        }
    }

    @Test func rematchUsesTheLastPaintedClipAndRamp() throws {
        let rt = gallery(.open)
        rt.update(at: 0.5) { state, _ in state = .first }
        _ = try pic(rt)
        for step in 1...12 { _ = try pic(rt, 0.5 + Double(step) / 120) }
        let before = try pic(rt, 0.6)
        #expect(!rt.activeFlightIds.isEmpty)
        rt.update(at: 0.6) { state, _ in state = .open }
        let after = try pic(rt, 0.6)
        #expect(!rt.activeFlightIds.isEmpty)
        let old = unpackFade(before.fade).width, new = unpackFade(after.fade).width
        for edge in 0..<4 {
            #expect(old[edge] > 2 && old[edge] < 14)
            #expect(abs(new[edge] - old[edge]) <= 0.5)
            #expect(abs(after.clip[edge] - before.clip[edge]) <= 0.5)
        }
        let landed = try land(rt, at: 0.6)
        #expect(landed.clip == NO_CLIP)
        #expect(landed.fade == .zero)
    }

    @Test func sameViewportKeepsExactClipAndRampAtEveryFrame() throws {
        let rt = gallery(.first)
        let rest = try pic(rt)
        rt.update(at: 0.5) { state, _ in state = .second }
        _ = try pic(rt)
        #expect(!rt.activeFlightIds.isEmpty)
        _ = try land(rt) { sample in
            #expect(sample.clip == rest.clip)
            #expect(sample.fade == rest.fade)
        }
    }

    @Test func optOutsReducedMotionAndTurnedAncestors() throws {
        let rest = try pic(gallery(.first))
        let inPlace = gallery(.open, instant: true)
        inPlace.update(at: 0.5) { state, _ in state = .first }
        let stationary = try pic(inPlace)
        #expect(!inPlace.activeFlightIds.isEmpty)
        #expect(stationary.clip == rest.clip && stationary.fade == rest.fade)

        let unbounded = gallery(.open)
        unbounded.update(at: 0.5) { state, tx in state = .first; tx.unclippedFlights() }
        let free = try pic(unbounded)
        #expect(!unbounded.activeFlightIds.isEmpty)
        #expect(free.clip == NO_CLIP && free.fade == .zero)
        let landed = try land(unbounded)
        #expect(landed.clip == rest.clip && landed.fade == rest.fade)

        let reduced = gallery(.first, reduced: true)
        reduced.update(at: 0.5) { state, _ in state = .open }
        _ = try pic(reduced)
        #expect(reduced.activeFlightIds.isEmpty)

        let turned = gallery(.turned)
        turned.update(at: 0.5) { state, _ in state = .open }
        let flat = try pic(turned)
        #expect(!turned.activeFlightIds.isEmpty)
        #expect(unpackFade(flat.fade).width == .zero)
    }

    @Test func destinationLinearTransferRemainsSignedDuringFlight() throws {
        let rest = try pic(gallery(.first, linear: true))
        let rt = gallery(.list, linear: true)
        rt.update(at: 0.5) { state, _ in state = .first }
        let first = try pic(rt)
        let width = unpackFade(first.fade).width
        for edge in 0..<4 { #expect(width[edge] < -7 && width[edge] > -9) }
        let landed = try land(rt)
        #expect(landed.fade == rest.fade)
    }
}
