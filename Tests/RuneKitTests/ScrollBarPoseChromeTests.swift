import Testing
@testable import Rune
@testable import RuneKit
import RuneMotion

@MainActor
@Suite("Retained native scrollbar gestures")
struct ScrollBarPoseChromeTests {
    private let target = SIMD2<UInt32>(280, 200)
    private let native = KitScrollBarStyle.native(thumb: .white, thumbHover: .black).inside().devicePixels()

    private final class Probe {
        var visits = 0
        var reports: [ScrollPos] = []
    }

    private func list(_ style: KitScrollBarStyle, rtl: Bool = false, retain: Bool = true,
                      observe: Bool = false, dpi: Float = 1) -> Runtime<Probe> {
        let runtime = Runtime(state: Probe(), viewport: Vec2(280, 200), pixelScale: dpi) { probe, _ in
            probe.visits += 1
            let rows: [El<Probe>] = (0..<28).map { i in
                let fill = i % 2 == 0 ? Color(r: 0.1, g: 0.4, b: 0.7) : Color(r: 0.8, g: 0.4, b: 0.1)
                return row().key("row-\(i)").wFull().h(28).bg(fill)
                    .child(text("Block #\(i)").color(.white).grow(1))
                    .child(el().size(20, 20).key("edge-\(i)").onPress { _, tx in tx.liveOnly() })
            }
            var box: El<Probe> = col().key("document").absolute(x: 20, y: 20).size(240, 160)
                .bg(Color(r: 0.2, g: 0.2, b: 0.25)).border(2, .black).p(6)
                .scroll(stickBottom: false).child(col().wFull().gap(4).children(rows))
            if observe { box = box.onScrollOffset { probe.reports.append($0) } }
            if retain {
                let scroll = ScrollConfig.vertical(.vertical(0, 2_400), initialY: 0)
                box = box.retainedLayer(RetainedLayerSpec(id: 1).withScroll(scroll))
            }
            return el().sizeFull().dir(rtl ? .rtl : .ltr).child(box.scrollBarStyled(style))
        }
        runtime.checkLiveOnly(false)
        _ = runtime.renderFrame(at: 0)
        return runtime
    }

    private func reveal(_ rt: Runtime<Probe>) {
        rt.pointerMove(to: Vec2(120, 100), at: 1.0 / 60)
        _ = rt.renderFrame(at: 1.0 / 60)
    }

    private func wheel(_ rt: Runtime<Probe>, _ dy: Float, began: Bool) {
        rt.wheelEvent(WheelEvent(dy: dy, precise: true, notch: false, phase: began ? .began : .changed,
                                  x: 120, y: 100), now: 1.0 / 60)
    }

    @Test(arguments: [false, true], [false, true])
    func projectedThumbAndPressTargetMatchOrdinaryScroll(rtl: Bool, thumbOnly: Bool) throws {
        let style = native.thumbOnly(thumbOnly)
        let posed = list(style, rtl: rtl), plain = list(style, rtl: rtl, retain: false)
        reveal(posed)
        reveal(plain)
        let initial = try #require(posed.element(byKey: "thumb")?.rect)
        #expect(initial[3] > 10)
        let plan = try posed.presentArmPoseHeadless(target)
        #expect(plan.chromeCount == 1)
        let visits = posed.state.visits
        for delta: Float in [-110, -130] {
            wheel(posed, delta, began: delta == -110)
            let result = try posed.presentStepPoseHeadless(target)
            #expect(result.chromeCount == 1)
            wheel(plain, delta, began: delta == -110)
            _ = plain.renderFrame(at: 1.0 / 60)
        }
        #expect(posed.state.visits == visits)
        let moved = try #require(posed.element(byKey: "thumb")?.rect)
        let reference = try #require(plain.element(byKey: "thumb")?.rect)
        for i in 0..<4 { #expect(abs(moved[i] - reference[i]) < 0.05) }
        #expect(moved[1] > initial[1] + 20)
        let grab = Vec2(moved[0] + moved[2] * 0.5, moved[1] + moved[3] * 0.5)
        let end = Vec2(grab.x, grab.y + 28)
        for rt in [posed, plain] {
            rt.pointerMove(to: grab, at: 0.02)
            rt.pointerDown(at: grab, at: 0.02)
            _ = rt.renderFrame(at: 0.02)
            #expect(abs(rt.scrollOffset64(forKey: "document").y - 240) < 0.5)
            rt.pointerMove(to: end, at: 0.03)
            _ = rt.renderFrame(at: 0.03)
            rt.pointerUp(at: end, at: 0.04)
            _ = rt.renderFrame(at: 0.04)
        }
        let offset = posed.scrollOffset64(forKey: "document").y
        #expect(offset > 300)
        #expect(abs(offset - plain.scrollOffset64(forKey: "document").y) < 0.05)
    }

    @Test func ineligibleStylesAndUserObserversKeepFullScrollHandling() {
        #expect(native.isCertifiedVerticalNative)
        let hidden = list(native)
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try hidden.presentArmPoseHeadless(target) }
        #expect(native.hoverTarget().isCertifiedVerticalNative)
        let untargeted = list(native.hoverTarget())
        reveal(untargeted)
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try untargeted.presentArmPoseHeadless(target) }
        for style in [native.track(.white), native.trackInsets(start: 1, end: 2),
                      native.thumbKey("custom-thumb"), KitScrollBarStyle.neutral(dark: true)] {
            #expect(!style.isCertifiedVerticalNative)
            let rt = list(style)
            reveal(rt)
            #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(target) }
        }
        let observed = list(native.alwaysVisible(), observe: true)
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try observed.presentArmPoseHeadless(target) }
        wheel(observed, -44, began: true)
        _ = observed.renderFrame(at: 0.02)
        #expect(observed.state.reports.last?.offset.y == 44)
        #expect(observed.state.reports.last?.source == .direct)
    }

    @Test(arguments: [0, 1, 2])
    func scrollViewCertifiesOnlyAfterSettlingAndPreservesTheFadeDeadline(mode: Int) throws {
        let size = SIMD2<UInt32>(280, 220)
        let targeted = mode > 0
        let style = KitScrollBarStyle.scrollView(.neutral(dark: true)).hoverTarget(targeted)
        #expect(style.isCertifiedVerticalNative)
        let rt = Runtime(state: Probe(), viewport: Vec2(280, 220), pixelScale: 1) { probe, _ in
            probe.visits += 1
            let rows: [El<Probe>] = (0..<32).map { i in
                el().key("band-\(i)").wFull().h(28).bg(i.isMultiple(of: 2) ? .white : .black)
            }
            let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 960), initialY: 0))
            let scroll: El<Probe> = col().key("timeline").sizeFull().scrollY().children(rows).retainedLayer(spec)
            let wrapper = mode == 2 ? style.fillViewport(scroll) : scroll.scrollBarStyled(style)
            var pane: El<Probe> = col().key("pane").absolute(x: 20, y: 20).size(220, 160).bg(.black).child(wrapper)
            if targeted { pane = pane.scrollBarHover("timeline") }
            return el().sizeFull().bg(.black).child(pane)
        }
        rt.checkLiveOnly(false)
        func tick(_ elapsed: Double = 1.0 / 60) {
            _ = rt.renderFrame(at: rt.currentTime + elapsed)
        }
        func opacity() -> Float { rt.element(byKey: "scroll-bar")?.opacity ?? -1 }
        tick(0)
        tick()
        #expect(opacity() == 0)
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
        rt.pointerMove(to: Vec2(100, 100), at: rt.currentTime)
        tick()
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
        for _ in 0..<24 { tick() }
        #expect(opacity() > 0.999)
        let plan = try rt.presentArmPoseHeadless(size)
        #expect(plan.chromeCount == 1)
        let thumb0 = try #require(rt.element(byKey: "thumb")?.rect)
        let visits = rt.state.visits
        rt.wheelEvent(WheelEvent(dy: -90, precise: true, notch: false, phase: .began, x: 100, y: 100),
                      now: rt.currentTime)
        _ = try rt.presentStepPoseHeadless(size)
        rt.wheelEvent(WheelEvent(dy: -110, precise: false, notch: true, x: 100, y: 100), now: rt.currentTime)
        var changed = rt.currentTime
        var top = try #require(rt.element(byKey: "thumb")?.rect[1])
        for _ in 0..<30 {
            // A whole wheel delta during a precise run remains precise.
            // Consume its pending pose even without an active easing curve.
            guard rt.retainedPresentAnimating || rt.presentBridge?.hasPendingPoseWheel() == true else { break }
            let next = try rt.presentStepPoseHeadless(size)
            #expect(next.chromeCount == 1)
            let y = try #require(rt.element(byKey: "thumb")?.rect[1])
            if abs(y - top) > 1e-5 {
                top = y
                changed = rt.currentTime
            }
        }
        #expect(rt.state.visits == visits)
        let thumb1 = try #require(rt.element(byKey: "thumb")?.rect)
        #expect(thumb1[1] > thumb0[1] + 20)
        let hit = rt.elementAtWith(thumb1[0] + thumb1[2] / 2, thumb1[1] + thumb1[3] / 2, pick: Pick().interactive())
        #expect(hit?.key == "press-hover" || hit?.key == "press-strip")
        rt.pointerMove(to: Vec2(5, 5), at: rt.currentTime)
        tick(0.2)
        #expect(opacity() > 0.99)
        let deadline = rt.wakeDeadline()
        let wake = try #require(deadline)
        #expect(abs(wake - (changed + 0.8)) < 0.05)
        for _ in 0..<60 { tick() }
        #expect(opacity() == 0)
    }

    @Test func unrevealedScrollHoldExpiresDirectlyIntoFade() throws {
        let style = KitScrollBarStyle.scrollView(.neutral(dark: true)).hoverTarget()
        let slot = ScrollBarLiveSlot(style: style)
        let driver = NativeBarChromeDriver(slot: slot, style: style, overlay: true)
        let pos = ScrollPos(offset: Vec2(0, 48), max: Vec2(0, 700), viewport: Vec2(240, 160), drawn: Vec2(240, 160))
        driver.onNormalScroll(pos, scrolled: true, instant: false, now: 0)
        driver.commitPoseScroll(pos, slotLocalRect: [0, 10, 12, 32], thumbLocalRect: [0, 0, 4, 32],
                                overlay: true, now: 1)
        #expect(driver.postPoseHoldWake(at: 1.14) == 1.8)
        #expect(!driver.pollExpiredPoseHold(at: 1.19))
        #expect(driver.pollExpiredPoseHold(at: 1.8))
        #expect(slot.liveOpacity.get() == 0)
        #expect(slot.liveHit.get() == 0 && slot.liveHoverHit.get() == 0)
        #expect(driver.postPoseHoldWake(at: 1.8) == nil)
        #expect(!driver.pollExpiredPoseHold(at: 2))
    }

    @Test func postPaintCertificationRefusesMissingThumbBytes() throws {
        let rt = list(native.alwaysVisible())
        let bridge = try #require(rt.presentBridge)
        let index = try #require(rt.flatNodes.firstIndex { $0.key == "document" })
        let node = rt.flatNodes[index]
        let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 2_400), initialY: 0))
        let capture = OpenRetainedCapture(
            nodeIndex: index, rootNode: node.nodeId, spec: spec, baseBounds: .zero,
            baseClip: .zero, provenInterval: .vertical(0, 2_400), fixedViewportBox: true)
        #expect(!rt.retainedScrollChromeBlocksOpen(index))
        #expect(rt.retainedScrollChromeNeedsRetry(capture, bridge: bridge, instances: [],
                                                   geometry: rt.hitGeometryByPath))
    }

    @Test func pulsePlateauPromotesToAQuietHoldAndHiddenStaysHidden() throws {
        let style = KitScrollBarStyle.scrollView(.neutral(dark: true)).hoverTarget()
        let slot = ScrollBarLiveSlot(style: style)
        let driver = NativeBarChromeDriver(slot: slot, style: style, overlay: true)
        var pos = ScrollPos(max: Vec2(0, 700), viewport: Vec2(240, 160), drawn: Vec2(240, 160))
        driver.onNormalScroll(pos, scrolled: false, instant: true, now: 0)
        #expect(driver.snapshotVerticalNative(now: 0)?.visible == false)
        driver.commitPoseScroll(pos, slotLocalRect: [0, 0, 12, 32], thumbLocalRect: [0, 0, 4, 32],
                                overlay: true, now: 0.01)
        #expect(driver.postPoseHoldWake(at: 0.02) == nil)
        pos.offset.y = 48
        driver.onNormalScroll(pos, scrolled: true, instant: false, now: 1)
        guard case let .overlay(.pulsing(until), .idle) = slot.barState else {
            Issue.record("Expected a scroll pulse before the hold")
            return
        }
        let end = until - ScrollBarVisibilityMachine.fadeTail
        let plateau = try #require(driver.snapshotVerticalNative(now: end - 0.01))
        #expect(plateau.visible)
        #expect(driver.snapshotVerticalNative(now: end) == nil)
        let opacity = slot.liveOpacity.source.readSnapshot().seq
        let hit = slot.liveHit.source.readSnapshot().seq
        driver.commitPoseScroll(pos, slotLocalRect: [0, 10, 12, 32],
                                thumbLocalRect: [0, 0, plateau.spec.thumbWidth, 32],
                                overlay: true, now: end - 0.01)
        #expect(slot.liveOpacity.get() == 1 && slot.liveHit.get() == 0.019)
        #expect(slot.hitGate == .ready)
        #expect(slot.liveOpacity.source.readSnapshot().seq == opacity)
        #expect(slot.liveHit.source.readSnapshot().seq == hit)
        #expect(driver.snapshotVerticalNative(now: end)?.visible == true)
        #expect(driver.postPoseHoldWake(at: end) != nil)
    }

    @Test func quietCommitLandsThumbAndHitRectWithoutASecondWake() throws {
        let style = native.thumbOnly().alwaysVisible()
        let slot = ScrollBarLiveSlot(style: style)
        let driver = NativeBarChromeDriver(slot: slot, style: style, overlay: false)
        var position = ScrollPos(max: Vec2(0, 700), viewport: Vec2(240, 160), drawn: Vec2(240, 160))
        driver.onNormalScroll(position, scrolled: false, instant: true, now: 0)
        let snapshot = try #require(driver.snapshotVerticalNative(now: 0))
        #expect(snapshot.visible)
        #expect(snapshot.spec.thumbOnly)
        let revision = slot.liveSlot.source.readSnapshot().seq
        let hitRevision = slot.liveSlotHit.source.readSnapshot().seq
        let thumbRevision = slot.liveThumb.source.readSnapshot().seq
        position.offset = Vec2(0, 150)
        driver.commitPoseScroll(position, slotLocalRect: [0, 28, 8, 42], thumbLocalRect: [2, 0, 4, 42],
                                overlay: false, now: 0.05)
        #expect(slot.liveSlot.source.readSnapshot().seq == revision)
        #expect(slot.liveSlotHit.source.readSnapshot().seq == hitRevision)
        #expect(slot.liveThumb.source.readSnapshot().seq == thumbRevision)
        #expect(slot.liveSlot.get() == MotionRect.fromXYWH(0, 28, 8, 42))
        #expect(slot.liveSlotHit.get() == MotionRect.fromXYWH(0, 0, 8, 42))
        #expect(slot.liveThumb.get() == MotionRect.fromXYWH(2, 0, 4, 42))
        #expect(slot.currentScrollOffset() == Vec2(0, 150))
    }
}
