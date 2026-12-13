import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
import Testing
@testable import Rune

@Suite("Headless layout settling and readiness", .serialized)
struct HeadlessSettleTests {
    private typealias Outcome = HeadlessRunner.SettleOutcome

    private func headlessRuntime<State>(
        state: State, viewport: Vec2, view: @escaping Runtime<State>.ViewFn
    ) -> Runtime<State> {
        let runtime = Runtime(state: state, viewport: viewport, pixelScale: 1, view: view)
        runtime.prepareForHeadlessFrames()
        return runtime
    }

    private func captureFrames(_ flags: String, hasSink: Bool = false) throws -> [Int] {
        let args = try ToolingArgs.parseChecked(flags.split(separator: " ").map(String.init) + ["--settle"])
        let timeline = try HeadlessTimeline(args, steps: [])
        return (0...timeline.lastFrame).filter { timeline.shouldSettle(frame: $0, args: args, hasSink: hasSink) }
    }

    #if canImport(Dispatch)
    @Test func settleWaitsUntilPollTakesALandedLatestAnswer() throws {
        struct State {
            let answer = Latest<String>()
            var loaded: String?
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let landed = DispatchSemaphore(value: 0)
        var kicked = false
        let app = App<State>(size: Vec2(32, 32), state: State()) { state, _ in
            el().key(state.loaded == nil ? "latest-loading" : "latest-loaded").sizeFull()
        }.setup { state, waker in
            state.answer.setWaker {
                waker.wake()
                landed.signal()
            }
        }.poll { state, _, tx in
            guard let answer = state.answer.take() else { return false }
            state.loaded = answer
            tx.instant()
            return true
        }.settleReady(timeout: 2) { state in
            if !kicked {
                kicked = true
                state.answer.request(()) { _ in "loaded" }
                // Completion and consumption are separate. Freeze this exact
                // gap before testing readiness so the race is deterministic.
                let ready = landed.wait(timeout: .now() + 5)
                #expect(ready == .success)
                #expect(!state.answer.isPending && state.answer.hasReady && state.answer.isBusy)
                #expect(state.loaded == nil)
            }
            return !state.answer.isBusy
        }
        let args = try ToolingArgs.parseChecked(["--tree", file.path, "--scale", "1", "--settle"])
        let result = try HeadlessRunner.run(app, args: args)
        let raw = try JSONSerialization.jsonObject(with: result.treeJSON) as? [String: Any]
        let settle = try #require(raw?["settle"] as? [String: Any])
        #expect(settle["ready"] as? Bool == true)
        #expect(settle["timedOut"] as? Bool == false)
        #expect(String(decoding: result.treeJSON, as: UTF8.self).contains("latest-loaded"))
    }
    #endif

    @Test func settlesOnlyFramesWithRequestedOutputs() throws {
        #expect(try captureFrames("--snap a.png --at 0.3 --fps 10") == [3])
        #expect(try captureFrames("--tree a.json --tree-at 0.1,0.3 --fps 10") == [0, 1, 3])
        #expect(try captureFrames("--video a.mp4 --frames 4") == [0, 1, 2, 3])
        #expect(try captureFrames("--video a.mp4 --start 0.2 --frames 3 --fps 10") == [2, 3, 4])
        #expect(try captureFrames("--video a.mp4 --duration 0.3 --fps 10") == [0, 1, 2])
        #expect(try captureFrames("--out dir --frames 4") == [0, 1, 2, 3])
        #expect(try captureFrames("--out dir --frames 4 --every 2") == [0, 2])
        #expect(try captureFrames("--strip s.png --frames 4 --every 2") == [0, 2])
        #expect(try captureFrames("--out dir --frames 4 --every 2 --tree t.json") == [0, 2, 3])
        #expect(try captureFrames("--video a.mp4 --out dir --frames 4 --every 2") == [0, 1, 2, 3])
        #expect(try captureFrames("--out dir --frames 4 --every 2", hasSink: true) == [0, 1, 2, 3])
        #expect(try captureFrames("--frames 3") == [0, 1, 2])
        #expect(try captureFrames("--frames 3 --start 0.2 --fps 10") == [2, 3, 4])
        #expect(try captureFrames("--frames 0").isEmpty)
        #expect(try captureFrames("--frames 0 --snap a.png") == [0])
        #expect(try captureFrames("--duration 0.3 --fps 10 --snap a.png") == [2])
    }

    @Test func preciseWaitsAndSummary() throws {
        var summary = HeadlessSettleSummary()
        #expect(summary.timeoutSummaryLine == nil)
        #expect(summary.json == nil)
        summary.record(Outcome(ready: true, timedOut: false, waitMs: 4.2504))
        summary.record(Outcome(ready: true, timedOut: false, waitMs: 1.5004))
        #expect(summary.timeoutSummaryLine == nil)
        #expect(summary.json?["frames"] as? Int == 2)
        summary.record(Outcome(ready: false, timedOut: true, waitMs: 25.125))
        #expect(summary.timeoutSummaryLine == "rune: --settle timed out on 1 of 3 frame(s) (total wait 30.9 ms, max 25.1 ms)")
        let json = try #require(summary.json)
        #expect(json["frames"] as? Int == 3)
        #expect(json["timeouts"] as? Int == 1)
        #expect(json["maxWaitMs"] as? Double == 25.125)
        #expect(json["totalWaitMs"] as? Double == 30.876)
    }

    @Test func zeroTimeoutDrainsOnceAndPaintsPublishedState() {
        var calls: [String] = []
        var ready = false
        let result = HeadlessRunner.waitUntilReady({ ready }, timeout: 0, wake: HeadlessWakeSignal()) {
            calls.append("drain")
        } paint: {
            calls.append("paint")
            ready = true
        }
        #expect(result.ready && !result.timedOut)
        #expect(calls == ["drain", "paint", "drain", "paint"])
        calls.removeAll()
        let result2 = HeadlessRunner.waitUntilReady({ ready }, timeout: 0, wake: HeadlessWakeSignal()) {
            calls.append("drain")
        } paint: { calls.append("paint") }
        #expect(result2.waitMs == 0 && result2.ready && calls.isEmpty)
    }

    @Test func idlePassDoesNoWork() {
        let runtime = headlessRuntime(state: 0, viewport: Vec2(32, 20)) { _, _ in el().sizeFull() }
        _ = runtime.frame(at: 0)
        let commits = runtime.commitCount
        let result = runtime.settleLayoutPasses()
        #expect(result.passes == 0 && result.animating == nil)
        #expect(runtime.commitCount == commits)
    }

    @Test func derivedWidthAndVirtualRowGeometryWaitForTheSettleTurn() {
        struct State {
            var width: Float = 0
            var heights: [Float] = [0, 0, 0]
        }
        let runtime = headlessRuntime(state: State(), viewport: Vec2(200, 220)) { state, _ in
            let header: El<State> = el().wFull().h(30)
                .onLayout { state, rect in state.width = rect[2] }
            let rows: El<State> = col().key("rows").wFull().growth()
                .virtualRows(count: 3, estimatedRowHeight: 16, key: { _, i in "row-\(i)" }) { model, i in
                    col().wFull().child(el().key("probe-\(i)").wFull().h(Float(i + 1) * 20)
                        .onLayoutTx { state, rect, _ in state.heights[i] = rect[3] })
                        .child(el().key("badge-\(i)").w(model.heights[i]).h(10))
                }
            return col().sizeFull().child(header)
                .child(el().key("bar").size(state.width * 0.5, 20))
                .child(col().wFull().h(150).scroll().child(rows))
        }
        func width(_ key: String) -> Float? { runtime.elements().first { $0.key == key }?.rect[2] }
        _ = runtime.frame(at: 0)
        #expect(width("bar") == 0 && width("badge-2") == 0)
        #expect(runtime.state.heights == [0, 0, 0])
        let passes = runtime.settleLayoutPasses().passes
        #expect((1...3).contains(passes))
        #expect(runtime.currentTime == 0)
        #expect(runtime.state.heights == [20, 40, 60])
        #expect(runtime.state.width == 200)
        #expect(width("bar") == 100)
        #expect(width("badge-2") == 60)
    }

    @Test func screenDrawnAndVisibleReportsAndBindingReachOneZeroTimePaint() throws {
        struct State {
            var screenX: Float = 0
            var drawnHeight: Float = 0
            var seen = false
            var ring = Live(MotionRect.zero)
        }
        let runtime = headlessRuntime(state: State(), viewport: Vec2(240, 160)) { state, _ in
            col().sizeFull()
                .child(el().size(120, 44).drawnRectInto(state.ring)
                    .onScreenLayout { state, r in state.screenX = r[0] }
                    .onDrawnLayout { state, r in state.drawnHeight = r[3] }
                    .onVisible { state, visible, _ in state.seen = visible })
                .child(el().key("mirror").size(state.screenX, state.drawnHeight))
                .child(el().key("ring").pin(top: 0, left: 0).liveRect(state.ring.binding))
        }
        runtime.setWindowOrigin(Vec2(50, 60))
        _ = runtime.frame(at: 0)
        #expect(!runtime.state.seen)
        #expect(runtime.elements().first { $0.key == "mirror" }?.rect[2] == 0)
        let passes = runtime.settleLayoutPasses().passes
        #expect(passes == 1 && runtime.currentTime == 0)
        #expect(runtime.state.seen && runtime.state.screenX == 50 && runtime.state.drawnHeight == 44)
        let elements = runtime.elements()
        #expect(elements.first { $0.key == "mirror" }?.rect == [0, 44, 50, 44])
        #expect(elements.first { $0.key == "ring" }?.rect == [0, 0, 120, 44])
    }

    @Test func liveOnlyGeometryUpdatesOnceWithoutAnotherCommit() {
        struct State {
            var calls = 0
            var bar = Live(MotionRect.zero)
        }
        let runtime = headlessRuntime(state: State(), viewport: Vec2(200, 100)) { state, _ in
            col().sizeFull()
                .child(el().size(150, 20).onLayoutTx { state, r, tx in
                    state.calls += 1
                    _ = state.bar.set(MotionRect(left: 0, top: 20, right: r[2], bottom: 40))
                    tx.liveOnly()
                })
                .child(el().key("bar").pin(top: 0, left: 0).liveRect(state.bar.binding))
        }
        _ = runtime.frame(at: 0)
        let commits = runtime.commitCount
        #expect(runtime.settleLayoutPasses().passes == 1)
        #expect(runtime.commitCount == commits && runtime.state.calls == 1)
        #expect(runtime.elements().first { $0.key == "bar" }?.rect == [0, 20, 150, 20])
    }

    @Test func chainedCallbacksConvergeBeforeFeedbackCap() {
        struct State { var a: Float = 0; var b: Float = 0 }
        let runtime = headlessRuntime(state: State(), viewport: Vec2(200, 100)) { state, _ in
            col().sizeFull()
                .child(el().size(120, 20).onLayout { state, r in state.a = r[2] })
                .child(el().size(state.a, 20).onLayoutTx { state, r, _ in state.b = r[2] })
                .child(el().key("c").size(state.b, 20))
        }
        _ = runtime.frame(at: 0.2)
        #expect(runtime.settleLayoutPasses().passes == 2)
        #expect(runtime.elements().first { $0.key == "c" }?.rect[2] == 120)
        #expect(!runtime.layoutSettlePending)
        #expect(runtime.currentTime == 0.2)
    }

    @Test func feedbackStopsAtThreeExtraPasses() {
        let runtime = headlessRuntime(state: 0, viewport: Vec2(200, 100)) { count, _ in
            el().sizeFull().child(el().key("oscillator").size(100, count % 2 == 1 ? 48 : 24)
                .onLayout { state, _ in state += 1 })
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.settleLayoutPasses().passes == 3)
        #expect(runtime.state == 3)
        #expect(runtime.elements().first { $0.key == "oscillator" }?.rect[3] == 48)
        #expect(runtime.currentTime == 0)
    }

    @Test func timeoutCountsEveryCapturedFrameAndReportsWithoutClip() throws {
        let app = App<Int>(size: Vec2(16, 16), state: 0) { _, _ in el().sizeFull() }
            .poll { state, now, _ in
                let index = Int((now * 10).rounded())
                guard state != index else { return false }
                state = index
                return true
            }.gpuBackend(.software).settleReady(timeout: 0) { $0 != 1 }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("report.json")
        for save in [false, true] {
            let args = try ToolingArgs.parseChecked(["--frames", "3", "--settle", "--fps", "10"] + (save ? ["--clip-out", clip.path] : []))
            let log = dir.appendingPathComponent("stderr")
            try Data().write(to: log)
            let handle = try FileHandle(forWritingTo: log)
            let output = try HeadlessWindows.runPool([AnyWindowSpec(AppWindowSpec.fromApp("main", app))],
                args: args, standardError: handle) { ToolingError.invalidArgument("main missing") }
            try handle.close()
            #expect(output.frameCount == 3)
            let lines = try String(contentsOf: log, encoding: .utf8)
            #expect(lines.contains("timed out on frame 1 (t=0.100s)"))
            #expect(lines.contains("timed out on 1 of 3 frame(s)"))
        }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: clip)) as? [String: Any]
        let summary = try #require(object?["settle"] as? [String: Any])
        #expect(summary["frames"] as? Int == 3 && summary["timeouts"] as? Int == 1)
    }

    @Test func treeAndSnapSeeOnlyRequestedFrameZeroLayoutPasses() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for settle in [false, true] {
            let app = App<Float>(size: Vec2(64, 40), state: 0) { width, _ in
                el().sizeFull().bg(.black).onLayout { state, rect in state = rect[2] }
                    .child(el().size(width, 40).key("fill").bg(.white))
            }.gpuBackend(.software)
            let snap = dir.appendingPathComponent("out.png")
            let tree = dir.appendingPathComponent("out.json")
            let args = try ToolingArgs.parseChecked(["--snap", snap.path, "--tree", tree.path, "--at", "0", "--scale", "1"]
                + (settle ? ["--settle"] : []))
            let output = try HeadlessRunner.run(app, args: args)
            let data = try Data(contentsOf: tree)
            let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(root["t"] as? Double == 0)
            #expect(root["anim_t"] as? Double == 0)
            let r: UInt8 = settle ? 255 : 0
            #expect(output.finalFrame.pixel(x: 30, y: 22) == SIMD4<UInt8>(r, r, r, 255))
        }
    }

    @Test func pollReadinessRunsAtZeroDeltaAndIsOptIn() throws {
        final class Phase { var polls: [Double] = []; var checks = 0 }
        for settle in [false, true] {
            let phase = Phase()
            let app = App<Int>(size: Vec2(32, 20), state: 0) { _, _ in el().sizeFull() }
                .gpuBackend(.software)
                .poll { state, t, _ in
                    phase.polls.append(t)
                    state += 1
                    return state == 3
                }
                .settleReady(timeout: 1) { state in
                    phase.checks += 1
                    return state >= 3
                }
            let args = try ToolingArgs.parseChecked(["--frames", "1"] + (settle ? ["--settle"] : []))
            let output = try HeadlessRunner.run(app, args: args)
            if settle {
                #expect(output.settleOutcome?.ready == true)
                #expect(phase.polls.count == 4)
                #expect(phase.polls.allSatisfy { $0 == 0 })
            } else {
                #expect(output.settleOutcome == nil && phase.checks == 0)
                #expect(phase.polls == [0])
            }
        }
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func backgroundDecodesYieldIdenticalFramesWithoutAdvancingVirtualTime() throws {
        final class State {
            var requested: Int?
            var decoded: Int?
            var times: [Double] = []
            var completed: [Int] = []
        }
        func capture(_ delaysMs: [Int]) throws -> [Data] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let target = State()
            let original = App<State>(size: Vec2(48, 36), state: target) { state, _ in
                el().sizeFull().bg(state.decoded.map { Color(r: Float($0) / 2, g: 0, b: 1, a: 1) } ?? .black)
            }.gpuBackend(.software)
            let handle = original.handle()
            let app = original.poll { state, t, _ in
                let index = Int((10 * t).rounded())
                state.times.append(t)
                guard index != state.requested, delaysMs.indices.contains(index) else { return false }
                state.requested = index
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delaysMs[index])) {
                    handle.update { state, tx in state.decoded = index; tx.instant() }
                }
                return true
            }.settleReady(timeout: 2) { state in
                guard let index = state.decoded, state.requested == index else { return false }
                state.completed.append(index)
                return true
            }
            let args = try ToolingArgs.parseChecked(["--out", dir.path, "--frames", "3", "--fps", "10", "--scale", "1", "--settle"])
            _ = try HeadlessRunner.run(app, args: args)
            #expect(target.completed == [0, 1, 2])
            #expect(Set(target.times) == [0, 0.1, 0.2])
            return try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter { $0.hasSuffix(".png") }.sorted().map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        }
        let first = try capture([4, 12, 3])
        let second = try capture([9, 2, 8])
        #expect(Set(first).count == 3)
        #expect(second == first)
    }
    #endif
}
