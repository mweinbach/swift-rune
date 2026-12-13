// crates/rune/src/runtime/tests/hover_carry_and_flight.rs
import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Hover paint across commits and matched flights")
struct HoverCarryAndFlightTests {
    private let dt = 1.0 / 120

    private enum Mode { case baseline, counter, caption, badge, inert }
    private struct Tile {
        var mode: Mode
        var count = 0
        var caption = false
        var badge = false
        var inert = false
    }

    private func tile(_ mode: Mode) -> Runtime<Tile> {
        Runtime(state: Tile(mode: mode), viewport: Vec2(300, 200)) { s, _ in
            var item: El<Tile> = el().key("tile").size(100, 100).bg(.black)
                .hoverGroup().hoverScale(1.1)
                .child(el().key("light").size(20, 20).bg(.white).groupOpacity(0, 1))
            if s.badge { item = item.child(el().key("badge").size(12, 12).bg(.white)) }
            switch s.mode {
            case .baseline: break
            case .counter: item = item.onHover { $0.count += 1 }
            case .caption: item = item.onHover { $0.caption = true }
            case .badge: item = item.onHoverChange { state, inside, _ in state.badge = inside }
            case .inert: item = item.onHover { $0.inert = true; $0.caption = true }
            }
            var root: El<Tile> = col().size(300, 200).child(item.inert(s.inert))
            if s.caption { root = root.child(el().key("caption").size(100, 20).bg(.white)) }
            return root
        }
    }

    private func paint<S>(_ runtime: Runtime<S>, native: Bool, tick: Int) {
        let time = Double(tick) * dt
        if native { _ = runtime.renderFrame(at: time) }
        else { _ = runtime.frame(at: time) }
    }

    @Test(arguments: [false, true])
    func hoverPaintStartsOnTheSameFrameWithAndWithoutACommit(native: Bool) throws {
        let apps = [tile(.baseline), tile(.counter), tile(.caption), tile(.badge), tile(.inert)]
        for rt in apps {
            paint(rt, native: native, tick: 0)
            rt.pointerMove(to: Vec2(50, 50), at: 0)
        }
        for tick in 1...18 {
            if tick == 10 {
                for rt in apps { rt.pointerMove(to: Vec2(250, 50), at: 9 * dt) }
            }
            for rt in apps { paint(rt, native: native, tick: tick) }
            let base = try #require(apps[0].element(byKey: "tile"))
            let light = try #require(apps[0].element(byKey: "light"))
            if tick == 1 {
                #expect(base.rect[2] > 100.5)
                #expect(light.opacity > 0.99)
                #expect(apps[1].state.count == 1)
                #expect(apps[2].element(byKey: "caption") != nil)
                #expect(apps[3].element(byKey: "badge") != nil)
            }
            for rt in apps[1...3] {
                let item = try #require(rt.element(byKey: "tile"))
                let group = try #require(rt.element(byKey: "light"))
                #expect(abs(item.rect[2] - base.rect[2]) < 1e-4)
                #expect(abs(group.opacity - light.opacity) < 1e-4)
            }
            let rt = apps[4]
            let tile = try #require(rt.element(byKey: "tile"))
            let badge = try #require(rt.element(byKey: "light"))
            let id = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
            #expect(rt.state.inert)
            #expect(abs(tile.rect[2] - 100) < 1e-4 && abs(tile.scale - 1) < 1e-4)
            #expect(badge.opacity < 1e-4 && rt.hoverTarget(id) == 0)
            #expect((rt.scene.store.target(id, Props.HOVER_SCALE) ?? 1) == 1)
        }
        #expect(apps[3].element(byKey: "badge") == nil)
    }

    private func flight(landing: Bool, native: Bool) -> Runtime<Bool> {
        let rt = Runtime(state: true, viewport: Vec2(400, 300)) { open, _ in
            let root: El<Bool> = el().key("root").size(400, 300)
            if open {
                return root.child(el().key("viewer").matched("photo")
                    .absolute(x: landing ? 0 : 250, y: landing ? 0 : 180)
                    .size(landing ? 400 : 150, landing ? 300 : 120).bg(.black))
            }
            return root.child(el().key("tile").matched("photo")
                .absolute(x: 40, y: 40).size(100, 80).bg(.black)
                .hoverGroup().hoverScale(1.05)
                .child(el().key("light").size(16, 16).bg(.white).groupOpacity(0, 1)))
        }
        paint(rt, native: native, tick: 0)
        rt.pointerMove(to: landing ? Vec2(90, 80) : Vec2(180, 130), at: 0)
        paint(rt, native: native, tick: 1)
        paint(rt, native: native, tick: 2)
        rt.update(at: 2 * dt) { s, _ in s = false }
        return rt
    }

    @Test(arguments: [false, true])
    func growsWhileLandingUnderAStationaryPointer(native: Bool) throws {
        let rt = flight(landing: true, native: native)
        var started = false
        var tick = 3
        while tick < 303 {
            paint(rt, native: native, tick: tick)
            let id = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
            if tick < 7 && rt.scene.store.target(id, Props.HOVER_SCALE) == 1.05 { started = true }
            if rt.activeFlightIds.isEmpty { break }
            try #require(!rt.hoverHold.held, "Held on tick \(tick)")
            tick += 1
        }
        #expect(tick > 13 && tick < 303)
        #expect(started)
        let landed = try #require(rt.element(byKey: "tile")?.rect)
        #expect(abs(landed[2] - 105) < 0.5 && abs(landed[3] - 84) < 0.5)
        let light = try #require(rt.element(byKey: "light"))
        #expect(light.opacity > 0.99)
        var width = landed[2]
        for i in 1...30 {
            paint(rt, native: native, tick: tick + i)
            let rect = try #require(rt.element(byKey: "tile")?.rect)
            #expect(abs(rect[2] - width) < 0.5)
            width = rect[2]
        }
    }

    @Test(arguments: [false, true])
    func doesNotLightWhenOnlyCrossingAStationaryPointer(native: Bool) throws {
        let rt = flight(landing: false, native: native)
        var crossedWithHold = false
        for tick in 3..<303 {
            paint(rt, native: native, tick: tick)
            let id = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
            let rect = try #require(rt.element(byKey: "tile")?.rect)
            if rect[0] <= 180, 180 < rect[0] + rect[2], rect[1] <= 130, 130 < rect[1] + rect[3],
               rt.hoverHold.held { crossedWithHold = true }
            try #require((rt.scene.store.target(id, Props.HOVER_SCALE) ?? 1) == 1)
            if rt.activeFlightIds.isEmpty && !rt.isAnimating { break }
        }
        #expect(crossedWithHold)
    }
}
