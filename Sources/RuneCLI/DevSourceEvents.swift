import Dispatch
import Foundation
import Rune

/// Watch roots with the platform's recursive notification system. Continue
/// checking process status between events and periodically rescan to catch
/// missed notifications on network filesystems or inotify overflow.
final class DevSourceEvents: @unchecked Sendable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var pending = false
    private var watcher: HotFileWatcher?
    private var nextScan: DispatchTime = .now()

    init(layout: DevProjectLayout) {
        let options = HotFileWatcher.Options(debounceMs: 35, ignoredComponents: ProjectWatch.ignoredFolders,
                                             pollIntervalMs: 150)
        watcher = try? HotFileWatcher(roots: layout.watchRoots, options: options) { [weak self] _ in
            self?.notify()
        }
        watcher?.start()
        scheduleScan()
    }

    deinit { watcher?.stop() }

    private func notify() {
        lock.lock()
        if !pending {
            pending = true
            changed.signal()
        }
        lock.unlock()
    }

    private func scheduleScan() {
        nextScan = .now() + .milliseconds(watcher == nil ? 150 : 2_000)
    }

    func wait() -> Bool {
        if changed.wait(timeout: .now() + .milliseconds(150)) == .success {
            lock.lock()
            pending = false
            lock.unlock()
        } else if DispatchTime.now() < nextScan {
            return false
        }
        scheduleScan()
        return true
    }
}
