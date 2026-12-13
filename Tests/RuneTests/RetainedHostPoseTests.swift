import Testing
import RuneRef
@testable import Rune

@MainActor
@Suite("Retained scroll, host staging and displayed hit geometry")
struct RetainedHostPoseTests {
    private struct Document {
        var clicks: [Int] = []
        var showPopover = true
        var extraFlag = false
        var populatedMaxY: Float = 800
    }

    private func document(_ scale: Float = 1, coverage: Float = 800) -> Runtime<Document> {
        Runtime(state: Document(populatedMaxY: coverage), viewport: Vec2(320, 240), pixelScale: scale) { state, _ in
            let rows: [El<Document>] = (0..<20).map { index in
                let badge: El<Document> = el().key("badge-\(index)")
                    .absolute(x: 8 + Float(index % 4) * 14, y: 6).size(44, 34)
                    .bg(Color(r: 0.22, g: 0.78, b: 0.44)).child(text("R\(index)").color(.white))
                let color = index % 2 == 0 ? Color(r: 0.82, g: 0.24, b: 0.28) : Color(r: 0.2, g: 0.52, b: 0.88)
                return el().key("row-\(index)").size(200, 36).bg(color).clipX().clipY()
                    .onPress { document, _ in document.clicks.append(index) }.child(badge)
            }
            let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, state.populatedMaxY), initialY: 0))
            let scroll: El<Document> = col().key("scroller").absolute(x: 20, y: 40).size(200, 160)
                .scroll().gap(4).children(rows).retainedLayer(spec)
            var root: El<Document> = el().sizeFull().bg(Color(r: 0.08, g: 0.10, b: 0.14))
                .child(el().key("prefix-bar").absolute(x: 0, y: 0).size(320, 24)
                    .bg(Color(r: 0.16, g: 0.19, b: 0.26)))
                .child(scroll)
            if state.showPopover {
                root = root.child(el().key("suffix-popover").absolute(x: 140, y: 80).size(120, 60)
                    .bg(Color(r: 0.92, g: 0.74, b: 0.20)).onPress { document, _ in document.clicks.append(999) })
            }
            if state.extraFlag {
                root = root.child(el().key("extra").absolute(x: 250, y: 10).size(20, 20)
                    .bg(Color(r: 0.22, g: 0.78, b: 0.44)))
            }
            return root
        }
    }

    private func wheel(_ runtime: Runtime<Document>, _ dy: Float, began: Bool = false, now: Double = 0) {
        runtime.wheelEvent(WheelEvent(dy: dy, precise: true, notch: false, phase: began ? .began : .changed,
                                      x: 80, y: 100), now: now)
    }

    private func click(_ runtime: Runtime<Document>, at point: Vec2) {
        runtime.pointerMove(to: point, at: 0)
        runtime.pointerDown(at: point, at: 0)
        runtime.pointerUp(at: point, at: 0)
        _ = runtime.renderFrame(at: 0)
    }

    @Test func unarmedWheelRequestsAnArmAndBurstEndClearsTheWake() throws {
        let runtime = document()
        _ = runtime.renderFrame(at: 0)
        let bridge = try #require(runtime.presentBridge)
        #expect(!bridge.wantsLazyPoseArm)
        runtime.update(at: 0) { document, _ in document.extraFlag = true }
        _ = runtime.renderFrame(at: 0)
        #expect(!bridge.wantsLazyPoseArm)
        wheel(runtime, -24)
        #expect(bridge.wantsLazyPoseArm)
        #expect(runtime.presentPoseTelemetry().rejectionCount(.noArmedLayer) == 1)
        _ = runtime.renderFrame(at: 0)
        _ = try runtime.presentArmPoseHeadless(SIMD2(320, 240))
        wheel(runtime, -24)
        #expect(bridge.pendingPoseWheel)
        runtime.wheelEnded(now: 0)
        #expect(!bridge.pendingPoseWheel)
    }

    @Test func crossingCoverageReconcilesAtAuthoritativeOffsetWithoutDoubleShift() throws {
        let runtime = document(coverage: 320)
        _ = runtime.renderFrame(at: 0)
        let size = SIMD2<UInt32>(320, 240)
        _ = try runtime.presentArmPoseHeadless(size)
        wheel(runtime, -80)
        let first = try runtime.presentStepPoseHeadless(size)
        #expect(first.projection == SIMD4(0, 80, 0, 0))
        wheel(runtime, -140)
        #expect(runtime.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage) == 1)
        guard case let .reconcile(offset, delta, .outsidePaintedCoverage) = runtime.presentPoseState() else {
            Issue.record("The wheel crossing painted coverage must request reconciliation")
            return
        }
        #expect(offset == Vec2(0, 220))
        #expect(delta == Vec2(0, 140))
        #expect(throws: PoseRejectReason.noArmedLayer) { try runtime.canPoseOnlyFrame() }
        runtime.update(at: 0) { document, _ in document.populatedMaxY = 800 }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.presentPoseState() == .full)
        let resumed = try runtime.presentArmPoseHeadless(size)
        #expect(resumed.projection == .zero)
        #expect(runtime.presentBridge?.contents.first?.baseScrollOffset == Vec2(0, 220))
    }

    @Test func translatedPointerPressUsesDisplayedRowsAndPopoverOccludes() throws {
        let runtime = document()
        _ = runtime.renderFrame(at: 0)
        let size = SIMD2<UInt32>(320, 240)
        _ = try runtime.presentArmPoseHeadless(size)
        wheel(runtime, -80)
        _ = try runtime.presentStepPoseHeadless(size)
        let row = Vec2(60, 56)
        guard case .hit = runtime.presentHitTest(.press(row, eventTimeS: 0)) else {
            Issue.record("Translated row 2 was not hit")
            return
        }
        click(runtime, at: row)
        #expect(runtime.state.clicks == [2])
        _ = try runtime.presentArmPoseHeadless(size)
        let popover = Vec2(160, 100)
        guard case .miss = runtime.presentHitTest(.press(popover, eventTimeS: 0)) else {
            Issue.record("The sibling popover must occlude the retained row")
            return
        }
        click(runtime, at: popover)
        #expect(runtime.state.clicks == [2, 999])
    }

    @Test func unrelatedModelMutationAndFailedSubmissionBothRequireFullFrames() throws {
        let runtime = document()
        _ = runtime.renderFrame(at: 0)
        let size = SIMD2<UInt32>(320, 240)
        _ = try runtime.presentArmPoseHeadless(size)
        wheel(runtime, -40)
        runtime.update(at: 0) { document, _ in document.extraFlag = true }
        #expect(throws: PoseRejectReason.unrelatedDirtyOrCommit) { try runtime.canPoseOnlyFrame() }
        _ = runtime.renderFrame(at: 0)
        _ = try runtime.presentArmPoseHeadless(size)
        wheel(runtime, -24)
        let selected = try runtime.stepRetainedPoseOnly(size, atlasEpoch: 1, bindingEpoch: 1)
        runtime.retireAndReconcileFailedPose(selected.encodedFrameId, reason: .submitFailed)
        #expect(runtime.presentFrameStatus(selected.encodedFrameId) == .discarded)
        #expect(runtime.presentPoseState().pendingPlan == nil)
        #expect(runtime.presentPoseTelemetry().rejectionCount(.submitFailed) == 1)
    }

    @Test func lateHostBlockersDisarmAndPreserveAnActiveGesture() throws {
        let renderer = WebPresentationRenderer()
        renderer.enabled = true
        #expect(renderer.posePreflightBlocker(compositorDrawsOwn: false) == nil)
        for (ready, checking, own, expected) in [
            (false, false, false, PoseRejectReason.surfaceOrDeviceLost),
            (true, true, false, .compositorOrEffectPass),
            (true, false, true, .compositorOrEffectPass)
        ] {
            let runtime = document()
            let frame = runtime.renderFrame(at: 0)
            _ = try runtime.presentArmPoseHeadless(SIMD2(320, 240))
            let bridge = try #require(runtime.presentBridge)
            wheel(runtime, -20)
            #expect(bridge.hasPendingPoseWheel())
            let offset = runtime.scrollOffset64(forKey: "scroller")
            renderer.enabled = ready
            renderer.checkingGPU = checking
            let blocker = renderer.posePreflightBlocker(compositorDrawsOwn: own)
            #expect(blocker == expected)
            #expect(throws: expected) {
                try runtime.tryStepRetainedPoseOnly(renderer, shell: frame, hostBlocker: blocker)
            }
            #expect(bridge.armedPoseLayer == nil)
            #expect(bridge.wantsLazyPoseArm)
            #expect(!bridge.hasPendingPoseWheel())
            #expect(bridge.poseTelemetry.rejectionCount(expected) == 1)
            #expect(runtime.scrollOffset64(forKey: "scroller") == offset)
        }
    }

    @Test func handoffObserversAndHeldDragSelectDistinctRejectionReasons() throws {
        enum Mode { case twoScrollers, parentObserver, childObserver, rowsObserver, caretObserver, snapObserver, offsetObserver }
        func make(_ mode: Mode) -> Runtime<[Bool]> {
            Runtime(state: [Bool](), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
                let count = mode == .childObserver ? 8 : 12
                var a: El<[Bool]> = col().key("retained").absolute(x: 0, y: 0).size(120, 120).scroll()
                var b: El<[Bool]> = col().key("ordinary").absolute(x: 140, y: 0).size(120, 120).scroll()
                for index in 0..<count {
                    var row: El<[Bool]> = el().key("a-\(index)").size(120, 30).bg(.black)
                    if mode == .childObserver && index == 2 {
                        row = row.onVisible { events, visible, _ in events.append(visible) }
                    }
                    if mode == .rowsObserver && index == 2 {
                        row = row.onVisibleRows { _, _ in false }
                    }
                    if mode == .caretObserver && index == 2 {
                        row = row.revealCaretInto(Live<SIMD4<Float>>(.zero))
                    }
                    if mode == .snapObserver && index == 2 {
                        row = row.onScrollSnap { _, _ in }
                    }
                    a = a.child(row)
                    b = b.child(el().key("b-\(index)").size(120, 30).bg(.black))
                }
                if mode == .parentObserver {
                    a = a.onAtBottom { events, bottom in events.append(bottom) }
                } else if mode == .offsetObserver {
                    a = a.onScrollOffset { _ in }
                }
                let spec = RetainedLayerSpec(id: 5).withScroll(.vertical(.vertical(0, Float(count * 30)), initialY: 0))
                var root: El<[Bool]> = el().sizeFull().bg(.white).child(a.retainedLayer(spec))
                if mode == .twoScrollers { root = root.child(b) }
                return root
            }
        }
        let size = SIMD2<UInt32>(300, 200)
        let pair = make(.twoScrollers)
        _ = pair.renderFrame(at: 0)
        _ = try pair.presentArmPoseHeadless(size)
        pair.wheelEvent(WheelEvent(dy: -30, precise: true, notch: false, x: 180, y: 60), now: 0)
        #expect(pair.presentPoseTelemetry().rejectionCount(.scrollChainHandoff) == 1)

        // Changing the observer set between arming and the next wheel
        // invalidates the proof before it can skip a required report.
        let viewport = make(.twoScrollers)
        _ = viewport.renderFrame(at: 0)
        _ = try viewport.presentArmPoseHeadless(size)
        let root = try #require(viewport.flatNodes.firstIndex { $0.el.keyId == "retained" })
        viewport.flatNodes[root].el.handlers.atBottomReport = { events, bottom in
            events.append(bottom)
            return false
        }
        viewport.wheelEvent(WheelEvent(dy: -24, precise: true, notch: false, x: 60, y: 60), now: 0)
        #expect(viewport.presentPoseTelemetry().rejectionCount(.unsupportedSubtree) == 1)

        for mode in [Mode.parentObserver, .childObserver, .rowsObserver, .caretObserver, .snapObserver, .offsetObserver] {
            let observed = make(mode)
            _ = observed.renderFrame(at: 0)
            #expect(throws: PoseRejectReason.unsupportedSubtree) {
                try observed.presentArmPoseHeadless(size)
            }
        }

        let threshold = make(.parentObserver)
        let continuous = make(.offsetObserver)
        for frame in 0..<4 {
            _ = threshold.renderFrame(at: Double(frame) / 60)
            _ = continuous.renderFrame(at: Double(frame) / 60)
        }
        #expect(threshold.state == [false])
        _ = try threshold.presentArmPoseHeadless(size)
        #expect(throws: PoseRejectReason.unsupportedSubtree) {
            try continuous.presentArmPoseHeadless(size)
        }

        let drag = document()
        _ = drag.renderFrame(at: 0)
        _ = try drag.presentArmPoseHeadless(SIMD2(320, 240))
        drag.pointerMove(to: Vec2(60, 60), at: 0)
        drag.pointerDown(at: Vec2(60, 60), at: 0)
        drag.wheelEvent(WheelEvent(dy: -24, precise: true, notch: false, x: 60, y: 60), now: 0)
        #expect(throws: PoseRejectReason.dragOrResizeActive) { try drag.canPoseOnlyFrame() }
        drag.pointerUp(at: Vec2(60, 60), at: 0)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    private func renderer(_ gpu: OffscreenGPURenderer) -> any PoseRenderer {
        #if canImport(Metal)
        gpu.metal
        #else
        gpu.gl
        #endif
    }

    @Test func hostStagingProducesVisibleScrollWithOnlyProjectionWrites() throws {
        for scale: Float in [1, 1.5, 2] {
            let runtime = document(scale)
            let gpu = try OffscreenGPURenderer()
            let driver = renderer(gpu)
            _ = try gpu.frame(runtime, at: 0)
            let bridge = try #require(runtime.presentBridge)
            bridge.requestLazyPoseArm()
            let initial = runtime.retainedHostFrame(driver, at: 0, refreshHz: 60) { runtime.renderFrame(at: 0) }
            let pixels = try gpu.renderOffscreen(initial)
            runtime.submittedWithoutClock()
            try #require(driver.isPoseArmed())
            try #require(bridge.armedPoseLayer != nil)
            let commits = runtime.presentViewCommits()
            let uploads = try #require(gpu.uploadFastPathSnapshot())
            let writes = driver.pose16BWrites()
            let deltas: [Float] = [-24, -24, -24, -32, -28, 16, 20, -40]
            var last = pixels.rgba
            var built = 0
            var advancing = 0
            for (step, dy) in deltas.enumerated() {
                let now = Double(step) / 60
                wheel(runtime, dy, began: step == 0, now: now)
                try runtime.canPoseOnlyFrame()
                let frame = runtime.retainedHostFrame(driver, at: now, refreshHz: 60) {
                    built += 1
                    return runtime.renderFrame(at: now)
                }
                let plan = try #require(runtime.presentPoseState().pendingPlan)
                #expect(plan.projection.z == 0 && plan.projection.w == 0)
                #expect(driver.canExecutePosePlan(plan))
                let next = try gpu.renderOffscreen(frame)
                runtime.submittedWithoutClock()
                if next.rgba != last { advancing += 1 }
                last = next.rgba
            }
            let count = UInt64(deltas.count)
            let telemetry = runtime.presentPoseTelemetry()
            let final = try #require(gpu.uploadFastPathSnapshot())
            #expect(advancing >= 6)
            #expect(built == 0)
            #expect(runtime.presentViewCommits() == commits)
            #expect(final.uploadedBytes == uploads.uploadedBytes && final.writeCalls == uploads.writeCalls)
            #expect(driver.pose16BWrites() == writes + count)
            #expect(telemetry.wheelFramesTotal == count)
            #expect(telemetry.poseOnlyFrames == count)
            #expect(telemetry.poseOnly16bWrites == count)
            #expect(telemetry.poseOnlyBytesWritten == count * 16)
            #expect(telemetry.rejectedTotal == 0)
            let full = try gpu.frame(runtime, at: 0.2)
            let reference = try gpu.renderOffscreen(full)
            #expect(last == reference.rgba)
        }
    }
    #endif
}
