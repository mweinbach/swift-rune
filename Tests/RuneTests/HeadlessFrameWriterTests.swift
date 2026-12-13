import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Bounded headless frame writers", .serialized)
struct HeadlessFrameWriterTests {
    enum Failure: Error, Equatable { case frame, finish }

    private final class Capture: FrameSink, @unchecked Sendable {
        private let lock = NSLock()
        private var received = [CapturedFrame]()
        private var calls = [(ObjectIdentifier, String?)]()
        private var flushed = 0
        private let failure: Failure?

        init(_ failure: Failure? = nil) { self.failure = failure }
        var frames: [CapturedFrame] { lock.withLock { received } }
        var threads: [(ObjectIdentifier, String?)] { lock.withLock { calls } }
        var finishes: Int { lock.withLock { flushed } }

        func frame(_ frame: CapturedFrame) throws {
            lock.withLock {
                received.append(frame)
                calls.append((ObjectIdentifier(Thread.current), Thread.current.name))
            }
            if failure == .frame && frame.index == 1 { throw Failure.frame }
        }

        func finish() throws {
            lock.withLock {
                flushed += 1
                calls.append((ObjectIdentifier(Thread.current), Thread.current.name))
            }
            if failure == .finish { throw Failure.finish }
        }
    }

    private func write(_ writer: HeadlessFrameWriter, _ index: Int) throws {
        let pixels = [UInt8](repeating: UInt8(truncatingIfNeeded: index * 40 + 10), count: 4 * 3 * 4)
        try writer.write(Frame(width: 4, height: 3, rgba: pixels), scale: 2, index: index, timeS: Double(index) / 60)
    }

    @Test func orderedFramesAndFinishRunOnOneDedicatedWorker() throws {
        let sink = Capture()
        let caller = ObjectIdentifier(Thread.current)
        let writer = HeadlessFrameWriter(sink)
        for i in 0..<5 { try write(writer, i) }
        try writer.finish()
        try writer.finish()
        #expect(sink.finishes == 1)
        #expect(sink.threads.count == 6)
        #if !os(WASI)
        let worker = try #require(sink.threads.first?.0)
        #expect(worker != caller)
        for (id, name) in sink.threads {
            #expect(id == worker)
            #expect(name == "rune-frame-sink")
        }
        #endif
        #expect(sink.frames.count == 5)
        for (i, captured) in sink.frames.enumerated() {
            #expect(captured.index == i)
            #expect(captured.size.0 == 4 && captured.size.1 == 3 && captured.scale == 2)
            #expect(captured.timeS == Double(i) / 60)
            #expect(captured.rgba == [UInt8](repeating: UInt8(i * 40 + 10), count: 48))
        }
    }

    @Test func frameFailureStopsTheProducerAndSkipsFinish() throws {
        let sink = Capture(.frame)
        let writer = HeadlessFrameWriter(sink)
        var failure: Failure?
        for i in 0..<16 {
            do { try write(writer, i) }
            catch let error as Failure { failure = error; break }
        }
        #expect(failure == .frame)
        #expect(sink.frames.map(\.index) == [0, 1])
        #expect(sink.finishes == 0)
        try writer.finish()
        #expect(sink.finishes == 0)
    }

    @Test func finishFailurePropagatesExactlyOnce() throws {
        let sink = Capture(.finish)
        let writer = HeadlessFrameWriter(sink)
        try write(writer, 0)
        #expect(throws: Failure.finish) { try writer.finish() }
        try writer.finish()
        #expect(sink.finishes == 1)
    }

    @Test func droppingADeliveryDrainsButDoesNotFinalizeTheSink() throws {
        let sink = Capture()
        var writer: HeadlessFrameWriter? = HeadlessFrameWriter(sink)
        try write(try #require(writer), 0)
        writer = nil
        #expect(sink.frames.map(\.index) == [0])
        #expect(sink.finishes == 0)
    }

    @Test func closureReceivesCroppedFramesMatchingSimultaneousPNGOutput() throws {
        let sink = Capture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rune-writer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let args = try ToolingArgs.parseChecked(["--frames", "4", "--scale", "1", "--out", root.path,
                                                 "--crop", "crop", "--force-cpu"])
        let app = App<Void>(size: Vec2(18, 10), state: ()) { _, _ in
            el().sizeFull().bg(.white).child(el().key("crop").size(6, 4).bg(.black))
        }.onCapturedFrame { try sink.frame($0) }
        _ = try HeadlessRunner.run(app, args: args)
        #expect(sink.frames.count == 4)
        for f in sink.frames {
            #expect(f.width == 6 && f.height == 4)
            let file = root.appendingPathComponent(String(format: "frame_%04d.png", f.index))
            let image = try Frame.fromPNG(data: Data(contentsOf: file))
            #expect(f.rgba == image.rgba)
        }
    }

    @Test func stripChecksExtremeOffsetsMixedSizesAndShortPixels() throws {
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.cropsPx([[Float(Int.max), 0, 1, 1]], scale: 1, frameWidth: Int.max, frameHeight: 1)
        }
        let tile = Frame(width: 1, height: 1, rgba: [255, 0, 0, 255])
        let spare = try #require(HeadlessRunner.tiledStrip(frames: [tile, tile, tile], cols: 2, gap: 0))
        #expect(spare.pixel(x: 1, y: 1) == SIMD4(128, 128, 128, 255))
        #expect(HeadlessRunner.tiledStrip(frames: [tile, Frame(width: 2, height: 1, rgba: [])], cols: 2, gap: 0) == nil)
        #expect(HeadlessRunner.tiledStrip(frames: [Frame(width: 1, height: 1, rgba: [])], cols: 1, gap: 0) == nil)
        #expect(CapturePixelRect(x: 0, y: 0, width: 1, height: 1).padded([], sourceWidth: 1, sourceHeight: 1).isEmpty)
    }
}
