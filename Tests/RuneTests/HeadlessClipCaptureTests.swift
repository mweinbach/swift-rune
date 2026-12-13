import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Playground clip capture", .serialized)
struct HeadlessClipCaptureTests {
    @Test func cropUsesExactUTF8SelectorsOnStageAndInAWindow() throws {
        let runtime = Runtime(state: false, viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            el().key("playground-stage-1").size(200, 100)
                .child(el().key("e\u{301}").absolute(x: 14, y: 8).size(20, 16))
        }
        _ = runtime.frame(at: 0)
        for stage in [false, true] {
            var args = ToolingArgs()
            args.pixelScale = 1
            args.hasPlayground = stage
            args.cropKey = "e\u{301}"
            let rect = try HeadlessRunner.snapshotRect(runtime: runtime, args: args, width: 200, height: 100)
            #expect(rect == CapturePixelRect(x: 14, y: 8, width: 20, height: 16))
            args.cropKey = "\u{e9}"
            #expect(throws: ToolingError.self) {
                try HeadlessRunner.snapshotRect(runtime: runtime, args: args, width: 200, height: 100)
            }
        }
    }

    private func app() -> App<Bool> {
        App("capture", size: Vec2(600, 160), init: { false }) { _, _ in
            el().wFull().hFull().child(
                el().key("target").absolute(x: 7, y: 9).size(21, 13).bg(Color(r: 1, g: 1, b: 1, a: 1))
            )
        }.scene("Test/Delayed") { _, _ in }
    }

    private func story() -> App<Bool> {
        app().playground(PlaygroundHost<Bool>().enabled(true)
            .triggerPlay("Delayed", key: "r", label: "Replay") { _, play in
                play.after(1.2) { ready, _ in ready = true }
            }
            .variant("Delayed", name: "Default") { _, _ in })
    }

    private struct Output {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-clip-\(UUID().uuidString)")

        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func path(_ name: String) -> String { file(name).path }
        func png(_ name: String) throws -> Frame { try Frame.fromPNG(data: Data(contentsOf: file(name))) }
        func json(_ name: String = "clip.json") throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file(name))) as? [String: Any])
        }
        func trace() throws -> [[String: Any]] {
            try String(contentsOf: file("trace.jsonl"), encoding: .utf8).split(separator: "\n").map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
        }
        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    private final class Sink: FrameSink, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [CapturedFrame] = []
        var frames: [CapturedFrame] { lock.withLock { values } }
        func frame(_ frame: CapturedFrame) { lock.withLock { values.append(frame) } }
    }

    @Test func cropResolvesAfterLayoutAndPadsBothPixelDepths() throws {
        let runtime = app().headlessRuntime(size: Vec2(31, 23))
        _ = runtime.frame(at: 0)
        func rect(_ flags: [String], hasSink: Bool = false) throws -> [Int]? {
            let args = try ToolingArgs.parseChecked(["--scale", "1"] + flags)
            return try HeadlessRunner.clipRect(runtime: runtime, args: args, width: 31, height: 23,
                                               hasSink: hasSink)?.coordinates
        }
        #expect(try rect(["--video", "out.mp4", "--crop", "target"]) == [7, 9, 22, 14])
        #expect(try rect(["--frames", "2", "--crop", "target"]) == nil)
        #expect(try rect(["--frames", "2", "--crop", "target"], hasSink: true) == [7, 9, 22, 14])
        #expect(try rect(["--playground", "--video", "out.mp4"]) == nil)
        #expect(CapturePixelRect(x: 2, y: 3, width: 1, height: 1).even.coordinates == [2, 3, 2, 2])
        let corner = CapturePixelRect(x: 2, y: 2, width: 2, height: 2)
        for bpp in [4, 8] {
            let input = [UInt8](repeating: 255, count: 3 * 3 * bpp)
            let padded = corner.padded(input, sourceWidth: 3, sourceHeight: 3, bytesPerPixel: bpp)
            #expect(padded == [UInt8](repeating: 255, count: bpp) + [UInt8](repeating: 0, count: 3 * bpp))
            let outside = corner.padded([], sourceWidth: 0, sourceHeight: 0, bytesPerPixel: bpp)
            #expect(outside == [UInt8](repeating: 0, count: 4 * bpp))
        }
    }

    @Test func startWaitsForScriptedTargetAndLocksTraceHeader() throws {
        let output = Output()
        defer { output.remove() }
        let sink = Sink()
        let app = App<Bool>("late crop", size: Vec2(100, 60), init: { false }) { open, _ in
            var root: El<Bool> = el().wFull().hFull()
                .child(el().key("open").size(30, 30).onPress { $0 = true })
            if open {
                root = root.child(el().key("target").absolute(x: 40, y: 20).size(21, 13)
                    .bg(Color(r: 1, g: 1, b: 1, a: 1)))
            }
            return root
        }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--start", "0.4", "--frames", "2", "--fps", "10", "--scale", "1",
            "--script", #"[{"t":0.2,"type":"tap","key":"open"}]"#, "--crop", "target",
            "--out", output.path("frames"), "--trace", output.path("trace.jsonl"),
            "--clip-out", output.path("clip.json"),
        ])
        _ = try HeadlessRunner.run(app.frameSink(sink), args: args)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path("frames")).count == 2)
        #expect(sink.frames.map(\.index) == [0, 1])
        #expect(sink.frames.map(\.timeS) == [0.4, 0.5])
        for frame in sink.frames {
            let image = try output.png("frames/frame_000\(frame.index).png")
            #expect(image.width == 22 && image.height == 14)
            #expect(image.rgba == frame.rgba)
        }
        let clip = try output.json()
        #expect(clip["cropPx"] as? [Int] == [40, 20, 22, 14])
        let trace = try output.trace()
        let header = try #require(trace.first)
        #expect(header["cropPx"] as? [Int] == [40, 20, 22, 14])
        #expect(header["cropOriginPt"] as? [Double] == [40, 20])
        #expect(trace.compactMap { $0["t"] as? Double } == [400, 500])
    }

    @Test func delayedPlaybackIdleTailCropAndMetadata() throws {
        let output = Output()
        defer { output.remove() }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--playground", "Test/Delayed", "--crop", "target", "--fps", "10", "--scale", "1",
            "--until-idle", "0.2", "--max-duration", "4", "--out", output.path("frames"),
            "--strip", output.path("strip.png"), "--clip-out", output.path("clip.json"),
            "--trace", output.path("trace.jsonl"), "--snap", output.path("snap.png"), "--tree", output.path("tree.json"),
            "--script", #"[{"t":0.5,"type":"mark","name":"beat"}]"#,
        ])
        _ = try HeadlessRunner.run(story(), args: args)
        let clip = try output.json()
        let n = try #require(clip["framesWritten"] as? Int)
        #expect((15...40).contains(n))
        #expect(try #require(clip["idleAtFrame"] as? Int) >= 12)
        #expect(clip["pixelSize"] as? [Int] == [22, 14])
        let crop = try #require(clip["cropPx"] as? [Int])
        #expect(Array(crop.dropFirst(2)) == [22, 14])
        #expect(clip["fps"] as? Double == 10)
        #expect(clip["videoFps"] as? Double == 10)
        #expect(clip["durationSec"] as? Double == Double(n) / 10)
        let marks = try #require(clip["marks"] as? [[String: Any]])
        #expect(marks.count == 1)
        #expect(marks.first?["name"] as? String == "beat")
        #expect(marks.first?["timeSec"] as? Double == 0.5)
        #expect(marks.first?["frame"] as? Int == 5)
        #expect(clip["story"] as? String == "Test/Delayed")
        let p50 = try #require(clip["cpuMsP50"] as? Double)
        #expect(try #require(clip["cpuMsP95"] as? Double) >= p50)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path("frames")).count == n)
        let first = try output.png("frames/frame_0000.png")
        #expect(first.width == 22 && first.height == 14)
        let snap = try output.png("snap.png")
        #expect(snap.width == 21 && snap.height == 13)
        let tree = try output.json("tree.json")
        #expect(try #require(tree["t"] as? Double) < 4)
        let header = try #require(try output.trace().first)
        #expect(header["cropPx"] as? [Int] == crop)
        #expect(header["cropOriginPt"] as? [Double] == crop.prefix(2).map(Double.init))
    }

    @Test func repeatedTimerReachesExplicitCap() throws {
        func again(_: inout Bool, play: inout Play<Bool>) { play.after(0.2, again) }
        let pg = PlaygroundHost<Bool>().enabled(true).triggerPlay("Delayed", key: "r", label: "Replay", play: again)
        let output = Output()
        defer { output.remove() }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--playground", "Test/Delayed", "--fps", "10", "--scale", "1",
            "--out", output.path("frames"), "--until-idle", "0.1", "--max-duration", "0.5",
            "--clip-out", output.path("clip.json"),
        ])
        _ = try HeadlessRunner.run(app().playground(pg), args: args)
        let clip = try output.json()
        #expect(clip["framesWritten"] as? Int == 6)
        #expect(clip["idleAtFrame"] is NSNull)
    }

    @Test func idleRequiresAllEventsAndUninterruptedRest() {
        var clip = HeadlessClip()
        for frame in 0...6 {
            let done = clip.canStop(frame: frame, dt: 0.1, idle: frame != 3,
                                    scriptDone: frame != 1, tail: frame == 0 ? 0 : 0.2)
            #expect(done == (frame == 6))
        }
    }

    @Test func capsKeepCheckpointsAndRejectEmptyVideo() throws {
        func count(_ flags: [String]) throws -> Int? {
            let args = try ToolingArgs.parseChecked(["--fps", "10"] + flags)
            let steps = [ScriptStep(t: 40, position: .xy(0, 0), action: .mark("late"))]
            return try HeadlessTimeline(args, steps: steps).outputCount
        }
        #expect(try count(["--until-idle", "0.2", "--max-duration", "1.25"]) == 13)
        #expect(try count(["--until-idle", "0.2"]) == 301)
        #expect(try count(["--until-idle", "0", "--at", "40"]) == 401)
        #expect(try count(["--until-idle", "0", "--tree", "tree.json", "--tree-at", "45"]) == 451)
        #expect(try count(["--until-idle", "0", "--start", "40", "--video", "clip.mp4"]) == 1)
        #expect(try count(["--max-duration", "0.5", "--frames", "100"]) == 6)
        for flag in ["--start", "--at", "--tree-at"] {
            var flags = ["--max-duration", "1", flag, "2"]
            if flag == "--tree-at" { flags += ["--tree", "tree.json"] }
            do {
                _ = try count(flags)
                Issue.record("accepted excluded checkpoint \(flag)")
            } catch { #expect(String(describing: error).contains(flag)) }
        }
        #expect(throws: ToolingError.self) { try count(["--max-duration", "30", "--start", "mark:late"]) }
        do {
            _ = try count(["--video", "clip.mp4", "--frames", "0"])
            Issue.record("accepted an empty video")
        } catch { #expect(String(describing: error).contains("at least one frame")) }
    }

    @Test func earlySnapshotKeepsChromeAndPlacementInNestedTree() throws {
        let output = Output()
        defer { output.remove() }
        var captures: [Frame] = []
        for (name, timing) in [("early", ["--until-idle", "0"]), ("fixed", ["--at", "0.1"])] {
            let app = App<Bool>("chrome", size: Vec2(120, 60), init: { false }) { _, _ in
                el().wFull().hFull().bg(Color(r: 0, g: 0, b: 0, a: 1))
            }.chrome(Chrome(fullSizeContent: true, trafficLights: (16, 12), dragRegions: true, borderless: false))
            app.handle().place(.primary, placement: .rect(.init(left: 30, top: 40, right: 150, bottom: 100)))
            let args = try ToolingArgs.parseChecked([
                "--force-cpu", "--snap", output.path("\(name).png"), "--tree", output.path("\(name)/sub/tree.json"),
                "--scale", "1", "--fps", "10", "--chrome",
            ] + timing)
            _ = try HeadlessRunner.run(app, args: args)
            let tree = try output.json("\(name)/sub/tree.json")
            let placed = try #require(tree["placed"] as? [String: Any])
            #expect(placed["frame"] as? [Double] == [30, 40, 120, 60])
            #expect(try #require(tree["t"] as? Double) < 1)
            captures.append(try output.png("\(name).png"))
        }
        #expect(captures.first?.rgba == captures.last?.rgba)
        let pixels = try #require(captures.first?.rgba)
        #expect(stride(from: 0, to: pixels.count, by: 4).contains { index in
            pixels[index] > 200 && pixels[index + 1] < 120 && pixels[index + 2] < 120
        })
    }

    @Test func idleWaitsForChainedLayoutActions() throws {
        let output = Output()
        defer { output.remove() }
        let app = App<Int>("layout chain", size: Vec2(100, 60), init: { 0 }) { n, _ in
            var root: El<Int> = el().wFull().hFull()
            for i in 0...min(n, 3) {
                root = root.child(el().key("step-\(i)").size(10, 10)
                    .onDrawnLayout { s, _ in s = max(s, i + 1) })
            }
            return root
        }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--until-idle", "0", "--max-duration", "2", "--fps", "10", "--scale", "1",
            "--tree", output.path("tree.json"),
        ])
        _ = try HeadlessRunner.run(app, args: args)
        let tree = try output.json("tree.json")
        let elements = try #require(tree["elements"] as? [[String: Any]])
        #expect(elements.contains { $0["key"] as? String == "step-3" })
        #expect(try #require(tree["t"] as? Double) < 2)
    }

    private func host(
        _ app: App<Bool>, args: ToolingArgs, selected: Bool = true, applyScene: Bool = true
    ) throws -> HeadlessHostedWindow<Bool> {
        let config = HeadlessPoolWindowConfig(args: args, selected: selected, applyScene: applyScene,
                                              scale: 2, dark: true, wake: HeadlessWakeSignal())
        let spec = AppWindowSpec.fromApp("main", app)
        let window = try spec.boxed().intoHeadless(config)
        return try #require(window as? HeadlessHostedWindow<Bool>)
    }

    @Test func pendingHandleUpdateInterruptsIdleBeforeDrain() throws {
        let app = app()
        let handle = app.handle()
        let win = try host(app, args: ToolingArgs())
        for _ in 0..<3 { _ = win.runtime.frame(at: 0) }
        #expect(win.idle)
        handle.update { state, _ in state = true }
        #expect(!win.runtime.hasPendingCommit)
        #expect(win.pending)
        #expect(!win.idle)
    }

    @Test func stageSizesSelectedSceneWindowAroundPlaygroundColumns() throws {
        func make(_ enabled: Bool? = true, custom: Bool = false) -> App<Bool> {
            guard let enabled else { return app() }
            var pg = PlaygroundHost<Bool>().enabled(enabled).stage("Delayed", .fill)
            if custom { pg = pg.widths(load: { (240, 310) }, save: { _, _ in }) }
            return app().playground(pg)
        }
        func parse(_ flags: [String]) throws -> ToolingArgs {
            try ToolingArgs.parseChecked(["--force-cpu", "--playground", "Test/Delayed", "--scale", "2"] + flags)
        }
        let large = try parse(["--stage", "840x900", "--snap", "out.png"])
        let legacy = try parse(["--size", "1306x900", "--snap", "out.png"])
        let small = try parse(["--stage", "120x200", "--snap", "out.png"])
        let full = try parse(["--stage", "840x900", "--whole-window", "--snap", "out.png"])
        let clip = try parse(["--stage", "840x900", "--stage-only", "--out", "frames"])
        let cases: [(ToolingArgs, Bool, Vec2, [Int]?)] = [
            (large, false, Vec2(1306, 900), [402, 0, 1680, 1800]),
            (legacy, false, Vec2(1306, 900), [402, 0, 1680, 1800]),
            (full, false, Vec2(1306, 900), nil),
            (clip, false, Vec2(1306, 900), [402, 0, 1680, 1800]),
            (large, true, Vec2(1392, 900), [482, 0, 1680, 1800]),
            (small, true, Vec2(452, 200), [302, 0, 240, 400]),
        ]
        for (args, custom, size, rect) in cases {
            let win = try host(make(custom: custom), args: args)
            _ = win.runtime.frame(at: 0)
            #expect(win.viewport == size)
            let width = Int(size.x * 2), height = Int(size.y * 2)
            let crop = args.stageOnly
                ? try HeadlessRunner.clipRect(runtime: win.runtime, args: args, width: width, height: height)
                : try HeadlessRunner.snapshotRect(runtime: win.runtime, args: args, width: width, height: height)
            #expect(crop?.coordinates == rect)
        }
        for enabled: Bool? in [nil, false] {
            let win = try host(make(enabled), args: large)
            #expect(win.viewport == Vec2(600, 160))
        }
        for (selected, applyScene) in [(false, true), (true, false), (false, false)] {
            let win = try host(make(), args: large, selected: selected, applyScene: applyScene)
            #expect(win.viewport == Vec2(600, 160))
        }
    }

    @Test func dynamicallyOpenedWindowEmitsCroppedStripTraceAndVideoMetadata() throws {
        let output = Output()
        defer { output.remove() }
        let main = app().scene("popout") { _, _ in
            let popout = AppSpec<Bool>(size: Vec2(64, 32), state: false) { _, _ in
                el().sizeFull().child(el().key("second").absolute(x: 5, y: 3).size(21, 13).bg(.white))
            }
            RuneMultiWindow.openWindow(AppWindowSpec(key: "popout", app: popout))
        }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--scene", "popout", "--window", "popout", "--crop", "second",
            "--shutter", "4:180", "--fps", "10", "--scale", "1", "--frames", "2",
            "--out", output.path("frames"), "--strip", output.path("strip.png"), "--cols", "2",
            "--clip-out", output.path("clip.json"), "--trace", output.path("trace.jsonl"),
            "--snap", output.path("snap.png"),
        ])
        let result = try HeadlessRunner.run(main, args: args)
        #expect(result.frameCount == 2)
        #expect(result.windowKeys.contains("popout"))
        let strip = try output.png("strip.png")
        #expect(strip.width == 48 && strip.height == 14)
        let snap = try output.png("snap.png")
        #expect(snap.width == 21 && snap.height == 13)
        #expect(try output.trace().first?["cropPx"] as? [Int] == [5, 3, 22, 14])
        #expect(try output.json()["pixelSize"] as? [Int] == [22, 14])
    }

    #if os(Linux) || os(macOS) || os(Windows)
    @Test func videoCropProducesEvenKeyFramesAtRequestedContainerRate() throws {
        guard let ffprobe = RuneExecutableSearch.find("ffprobe"),
              ToolingVideoEncoder.findFFmpegOnPath() != nil else { return }
        let output = Output()
        defer { output.remove() }
        let cases: [(String, [String], [Int])] = [
            ("whole", [], [600, 160]), ("stage", ["--stage-only"], [200, 160]),
            ("key", ["--crop", "target"], [22, 14]),
        ]
        for (name, flags, size) in cases {
            let path = output.path(name + ".mp4")
            let args = try ToolingArgs.parseChecked([
                "--force-cpu", "--playground", "Test/Delayed", "--video", path,
                "--clip-out", output.path("clip.json"), "--fps", "240", "--scale", "1",
                "--video-fps", "60", "--seekable", "--frames", "4",
            ] + flags)
            _ = try HeadlessRunner.run(story(), args: args)
            let probe = Process()
            probe.executableURL = URL(fileURLWithPath: ffprobe)
            probe.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries",
                               "stream=width,height,r_frame_rate,nb_frames,duration:frame=key_frame",
                               "-of", "json", path]
            let pipe = Pipe()
            probe.standardOutput = pipe
            try probe.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            probe.waitUntilExit()
            #expect(probe.terminationStatus == 0)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let stream = try #require((json["streams"] as? [[String: Any]])?.first)
            #expect(stream["width"] as? Int == size[0])
            #expect(stream["height"] as? Int == size[1])
            #expect(stream["r_frame_rate"] as? String == "60/1")
            #expect(stream["nb_frames"] as? String == "4")
            let frames = try #require(json["frames"] as? [[String: Any]])
            #expect(frames.count == 4)
            #expect(frames.allSatisfy { $0["key_frame"] as? Int == 1 })
            let meta = try output.json()
            #expect(meta["framesWritten"] as? Int == 4)
            // Decode the full-precision Double directly. NSNumber may first
            // pass through an NSDecimalNumber when reading long fractions.
            struct Timing: Decodable { let durationSec: Double }
            let timing = try JSONDecoder().decode(Timing.self, from: Data(contentsOf: output.file("clip.json")))
            #expect(timing.durationSec == 4.0 / 60.0)
            #expect(meta["pixelSize"] as? [Int] == size)
        }
    }
    #endif
}
