import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Structural headless runs and quiet text preparation", .serialized)
struct HeadlessPreparationTests {
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var count: Int = 0
        func note() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private func treePath() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }

    @Test func measuringOrPaintingAStoredWidthDoesNotReportAnotherShape() {
        let system = TextSystem()
        let words = "Only line wrapping and shaping should start another text stage."
        var boundaries: [StageBoundary] = []
        let observer = HostObservability(.init(onFrameStage: {
            if $0.stage == .text { boundaries.append($0.boundary) }
        }))
        func measure(_ width: Float, glyphs: Bool = false) -> [StageBoundary] {
            boundaries.removeAll(keepingCapacity: true)
            observer.withScopedStages(seq: 1) {
                _ = system.layoutKeyed(text: words, style: TextStyle(size: 16, wrap: .wrap),
                                       maxWidth: width, pixelScale: 1, emitGlyphs: glyphs)
            }
            return boundaries
        }
        #expect(measure(240) == [.begin, .end])
        #expect(measure(240).isEmpty)
        #expect(measure(240, glyphs: true).isEmpty)
        #expect(measure(120) == [.begin, .end])
        #expect(measure(120).isEmpty)
    }

    @Test func ordinaryOutputsAndExplicitDevicesRemainEager() throws {
        let tree = try ToolingArgs.parseChecked(["--tree", "tree.json"])
        #expect(tree.skipsGPUUpfront())
        #expect(!tree.skipsGPUUpfront(hasFrameSink: true))
        #expect(!tree.skipsGPUUpfront(hasGPUSink: true))
        #expect(!tree.skipsGPUUpfront(hasCompositor: true))
        #expect(!tree.skipsGPUUpfront(hasInitialGPU: true))
        #expect(!ToolingArgs().skipsGPUUpfront())
        for extra in [["--snap", "a.png"], ["--video", "movie.mp4"], ["--out", "a"],
                      ["--strip", "a.png"], ["--first-pixels"], ["--gpu"]] {
            let args = ToolingArgs.parse(["--tree", "a"] + extra)
            #expect(!args.skipsGPUUpfront(), "output \(extra)")
        }
        var preview = tree
        preview.cpuBootDirectory = "frames"
        #expect(!preview.skipsGPUUpfront())
        preview.cpuBootDirectory = nil
        preview.framesDir = "frames"
        #expect(!preview.skipsGPUUpfront())
    }

    private static func sheet(_ state: Bool, _ cx: inout Cx<Bool>) -> El<Bool> {
        col().key("sheet").w(200).child(text("Idle prepared headless transcript line for first open"))
    }

    @Test func scriptOpensTreeWithoutGPUAndWarmsOffFrame() throws {
        let url = treePath()
        defer { try? FileManager.default.removeItem(at: url) }
        let attempts = Attempts()
        for warm in [false, true] {
            var stages: [FrameStageEvent] = []
            var outcomes: [FrameOutcome] = []
            let app = App<Bool>(size: Vec2(240, 160), state: false) { open, cx in
                var root: El<Bool> = col().sizeFull()
                    .child(el().key("arm").label("Prepare").size(80, 30).onPress { _, tx in tx.prepareText(Self.sheet) })
                    .child(el().key("open").label("Open").size(80, 30).onPress { state in state = true })
                if open { root = root.child(Self.sheet(open, &cx)) }
                return root
            }.onFrameStage { stages.append($0) }.onFrameEncoded { outcomes.append($0.outcome) }
            var args = try ToolingArgs.parseChecked(["--tree", url.path, "--tree-at", "0",
                                                    "--until-idle", "0", "--scale", "1"])
            args.returnsFinalImage = false
            args.scriptArg = warm
                ? #"[{"t":0.05,"type":"tap","key":"arm"},{"t":0.25,"type":"tap","key":"open"}]"#
                : #"[{"t":0.25,"type":"tap","key":"open"}]"#
            let output = try HeadlessGPUSelection.$onSelection.withValue({ attempts.note() }) {
                try HeadlessRunner.run(app, args: args)
            }
            #expect(output.finalFrame.rgba.isEmpty)
            #expect(String(decoding: output.treeJSON, as: UTF8.self).contains("sheet"))
            let first = try #require(output.treeAtPaths.first)
            defer { try? FileManager.default.removeItem(atPath: first) }
            let initial = try String(contentsOfFile: first, encoding: .utf8)
            #expect(!initial.contains("sheet"))
            #expect(attempts.value == 0)
            #expect(!outcomes.isEmpty && outcomes.allSatisfy { $0 == .drawn })
            #expect(!stages.contains { [.upload, .encode, .submit].contains($0.stage) })
            let zero = try #require(stages.firstIndex { $0.seq == 0 && $0.stage == .redraw && $0.boundary == .end })
            let afterFirst = stages.dropFirst(zero + 1)
            let idle = afterFirst.filter { $0.seq == nil && $0.stage == .textWarm && $0.boundary == .begin }
            #expect(idle.count == (warm ? 1 : 0))
            let shaping = afterFirst.filter { $0.seq != nil && $0.stage == .text && $0.boundary == .begin }
            #expect(shaping.isEmpty == warm)
        }
    }

    @Test func frameZeroDoesNotTakePreparationAndUntilIdleWaitsForIt() throws {
        let url = treePath()
        defer { try? FileManager.default.removeItem(at: url) }
        for wait in [false, true] {
            var stages: [FrameStageEvent] = []
            let app = App<Bool>(size: Vec2(64, 40), state: false) { _, _ in el().sizeFull().bg(.white) }
                .onFrameStage { stages.append($0) }
            app.handle().update { _, tx in tx.prepareText(Self.sheet) }
            let args = try ToolingArgs.parseChecked(
                ["--tree", url.path, "--scale", "1"] + (wait ? ["--until-idle", "0"] : ["--frames", "1"])
            )
            let output = try HeadlessRunner.run(app, args: args)
            #expect(output.finalFrame.width == 64 && output.finalFrame.height == 40)
            let zero = try #require(stages.firstIndex { $0.seq == 0 && $0.stage == .redraw && $0.boundary == .end })
            let warm = stages.dropFirst(zero + 1).filter { $0.stage == .textWarm && $0.boundary == .begin }
            #expect(warm.count == (wait ? 1 : 0))
            #expect(warm.allSatisfy { $0.seq == nil })
        }
    }

    #if !os(WASI)
    @Test func inspectorObservesSubmissionsWithoutReplayingTheFrame() throws {
        var stages: [FrameStageEvent] = []
        var encoded: [FrameEncoded] = []
        let app = App<Bool>(size: Vec2(64, 40), state: false) { _, _ in el().sizeFull().bg(.white) }
            .onFrameStage { stages.append($0) }
            .onFrameEncoded { encoded.append($0) }
        let args = try ToolingArgs.parseChecked(["--cpu", "--inspect-socket", "stdin"])
        let host = HeadlessHostedWindow(spec: .fromApp("main", app), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: args, selected: true, applyScene: true,
                                             scale: 1, dark: false, wake: HeadlessWakeSignal()))
        defer { host.close() }
        let window = host.makeInspectionWindow()
        let draw = try #require(window.drawSurface)
        host.runtime.update { _, tx in
            tx.afterPresented { (seen: inout Bool, outcome, _) in seen = outcome.isPresented }
            tx.prepareText(Self.sheet)
        }
        // No snapshot requested. A submission must still settle the callback
        // and close the frame's scope before a sequence-free preparation.
        let first = try draw(0, 0, false)
        #expect(first == nil)
        #expect(host.runtime.hasAfterPresentedAnswers && !host.runtime.hasPendingAfterPresented)
        let second = try #require(try draw(0.1, 0.1, true))
        #expect(second.width == 64 && second.height == 40)
        #expect(host.runtime.state)
        #expect(encoded.map(\.outcome) == [.drawn, .drawn])
        #expect(encoded.allSatisfy { $0.window == "main" })
        host.runTextIdleTurn()
        let ends = stages.filter { $0.stage == .redraw && $0.boundary == .end }
        #expect(ends.compactMap(\.seq) == [0, 1])
        let warm = try #require(stages.last { $0.stage == .textWarm && $0.boundary == .begin })
        #expect(warm.seq == nil)
        #expect(warm.at >= (ends.last?.at ?? .infinity))
    }
    #endif

    @Test func captureRequestPromotesOnceAndReportsSameSize() throws {
        let url = treePath()
        defer { try? FileManager.default.removeItem(at: url) }
        for multi in [false, true] {
            let attempts = Attempts()
            var app = App<Bool>(size: Vec2(32, 24), state: false) { done, _ in
                el().key(done ? "captured-ok" : "waiting").sizeFull().bg(.white)
            }
            if multi {
                let other = App<Void>(size: Vec2(16, 16), state: ()) { _, _ in el().sizeFull() }
                _ = app.window(.fromApp("another", other))
            }
            app.handle().update { _, tx in
                tx.captureFrame { (state: inout Bool, result, _) in
                    if case let .success(frame) = result {
                        state = frame.width == 32 && frame.height == 24
                    }
                }
            }
            let args = try ToolingArgs.parseChecked(["--tree", url.path, "--frames", "3", "--scale", "1"])
            let result = try HeadlessGPUSelection.$onSelection.withValue({ attempts.note() }) {
                try HeadlessRunner.run(app, args: args)
            }
            #expect(attempts.value == 1)
            #expect(String(decoding: result.treeJSON, as: UTF8.self).contains("captured-ok"))
        }
    }

    @Test func captureRequestedInsidePollUsesTheSameMountedLayout() throws {
        final class State {
            var polls = 0
            var answers: [FramePixels] = []
            var reported: [Int] = []
        }
        for pooled in [false, true] {
            let state = State()
            let path = treePath()
            defer { try? FileManager.default.removeItem(at: path) }
            let app = App<State>(size: Vec2(40, 20), state: state) { state, _ in
                el().key("content").sizeFull().fill(state.polls == 1 ? .white : .black)
            }.poll { model, _, tx in
                model.polls += 1
                if model.polls == 1 {
                    tx.captureFrame { (model: inout State, result, _) in
                        if case let .success(pixels) = result { model.answers.append(pixels) }
                    }
                }
                return true
            }.onFrameEncoded { _ in state.reported.append(state.polls) }
            let attempts = Attempts()
            var args = try ToolingArgs.parseChecked(["--tree", path.path, "--scale", "1", "--frames", "3"])
            args.returnsFinalImage = false
            try HeadlessGPUSelection.$onSelection.withValue({ attempts.note() }) {
                if pooled {
                    _ = try HeadlessWindows.runPool([AnyWindowSpec(AppWindowSpec.fromApp("main", app))],
                        args: args) { ToolingError.invalidArgument("missing") }
                } else {
                    _ = try HeadlessRunner.run(app, args: args)
                }
            }
            #expect(attempts.value == 1)
            #expect(state.reported.first == 1 && state.answers.count == 1)
            let frame = try #require(state.answers.first)
            let pixel = (10 * 40 + 20) * 4
            try #require(frame.rgba.count == 40 * 20 * 4)
            #expect(Array(frame.rgba[pixel..<(pixel + 4)]) == [255, 255, 255, 255])
        }
    }

    @Test func singleHostedScriptMatchesItsDeclaredWindowInUTF8() throws {
        let path = treePath()
        defer { try? FileManager.default.removeItem(at: path) }
        let spec = AppSpec<Bool>(size: Vec2(48, 24), state: false) { _, _ in el().key("editor").sizeFull() }
        let key = "caf\u{00E9}"
        let available = [key, "other"]
        var args = try ToolingArgs.parseChecked(["--tree", path.path, "--frames", "1"])
        args.scriptArg = #"[{"t":0,"window":"caf\u00e9"}]"#
        let output = try HeadlessRunner.run(spec, args: args, windowKey: key, availableWindows: available)
        #expect(String(decoding: output.treeJSON, as: UTF8.self).contains("editor"))
        args.scriptArg = #"[{"t":0,"window":"cafe\u0301"}]"#
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.run(spec, args: args, windowKey: key, availableWindows: available)
        }
    }

    @Test func switchingActiveWindowPreparesItsOwnErasedState() throws {
        var seen: [String] = []
        let url = treePath()
        defer { try? FileManager.default.removeItem(at: url) }
        var app = App<Int>(size: Vec2(160, 80), state: 123) { _, _ in
            el().key("arm-main").label("Prepare main").sizeFull().onPress { _, tx in
                tx.prepareTextErased { state, _ in
                    seen.append(String(state.cast(Int.self) ?? 0))
                    return text("Main preview")
                }
            }
        }
        let other = App<String>(size: Vec2(160, 80), state: "popout") { _, _ in
            el().key("arm-child").label("Prepare child").sizeFull().onPress { _, tx in
                tx.prepareTextErased { state, _ in
                    seen.append(state.cast(String.self) ?? "?")
                    return text("Secondary preview")
                }
            }
        }
        _ = app.window(.fromApp("child", other))
        var args = try ToolingArgs.parseChecked(["--tree", url.path, "--until-idle", "0", "--scale", "1"])
        args.scriptArg = #"[{"t":0.05,"window":"child","type":"tap","key":"arm-child"},{"t":0.25,"window":"main","type":"tap","key":"arm-main"}]"#
        let attempts = Attempts()
        _ = try HeadlessGPUSelection.$onSelection.withValue({ attempts.note() }) {
            try HeadlessRunner.run(app, args: args)
        }
        #expect(attempts.value == 0)
        #expect(seen == ["popout", "123"])
    }
}
