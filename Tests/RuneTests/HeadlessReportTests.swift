// crates/rune/src/tooling/{headless_run,events,headless}.rs
import Foundation
import Testing
@testable import Rune

@Suite("Headless input reports", .serialized)
struct HeadlessReportTests {
    @Test func reportRetainsTypedEventsAndOriginalTiming() throws {
        let data = Data(#"""
        {"events":[
          {"type":"key","code":"KeyQ","name":"a","repeat":true},
          {"type":"ime","preedit":"字","cursor":[0,3],"clauses":[[0,3,true]]},
          {"type":"wheel","dx":-4,"dy":6,"time":9.25,"momentum":true,"phase":"moved"},
          {"type":"shortcut","chord":"cmd+space"},
          {"type":"mark","t":0.2,"name":"read"}
        ]}
        """#.utf8)
        let steps = try HeadlessRunner.parseScript(jsonData: data)
        let args = ToolingArgs.parse(["--frames", "31", "--fps", "59.94005994005994"])
        let run = try HeadlessTimeline(args, steps: steps).report(args, steps: steps, scale: 2, size: Vec2(640, 480))
        #expect(run.exactFPS == 59.94005994005994)
        #expect(run.fps == Float(run.exactFPS))
        #expect(run.frames == 31)
        #expect(abs(run.end - 30 / run.exactFPS) < 1e-12)
        let events = run.events
        try #require(events.count == 6)
        #expect(events[0].event == .keyRepeat(KeyEvent(key: .text("a"), mods: .none)))
        #expect(events[0].physicalInput == .key(key: .keyQ, mods: .none, pressed: true, repeat: true))
        #expect(events[1].event == .physical(.key(key: .keyQ, mods: .none, pressed: false, repeat: false)))
        let composition = ImePreedit(
            text: "字", cursorUTF8: 0..<3,
            clauses: [ImeClause(utf8Range: 0..<3, isTarget: true)]
        )
        #expect(events[2].event == .ime(.preedit(composition)))
        var wheel = events[3]
        #expect(wheel.event == .wheel(dx: -4, dy: 6))
        #expect(wheel.wheelEvent == WheelEvent(dx: -4, dy: 6, phase: .changed, momentum: true, time: 9.25))
        wheel.event = .reopen
        #expect(wheel.wheelEvent == nil)
        #expect(events[4].shortcutChord == Chord(parsing: "cmd+space"))
        #expect(run.marks().map(\.name) == ["read"])
        #expect(run.scriptEnd() == 0.2)
    }

    @Test func windowHistoryAndCaptureCuesUseExactUTF8Names() throws {
        let composed = "\u{e9}"
        let combined = "e\u{301}"
        let steps = [(composed, 1.0), (combined, 2.0), (combined, 3.0)].map {
            ScriptStep(t: $0.1, position: .relative(0, 0), action: .mark($0.0))
        }
        let args = ToolingArgs.parse(["--tree", "x", "--start", "mark:" + composed,
                                      "--at", "mark:" + combined + "+0.5"])
        let timeline = try HeadlessTimeline(args, steps: steps)
        #expect(timeline.atTime == 2.5)
        let run = timeline.report(args, steps: steps, scale: 2, size: Vec2(10, 10))
        #expect(run.start == 1)
        #expect(run.mark(composed) == 1)
        #expect(run.mark(combined) == 2)
        func append(_ key: String, at t: Double, visible: Bool) {
            run.appendWindowFrame(.init(t: t, key: key, frame: [0, 0, 10, 10], visible: visible, focused: false))
        }
        append(composed, at: 0, visible: true)
        append(combined, at: 0.1, visible: true)
        append(composed, at: 0.2, visible: false)
        #expect(run.windowsAt(0).count == 1)
        #expect(run.windowsAt(0.1).map(\.visible) == [true, true])
        #expect(run.windowsAt(0.2 - 1e-10).map(\.visible) == [false, true])
        #expect(run.windowsAt(0.3).map { Array($0.key.utf8) } == [Array(composed.utf8), Array(combined.utf8)])
    }

    @Test func nestedReportsRestoreArgumentsOnThrowAndCurrentRun() {
        struct Stop: Error {}
        let outer = StartupScope(ToolingArgs.parse(["--tree", "out", "outer"]))
        let inner = StartupScope(ToolingArgs.parse(["--snap", "in.png", "inner"]))
        let report = HeadlessRun(frames: 5)
        let result = outer.run {
            HeadlessRun.publish(report)
            #expect(headlessRun() === report)
            #expect(ToolingProcessArgs.extraArgs() == ["outer"])
            #expect(throws: Stop.self) {
                try inner.run {
                    #expect(headlessRun() == nil)
                    HeadlessRun.publish(HeadlessRun(frames: 3))
                    #expect(headlessRun()?.frames == 3)
                    #expect(ToolingProcessArgs.extraArgs() == ["inner"])
                    throw Stop()
                }
            }
            #expect(headlessRun() === report)
            #expect(ToolingProcessArgs.extraArgs() == ["outer"])
        }
        #expect(result === report)
    }

    @Test func splitArgumentsRecognizeNewToolingFlagsAndPreserveFlagLikeValues() {
        let scope = StartupScope(ToolingArgs.parse(["--frames", "1", "outer"]))
        scope.run {
            let split = ToolingProcessArgs.parseSplit([
                "--frames=3", "--scene", "--fps=25", "--clip-out=file.json", "--stage-only",
                "--seekable", "--video-fps", "24", "--help", "-h", "--mine", "value"
            ])
            #expect(split.known.frameCount == 3)
            #expect(split.known.sceneName == "--fps=25")
            #expect(split.known.fps == 60)
            #expect(split.known.clipOut == "file.json")
            #expect(split.known.stageOnly)
            #expect(split.known.videoFps == 24)
            #expect(split.extra == ["--mine", "value"])
            #expect(ToolingProcessArgs.extraArgs() == ["outer"])
        }
    }
}
