import Testing
@testable import Rune

@Suite("Android page frame captures") @MainActor
struct AndroidFrameCaptureTests {
    private typealias Answer = Result<FramePixels, CaptureError>
    private typealias Captures = [Answer]
    private func spec(_ key: String) -> AppWindowSpec<Captures> {
        .fromApp(key, App(title: key, size: Vec2(32, 16), state: Captures()) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
                .child(el().absolute(x: 16, y: 0).size(16, 16).bg(Color(r: 0, g: 0, b: 1)))
        })
    }

    @Test func shutdownDeliversReadyAnswersBeforeCancellingPendingFrames() throws {
        let pages = AndroidPageStack()
        pages.openPage(spec("root"))
        let page = try #require(pages.topPage as? AndroidTypedPage<Captures>)
        let runtime = try #require(page.underlyingRuntime)
        runtime.setCaptureHosted(true)
        runtime.update { _, tx in
            for _ in 0..<2 {
                tx.captureFrame { (state: inout Captures, result, _) in state.append(result) }
            }
        }
        let batch = runtime.takeFrameCaptures()
        #expect(batch.count == 2)
        let received = FramePixels(width: 1, height: 1, scale: 1, rgba: [4, 5, 6, 255])
        runtime.answerFrameCapture(id: try #require(batch.first).id, result: .success(received))
        #expect(runtime.state.isEmpty)
        pages.shutdown()
        #expect(runtime.state == [.success(received), .failure(.windowClosed)])
        pages.shutdown()
        #expect(runtime.state.count == 2)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func backBufferCropsCompleteOnTheSubmittingPageAfterItBecomesCovered() throws {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        pages.openPage(spec("root"))
        pages.setViewport(Vec2(32, 16), scale: 1)
        let root = try #require(pages.topPage as? AndroidTypedPage<Captures>)
        let runtime = try #require(root.underlyingRuntime)
        runtime.update { _, tx in
            tx.captureFrame { (state: inout Captures, result, _) in state.append(result) }
            for _ in 0..<2 {
                tx.captureFrameRect(x: 16, y: 0, width: 16, height: 16) {
                    (state: inout Captures, result, _) in state.append(result)
                }
            }
        }
        try withTestGLTarget { renderer, target in
            _ = try target(32, 16) { _ = try root.render(on: renderer, at: 0) }
        }
        #expect(runtime.state.isEmpty)
        pages.openPage(spec("next"))
        let top = try #require(pages.topPage as? AndroidTypedPage<Captures>)
        #expect(pages.receiveFrameCaptures())
        #expect(!pages.receiveFrameCaptures())
        #expect(top.underlyingRuntime?.state.isEmpty == true)
        try #require(runtime.state.count == 3)
        let image = try #require(runtime.state.first).get()
        #expect(image.width == 32 && image.height == 16)
        #expect(Array(image.rgba.prefix(4)) == [255, 0, 0, 255])
        let crop = try #require(runtime.state.last).get()
        #expect(crop.width == 16 && crop.height == 16)
        #expect(Array(crop.rgba.suffix(4)) == [0, 0, 255, 255])
        #expect(runtime.state[1] == runtime.state[2])
    }
    #endif
}
