import Foundation
import Rune

/// One-way control channel for `rune dev`. Launchers publish a tiny,
/// atomically replaced file after finishing an immutable plugin image.
/// The host never accepts a filename supplied by the message.
@_spi(Development)
public enum HotDevelopmentNotice: Codable, Sendable, Equatable {
    case idle
    case compiling
    case failed([HotBuildError])
    case ready(generation: UInt64, elapsedMs: Double)

    public static let environmentKey = "RUNE_DEV_HOT_DIR"
    public static let moduleName = "RuneDevPlugin"
    public static let command = "reload.json"
    public static let connected = "connected"

    public func publish(in directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.command), options: .atomic)
    }
}

#if DEBUG && (os(Linux) || os(macOS) || os(Windows))
/// The watcher belongs to the application's state box. Dropping the app
/// releases the watcher but keeps loaded Swift metadata valid, just like
/// a direct `HotSessionCoordinator` session.
final class HotDevelopmentChannel: @unchecked Sendable {
    private let directory: URL
    private let handle: AppHandle<HotPluginBox>
    private let identifier: String
    private let loader = HotDylibLoader()
    private let lock = NSLock()
    private var watcher: HotFileWatcher?
    private var latest: UInt64 = 0
    private var previous: HotDevelopmentNotice?

    init(directory: URL, identifier: String, handle: AppHandle<HotPluginBox>) throws {
        let path = directory.standardizedFileURL.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw HotBuildError(source: "swift", message: "The development session directory is missing.")
        }
        #if !os(Windows)
        guard let permissions = attributes[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
              let owner = attributes[.ownerAccountID] as? NSNumber, owner.uint32Value == geteuid() else {
            throw HotBuildError(source: "swift", message: "Expected a private development session directory.")
        }
        #endif
        self.directory = path
        self.identifier = identifier
        self.handle = handle
        let file = path.appendingPathComponent(HotDevelopmentNotice.command)
        let watcher = try HotFileWatcher(roots: [file], extensions: ["json"], debounceMs: 15) { [weak self] _ in
            self?.receive()
        }
        self.watcher = watcher
        watcher.start()
        try Data(identifier.utf8).write(to: path.appendingPathComponent(HotDevelopmentNotice.connected), options: .atomic)
        // An edit can arrive between exec and installing the watch.
        receive()
    }

    deinit { watcher?.stop() }

    func receive() {
        lock.lock()
        defer { lock.unlock() }
        let command = directory.appendingPathComponent(HotDevelopmentNotice.command)
        guard let data = try? Data(contentsOf: command),
              let message = try? JSONDecoder().decode(HotDevelopmentNotice.self, from: data),
              message != previous else { return }
        previous = message
        switch message {
        case .idle:
            handle.setHotOverlay(.idle)
        case .compiling:
            handle.setHotOverlay(.rebuilding(label: identifier))
        case .failed(let errors):
            handle.setHotOverlay(.failed(errors))
        case .ready(let generation, let elapsed):
            guard generation > latest, generation < UInt64.max else { return }
            latest = generation
            let name = "\(HotDevelopmentNotice.moduleName)_gen\(generation).\(HotDylibCompiler.dynamicLibraryExtension)"
            let url = directory.appendingPathComponent(name)
            guard url.resolvingSymlinksInPath().path == url.path else {
                fail(HotBuildError(source: "swift", file: url.path, message: "Unexpected plugin symlink."))
                return
            }
            switch loader.loadPlugin(at: url) {
            case .failure(let error): fail(error)
            case .success(let plugin):
                guard plugin.pluginIdentifier == identifier else {
                    fail(HotBuildError(source: "swift", file: name,
                                       message: "Expected plugin '\(identifier)', received '\(plugin.pluginIdentifier)'."))
                    return
                }
                handle.installPlugin(plugin, generation: generation + 1, elapsedMs: elapsed)
            }
        }
    }

    private func fail(_ error: HotBuildError) {
        handle.setHotOverlay(.failed([error]))
        FileHandle.standardError.write(Data("rune dev: \(error)\n".utf8))
    }
}
#endif

extension AppHandle where State == HotPluginBox {
    /// Both in-process and command-line reloads use the same state migration
    /// and settle policy. The mutation runs on the application's UI thread.
    func installPlugin(_ plugin: any HotViewPlugin, generation: UInt64, elapsedMs: Double) {
        updateUrgent { box, tx in
            box.swap(to: plugin, generation: generation, elapsedMs: elapsedMs)
            tx.setTitle(plugin.windowTitle)
        }
        hotSwap(
            view: { box, cx in box.plugin.buildView(cx: &cx) },
            globalOnKey: { box, ev, tx in box.plugin.onKey(ev, tx: &tx) },
            poll: { box, now, tx in box.plugin.poll(now: now, tx: &tx) },
            options: HotSwapOptions(settleMode: .keepScroll, reset: .standardDesignSwap)
        )
    }
}
