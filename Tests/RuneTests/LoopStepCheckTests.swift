// crates/rune/src/runtime/paint/cycle/step.rs and tooling/loop_check.rs
#if !os(WASI)
import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Checked animation steps")
struct LoopStepCheckTests {
    private static let cycle = Cycle(period: 1, stops: [(0, 0.3), (0.5, 1), (1, 0.3)], fps: 10)

    private static func dot() -> El<Void> {
        el().key("dot").size(14, 14).bg(.white).a11yHidden().looping(.cycle(cycle))
    }

    @Test func toleranceAndPackedEdges() {
        let a = RenderInstance()
        var b = a
        b.params.w = 1e-3
        #expect(LoopStepCheck.compare([a], [b]) == .init(count: 0, worst: 1e-3))
        b.border.z = 0.01
        b.clip.w = a.clip.w
        #expect(LoopStepCheck.compare([a, a], [b, a]) == .init(count: 1, worst: 0.01))
        b.fade.x = 1
        #expect(LoopStepCheck.compare([a, a], [b, b]) == .init(count: 2, worst: .infinity))
        #expect(LoopStepCheck.compare([a], []) == .init(count: .max, worst: .infinity))
        #expect(LoopStepCheck.compare([], []) == .init(count: 0, worst: 0))
    }

    /// A checked step only forecasts. Clock catch-up for a short resumed
    /// frame must then land exactly on the instant the step would draw.
    private func compare<State>(_ rt: Runtime<State>, start: Double = 0,
                                step: Double, samples: Int, source: SourceLocation = #_sourceLocation) throws {
        rt.loopCheck = LoopStepCheck()
        var frame = rt.renderFrame(at: start)
        var time = start
        for _ in 0..<samples {
            let before = frame.instances, paints = rt.paintCount, commits = rt.viewCommitCount
            let scroll = rt.scrollOffsets
            let last = rt.t, clocks = rt.iconPlayback.clocks
            let result = rt.loopStep(frame: &frame, dt: step)
            guard result == .failure(LoopStepRefusal("checked against an ordinary frame")) else {
                Issue.record("At \(time) expected a checked step, got \(result)", sourceLocation: source)
                return
            }
            let unchanged = before == frame.instances && rt.scrollOffsets == scroll
            #expect(unchanged && rt.iconPlayback.clocks == clocks, sourceLocation: source)
            #expect(rt.currentTime == time && rt.t == last, sourceLocation: source)
            #expect(rt.paintCount == paints && rt.viewCommitCount == commits, sourceLocation: source)
            let prediction = try #require(rt.loopCheck?.prediction, sourceLocation: source)
            time += step
            frame = rt.renderFrame(at: time - step * 0.9)
            #expect(rt.currentTime == time, sourceLocation: source)
            #expect(rt.t == prediction.animation, sourceLocation: source)
            let check = try #require(rt.loopChecked(), sourceLocation: source)
            #expect(check.count == 0, "At \(time) worst difference \(check.worst)", sourceLocation: source)
            #expect(rt.loopChecked() == nil, sourceLocation: source)
        }
    }

    @Test func cycleGatesEarlyAndStaleFrames() throws {
        let rt = Runtime(state: (), viewport: Vec2(100, 60)) { _, _ in Self.dot() }
        try compare(rt, step: 0.1, samples: 21)
        var frame = rt.renderFrame(at: rt.currentTime)
        let early = rt.loopStep(frame: &frame, dt: 0.01)
        #expect(early == .failure(LoopStepRefusal("no loop due")))
        #expect(rt.loopChecked() == nil)
        let i = Int(try #require(rt.cyclePaintInfo().indices.first))
        frame.instances[i].rect.x += 1
        let moved = rt.loopStep(frame: &frame, dt: 0.1)
        #expect(moved == .failure(LoopStepRefusal("a slot moved")))
        #expect(rt.loopChecked() == nil)
    }

    @Test func opacitySlideAndScrollLeaveReportsUntouched() throws {
        let alpha = Runtime<Float>(state: 0.2, viewport: Vec2(280, 120)) { v, _ in
            row().key("panel").size(180, 60).opacity(v).bg(.white)
                .child(el().size(30, 30).bg(.black))
        }
        _ = alpha.renderFrame(at: 0)
        alpha.update(at: 0) { value, tx in value = 1; tx.motionCurve(Curve.linear(0.4)) }
        try compare(alpha, start: 1.0 / 60, step: 1.0 / 60, samples: 16)

        let slide = Runtime(state: (), viewport: Vec2(150, 80)) { _, _ in
            let curve = LoopSpec.slide(period: 2, from: Vec2(-0.5, 0), to: Vec2(1.5, 0)).easing(.linear)
            return el().sizeFull().child(el().absolute(x: 15, y: 12).size(100, 24).bg(.black).clipSoft(0)
                .child(el().key("strip").absolute(x: 10, y: 4).size(40, 16).bg(.white).looping(curve)))
        }
        try compare(slide, step: 1.0 / 60, samples: 64)

        let scroll = Runtime(state: (), viewport: Vec2(300, 240)) { _, _ in
            col().sizeFull().child(col().key("vp").size(260, 220).scroll().child(
                col().wFull().pt(60).shrink(0)
                    .child(el().key("card").size(160, 30).bg(.white))
                    .child(el().size(40, 450))))
        }
        _ = scroll.renderFrame(at: 0)
        scroll.update(at: 0) { _, tx in tx.scrollTo("vp", x: 0, y: 30) }
        try compare(scroll, start: 1.0 / 120, step: 1.0 / 120, samples: 12)
    }

    @Test func animatedIconAndFixedCadenceDots() throws {
        let svg = SVGIcon(viewBox: 16, body: """
            <circle cx="8" cy="8" r="4" fill="currentColor">
              <animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite" />
            </circle>
            """)
        let rt = Runtime(state: (), viewport: Vec2(140, 60)) { _, _ in
            row().sizeFull().child(Self.dot()).child(icon(svg, size: 16).key("ic").size(20, 20).color(.white))
        }
        try compare(rt, step: 0.1, samples: 16)
        let dots = DotCycle(view: 16, color: .white, fps: 30, dots: [
            DotCycleDot(x: 2, y: 3, size: 2, radius: 0.5, still: 0.4, cycle: Self.cycle),
            DotCycleDot(x: 6, y: 3, size: 2, radius: 0.5, still: 0.4, cycle: Self.cycle),
        ])
        let fixed = Runtime(state: (), viewport: Vec2(60, 60)) { _, _ in
            el().key("dots").size(16, 16).pixelSnap(false).dotCycle(dots)
        }
        try compare(fixed, step: 1.0 / 30, samples: 48)
    }


    @Test func earlyDisplayTicksRespectQuarterIntervalAndFiveMillisecondCap() throws {
        for fps: Float in [10, 30, 60, 120] {
            let cycle = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: fps)
            let rt = Runtime(state: (), viewport: Vec2(100, 60)) { _, _ in
                el().key("dot").size(16, 16).bg(.white).a11yHidden().looping(.cycle(cycle))
            }
            var frame = rt.renderFrame(at: 0)
            let serial = rt.cyclePaintInfo().paint, commit = rt.viewCommitCount
            let interval = 1.0 / Double(fps)
            let slack = min(0.005, interval * 0.25)
            for _ in 0..<32 {
                let now = rt.currentTime
                let due = try #require(rt.activePaintedLoopWake)
                #expect(abs(due - now - interval) < 1e-6)
                let early = due - slack - 0.0001
                let jitter = due - slack + 0.0001
                #expect(!rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: early))
                #expect(rt.currentTime == now)
                guard rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: jitter) else {
                    Issue.record("Refused early display tick at \(fps) fps")
                    break
                }
                #expect(!rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: jitter))
                #expect(rt.currentTime == jitter)
            }
        }
    }

    @Test func pacedRotationRearmsAfterEveryStep() throws {
        let iconSource = SVGIcon(viewBox: 16, paths: ["M 8 2 A 6 6 0 1 1 2 8"], strokeWidth: 2)
        let rt = Runtime(state: (), viewport: Vec2(100, 60)) { _, _ in
            el().sizeFull().child(icon(iconSource, size: 16).size(24, 24)
                .looping(.rotation(period: 1).fps(30)))
        }
        var frame = rt.renderFrame(at: 0)
        let serial = rt.cyclePaintInfo().paint, commit = rt.viewCommitCount
        for _ in 0..<63 {
            let due = try #require(rt.activePaintedLoopWake)
            #expect(abs(due - rt.currentTime - 1.0 / 30) < 1e-6)
            #expect(rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: due))
        }
    }

    @Test func iconPlaybackUsesItsOwnCadenceClockAndPixels() throws {
        let image = SVGIcon(viewBox: 24, body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.1;1.0" dur="0.5s" repeatCount="indefinite"/></rect>"#)
        for fps: Float in [12, 60, Cycle.DISPLAY_RATE] {
            for playback in [AnimPlayback.auto, .play().pingPong().speed(1.3), .play().looping().reverse()] {
                func sample() -> Runtime<Void> {
                    Runtime(state: (), viewport: Vec2(72, 64)) { _, _ in
                        row().sizeFull().child(icon(image, size: 24).key("svg").color(.white)
                            .iconAnimFps(fps).iconPlayback(playback))
                    }
                }
                let fast = sample(), full = sample()
                var frame = fast.renderFrame(at: 0)
                _ = full.renderFrame(at: 0)
                let dt = fps == Cycle.DISPLAY_RATE ? (1.0 / 90) : (1.0 / Double(fps))
                for tick in 1...32 {
                    let now = fast.currentTime + dt
                    let stepped = fast.loopStep(frame: &frame, dt: dt)
                    guard case .success = stepped else {
                        Issue.record("\(fps) playback \(playback) refused at \(tick) with \(stepped)")
                        break
                    }
                    let ordinary = full.renderFrame(at: now)
                    let matches = frame.instances == ordinary.instances
                    #expect(matches, "Different tile at \(fps) fps, tick \(tick), \(playback)")
                    if tick.isMultiple(of: 8) {
                        let pixels = frame.glyphs == ordinary.glyphs
                        #expect(pixels)
                    }
                    #expect(fast.animatedIconsActive == full.animatedIconsActive)
                    #expect(fast.animatedIconsShown == full.animatedIconsShown)
                    #expect(fast.isAnimating == full.isAnimating)
                    #expect(fast.activePaintedLoopWake == full.activePaintedLoopWake)
                }
                try compare(sample(), step: dt, samples: 12)
            }
        }
    }

    @Test func logsRefusalsEventsAndInfiniteDifferences() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loop-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let output = Pipe()
        let check = LoopCheckTally(path: url.path)
        try check.report(to: output.fileHandleForWriting)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        check.add(at: 0.25, input: true, why: "a \"slot\" moved", compared: nil)
        check.add(at: 0.5, input: false, why: "checked", compared: .init(count: 0, worst: 0.0005))
        check.add(at: 0.75, input: false, why: "checked", compared: .init(count: 3, worst: .infinity))
        #expect(throws: ToolingCheckFailed("loop check failed: 1 steps differ from the ordinary frame")) {
            try check.report(to: output.fileHandleForWriting)
        }
        let log = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(log.count == 3)
        #expect(log.first == #"{"differ":null,"input":true,"t":0.25,"why":"a \"slot\" moved","worst":null}"#)
        #expect(log.last == #"{"differ":3,"input":false,"t":0.75,"why":"checked","worst":"inf"}"#)
        #expect(check.most == 3 && check.worst.isInfinite)
        try output.fileHandleForWriting.close()
        let report = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(report.contains("2 steps checked against ordinary frames, 1 differ"))
        #expect(report.contains(#"asked: checked: 2, after an event, a "slot" moved: 1"#))
    }

    @Test func ordinaryReferenceAndAllRefused() throws {
        let rt = Runtime(state: (), viewport: Vec2(100, 40)) { _, _ in Self.dot() }
        rt.loopCheck = LoopStepCheck()
        let tally = LoopCheckTally(path: nil)
        _ = rt.referenceCaptureFrame(at: 0)
        let why = tally.ask(rt, previous: nil, dt: 0.1)
        #expect(why == "checked against an ordinary frame")
        _ = rt.referenceCaptureFrame(at: 0.05)
        tally.add(at: 0.1, input: false, why: why, compared: rt.loopChecked())
        #expect(tally.checked == 1 && tally.differing == 0)
        try tally.report(to: .nullDevice)
        let refused = LoopCheckTally(path: nil)
        refused.add(at: 1, input: false, why: "no loop", compared: nil)
        #expect(throws: ToolingCheckFailed.self) { try refused.report(to: .nullDevice) }
    }

    /// Run the test executable with RUNE_LOOP_CHECK=1 to exercise the CLI
    /// and its fallible status without mutating a parallel test's environment.
    @Test func loopCheckHeadlessRun() throws {
        guard ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK"] == "1" else { return }
        let moving = App<Void>("checked", size: Vec2(48, 32), init: { () }) { _, _ in Self.dot() }
        let still = App<Void>("still", size: Vec2(48, 32), init: { () }) { _, _ in el().sizeFull().bg(.white) }
        let args = ["--frames", "12", "--fps", "10", "--cpu"]
        #expect(throws: ToolingCheckFailed.self) { _ = try still.tryRunReport(arguments: args) }
        let report = try moving.tryRunReport(arguments: args)
        #expect(report != nil)

        let smooth = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: Cycle.DISPLAY_RATE)
        let exposure = App<Void>("shutter", size: Vec2(48, 32), init: { () }) { _, _ in
            el().key("pulse").size(14, 14).bg(.white).a11yHidden().looping(.cycle(smooth))
        }.frameSink(frameSinkFn { _ in })
        let pressed = #"[ {"t": 0.2, "type": "move", "x": 8, "y": 5} ]"#
        let result = try exposure.tryRunReport(arguments: args + ["--shutter", "4:180", "--script", pressed])
        #expect(result != nil)
        if let path = ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK_LOG"] {
            let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
            #expect(rows.count == 11)
            #expect(rows.filter { $0.contains(#""input":true"#) }.count == 1)
            #expect(rows.first?.contains(#""t":0.10625,"#) == true)
        }
    }
}
#endif
