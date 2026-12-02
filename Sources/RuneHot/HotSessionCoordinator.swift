import Foundation
import Rune

/// Coordinates Tier 1A (themes), Tier 1B (shaders/assets), Tier 2 (direct `swiftc` `.dylib` swap),
/// and Tier 3 (quiet respawn trigger) against a live `AppHandle<HotPluginBox>`.
public final class HotSessionCoordinator: @unchecked Sendable {
    public enum ChangeTier: String, Sendable, Equatable {
        case theme
        case shader
        case asset
        case swiftPlugin
        case respawnRequired
    }

    public struct Options: Sendable {
        public var watchRoots: [URL]
        public var swiftPluginSources: [URL]
        public var themeURL: URL?
        public var shaderDir: URL?
        public var compilerConfig: HotDylibCompiler.Config?
        public var debounceMs: Int
        public var dark: Bool

        public init(
            watchRoots: [URL],
            swiftPluginSources: [URL] = [],
            themeURL: URL? = nil,
            shaderDir: URL? = nil,
            compilerConfig: HotDylibCompiler.Config? = nil,
            debounceMs: Int = 50,
            dark: Bool = true
        ) {
            self.watchRoots = watchRoots
            self.swiftPluginSources = swiftPluginSources
            self.themeURL = themeURL
            self.shaderDir = shaderDir
            self.compilerConfig = compilerConfig
            self.debounceMs = debounceMs
            self.dark = dark
        }
    }

    private let options: Options
    private let handle: AppHandle<HotPluginBox>
    private let loader = HotDylibLoader()
    private let compiler: HotDylibCompiler?
    private var watcher: HotFileWatcher?
    private let onRespawnNeeded: (@Sendable ([HotFileEvent]) -> Void)?
    private let onShaderReload: (@Sendable (String, String, URL) -> Void)?
    private let onLog: (@Sendable (String) -> Void)?

    public init(
        options: Options,
        handle: AppHandle<HotPluginBox>,
        onShaderReload: (@Sendable (String, String, URL) -> Void)? = nil,
        onRespawnNeeded: (@Sendable ([HotFileEvent]) -> Void)? = nil,
        onLog: (@Sendable (String) -> Void)? = nil
    ) throws {
        self.options = options
        self.handle = handle
        self.compiler = options.compilerConfig.map { HotDylibCompiler(config: $0) }
        self.onShaderReload = onShaderReload
        self.onRespawnNeeded = onRespawnNeeded
        self.onLog = onLog

        let w = try HotFileWatcher(
            roots: options.watchRoots,
            extensions: nil,
            debounceMs: options.debounceMs
        ) { [weak self] events in
            self?.handleEvents(events)
        }
        self.watcher = w
        w.start()
    }

    deinit {
        stop()
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// Classifies a file event into its fastest safe hot-reload tier.
    public static func classify(_ url: URL, themeURL: URL? = nil, shaderDir: URL? = nil) -> ChangeTier {
        let std = url.standardizedFileURL.resolvingSymlinksInPath()
        let name = std.lastPathComponent
        let ext = std.pathExtension.lowercased()

        if name == "Package.swift" || name == "Package.resolved" || ext == "c" || ext == "cpp" || ext == "h" || ext == "m" || ext == "mm" {
            return .respawnRequired
        }
        if let themeURL, std.path == themeURL.standardizedFileURL.resolvingSymlinksInPath().path {
            return .theme
        }
        if ext == "metal" || ext == "glsl" || ext == "vert" || ext == "frag" || ext == "wgsl" {
            return .shader
        }
        if let shaderDir, std.path.hasPrefix(shaderDir.standardizedFileURL.resolvingSymlinksInPath().path) {
            return .shader
        }
        if ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "webp" || ext == "svg" || ext == "ttf" || ext == "otf" {
            return .asset
        }
        if ext == "swift" {
            return .swiftPlugin
        }
        return .asset
    }

    private func handleEvents(_ events: [HotFileEvent]) {
        var tiers: Set<ChangeTier> = []
        for ev in events {
            tiers.insert(Self.classify(ev.url, themeURL: options.themeURL, shaderDir: options.shaderDir))
        }

        if tiers.contains(.respawnRequired) {
            onLog?("[rune-hot] Core/Package change detected -> requesting quiet respawn")
            onRespawnNeeded?(events)
            return
        }

        if tiers.contains(.theme), let themeURL = options.themeURL {
            switch HotThemeLoader.loadTheme(from: themeURL, dark: options.dark) {
            case .success(let theme):
                handle.setTheme(theme, animateColors: Spring(duration: 0.18, bounce: 0.0))
                handle.setHotOverlay(.idle)
                onLog?("[rune-hot] Reloaded theme \(themeURL.lastPathComponent)")
            case .failure(let err):
                handle.setHotOverlay(.failed([err]))
            }
        }

        if tiers.contains(.shader) {
            for ev in events where Self.classify(ev.url, themeURL: options.themeURL, shaderDir: options.shaderDir) == .shader {
                let ext = ev.url.pathExtension.lowercased()
                let key = (ext == "metal") ? ev.url.deletingPathExtension().lastPathComponent : ev.url.lastPathComponent
                if let src = try? String(contentsOf: ev.url, encoding: .utf8) {
                    ShaderSourceRegistry.shared.setOverride(named: key, source: src)
                    onShaderReload?(key, src, ev.url)
                    onLog?("[rune-hot] Reloaded shader \(key)")
                }
            }
        }

        if tiers.contains(.swiftPlugin) {
            triggerSwiftPluginReload()
        }
    }

    /// Manually triggers a Tier 2 Swift `.dylib` recompile + hot swap.
    public func triggerSwiftPluginReload() {
        guard let compiler else { return }
        let sources = resolveSwiftSources()
        guard !sources.isEmpty else { return }

        handle.setHotOverlay(.rebuilding(label: compiler.config.moduleName))
        switch compiler.compile(sourceFiles: sources) {
        case .failure(let failure):
            let errors = failure.errors
            onLog?("[rune-hot] Swift compile failed (\(errors.count) error(s))")
            handle.setHotOverlay(.failed(errors), onRetry: { [weak self] in
                self?.triggerSwiftPluginReload()
            })

        case .success(let output):
            switch loader.loadPlugin(at: output.dylibURL) {
            case .failure(let err):
                onLog?("[rune-hot] dlopen failed: \(err.message)")
                handle.setHotOverlay(.failed([err]), onRetry: { [weak self] in
                    self?.triggerSwiftPluginReload()
                })

            case .success(let nextPlugin):
                let gen = output.generation
                let elapsed = output.elapsedMs
                onLog?(String(format: "[rune-hot] Swapped %@ gen%llu in %.1f ms", compiler.config.moduleName, gen, elapsed))
                handle.updateUrgent { box, tx in
                    box.swap(to: nextPlugin, generation: gen, elapsedMs: elapsed)
                    tx.setTitle(nextPlugin.windowTitle)
                }
                handle.hotSwap(
                    view: { box, cx in box.plugin.buildView(cx: &cx) },
                    globalOnKey: { box, ev, tx in box.plugin.onKey(ev, tx: &tx) },
                    poll: { box, now, tx in box.plugin.poll(now: now, tx: &tx) },
                    options: HotSwapOptions(settleMode: .keepScroll, reset: .standardDesignSwap)
                )
            }
        }
    }

    private func resolveSwiftSources() -> [URL] {
        if !options.swiftPluginSources.isEmpty {
            return options.swiftPluginSources
        }
        var found: [URL] = []
        let fm = FileManager.default
        for root in options.watchRoots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if root.pathExtension.lowercased() == "swift" { found.append(root) }
                continue
            }
            if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                while let item = enumerator.nextObject() as? URL {
                    if item.pathExtension.lowercased() == "swift" {
                        found.append(item)
                    }
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
