// crates/rune/src/tooling/headless/windows.rs and virtual_desktop/window.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Dynamic headless window startup", .serialized)
struct HeadlessDynamicLaunchTests {
    private final class Opens {
        var built = 0
        var handles: [WindowHandle] = []
    }

    private func app(_ name: String) -> App<Void> {
        App(title: name, size: Vec2(24, 20), state: ()) { _, _ in
            el().sizeFull().key(name).bg(.white)
        }.windowOptions(WindowOptions(hasShadow: false, borderless: true, position: (0, 0)))
    }

    private func run(desktop: Bool, opens: Opens, childArgs: [String]?) throws -> HeadlessRunner.Output {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            HeadlessRun.clearCurrent()
        }
        var flags = ["--scene", "open", "--window", "child", "--scale", "1", "--force-cpu",
                     "--tree", root.appendingPathComponent("window.json").path]
        if desktop {
            let backdrop = root.appendingPathComponent("desktop.png")
            try Frame(width: 64, height: 64, rgba: Array(repeating: 255, count: 64 * 64 * 4)).writePNG(to: backdrop)
            flags += ["--desktop", backdrop.path]
        }
        let child = app("new-child").initState { opens.built += 1 }
        let parent = app("primary").scene("open") { _, _ in
            var spec = AppWindowSpec.fromApp("child", child)
            if let childArgs { spec = spec.args(childArgs) }
            opens.handles.append(RuneMultiWindow.openWindow(spec))
        }
        return try RuneMultiWindow.runHeadless(
            [AppWindowSpec.fromApp("main", parent).boxed()], args: ToolingArgs.parseChecked(flags))
    }

    @Test(arguments: [false, true])
    func aSceneCanOpenAChildWithoutMakingItRunThatScene(desktop: Bool) throws {
        let opens = Opens()
        let output = try run(desktop: desktop, opens: opens, childArgs: nil)
        #expect(opens.built == 1)
        #expect(opens.handles.count == 1)
        #expect(output.windowKeys.contains("child"))
        #expect(String(decoding: output.treeJSON, as: UTF8.self).contains("new-child"))
    }

    @Test(arguments: [false, true])
    func invalidArgumentsFailBeforeTheChildIsConstructed(desktop: Bool) throws {
        // num_val rejects a malformed token before the separate fps range
        // check. Both diagnostics should survive the queued-open boundary.
        let examples = [
            (["--fps", "invalid"], "not a number: invalid"),
            (["--fps", "0"], "--fps must be finite and above zero"),
            (["--scene", "absent"], #"no scene "absent". No scenes are registered."#),
        ]
        for (flags, message) in examples {
            let opens = Opens()
            #expect(throws: ToolingError.invalidArgument(message)) {
                _ = try run(desktop: desktop, opens: opens, childArgs: flags)
            }
            let handle = try #require(opens.handles.first)
            #expect(handle.isClosed)
            #expect(handle.failure() == message)
            #expect(opens.built == 0)
        }
    }

    @Test func aStaticDesktopWindowConsumesItsOriginalHandleQueue() throws {
        let spec = AppWindowSpec.fromApp("window", app("static")).boxed()
        let window = spec.makeHostEntry().makeDesktopMember(scale: 1, dark: true, isMain: true)
        let desktop = VirtualDesktop.single(scale: 1)
        window.start(desktop: desktop)
        window.advance(dt: 0)
        spec.handle.setLogicalPosition((12.5, 20.25))
        #expect(spec.handle.headlessPending)
        #expect(window.hasPending)
        _ = window.drain(desktop: desktop, t: 0)
        #expect(Array(window.frame.prefix(2)) == [12.5, 20.25])
        #expect(!spec.handle.headlessPending)
        spec.handle.close()
        _ = window.drain(desktop: desktop, t: 0)
        #expect(window.isFinished && spec.handle.isClosed)
    }

    @Test func aRunnerWithoutAViewFailsHeadlessWithoutCallingTheRunner() throws {
        let custom = AnyWindowSpec(title: "runner") { _ in Issue.record("Called a native runner") }
        let args = try ToolingArgs.parseChecked(["--frames", "1", "--force-cpu"])
        do {
            _ = try RuneMultiWindow.runHeadless([custom], args: args)
            Issue.record("A bare native runner supplied no view")
        } catch ToolingError.invalidArgument(let message) {
            #expect(message.contains("AppWindowSpec"))
        }
    }

    @Test func selectedDesktopPeerUsesItsPrimaryScene() throws {
        var app = App(title: "primary", size: Vec2(24, 20), state: 0) { _, _ in
            el().sizeFull()
        }.scene("open") { state, _ in state = 42 }
        app.sharedWindow(SharedWindowSpec<Int>("peer", title: "Peer", size: Vec2(24, 20)) { state, _ in
            el().sizeFull().key("shared-\(state)")
        })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            HeadlessRun.clearCurrent()
        }
        let file = root.appendingPathComponent("backdrop.png")
        try Frame(width: 64, height: 64, rgba: Array(repeating: 255, count: 64 * 64 * 4)).writePNG(to: file)
        let args = try ToolingArgs.parseChecked([
            "--scene", "open", "--window", "peer", "--scale", "1", "--force-cpu", "--desktop", file.path,
            "--tree", root.appendingPathComponent("window.json").path,
        ])
        let out = try RuneMultiWindow.runHeadless([AppWindowSpec.fromApp("main", app).boxed()], args: args)
        #expect(String(decoding: out.treeJSON, as: UTF8.self).contains("shared-42"))
    }

    @Test func canonicallyEquivalentKeysSelectDistinctWindows() throws {
        let first = "Café", second = "Cafe\u{301}"
        let windows = [AppWindowSpec.fromApp(first, app("composed")).boxed(),
                       AppWindowSpec.fromApp(second, app("decomposed")).boxed()]
        defer { HeadlessRun.clearCurrent() }
        for steps in ["[]", #"[{"type":"window","key":"Cafe\u0301","t":0}]"#] {
            let flags = try ToolingArgs.parseChecked(["--script", steps, "--window", second, "--force-cpu"])
            let output = try RuneMultiWindow.runHeadless(windows, args: flags)
            #expect(String(decoding: output.treeJSON, as: UTF8.self).contains("decomposed"))
        }
    }
}
