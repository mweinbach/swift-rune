// crates/rune/src/tooling/trace/frame_tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Video decode charges in headless traces")
struct TraceVideoDecodeTests {
    private final class Trace {
        let writer = ToolingTraceWriter(path: "", viewport: Vec2(64, 64), fps: 60, scale: 1, traceAll: false)
        private(set) var frames: [[String: Any]] = []

        init() {
            writer.streamLines { [weak self] lines in
                for line in lines {
                    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                        Issue.record("Invalid frame JSON")
                        continue
                    }
                    if let quality = object["quality"] as? [String: Any] { self?.frames.append(quality) }
                }
            }
        }

        func record(_ runtime: Runtime<Void>, ms: Double) {
            writer.recordFrame(runtime: runtime, tMs: runtime.currentTime * 1000, cpuMs: ms)
        }

        var cpu: [Double?] { frames.map { $0["cpu_ms"] as? Double } }
        var decode: [Double?] { frames.map { $0["decode_ms"] as? Double } }
    }

    @Test func subtractsOnceClampsAtZeroAndOmitsMissingSamples() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in el().sizeFull() }
        let trace = Trace()
        for (i, sample) in [(4.5, 0.0), (15, 12.25), (3.25, 0), (7.5, 9)].enumerated() {
            _ = rt.frame(at: Double(i) / 60)
            rt.addVideoDecodeMs(sample.1)
            trace.record(rt, ms: sample.0)
            #expect(rt.videoDecodeMs == 0)
        }
        #expect(trace.cpu == [4.5, 2.75, 3.25, 0])
        #expect(trace.decode == [nil, 12.25, nil, 9])
        #expect(trace.frames.first?["decode_ms"] == nil)
    }

    @Test func sameTimestampSettlePassesAccumulateWithoutChargingTheNextFrame() {
        for production in [false, true] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in el().sizeFull() }
            func frame(_ t: Double) {
                if production { _ = rt.renderFrame(at: t) }
                else { _ = rt.frame(at: t) }
            }
            let trace = Trace()
            frame(0)
            rt.addVideoDecodeMs(7.5)
            frame(0)
            rt.addVideoDecodeMs(2.5)
            trace.record(rt, ms: 14)
            frame(1.0 / 60)
            frame(1.0 / 60)
            trace.record(rt, ms: 3)
            #expect(trace.cpu == [4, 3])
            #expect(trace.decode == [10, nil])
            rt.addVideoDecodeMs(12)
            frame(2.0 / 60)
            #expect(rt.videoDecodeMs == 0)
        }
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func aVirtualVideoChargesOnlyNewSamples() throws {
        let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
        try #require(clip.state == .ready)
        let rt = Runtime<Void>(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
            video(clip).size(32, 32)
        }
        let trace = Trace()
        clip.play()
        _ = rt.renderFrame(at: 0)
        trace.record(rt, ms: 16)
        _ = rt.renderFrame(at: 0.3)
        trace.record(rt, ms: 16)
        _ = rt.renderFrame(at: 0.3)
        trace.record(rt, ms: 16)
        try #require(trace.frames.count == 3)
        #expect((trace.decode[1] ?? 0) > 0)
        #expect(trace.decode[2] == nil)
    }
}
