// rune-psychoscript/src/watch.rs
#if !RunePsychoScriptRuntimeOnly && !os(WASI) && canImport(Dispatch)
import Dispatch
import Foundation
import Rune

/// The watch queue owns source scans and compilation. Only the UI thread can
/// instantiate a VM, so a failed save leaves the current generation running.
final class ScriptWatch: @unchecked Sendable {
    struct Change: Sendable {
        let sources: Sources
        let compiled: Compiled
        let elapsed: Duration
    }
    enum Slot {
        case idle, saving, ready(Result<Change, ScriptError>)
    }
    private let lock = NSLock()
    private var slot = Slot.idle
    private let shared: CompletionQueue
    private let queue = DispatchQueue(label: "rune.psychoscript.watch", qos: .userInitiated)
    private let directory: URL
    private let explicitEntry: String?
    private var watcher: HotFileWatcher?
    // Accessed only on queue.
    private var last: Sources
    private var compiled: Compiled?
    private var start: DispatchTime?
    private var pending: DispatchWorkItem?

    init(_ directory: URL, initial: Sources, shared: CompletionQueue) throws {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &folder),
              folder.boolValue else { throw HotWatchError("Missing script directory \(directory.path)") }
        self.directory = directory
        self.shared = shared
        self.last = initial
        explicitEntry = initial.explicitEntry
        let options = HotFileWatcher.Options(extensions: ["js", "jsx", "ts", "tsx", "json"],
                                             debounceMs: 0, ignoredComponents: [])
        watcher = try HotFileWatcher(roots: [directory], options: options) { [weak self] events in
            if events.contains(where: { Self.isWatchedPath($0.url.lastPathComponent) }) {
                self?.queue.async { [weak self] in self?.schedule() }
            }
        }
        watcher?.start()
    }
    deinit { watcher?.stop() }

    static func isWatchedPath(_ name: String) -> Bool { isScriptPath(name) || name.hasSuffix(".json") }

    private func schedule() {
        let current = DispatchTime.now()
        let first = start ?? current
        start = first
        pending?.cancel()
        let job = DispatchWorkItem { [weak self] in self?.compileChanges() }
        pending = job
        queue.asyncAfter(deadline: min(current + .milliseconds(40), first + .milliseconds(500)), execute: job)
    }
    private func publish(_ value: Slot) {
        lock.withLock { slot = value }
        shared.mark()
        shared.wake()
    }
    private func compileChanges() {
        pending = nil
        start = nil
        do {
            var next = try Sources.fromDir(directory)
            if let explicitEntry { next = next.entry(explicitEntry) }
            if next == last { return }
            publish(.saving)
            let began = ContinuousClock.now
            let bundle = try compiled.map { try next.compileFrom($0) } ?? next.compile()
            let change = Change(sources: next, compiled: bundle, elapsed: began.duration(to: .now))
            last = next
            compiled = bundle
            publish(.ready(.success(change)))
        } catch {
            let issue = error as? ScriptError ?? .missing(error.localizedDescription)
            publish(.ready(.failure(issue)))
        }
    }
    func poll() -> Slot {
        lock.withLock {
            let pending = slot
            if case .ready = slot { slot = .idle }
            return pending
        }
    }
    var hasPendingReload: Bool {
        lock.withLock {
            switch slot {
            case .saving, .ready(.success): true
            default: false
            }
        }
    }
}

extension Script {
    public func watch(_ directory: URL) throws {
        watcher = try ScriptWatch(directory, initial: sources, shared: shared)
    }
    public func watch(_ path: String) throws { try watch(URL(fileURLWithPath: path)) }
    public func stopWatching() { watcher = nil }

    func applyWatchedChanges() -> Bool {
        switch watcher?.poll() {
        case .saving: prewarm()
        case .ready(.failure(let issue)):
            let previous = spare
            spare = nil
            _ = previous?.dispose("disposed")
            record(.error, issue.message)
        case .ready(.success(let change)):
            do {
                _ = try reloadCompiled(change.sources, change.compiled, compile: change.elapsed)
                return true
            } catch { return false } // reloadCompiled logged the issue
        default: break
        }
        return false
    }
}
#endif
