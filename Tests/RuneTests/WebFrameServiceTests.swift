import Foundation
import Testing
@testable import Rune

@Suite("Browser frame service ownership")
@MainActor
struct WebFrameServiceTests {
    private func makeHost() -> WebAppHost<Int> {
        WebAppHost(spec: AppSpec(size: Vec2(130, 70), state: 0) { _, _ in el().sizeFull() })
    }

    private func enqueue(_ host: WebAppHost<Int>) {
        host.runtime.update(at: 0) { _, tx in
            tx.haptic(.selection)
            tx.setColorScheme(.light)
            tx.setWindowBackdrop(.mica)
            tx.setWindowSizeLimits(min: (50, 25), max: (300, 220))
            tx.setWindowAspectRatio((2, 1))
            tx.setWindowOpacity(0.5)
            tx.setWindowTransparent(true)
            tx.setDocumentEdited(true)
            tx.setRepresentedFile(URL(fileURLWithPath: "/item"))
            tx.resizeWindowInstant((200, 115))
        }
    }

    @Test func desktopRequestsDoNotAccumulateOrDisplaceCanvasSizing() throws {
        for gpu in [false, true] {
            let host = makeHost()
            let session = WebBrowserSession(host)
            enqueue(host)
            if gpu { _ = try session.renderFrame(at: 0) }
            else { _ = try session.frame(at: 0) }
            let rt = host.runtime
            #expect(rt.takeHaptics().isEmpty)
            #expect(rt.takeColorScheme() == nil)
            #expect(rt.takeWindowBackdrop() == nil)
            #expect(rt.takeWindowSizeLimits() == nil)
            #expect(rt.takeWindowAspectRatio() == nil)
            #expect(rt.takeWindowOpacityRequest() == nil)
            #expect(rt.takeWindowTransparentRequest() == nil)
            #expect(rt.takeDocumentEdited() == nil)
            #expect(rt.takeRepresentedFile() == nil)
            #expect(session.takeWindowHeight() == 115)
            #expect(session.takeWindowHeight() == nil)
        }
    }

    @Test func childWindowRetainsItsOwnLimitsAndRatio() throws {
        let host = makeHost()
        host.canvasParentOwned = true
        enqueue(host)
        _ = try host.renderGPUFrame(at: 0, stagingCPU: true)
        let rt = host.runtime
        #expect(rt.takeWindowSizeLimits()?.min?.0 == 50)
        let aspect = try #require(rt.takeWindowAspectRatio())
        #expect(aspect?.0 == 2)
        #expect(rt.takeWindowFrameRequest()?.size?.1 == 115)
        #expect(rt.takeHaptics().isEmpty)
    }

    @Test func blockedCPUFrameCannotConfirmPresentationBeforeGPUAcknowledges() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 16, height: 16, index: 1), frameId: 8)
        let app = App(title: "Host", size: Vec2(64, 64), state: 0) { _, _ in
            el().sizeFull().nativeSurface(surface)
        }.cpuFirst(.off)
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        host.runtime.update(at: 0) { _, tx in
            tx.afterPresented { (count: inout Int, outcome, _) in count += outcome.isPresented ? 1 : 100 }
        }
        let cpu = try #require(try session.cpuFrame(at: 0, force: true))
        #expect(cpu.blockedOnGPU)
        #expect(host.runtime.hasPendingAfterPresented)
        #expect(!host.runtime.hasAfterPresentedAnswers)
        _ = try #require(try session.renderFrame(at: 0.2, force: true))
        session.finishGPU(false)
        #expect(host.runtime.hasPendingAfterPresented)
        _ = try #require(try session.renderFrame(at: 0.3, force: true))
        session.finishGPU(true)
        #expect(host.runtime.hasAfterPresentedAnswers)
        #expect(session.nextDelay(at: 0.3) == 0)
        _ = try session.renderFrame(at: 0.4)
        #expect(host.runtime.state == 1)
        session.finishGPU(true)
    }

    @Test func successfulCPUFrameQueuesOneReplyAndSchedulesItsDelivery() throws {
        let host = makeHost()
        let session = WebBrowserSession(host)
        host.runtime.update(at: 0) { _, tx in
            tx.afterPresented { (count: inout Int, outcome, _) in count += outcome.isPresented ? 1 : 100 }
        }
        let canvas = try #require(try session.cpuFrame(at: 0, force: true))
        #expect(!canvas.blockedOnGPU)
        #expect(host.runtime.hasAfterPresentedAnswers)
        #expect(session.nextDelay(at: 0) == 0)
        _ = try session.cpuFrame(at: 0.1, force: false)
        #expect(host.runtime.state == 1)
        #expect(!host.runtime.hasPendingAfterPresented && !host.runtime.hasAfterPresentedAnswers)
    }
}
