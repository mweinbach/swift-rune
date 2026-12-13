import Foundation
import Testing
@testable import Rune

@Suite("Native JSON frame log")
struct LiveFrameLogTests {
    private func runtime() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(240, 120), pixelScale: 2) { _, _ in
            el().sizeFull().bg(.white).key("root")
        }
    }

    @Test func unavailableCPUAndBackwardTimestampsAreSafe() {
        typealias Stamp = LiveFrameLog.Stamp
        let none = Stamp(wall: 11, cpu: nil)
        let some = Stamp(wall: 5, cpu: .init(nanoseconds: 900))
        #expect(none.cpuDelta(to: some) == nil)
        #expect(some.cpuDelta(to: none) == nil)
        #expect(none.cpuDelta(to: none) == nil)
        #expect(none.wallDelta(to: some) == 0)
        let later = Stamp(wall: 6, cpu: .init(nanoseconds: 920))
        #expect(some.rawDelta(to: later) == 20)
        #if canImport(Darwin) || os(Linux) || os(Android)
        #expect(some.cpuDelta(to: later) == 20)
        #endif
    }

    @Test func exclusiveNativeStagesAndInclusiveRuntimePhases() {
        typealias Stamp = LiveFrameLog.Stamp
        func at(_ offset: UInt64) -> Stamp { Stamp(wall: offset, cpu: nil) }
        let draw = LiveFrameLog.Frame(log: .init(), shaped: 0, entry: at(5))
        draw.record(.runtime, .begin, at: at(8))
        draw.record(.runtime, .end, at: at(21))
        draw.record(.acquire, .begin, at: at(22))
        draw.record(.acquire, .end, at: at(35))
        draw.record(.encode, .begin, at: at(35))
        draw.record(.upload, .begin, at: at(40))
        draw.record(.upload, .end, at: at(44))
        draw.record(.encode, .end, at: at(50))
        draw.record(.submit, .begin, at: at(50))
        draw.record(.submit, .end, at: at(59))
        draw.record(.present, .begin, at: at(59))
        draw.record(.present, .end, at: at(60))
        let row = draw.timings(at: at(61), phases: [0.05, .nan, 0, 0.25, -.infinity, -1])
        #expect(row["prebuild"] as? UInt64 == 3)
        #expect(row["build"] as? UInt64 == 14)
        #expect(row["acquire"] as? UInt64 == 13)
        #expect(row["upload"] as? UInt64 == 4)
        #expect(row["encode"] as? UInt64 == 11)
        #expect(row["submit"] as? UInt64 == 9)
        #expect(row["present"] as? UInt64 == 2)
        #expect(row["total"] as? UInt64 == 56)
        #expect(row["view"] as? UInt64 == 50_000)
        #expect(row["text"] as? UInt64 == 250_000)
        #expect(row["commit"] as? UInt64 == 0)
        #expect(row["cpu"] is NSNull)
        #expect(row["encode_cpu"] is NSNull)
        #expect(JSONSerialization.isValidJSONObject(row))
    }

    @Test func pacingAndBackpressurePersistThroughSkipsAndResetAfterDraw() throws {
        let runtime = runtime()
        let (_, rows) = try LiveFrameLog.captureFrames {
            let log = try #require(LiveFrameLog.current)
            for skip in [PacingSkip.stale, .stale, .targetGap, .submitGap, .drain] { log.pacingSkip(skip) }
            log.slotBusy()
            log.nextDrawableNil()
            log.nextDrawableNil()
            log.reconfigured()
            FrameRedraw(nil, runtime: runtime, liveWindow: true)?.skipped(.covered)
            FrameRedraw(nil, runtime: runtime, liveWindow: true)?.missed(.unconfigured)
            FrameRedraw(nil, runtime: runtime, liveWindow: true)?.skipped(.timeout)
            FrameRedraw(nil, runtime: runtime, liveWindow: true)?.unchanged(presentsAt: nil)
            for _ in 0..<2 {
                let attempt = try #require(FrameRedraw(nil, runtime: runtime, liveWindow: true))
                attempt.finish(runtime)
                attempt.end()
            }
        }
        try #require(rows.count == 2)
        let pacing = try #require(rows[0]["pacing_skip"] as? [String: UInt32])
        #expect(pacing == ["stale": 2, "target_gap": 1, "submit_gap": 1, "drain": 1])
        let missed = try #require(rows[0]["missed"] as? [String: UInt32])
        #expect(missed == ["occluded": 1, "timeout": 1, "outdated": 0, "unconfigured": 1,
                           "reconfigured": 1, "slot_busy": 1, "next_drawable_nil": 2])
        #expect(rows[1]["missed"] == nil)
        #expect(rows[1]["pacing_skip"] == nil)
    }

    @Test func capturesNativeActivityAndLeavesHeadlessConsumptionAlone() throws {
        let rt = runtime()
        let (_, rows) = try LiveFrameLog.captureFrames {
            let log = try #require(LiveFrameLog.current)
            var tx = Tx()
            for ms in [0.480, 0.015, 0.5] { tx.wakeAfter(ms, file: "Window", line: 9) }
            tx.wakeAtKey(WakeKey(2), 0.125, file: "Pane", line: 70)
            tx.requestPoll(file: "Pane", line: 71)
            tx.wakeAfterKey(WakeKey(3), .nan, file: "Pane", line: 72)
            var redraw = WindowRedraw.idle
            for _ in 0..<2 { _ = redraw.step(.ask(0.01), file: "Window", line: 21) }
            rt.hostInput(.pointer) {}
            log.wake(start: 18, end: 32)
            log.wake(start: 12, end: 11)
            FrameRedraw(nil, runtime: rt)?.finish(rt)
            let attempt = try #require(FrameRedraw(nil, runtime: rt, liveWindow: true))
            _ = FrameStageEmitter.withStage(.runtime) { rt.frame(at: 0) }
            rt.recordPresentedDamage([SIMD4(1, 2, 4, 6)])
            log.frame?.noteChange(SIMD4(2, 3, 5, 7))
            log.frame?.loopWhy = "dirty"
            attempt.finish(rt, moving: true)
            attempt.end()
            #expect(log.frame == nil)
        }
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(row["inputs"] as? UInt64 == 1)
        #expect(row["wakes"] as? UInt64 == 2)
        #expect(row["wake"] as? UInt64 == 14)
        #expect(row["asked"] as? [String] == ["Window:21"])
        #expect(row["wakers"] as? [String] == ["Window:9 15ms", "Pane:70 125ms", "Pane:71 0ms"])
        #expect(row["damage"] as? [[Int32]] == [[1, 2, 5, 8]])
        #expect(row["change"] as? [UInt32] == [2, 3, 5, 7])
        #expect(row["whole"] is NSNull)
        #expect(row["loop_why"] as? String == "dirty")
        #expect((row["next"] as? [String])?.contains("frame_move") == true)
        #expect((row["build"] as? UInt64 ?? 0) > 0)
        #expect((row["nodes"] as? Int ?? 0) > 0)
        #expect(JSONSerialization.isValidJSONObject(row))
        #if !os(WASI)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let sink = try #require(LiveFrameLog.Sink(path.path))
        sink.write(row)
        sink.write(row)
        let lines = try Data(contentsOf: path).split(separator: 10)
        #expect(lines.count == 2)
        for line in lines {
            let decoded = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
            #expect(decoded?["inputs"] as? Int == 1)
        }
        #endif
    }

    @Test func nestedCaptureRestoresTimerAndObserverOnThrow() throws {
        enum Stop: Error { case now }
        let rt = runtime()
        let previous = FrameProfiling.isEnabled
        var boundaries: [StageBoundary] = []
        let reports = FrameReports<Int>(trackSequence: true)
        let host = HostObservability(WindowObservability(onFrameStage: { stage in
            if stage.stage == .runtime { boundaries.append(stage.boundary) }
        }))
        var count = 0
        host.timer = { if $0.stage == .runtime { count += 1 } }
        reports.host = host
        let (_, captured) = try LiveFrameLog.captureFrames {
            let outer = try #require(LiveFrameLog.current)
            let draw = try #require(FrameRedraw(reports, runtime: rt, liveWindow: true))
            draw.suspend()
            #expect(outer.frame == nil)
            do {
                _ = try LiveFrameLog.captureFrames { () throws -> Void in
                    #expect(LiveFrameLog.current !== outer)
                    throw Stop.now
                }
            } catch Stop.now {}
            draw.resume()
            #expect(outer.frame != nil)
            #expect(LiveFrameLog.current === outer)
            FrameStageEmitter.withStage(.runtime) {}
            draw.finish(rt)
            draw.end()
        }
        #expect(captured.count == 1)
        #expect(boundaries == [.begin, .end])
        #expect(count == 2)
        #expect(FrameProfiling.isEnabled == previous)
    }
}
