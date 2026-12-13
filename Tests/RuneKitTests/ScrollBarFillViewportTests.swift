import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Scrollbar fill viewport")
struct ScrollBarFillViewportTests {
    private struct Layout: Equatable {
        let path: String
        let rect: [UInt32]
        let target: [UInt32]
        let visible: [UInt32]

        init(_ element: ElementInfo) {
            path = element.path
            rect = element.rect.map(\.bitPattern)
            target = element.target.map(\.bitPattern)
            visible = element.visible.map(\.bitPattern)
        }
    }

    @Test func pinnedTimelineMatchesFullLayoutAcrossRemounts() throws {
        func make(_ reference: Bool) -> Runtime<Bool> {
            Runtime(state: reference, viewport: Vec2(400, 300), pixelScale: 1.25) { reference, cx in
                _ = layoutWith("timeline") { Int($0[2] / 8) }
                if reference { _ = cx.layout("timeline") }
                let rows: El<Bool> = col().key("timeline").wFull().growth(.default).virtualRows(
                    count: 300, estimatedRowHeight: 28, key: { _, i in "row-\(i)" }
                ) { _, _ in el().wFull().h(28) }
                let viewport: El<Bool> = col().key("scroll").wFull().grow(1).minH(0).scroll().child(rows)
                let style = KitScrollBarStyle.native(thumb: .black, thumbHover: .white).inside()
                let wrapped = reference ? viewport.scrollBarStyled(style) : style.fillViewport(viewport)
                return col().size(400, 300).child(el().key("header").h(36)).child(wrapped)
            }
        }
        let candidate = make(false)
        let reference = make(true)
        func compare(_ index: Int) throws {
            let actual = candidate.elements().map(Layout.init)
            let expected = reference.elements().map(Layout.init)
            try #require(actual.count == expected.count)
            for (a, b) in zip(actual, expected) where a != b {
                Issue.record("Layout mismatch at step \(index) for \(a.path): \(a) / \(b)")
                return
            }
        }

        var t = 0.0
        func step() {
            _ = candidate.frame(at: t)
            _ = reference.frame(at: t)
            t += 1.0 / 120
        }
        step()
        for _ in 0..<120 where candidate.isAnimating || reference.isAnimating { step() }
        try compare(0)
        for index in 1...16 {
            for rt in [candidate, reference] {
                rt.wheel(WheelEvent(dx: 0, dy: -110), at: Vec2(190, 150), now: t)
            }
            step()
            try compare(index)
        }
        #expect(reference.stats.remounts > 0)
        #expect(reference.stats.boundedRemounts == 0)
        if reference.stats.remountBlockers.crossBoundaryReasons.layoutRead > 0 {
            #expect(candidate.stats.boundedRemounts > 0)
        } else {
            #expect(reference.stats.remountBlockedSizingOrEpoch > 0)
        }
    }

    @Test func nativeGutterReservesThePaddedEdgeAndReceivesPresses() throws {
        func sample(_ fill: Bool) throws -> [Float] {
            let rt = Runtime(state: fill, viewport: Vec2(400, 120)) { fill, _ in
                let style = KitScrollBarStyle.native(thumb: .black, thumbHover: .white).alwaysVisible()
                let viewport: El<Bool> = col().key("scroll").wFull().h(120).scroll()
                    .child(el().key("content").wFull().h(960))
                let wrapped = fill ? style.fillViewport(viewport) : viewport.scrollBarStyled(style)
                return col().size(400, 120).child(wrapped.pr(8))
            }
            func rect(_ key: String) throws -> [Float] {
                try #require(rt.elements().first { $0.key == key }?.rect)
            }
            for i in 0...3 { _ = rt.frame(at: Double(i) / 60) }
            let viewport = try rect("scroll")
            let track = try rect("scroll-bar")
            #expect(viewport[2] == 392)
            #expect(track[0] == 392)
            #expect(track[2] == 8)
            let point = Vec2(396, 90)
            let hit = rt.elementAtWith(point.x, point.y, pick: Pick(interactive: true))
            #expect(hit?.key == "scroll-bar")
            let before = try rect("content")[1]
            rt.pointerMove(to: point, at: 0.06)
            rt.pointerDown(at: point, at: 0.06)
            _ = rt.frame(at: 0.075)
            rt.pointerUp(at: point, at: 0.08)
            for i in 1...20 { _ = rt.frame(at: 0.08 + Double(i) / 60) }
            let after = try rect("content")[1]
            #expect(after < before)
            return viewport + track + [after]
        }
        let pinned = try sample(true)
        let ordinary = try sample(false)
        #expect(pinned == ordinary)
    }
}
