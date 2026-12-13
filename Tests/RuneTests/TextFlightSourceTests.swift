import Testing
@testable import Rune

@Suite("Text flight source capture")
struct TextFlightSourceTests {
    @Test("A flight starts only from text visible in the last frame", arguments: [false, true], [false, true])
    func capturesDrawnSource(sticky: Bool, native: Bool) throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(240, 240), pixelScale: 1) { sent, _ in
            let source: El<Bool> = text(sent ? "" : "flight").key("source")
            return col().size(240, 240)
                .child(col().key("scroll").size(240, 100).scroll(stickBottom: false)
                    .child(col().wFull()
                        .child(el().h(140))
                        .child(sticky ? source.stickyTop(0) : source)
                        .child(el().h(200))))
                .child(text("flight").key("destination"))
        }

        func draw(at time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }

        draw(at: 0)
        rt.update(at: 0) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 175) }
        draw(at: 0)
        draw(at: 1)

        rt.update(at: 1) { sent, tx in
            sent = true
            tx.flyText("source", to: "destination")
        }
        draw(at: 1)

        if sticky {
            let flight = try #require(rt.activeTextFlights.first)
            #expect(abs(flight.state.source.y) < 0.5)
        } else {
            #expect(rt.activeTextFlights.isEmpty)
        }
    }

    private func sending(reduced: Bool, native: Bool) -> Runtime<Bool> {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(240, 240), pixelScale: 1) { sent, _ in
            col().size(240, 240)
                .child(text(sent ? "" : "test").key("source").absolute(x: 7, y: 5))
                .child(text("test").key("destination").absolute(x: 7, y: 150))
        }
        rt.setSystemReducedMotion(reduced)
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        rt.update(at: 0.5) { sent, tx in
            sent = true
            tx.flyText("source", to: "destination")
        }
        if native { _ = rt.renderFrame(at: 0.5) } else { _ = rt.frame(at: 0.5) }
        return rt
    }

    @Test("Reduced motion keeps both text runs stationary through a 150 ms crossfade", arguments: [false, true])
    func reducedMotionCrossfade(native: Bool) throws {
        let rt = sending(reduced: true, native: native)
        let flight = try #require(rt.activeTextFlights.first).state
        #expect(flight.source.y < 40)
        #expect(flight.destination.y > 140)
        let middle = flight.born + 0.075
        if native { _ = rt.renderFrame(at: middle) } else { _ = rt.frame(at: middle) }
        var rows = Set<Int>()
        rt.forEachTextFlightGlyph(at: middle) { _, rect, ink, _ in
            #expect(abs(ink.w - 0.5) < 0.001)
            #expect(rect.y < 40 || rect.y > 140)
            rows.insert(rect.y < 40 ? 0 : 1)
        }
        #expect(rows == [0, 1])
        let end = flight.born + 0.151
        if native { _ = rt.renderFrame(at: end) } else { _ = rt.frame(at: end) }
        #expect(rt.activeTextFlights.isEmpty)
    }

    @Test("An atlas reset invalidates captured outlines before their next draw", arguments: [false, true])
    func evictedOutlines(native: Bool) throws {
        let rt = sending(reduced: false, native: native)
        let flight = try #require(rt.activeTextFlights.first)
        rt.textSystem.glyphAtlas.withOutlineStore { store in
            store.reset()
            #expect(store.generation != flight.outlineGeneration)
        }
        if native { _ = rt.renderFrame(at: 0.51) } else { _ = rt.frame(at: 0.51) }
        #expect(rt.activeTextFlights.isEmpty)
    }

    @Test("Only stationary destination glyphs inherit their ancestor's feather and screen clip", arguments: [false, true])
    func stationaryDestinationClip(native: Bool) throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(240, 240), pixelScale: 1) { sent, _ in
            col().size(240, 240)
                .child(text(sent ? "" : "test").key("source").absolute(x: 7, y: 5))
                .child(col().size(115, 39).absolute(x: 7, y: 150)
                    .clipFade(top: 12, bottom: 6)
                    .child(text("test").key("destination")))
        }
        rt.setSystemReducedMotion(true)
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        rt.update(at: 0.5) { sent, tx in
            sent = true
            tx.flyText("source", to: "destination")
        }
        if native {
            _ = rt.renderFrame(at: 0.5)
            let midway = rt.renderFrame(at: 0.575).instances.filter { $0.params.y == KIND_GLYPH && $0.fill.w > 0 }
            let source = try #require(midway.first { $0.rect.y < 40 })
            let destination = try #require(midway.first { $0.rect.y > 140 })
            let final = rt.renderFrame(at: 0.8)
            let settled = try #require(final.instances.first { $0.params.y == KIND_GLYPH && $0.rect.y > 140 })
            #expect(source.fade == .zero)
            #expect(unpackFade(destination.fade).width.y == 12)
            #expect(destination.fade == settled.fade)
            #expect(destination.clip == settled.clip)
        } else {
            _ = rt.frame(at: 0.5)
            let midway = rt.frame(at: 0.575).primitives.filter { $0.kind == .glyph && $0.fill.w > 0 }
            let source = try #require(midway.first { $0.rect.y < 40 })
            let destination = try #require(midway.first { $0.rect.y > 140 })
            let final = rt.frame(at: 0.8)
            let settled = try #require(final.primitives.first { $0.kind == .glyph && $0.rect.y > 140 })
            #expect(source.fade == .zero)
            #expect(destination.fade != .zero)
            #expect(destination.fade == settled.fade)
            #expect(destination.fadeOrigin == settled.fadeOrigin)
            #expect(destination.clip == settled.clip)
        }
    }
}
