// crates/rune/src/render/offscreen.rs
import Foundation
import Testing
@testable import Rune

@Suite("Offscreen GPU targets", .serialized)
struct OffscreenTargetTests {
    private let formats: [GpuTextureFormat] = [
        .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb, .rgb10a2Unorm, .rgba16Float
    ]

    private func renderer() throws -> OffscreenGPURenderer? {
        do { return try OffscreenGPURenderer() }
        catch {
            if ProcessInfo.processInfo.environment["RUNE_GL_CHECK_ERRORS"] == "1" { throw error }
            return nil
        }
    }

    private func runtime(_ color: Color = .white) -> Runtime<Color> {
        Runtime(state: color, viewport: Vec2(17, 9), pixelScale: 1) { color, _ in el().sizeFull().bg(color) }
    }

    @Test func renderOnlyTargetsDoNotReadBackAndRunBeforeSubmit() throws {
        guard let gpu = try renderer() else { return }
        let device = try GpuFrameDevice(gpu)
        for format in formats {
            let texture = try device.makeTexture(width: 17, height: 9, format: format)
            let target = try Offscreen.fromTexture(texture)
            #expect(!target.hasReadback && target.format == format)
            #expect(target.width == 17 && target.height == 9 && target.view === texture)
            var calls = 0
            let submission = try gpu.renderRuntimeToOffscreen(runtime(), target: target) { commands in
                #expect(commands.target === texture && !commands.committed)
                calls += 1
            }
            #expect(try submission.complete())
            #expect(try submission.complete(wait: false))
            #expect(calls == 1 && !target.hasReadback && target.intoTexture() === texture)
            #expect(throws: OffscreenRenderError.self) { try target.read() }
            #expect(throws: OffscreenRenderError.self) { try target.withReadback() }
        }
    }

    @Test func readbackMatchesNativeFormatWithUnpaddedRows() throws {
        guard let gpu = try renderer() else { return }
        let device = try GpuFrameDevice(gpu)
        for format in formats {
            let texture = try device.makeTexture(width: 17, height: 9, format: format,
                                                  usage: [.renderAttachment, .copySrc])
            let target = try Offscreen.fromTexture(texture).withReadback(device)
            #expect(target.hasReadback && target.format == format)
            let highDepth = format == .rgb10a2Unorm || format == .rgba16Float
            let color: Color = switch format {
            case .rgba16Float: .p3(1, 0, 0)
            case .rgb10a2Unorm: Color(r: 1, g: 0, b: 0.25)
            default: Color(r: 1, g: 0.25, b: 0)
            }
            let rt = runtime(color)
            rt.setSrgbBlend(!highDepth && format != .rgba8UnormSrgb && format != .bgra8UnormSrgb)
            try gpu.renderRuntimeToOffscreen(rt, target: target)
            let bytes = try target.read(device)
            #expect(bytes.count == 17 * 9 * (format == .rgba16Float ? 8 : 4))
            #expect(try texture.readRaw() == bytes)
            #expect(try target.read() == bytes)
            switch format {
            case .rgba16Float:
                let c = CapturePixels.unpackHalf(bytes, 0)
                #expect(c.x > 1.1 && c.y < -0.02 && abs(c.w - 1) < 0.01)
            case .rgb10a2Unorm:
                let packed = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
                #expect(packed & 1023 == 1023 && (packed >> 10) & 1023 == 0 && packed >> 30 == 3)
                let blue = Float((packed >> 20) & 1023) / 1023
                #expect(abs(blue - 0.25) < 0.01)
            default:
                let bgra = format == .bgra8Unorm || format == .bgra8UnormSrgb
                #expect(bytes[bgra ? 2 : 0] == 255 && bytes[bgra ? 0 : 2] == 0 && bytes[3] == 255)
                #expect(abs(Int(bytes[1]) - 137) <= 2, "\(format) green = \(bytes[1])")
            }
        }
    }

    @Test func ownedTargetReplacesUnreadCopyAndChecksDevice() throws {
        guard let gpu = try renderer() else { return }
        let device = try GpuFrameDevice(gpu)
        let invalid = try device.makeTexture(width: 17, height: 9, format: OFFSCREEN_FORMAT, usage: .copySrc)
        #expect(throws: OffscreenRenderError.self) { try Offscreen.fromTexture(invalid) }
        let target = try Offscreen(device: device, width: 17, height: 9)
        #expect(target.hasReadback && target.format == OFFSCREEN_FORMAT)
        #expect(try target.withReadback() === target)
        #expect(throws: OffscreenRenderError.self) { try target.read() }
        let other = try GpuFrameDevice(gpu)
        #expect(throws: OffscreenRenderError.self) { try target.withReadback(other) }
        try gpu.renderRuntimeToOffscreen(runtime(.white), target: target)
        try gpu.renderRuntimeToOffscreen(runtime(.black), target: target)
        #expect(throws: OffscreenRenderError.self) { try target.read(other) }
        #expect(try Array(target.read().prefix(4)) == [0, 0, 0, 255])
        try gpu.renderRuntimeToOffscreen(runtime(.white), target: target)
        #expect(try Array(target.read().prefix(4)) == [255, 255, 255, 255])
    }

    @Test func frameCaptureRequiresCopySourceButNotAnOffscreenReadbackSlot() throws {
        guard let gpu = try renderer() else { return }
        let device = try GpuFrameDevice(gpu)
        struct State {
            var result: Result<FramePixels, CaptureError>?
            var presented: PresentedOutcome?
        }
        for allowed in [false, true] {
            let texture = try device.makeTexture(width: 17, height: 9, format: OFFSCREEN_FORMAT,
                                                  usage: allowed ? [.renderAttachment, .copySrc] : .renderAttachment)
            let target = try Offscreen.fromTexture(texture)
            let rt = Runtime(state: State(), viewport: Vec2(17, 9), pixelScale: 1) { _, _ in el().sizeFull().bg(.white) }
            rt.update { _, tx in
                tx.captureFrame { (s: inout State, result, _) in s.result = result }
                tx.afterPresented { (s: inout State, outcome, _) in s.presented = outcome }
            }
            try gpu.renderRuntimeToOffscreen(rt, target: target)
            #expect(!target.hasReadback && !rt.hasPendingFrameCaptures)
            #expect(!rt.hasPendingAfterPresented)
            _ = rt.renderFrame(at: 0.1)
            #expect(rt.state.presented == .presented(nil))
            switch rt.state.result {
            case .failure(.unsupportedSurface): #expect(!allowed)
            case let .success(frame): #expect(allowed && frame.width == 17 && frame.height == 9)
            default: Issue.record("Expected frame data or an unsupported surface")
            }
        }
    }
}

extension OffscreenTargetTests {
    @MainActor @Test func retainedScrollUsesOneProjectionAndMatchesAnOrdinaryFrame() throws {
        guard let gpu = try renderer() else { return }
        func list(retained: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(128, 96), pixelScale: 1) { _, _ in
                let rows: [El<Void>] = (0..<20).map { index in
                    let color = index.isMultiple(of: 2) ? Color(r: 0.8, g: 0.3, b: 0.2) : .white
                    return el().key("row-\(index)").size(92, 24).bg(color)
                }
                let scroll: El<Void> = col().key("rows").absolute(x: 12, y: 12).size(96, 72)
                    .scroll().gap(2).children(rows)
                let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 520), initialY: 0))
                return el().sizeFull().bg(.black).child(retained ? scroll.retainedLayer(spec) : scroll)
                    .child(el().absolute(x: 96, y: 24).size(20, 16).bg(.black))
            }
        }
        let device = try GpuFrameDevice(gpu)
        let target = try Offscreen(device: device, width: 128, height: 96)
        let actual = list(retained: true), expected = list(retained: false)
        let other = try OffscreenGPURenderer()
        let reference = try Offscreen(device: GpuFrameDevice(other), width: 128, height: 96)
        #expect(throws: PoseRejectReason.noArmedLayer) {
            try gpu.armRetainedPoseToOffscreen(actual, target: target)
        }
        _ = try gpu.frame(actual, at: 0)
        try other.renderRuntimeToOffscreen(expected, target: reference)
        #expect(throws: PoseRejectReason.surfaceOrDeviceLost) {
            try gpu.armRetainedPoseToOffscreen(actual, target: reference)
        }
        let arm = try gpu.armRetainedPoseToOffscreen(actual, target: target)
        let initial = try target.read()
        #expect(try reference.read() == initial)
        let before = try #require(gpu.uploadFastPathSnapshot())
        for runtime in [actual, expected] {
            runtime.wheelEvent(WheelEvent(dy: -14, precise: true, notch: false, phase: .began, x: 64, y: 48),
                               now: 1 / 120)
        }
        let (plan, stats) = try gpu.stepRetainedPoseToOffscreen(actual, target: target)
        #expect(plan.encodedFrameId != arm.encodedFrameId && stats.wroteProjection)
        let after = try #require(gpu.uploadFastPathSnapshot())
        #expect(before.writeCalls == after.writeCalls && before.uploadedBytes == after.uploadedBytes)
        let pixels = try target.read()
        #expect(pixels != initial)
        try other.renderRuntimeToOffscreen(expected, target: reference, at: 1 / 120)
        #expect(try reference.read() == pixels)
    }
}

extension OffscreenTargetTests {
    @Test func returnedFrameAndCaptureShareTheDrawnPixelsAndPresentationAnswer() throws {
        guard let gpu = try renderer() else { return }
        struct State {
            var result: Result<FramePixels, CaptureError>?
            var presented: PresentedOutcome?
        }
        let rt = Runtime(state: State(), viewport: Vec2(23, 29), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black).child(el().absolute(x: 3, y: 5).size(16, 17).bg(.white).rotate(0.45))
        }
        rt.update { _, tx in
            tx.captureFrame { (s: inout State, result, _) in s.result = result }
            tx.afterPresented { (s: inout State, outcome, _) in s.presented = outcome }
        }
        let frame = try gpu.renderRuntimeToOffscreen(rt, at: 0)
        #expect(!rt.hasPendingAfterPresented && !rt.hasPendingFrameCaptures)
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.state.presented == .presented(nil))
        let result = try #require(rt.state.result)
        let pixels = try result.get()
        #expect(pixels.rgba == frame.rgba)
    }
}
