import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Headless timeline resolution", .serialized)
struct HeadlessTimelineTests {
    private func timeline(_ flags: [String], _ steps: [ScriptStep] = []) throws -> HeadlessTimeline {
        try HeadlessTimeline(ToolingArgs.parseChecked(flags), steps: steps)
    }

    @Test func marksAreInertAndFirstEndMarkStopsDefaultMovie() throws {
        let steps = try HeadlessRunner.parseScript(jsonData: Data(#"""
        [
            {"t":0.5, "type":"tap", "x":1, "y":1},
            {"t":3.2, "type":"mark", "name":"end"},
            {"t":1.0, "type":"mark", "name":"end-card"}
        ]
        """#.utf8))
        let events = HeadlessRunner.headlessEvents(from: steps)
        #expect(events.count == 5)
        #expect(events.last?.event == .mark("end"))
        let snap = try timeline(["--snap", "a.png", "--at", "mark:end+0.5"], steps)
        #expect(snap.snapFrame == 222 && snap.frames == 0)
        let movie = try timeline(["--video", "a.mp4", "--start", "mark:end-card"], steps)
        #expect(movie.startFrame == 60 && movie.frames == 133 && movie.lastFrame == 192)
        #expect(try timeline(["--frames", "1", "--duration", "auto"], steps).frames == 1)
        let seconds = try timeline(["--video", "a.mp4", "--duration", "2", "--fps", "30"], steps)
        #expect(seconds.frames == 60 && seconds.lastFrame == 59)
        let tap = try timeline(["--video", "a.mp4"], Array(steps.prefix(3)))
        #expect(tap.frames == 96)
        do {
            _ = try timeline(["--at", "mark:intro"], steps)
            Issue.record("Resolved a mark that does not exist")
        } catch {
            #expect(error.localizedDescription == #"no mark "intro" in the script (marks: end-card, end)"#)
        }
        let repeated = steps + [ScriptStep(t: 4, position: .xy(0, 0), action: .mark("end"))]
        #expect(try timeline(["--duration", "auto"], repeated).frames == 193)
    }

    @Test func exactNamesWinOverOffsetsAndTheLastFlagWins() throws {
        let names = ["step-1", "end-card", "end+0.5", "step", "end"]
        let steps = names.enumerated().map { i, name in
            ScriptStep(t: Double(2 * i + 2), position: .xy(0, 0), action: .mark(name))
        }
        for (spec, frame) in [("step-1", 2000), ("step-1+0.25", 2250), ("step-1-0.5", 1500),
                              ("end+0.5", 6000), ("end-card-0.25", 3750),
                              ("end-1e-3", 9999), ("end+1e-3", 10001)] {
            let value = "mark:" + spec
            let range = try timeline(["--fps", "1000", "--start", value, "--at", value], steps)
            #expect(range.startFrame == frame && range.snapFrame == frame)
        }
        for spec in ["end+0.5s", "end-", "end+NaN", "end+inf", "end+1e999"] {
            do {
                _ = try timeline(["--at", "mark:" + spec], steps)
                Issue.record("Accepted invalid mark \(spec)")
            } catch {
                #expect(error.localizedDescription.contains("invalid mark time"))
                #expect(error.localizedDescription.contains("marks: step-1, end-card, end+0.5, step, end"))
            }
        }
        let range = try timeline(["--at", "mark:end", "--at", "1", "--start", "mark:step", "--start", "0"], steps)
        #expect(range.snapFrame == 60 && range.startFrame == 0)
    }

    @Test func capsClipDefaultSnapshotsAndCannotRoundPastARequiredCheckpoint() throws {
        let events = [ScriptStep(t: 50, position: .xy(0, 0), action: .mark("late"))]
        let range = try timeline(["--fps", "10", "--frames", "0", "--max-duration", "1.05"], events)
        #expect(range.snapFrame == 10 && range.lastFrame == 10)
        let slow = try timeline(["--fps", "0.5", "--duration", "10"])
        #expect(slow.frames == 5 && slow.dt == 2)
        for flags in [
            ["--fps", "10", "--at", "1.05", "--max-duration", "1.05"],
            ["--fps", "10", "--tree", "a.json", "--tree-at", "1.05", "--max-duration", "1.05"],
            ["--tree", "a.json", "--tree-at", "mark:late+1e100"],
            ["--start", "mark:late+1e100"], ["--at", "mark:late+1e100"],
        ] {
            #expect(throws: ToolingError.self) { try timeline(flags, events) }
        }
        #expect(throws: ToolingError.self) { try ToolingArgs.resolveMarkTime("", marks: [:]) }
    }

    @Test func markerIsOneMachineReadableLineWithMeasuredByteCount() throws {
        var first = HeadlessFirstPixels()
        first.stateReady()
        first.runtimeReady()
        first.preparingGPU()
        first.gpuReady()
        let data = try #require(first.marker(bytes: 768, frameCpuMs: 0.7, readbackStarted: RuneExecutionContext.hostUptime))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("rune-first-pixels ") && text.hasSuffix("\n"))
        let json = Data(text.dropFirst("rune-first-pixels ".count).utf8)
        let record = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(record["pixel_bytes"] as? Int == 768)
        #expect(record["frame_cpu_ms"] as? Double == 0.7)
        for key in ["state_ms", "runtime_ms", "headless_ms", "gpu_init_ms", "readback_ms"] {
            #expect(try #require(record[key] as? Double) >= 0)
        }
    }

    @Test func desktopPublishesBeforeBuildingThenWritesEveryOtherCompositeAndTracesSelectedWindow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-desktop-timeline-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        try Frame(width: 80, height: 60, rgba: [UInt8](repeating: 255, count: 80 * 60 * 4))
            .writePNG(to: file("backdrop.png"))
        final class Box { var initial: HeadlessRun? }
        let box = Box()
        let app = App("test", size: Vec2(48, 32), init: {
            box.initial = HeadlessRun.current
            return false
        }) { _, _ in el().sizeFull().bg(.white) }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--scale", "1", "--desktop", file("backdrop.png").path, "--fps", "10",
            "--start", "mark:begin", "--script", #"[{"t":0.1,"type":"mark","name":"begin"}]"#,
            "--frames", "3", "--out", file("frames").path, "--every", "2",
            "--strip", file("strip.png").path, "--cols", "2", "--trace", file("trace.jsonl").path,
        ])
        let output = try RuneMultiWindow.runHeadless([AppWindowSpec.fromApp("main", app).boxed()], args: args)
        let initial = try #require(box.initial)
        #expect(initial === HeadlessRun.current)
        #expect(initial.start == 0.1 && initial.frames == 3)
        #expect(abs(initial.end - 0.3) < 1e-7)
        #expect(initial.windowsAt(0.1).first?.key == "main")
        #expect(output.frameCount == 4)
        let frames = try FileManager.default.contentsOfDirectory(atPath: file("frames").path).sorted()
        #expect(frames == ["frame_0000.png", "frame_0002.png"])
        let strip = try Frame.fromPNG(data: Data(contentsOf: file("strip.png")))
        #expect(strip.width == 164 && strip.height == 60)
        let trace = try String(contentsOf: file("trace.jsonl"), encoding: .utf8).split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        #expect(trace.first?["width"] as? Int == 48)
        let times = trace.dropFirst().compactMap { $0["t"] as? Double }
        #expect(times == [0, 100, 200, 300])
    }
}
