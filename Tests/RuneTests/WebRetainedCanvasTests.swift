import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser retained scroll staging")
struct WebRetainedCanvasTests {
    private func makeHost() -> (WebAppHost<Int>, WebBrowserSession) {
        let spec = AppSpec(size: Vec2(320, 240), state: 0) { _, _ in
            let rows: [El<Int>] = (0..<24).map { i in
                el().key("row-\(i)").size(200, 36).shrink(0)
                    .bg(i.isMultiple(of: 2) ? .white : .black)
                    .onPress { value, _ in value = i + 1 }
            }
            let layer = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 960), initialY: 0))
            return el().sizeFull().bg(.black)
                .onMagnify { _, _, _ in true }
                .child(col().key("scroll").absolute(x: 20, y: 40).size(200, 160)
                    .scroll().gap(4).children(rows).retainedLayer(layer))
                .child(el().absolute(x: 160, y: 100).size(80, 40).bg(.white))
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        return (host, session)
    }

    private func scroll(_ session: WebBrowserSession, at now: Double, delta: Int = 12) {
        let event = #"{"kind":"wheel","x":60,"y":80,"dx":0,"dy":\#(delta),"deltaMode":0}"#
        #expect(session.send(Data(event.utf8), at: now))
    }

    private func arm(_ session: WebBrowserSession, at now: Double) throws {
        _ = try #require(try session.renderFrame(at: now))
        #expect(session.presentation.packet == nil)
        session.finishGPU(true)
        scroll(session, at: now + 0.01)
        let scene = try #require(try session.renderFrame(at: now + 0.01))
        let arm = try #require(session.presentation.packet)
        #expect(arm.arm)
        #expect(arm.size == [320, 240])
        #expect(Int(arm.writes.plan.totalInstances) == scene.instances.count)
        #expect(session.presentation.lastPoseSubmit() == nil)
        session.finishGPU(true)
        #expect(session.presentation.isPoseArmed())
    }

    @discardableResult
    private func finger(_ session: WebBrowserSession, _ kind: String, y: Int, at now: Double, id: Int = 7) -> Bool {
        let event = #"{"kind":"\#(kind)","pointerType":"touch","pointerId":\#(id),"x":60,"y":\#(y)}"#
        return session.send(Data(event.utf8), at: now)
    }

    /// A touch start and the threshold-crossing move need a full frame.
    /// Only the subsequent moves on the same scroll viewport may use a pose.
    private func pan(_ session: WebBrowserSession) throws {
        _ = try #require(try session.renderFrame(at: 0))
        session.finishGPU(true)
        #expect(finger(session, "pointerdown", y: 170, at: 0.01))
        #expect(session.presentation.touch == .full)
        _ = try #require(try session.renderFrame(at: 0.01))
        session.finishGPU(true)
        #expect(finger(session, "pointermove", y: 144, at: 0.03))
        #expect(session.presentation.touch == .full)
        _ = try #require(try session.renderFrame(at: 0.03))
        session.finishGPU(true)
    }

    @Test func activeSingleFingerScrollReusesThePaintedStream() throws {
        let (host, session) = makeHost()
        try pan(session)
        let rt = host.runtime
        #expect(rt.touchPanViewport(finger: 7) != nil)
        #expect(rt.touchPanViewport(finger: 8) == nil)
        #expect(session.presentation.isPoseArmed())
        let serial = session.presentation.serial
        let commits = rt.viewCommitCount
        let previous = try #require(rt.presentLatestFrame()?.layer(1)?.scrollOffset.y)
        for tick in 1...5 {
            let now = 0.03 + Double(tick) / 120
            #expect(finger(session, "pointermove", y: 144 - tick * 6, at: now))
            #expect(session.presentation.touch.isScrollOnly)
            _ = try #require(try session.renderFrame(at: now))
            let packet = try #require(session.presentation.packet)
            #expect(!packet.arm)
            #expect(packet.serial == serial)
            #expect(packet.byteCount == 72)
            session.finishGPU(true)
            #expect(rt.presentLatestFrame()?.layer(1)?.scrollOffset.y == previous + Float(tick * 6))
        }
        #expect(rt.viewCommitCount == commits)
        #expect(rt.presentPoseTelemetry().poseOnlyFrames == 5)
        #expect(finger(session, "pointerup", y: 114, at: 0.075))
        #expect(session.presentation.touch == .full)
        #expect(rt.touchPanViewport() == nil)
        #expect(rt.state == 0)
    }

    @Test func secondFingerAndRubberBandingPreventReusingTheOldProjection() throws {
        let (host, session) = makeHost()
        try pan(session)
        let rt = host.runtime
        #expect(finger(session, "pointermove", y: 205, at: 0.04))
        #expect(rt.presentBridge?.canTakePoseOnlyFrame == false)
        #expect(rt.presentPoseTelemetry().rejectionCount(.outsidePaintedCoverage) > 0)
        _ = try session.renderFrame(at: 0.04)
        session.finishGPU(true)
        _ = finger(session, "pointerdown", y: 92, at: 0.05, id: 8)
        #expect(rt.touchPanViewport() == nil)
        #expect(session.presentation.touch == .full)
        _ = finger(session, "pointermove", y: 150, at: 0.055)
        #expect(!session.presentation.touch.isScrollOnly)
    }

    private func startCoast(_ session: WebBrowserSession) throws {
        try pan(session)
        for (i, y) in [128, 112, 96].enumerated() {
            let now = 0.04 + Double(i) * 0.01
            _ = finger(session, "pointermove", y: y, at: now)
            _ = try #require(try session.renderFrame(at: now))
            session.finishGPU(true)
        }
        _ = finger(session, "pointerup", y: 96, at: 0.065)
        _ = try #require(try session.renderFrame(at: 0.065))
        session.finishGPU(true)
    }

    @Test func tappingToStopMomentumDoesNotActivateTheKeyboard() throws {
        let (host, session) = makeHost()
        try startCoast(session)
        #expect(host.runtime.touchCoastAnimating)
        _ = finger(session, "pointerdown", y: 105, at: 0.07)
        #expect(host.runtime.touchSuppressesActivation)
        _ = finger(session, "pointerup", y: 105, at: 0.08)
        #expect(!session.touchActivates())
        #expect(host.runtime.state == 0)
        _ = finger(session, "pointerdown", y: 105, at: 0.2)
        _ = finger(session, "pointerup", y: 105, at: 0.21)
        #expect(session.touchActivates())
    }

    @Test func momentumUsesTheSameDecayAsOrdinaryTouchScroll() throws {
        let (host, session) = makeHost()
        try startCoast(session)
        let rt = host.runtime
        let id = try #require(rt.slice2State.touchScroll?.id)
        let path = try #require(rt.mountedNode(id)?.path)
        #expect(rt.touchCoastAnimating)
        let serial = session.presentation.serial
        let commits = rt.viewCommitCount
        var y = rt.preciseScrollOffset(path: path).y
        var velocity = try #require(rt.slice2State.scrollModes[path]?.coast())
        #expect(velocity > 1)
        for i in 1...6 {
            (y, velocity) = Slice2ScrollConstants.coast(y, velocity: velocity, dt: 1.0 / 120)
            _ = try #require(try session.renderFrame(at: 0.065 + Double(i) / 120))
            let packet = try #require(session.presentation.packet)
            #expect(!packet.arm && packet.serial == serial)
            session.finishGPU(true)
            #expect(abs(rt.preciseScrollOffset(path: path).y - y) < 0.0001)
            #expect(rt.slice2State.scrollModes[path]?.coast() == velocity)
        }
        #expect(rt.viewCommitCount == commits)
    }

    @Test func touchCoastHandsBackAtTheTenPointCrossing() throws {
        let (host, session) = makeHost()
        try startCoast(session)
        let rt = host.runtime
        let id = try #require(rt.slice2State.touchScroll?.id)
        let path = try #require(rt.mountedNode(id)?.path)
        let epochs = session.presentation.poseEpochs()
        rt.slice2State.scrollModes[path] = ScrollMode.default.toMomentum(9.5)
        #expect(throws: PoseRejectReason.self) { try rt.canPoseOnlyFrame(allowTouchCoast: true) }
        rt.slice2State.touchCoastOrigin = .trackpad
        try rt.canPoseOnlyFrame(allowTouchCoast: true)
        rt.slice2State.touchCoastOrigin = .finger
        rt.slice2State.scrollModes[path] = ScrollMode.default.toMomentum(10.5)
        let dt = 1.0 / 60
        _ = try #require(try session.renderFrame(at: rt.currentTime + dt))
        session.finishGPU(true)
        let mid = rt.preciseScrollOffset(path: path)
        let v = try #require(rt.slice2State.scrollModes[path]?.coast())
        #expect(v >= 10 && v < 10.5)
        let t = rt.currentTime + dt
        do {
            _ = try rt.stepRetainedPoseWithCoast(at: t, size: [320, 240],
                                                 atlasEpoch: epochs.0, bindingEpoch: epochs.1)
            Issue.record("A touch coast crossing below 10 pt/s must hand back to the full renderer")
        } catch {
            #expect(error == .unrelatedDirtyOrCommit)
        }
        #expect(rt.preciseScrollOffset(path: path) == mid)
        #expect(rt.slice2State.scrollModes[path]?.coast() == v)
        _ = try #require(try session.renderFrame(at: t))
        session.finishGPU(true)
        #expect(rt.slice2State.scrollModes[path]?.coast() == 0)
        #expect(rt.slice2State.touchScroll == nil)
    }

    @Test func rejectedCoastRetainsThePriorClockOffsetAndVelocity() throws {
        let (host, session) = makeHost()
        try startCoast(session)
        let rt = host.runtime
        try rt.canPoseOnlyFrame(allowTouchCoast: true)
        let id = try #require(rt.slice2State.touchScroll?.id)
        let path = try #require(rt.mountedNode(id)?.path)
        let before = rt.preciseScrollOffset(path: path)
        let speed = rt.slice2State.scrollModes[path]?.coast()
        let clock = rt.currentTime
        let wake = rt.scrollHoldWake
        let epochs = session.presentation.poseEpochs()
        do {
            _ = try rt.stepRetainedPoseWithCoast(at: clock + 1.0 / 120, size: [320, 240],
                                                atlasEpoch: epochs.0 &+ 1, bindingEpoch: epochs.1)
            Issue.record("A stale atlas must not accept a coasting projection")
        } catch {
            #expect(error == .atlasOrBindingChanged)
        }
        #expect(rt.currentTime == clock)
        #expect(rt.preciseScrollOffset(path: path) == before)
        #expect(rt.slice2State.scrollModes[path]?.coast() == speed)
        #expect(rt.scrollHoldWake == wake)
        #expect(rt.presentBridge?.pendingPosePlan == nil)
    }

    @Test func armOnWheelThenReuseWithoutRebuilding() throws {
        let (host, session) = makeHost()
        let runtime = host.runtime
        try arm(session, at: 0)
        let serial = session.presentation.serial
        let commits = runtime.viewCommitCount
        let bridge = try #require(runtime.presentBridge)
        let revision = bridge.baseStreamRev
        let draws = 18
        for i in 1...draws {
            let now = Double(i + 1) * 0.01
            scroll(session, at: now)
            _ = try #require(try session.renderFrame(at: now))
            let pose = try #require(session.presentation.packet)
            #expect(!pose.arm)
            #expect(pose.byteCount == 72)
            #expect(pose.serial == serial)
            #expect(pose.writes.plan.projection.y == Float(i * 12))
            var bytes = [UInt32](repeating: 0, count: pose.byteCount / 4)
            bytes.withUnsafeMutableBytes { pose.write(to: $0.baseAddress!) }
            #expect(bytes[0] == WebPosePacket.magic)
            #expect(bytes[4] == serial)
            #expect(Float(bitPattern: bytes[13]) == Float(i * 12))
            #expect(bytes[17] == 72)
            #expect(bridge.pendingPosePlan != nil)
            session.finishGPU(true)
            #expect(bridge.pendingPosePlan == nil)
        }
        #expect(runtime.viewCommitCount == commits)
        #expect(bridge.baseStreamRev == revision)
        #expect(runtime.presentPoseTelemetry().poseOnlyFrames == UInt64(draws))
        #expect(runtime.presentPoseTelemetry().poseOnlyBytesWritten == UInt64(draws * 16))
        #expect(runtime.presentLatestFrame()?.layer(1)?.scrollOffset.y == Float((draws + 1) * 12))
        #expect(session.presentation.lastPresented == nil)
    }

    @Test func devicePauseInvalidatesAtlasAndRestorationDropsFallbackResidency() throws {
        let (host, session) = makeHost()
        try arm(session, at: 0)
        let rt = host.runtime
        _ = rt.imagePacker.insert(RGBA8Atlas(width: 8, height: 8, texels: [UInt8](repeating: 255, count: 256)))
        rt.imagePacker.finishPixelPaint()
        let revision = rt.imagePacker.revision
        let tracker = rt.residentCacheTracker
        tracker.markResident(nodeId: 7, signature: 123)
        session.changeGPUDevice(restored: false)
        #expect(tracker.isEmpty)
        #expect(!session.presentation.isPoseArmed())
        #expect(rt.imagePacker.revision != revision)
        #expect(rt.imagePacker.pageCount > 0)
        let paused = rt.imagePacker.revision
        session.changeGPUDevice(restored: false)
        #expect(rt.imagePacker.revision == paused)

        tracker.markResident(nodeId: 7, signature: 123)
        session.changeGPUDevice(restored: true)
        #expect(tracker.isEmpty && rt.hasPendingCommit)
        _ = try #require(try session.renderFrame(at: 0.03))
        #expect(session.presentation.packet?.arm != false)
        session.finishGPU(true)
        tracker.markResident(nodeId: 8, signature: 5)
        session.changeGPUDevice(restored: true)
        #expect(tracker.isResident(nodeId: 8, signature: 5))
    }

    @Test func aTrimDeadlineCannotDiscardThePoseJustSubmitted() throws {
        let (host, session) = makeHost()
        try arm(session, at: 0)
        var order: [String] = []
        host.onFrameDrawn = { runtime in
            order.append("drawn \(runtime.presentPoseTelemetry().poseOnlyFrames)")
        }
        host.runtime.onActiveTrim = { _, _ in order.append("trim"); return false }
        session.pacing.rest = WindowRestMachine(state: .drawing(due: 10), softDeadline: 0.02)
        scroll(session, at: 0.02)
        _ = try #require(try session.renderFrame(at: 0.02))
        #expect(session.presentation.packet?.arm == false)
        session.finishGPU(true)
        #expect(order == ["drawn 1", "trim"])
        #expect(host.runtime.presentPoseTelemetry().poseOnlyBytesWritten == 16)
        #expect(session.pacing.takeTrim() == .active)
        // The trim retired the old stream. A new arm precedes the next pose.
        for now in [0.03, 0.04] {
            scroll(session, at: now)
            _ = try #require(try session.renderFrame(at: now))
            #expect(session.presentation.packet?.arm == (now == 0.03))
            session.finishGPU(true)
        }
        #expect(host.runtime.presentPoseTelemetry().poseOnlyBytesWritten == 32)
    }

    @Test(arguments: [false, true])
    func rearmAtTheLastPresentedOffsetAfterDeviceLoss(cpuFallback: Bool) throws {
        let (host, session) = makeHost()
        try arm(session, at: 0)
        scroll(session, at: 0.02)
        _ = try #require(try session.renderFrame(at: 0.02))
        session.finishGPU(true)
        let rt = host.runtime
        let oldSerial = session.presentation.serial
        #expect(rt.presentLatestFrame()?.layer(1)?.scrollOffset.y == 24)
        session.changeGPUDevice(restored: false)
        #expect(!session.presentation.isPoseArmed())
        if cpuFallback {
            session.resetRenderer()
            _ = try #require(try session.cpuFrame(at: 0.03, force: true))
            #expect(rt.rendererKind() == .cpu)
        }
        session.changeGPUDevice(restored: true)
        _ = try #require(try session.renderFrame(at: 0.05, force: true))
        #expect(session.presentation.packet == nil)
        session.finishGPU(true)
        #expect(rt.rendererKind() == .gpu)
        #expect(rt.presentLatestFrame()?.layer(1)?.scrollOffset.y == 24)

        for tick in 1...5 {
            let now = 0.05 + Double(tick) * 0.01
            scroll(session, at: now)
            _ = try #require(try session.renderFrame(at: now))
            let packet = try #require(session.presentation.packet)
            #expect(packet.serial != oldSerial)
            #expect(packet.arm == (tick == 1))
            session.finishGPU(true)
            #expect(rt.presentLatestFrame()?.layer(1)?.scrollOffset.y == Float(24 + 12 * tick))
        }
        #expect(rt.presentPoseTelemetry().poseOnlyFrames == 5)
        #expect(rt.presentPoseTelemetry().poseOnlyBytesWritten == 80)
    }

    @Test func failureRetiresSelectedPoseAndDeviceLossNeedsAFullFrame() throws {
        let (host, session) = makeHost()
        try arm(session, at: 0)
        scroll(session, at: 0.02)
        _ = try #require(try session.renderFrame(at: 0.02))
        let selected = try #require(session.presentation.packet)
        #expect(!selected.arm)
        session.finishGPU(false)
        #expect(host.runtime.presentFrameStatus(selected.writes.plan.encodedFrameId) == .discarded)
        #expect(host.runtime.presentPoseTelemetry().poseOnlyFrames == 0)
        #expect(!session.presentation.isPoseArmed())
        let before = session.presentation.swapGeneration
        session.resetRenderer()
        #expect(session.presentation.swapGeneration > before)
        _ = try #require(try session.renderFrame(at: 0.03))
        #expect(session.presentation.packet?.arm != false)
        session.finishGPU(true)
        session.closePresentation()
        #expect(host.runtime.presentBridge == nil)
        #expect(!session.presentation.isPoseArmed())
    }

    @Test func modelWorkWinsOverWheelAndCanvasRedraw() throws {
        let (host, session) = makeHost()
        try arm(session, at: 0)
        scroll(session, at: 0.02)
        host.runtime.update(at: 0.02) { state, _ in state += 1 }
        session.requestPaint()
        _ = try #require(try session.renderFrame(at: 0.02))
        #expect(session.presentation.packet?.arm != false)
        #expect(host.runtime.state == 1)
        session.finishGPU(true)
        #expect(host.runtime.presentPoseTelemetry().poseOnlyFrames == 0)
    }

    @Test func onlyAcknowledgedFramesCanSatisfyAQuietDeadline() throws {
        let spec = AppSpec(size: Vec2(40, 20), state: 0) { _, _ in el().sizeFull().bg(.white) }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        _ = try #require(try session.renderFrame(at: 0))
        #expect(session.presentation.lastPresented == nil)
        session.finishGPU(true)
        #expect(session.presentation.lastPresented != nil)
        host.runtime.wakeAt(0.25)
        #expect(try session.renderFrame(at: 0.25) == nil)
        #expect(session.presentation.skipped)
        session.requestPaint()
        _ = try #require(try session.renderFrame(at: 0.26))
        #expect(!session.presentation.skipped)
        session.finishGPU(true)
    }
}
