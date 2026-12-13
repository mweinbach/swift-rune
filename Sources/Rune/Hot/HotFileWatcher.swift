import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(macOS)
import CoreServices
#elseif os(Linux) && canImport(Glibc)
import Glibc
#elseif os(Windows) && canImport(WinSDK)
import WinSDK
#endif

/// Describes a single filesystem change observed by `HotFileWatcher`.
public struct HotFileEvent: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Equatable, Hashable, Codable {
        case modified
        case created
        case removed
        case renamed
    }

    public let url: URL
    public let kind: Kind

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

/// Errors thrown while setting up `HotFileWatcher`.
public struct HotWatchError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
    public init(_ message: String) { self.message = message }
}

/// Zero-dependency, Swift 6 `Sendable` recursive directory and atomic-save-safe file watcher.
///
/// Uses `CoreServices` `FSEventStream` on macOS (zero per-file FDs, survives atomic renames),
/// `inotify` + `DispatchSource` on Linux (with timer fallback), and snapshot polling elsewhere.
public final class HotFileWatcher: @unchecked Sendable {
    public struct Options: Sendable, Equatable {
        /// Optional lowercase file extensions (without leading dot) to include; `nil` watches all files.
        public var extensions: Set<String>?
        /// Debounce window in milliseconds to coalesce editor save bursts.
        public var debounceMs: Int
        /// Directory or filename segments ignored recursively (e.g., `.build`, `.git`).
        public var ignoredComponents: Set<String>
        /// Fallback polling interval in milliseconds on platforms without kernel recursive watching.
        public var pollIntervalMs: Int

        public init(
            extensions: Set<String>? = nil,
            debounceMs: Int = 50,
            ignoredComponents: Set<String> = [".build", ".git", ".swiftpm", "node_modules", "__pycache__"],
            pollIntervalMs: Int = 100
        ) {
            self.extensions = extensions.map { Set($0.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }) }
            self.debounceMs = max(0, debounceMs)
            self.ignoredComponents = ignoredComponents
            self.pollIntervalMs = max(25, pollIntervalMs)
        }
    }

    private struct WatchedTarget: Sendable {
        let originalURL: URL
        let resolvedPath: String
        let isDirectory: Bool
    }

    private struct FileStamp: Equatable, Sendable {
        let modified: TimeInterval
        let size: UInt64
        let inode: UInt64
    }

    private let targets: [WatchedTarget]
    private let options: Options
    private let onChange: @Sendable ([HotFileEvent]) -> Void
    private let waker: Waker?

    #if canImport(Dispatch)
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var running = false
    private var stopped = false
    private var pendingEvents: [String: HotFileEvent] = [:]
    private var debounceWork: DispatchWorkItem?
    #endif

    #if os(macOS)
    private var fsStream: FSEventStreamRef?
    private var callbackContext: Unmanaged<HotFileWatcher>?
    #endif

    #if os(Linux) && canImport(Glibc)
    private var inotifyFd: Int32 = -1
    private var inotifySource: DispatchSourceRead?
    private var watchDescriptors: [Int32: String] = [:]
    #endif

    #if canImport(Dispatch)
    private var pollTimer: DispatchSourceTimer?
    private var lastPollStamps: [String: FileStamp] = [:]
    #endif

    public init(
        roots: [URL],
        options: Options = Options(),
        waker: Waker? = nil,
        onChange: @escaping @Sendable ([HotFileEvent]) -> Void
    ) throws {
        guard !roots.isEmpty else {
            throw HotWatchError("HotFileWatcher requires at least one root URL")
        }
        var resolvedTargets: [WatchedTarget] = []
        let fm = FileManager.default
        for root in roots {
            let standardized = root.standardizedFileURL
            let resolved = standardized.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: resolved.path, isDirectory: &isDir)
            if !exists {
                let parent = resolved.deletingLastPathComponent()
                var parentDir: ObjCBool = false
                guard fm.fileExists(atPath: parent.path, isDirectory: &parentDir), parentDir.boolValue else {
                    throw HotWatchError("Path does not exist: \(root.path)")
                }
                resolvedTargets.append(WatchedTarget(originalURL: standardized, resolvedPath: resolved.path, isDirectory: false))
            } else {
                resolvedTargets.append(WatchedTarget(originalURL: standardized, resolvedPath: resolved.path, isDirectory: isDir.boolValue))
            }
        }
        self.targets = resolvedTargets
        self.options = options
        self.waker = waker
        self.onChange = onChange
        #if canImport(Dispatch)
        let q = DispatchQueue(label: "rune.hot.filewatcher.\(UUID().uuidString)", qos: .utility)
        q.setSpecific(key: Self.queueKey, value: 1)
        self.queue = q
        #endif
    }

    public convenience init(
        roots: [URL],
        extensions: Set<String>? = nil,
        debounceMs: Int = 50,
        waker: Waker? = nil,
        onChange: @escaping @Sendable ([HotFileEvent]) -> Void
    ) throws {
        try self.init(
            roots: roots,
            options: Options(extensions: extensions, debounceMs: debounceMs),
            waker: waker,
            onChange: onChange
        )
    }

    deinit {
        stop()
    }

    public func start() {
        #if canImport(Dispatch)
        let shouldStart: Bool = lock.withLock {
            guard !running else { return false }
            running = true
            stopped = false
            return true
        }
        guard shouldStart else { return }

        #if os(macOS)
        startMacOSStream()
        #elseif os(Linux) && canImport(Glibc)
        if !startLinuxInotify() {
            startPollingTimer()
        }
        #else
        startPollingTimer()
        #endif
        #endif
    }

    public func stop() {
        #if canImport(Dispatch)
        let wasRunning: Bool = lock.withLock {
            guard running else { return false }
            running = false
            stopped = true
            debounceWork?.cancel()
            debounceWork = nil
            pendingEvents.removeAll()
            return true
        }
        guard wasRunning else { return }

        let teardown: () -> Void = { [self] in
            #if os(macOS)
            if let stream = fsStream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                fsStream = nil
            }
            if let ctx = callbackContext {
                ctx.release()
                callbackContext = nil
            }
            #endif
            #if os(Linux) && canImport(Glibc)
            if let src = inotifySource {
                src.cancel()
                inotifySource = nil
            }
            watchDescriptors.removeAll()
            inotifyFd = -1
            #endif
            if let timer = pollTimer {
                timer.cancel()
                pollTimer = nil
            }
        }

        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            teardown()
        } else {
            queue.sync(execute: teardown)
        }
        #endif
    }

    // MARK: - Filtering & Debounced Delivery

    #if canImport(Dispatch)
    private func matchesWatchedTarget(_ rawPath: String) -> URL? {
        let normalized = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
        let path = normalized.path
        let lastName = normalized.lastPathComponent

        if lastName.isEmpty || lastName == ".DS_Store" || lastName.hasSuffix("~")
            || lastName.hasSuffix(".swp") || lastName.hasSuffix(".swx") || lastName.hasSuffix(".tmp") {
            return nil
        }

        for target in targets {
            if target.isDirectory {
                let prefix = target.resolvedPath.hasSuffix("/") ? target.resolvedPath : target.resolvedPath + "/"
                guard path == target.resolvedPath || path.hasPrefix(prefix) else { continue }
                let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : ""
                if !relative.isEmpty {
                    let components = relative.split(separator: "/").map(String.init)
                    if components.contains(where: { options.ignoredComponents.contains($0) }) {
                        return nil
                    }
                }
                if let allowed = options.extensions {
                    let ext = normalized.pathExtension.lowercased()
                    guard allowed.contains(ext) else { return nil }
                }
                return normalized
            } else {
                if path == target.resolvedPath {
                    return target.originalURL
                }
            }
        }
        return nil
    }

    private func enqueueEvent(path: String, kind: HotFileEvent.Kind) {
        guard let matchedURL = matchesWatchedTarget(path) else { return }
        let event = HotFileEvent(url: matchedURL, kind: kind)
        let shouldDeliverNow: Bool
        var immediateBatch: [HotFileEvent] = []

        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        pendingEvents[matchedURL.path] = event
        if options.debounceMs == 0 {
            immediateBatch = Array(pendingEvents.values).sorted { $0.url.path < $1.url.path }
            pendingEvents.removeAll(keepingCapacity: true)
            shouldDeliverNow = true
            lock.unlock()
        } else {
            shouldDeliverNow = false
            debounceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.flushPendingEvents()
            }
            debounceWork = work
            let delay = options.debounceMs
            lock.unlock()
            queue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
        }

        if shouldDeliverNow, !immediateBatch.isEmpty {
            onChange(immediateBatch)
            waker?.wake()
        }
    }

    private func flushPendingEvents() {
        let batch: [HotFileEvent] = lock.withLock {
            guard !stopped, !pendingEvents.isEmpty else { return [] }
            let sorted = Array(pendingEvents.values).sorted { $0.url.path < $1.url.path }
            pendingEvents.removeAll(keepingCapacity: true)
            debounceWork = nil
            return sorted
        }
        guard !batch.isEmpty else { return }
        onChange(batch)
        waker?.wake()
    }
    #endif

    // MARK: - macOS FSEvents

    #if os(macOS)
    private func startMacOSStream() {
        queue.sync {
            var watchDirs: [String] = []
            var seen: Set<String> = []
            for target in targets {
                let dirPath = target.isDirectory
                    ? target.resolvedPath
                    : URL(fileURLWithPath: target.resolvedPath).deletingLastPathComponent().path
                if seen.insert(dirPath).inserted {
                    watchDirs.append(dirPath)
                }
            }
            guard !watchDirs.isEmpty else { return }

            let retainedSelf = Unmanaged.passRetained(self)
            var context = FSEventStreamContext(
                version: 0,
                info: retainedSelf.toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
            )
            let latency = CFTimeInterval(max(0.01, Double(options.debounceMs) / 1000.0))
            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                HotFileWatcher.fsEventsCallback,
                &context,
                watchDirs as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                flags
            ) else {
                retainedSelf.release()
                startPollingTimerLocked()
                return
            }
            callbackContext = retainedSelf
            fsStream = stream
            FSEventStreamSetDispatchQueue(stream, queue)
            if !FSEventStreamStart(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                fsStream = nil
                callbackContext?.release()
                callbackContext = nil
                startPollingTimerLocked()
            }
        }
    }

    private static let fsEventsCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
        guard let info, numEvents > 0 else { return }
        let watcher = Unmanaged<HotFileWatcher>.fromOpaque(info).takeUnretainedValue()
        let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
        let count = CFArrayGetCount(cfArray)
        for i in 0..<min(numEvents, count) {
            guard let ptr = CFArrayGetValueAtIndex(cfArray, i) else { continue }
            let path = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
            let f = eventFlags[i]
            let kind: HotFileEvent.Kind
            if (f & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)) != 0 {
                kind = FileManager.default.fileExists(atPath: path) ? .modified : .removed
            } else if (f & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)) != 0 {
                kind = FileManager.default.fileExists(atPath: path) ? .renamed : .removed
            } else if (f & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) != 0 {
                kind = .created
            } else {
                kind = .modified
            }
            watcher.enqueueEvent(path: path, kind: kind)
        }
    }
    #endif

    // MARK: - Linux inotify

    #if os(Linux) && canImport(Glibc)
    private func startLinuxInotify() -> Bool {
        var succeeded = false
        queue.sync {
            let fd = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
            guard fd >= 0 else { return }
            inotifyFd = fd
            let mask = UInt32(IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE | IN_DELETE | IN_MOVED_FROM
                              | IN_DONT_FOLLOW | IN_ONLYDIR)
            var addedAny = false
            for target in targets {
                let rootDir = target.isDirectory
                    ? target.resolvedPath
                    : URL(fileURLWithPath: target.resolvedPath).deletingLastPathComponent().path
                if addInotifyTree(dir: rootDir, mask: mask, recursive: target.isDirectory) {
                    addedAny = true
                }
            }
            guard addedAny else {
                close(fd)
                inotifyFd = -1
                return
            }
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainInotify(mask: mask)
            }
            src.setCancelHandler {
                close(fd)
            }
            inotifySource = src
            src.resume()
            succeeded = true
        }
        return succeeded
    }

    private func addInotifyTree(dir: String, mask: UInt32, recursive: Bool = true, reportExisting: Bool = false) -> Bool {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var pending = [dir], visited = Set<Int32>()
        while let path = pending.popLast() {
            let wd = inotify_add_watch(inotifyFd, path, mask)
            guard wd >= 0, visited.insert(wd).inserted else { continue }
            watchDescriptors[wd] = path
            // A file target needs its parent for atomic renames, never its
            // siblings' trees. Directory watches must not follow symlinks
            // into a dependency cache or back to an ancestor.
            guard recursive,
                  let entries = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path, isDirectory: true),
                                                            includingPropertiesForKeys: Array(keys)) else { continue }
            for entry in entries where !options.ignoredComponents.contains(entry.lastPathComponent) {
                guard let attributes = try? entry.resourceValues(forKeys: keys), attributes.isSymbolicLink != true else { continue }
                if attributes.isDirectory == true {
                    pending.append(entry.path)
                } else if reportExisting && attributes.isRegularFile == true {
                    // Editors can move a populated tree into the watch or
                    // write files before the directory watch is installed.
                    enqueueEvent(path: entry.path, kind: .created)
                }
            }
        }
        return !visited.isEmpty
    }

    private func drainInotify(mask: UInt32) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = read(inotifyFd, &buffer, buffer.count)
            guard bytesRead > 0 else { break }
            var offset = 0
            while offset + MemoryLayout<inotify_event>.size <= bytesRead {
                let ev = buffer.withUnsafeBytes { raw in
                    raw.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
                }
                let nameOffset = offset + MemoryLayout<inotify_event>.size
                let nameLen = Int(ev.len)
                var name = ""
                if nameLen > 0, nameOffset + nameLen <= bytesRead {
                    let slice = buffer[nameOffset..<(nameOffset + nameLen)]
                    let trimmed = slice.prefix(while: { $0 != 0 })
                    name = String(decoding: trimmed, as: UTF8.self)
                }
                if (ev.mask & UInt32(IN_IGNORED)) != 0 {
                    watchDescriptors.removeValue(forKey: ev.wd)
                } else if let dir = watchDescriptors[ev.wd], !name.isEmpty {
                    let fullPath = (dir as NSString).appendingPathComponent(name)
                    if (ev.mask & UInt32(IN_ISDIR)) != 0, (ev.mask & UInt32(IN_CREATE | IN_MOVED_TO)) != 0 {
                        if !options.ignoredComponents.contains(name), targets.contains(where: {
                            $0.isDirectory && (dir == $0.resolvedPath || dir.hasPrefix($0.resolvedPath + "/"))
                        }) {
                            _ = addInotifyTree(dir: fullPath, mask: mask, reportExisting: true)
                            if options.extensions == nil { enqueueEvent(path: fullPath, kind: .created) }
                        }
                    } else {
                        let kind: HotFileEvent.Kind
                        if (ev.mask & UInt32(IN_DELETE | IN_MOVED_FROM)) != 0 {
                            kind = .removed
                        } else if (ev.mask & UInt32(IN_MOVED_TO)) != 0 {
                            kind = .renamed
                        } else if (ev.mask & UInt32(IN_CREATE)) != 0 {
                            kind = .created
                        } else {
                            kind = .modified
                        }
                        enqueueEvent(path: fullPath, kind: kind)
                    }
                }
                offset = nameOffset + nameLen
            }
        }
    }
    #endif

    // MARK: - Portable Polling Fallback

    #if canImport(Dispatch)
    private func startPollingTimer() {
        queue.sync {
            startPollingTimerLocked()
        }
    }

    private func startPollingTimerLocked() {
        lastPollStamps = scanAllStamps()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = options.pollIntervalMs
        timer.schedule(deadline: .now() + .milliseconds(interval), repeating: .milliseconds(interval))
        timer.setEventHandler { [weak self] in
            self?.pollTick()
        }
        pollTimer = timer
        timer.resume()
    }

    private func pollTick() {
        let next = scanAllStamps()
        let prev = lastPollStamps
        lastPollStamps = next
        for (path, stamp) in next {
            if let old = prev[path] {
                if old != stamp {
                    enqueueEvent(path: path, kind: .modified)
                }
            } else {
                enqueueEvent(path: path, kind: .created)
            }
        }
        for path in prev.keys where next[path] == nil {
            enqueueEvent(path: path, kind: .removed)
        }
    }

    private func scanAllStamps() -> [String: FileStamp] {
        var out: [String: FileStamp] = [:]
        let fm = FileManager.default
        for target in targets {
            if target.isDirectory {
                guard let enumerator = fm.enumerator(atPath: target.resolvedPath) else { continue }
                while let rel = enumerator.nextObject() as? String {
                    let parts = rel.split(separator: "/").map(String.init)
                    if parts.contains(where: { options.ignoredComponents.contains($0) }) {
                        enumerator.skipDescendants()
                        continue
                    }
                    let full = (target.resolvedPath as NSString).appendingPathComponent(rel)
                    if let stamp = readStamp(full) {
                        out[full] = stamp
                    }
                }
            } else if let stamp = readStamp(target.resolvedPath) {
                out[target.resolvedPath] = stamp
            }
        }
        return out
    }

    private func readStamp(_ path: String) -> FileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        if (attrs[.type] as? FileAttributeType) == .typeDirectory { return nil }
        let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileStamp(modified: mod, size: size, inode: inode)
    }
    #endif
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
