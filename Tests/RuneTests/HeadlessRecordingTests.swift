import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Pipelined headless output", .serialized)
struct HeadlessRecordingTests {
    private func clock(_ sink: CompanionFrameSink) -> App<Int> {
        App<Int>(size: Vec2(63, 29), state: 0) { counter, _ in
            let color = counter.isMultiple(of: 2)
                ? Color(r: 1, g: 0, b: 0, a: 1)
                : Color(r: 0, g: 1, b: 0, a: 1)
            return el().sizeFull().bg(.black)
                .child(el().key("light").absolute(x: 10, y: 6).size(37, 19).bg(color))
        }.poll { counter, now, _ in
            let tick = Int((now * 10).rounded())
            guard tick != counter else { return false }
            counter = tick
            return true
        }.frameSink(sink)
    }

    @Test func croppedFrameSinkReceivesOrderedPixelsAcrossRingWraps() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        for srgb in [true, false] {
            let sink = CompanionFrameSink()
            let args = try ToolingArgs.parseChecked(["--gpu", "--frames", "12", "--fps", "10", "--scale", "1",
                                                     "--crop", "light"])
            let output = try HeadlessRunner.run(clock(sink).srgbBlend(srgb), args: args)
            #expect(sink.finishes == 1)
            #expect(sink.frames.map(\.index) == Array(0..<12))
            for frame in sink.frames {
                #expect(abs(frame.timeS - Double(frame.index) / 10) < 1e-9)
                #expect(frame.width == 38 && frame.height == 20)
                let row = 9 * frame.width * 4
                let pixel = Array(frame.rgba[(row + 12)..<(row + 16)])
                let expected: [UInt8] = frame.index.isMultiple(of: 2) ? [255, 0, 0, 255] : [0, 255, 0, 255]
                #expect(pixel == expected)
            }
            #expect(output.finalFrame.rgba == sink.frames.last?.rgba)
        }
    }

    @Test func copyingAnImmediateSnapBetweenQueuedFramesNeverReordersTheClip() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rune-record-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let sink = CompanionFrameSink()
        let args = try ToolingArgs.parseChecked(["--gpu", "--first-pixels", "--frames", "10", "--fps", "10",
                                                 "--scale", "1", "--snap", file.path, "--at", "0.4"])
        let output = try HeadlessRunner.run(clock(sink), args: args)
        #expect(sink.finishes == 1)
        let frames = sink.frames
        try #require(frames.map(\.index) == Array(0..<10))
        let snap = try Frame.fromPNG(data: Data(contentsOf: file))
        #expect(snap.rgba == frames[4].rgba && output.finalFrame.rgba == snap.rgba)
        for frame in frames {
            let matches = frame.rgba == snap.rgba
            #expect(matches == frame.index.isMultiple(of: 2))
        }
    }

    @Test func inputOverlayIsLatchedWithTheMatchingFrame() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = CompanionFrameSink()
        let app = App<Void>(size: Vec2(160, 80), state: ()) { _, _ in el().sizeFull().bg(.black) }.frameSink(sink)
        let script = #"[{"type":"key","name":"Escape","t":0.2}]"#
        let args = try ToolingArgs.parseChecked(["--gpu", "--frames", "5", "--fps", "10", "--scale", "1",
                                                 "--script", script, "--keys", "--keys-theme", "light"])
        let output = try HeadlessRunner.run(app, args: args)
        let frames = sink.frames
        try #require(frames.map(\.index) == [0, 1, 2, 3, 4])
        #expect(frames[0].rgba == frames[1].rgba)
        #expect(frames[1].rgba != frames[2].rgba)
        #expect(frames[4].rgba != frames[0].rgba)
        #expect(frames[4].rgba == output.finalFrame.rgba)
    }

    private final class ClearingSink: GpuFrameSink, @unchecked Sendable {
        private(set) var completed = [Int]()

        func acquire(_ device: GpuFrameDevice, request: GpuFrameRequest) throws -> GpuFrameTexture {
            try device.makeTexture(request, extraUsage: [.copySrc, .copyDst])
        }

        func beforeSubmit(_ encoder: GpuFrameCommands, request: GpuFrameRequest) throws {
            let bytes = [UInt8](repeating: 255, count: request.width * request.height * 4)
            try encoder.upload(bytes, into: encoder.target)
        }

        func onComplete(_ frame: CapturedGpuFrame) throws {
            let result = try frame.texture.readRaw()
            #expect(result.allSatisfy { $0 == 255 })
            completed.append(frame.index)
        }
    }

    @Test func companionReadbackTakesTheImageBeforeConsumerCommands() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let gpu = ClearingSink()
        let cpu = CompanionFrameSink()
        let app = App<Void>(size: Vec2(16, 16), state: ()) { _, _ in el().sizeFull().bg(.black) }
        let args = try ToolingArgs.parseChecked(["--gpu", "--frames", "7", "--fps", "10", "--first-pixels",
                                                 "--scale", "1"])
        _ = try HeadlessRunner.run(app.frameSink(cpu).gpuFrameSink(gpu), args: args)
        #expect(cpu.frames.map(\.index) == Array(0..<7))
        #expect(gpu.completed == Array(0..<7))
        for frame in cpu.frames {
            #expect(frame.rgba.count == 16 * 16 * 4)
            #expect(Array(frame.rgba.prefix(4)) == [0, 0, 0, 255])
        }
    }

    @Test func replacementWindowDrainsOldDeviceCopiesBeforeNewDimensions() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = CompanionFrameSink()
        let next = App<Void>(size: Vec2(35, 27), state: ()) { _, _ in el().sizeFull().bg(.white) }
        let base = App<Void>(size: Vec2(23, 13), state: ()) { _, _ in el().sizeFull().bg(.black) }
        let first = base.frameSink(sink).onClose { _, _ in
            RuneMultiWindow.openWindow(AppWindowSpec.fromApp("capture", next))
            return true
        }
        let args = try ToolingArgs.parseChecked(["--gpu", "--frames", "6", "--fps", "10", "--scale", "1",
                                                 "--window", "capture", "--script",
                                                 #"[{"t":0.3,"window":"capture","close_request":true}]"#])
        let result = try RuneMultiWindow.runHeadless([
            AppWindowSpec.fromApp("main", base).boxed(), AppWindowSpec.fromApp("capture", first).boxed()
        ], args: args)
        #expect(result.frameCount == 6 && sink.finishes == 1)
        #expect(sink.frames.map(\.index) == Array(0..<6))
        #expect(sink.frames.map(\.width) == [23, 23, 23, 35, 35, 35])
        #expect(sink.frames.map(\.height) == [13, 13, 13, 27, 27, 27])
        #expect(sink.frames.map { $0.rgba[0] } == [0, 0, 0, 255, 255, 255])
    }
}
