import Testing
import RuneMotion
@testable import Rune

@Suite("Rigid scroll targets and direct interruptions")
struct RigidGlideTargetTests {
    private struct Driver {
        var glides = PixelSnap.Glides()
        var time = 0.0
        let id = NodeId(104)

        @discardableResult
        mutating func move(_ y: Float, x: Float = 0, held: Bool = false, target: Float? = nil,
                           direct: Bool = false, moving: Bool? = nil, reflow: Bool = false)
            -> (correction: SIMD2<Float>, gliding: PixelSnap.RigidAxes) {
            glides.beginFrame(t: time, size: .init(800, 600))
            time += 1.0 / 60
            return glides.rigidGlide(id, raw: .init(x, y), movingHint: .init(false, moving ?? held),
                directHint: .init(false, direct), reflowOnly: .init(false, reflow),
                holdCorrection: .init(false, held), targetRaw: (nil, target), wakeDirect: true)
        }
    }

    @Test func reachesTargetPhaseBeforeSettling() {
        var d = Driver()
        #expect(!d.move(-1592.5).gliding.y)
        let first = d.move(-1592.5, held: true, target: -1168.51)
        #expect(first.gliding.y && first.correction.y == 0.5)
        let mid = d.move(-1592, held: true, target: -1168.51)
        #expect(mid.correction.y < 0.5 && mid.correction.y > -0.49)
        let landed = d.move(-1168.51, held: true, target: -1168.51)
        #expect(abs(landed.correction.y + 0.49) < 1e-3)
        #expect(!d.move(-1168.51).gliding.y)
        #expect(!d.glides.isEasing && !d.glides.hasActiveRigid(d.id))
    }

    @Test(arguments: [false, true])
    func retargetAcrossHalfPixel(sameFrame: Bool) {
        var d = Driver()
        d.move(-10.53125)
        #expect(d.move(-10.53125, held: true, target: -10.53125).correction.y == -0.46875)
        if !sameFrame {
            #expect(d.move(-10.53125, held: true, target: -10.5).correction.y == -0.46875)
        }
        let next = d.move(-10.515625, held: true, target: -10.5)
        #expect(next.gliding.y && next.correction.y == 0.5)
        if !sameFrame { #expect(d.move(-10.5, held: true, target: -10.5).correction.y == 0.5) }
        #expect(!d.move(-10.5, reflow: true).gliding.y)
        #expect(!d.glides.isEasing)
    }

    @Test func heldAxisAndDirectAxisLandIndependently() {
        var d = Driver()
        d.move(-2427.5)
        d.move(-1592.5, held: true)
        #expect(d.move(-1380.25, held: true).correction.y == 0.5)
        let stop = d.move(-1167.5, x: 12.35)
        #expect(stop.gliding == .init(true, false))
        #expect(stop.correction == .zero && d.glides.isEasing)
        #expect(d.move(-1167.5, x: 12.35).gliding == .init(true, false))
        d.time += 0.1
        #expect(d.move(-1167.5, x: 12.35).gliding == .init())
        #expect(!d.glides.isEasing && !d.glides.hasActiveRigid(d.id))

        d = Driver()
        d.move(-2427.5)
        d.move(-1592.5, held: true)
        d.move(-1380.25, held: true)
        let off = d.move(-1167.25)
        #expect(off.gliding.y && off.correction.y == 0.5 && d.glides.isEasing)
        d.time += 0.1
        #expect(!d.move(-1167.25).gliding.y)
        d = Driver()
        d.move(-2427)
        #expect(d.move(-1592.25, held: true, target: .nan).correction.y == 0)
        #expect(!d.move(-1167).gliding.y && !d.glides.isEasing)
        #expect(d.move(-1167.5).gliding.y)
        #expect(d.move(-1168).gliding.y)
    }

    @Test(arguments: [false, true])
    func matchingPhaseHandInterruptsHold(direct: Bool) {
        var d = Driver()
        d.move(-2427.5)
        #expect(d.move(-1592.5, held: true).correction.y == 0.5)
        let interrupt = d.move(-1591.5, direct: direct, moving: !direct)
        #expect(interrupt.gliding.y && interrupt.correction.y == 0)
        #expect(d.glides.isEasing == direct)
    }

    @Test func androidIntegerScrollPolicy() {
        for value in ["1", "TRUE", "on", " yes "] { #expect(ScrollPixelSnap.parse(value) == true) }
        for value in ["0", " false ", "Off", "NO"] { #expect(ScrollPixelSnap.parse(value) == false) }
        for value in ["", "auto", "2"] { #expect(ScrollPixelSnap.parse(value) == nil) }
        for scale: Float in [1, 1.5, 2, 2.625, 3, .nan, .infinity] {
            #expect(!ScrollPixelSnap.enabled(scale: scale, android: false, override: nil))
            #expect(ScrollPixelSnap.enabled(scale: scale, android: true, override: nil) == (scale.isFinite && scale >= 2))
        }
        #expect(ScrollPixelSnap.enabled(scale: 1, android: false, override: true))
        #expect(!ScrollPixelSnap.enabled(scale: 3, android: true, override: false))
        var d = Driver()
        d.move(0)
        d.move(1, held: true)
        d.glides.snapRigid(d.id)
        d.glides.restRigid(d.id, raw: SIMD2(0, 10.49))
        #expect(!d.glides.hasActiveOrSnappedRigid(d.id))
        let next = d.move(10.51, moving: true)
        #expect(abs(next.correction.y + 0.4802) < 1e-4)
    }

    @Test func scrollOverrideMovesCardsInIntegerPixels() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 640), pixelScale: 2.625) { _, _ in
            col().key("scroll").size(360, 640).scrollY()
                .children((0..<24).map { el().key("card-\($0)").size(320, 80).bg(.white) })
        }
        rt.slice2State.scrollPixelSnapOverride = true
        rt.setSystemReducedMotion(false)
        func paint(_ frame: Int) -> [Float] {
            rt.renderFrame(at: Double(frame) / 90).instances
                .filter { $0.params.y == KIND_RECT && $0.rect.z > 500 }.map(\.rect.y)
        }
        let initial = try #require(paint(0).first)
        var last = initial
        for frame in 1...6 {
            rt.wheel(WheelEvent(dy: -7.3), at: Vec2(180, 320), now: rt.currentTime)
            let ys = paint(frame)
            #expect(ys.count >= 4 && ys.allSatisfy { $0.rounded() == $0 })
            let first = try #require(ys.first)
            let dy = first - last
            #expect(dy.rounded() == dy)
            last = first
        }
        #expect(last < initial)
    }

    private func runtime(_ before: Float = 500) -> Runtime<Bool> {
        let rt = Runtime(state: true, viewport: Vec2(300, 320), pixelScale: 1.25) { open, _ in
            var fold: El<Bool> = col().key("fold").wFull().foldGlide(Spring(duration: 0.2, bounce: 0))
                .child(row().key("hdr").wFull().h(28).bg(.white).stickyTop(0).child(text("Header").color(.black)))
            if open { fold.pushChild(el().key("body").wFull().h(600)) }
            let stack: El<Bool> = col().key("stack").wFull().growth().children([
                el().key("before").wFull().h(before), fold, el().key("after").wFull().h(40)
            ])
            return col().key("scroll").sizeFull().scrollY(stickBottom: true).child(stack)
        }
        rt.setSystemReducedMotion(false)
        rt.setWheelGlide(false)
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(150, 160), at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func observerlessWheelDoesNotLeaveAStaleHold(detach: Bool) throws {
        let rt = runtime()
        let pos = Vec2(150, 160)
        if detach { rt.wheel(WheelEvent(dy: 20, notch: true), at: pos, now: 0) }
        for i in 1...4 { _ = rt.renderFrame(at: Double(i) / 60) }
        rt.update { open, tx in open = false; tx.keepOnScreen("hdr") }
        _ = rt.renderFrame(at: 5.0 / 60)
        let node = try #require(rt.flatNodes.first { $0.key == "scroll" })
        #expect(rt.wasPinnedToBottom.contains(node.path) == !detach)
        #expect(!rt.slice2State.userHandMoving(node.path))
        let first = rt.scrollRigidMotionY(node)
        #expect(first.driven && first.holdCorrection && first.targetEnd == detach)
        rt.wheel(WheelEvent(dy: 24, notch: true), at: pos, now: rt.currentTime)
        #expect(rt.slice2State.userHandMoving(node.path))
        let after = rt.scrollRigidMotionY(node)
        #expect(!after.holdCorrection && !after.targetEnd)
    }

    @Test func directWheelInterruptsHeldCollapseOnMatchingPixelPhase() throws {
        let rt = runtime(502)
        _ = rt.renderFrame(at: 1.0 / 60)
        rt.update { open, _ in open = false }
        _ = rt.renderFrame(at: 2.0 / 60)
        let node = try #require(rt.flatNodes.first { $0.key == "scroll" })
        #expect(rt.pixelSnapGlides.hasActiveRigid(node.nodeId))
        rt.wheel(WheelEvent(dy: 80), at: Vec2(150, 160), now: rt.currentTime)
        _ = rt.renderFrame(at: 3.0 / 60)
        #expect(!rt.wasPinnedToBottom.contains(node.path))
        #expect(rt.slice2State.userHandMoving(node.path))
        let motion = rt.scrollRigidMotionY(node)
        #expect(!motion.driven && !motion.reflowOnly && !motion.holdCorrection)
        #expect(rt.pixelSnapGlides.hasActiveRigid(node.nodeId))
    }

    @Test func finalGiveDoesNotSuppressTheNextStationaryShift() throws {
        let rt = runtime()
        _ = rt.renderFrame(at: 1.0 / 60)
        rt.update { open, tx in open = false; tx.keepOnScreen("hdr") }
        _ = rt.renderFrame(at: 2.0 / 60)
        let fold = try #require(rt.foldHeaders.first { rt.growthRows[$0.key]?.track.give != nil })
        var frame = try #require(rt.lastFrameOutput)
        rt.growthRows[fold.key]?.track.give = nil
        rt.lowerFoldHold(headerPath: fold.value, delta: 1.2, finished: true)
        let idx = try #require(rt.scrollRequestsState.keeps.firstIndex { $0.hold?.justFinishedGive == true })
        let path = rt.scrollRequestsState.keeps[idx].viewport
        let initial = try #require(rt.snapPhases[path]).currentPhase
        #expect(rt.followKeeps(frameOut: &frame, at: rt.currentTime))
        _ = rt.buildRefScene(frameOut: frame, now: rt.currentTime)
        #expect(rt.scrollRequestsState.keeps[idx].hold?.justFinishedGive == false)
        #expect(initial == rt.snapPhases[path]?.currentPhase)
        rt.scrollRequestsState.keeps[idx].was -= 1.2
        #expect(rt.followKeeps(frameOut: &frame, at: rt.currentTime))
        _ = rt.buildRefScene(frameOut: frame, now: rt.currentTime)
        let final = try #require(rt.snapPhases[path]).currentPhase
        let delta = final - initial
        #expect(abs(delta - delta.rounded()) > 0.25)
    }
}
