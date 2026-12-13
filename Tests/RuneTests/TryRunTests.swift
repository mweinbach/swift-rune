import Foundation
import Testing
@testable import Rune

#if !os(WASI)
@MainActor
@Suite("Fallible app and window startup", .serialized)
struct TryRunTests {
    private func app(_ initState: @escaping () -> Int = { 0 }) -> App<Int> {
        App("startup", size: Vec2(120, 80), init: initState) { value, _ in
            text("state \(value)").key("root")
        }
        .scene("empty") { state, _ in state = 1 }
        .scene("loaded") { state, _ in state = 2 }
    }

    private func folder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-start-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func fails(_ needle: String, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected startup error containing \(needle)")
        } catch {
            #expect(error.localizedDescription.contains(needle))
        }
    }

    @Test func noWindowFactoryOrInitialStateBeforeValidationAndHelp() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("out.json").path
        let html = dir.appendingPathComponent("out.html").path
        var starts = 0
        let scene = app { starts += 1; return 0 }
        for suffix in [[], ["--tree", tree], ["--html", html]] {
            let args = ["--scene", "typo"] + suffix
            fails("no scene \"typo\"") { try scene.tryRun(arguments: args) }
            fails("empty, loaded") { try scene.args(args).tryRun() }
        }
        let help = try scene.tryRunReport(arguments: ["--help"])
        #expect(help == nil)
        try tryRunWindowsWithArgs(arguments: ["-h"]) { _ in starts += 1; return [] }
        fails("--size is WxH") {
            try tryRunWindowsWithArgs(arguments: ["--size", "bad"]) { _ in starts += 1; return [] }
        }
        fails("no scene \"typo\"") {
            try tryRunWindowsWithArgs(arguments: ["--scene", "typo", "--tree", tree]) { _ in
                [AppWindowSpec.fromApp("main", scene).boxed()]
            }
        }
        fails("--scale is a number above 0") {
            try tryRunWindowsWithArgs(arguments: ["--tree", tree]) { _ in
                [AppWindowSpec.fromApp("main", scene).boxed(),
                 AppWindowSpec.fromApp("child", scene.args(["--scale", "0"])).boxed()]
            }
        }
        #expect(starts == 0)
        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(!FileManager.default.fileExists(atPath: html))
    }

    @Test func invalidFlagsScriptsAndPlaygroundReportStartupErrors() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.json").path
        let missing = dir.appendingPathComponent("missing.json").path
        let backdrop = dir.appendingPathComponent("no-backdrop.png").path
        let bad = dir.appendingPathComponent("bad.json")
        try Data("{ bad".utf8).write(to: bad)
        let cases: [([String], String)] = [
            (["--size"], "needs a value"), (["--size", "bad"], "--size is WxH"),
            (["--scale", "0"], "--scale is a number above 0"),
            (["--fps", "abc"], "not a number"), (["--fps", "0"], "--fps must be finite"),
            (["--variant", "1"], "--variant needs --playground"),
            (["--crop", "1,2"], "--crop is x,y,w,h"), (["--keys-theme", "neon"], "--keys-theme"),
            (["--html-widths", "0,-5"], "--html-widths"),
            (["--tree-at", "not-a-time", "--tree", out], "--tree-at"),
            (["--settle"], "--settle needs --snap, --tree, --video, --out, --strip or --frames"),
            (["--scroll-bars", "never"], "--scroll-bars"),
            (["--font-smoothing", "invalid"], "--font-smoothing"),
            (["--script", missing, "--tree", out], "missing.json"),
            (["--script", bad.path, "--tree", out], "bad.json"),
            (["--script", #"[{"t":0.1,"type":"bogus-event"}]"#, "--tree", out], "unknown event type bogus-event"),
            (["--window-script", missing], "missing.json"),
            (["--desktop", backdrop, "--tree", out], "no-backdrop.png"),
            (["--desktop", backdrop, "--size", "100x80", "--list-scenes"], "--list-scenes")
        ]
        for (argv, text) in cases {
            fails(text) { try app().tryRun(arguments: argv) }
        }
        fails("no story \"nope\"") {
            try app().playground(.init()).tryRun(arguments: ["--playground", "nope", "--tree", out])
        }
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func reportAndHeadlessOverridesAreScopedAcrossSuccessFailureAndNestedRuns() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let html = dir.appendingPathComponent("out.html")
        let tree = dir.appendingPathComponent("out.json")
        let audio = swapHeadlessAudioForThread(false)
        defer { setHeadlessAudioForThread(audio) }
        let outer = HeadlessRun.current
        let credentials = Credentials.isHeadlessRuntimeNoted
        let originalArgs = ToolingProcessArgs.extraArgs()
        var seen: [[String]] = []
        let target = app {
            seen.append(ToolingProcessArgs.extraArgs())
            #expect(isHeadlessAudio() && Credentials.isHeadlessRuntimeNoted)
            #expect(!displays().isEmpty)
            #expect(ToolingProcessArgs.isHeadless())
            return 0
        }
        for extra in [["--alpha", "1"], ["--beta", "2"], []] {
            let report = try target.tryRunReport(arguments: ["--html", html.path] + extra)
            #expect(report == nil)
            #expect(FileManager.default.fileExists(atPath: html.path))
            #expect(!isHeadlessAudio())
            #expect(HeadlessRun.current === outer)
            #expect(Credentials.isHeadlessRuntimeNoted == credentials)
            #expect(ToolingProcessArgs.extraArgs() == originalArgs)
        }
        #expect(seen == [["--alpha", "1"], ["--beta", "2"], []])
        let result = try target.tryRunReport(arguments: ["--tree", tree.path, "--cpu", "--scene", "loaded"])
        let report = try #require(result)
        #expect(report.size == Vec2(120, 80))
        let output = try String(contentsOf: tree, encoding: .utf8)
        #expect(output.contains("state 2"))
        #expect(HeadlessRun.current === outer)
        let nested = StartupScope(ToolingArgs.parse(["--tree", "outer", "--outside"]))
        enum Expected: Error { case cancelled }
        try nested.run {
            let saved = HeadlessRun.publish(HeadlessRun())
            let failed = StartupScope(ToolingArgs.parse(["--tree", "inner", "--inside"]))
            do {
                try failed.run {
                    #expect(HeadlessRun.current == nil)
                    #expect(ToolingProcessArgs.extraArgs() == ["--inside"])
                    _ = HeadlessRun.publish(HeadlessRun())
                    throw Expected.cancelled
                }
            } catch Expected.cancelled {}
            #expect(HeadlessRun.current === saved)
            #expect(ToolingProcessArgs.extraArgs() == ["--outside"])
        }
        #expect(!isHeadlessAudio())
        #expect(HeadlessRun.current === outer)
    }

    @Test func factoryReusesTheValidatedScriptAndPublishesIndependentReports() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("input.json")
        try Data(#"[{"t":0,"type":"mark","name":"before"}]"#.utf8).write(to: script)
        let out = dir.appendingPathComponent("tree.json")
        let original = HeadlessRun.current
        let snapshot = try tryRunWindowsWithArgsReport(arguments: ["--tree", out.path, "--script", script.path, "--cpu"]) {
            (available: [DisplayInfo]) in
            #expect(!available.isEmpty && available == displays())
            try? FileManager.default.removeItem(at: script)
            return [AppWindowSpec.fromApp("main", app()).boxed()]
        }
        let report = try #require(snapshot)
        #expect(report.scriptPath == script.path)
        #expect(report.events.count == 1)
        #expect(HeadlessRun.current === original)
    }

    @Test func singleAppAndFactoryReuseTheValidatedVirtualDesktop() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("background.png")
        let snap = dir.appendingPathComponent("snapshot.png")
        let tree = dir.appendingPathComponent("windows.json")
        let frame = Frame(width: 320, height: 200, rgba: [UInt8](repeating: 255, count: 320 * 200 * 4))
        try frame.writePNG(to: png)
        let args = ["--desktop", png.path, "--scale", "2", "--snap", snap.path, "--tree", tree.path, "--cpu"]
        let outer = HeadlessRun.current
        let result = try app().tryRunReport(arguments: args)
        let report = try #require(result)
        #expect(report.size == Vec2(160, 100) && report.scale == 2)
        #expect(report.desktopPath == png.path)
        #expect(report.windows.contains { $0.key == "main" })
        let decoded = try PortablePNG.decode(Data(contentsOf: snap))
        #expect(decoded.width == 320 && decoded.height == 200)
        #expect(HeadlessRun.current === outer)
        let second = try tryRunWindowsWithArgsReport(arguments: args) { (available: [DisplayInfo]) in
            #expect(available == displays() && available.count == 1)
            try? FileManager.default.removeItem(at: png)
            return [AppWindowSpec.fromApp("second", app()).boxed()]
        }
        let nested = try #require(second)
        #expect(nested.size == report.size && nested !== report)
        #expect(nested.windows.contains { $0.key == "second" })
        #expect(!FileManager.default.fileExists(atPath: png.path))
        #expect(HeadlessRun.current === outer)
    }

    @Test func perWindowArgumentsArePreflightedBeforeEitherStateFactory() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("tree.json").path
        var starts = 0
        let base = app { starts += 1; return 0 }
        fails("no scene \"missing\"") {
            try tryRunWindowsWithArgs(arguments: ["--tree", out, "--cpu"]) { (_: ToolingArgs) in
                [AppWindowSpec.fromApp("first", base).boxed(),
                 AppWindowSpec.fromApp("bad", base).args(["--scene", "missing"]).boxed()]
            }
        }
        #expect(starts == 0)
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func workerScopesKeepIndependentArgumentsAndPublishedReports() {
        let parent = StartupScope(ToolingArgs.parse(["--tree", "parent", "--owner"]))
        let incoming = HeadlessRun.current
        parent.run {
            let owner = HeadlessRun.publish(HeadlessRun())
            DispatchQueue.concurrentPerform(iterations: 32) { i in
                let before = HeadlessRun.current
                let previous = ToolingProcessArgs.extraArgs()
                let tag = "--client-\(i)"
                let scope = StartupScope(ToolingArgs.parse(["--tree", "worker", tag]))
                let result = scope.run {
                    #expect(HeadlessRun.current == nil)
                    let current = HeadlessRun.publish(HeadlessRun())
                    #expect(HeadlessRun.current === current)
                    #expect(ToolingProcessArgs.extraArgs() == [tag])
                    #expect(isHeadlessAudio() && Credentials.isHeadlessRuntimeNoted)
                }
                #expect(result != nil)
                #expect(HeadlessRun.current === before)
                #expect(ToolingProcessArgs.extraArgs() == previous)
            }
            #expect(HeadlessRun.current === owner)
            #expect(ToolingProcessArgs.extraArgs() == ["--owner"])
        }
        #expect(HeadlessRun.current === incoming)
    }

    @Test func headlessWorkersSuppressDesktopLaunchUntilTheLastGuardReturns() throws {
        enum Stop: Error { case now }
        let flags = CredentialsHeadlessFlag()
        let done = DispatchSemaphore(value: 0)
        #expect(!flags.anyScopedHeadlessActive)
        flags.withHeadlessScope {
            #expect(flags.isHeadlessRuntimeNoted)
            flags.noteHeadlessRuntime()
            do {
                try flags.withHeadlessScope { throw Stop.now }
                Issue.record("The inner guard swallowed the error")
            } catch Stop.now {}
            catch { Issue.record("Unexpected error \(error)") }
            #expect(flags.anyScopedHeadlessActive)
            Thread.detachNewThread {
                #expect(!flags.isHeadlessRuntimeNoted)
                #expect(flags.anyScopedHeadlessActive)
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 10) == .success)
        }
        #expect(!flags.anyScopedHeadlessActive)
        #expect(!flags.isHeadlessRuntimeNoted)

        let launch = StartupScope(ToolingArgs.parse(["--tree", "unused"]))
        launch.run {
            StartupScope(ToolingArgs.parse([])).run {
                #expect(Credentials.isHeadlessRuntimeNoted)
                #expect(CredentialsHeadlessFlag.shared.anyScopedHeadlessActive)
                #expect(!Credentials.system(environment: [:]).isPersistent)
            }
        }
    }

    @Test func alreadyReportedChecksSetExitThreeWithoutRepeatingTheSummary() {
        var stderr: [String] = []
        var code: Int32?
        let result = RuneStartup.handleResult(.failure(ToolingCheckFailed("synthetic")),
                                              writeStderr: { stderr.append($0) }, exitProcess: { code = $0 })
        #expect(!result && code == 3)
        #expect(stderr.isEmpty)
    }
}
#endif
