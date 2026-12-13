// crates/rune/src/tooling/headless/scene_window_tests.rs
#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Scene-created shared windows", .serialized)
struct SceneWindowTests {
    private struct Model {
        var number = 0
    }

    // Deliberately non-Sendable. A scene can hold a UI thread's local model.
    private final class Local {
        var drops: [String] = []
    }

    private final class OnDrop {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
        deinit { body() }
    }

    private static func peer(
        _ key: String, _ title: String, alt: Bool = false, size: Vec2 = Vec2(90, 60)
    ) -> SharedWindowSpec<Model> {
        SharedWindowSpec(key, title: title, size: size) { model, cx in
            let kind = alt ? "alt" : "popout"
            return el().key("\(kind)-\(cx.windowKey ?? "none")-\(model.number)").wFull().hFull()
                .bg(alt ? Color(r: 0, g: 1, b: 0, a: 1) : Color(r: 0, g: 0, b: 1, a: 1))
        }
    }

    private static func tracked<T>(
        _ spec: SharedWindowSpec<T>, _ log: Local, recursive: Bool = false
    ) -> SharedWindowSpec<T> {
        let key = spec.key
        let flag = OnDrop {
            log.drops.append(key)
            if recursive { sceneWindow(peer("reentrant", "Reentrant")) }
        }
        return spec.onReady { [flag] _ in _ = flag }
    }

    private static func app(_ log: Local = Local()) -> App<Model> {
        App(title: "Main Window", size: Vec2(200, 120), state: Model()) { state, _ in
            el().key("main-\(state.number)").wFull().hFull().bg(Color(r: 1, g: 0, b: 0, a: 1))
        }.scene("plain") { model, _ in model.number = 0 }
            .scene("popout") { model, _ in
                model.number = 42
                sceneWindow(peer("popout-0", "Popout 0"))
            }.scene("dups") { model, _ in
                model.number = 7
                sceneWindow(tracked(peer("", "Empty"), log))
                sceneWindow(tracked(peer("main", "Repeated primary"), log))
                sceneWindow(peer("popout-0", "First Popout"))
                sceneWindow(tracked(peer("popout-0", "Duplicate", alt: true, size: Vec2(120, 80)), log))
                sceneWindow(peer("popout-1", "Popout 1", alt: true, size: Vec2(70, 50)))
            }.scene("wrong") { model, _ in
                model.number = 9
                let other = SharedWindowSpec<Local>("wrong", title: "Other", size: Vec2(60, 40)) { _, _ in el() }
                sceneWindow(tracked(other, log))
                sceneWindow(peer("popout-0", "Valid Popout", size: Vec2(85, 55)))
            }
    }

    @Test func nestedScopeRestoresAfterAThrowAndReentrantDeinit() {
        enum Stopped: Error { case aborted }
        let drops = Local()
        sceneWindow(Self.tracked(Self.peer("outside", "Outside"), drops, recursive: true))
        #expect(drops.drops == ["outside"])
        let (_, setup, raw) = withSceneSetupWindows {
            sceneHover("outer")
            sceneWindow(Self.peer("a", "A"))
            do {
                _ = try withSceneSetupWindows { () throws -> Void in
                    sceneHover("inner")
                    sceneWindow(Self.tracked(Self.peer("inner", "Inner"), drops, recursive: true))
                    throw Stopped.aborted
                }
                Issue.record("The inner setup should throw")
            } catch {}
            #expect(drops.drops == ["outside", "inner"])
            _ = withSceneSetup { sceneWindow(Self.peer("preview", "Preview")) }
            sceneFocus("key", ring: true)
            sceneWindow(Self.peer("b", "B"))
        }
        #expect(setup == SceneSetup(hover: "outer", focus: ("key", true)))
        #expect(downcastSceneWindows(raw, as: Model.self).map(\.key) == ["a", "b"])
        let (_, clean, windows) = withSceneSetupWindows {}
        #expect(clean.isEmpty && windows.isEmpty)
    }

    @Test func localModelAndMismatchedTypes() {
        let log = Local()
        let specs = downcastSceneWindows(withSceneSetupWindows {
            sceneWindow(SharedWindowSpec<Local>("first", title: "Local", size: Vec2(80, 60)) { _, _ in el() })
            sceneWindow(Self.tracked(Self.peer("other", "Wrong model"), log))
            sceneWindow(SharedWindowSpec<Local>("second", title: "Local", size: Vec2(80, 60)) { _, _ in el() })
        }.2, as: Local.self)
        #expect(specs.map(\.key) == ["first", "second"])
        #expect(log.drops == ["other"])
    }

    private func pool(_ app: App<Model>, scene: String, size: String? = nil) -> HeadlessWindowPool {
        var arguments = ["--scene", scene, "--window", "popout-0", "--scale", "1"]
        if let size { arguments += ["--size", size] }
        let args = ToolingArgs.parse(arguments)
        let wake = HeadlessWakeSignal()
        let window = HeadlessHostedWindow(spec: .fromApp("main", app), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: args, selected: false, applyScene: true,
                                             scale: 1, dark: true, wake: wake))
        return HeadlessWindowPool(windows: [window], args: args, desktop: .single(scale: 1),
                                  scale: 1, dark: true, wake: wake)
    }

    @Test func hostsBeforeFirstFrameAndRejectsConflictingSpecs() throws {
        let log = Local()
        let host = pool(Self.app(log), scene: "dups")
        #expect(host.windows.map(\.key) == ["main", "popout-0", "popout-1"])
        #expect(host.capture == 1 && host.active == 1)
        #expect(log.drops.sorted() == ["", "main", "popout-0"])
        let captured = try #require(host.windows.dropFirst().first)
        #expect(captured.viewport == Vec2(90, 60))
        captured.step(dt: 0, desktop: .single(scale: 1), realT: 0)
        let tree = try JSONSerialization.jsonObject(with: captured.treeJSONData(realTime: 0, settle: nil))
        #expect((tree as? [String: Any])?["title"] as? String == "First Popout")
        #expect(captured.hasKey("popout-popout-0-7"))

        let sized = pool(Self.app(), scene: "popout", size: "130x75")
        #expect(sized.capture == 1 && sized.windows.last?.viewport == Vec2(130, 75))
        let plain = pool(Self.app(), scene: "plain")
        #expect(plain.windows.map(\.key) == ["main"])
        #expect(plain.capture == nil)
    }

    @Test func initSetupAndAppHandleWindowsShareTheSameModelBeforeFrameZero() throws {
        var app = Self.app().initState {
            sceneWindow(Self.peer("from-init", "From Init"))
            sceneWindow(Self.peer("static", "Repeated static", alt: true))
            return Model(number: 12)
        }.setup { _ in
            sceneWindow(Self.peer("from-init", "Repeated init", alt: true))
            sceneWindow(Self.peer("from-setup", "From Setup", alt: true))
        }
        let handle = app.handle()
        app.sharedWindow(Self.peer("static", "Static"))
        handle.openSharedWindow(Self.peer("from-handle", "From Handle"))
        let runtime = app.headlessRuntime(env: Env(scale: 1))
        #expect(runtime.sharedWindowKeys() == ["static", "from-handle", "from-init", "from-setup"])
        let setup = runtime.withWindow("from-setup") { rt in
            _ = rt.frame(at: 0)
            return rt.find("alt-from-setup-12") != nil
        }
        #expect(setup == true)
        let initialized = runtime.withWindow("from-init") { rt in
            _ = rt.frame(at: 0)
            #expect(rt.find("popout-from-init-12") != nil)
            rt.update { model, _ in model.number = 77 }
            return true
        }
        try #require(initialized == true)
        #expect(runtime.state.number == 77)
        let updated = runtime.withWindow("from-setup") { rt in
            _ = rt.frame(at: 0)
            return rt.find("alt-from-setup-77") != nil
        }
        #expect(updated == true)
    }

    @Test func playgroundPreviewCannotOpenLiveWindows() throws {
        let app = Self.app().playground(PlaygroundHost<Model>().enabled(true))
        let runtime = app.headlessRuntime(size: Vec2(800, 500), env: Env(scale: 1))
        _ = runtime.frame(at: 0)
        try runtime.openPlayground(at: "popout")
        _ = runtime.frame(at: 0)
        #expect(runtime.sharedWindowKeys().isEmpty)
        #expect(withSceneSetupWindows {}.2.isEmpty)
    }

    @Test func snapTreeListAndSizeAreIsolatedAcrossScenes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("scene.png")
        let tree = dir.appendingPathComponent("scene.json")
        let flags = ["--window", "popout-0", "--scale", "1", "--snap", image.path, "--tree", tree.path]
        let out = try HeadlessRunner.run(Self.app(), args: .parse(["--scene", "popout"] + flags))
        #expect(out.finalFrame.width == 90 && out.finalFrame.height == 60)
        let mid = (30 * 90 + 45) * 4
        let px = out.finalFrame.rgba
        #expect(px[mid] < 10 && px[mid + 1] < 10 && px[mid + 2] > 245)
        #expect(FileManager.default.fileExists(atPath: image.path))
        let data = try Data(contentsOf: tree)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(root?["title"] as? String == "Popout 0")
        let elements = try #require(root?["elements"] as? [[String: Any]])
        #expect(elements.contains { ($0["key"] as? String) == "popout-popout-0-42" })
        let log = Local()
        let sized = try HeadlessRunner.run(Self.app(log),
            args: .parse(["--scene", "wrong", "--size", "110x50"] + flags))
        #expect(log.drops == ["wrong"])
        #expect(sized.finalFrame.width == 110 && sized.finalFrame.height == 50)
        let listing = try HeadlessRunner.run(Self.app(), args: .parse(["--scene", "popout", "--list-windows"]))
        #expect(listing.windowKeys == ["main", "popout-0"])
        do {
            _ = try HeadlessRunner.run(Self.app(), args: .parse(["--scene", "plain"] + flags))
            Issue.record("This scene should have no popout")
        } catch ToolingError.unknownWindow(let key, _) {
            #expect(key == "popout-0")
        }
    }

    @Test func registrationDoesNotGrowElementOrTransactionStorage() {
        // Swift stores layout and transaction data inline. Compare against
        // Swift's pre-registration storage, including platform-specific flags.
        #expect(MemoryLayout<El<Model>>.stride <= 608)
        #if os(Linux) && arch(x86_64)
        #expect(MemoryLayout<Tx>.stride <= 1048)
        #endif
    }

    @Test func selectedStaticPeerUsesThePrimarySceneDuringStartupValidation() throws {
        var app = Self.app()
        app.sharedWindow(Self.peer("export", "Export"))
        let root = AppWindowSpec.fromApp("main", app)
        let specs = RuneMultiWindow.flatten([root.boxed()])
        #expect(specs.map(\.key) == ["main", "export"])
        let args = ToolingArgs.parse(["--window", "export", "--scene", "popout", "--scale", "1"])
        #expect(try RuneStartup.validateWindows(specs, args: args))
        let output = try HeadlessRunner.run(app, args: args)
        #expect(output.windowKeys == ["main", "export", "popout-0"])
        let tree = try JSONSerialization.jsonObject(with: output.treeJSON) as? [String: Any]
        let elements = try #require(tree?["elements"] as? [[String: Any]])
        #expect(elements.contains { ($0["key"] as? String) == "popout-export-42" })
    }

    @Test func directRunKeepsStartupPeersAndPullBasedStepperPeers() throws {
        let app = Self.app().initState {
            sceneWindow(Self.peer("init-peer", "From Init"))
            return Model(number: 18)
        }
        let output = try HeadlessRunner.run(app, args: .parse(["--scale", "1", "--at", "0"]))
        #expect(output.windowKeys == ["main", "init-peer"])
        let scene = try HeadlessRunner.run(Self.app(), args: .parse(["--scene", "popout", "--scale", "1"]))
        #expect(scene.windowKeys == ["main", "popout-0"])
        let stepper = try Self.app().headlessStepper(.init(scene: "popout"))
        #expect(stepper.runtime.sharedWindowKeys() == ["popout-0"])
        let number = stepper.runtime.withWindow("popout-0") { $0.state.number }
        #expect(number == 42)
    }
}
#endif
