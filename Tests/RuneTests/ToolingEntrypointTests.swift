// crates/rune/src/tooling.rs and tooling/headless.rs
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Application specifications and tooling launch scopes", .serialized)
struct ToolingEntrypointTests {
    @Test func initialStateBuildsExactlyOnceAndMatchesSceneBytes() throws {
        var creations = 0
        var actions = 0
        func next() -> Int { creations += 1; return creations }
        let spec = AppSpec(state: next()) { _, _ in el() }
            .scene("Café") { model, _ in model += 10; actions += 1 }
            .scene("second") { model in model += 100 }
        #expect(try initialState(spec) == 1)
        #expect(try initialState(spec, scene: "Café") == 12)
        #expect(try initialState(spec, scene: "second") == 103)
        do {
            _ = try initialState(spec, scene: "Cafe\u{301}")
            Issue.record("canonically equivalent spellings need distinct UTF-8 keys")
        } catch ToolingError.invalidArgument(let message) {
            #expect(message.contains("Café, second"))
        }
        #expect(creations == 4)
        #expect(actions == 1)
    }

    @Test func distinctUTF8SceneRegistrationsSurviveWrappingListingDispatchAndExport() throws {
        let composed = "Caf\u{e9}", decomposed = "Cafe\u{301}"
        let first = AppSpec(size: Vec2(260, 46), state: 0) { state, _ in
            text("scene-number-\(state)")
        }.scene(composed) { state in state = 11 }
            .scene(decomposed) { state in state = 22 }
        let app = App(first).scene(composed) { state, _ in state = 33 }
        var spec = app.intoSpec()
        #expect(try initialState(first, scene: composed) == 11)
        #expect(try initialState(spec, scene: composed) == 33)
        #expect(try initialState(spec, scene: decomposed) == 22)
        let listed = try HeadlessRunner.run(spec, args: .parse(["--list-scenes", "--json"]))
        let names = try JSONDecoder().decode([String].self, from: listed.treeJSON)
        #expect(names.map { Array($0.utf8) } == [Array(composed.utf8), Array(decomposed.utf8)])
        let runtime = app.makeRuntime(sceneName: decomposed)
        #expect(runtime.state == 22)
        #expect(runtime.applyScene(composed))
        #expect(runtime.state == 33)
        let html = try ToolingHTML.renderHTML(spec: spec, sceneName: decomposed).html
        #expect(html.contains("scene-number-22"))
        let live = PlaygroundAttach.makeLive(host: nil, registry: spec.sceneRegistry, makeState: spec.makeState)
        #expect(live.findStory(composed) == 0)
        #expect(live.findStory(decomposed) == 1)

        // Direct edits through the existing Swift dictionary remain supported.
        spec.scenes["plain"] = { state, _ in state = 44 }
        #expect(try initialState(spec, scene: "plain") == 44)
        #expect(try initialState(spec, scene: decomposed) == 22)
        spec.scenes.removeAll()
        #expect(spec.sceneRegistry.names.isEmpty)
        #expect(throws: ToolingError.self) { _ = try initialState(spec, scene: decomposed) }
    }

    @Test func pullAndExportRejectDifferentlySpelledSceneAndWindowNames() throws {
        let composed = "Café", decomposed = "Cafe\u{301}"
        var creations = 0
        func next() -> Int { creations += 1; return creations }
        let spec = AppSpec(state: next()) { _, _ in el() }.scene(composed) { model in model += 1 }
        #expect(throws: (any Error).self) {
            _ = try App(spec).headlessStepper(.init(scene: decomposed))
        }
        #expect(throws: (any Error).self) {
            _ = try ToolingHTML.renderHTML(spec: spec, sceneName: decomposed)
        }
        #expect(throws: (any Error).self) {
            _ = try HeadlessRunner.run(spec, args: .parse(["--window", decomposed, "--force-cpu"]),
                                       windowKey: composed, availableWindows: [composed, "other"])
        }
        #expect(creations == 0)
    }

    @Test func wrappingASpecPreservesSetupHooksAndSwiftDropCallbacks() throws {
        var creations = 0
        var setups = 0
        func next() -> Int { creations += 1; return creations }
        var spec = AppSpec(
            title: "Drop", size: Vec2(80, 90), minSize: Vec2(40, 50), srgbBlend: false,
            state: next(), setup: { _ in setups += 1 },
            poll: { value, _, _ in value += 1; return true },
            onFileDrop: { value, files, _ in value += files.count * 10 },
            onFileDropPhase: { value, phase, _ in if phase == .exited { value += 100 } },
            view: { _, _ in el() }
        ).scene("filled") { $0 += 3 }
        spec.colorScheme = .dark
        spec.settleState = { $0 == 4 }
        spec.settleTimeout = 3
        spec.strictKeys = true
        let app = App(spec)
        let copy = app.intoSpec()
        #expect(creations == 0)
        #expect(setups == 0)
        #expect(app.windowOptionsValue.minSize == Vec2(40, 50))
        #expect(app.windowOptionsValue.colorScheme == .dark)
        #expect(copy.title == "Drop")
        #expect(copy.size == Vec2(80, 90))
        #expect(copy.minSize == Vec2(40, 50))
        #expect(copy.colorScheme == .dark)
        #expect(!copy.srgbBlend)
        #expect(copy.settleState?(4) == true)
        #expect(copy.settleTimeout == 3)
        #expect(copy.strictKeys == true)
        #expect(copy.onFileDrop != nil && copy.onFileDropPhase != nil)
        let runtime = app.makeRuntime(sceneName: "filled")
        #expect(creations == 1)
        #expect(setups == 1)
        #expect(runtime.state == 4)
        var value = runtime.state
        var tx = Tx()
        runtime.onAppFileDrop?(&value, [URL(fileURLWithPath: "/a")], &tx)
        runtime.onFileDrop?(&value, .exited, &tx)
        let polled = runtime.poll?(&value, 0, &tx)
        #expect(polled == true)
        #expect(value == 115)
    }

    private func preservingLaunchState(_ body: () throws -> Void) rethrows {
        let report = headlessRun()
        let extra = extraArgs()
        defer {
            if let report { HeadlessRun.publish(report) } else { HeadlessRun.clearCurrent() }
            ToolingProcessArgs.setProcessExtra(extra)
        }
        HeadlessRun.clearCurrent()
        try body()
    }

    @Test func specBuilderAndWindowEntrypointsExposeTheScriptedDisplayBeforeInit() throws {
        try preservingLaunchState {
            let tree = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tree) }
            let script = #"{"displays":[{"id":42,"frame":[0,0,100,80],"scale":2,"primary":true}],"events":[]}"#
            let args = ["--tree", tree.path, "--cpu", "--script", script, "--host-only"]
            let options = RunOptions(arguments: args)
            let audioBefore = isHeadlessAudio()
            var calls = 0
            func create() -> Int {
                calls += 1
                #expect(extraArgs() == ["--host-only"])
                #expect(isHeadless())
                #expect(isHeadlessAudio())
                #expect(systemDisplays().map(\.id) == [.fromRaw(42)])
                return calls
            }
            let spec = AppSpec(title: "Main", size: Vec2(24, 24), state: create()) { _, _ in el().key("root") }
            for method in 0..<5 {
                HeadlessRun.clearCurrent()
                switch method {
                case 0: try run(spec, arguments: args)
                case 1: try App(spec).run(arguments: args)
                case 2: try runWindowsWith(options: options) { available in
                    #expect(available == systemDisplays())
                    return [AppWindowSpec(key: "main", app: spec).boxed()]
                }
                case 3: try runWindowsWithCpuFirst(options: options, cpuFirst: .only) { available in
                    #expect(available == systemDisplays())
                    return [AppWindowSpec(key: "main", app: spec).boxed()]
                }
                default: try RuneMultiWindow.runWindows([AppWindowSpec(key: "main", app: spec).boxed()], options: options)
                }
                #expect(calls == method + 1)
                #expect(headlessRun()?.scriptPath == script)
                #expect(extraArgs() == ["--host-only"])
                #expect(isHeadlessAudio() == audioBefore)
                #expect(StartupScope.current == nil)
                #expect(try String(contentsOf: tree, encoding: .utf8).contains("root"))
                try FileManager.default.removeItem(at: tree)
            }
            #expect(flags() == ToolingArgs.flags())
        }
    }

    @Test func cpuFirstFactoryHintRespectsScopedStartupAndValidation() throws {
        try preservingLaunchState {
            let initial = extraArgs()
            let tree = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tree) }
            let options = RunOptions(arguments: ["--tree", tree.path, "--cpu", "--example-option"])
            var calls = 0
            try tryRunWindowsWithCpuFirst(options: options, cpuFirst: .only) { available in
                calls += 1
                #expect(isHeadless())
                #expect(!available.isEmpty)
                #expect(extraArgs() == ["--example-option"])
                let spec = AppSpec(title: "Scoped", size: Vec2(24, 24), state: 0) { _, _ in
                    el().key("scoped-root")
                }
                return [AppWindowSpec(key: "main", app: spec).boxed()]
            }
            #expect(calls == 1)
            #expect(try String(contentsOf: tree, encoding: .utf8).contains("scoped-root"))
            #expect(extraArgs() == initial)
            #expect(headlessRun() == nil)
            #expect(StartupScope.current == nil)
            let bad = RunOptions(arguments: ["--fps", "0", "--tree", tree.path])
            #expect(throws: (any Error).self) {
                try tryRunWindowsWithCpuFirst(options: bad, cpuFirst: .auto) { _ in
                    calls += 1
                    return []
                }
            }
            #expect(calls == 1)

            // An already-built window list still uses its first window's GPU
            // policy. A native factory makes its prewarm decision beforehand.
            #expect(DesktopLaunchConfig(options: options).prewarm)
            let after = DesktopLaunchConfig(options: options, prewarmHandled: true)
            #expect(!after.prewarm && after.macOSWarmLaunch)
        }
    }

    @Test func nestedExplicitHeadlessDoesNotReplaceOuterExtrasOrReport() throws {
        try preservingLaunchState {
            let outer = App<Int>(title: "Outer", size: Vec2(24, 24), state: 0) { _, _ in el() }
            let inner = App<Int>(title: "Inner", size: Vec2(31, 27), state: 0) { _, _ in el() }
            let args = ToolingArgs.parse(["--script", "[]", "--cpu", "--outer"])
            let scope = StartupScope(args)
            let received = try scope.run {
                try scope.prepare(args)
                _ = try HeadlessRunner.run(outer, args: args)
                let outerRun = try #require(headlessRun())
                #expect(outerRun.scriptPath == "[]")
                var innerArgs = ToolingArgs()
                innerArgs.forceCPU = true
                innerArgs.extraArgs = ["--inner"]
                var calls = 0
                try headless(inner.setup { _ in
                    calls += 1
                    #expect(extraArgs() == ["--inner"])
                    #expect(isHeadless())
                    // publish_run precedes the initial model and setup. An
                    // unscripted invocation still publishes its own report.
                    let own = headlessRun()
                    #expect(own != nil)
                    #expect(own !== outerRun)
                    #expect(own?.scriptPath == nil)
                    #expect(own?.size == Vec2(31, 27))
                }, args: innerArgs)
                #expect(calls == 1)
                #expect(headlessRun() === outerRun)
                #expect(headlessRun()?.scriptPath == "[]")
                #expect(extraArgs() == ["--outer"])
            }
            #expect(received?.scriptPath == "[]")
            #expect(headlessRun() == nil)
        }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private final class Probe: Compositor {
        typealias State = Int
        var draws = 0
        func render(frame: CompositorFrame<Int>) {
            draws += 1
            frame.drawUI()
        }
    }

    @Test func runWithBindsTheCompositorToTheOffscreenTarget() throws {
        try preservingLaunchState {
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: output) }
            let probe = Probe()
            let spec = AppSpec(title: "GPU", size: Vec2(24, 24), state: 0) { _, _ in el() }
            try runWith(spec, compositor: probe, arguments: ["--snap", output.path, "--scale", "1", "--gpu"])
            #expect(probe.draws == 1)
            #expect(try Data(contentsOf: output).prefix(4) == Data([137, 80, 78, 71]))
        }
    }
    #endif
}
