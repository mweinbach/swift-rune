import Foundation

extension ProjectScaffold {
    func swiftFiles() -> [(String, String)] {
        [
            ("Package.swift", swiftManifest),
            ("Sources/App/Model.swift", "struct State: Codable {\n    var on = false\n}\n"),
            ("Sources/App/View.swift", Self.swiftView),
            ("Sources/App/Plugin.swift", swiftPlugin),
            ("Sources/App/App.swift", Self.swiftApp),
            ("Tests/AppTests/AppTests.swift", Self.swiftTests),
        ]
    }

    var swiftManifest: String {
        let dependency: String
        let identity: String
        switch source {
        case .path(let path):
            dependency = ".package(path: \(String(reflecting: path.path)))"
            identity = path.lastPathComponent.lowercased()
        case .git(let url, let revision):
            let location = revision.map { "revision: \(String(reflecting: $0))" }
                ?? "branch: \(String(reflecting: kind.branch))"
            dependency = ".package(url: \(String(reflecting: url)), \(location))"
            let base = url.split { $0 == "/" || $0 == ":" }.last.map(String.init)?.lowercased() ?? "swift-rune"
            identity = base.hasSuffix(".git") ? String(base.dropLast(4)) : base
        }
        let package = String(reflecting: identity)
        return """
        // swift-tools-version: 6.4
        import Foundation
        import PackageDescription

        // The live plugin and the host must share one copy of the Rune runtime.
        let runtime: [Target.Dependency] = ProcessInfo.processInfo.environment["RUNE_DEV_HOT"] == "1"
            ? [.product(name: "RuneDynamicRuntime", package: \(package))]
            : [.product(name: "Rune", package: \(package)), .product(name: "RuneHot", package: \(package))]

        let package = Package(
            name: "\(packageName)",
            platforms: [.macOS(.v14)],
            products: [.executable(name: "\(packageName)", targets: ["App"])],
            dependencies: [
                \(dependency),
            ],
            targets: [
                .executableTarget(name: "App", dependencies: runtime),
                .testTarget(name: "AppTests", dependencies: ["App"] + runtime),
            ]
        )

        """
    }

    private static let swiftApp = """
    import Rune
    import RuneHot

    @main
    enum LightsApp {
        static func main() throws {
            let plugin = makePlugin()
            let app = HotHostApp.makeApp(initialPlugin: plugin, size: Vec2(360, 220))
                .scene("on") { _, _ in plugin.mutateState { $0.on = true } }
            try app.run()
        }
    }

    """

    private var swiftPlugin: String {
        """
        import RuneHot

        func makePlugin() -> CodableHotViewPlugin<State> {
            CodableHotViewPlugin(id: "\(packageName)", title: "\(title)", makeState: { State() }, view: view)
        }

        @_cdecl("rune_hot_create_plugin")
        public func runeHotCreatePlugin() -> UnsafeMutableRawPointer {
            HotPluginABI.export(makePlugin())
        }

        """
    }

    private static let swiftView = """
    import Rune

    // Edits inside this function are applied live by `rune dev`.
    func view(_ state: State, _ cx: inout Cx<State>) -> El<State> {
        let theme = Tok.theme(dark: cx.systemDark)
        let title: El<State> = text(state.on ? "Lights on" : "Lights off")
            .font(Tok.Typography.title)
            .color(theme.text)
        let knob: El<State> = el()
            .key("knob")
            .size(18, 18)
            .rounded(9)
            .bg(theme.knob)
            .absolute(x: state.on ? 18 : 2, y: 2)
            .animateLayout(Tok.Motion.SNAPPY)
        let control: El<State> = el()
            .key("switch")
            .role(.switchControl)
            .label("Lights")
            .checked(state.on)
            .focusable(true)
            .size(38, 22)
            .rounded(11)
            .bg(state.on ? Tok.accent(0, dark: cx.systemDark) : theme.controlOff)
            .animate(Tok.Motion.SNAPPY)
            .onClick { $0.on.toggle() }
            .child(knob)

        return col()
            .wFull()
            .hFull()
            .center()
            .gap(16)
            .bg(theme.bg)
            .child(title)
            .child(control)
    }

    """

    private static let swiftTests = """
    import Rune
    import RuneHot
    import Testing
    @testable import App

    @Test func tappingTheSwitchSpringsTheKnobAcross() throws {
        let plugin = makePlugin()
        let runtime = HotHostApp.makeRuntime(initialPlugin: plugin, viewport: Vec2(360, 220))
        _ = runtime.frame(at: 0)
        let off = try #require(runtime.presented("knob")).rect[0]
        let point = try #require(runtime.find("switch"))
        runtime.pointerDown(at: point, at: 0)
        runtime.pointerUp(at: point, at: 0)
        for frame in 1...6 { _ = runtime.frame(at: Double(frame) / 60) }
        #expect(plugin.currentState().on)
        let mid = try #require(runtime.presented("knob")).rect[0]
        for frame in 7...66 { _ = runtime.frame(at: Double(frame) / 60) }
        let on = try #require(runtime.presented("knob")).rect[0]
        #expect(off < mid && mid < on)
        #expect(abs(on - off - 16) < 0.01)
    }

    """
}
