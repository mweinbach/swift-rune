import Foundation
import Testing
@testable import Rune

@Suite("Terminal GPU loss in attached overlays")
struct OverlayGpuLossTests {
    private final class Releases: Compositor {
        typealias State = Int
        var count = 0
        func render(frame: CompositorFrame<Int>) { frame.drawUI() }
        func releaseGpu() { count += 1 }
    }

    private static func spec() -> OverlaySpec<Int> {
        OverlaySpec(name: "Panel", size: Vec2(90, 40), edge: .top, margin: 10,
                    makeState: { 0 }) { _, _ in el().sizeFull().bg(.white) }
    }

    private func overlay(_ latch: GpuLossLatch, _ releases: Releases = Releases()) -> OverlayHandle<Int> {
        let configured = ConfiguredOverlay(spec: Self.spec()).compositor(releases)
        return OverlayHandle(configured: configured, inCanvas: true, gpuLossLatch: latch)
    }

    @Test func replacingAnOverlayDeviceForgetsItsCompiledShaders() {
        let child = overlay(GpuLossLatch())
        let first = GpuDeviceTracker(), second = GpuDeviceTracker()
        let spec = ShaderSpec("overlay")
        child.attachOverlayGpu(first)
        child.runtime.setRenderTier(.hardwareGpu)
        child.runtime.setShaderStatus(spec, .ready)
        child.attachOverlayGpu(first)
        #expect(child.runtime.isShaderReady(spec) && child.runtime.renderTier() == .hardwareGpu)
        child.attachOverlayGpu(second)
        #expect(child.runtime.shaderStatus(spec) == .pending)
        child.runtime.setShaderStatus(spec, .failed)
        child.attachOverlayGpu(nil)
        #expect(child.runtime.renderTier() == nil && child.runtime.shaderStatus(spec) == .pending)
        child.runtime.installCpuTier(.softwareCpu)
        #expect(child.runtime.rendererKind() == .cpu && child.runtime.renderTier() == .softwareCpu)
        child.attachOverlayGpu(nil)
        #expect(child.runtime.renderTier() == nil)
    }

    @Test func policyOrderAndTypedOverlayBuildersResolveTheCurrentOwner() throws {
        for before in [false, true] {
            let initial = App(state: 0) { _, _ in el().sizeFull() }
            let base = before ? initial.gpuLossPolicy(.terminal) : initial
            let attached = base.overlay(Self.spec()) { _ in }
                .overlay(ConfiguredOverlay(spec: Self.spec())) { _ in }
            let terminal = before ? attached : attached.gpuLossPolicy(.terminal)
            let handles = terminal.createAttachedOverlays(inCanvas: true).compactMap { $0 as? OverlayHandle<Int> }
            let latch = try #require(terminal.sharedHandle.shared.gpuLossLatch)
            #expect(handles.count == 2)
            #expect(handles.allSatisfy { $0.gpuLossLatch === latch })
            #expect(handles.allSatisfy { $0.runtime.gpuLossPolicy == .terminal })
            let recover = terminal.gpuLossPolicy(.recover)
            let plain = recover.createAttachedOverlays(inCanvas: true).compactMap { $0 as? OverlayHandle<Int> }
            #expect(plain.count == 2 && plain.allSatisfy { $0.gpuLossLatch == nil })
        }
    }

    @Test @MainActor func aDeferredOverlayResolvesPolicyOnItsFirstTurn() throws {
        let initial = App(state: 0) { _, _ in el().sizeFull() }
        let overlay = initial.handle().overlay { Self.spec() }
        overlay.show()
        let app = initial.gpuLossPolicy(.terminal)
        let runtime = app.headlessRuntime()
        _ = runtime.frame(at: 0)
        let owner = try #require(app.sharedHandle.shared.gpuLossLatch)
        #expect(overlay.gpuLossLatch === owner)
        #expect(overlay.isVisible && overlay.isConnected)
        owner.recordFailure(kind: .deviceLost, message: "reset")
        _ = runtime.frame(at: 1)
        #expect(!overlay.isVisible && overlay.failure == "reset")
    }

    @Test func sharedFailureReleasesOnceAndRefusesSubsequentShows() {
        let owner = GpuLossLatch(), releases = Releases()
        let child = overlay(owner, releases)
        child.show()
        child.runtime.nativeMaterials = true
        #expect(child.isVisible)
        owner.recordDeviceLost(destroyed: false, message: "main window GPU lost")
        #expect(child.pollTerminalGpuLoss())
        #expect(child.isIdle && !child.isVisible && !child.isDirty)
        #expect(child.availability == .unavailable)
        #expect(child.failure == "main window GPU lost")
        #expect(!child.runtime.nativeMaterials)
        child.show()
        #expect(!child.isVisible && child.pollTerminalGpuLoss())
        #expect(child.present(at: 1) == nil)
        #expect(releases.count == 1)
    }

    @Test func aSubmitFailureWaitsForDrawableReleaseBeforeTeardown() {
        let owner = GpuLossLatch(), releases = Releases()
        let child = overlay(owner, releases)
        let tracker = GpuDeviceTracker()
        child.attachOverlayGpu(tracker)
        child.show()
        child.overlayTextureAcquired()
        tracker.noteOpenGLFailure("draw frame: GL error 0x0507")
        #expect(tracker.isLost && owner.isFailed)
        #expect(child.pollTerminalGpuLoss())
        #expect(child.isVisible && releases.count == 0)
        child.overlayTextureReleased()
        #expect(!child.isVisible && releases.count == 1)
        #expect(child.failure == tracker.lossReason)
        #expect(child.pollTerminalGpuLoss())
        #expect(releases.count == 1)
    }

    @Test func overlayValidationLossPropagatesWithoutPoisoningOtherDevices() {
        let owner = GpuLossLatch(), tracker = GpuDeviceTracker()
        let first = overlay(owner)
        let second = overlay(owner)
        first.attachOverlayGpu(tracker)
        tracker.noteOpenGLFailure("invalid state in application code")
        #expect(!owner.isFailed && !tracker.isLost)
        tracker.noteOpenGLFailure("draw: GL error 0x0502")
        #expect(first.pollTerminalGpuLoss() && second.pollTerminalGpuLoss())
        #expect(owner.kind == .uncapturedError && !tracker.isLost)
        #expect(first.failure == "draw: GL error 0x0502")
        #expect(first.failure == second.failure)
        // The return value is the current failed state. The first cause wins.
        #expect(owner.recordFailure(kind: .deviceRemoved, message: "later"))
        #expect(owner.kind == .uncapturedError)
        #expect(owner.reason == "draw: GL error 0x0502")
        #expect(owner.wakeCount == 0)
    }

    @Test func closeUnregistersOnlyTheOverlayAndLateRegistrationSeesExistingFailure() {
        let owner = GpuLossLatch(), tracker = GpuDeviceTracker()
        weak var dropped: OverlayHandle<Int>?
        do {
            let closed = overlay(owner)
            closed.attachOverlayGpu(tracker)
            dropped = closed
            #expect(owner.wakeCount == 1)
            closed.close()
            #expect(owner.wakeCount == 0)
        }
        #expect(dropped == nil)
        tracker.markLost(reason: "closed overlay detached")
        #expect(!owner.isFailed)
        #expect(owner.recordDeviceLost(destroyed: true, message: "main device destroyed"))
        let late = overlay(owner)
        #expect(late.failure == "main device destroyed")
        #expect(late.availability == .unavailable)
        late.show()
        #expect(!late.isVisible)
    }
}
