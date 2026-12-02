import Foundation
import Testing
@testable import Rune
@testable import RuneHot

@Suite("Phase 3 Swift Dylib Hot Reload & Quiet Respawn", .serialized)
struct RuneHotDylibTests {
    private struct CounterState: Codable, Equatable, Sendable {
        var count: Int = 10
        var label: String = "initial"
    }

    @Test("CodableHotViewPlugin migrates Codable state across plugin swaps and falls back cleanly on schema changes")
    func codableHotViewPluginStateMigration() {
        let pluginV1 = CodableHotViewPlugin<CounterState>(
            id: "Counter",
            makeState: { CounterState(count: 10, label: "v1") },
            view: { st, _ in
                col().w(300).h(200)
                    .child(text("v1:\(st.count):\(st.label)").key("readout"))
                    .child(el().key("inc").size(40, 20).onClick { state, _ in state.count += 1 })
            }
        )

        let rt = HotHostApp.makeRuntime(initialPlugin: pluginV1, viewport: Vec2(300, 200))
        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "readout")?.text == "v1:10:v1")

        // Click button inside lifted plugin state
        if let btn = rt.element(byKey: "inc") {
            let p = Vec2(btn.rect[0] + 10, btn.rect[1] + 10)
            rt.pointerMove(to: p, at: 0.1)
            rt.pointerDown(at: p, at: 0.11)
            rt.pointerUp(at: p, at: 0.12)
            _ = rt.frame(at: 0.13)
        }
        #expect(rt.element(byKey: "readout")?.text == "v1:11:v1")

        // Swap to v2 plugin with compatible Codable state -> count=11 preserved!
        let pluginV2 = CodableHotViewPlugin<CounterState>(
            id: "Counter",
            makeState: { CounterState(count: 0, label: "default") },
            view: { st, _ in
                col().w(300).h(200)
                    .child(text("v2:\(st.count):\(st.label)").key("readout"))
            }
        )
        rt.state.swap(to: pluginV2, generation: 2, elapsedMs: 180)
        rt.hotSwap(view: { box, cx in box.plugin.buildView(cx: &cx) }, at: 0.2)
        _ = rt.frame(at: 0.2)

        #expect(rt.state.generation == 2)
        #expect(rt.state.lastMigrationError == nil)
        #expect(rt.element(byKey: "readout")?.text == "v2:11:v1")

        // Swap to incompatible schema -> gracefully resets to default without crashing!
        struct IncompatibleState: Codable { var requiredField: UUID }
        let pluginV3 = CodableHotViewPlugin<IncompatibleState>(
            id: "CounterV3",
            makeState: { IncompatibleState(requiredField: UUID()) },
            view: { _, _ in text("v3-reset").key("readout") }
        )
        rt.state.swap(to: pluginV3, generation: 3, elapsedMs: 210)
        rt.hotSwap(view: { box, cx in box.plugin.buildView(cx: &cx) }, at: 0.3)
        _ = rt.frame(at: 0.3)

        #expect(rt.state.lastMigrationError != nil)
        #expect(rt.element(byKey: "readout")?.text == "v3-reset")
    }

    @Test("HotDylibCompiler parses Swift compiler diagnostics into structured HotBuildErrors")
    func parseSwiftCompilerErrors() {
        let stderr = """
        /tmp/Design.swift:42:15: error: cannot find 'missingColor' in scope
        /tmp/Card.swift:18:5: warning: unused variable
        /tmp/Card.swift:99:8: error: value of type 'El<State>' has no member 'bogus'
        """
        let errors = HotDylibCompiler.parseSwiftErrors(stderr)
        #expect(errors.count == 2)
        #expect(errors[0].source == "swift")
        #expect(errors[0].file == "/tmp/Design.swift")
        #expect(errors[0].line == 42)
        #expect(errors[0].message == "cannot find 'missingColor' in scope")
        #expect(errors[1].file == "/tmp/Card.swift")
        #expect(errors[1].line == 99)
    }

    @Test("HotRespawnBridge round-trips state JSON and RuntimeUISnapshot via RUNE_HOT_RESTORE")
    func respawnBridgeRoundTrip() throws {
        let rt = Runtime<CounterState>(
            state: CounterState(count: 77, label: "respawn"),
            viewport: Vec2(400, 300),
            pixelScale: 2.0,
            systemDark: false
        ) { state, _ in
            col().key("root").w(400).h(300).child(
                col().key("list").w(400).h(150).scrollY().child(
                    text("\(state.count)").key("item").h(800)
                )
            )
        }
        rt.hotStateCodec = .codable()
        _ = rt.frame(at: 0.0)
        let listPath = rt.element(byKey: "list")!.path
        rt.scrollOffsets[listPath] = Vec2(0, 185)

        let prepared = try HotRespawnBridge.prepareRespawnEnvironment(
            from: rt,
            windowFrame: [100, 120, 800, 600],
            activeScene: "main",
            activeStory: "Design/Card"
        )
        #expect(prepared.environment[HotRespawnBridge.quietEnvKey] == "1")
        #expect(FileManager.default.fileExists(atPath: prepared.envelopeURL.path))

        let consumed = try #require(HotRespawnBridge.consumeEnvelopeFromEnvironment(env: prepared.environment))
        // Temp handoff file should be cleaned up automatically
        #expect(!FileManager.default.fileExists(atPath: prepared.envelopeURL.path))
        #expect(consumed.windowFrame == [100, 120, 800, 600])
        #expect(consumed.activeStory == "Design/Card")

        // Apply onto a brand new Runtime
        let rt2 = Runtime<CounterState>(
            state: CounterState(),
            viewport: Vec2(400, 300),
            pixelScale: 2.0,
            systemDark: true
        ) { state, _ in
            col().key("root").w(400).h(300).child(
                col().key("list").w(400).h(150).scrollY().child(
                    text("\(state.count)").key("item").h(800)
                )
            )
        }
        rt2.hotStateCodec = .codable()
        _ = rt2.frame(at: 0.0)
        HotRespawnBridge.applyEnvelope(consumed, to: rt2)
        _ = rt2.frame(at: 0.1)

        #expect(rt2.state.count == 77)
        #expect(rt2.state.label == "respawn")
        #expect(rt2.systemDark == false)
        #expect(rt2.scrollOffsets[listPath]?.y == 185)
    }

    @Test("HotSessionCoordinator classifies file tiers accurately")
    func changeTierClassification() {
        let theme = URL(fileURLWithPath: "/proj/design/theme.json")
        let shaders = URL(fileURLWithPath: "/proj/Shaders")
        #expect(HotSessionCoordinator.classify(theme, themeURL: theme, shaderDir: shaders) == .theme)
        #expect(HotSessionCoordinator.classify(URL(fileURLWithPath: "/proj/Shaders/glow.metal"), themeURL: theme, shaderDir: shaders) == .shader)
        #expect(HotSessionCoordinator.classify(URL(fileURLWithPath: "/proj/Sources/View.swift"), themeURL: theme, shaderDir: shaders) == .swiftPlugin)
        #expect(HotSessionCoordinator.classify(URL(fileURLWithPath: "/proj/Package.swift"), themeURL: theme, shaderDir: shaders) == .respawnRequired)
        #expect(HotSessionCoordinator.classify(URL(fileURLWithPath: "/proj/Sources/CRuneGL/renderer.c"), themeURL: theme, shaderDir: shaders) == .respawnRequired)
        #expect(HotSessionCoordinator.classify(URL(fileURLWithPath: "/proj/Assets/icon.png"), themeURL: theme, shaderDir: shaders) == .asset)
    }

    #if os(macOS)
    @Test("End-to-end direct swiftc .dylib compilation, dlopen hot-swap, Codable state migration, and single-image MemoCache identity")
    func endToEndSwiftDylibCompileAndHotSwap() throws {
        // Locate package root & prebuilt libRuneDynamicRuntime.dylib
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // RuneHotTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // swift-rune
        let binPath = repoRoot.appendingPathComponent(".build/out/Products/Debug", isDirectory: true)
        guard let runtimeDylib = HotDylibCompiler.locateDynamicRuntime(in: binPath) else {
            // Only runs when RuneDynamicRuntime has been built (as verified in Phase 3)
            return
        }
        #expect(FileManager.default.fileExists(atPath: runtimeDylib.path))

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-hot-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let pluginSrc = workDir.appendingPathComponent("DesignPlugin.swift")
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        let compiler = HotDylibCompiler(config: HotDylibCompiler.Config(
            binPath: binPath,
            packageRoot: repoRoot,
            cacheDir: cacheDir,
            moduleName: "LiveDesignPlugin"
        ))

        // Generation 1 source
        let gen1Code = """
        import Foundation
        import Rune
        import RuneHot

        public struct LiveDesignState: Codable, Sendable {
            public var count: Int = 42
            public init() {}
        }

        @_cdecl("rune_hot_create_plugin")
        public func runeHotCreatePlugin() -> UnsafeMutableRawPointer {
            let memoPtr = UInt(bitPattern: ObjectIdentifier(MemoCache.shared))
            let plugin = CodableHotViewPlugin<LiveDesignState>(
                id: "LiveDesign",
                title: "Gen1",
                makeState: { LiveDesignState() },
                view: { state, _ in
                    col().key("root").w(300).h(200)
                        .child(text("gen1:\\(state.count):\\(memoPtr)").key("out"))
                        .child(el().key("bump").size(40, 20).onClick { s, _ in s.count += 57 })
                }
            )
            return HotPluginABI.export(plugin)
        }
        """
        try Data(gen1Code.utf8).write(to: pluginSrc)
        let gen1Res = compiler.compile(sourceFiles: [pluginSrc])
        guard case .success(let out1) = gen1Res else {
            if case .failure(let f) = gen1Res {
                Issue.record("Gen1 compile failed: \(f.errors.map(\.description).joined(separator: "\n"))")
            }
            return
        }
        #expect(out1.generation == 1)
        #expect(FileManager.default.fileExists(atPath: out1.dylibURL.path))

        // Generation 2 source (updated UI text + new optional Codable field!)
        let gen2Code = """
        import Foundation
        import Rune
        import RuneHot

        public struct LiveDesignState: Codable, Sendable {
            public var count: Int = 0
            public var badge: String? = "new"
            public init() {}
        }

        @_cdecl("rune_hot_create_plugin")
        public func runeHotCreatePlugin() -> UnsafeMutableRawPointer {
            let memoPtr = UInt(bitPattern: ObjectIdentifier(MemoCache.shared))
            let plugin = CodableHotViewPlugin<LiveDesignState>(
                id: "LiveDesign",
                title: "Gen2",
                makeState: { LiveDesignState() },
                view: { state, _ in
                    col().key("root").w(300).h(200)
                        .child(text("gen2:\\(state.count):\\(memoPtr)").key("out"))
                }
            )
            return HotPluginABI.export(plugin)
        }
        """
        try Data(gen2Code.utf8).write(to: pluginSrc)
        let gen2Res = compiler.compile(sourceFiles: [pluginSrc])
        guard case .success(let out2) = gen2Res else {
            if case .failure(let f) = gen2Res {
                Issue.record("Gen2 compile failed: \(f.errors.map(\.description).joined(separator: "\n"))")
            }
            return
        }
        #expect(out2.generation == 2)
        #expect(out2.dylibURL.path != out1.dylibURL.path)

        // Generation 3 source (deliberate syntax error -> structured HotBuildError)
        let gen3Bad = """
        import Rune
        func broken() { let x = unknownSymbolInHotPlugin }
        """
        try Data(gen3Bad.utf8).write(to: pluginSrc)
        let gen3Res = compiler.compile(sourceFiles: [pluginSrc])
        if case .success = gen3Res {
            Issue.record("Expected gen3 syntax error to fail compilation")
        } else if case .failure(let f) = gen3Res {
            #expect(!f.errors.isEmpty)
            #expect(f.errors.first?.line == 2)
        }

        // Compile and run a thin dynamic host executable linked ONLY against libRuneDynamicRuntime.dylib
        let hostSrc = workDir.appendingPathComponent("ThinHost.swift")
        let hostExe = workDir.appendingPathComponent("ThinHost")
        let hostCode = """
        import Foundation
        import Rune
        import RuneHot

        let args = CommandLine.arguments
        let dylib1 = URL(fileURLWithPath: args[1])
        let dylib2 = URL(fileURLWithPath: args[2])
        let hostMemoPtr = UInt(bitPattern: ObjectIdentifier(MemoCache.shared))

        let loader = HotDylibLoader()
        guard case .success(let p1) = loader.loadPlugin(at: dylib1) else {
            fputs("failed loading dylib1\\n", stderr); exit(11)
        }
        let rt = HotHostApp.makeRuntime(initialPlugin: p1, viewport: Vec2(300, 200))
        _ = rt.frame(at: 0.0)
        let t1 = rt.element(byKey: "out")?.text ?? ""
        guard t1 == "gen1:42:\\(hostMemoPtr)" else {
            fputs("unexpected gen1 text: \\(t1) expected gen1:42:\\(hostMemoPtr)\\n", stderr); exit(12)
        }

        // Click bump button -> count becomes 99
        if let bump = rt.element(byKey: "bump") {
            let pt = Vec2(bump.rect[0] + 10, bump.rect[1] + 10)
            rt.pointerMove(to: pt, at: 0.1)
            rt.pointerDown(at: pt, at: 0.11)
            rt.pointerUp(at: pt, at: 0.12)
            _ = rt.frame(at: 0.13)
        }

        // Hot-swap to gen2.dylib -> preserves count == 99 AND shares MemoCache.shared identity!
        guard case .success(let p2) = loader.loadPlugin(at: dylib2) else {
            fputs("failed loading dylib2\\n", stderr); exit(13)
        }
        rt.state.swap(to: p2, generation: 2)
        rt.hotSwap(view: { box, cx in box.plugin.buildView(cx: &cx) }, at: 0.2)
        _ = rt.frame(at: 0.2)
        let t2 = rt.element(byKey: "out")?.text ?? ""
        guard t2 == "gen2:99:\\(hostMemoPtr)" else {
            fputs("unexpected gen2 text: \\(t2) expected gen2:99:\\(hostMemoPtr)\\n", stderr); exit(14)
        }
        print("HOT_SWAP_OK:\\(t1)->\\(t2)")
        """
        try Data(hostCode.utf8).write(to: hostSrc)

        let buildHost = Process()
        buildHost.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        var hostArgs = [
            "swiftc", "-swift-version", "6", "-Onone",
            "-I", binPath.path,
            "-I", binPath.appendingPathComponent("Modules").path,
            "-L", binPath.path,
            "-lRuneDynamicRuntime",
            "-Xlinker", "-rpath", "-Xlinker", binPath.path,
        ]
        for rel in ["Sources/CRuneGL/include", "Sources/CRuneOffscreenGL/include", "Sources/CRuneDesktopText/include", "Sources/CRuneNotify/include"] {
            let p = repoRoot.appendingPathComponent(rel).path
            if FileManager.default.fileExists(atPath: p) {
                hostArgs.append(contentsOf: ["-Xcc", "-I\(p)"])
            }
        }
        let genMaps = repoRoot.appendingPathComponent(".build/out/Intermediates.noindex/GeneratedModuleMaps")
        if let maps = try? FileManager.default.contentsOfDirectory(at: genMaps, includingPropertiesForKeys: nil) {
            for m in maps where m.pathExtension == "modulemap" {
                hostArgs.append(contentsOf: ["-Xcc", "-fmodule-map-file=\(m.path)"])
            }
        }
        hostArgs.append(contentsOf: ["-o", hostExe.path, hostSrc.path])
        buildHost.arguments = hostArgs
        let hostErr = Pipe()
        buildHost.standardError = hostErr
        try buildHost.run()
        let hostErrData = hostErr.fileHandleForReading.readDataToEndOfFile()
        buildHost.waitUntilExit()
        #expect(buildHost.terminationStatus == 0, "ThinHost compile failed: \(String(decoding: hostErrData, as: UTF8.self))")

        // Execute the thin dynamic host loading gen1 -> mutating state -> swapping gen2!
        let runHost = Process()
        runHost.executableURL = hostExe
        runHost.arguments = [out1.dylibURL.path, out2.dylibURL.path]
        let runOut = Pipe()
        let runErr = Pipe()
        runHost.standardOutput = runOut
        runHost.standardError = runErr
        try runHost.run()
        let outStr = String(decoding: runOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errStr = String(decoding: runErr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        runHost.waitUntilExit()
        #expect(runHost.terminationStatus == 0, "ThinHost failed (\(runHost.terminationStatus)): \(errStr)")
        #expect(outStr.contains("HOT_SWAP_OK:"))
    }
    #endif
}
