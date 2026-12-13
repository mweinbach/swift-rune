import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser terminal device loss", .serialized)
struct WebTerminalGpuTests {
    private final class GpuResources: Compositor {
        typealias State = Int
        var releases = 0
        var restore = false
        func render(frame: CompositorFrame<Int>) {
            if restore {
                frame.restoreDeviceCallbacks()
                frame.restoreDeviceCallbacks()
            }
            frame.drawUI()
        }
        func releaseGpu() { releases += 1 }
    }

    @Test func customCompositorCanReturnCallbackOwnershipToTheBrowserDevice() throws {
        let resources = GpuResources()
        let app = App(title: "Restore", size: Vec2(140, 90), state: 0) { _, _ in el().sizeFull() }
            .compositor(resources)
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        #expect(!session.takeDeviceCallbackRestore())
        resources.restore = true
        _ = try session.renderFrame(at: 1, force: true)
        #expect(session.takeDeviceCallbackRestore())
        #expect(!session.takeDeviceCallbackRestore())
        resources.restore = false
        _ = try session.renderFrame(at: 2, force: true)
        #expect(!session.takeDeviceCallbackRestore())
    }

    @Test func surfaceBackoffStopsUntilResizeAndResetsOnPresentationOrReplacement() {
        let app = App(size: Vec2(24, 24), state: 0) { _, _ in el().sizeFull() }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        for delay: Int32 in [50, 100, 200, 400] {
            #expect(session.surfaceStatus(.rejected, "unavailable") == delay)
            #expect(!host.surfaceHealth.canDraw)
            #expect(session.surfaceStatus(.rejected, "duplicate") == 0)
            _ = session.surfaceStatus(.retryDue, "")
            #expect(host.surfaceHealth.canDraw)
        }
        #expect(session.surfaceStatus(.rejected, "unavailable") == 0)
        #expect(host.surfaceHealth == .gaveUp)
        _ = session.surfaceStatus(.retryDue, "")
        #expect(!host.surfaceHealth.canDraw)
        _ = session.surfaceStatus(.resized, "")
        #expect(session.surfaceStatus(.rejected, "unavailable") == 50)
        _ = session.surfaceStatus(.retryDue, "")
        _ = session.surfaceStatus(.presented, "")
        #expect(host.surfaceHealth == .default)
        #expect(session.surfaceStatus(.rejected, "unavailable") == 50)
        session.changeGPUDevice(restored: false)
        session.changeGPUDevice(restored: true)
        #expect(host.surfaceHealth == .default)
    }

    @Test func fatalRecoveryFailurePublishesTheWindowErrorBeforeTheHook() {
        let app = App(size: Vec2(12, 12), state: 0) { _, _ in el().sizeFull() }
        let handle = app.handle()
        var calls = 0
        let host = WebAppHost(app: app.onGpuFallback { fallback in
            #expect(fallback.stage == .deviceLost && fallback.reason == "no adapter")
            #expect(handle.windowError == "Reload the page")
            handle.quit()
            calls += 1
        })
        let session = WebBrowserSession(host)
        let event = Data(#"{"kind":"gpuFallback","code":"device_lost","error":"no adapter","text":"Reload the page"}"#.utf8)
        #expect(session.send(event, at: 1))
        #expect(calls == 1)
        #expect(session.wantsIslandClose())
    }

    @Test func aLostBrowserDeviceDiscardsTheSharedCanvasAndDrainsOnlyOneHiddenPoll() throws {
        var observed: [GpuFallback] = []
        let compositor = GpuResources()
        let app = App(title: "Shared", size: Vec2(120, 70), state: 0) { _, _ in el().sizeFull() }
            .gpuLossPolicy(.terminal)
            .onGpuFallback { observed.append($0) }
            .compositor(compositor)
            .poll { state, _, _ in state += 1; return false }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        #expect(host.webStart == .gpuFirst)
        #expect(host.runtime.rendererKind() == .gpu)
        let loss = Data(#"{"kind":"gpuFallback","code":"device_lost","error":"driver reset"}"#.utf8)
        #expect(session.send(loss, at: 1))
        #expect(!session.send(loss, at: 1.1))
        #expect(observed == [GpuFallback(stage: .deviceLost, reason: "driver reset")])
        #expect(host.terminalLatch == .pollOwed && host.drawMode == .terminalFailed)
        #expect(host.gpuRecovery == .exhausted)
        #expect(!host.isWindowVisible && compositor.releases == 1)
        #expect(host.runtime.rendererKind() == .gpu)
        #expect(app.handle().windowError == "driver reset")
        #expect(session.nextDelay(at: 1) == 0)
        let first = try session.frame(at: 1)
        #expect(first == nil && host.terminalLatch == .latched)
        #expect(host.runtime.state == 1)
        app.handle().update { state, _ in state += 10 }
        let second = try session.renderFrame(at: 2, force: true)
        let third = try session.cpuFrame(at: 3, force: true)
        #expect(second == nil && third == nil && host.runtime.state == 11)
        #expect(session.nextDelay(at: 3) == .infinity)
        #expect(!session.send(Data(#"{"kind":"pointerdown","x":1,"y":2}"#.utf8), at: 4))
        #expect(compositor.releases == 1)
        #expect(throws: CaptureError.deviceLost) { try host.renderFrame(at: 4) }
    }

    @Test func initFailureUsesTheBoundedLatchAndReachesOverlays() throws {
        let spec = OverlaySpec(name: "floating", size: Vec2(60, 20), edge: .top, margin: 0,
                               makeState: { 0 }) { _, _ in el().sizeFull() }
        var overlay: OverlayHandle<Int>?
        let app = App(state: 0) { _, _ in el().sizeFull() }
            .overlay(spec) { handle in overlay = handle; handle.show() }
            .gpuLossPolicy(.terminal)
        let host = WebAppHost(app: app)
        let child = try #require(overlay)
        #expect(child.isVisible)
        host.notifyGpuFallback(stage: .`init`, reason: String(repeating: "⚠️", count: 400))
        let reason = try #require(app.handle().windowError)
        #expect(reason.utf8.count <= GPU_LOSS_MAX_REASON_BYTES)
        #expect(child.failure == reason && !child.isVisible)
        #expect(child.availability == .unavailable)
        host.notifyGpuFallback(stage: .deviceLost, reason: "later")
        #expect(app.handle().windowError == reason)
        #expect(app.sharedHandle.shared.gpuLossLatch?.kind == .initFailed)
    }

    @Test func recoverableFailuresCanStillPaintViaSoftware() throws {
        let app = App(state: 0) { _, _ in el().sizeFull().bg(.white) }
        let host = WebAppHost(app: app, viewport: Vec2(20, 12))
        let spec = ShaderSpec("fallback")
        host.runtime.setShaderStatus(spec, .ready)
        host.notifyGpuFallback(stage: .deviceLost, reason: "fallback")
        #expect(host.runtime.shaderStatus(spec) == .pending)
        #expect(host.runtime.rendererKind() == .cpu)
        #expect(host.terminalLatch == .live)
        #expect(app.handle().windowError == nil)
        let frame = try host.renderFrame(at: 2)
        #expect(frame.width == 20 && frame.height == 12)
    }
}
