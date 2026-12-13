import Testing
@testable import RuneMotion

@Suite("Presence blur across animation bursts")
struct PresenceBlurBudgetTests {
    private let burst = 64
    private let blur = Transition.blur(sigma: 2)
    private let box = NodeSpec(.fromXYWH(0, 0, 20, 20))

    @Test(arguments: [1, 8, 9, 64, 100, 256])
    func delayedBurstsKeepTheirOriginalEffects(count: Int) throws {
        let effect = Transition.scale(0.96).combined(with: .opacity).combined(with: blur)
        var scene = Scene()
        for i in 0..<count {
            scene.insertDelayed(NodeId(UInt64(1 + i)), box.transition(effect), .animated, delay: Float(i) * 0.008)
        }
        #expect(scene.activePresenceBlurs() == count)
        _ = scene.frameAt(0)
        for i in 1...count {
            let shown = try #require(scene.presented(NodeId(UInt64(i))))
            #expect(shown.phase == .entering && shown.blur > 1.5)
            #expect(abs(shown.transform.sx - 0.96) < 0.0001)
            #expect(shown.opacity < 0.001)
        }
        let lastMidpoint = Double(count - 1) * 0.008 + 0.05
        _ = scene.frameAt(lastMidpoint)
        #expect((scene.presented(NodeId(UInt64(count)))?.blur ?? 0) > 0.1)
        _ = scene.frameAt(lastMidpoint + 6)
        #expect(scene.activePresenceBlurs() == 0 && scene.presences.count == 0)
    }

    @Test func explicitBlurSurvivesBulkExits() throws {
        var scene = Scene()
        let spec = box.transition(Transition.opacity.combined(with: blur))
        for i in 1...256 { scene.insert(NodeId(UInt64(i)), spec, .initial) }
        scene.set(NodeId(256), Props.BLUR_SCALAR, 3)
        _ = scene.frameAt(0)
        #expect(scene.activePresenceBlurs() == 0)
        for i in 1...256 { scene.remove(NodeId(UInt64(i))) }
        #expect(scene.activePresenceBlurs() == 256)
        _ = scene.frameAt(0.05)
        let transient = (1..<256).filter { (scene.presented(NodeId(UInt64($0)))?.blur ?? 0) > 0 }
        #expect(transient.count == 255)
        let shown = try #require(scene.presented(NodeId(256)))
        #expect(shown.blur >= 3 - 0.0001)
        _ = scene.frameAt(4)
        #expect(scene.activePresenceBlurs() == 0 && scene.presences.count == 0)
    }

    @Test func swapKeepsBothSetsActive() {
        var scene = Scene()
        let spec = box.transition(Transition.opacity.combined(with: blur))
        for i in 1...50 { scene.insert(NodeId(UInt64(i)), spec, .initial) }
        _ = scene.frameAt(0)
        for i in 1...50 {
            scene.remove(NodeId(UInt64(i)))
            scene.insert(NodeId(UInt64(i + 50)), spec, .animated)
        }
        _ = scene.frameAt(0.05)
        for i in 1...100 { #expect((scene.presented(NodeId(UInt64(i)))?.blur ?? 0) > 0) }
        _ = scene.frameAt(5)
        #expect(scene.presences.count == 0)
    }

    @Test func landingAndUnmountFreeSlotsImmediately() {
        var scene = Scene()
        let spec = box.transition(blur)
        for i in 1...burst { scene.insert(NodeId(UInt64(i)), spec, .animated) }
        scene.enterNow(NodeId(1))
        #expect(scene.activePresenceBlurs() == burst - 1)
        scene.unmount(NodeId(2))
        #expect(scene.activePresenceBlurs() == burst - 2)
        for i in 100...102 { scene.insert(NodeId(UInt64(i)), spec, .animated) }
        let blurOnly = Transition(symmetric: .blur(2))
        scene.insert(NodeId(103), box.transition(blurOnly), .animated)
        _ = scene.frameAt(0)
        #expect(scene.activePresenceBlurs() == burst + 2)
        for i in 100...103 {
            #expect((scene.presented(NodeId(UInt64(i)))?.blur ?? 0) > 1.5)
            #expect(scene.phase(NodeId(UInt64(i))) == .entering)
        }
        #expect(scene.presented(NodeId(102))?.opacity == 0)
    }

    @Test func reducedMatchFadesDoNotReadmitBlur() throws {
        var scene = Scene()
        let spec = box.transition(Transition.opacity.combined(with: blur))
        for i in 1...burst { scene.insert(NodeId(UInt64(i)), spec, .animated) }
        scene.setReducedMotion(true)
        for i in 0..<12 {
            let from = NodeId(UInt64(100 + 2 * i))
            let to = NodeId(UInt64(101 + 2 * i))
            scene.insert(from, spec, .initial)
            scene.insert(to, spec, .initial)
            scene.matchGeometry(from, to, LayoutAnim(.snappy(duration: 0.25)))
            #expect(scene.activePresenceBlurs() == 0)
            #expect(scene.phase(to) == .entering)
            let slot = try #require(scene.slot(to))
            #expect(!scene.presence(slot).hasActiveBlur)
        }
    }
}
