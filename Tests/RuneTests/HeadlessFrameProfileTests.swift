import Foundation
import Testing
import RunePerf
@testable import Rune

@Suite("Headless frame profile", .serialized)
struct HeadlessFrameProfileTests {
    private func row(frame: Int = 0, cpu: Double?, viewCPU: Double) -> FrameProfileLog.Row {
        var phases = Array(repeating: 0.0, count: FRAME_PHASES * 2)
        phases[FRAME_PHASES + FramePhase.view.rawValue] = viewCPU
        return .init(frame: frame, commits: 1, phases: phases, updateMs: 1, encodeMs: 0.5, cpuMs: cpu)
    }

    @Test func missingReadingsDoNotBiasMeans() {
        let log = FrameProfileLog.open(path: nil)
        #expect(log.summary()["view_ms"] is NSNull)
        log.push(row(cpu: 10_000, viewCPU: 1_000))
        #expect(log.summary()["thread_cpu_ms"] as? Double == 10_000)
        log.push(row(cpu: nil, viewCPU: 0))
        #expect(log.summary()["thread_cpu_ms"] is NSNull)
        #expect(log.summary()["view_cpu_ms"] is NSNull)
        log.push(row(cpu: 1.5, viewCPU: 0.4))
        log.push(row(cpu: 2.5, viewCPU: 0.6))
        #expect(log.summary()["thread_cpu_ms"] as? Double == 2)
        #expect(log.summary()["view_cpu_ms"] as? Double == 0.5)
        log.push(row(cpu: nil, viewCPU: 0))
        #expect(log.summary()["thread_cpu_ms"] as? Double == 2)
        #expect(log.summary()["view_cpu_ms"] as? Double == 0.5)
        #expect(log.summary()["update_ms"] as? Double == 1)
        #expect(log.summary()["encode_submit_ms"] as? Double == 0.5)
    }

    @Test func logRowsAndClosingMemorySnapshot() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let log = FrameProfileLog.open(path: url.path, frames: .max)
        #expect(log.hasOpenStream)
        log.push(row(frame: 5, cpu: nil, viewCPU: 0.4))
        log.push(.init(frame: 6, commits: 0, shaped: 4, animating: true, totalMs: 2,
                       why: ["poll"], events: 2, allocations: 7, cpuMs: .nan))
        log.finish()
        #expect(log.lastError == nil && !log.hasOpenStream)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        try #require(lines.count == 3)
        let values = try lines.map { line in
            try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        #expect(values[0]["frame"] as? Int == 5 && values[0]["k"] as? Int == 0)
        #expect(values[0]["ms"] as? Double == 1.5)
        #expect(values[0]["cpu_ms"] is NSNull)
        #expect(values[0]["view_cpu"] as? Double == 0.4)
        #expect(values[0]["why"] as? [String] == [])
        #expect(values[1]["events"] as? Int == 2 && values[1]["allocations"] as? Int == 7)
        #expect(values[1]["why"] == nil && values[1]["cpu_ms"] is NSNull)
        #expect(values[2]["frames"] as? Int == 2 && values[2]["end"] as? Bool == true)
        for key in ["footprint", "footprint_peak", "resident", "heap_live"] {
            #expect(values[2].keys.contains(key))
        }
    }

    @Test func rawClockConversionIsDeferredAndSaturating() {
        let mark = ThreadCpuMark(nanoseconds: 1_000)
        #expect(HeadlessFrameProfile.frameCpuMs(nil, since: { _ in 1e6 }) == nil)
        #expect(HeadlessFrameProfile.frameCpuMs(mark, since: { _ in nil }) == nil)
        #expect(HeadlessFrameProfile.frameCpuMs(mark, since: { _ in 2.5e6 }) == 2.5)
        #expect(mark.rawDelta(to: .init(nanoseconds: 5)) == 0)
        #expect(mark.rawDelta(to: .init(nanoseconds: 4_000)) == 3_000)
    }

    @Test func allocationsOverlapInNestedScopesAndResetSeparatelyFromTimings() throws {
        let allocator = ProcessCountingAllocator()
        FrameProfiling.withRecording {
            _ = takeFrameAllocations()
            _ = takeFramePhases()
            measureFramePhase(.commit, counting: allocator) {
                allocator.recordAlloc(size: 100)
                measureFramePhase(.view, counting: allocator) {
                    allocator.recordAlloc(size: 900)
                    allocator.recordDealloc(size: 900)
                }
                allocator.recordDealloc(size: 100)
            }
            let phases = takeFramePhases()
            let traffic = takeFrameAllocations()
            #expect(phases[FramePhase.commit.rawValue] >= phases[FramePhase.view.rawValue])
            #expect(traffic.count == FRAME_PHASES)
            #expect(traffic[FramePhase.view.rawValue].requests == 1)
            #expect(traffic[FramePhase.view.rawValue].bytes == 900)
            #expect(traffic[FramePhase.commit.rawValue].requests == 2)
            #expect(traffic[FramePhase.commit.rawValue].bytes == 1_000)
            #expect(takeFrameAllocations().allSatisfy { $0.requests == 0 && $0.bytes == 0 })
        }
    }

    @Test func measuredRuntimeAndScopedReport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("frames.jsonl")
        let stderr = dir.appendingPathComponent("stderr")
        try Data().write(to: stderr)
        let sink = try FileHandle(forWritingTo: stderr)
        let runtime = Runtime(state: 0, viewport: Vec2(120, 80), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
        }
        try FrameProfiling.withRecording(false) {
            #expect(HeadlessFrameProfile(frames: 1, environment: [:]) == nil)
            let profile = try #require(HeadlessFrameProfile(frames: 1, environment: ["RUNE_FRAME_LOG": file.path]))
            #expect(FrameProfiling.isEnabled)
            profile.begin(runtime)
            _ = runtime.frame(at: 0)
            profile.updated(ms: 1, commitWhy: runtime.commitWhy)
            profile.finish(runtime, frame: 0, events: 2, animating: false)
            profile.report(to: sink)
            #expect(!FrameProfiling.isEnabled)
        }
        try sink.close()
        let text = try String(contentsOf: stderr, encoding: .utf8)
        #expect(text.hasPrefix("rune-frame-profile "))
        #expect(text.contains("\"update_ms\":1"))
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        try #require(lines.count == 2)
        let row = try #require(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(row["events"] as? Int == 2)
        #expect((row["commits"] as? Int ?? 0) > 0)
        #expect((row["why"] as? [String] ?? []).contains("dirty"))
    }

    /// Run in a fresh process to include host-driven profile setup and teardown.
    @Test func captureLoopRecordsScriptEvents() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNE_RUN_PROFILE_PROBE"] == "1", let path = env["RUNE_FRAME_LOG"] else { return }
        let app = App<Int>(size: Vec2(24, 20), state: 1) { _, _ in el().sizeFull() }.gpuBackend(.software)
        let args = try ToolingArgs.parseChecked(["--frames", "3", "--fps", "10",
            "--script", #"[{"type":"mark","t":0.1,"name":"mark"}]"#])
        for pool in [false, true] {
            if pool {
                _ = try HeadlessWindows.runPool([AnyWindowSpec(AppWindowSpec.fromApp("main", app))],
                    args: args) { ToolingError.invalidArgument("main missing") }
            } else {
                _ = try HeadlessRunner.run(app, args: args)
            }
            let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
            try #require(lines.count == 4)
            let values = try lines.map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
            #expect(values[0]["k"] as? Int == 0 && values[0]["events"] as? Int == 0)
            #expect(values[1]["k"] as? Int == 1 && values[1]["events"] as? Int == 1)
            #expect(values[2]["k"] as? Int == 2 && values[2]["events"] as? Int == 0)
            #expect(values[3]["frames"] as? Int == 3 && values[3]["end"] as? Bool == true)
        }
    }
}
