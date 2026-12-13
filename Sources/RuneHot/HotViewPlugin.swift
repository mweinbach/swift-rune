import Foundation
import Rune

// MARK: - Type-Erased Hot-Reloadable Plugin Protocol & ABI

/// Stable host state container held by `Runtime<HotPluginBox>`.
///
/// Keeping `Runtime`'s generic parameter fixed to `HotPluginBox` lets reloaded Swift `.dylib`
/// plugins add, remove, or reorder stored properties on their internal `State` struct while
/// migrating state cleanly via `Codable` JSON across reload generations.
public final class HotPluginBox: @unchecked Sendable {
    public private(set) var plugin: any HotViewPlugin
    public private(set) var generation: UInt64
    public var lastReloadMs: Double = 0
    public var lastMigrationError: String? = nil
    #if DEBUG && (os(Linux) || os(macOS) || os(Windows))
    fileprivate var developmentChannel: HotDevelopmentChannel?
    #endif

    public init(plugin: any HotViewPlugin, generation: UInt64 = 1) {
        self.plugin = plugin
        self.generation = generation
    }

    /// Replaces the active plugin, migrating serialized state from the previous plugin into the
    /// next one. If schema migration fails, falls back gracefully to the new plugin's default state.
    public func swap(to nextPlugin: any HotViewPlugin, generation nextGen: UInt64, elapsedMs: Double = 0) {
        let saved: Data?
        do {
            saved = try plugin.snapshotStateData()
        } catch {
            saved = nil
        }

        do {
            try nextPlugin.restoreStateData(saved)
            lastMigrationError = nil
        } catch {
            lastMigrationError = "State schema changed (reset to default): \(error.localizedDescription)"
        }

        self.plugin = nextPlugin
        self.generation = nextGen
        self.lastReloadMs = elapsedMs
    }
}

/// Type-erased Swift UI plugin interface exported by hot-reloaded `.dylib` modules via `@_cdecl`.
public protocol HotViewPlugin: AnyObject {
    var pluginIdentifier: String { get }
    var windowTitle: String { get }
    func snapshotStateData() throws -> Data?
    func restoreStateData(_ data: Data?) throws
    func buildView(cx: inout Cx<HotPluginBox>) -> El<HotPluginBox>
    func onKey(_ event: KeyEvent, tx: inout Tx) -> Bool
    func poll(now: Double, tx: inout Tx) -> Bool
    func registerStories(into host: PlaygroundHost<HotPluginBox>)
}

extension HotViewPlugin {
    public var windowTitle: String { pluginIdentifier }
    public func onKey(_ event: KeyEvent, tx: inout Tx) -> Bool { false }
    public func poll(now: Double, tx: inout Tx) -> Bool { false }
    public func registerStories(into host: PlaygroundHost<HotPluginBox>) {}
}

/// Zero-boilerplate single-target hot plugin wrapper for any `Codable` Rune `State`.
///
/// Automatically bridges `El<State>` -> `El<HotPluginBox>` via `El.mapState` and `Cx.retype()`,
/// and preserves `State` across dylib reloads via JSON encoding/decoding (falling back to
/// `makeState()` if a struct layout edit breaks decoding).
public final class CodableHotViewPlugin<State: Codable>: HotViewPlugin {
    public let pluginIdentifier: String
    public let windowTitle: String
    private var state: State
    private let makeState: () -> State
    private let viewBuilder: (State, inout Cx<State>) -> El<State>
    private let keyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?
    private let pollHandler: ((inout State, Double, inout Tx) -> Bool)?
    private let storyRegistrar: ((PlaygroundHost<HotPluginBox>) -> Void)?

    public init(
        id: String,
        title: String? = nil,
        makeState: @escaping () -> State,
        onKey: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil,
        poll: ((inout State, Double, inout Tx) -> Bool)? = nil,
        stories: ((PlaygroundHost<HotPluginBox>) -> Void)? = nil,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.pluginIdentifier = id
        self.windowTitle = title ?? id
        self.makeState = makeState
        self.state = makeState()
        self.keyHandler = onKey
        self.pollHandler = poll
        self.storyRegistrar = stories
        self.viewBuilder = view
    }

    public func currentState() -> State { state }

    public func mutateState(_ body: (inout State) -> Void) {
        body(&state)
    }

    public func snapshotStateData() throws -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(state)
    }

    public func restoreStateData(_ data: Data?) throws {
        guard let data, !data.isEmpty else {
            state = makeState()
            return
        }
        state = try JSONDecoder().decode(State.self, from: data)
    }

    public func buildView(cx: inout Cx<HotPluginBox>) -> El<HotPluginBox> {
        var subCx: Cx<State> = cx.retype()
        let inner = viewBuilder(state, &subCx)
        cx.absorb(subCx)
        return inner.mapState(
            isValid: { [weak self] in self != nil },
            get: { [weak self] in self?.state },
            set: { [weak self] next in self?.state = next }
        )
    }

    public func onKey(_ event: KeyEvent, tx: inout Tx) -> Bool {
        keyHandler?(&state, event, &tx) ?? false
    }

    public func poll(now: Double, tx: inout Tx) -> Bool {
        pollHandler?(&state, now, &tx) ?? false
    }

    public func registerStories(into host: PlaygroundHost<HotPluginBox>) {
        storyRegistrar?(host)
    }
}

/// Zero-copy typed plugin wrapper for projects that separate a stable `Model` module (holding `State`)
/// from a hot-reloaded `Views` `.dylib` module.
public final class TypedHotViewPlugin<State>: AnyObject {
    public let pluginIdentifier: String
    public let view: (State, inout Cx<State>) -> El<State>
    public let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public let poll: ((inout State, Double, inout Tx) -> Bool)?

    public init(
        id: String,
        onKey: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil,
        poll: ((inout State, Double, inout Tx) -> Bool)? = nil,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.pluginIdentifier = id
        self.onKey = onKey
        self.poll = poll
        self.view = view
    }
}

/// C-ABI factory helpers avoiding Swift 6 concurrency diagnostics across `@_cdecl` dylib boundaries.
///
/// Inside a reloadable `.swift` view module, export:
/// ```swift
/// @_cdecl("rune_hot_create_plugin")
/// public func runeHotCreatePlugin() -> UnsafeMutableRawPointer {
///     HotPluginABI.export(CodableHotViewPlugin(id: "MyDesign", makeState: { MyState() }, view: myView))
/// }
/// ```
public enum HotPluginABI {
    public static let entrySymbol = "rune_hot_create_plugin"
    public static let typedEntrySymbol = "rune_hot_create_typed_plugin"

    public static func export(_ plugin: any HotViewPlugin) -> UnsafeMutableRawPointer {
        Unmanaged<AnyObject>.passRetained(plugin as AnyObject).toOpaque()
    }

    public static func adopt(_ raw: UnsafeMutableRawPointer) -> (any HotViewPlugin)? {
        let obj = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
        return obj as? any HotViewPlugin
    }

    public static func exportTyped<State>(_ plugin: TypedHotViewPlugin<State>) -> UnsafeMutableRawPointer {
        Unmanaged<AnyObject>.passRetained(plugin as AnyObject).toOpaque()
    }

    public static func adoptTyped<State>(_ raw: UnsafeMutableRawPointer, as _: State.Type = State.self) -> TypedHotViewPlugin<State>? {
        let obj = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
        return obj as? TypedHotViewPlugin<State>
    }
}

/// Convenience helper constructing a `Rune.App<HotPluginBox>` wired to a hot-reloaded `HotViewPlugin`.
public enum HotHostApp {
    public static func makeApp(
        initialPlugin: any HotViewPlugin,
        size: Vec2 = Vec2(960, 640),
        dark: Bool? = nil
    ) -> App<HotPluginBox> {
        let box = HotPluginBox(plugin: initialPlugin, generation: 1)
        let app = App<HotPluginBox>(
            initialPlugin.windowTitle,
            size: size,
            init: { box },
            view: { state, cx in
                state.plugin.buildView(cx: &cx)
            }
        )
        .onKey { state, event, tx in
            state.plugin.onKey(event, tx: &tx)
        }
        .poll { state, now, tx in
            state.plugin.poll(now: now, tx: &tx)
        }
        .dark(dark)
        #if DEBUG && (os(Linux) || os(macOS) || os(Windows))
        let env = ProcessInfo.processInfo.environment
        if env["RUNE_DEV_HOT"] == "1", let path = env[HotDevelopmentNotice.environmentKey], !path.isEmpty {
            do {
                box.developmentChannel = try HotDevelopmentChannel(
                    directory: URL(fileURLWithPath: path, isDirectory: true),
                    identifier: initialPlugin.pluginIdentifier, handle: app.handle()
                )
            } catch {
                FileHandle.standardError.write(Data("rune dev: live reload unavailable: \(error)\n".utf8))
            }
        }
        if env[DevState.stateFileEnv] != nil {
            return app.devState(save: { state in
                (try? state.plugin.snapshotStateData()).map(Array.init) ?? []
            }, restore: { state, bytes in
                do { try state.plugin.restoreStateData(bytes.isEmpty ? nil : Data(bytes)) }
                catch { state.lastMigrationError = error.localizedDescription }
            })
        }
        #endif
        return app
    }

    public static func makeRuntime(
        initialPlugin: any HotViewPlugin,
        viewport: Vec2 = Vec2(960, 640),
        pixelScale: Float = 2.0,
        systemDark: Bool = true
    ) -> Runtime<HotPluginBox> {
        let app = makeApp(initialPlugin: initialPlugin, size: viewport, dark: systemDark)
        return app.makeRuntime(viewport: viewport, pixelScale: pixelScale, systemDark: systemDark)
    }
}
