import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Live browser capture transactions")
struct WebCaptureTests {
    private struct State {
        var frame: Result<FramePixels, CaptureError>?
        var linear: Result<LinearFramePixels, CaptureError>?
        var subtree: Result<Pixels, SubtreeCaptureError>?
        var invalid: CaptureError?
        var missing = false
        var resolved: [String] = []
    }

    private func makeHost(_ ratio: Float = 1) -> (WebAppHost<State>, WebBrowserSession) {
        let spec = AppSpec(size: Vec2(80, 60), state: State()) { _, _ in
            el().sizeFull().bg(.black)
                .child(el().absolute(x: 5, y: 4).key("tile").size(6, 3).bg(Color(r: 1, g: 0, b: 0)))
                .child(el().absolute(x: 5, y: 4).size(6, 3).bg(Color(r: 0, g: 0, b: 1)))
        }
        let host = WebAppHost(spec: spec, devicePixelRatio: ratio)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        session.captures.enable()
        return (host, session)
    }

    private func request(_ rt: Runtime<State>) {
        rt.update(at: 0) { _, tx in
            tx.captureFrameRect(x: 6, y: 4, width: 2, height: 1) { (state: inout State, result, _) in
                state.frame = result
                state.resolved.append("frame")
            }
            tx.captureFrameRectLinear(x: 0, y: 0, width: 1, height: 1) { (state: inout State, result, _) in
                state.linear = result
                state.resolved.append("linear")
            }
            tx.captureSubtree("tile") { (state: inout State, result, _) in
                state.subtree = result
                state.resolved.append("subtree")
            }
            tx.captureFrameRect(x: -10, y: 0, width: 4, height: 5) { (state: inout State, result, _) in
                if case let .failure(error) = result { state.invalid = error }
            }
            tx.captureSubtree("missing") { (state: inout State, result, _) in
                if case .failure = result { state.missing = true }
            }
        }
    }

    @Test func gpuAnswerIsScaledAndTypedWithoutReplayingTheVisibleTree() throws {
        let (host, session) = makeHost(2)
        request(host.runtime)
        _ = try session.renderFrame(at: 0)
        let queue = session.captures
        let commands = queue.begin(width: 160, height: 120, maxDimension: 4096)
        try #require(commands.count == 3)
        session.finishGPU(true)
        #expect(commands[0].region == SIMD4(12, 8, 4, 2))
        #expect(commands[1].region == SIMD4(0, 0, 2, 2))
        #expect(commands[2].region == SIMD4(0, 0, 12, 6))
        #expect(commands[0].packetLength == 0 && commands[1].packetLength == 0)
        let isolated = try #require(queue.takePacket(commands[2].token))
        #expect(isolated.byteCount == Int(commands[2].packetLength))
        #expect(isolated.scene.width == 12 && isolated.scene.height == 6)
        #expect(queue.takePacket(commands[2].token) == nil)
        #expect(!host.runtime.hasPendingFrameCaptures && !host.runtime.hasPendingSubtreeCaptures)
        #expect(host.runtime.state.resolved.isEmpty)
        // Deliberately answer in a different order with pixels unlike the painted scene.
        func answer(_ index: Int, _ color: [UInt8]) -> Bool {
            let command = commands[index]
            let bytes = Array(Array(repeating: color, count: Int(command.region.z * command.region.w)).joined())
            return bytes.withUnsafeBufferPointer { queue.finish(command.token, format: .bgra8Unorm, bytes: $0) }
        }
        #expect(answer(2, [0, 255, 0, 255]))
        #expect(answer(1, [128, 0, 0, 128]))
        #expect(answer(0, [0, 0, 128, 128]))
        #expect(!answer(0, [255, 0, 0, 255]))
        #expect(session.nextDelay(at: 0) == 0)
        _ = try session.renderFrame(at: 0.1)
        let state = host.runtime.state
        #expect(state.invalid == .emptyRect && state.missing)
        #expect(state.resolved == ["subtree", "linear", "frame"])
        let frame = try #require(try state.frame?.get())
        #expect(frame.scale == 2 && frame.width == 4 && frame.height == 2)
        #expect(Array(frame.rgba.prefix(4)) == [255, 0, 0, 128])
        let linear = try #require(try state.linear?.get())
        #expect(linear.scale == 2 && linear.rgba.count == 4)
        #expect(abs(linear.rgba[0].z - 1) < 0.001 && abs(linear.rgba[0].w - 128.0 / 255) < 0.001)
        let subtree = try #require(try state.subtree?.get())
        #expect(Array(subtree.rgbaBytes().prefix(4)) == [0, 255, 0, 255])
        session.finishGPU(true)
    }

    @Test func cpuAndReferenceConsumeTheBackingAndIsolateOverlappingSiblings() throws {
        for native in [false, true] {
            let (host, session) = makeHost()
            request(host.runtime)
            if native {
                _ = try session.cpuFrame(at: 0, force: true)
                _ = try session.cpuFrame(at: 0.01, force: false)
            } else {
                _ = try session.frame(at: 0)
                _ = try session.frame(at: 0.01)
            }
            let state = host.runtime.state
            let frame = try #require(try state.frame?.get())
            #expect(frame.width == 2 && frame.height == 1 && Array(frame.rgba.prefix(4)) == [0, 0, 255, 255])
            let subtree = try #require(try state.subtree?.get())
            #expect(Array(subtree.rgbaBytes().prefix(4)) == [255, 0, 0, 255])
            #expect(state.invalid == .emptyRect && state.missing)
            #expect(state.resolved.count == 3)
        }
    }

    @Test func lossAndMalformedBuffersSettleOnceAndIgnoreRetiredIds() throws {
        let (host, session) = makeHost()
        let queue = session.captures
        request(host.runtime)
        _ = try session.renderFrame(at: 0)
        let commands = queue.begin(width: 80, height: 60, maxDimension: 4)
        try #require(commands.count == 2)
        let handled = [UInt8(1)].withUnsafeBufferPointer {
            queue.finish(commands[0].token, format: .rgba8Unorm, bytes: $0)
        }
        #expect(handled)
        queue.discard(.deviceLost)
        #expect(!queue.fail(commands[1].token, .windowClosed))
        host.runtime.deliverCaptureAnswers(at: 0.1)
        let state = host.runtime.state
        #expect(state.resolved.count == 3)
        if case .failure(.unsupportedFormat) = state.frame {} else { Issue.record("invalid pixel buffer was accepted") }
        if case .failure(.deviceLost) = state.linear {} else { Issue.record("device loss was not reported") }
        if case .failure = state.subtree {} else { Issue.record("oversize subtree was not rejected") }
        session.finishGPU(false)
        session.cancelCaptures()
        #expect(!queue.enabled)
    }
}
