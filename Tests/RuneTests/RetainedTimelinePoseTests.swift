import Testing
@testable import Rune
import RuneMotion

@MainActor
@Suite("Timeline pose thresholds and wheel glides")
struct RetainedTimelinePoseTests {
    private final class State {
        var views = 0
        var bottom: [Bool] = []
        var near: [Bool] = []
        var far: [Bool] = []
        let row = Live<SIMD4<Float>>(.zero)
    }

    private let size = SIMD2<UInt32>(240, 190)

    private func list(_ count: Int, pinned: Bool = false, thresholds: Bool = false,
                      virtual: Bool = true, drawn: Bool = false, fullGesture: Bool = false,
                      nearTop: Float = 80, scale: Float = 1) -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(240, 190), pixelScale: scale) { state, _ in
            state.views += 1
            let make: (State, Int) -> El<State> = { state, i in
                let item: El<State> = el().key("item-\(i)").size(180, 30).bg(i.isMultiple(of: 2) ? .white : .black)
                if !virtual { return item }
                if drawn { return i == 1 ? item.drawnRectInto(state.row) : item }
                return item.child(text("Message #\(i)").font(TextStyle(size: 13)))
            }
            let rows: El<State> = virtual
                ? col().key("rows").wFull().growth().virtualRows(count, 30, key: { _, i in "item-\(i)" }, build: make)
                : col().key("rows").wFull().children((0..<count).map { make(state, $0) })
            // Leave enough margin for a full 70 pt gesture. The default
            // 1.75-screen refill edge on a 150 pt list allows only 37.5 pt.
            let mounted = fullGesture ? rows.virtualOverscan(2, 0.5) : rows
            let scroll = ScrollConfig.vertical(.vertical(0, virtual ? 0 : Float(count * 30)), initialY: 0)
            var viewport: El<State> = col().key("chat").absolute(x: 10, y: 10).size(200, 150)
                .scroll(stickBottom: pinned).child(mounted)
            if thresholds || pinned {
                viewport = viewport.onAtBottomIf { st, value in st.bottom.append(value); return false }
            }
            if thresholds {
                viewport = viewport
                    .onNearTopIf(nearTop) { st, value in st.near.append(value); return false }
                    .onScrollTailGapIf(100) { st, value in st.far.append(value); return false }
            }
            return el().sizeFull().bg(.black).child(viewport.retainedLayer(RetainedLayerSpec(id: 7).withScroll(scroll)))
        }
        rt.checkLiveOnly(false)
        _ = rt.renderFrame(at: 0)
        if fullGesture {
            rt.settleAll()
            tick(rt)
        }
        settle(rt)
        return rt
    }

    private func tick(_ rt: Runtime<State>) {
        _ = rt.renderFrame(at: rt.currentTime + 1.0 / 120)
    }

    private func settle(_ rt: Runtime<State>) {
        for _ in 0..<16 { tick(rt) }
    }

    private func wheel(_ rt: Runtime<State>, _ dy: Float, began: Bool = false, notch: Bool = false) {
        rt.wheelEvent(WheelEvent(dy: dy, precise: !notch, notch: notch, phase: began ? .began : .changed,
                                 x: 100, y: 80), now: rt.currentTime)
    }

    @Test(arguments: [true, false])
    func movingOverlayBoundaryUsesResolvedNode(_ usesMovingBoundary: Bool) throws {
        let rt = Runtime(state: State(), viewport: Vec2(240, 190), pixelScale: 1) { _, _ in
            let trigger: El<State> = el().key("outside").size(48, 22).bg(.black)
            let overlay: El<State> = el().key("popup").size(32, 16)
                .child(el().key("duplicate").size(8, 8))
                .anchored("outside", side: .bottom)
                .anchoredIn(usesMovingBoundary ? "duplicate" : "outside")
            let spec = RetainedLayerSpec(id: 7).withScroll(.vertical(.vertical(0, 600), initialY: 0))
            let scroll: El<State> = col().key("vp").size(180, 130).scrollY()
                .child(el().key("duplicate").size(180, 500).shrink(0).bg(.white))
                .retainedLayer(spec)
            return col().sizeFull().child(trigger).child(overlay).child(scroll)
        }
        _ = rt.renderFrame(at: 0)
        settle(rt)
        let popup = try #require(rt.flatNodes.first { $0.key == "popup" })
        let index = try #require(rt.anchorPaintOrder.boundaries[popup.nodeId])
        let parent = rt.flatNodes[index].parentIndex.flatMap { rt.flatNodes[$0].key }
        #expect((parent == "vp") == usesMovingBoundary)
        if usesMovingBoundary {
            #expect(rt.presentLayerContent(7) == nil)
            #expect(rt.presentBridge?.lastFallbackPoses[7] == FallbackPose())
            #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
        } else {
            let content = try #require(rt.presentLayerContent(7))
            #expect(!content.paintedCoverage.hasPoseBlockingDescendants)
            _ = try rt.presentArmPoseHeadless(size)
        }
    }

    @Test func detachedTranscriptReusesRowsUntilRepinning() throws {
        let rt = list(80, pinned: true)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        #expect(rt.state.bottom == [true])
        #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
        wheel(rt, 120, began: true)
        settle(rt)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        #expect(rt.state.bottom == [true, false])
        let window = try #require(rt.presentLayerContent(7)?.virtualWindow)
        #expect(window.offsetMaxPt == window.scrollMaxYPt - 1)
        #expect(!window.offsetMaxInclusive)
        _ = try rt.presentArmPoseHeadless(size)
        let visits = rt.state.views
        for dy: Float in [-30, -40, 25] {
            wheel(rt, dy)
            _ = try rt.presentStepPoseHeadless(size)
        }
        #expect(rt.state.views == visits)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        wheel(rt, -200)
        #expect(rt.presentBridge?.wantsLazyPoseArm == true)
        #expect(rt.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage) > 0)
        settle(rt)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        #expect(rt.state.bottom == [true, false, true])
    }

    @Test func virtualThresholdsLimitTheWindowWithoutRebuildingTheView() throws {
        let rt = list(20, thresholds: true, fullGesture: true)
        #expect(rt.state.near == [true])
        #expect(rt.state.far == [true])
        #expect(rt.state.bottom == [false])
        let visits = rt.state.views
        let first = try #require(rt.presentLayerContent(7)?.virtualWindow)
        #expect(first.offsetMaxPt == 80 && !first.offsetMaxInclusive)
        _ = try rt.presentArmPoseHeadless(size)
        for _ in 0..<2 {
            wheel(rt, -35)
            _ = try rt.presentStepPoseHeadless(size)
        }
        #expect(rt.state.near == [true])
        wheel(rt, -25)
        #expect(rt.presentBridge?.wantsLazyPoseArm == true)
        tick(rt)
        tick(rt)
        #expect(rt.state.near == [true, false])
        let second = try #require(rt.presentLayerContent(7)?.virtualWindow)
        #expect(second.offsetMinPt == 80 && second.offsetMinInclusive)
        #expect(abs(second.offsetMaxPt - 350) < 1e-6 && !second.offsetMaxInclusive)
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, -65)
        _ = try rt.presentStepPoseHeadless(size)
        #expect(rt.state.far == [true])
        wheel(rt, -200)
        settle(rt)
        #expect(rt.state.far == [true, false])
        #expect(rt.state.bottom == [false])
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, -40)
        _ = try rt.presentStepPoseHeadless(size)
        #expect(rt.state.bottom == [false])
        wheel(rt, -60)
        settle(rt)
        #expect(rt.state.bottom == [false, true])
        #expect(rt.state.views == visits)
    }

    @Test(arguments: [WheelCurve.fastStart, .chromium])
    func stackedNotchesCommitSmoothSamplesUntilLanding(curve: WheelCurve) throws {
        let rt = list(120, drawn: true, fullGesture: true)
        rt.setWheelCurve(curve)
        let row = rt.state.row.get()
        _ = try rt.presentArmPoseHeadless(size)
        let visits = rt.state.views
        wheel(rt, -36, notch: true)
        #expect(rt.retainedPresentAnimating)
        var steps = 0
        for i in 0..<90 {
            if i == 3 { wheel(rt, -24, notch: true) }
            guard rt.retainedPresentAnimating else { break }
            try rt.canPoseOnlyFrame()
            _ = try rt.presentStepPoseHeadless(size)
            steps += 1
        }
        #expect(steps >= 6)
        #expect(!rt.retainedPresentAnimating)
        #expect(rt.state.views == visits)
        let latest = try #require(rt.presentLatestFrame()?.layer(7))
        #expect(abs(latest.scrollOffset.y - 60) < 0.5)
        #expect(abs(rt.state.row.get().y - (row.y - 60)) < 0.5)
    }

    @Test func defaultVirtualRefillCanPrecedeANearTopCrossing() throws {
        let rt = list(20, thresholds: true)
        let cert = try #require(rt.presentLayerContent(7)?.virtualWindow)
        #expect(cert.mountedEnd == 15)
        #expect(cert.edgePt == 262.5)
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, -35)
        _ = try rt.presentStepPoseHeadless(size)
        wheel(rt, -35)
        #expect(rt.presentBridge?.wantsLazyPoseArm == true)
        #expect(rt.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage) > 0)
        settle(rt)
        #expect(rt.state.near == [true])
        #expect(rt.scrollOffset64(forKey: "chat").y == 70)
    }

    @Test func onlyIndependentTimersVetoAnAdmittedWheel() throws {
        let rt = list(120, drawn: true)
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, -36, notch: true)
        try rt.canPoseOnlyFrame()
        rt.wakeAt(rt.currentTime)
        #expect(throws: PoseRejectReason.unrelatedDirtyOrCommit) { try rt.canPoseOnlyFrame() }
    }

    @Test func roundedOffsetExactlyAtThresholdStillArmsBelowIt() throws {
        let rt = list(20, thresholds: true, virtual: false)
        wheel(rt, -79.999, began: true)
        settle(rt)
        let content = try #require(rt.presentLayerContent(7))
        #expect(content.baseScrollOffset.y == 80)
        #expect(rt.scrollOffset64(forKey: "chat").y < 80)
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, -0.0005)
        _ = try rt.presentStepPoseHeadless(size)
        #expect(rt.state.near == [true])
    }

    @Test(arguments: [Float(1), 1.5, 2, 3])
    func roundedFractionalThresholdKeepsTheLogicalTrack(scale: Float) throws {
        let target = SIMD2<UInt32>(UInt32(240 * scale), UInt32(190 * scale))
        let cut = Float((79.7 * Double(scale) * 64).rounded()) / (scale * 64)
        let margin: Float = 0.003 / scale
        for offset in [cut.nextDown, cut - margin, cut, cut + margin] {
            let rt = list(20, thresholds: true, virtual: false, nearTop: cut, scale: scale)
            wheel(rt, -offset, began: true)
            settle(rt)
            let content = try #require(rt.presentLayerContent(7))
            let sample = try #require(rt.presentLatestFrame()?.layer(7))
            #expect(content.baseScrollOffset.y == cut)
            #expect(sample.scrollOffset.y == offset)
            let expected = offset < cut ? [true] : [true, false]
            #expect(rt.state.near == expected)
            _ = try rt.presentArmPoseHeadless(target)
        }
    }

    @Test func wheelChangesInsideOneFrameReportOnlyThePaintedSide() {
        let rt = list(20, thresholds: true, virtual: false)
        wheel(rt, -86, began: true)
        wheel(rt, 16)
        tick(rt)
        tick(rt)
        #expect(rt.state.near == [true])
        #expect(rt.scrollOffset64(forKey: "chat").y == 70)
    }

    @Test func logicalNotSnappedOffsetsControlArmAndLateAtlasFailureRollsBack() throws {
        let rt = list(20, thresholds: true, virtual: false)
        wheel(rt, -79.7, began: true)
        settle(rt)
        let content = try #require(rt.presentLayerContent(7))
        #expect(content.virtualWindow == nil)
        // Child geometry uses the 1/64-device-pixel grid at this scale.
        #expect(content.baseScrollOffset.y == 79.703125)
        #expect(content.paintedCoverage.thresholdBounds.maxPt == 80)
        #expect(!content.paintedCoverage.thresholdBounds.maxInclusive)
        _ = try rt.presentArmPoseHeadless(size)
        let visits = rt.state.views
        wheel(rt, -0.2)
        _ = try rt.presentStepPoseHeadless(size)
        #expect(rt.state.near == [true])
        wheel(rt, -0.3)
        #expect(rt.presentBridge?.wantsLazyPoseArm == true)
        tick(rt)
        #expect(rt.hasPendingInput && rt.isStale)
        let waiting = rt.wantsPendingPoseArm
        #expect(!waiting)
        let revision = rt.presentBridge?.baseStreamRev
        tick(rt)
        #expect(rt.state.near == [true, false])
        #expect(rt.state.views == visits)
        #expect(rt.presentBridge?.baseStreamRev == revision)
        let ready = rt.wantsPendingPoseArm
        #expect(ready)
        _ = try rt.presentArmPoseHeadless(size)
        // Whole deltas arriving during a precise run keep their precise
        // classification. Begin a fresh run before testing mouse easing.
        _ = rt.renderFrame(at: rt.currentTime + 0.6)
        settle(rt)
        rt.setWheelCurve(.fastStart)
        _ = try rt.presentArmPoseHeadless(size)
        wheel(rt, 24, notch: true)
        #expect(throws: PoseRejectReason.outsidePaintedCoverage) { try rt.canPoseOnlyFrame() }
        let count = rt.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage)
        rt.recordPoseGateRejection(wheelOnly: false, otherInput: false, runtimePose: .outsidePaintedCoverage,
                                   resizeOrMoving: false, compOrSRGB: false)
        #expect(rt.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage) == count + 1)
        #expect(rt.presentBridge?.wantsLazyPoseArm == true)
        settle(rt)
        _ = try rt.presentArmPoseHeadless(size)
        let before = try #require(rt.presentLatestFrame()?.layer(7)?.scrollOffset.y)
        wheel(rt, 12, notch: true)
        let now = rt.currentTime, authoritative = rt.scrollOffset64(forKey: "chat")
        let curves = rt.wheelCurvesY
        let atlasRejects = rt.presentPoseTelemetry().rejectionCount(.atlasOrBindingChanged)
        #expect(throws: PoseRejectReason.atlasOrBindingChanged) {
            try rt.stepRetainedPoseOnly(size, atlasEpoch: 999, bindingEpoch: 1)
        }
        #expect(rt.presentPoseTelemetry().rejectionCount(.atlasOrBindingChanged) == atlasRejects + 1)
        let after = try #require(rt.presentLatestFrame()?.layer(7)?.scrollOffset.y)
        #expect(abs(after - before) <= 1e-5)
        #expect(authoritative == rt.scrollOffset64(forKey: "chat"))
        #expect(curves == rt.wheelCurvesY)
        #expect(rt.currentTime == now)
    }
}

extension RetainedTimelinePoseTests {
    @Test func contentLocalRoundedAndFadeClipsMoveWhileOuterFadesReject() throws {
        for inset: Float in [0, 12] {
            let rt = Runtime(state: State(), viewport: Vec2(240, 190), pixelScale: 1) { _, _ in
                let cards: [El<State>] = (0..<18).map { i in
                    row().key("card-\(i)").size(180, 36).px(inset).bg(.black).rounded(8).clipRounded(8)
                        .child(text("Enough words to require horizontal fade on card \(i)").font(TextStyle(size: 12))
                            .color(.white).w(150).truncateFade())
                }
                let spec = RetainedLayerSpec(id: 4).withScroll(.vertical(.vertical(0, 700), initialY: 0))
                return el().sizeFull().bg(.black).child(col().key("cards").absolute(x: 10, y: 10)
                    .size(200, 150).scrollY().gap(4).children(cards).retainedLayer(spec))
            }
            _ = rt.renderFrame(at: 0)
            settle(rt)
            // Truncation on the rounded edge requires an isolated mask to
            // keep the corner centers fixed. An inset label needs only its
            // own horizontal ramp, which the presenter can translate.
            if inset == 0 {
                #expect(rt.presentLayerContent(4) == nil)
                #expect(rt.presentBridge?.lastFallbackPoses[4] == FallbackPose())
                #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
                let frame = rt.renderFrame(at: 0.5)
                #expect(frame.instances.contains { $0.fade != .zero })
                #expect(frame.instances.contains { $0.primitiveKind == .layer })
                continue
            }
            let content = try #require(rt.presentLayerContent(4))
            #expect(content.instances.contains { $0.fade != .zero })
            #expect(content.paintedCoverage.clipProvenance == .provenFixedRect)
            #expect(!content.paintedCoverage.hasInnerLayersOrEffects)
            #expect(content.instances.contains { $0.fade.y != 0 })
            _ = try rt.presentArmPoseHeadless(size)
            wheel(rt, -48)
            _ = try rt.presentStepPoseHeadless(size)
        }
        for outer in [false, true] {
            let host = Runtime(state: State(), viewport: Vec2(240, 190), pixelScale: 1) { _, _ in
                let spec = RetainedLayerSpec(id: 5).withScroll(.vertical(.vertical(0, 600), initialY: 0))
                var scroll: El<State> = col().size(200, 150).scrollY().child(el().size(180, 500).bg(.white))
                if !outer { scroll = scroll.scrollFade(.strength(20)) }
                let view = scroll.retainedLayer(spec)
                return el().sizeFull().bg(.black).child(
                    outer ? el().size(220, 170).clipFade(top: 16, bottom: 16).child(view) : view)
            }
            _ = host.renderFrame(at: 0)
            #expect(host.presentLayerContent(5) == nil)
        }
    }
}

extension RetainedTimelinePoseTests {
    @Test func drawnViewportIsFixedAndRowsTrackOnlyUnsubscribedMotion() throws {
        let viewport = Live<SIMD4<Float>>(.zero), other = Live<MotionRect>(.fromXYWH(0, 0, 0, 0))
        let rt = Runtime(state: State(), viewport: Vec2(240, 190), pixelScale: 1) { state, _ in
            state.views += 1
            let rows: [El<State>] = (0..<20).map { i in
                let row: El<State> = el().key("d-\(i)").size(180, 32).bg(i.isMultiple(of: 2) ? .black : .white)
                if i == 2 { return row.drawnRectInto(state.row) }
                if i == 5 { return row.drawnRectInto(other) }
                return row
            }
            let spec = RetainedLayerSpec(id: 3).withScroll(.vertical(.vertical(0, 640), initialY: 0))
            return el().sizeFull().bg(.black).child(col().key("drawn").absolute(x: 15, y: 20)
                .size(180, 160).scrollY().drawnRectInto(viewport).children(rows).retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        settle(rt)
        #expect(viewport.get() == [15, 20, 180, 160])
        #expect(rt.state.row.get() == [15, 84, 180, 32])
        #expect(other.get() == .fromXYWH(15, 180, 180, 32))

        let paint = try #require(rt.retainedPaint)
        let bytes = rt.paintStorageBytes
        #expect(paint.drawnRectEntries.count == 2)
        #expect(paint.drawnRectGroups.map(\.entries) == [0..<2])
        paint.drawnRectGroups.reserveCapacity(500)
        paint.drawnRectEntries.reserveCapacity(1_000)
        let excess = rt.paintStorageBytes - bytes
        #expect(excess > 10_000)
        paint.trimUnused()
        #expect(rt.paintStorageBytes <= bytes)
        #expect(paint.drawnRectGroups.map(\.entries) == [0..<2])
        _ = try rt.presentArmPoseHeadless(size)
        let visits = rt.state.views
        let positions: [(Float, Float)] = [(40, -40), (105, -65), (75, 30)]
        for (offset, dy) in positions {
            wheel(rt, dy)
            _ = try rt.presentStepPoseHeadless(size)
            #expect(!rt.livePending)
            #expect(viewport.get() == [15, 20, 180, 160])
            #expect(rt.state.row.get() == [15, 84 - offset, 180, 32])
            #expect(other.get() == .fromXYWH(15, 180 - offset, 180, 32))
        }
        #expect(rt.state.views == visits)
        let wake = LiveWake {}
        let subscription = rt.state.row.subscribe(wake)
        withExtendedLifetime((wake, subscription)) {
            #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.canPoseOnlyFrame() }
            #expect(throws: PoseRejectReason.unsupportedSubtree) { try rt.presentArmPoseHeadless(size) }
        }
    }
}

extension RetainedTimelinePoseTests {
    @Test func hiddenDrawnRectStaysZeroAndFractionalScaleUsesTheDrawnPose() throws {
        let hidden = Live<SIMD4<Float>>(.zero)
        let rt = Runtime(state: State(), viewport: Vec2(220, 180), pixelScale: 1.5) { state, _ in
            let spec = RetainedLayerSpec(id: 12).withScroll(.vertical(.vertical(0, 500), initialY: 0))
            return el().sizeFull().bg(.black).child(
                col().key("host").absolute(x: 10, y: 12).size(180, 140).scrollY()
                    .child(el().key("visible").size(160, 30).bg(.white).drawnRectInto(state.row))
                    .child(el().key("hidden").size(160, 30).hidden(true).drawnRectInto(hidden))
                    .child(el().size(160, 360).bg(.white)).retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        settle(rt)
        let visible = rt.state.row.get()
        #expect(hidden.get() == .zero)
        let pixels = SIMD2<UInt32>(330, 270)
        _ = try rt.presentArmPoseHeadless(pixels)
        wheel(rt, -20.3)
        _ = try rt.presentStepPoseHeadless(pixels)
        let shifted = visible.y + Float(-20.3 * 1.5).rounded() / 1.5
        #expect(hidden.get() == .zero)
        #expect(abs(rt.state.row.get().y - shifted) <= 1e-4)
        rt.reconcileRetiredPoseFrame()
        #expect(hidden.get() == .zero)
        // Reconciliation repaints from the scene's 1/64 device-pixel
        // grid. Only the submitted pose used an integer-pixel projection.
        let landed = visible.y - Float(20.3 * 1.5 * 64).rounded() / (1.5 * 64)
        let rect = try #require(rt.element(byKey: "visible")?.rect)
        #expect(abs(rect[1] - landed) <= 1e-4)
        #expect(abs(rt.state.row.get().y - landed) <= 1e-4)
        let id = try #require(rt.flatNodes.first { $0.key == "visible" }?.nodeId)
        let pose = try #require(rt.lastFrameOutput?.nodes.first { $0.id == id })
        let stored = rt.lastFrameOutput?.poseIndex[id]
        #expect(stored == pose)
    }

    @Test func translucentRoundCardStraddlingTheViewportKeepsBalancedScopes() throws {
        func image(_ retain: Bool) throws -> [UInt8] {
            let rt = Runtime(state: State(), viewport: Vec2(220, 160), pixelScale: 1) { _, _ in
                let cards: [El<State>] = (0..<8).map { i in
                    el().key("card-\(i)").size(160, 44).bg(Color(r: 0.2, g: 0.4, b: 0.7))
                        .rounded(8).clipRounded(8).opacity(0.5)
                        .child(el().size(120, 24).bg(.white))
                }
                let spec = RetainedLayerSpec(id: 13).withScroll(.vertical(.vertical(0, 450), initialY: 0))
                let scroll: El<State> = col().key("scroll").absolute(x: 20, y: 20).size(180, 120)
                    .scrollY().gap(6).children(cards)
                return el().sizeFull().bg(.black).child(retain ? scroll.retainedLayer(spec) : scroll)
            }
            _ = rt.renderFrame(at: 0)
            settle(rt)
            wheel(rt, -14)
            settle(rt)
            let frame = rt.renderFrame(at: rt.currentTime)
            if retain {
                // The isolated opacity groups prevent direct posing. Preserve
                // them in the base stream with an identity fallback.
                #expect(rt.presentLayerContent(13) == nil)
                #expect(rt.presentBridge?.lastFallbackPoses[13] == FallbackPose())
                #expect(!rt.presentDrainFeedback().contains(.layerFallback(.init(layer: 13, reason: .stickyOverlap))))
            }
            var depth = 0
            for instance in frame.instances {
                switch instance.primitiveKind {
                case .layer: depth += 1
                case .layerEnd: depth -= 1
                default: continue
                }
                #expect(depth >= 0)
            }
            #expect(depth == 0)
            #if canImport(CRuneOffscreenGL) || canImport(Metal)
            let pixels = try OffscreenGPURenderer().renderOffscreen(frame).rgba
            try #require(pixels.count == 220 * 160 * 4)
            #expect(stride(from: 0, to: pixels.count, by: 4).contains { pixels[$0] > 0 })
            return pixels
            #else
            return []
            #endif
        }
        let actual = try image(true), plain = try image(false)
        #expect(actual.count == plain.count)
        let worst = zip(actual, plain).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 1)
    }
}
