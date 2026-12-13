import Testing
@testable import Rune

#if DEBUG && !BaselineTaffy
@Suite("Bounded remount rejection and recovery", .serialized)
struct BoundedRemountRecoveryTests {
    private typealias Config = BoundedRemountParityTests.Config

    private func runtime(_ mode: BoundedRemountParityTests.Mode, reference: Bool = false) -> Runtime<Config> {
        let rt = Runtime(state: Config(mode: mode), viewport: Vec2(400, 280), pixelScale: 1,
                         view: BoundedRemountParityTests().scene)
        rt.retainedLayout.boundary.forceFullSolve = reference
        _ = rt.frame(at: 0)
        for i in 1...40 where rt.isAnimating { _ = rt.frame(at: Double(i) / 120) }
        return rt
    }

    @Test func textEpochChangeDuringSolveRollsBackThenAdmitsCurrentScale() throws {
        let rt = runtime(.inFlow)
        let clock = rt.textSystem
        let old = clock.textEpoch
        let initial = rt.stats
        var calls = 0
        rt.retainedLayout.boundary.beforeValidation = {
            calls += 1
            _ = clock.setLanguage(clock.language == "ja" ? "zh-Hans" : "ja")
        }
        for step in 1...6 where calls == 0 {
            let t = Double(step) / 30 + 0.5
            rt.wheel(WheelEvent(dx: 0, dy: -160), at: Vec2(190, 155), now: t)
            _ = rt.frame(at: t)
        }
        rt.retainedLayout.boundary.beforeValidation = nil
        #expect(calls == 1)
        #expect(clock.textEpoch != old)
        #expect(rt.stats.remountBlockedPostCheck == initial.remountBlockedPostCheck + 1)
        #expect(rt.stats.boundedRemounts == initial.boundedRemounts)
        #expect(rt.stats.layoutCommitKind == "remount_full")
        #expect(rt.retainedLayout.boundary.previous?.textEpoch == clock.textEpoch)
        rt.setViewport(Vec2(400, 280), pixelScale: 1.5)
        _ = rt.frame(at: 0.8)
        #expect(rt.retainedLayout.boundary.previous?.scale == 1.5)
        let resumed = rt.stats.boundedRemounts
        for step in 1...6 {
            let t = Double(step) / 30 + 0.8
            rt.wheel(WheelEvent(dx: 0, dy: -160), at: Vec2(190, 155), now: t)
            _ = rt.frame(at: t)
        }
        #expect(rt.stats.boundedRemounts > resumed)
    }

    @Test func overlayCanReceiveFocusAndClicksAfterRemount() throws {
        let rt = runtime(.emptyOverlay)
        let bounded = rt.stats.boundedRemounts
        for step in 1...8 {
            let t = Double(step) / 60 + 0.5
            rt.wheel(WheelEvent(dx: 0, dy: -130), at: Vec2(190, 155), now: t)
            _ = rt.frame(at: t)
        }
        #expect(rt.stats.boundedRemounts > bounded)
        let r = try #require(rt.element(byKey: "action")?.rect)
        let point = Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        rt.pointerDown(at: point, at: 0.7)
        rt.pointerUp(at: point, at: 0.71)
        _ = rt.frame(at: 0.72)
        #expect(rt.state.counts.clicks == 1)
        rt.update(at: 0.73) { _, tx in tx.focus("composer") }
        _ = rt.frame(at: 0.73)
        #expect(rt.focusedKey == "composer")
        _ = rt.keyDown(KeyEvent(key: .text("!")), at: 0.74)
        _ = rt.frame(at: 0.74)
        #expect(rt.state.editor.text.contains("!"))
    }

    @Test func rowPortalRemountsWithItsOwnerAndClosesCleanly() throws {
        let live = runtime(.portal)
        let full = runtime(.portal, reference: true)
        let pair = [live, full]
        var t = 0.5
        func step(_ dy: Float) throws {
            t += 1 / 120
            for rt in pair {
                if dy != 0 { rt.wheel(WheelEvent(dx: 0, dy: dy), at: Vec2(190, 155), now: t) }
                _ = rt.frame(at: t)
            }
            try #require(live.flatNodes.count == full.flatNodes.count)
            for (a, b) in zip(live.flatNodes, full.flatNodes) {
                if a.path != b.path || a.localRect != b.localRect || a.targetRect != b.targetRect {
                    Issue.record("Divergence at \(a.path) versus \(b.path) after wheel \(dy)")
                    break
                }
            }
            #expect(live.portalRoots.count == full.portalRoots.count)
        }
        for _ in 0..<4 { try step(-110) }
        let before = live.stats
        #expect(before.boundedRemounts > 0)
        let range = try #require(live.virtualLists.values.first?.lastMountedRange)
        let row = range.upperBound - 2
        for rt in pair { rt.update(at: t) { s, _ in s.portalRow = row } }
        try step(0)
        let menu = try #require(live.flatNodes.first(where: { $0.key == "menu" }))
        let overlay = try #require(menu.ancestorIndex)
        #expect(live.flatNodes[overlay].key == "overlay")
        let start = live.stats
        for _ in 0..<8 where live.stats.remounts == start.remounts { try step(-64) }
        #expect(live.stats.remounts > start.remounts)
        #expect(live.flatNodes.contains { $0.key == "menu" })
        #expect(live.stats.boundedRemounts == start.boundedRemounts)
        #expect(live.stats.remountBlockedCrossBoundary > start.remountBlockedCrossBoundary)
        #expect(live.stats.layoutCommitKind == "remount_full")
        for _ in 0..<30 where !live.portalRoots.isEmpty {
            let count = live.stats.boundedRemounts
            try step(-160)
            #expect(live.stats.boundedRemounts == count)
        }
        #expect(live.portalRoots.isEmpty)
        for _ in 0..<30 where live.portalRoots.isEmpty { try step(160) }
        #expect(!live.portalRoots.isEmpty)
        for rt in pair { rt.update(at: t) { s, _ in s.portalRow = nil } }
        try step(0)
        let closed = live.stats
        #expect(live.portalRoots.isEmpty)
        for _ in 0..<6 { try step(-160) }
        #expect(live.stats.boundedRemounts > closed.boundedRemounts)
        #expect(live.stats.remountBoundaryBlockedTotal == closed.remountBoundaryBlockedTotal)
    }
}
#endif
