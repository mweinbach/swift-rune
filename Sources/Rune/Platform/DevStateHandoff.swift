import Foundation
import RuneRef
#if os(Windows) && canImport(CRuneDev)
import CRuneDev
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#elseif canImport(WASILibc)
import WASILibc
#endif
#if canImport(Dispatch)
import Dispatch
#endif
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

// =============================================================================
// App::dev_state — desktop dev-restart state handoff
// (`app/dev_state.rs`, `window/dev_state.rs`, `window/handler.rs`, commit `51014376e`)
// =============================================================================

/// Developer-chosen opaque state serialization callbacks carried across a dev reload or restart
/// (`app::DevState`). Installed with `App.devState(save:restore:)`; a no-op in release builds.
public final class DevStateHooks<State> {
    public let save: (State) -> [UInt8]
    public let restore: (inout State, [UInt8]) -> Void

    public init(save: @escaping (State) -> [UInt8], restore: @escaping (inout State, [UInt8]) -> Void) {
        self.save = save
        self.restore = restore
    }
}

extension App {
    /// Carries developer-chosen app state across a dev reload or restart (a no-op in release
    /// builds, `App::dev_state`).
    ///
    /// - On web dev builds the web host pairs these hooks with `sessionStorage` (scoped per app,
    ///   capped at 3 MiB raw / 4 MiB base64).
    /// - On desktop dev builds launched with `RUNE_DEV_STATE_FILE`, Rune saves the size-capped
    ///   snapshot atomically off the UI thread when the launcher requests a restart handoff via
    ///   `RUNE_DEV_STATE_CONTROL` (a loopback `host:port` that sends `SAVE\n` lines), on Unix
    ///   `SIGTERM`, or on clean exit.
    ///
    /// On the next startup, right after `init` and before `setup` or the first `view`, Rune
    /// reads and removes the stored snapshot once and calls `restore(&state, bytes)` (ignoring
    /// missing, corrupt, or oversized snapshots safely).
    public func devState(
        save: @escaping (State) -> [UInt8],
        restore: @escaping (inout State, [UInt8]) -> Void
    ) -> App<State> {
        #if DEBUG
        var copy = self
        copy.devStateHooks = DevStateHooks(save: save, restore: restore)
        return copy
        #else
        _ = save
        _ = restore
        return self
        #endif
    }
}

/// Pure dev-state constants and the integrity-checked desktop snapshot envelope
/// (`app/dev_state.rs`).
public enum DevState {
    /// Prefix for browser `sessionStorage` entries holding dev-reload snapshots.
    public static let storageKeyPrefix = "rune.dev_state.v1:"
    /// Environment variable naming the desktop dev-restart snapshot handoff file.
    public static let stateFileEnv = "RUNE_DEV_STATE_FILE"
    /// Optional environment variable naming the launcher's loopback `host:port` save-trigger socket.
    public static let stateControlEnv = "RUNE_DEV_STATE_CONTROL"
    /// Maximum encoded base64 payload stored in `sessionStorage` (4 MiB).
    public static let maxEncodedBytes = 4 * 1024 * 1024
    /// Maximum raw snapshot size whose base64 encoding stays within `maxEncodedBytes` (3 MiB).
    public static let maxRawBytes = (maxEncodedBytes / 4) * 3
    /// Magic header for desktop dev-state snapshot files.
    public static let desktopSnapshotMagic: [UInt8] = Array("RNDS0001".utf8)
    /// Fixed header length: 8-byte magic + 4-byte LE body length + 32-byte BLAKE3 digest.
    public static let desktopHeaderLen = 8 + 4 + 32
    /// Maximum number of per-window entries accepted in one desktop snapshot bundle.
    public static let desktopMaxEntries = 256
    /// Maximum UTF-8 byte length of a window key in a desktop snapshot bundle.
    public static let desktopMaxKeyBytes = 1024
    /// Maximum framed body size: `maxRawBytes` of app payloads plus key/length framing slack.
    public static let desktopMaxBodyBytes = maxRawBytes + 4096
    /// Maximum on-disk size of a valid desktop dev-state snapshot file.
    public static let desktopMaxFileBytes = desktopHeaderLen + desktopMaxBodyBytes
    /// How long a synchronous save (control `SAVE`, `SIGTERM`, exit) waits for the writer.
    public static let saveTimeout: TimeInterval = 2

    /// Encodes keyed window snapshots into the integrity-checked desktop handoff envelope
    /// (`encode_desktop_bundle`). Returns `nil` when `entries` is empty, exceeds entry/key
    /// limits, or exceeds the 3 MiB raw payload cap.
    public static func encodeDesktopBundle(_ entries: [(key: String, payload: [UInt8])]) -> [UInt8]? {
        guard !entries.isEmpty, entries.count <= desktopMaxEntries else { return nil }
        var rawTotal = 0
        var bodyLen = 4
        for entry in entries {
            let keyLen = entry.key.utf8.count
            guard keyLen > 0, keyLen <= desktopMaxKeyBytes else { return nil }
            rawTotal += entry.payload.count
            guard rawTotal <= maxRawBytes else { return nil }
            bodyLen += 4 + keyLen + 4 + entry.payload.count
            guard bodyLen <= desktopMaxBodyBytes else { return nil }
        }
        var out: [UInt8] = []
        out.reserveCapacity(desktopHeaderLen + bodyLen)
        out.append(contentsOf: desktopSnapshotMagic)
        appendLE(UInt32(bodyLen), to: &out)
        out.append(contentsOf: [UInt8](repeating: 0, count: 32))
        let bodyStart = out.count
        appendLE(UInt32(entries.count), to: &out)
        for entry in entries {
            let key = Array(entry.key.utf8)
            appendLE(UInt32(key.count), to: &out)
            out.append(contentsOf: key)
            appendLE(UInt32(entry.payload.count), to: &out)
            out.append(contentsOf: entry.payload)
        }
        let digest = Blake3.hash(Array(out[bodyStart...]))
        out.replaceSubrange(12..<44, with: digest)
        return out
    }

    /// Decodes and verifies a desktop dev-state snapshot bundle (`decode_desktop_bundle`).
    /// Rejects truncated, oversized, tampered, or structurally malformed inputs with `nil`.
    public static func decodeDesktopBundle(_ bytes: [UInt8]) -> [(key: String, payload: [UInt8])]? {
        guard bytes.count >= desktopHeaderLen, bytes.count <= desktopMaxFileBytes else { return nil }
        guard Array(bytes[0..<8]) == desktopSnapshotMagic else { return nil }
        guard let declared = readLE(bytes, at: 8) else { return nil }
        let body = Array(bytes[desktopHeaderLen...])
        guard declared == UInt32(body.count), body.count <= desktopMaxBodyBytes else { return nil }
        guard Blake3.hash(body) == Array(bytes[12..<44]) else { return nil }
        guard body.count >= 4, let countRaw = readLE(body, at: 0) else { return nil }
        guard countRaw > 0, countRaw <= desktopMaxEntries else { return nil }
        let count = Int(countRaw)
        var cursor = 4
        var rawTotal = 0
        var out: [(key: String, payload: [UInt8])] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard let keyLenRaw = readLE(body, at: cursor),
                  keyLenRaw > 0, keyLenRaw <= desktopMaxKeyBytes else { return nil }
            cursor += 4
            let keyLen = Int(keyLenRaw)
            guard keyLen <= body.count - cursor else { return nil }
            guard let key = String(bytes: body[cursor..<(cursor + keyLen)], encoding: .utf8) else { return nil }
            cursor += keyLen
            guard let valLenRaw = readLE(body, at: cursor), valLenRaw <= maxRawBytes else { return nil }
            cursor += 4
            let valLen = Int(valLenRaw)
            rawTotal += valLen
            guard rawTotal <= maxRawBytes, valLen <= body.count - cursor else { return nil }
            out.append((key, Array(body[cursor..<(cursor + valLen)])))
            cursor += valLen
        }
        guard cursor == body.count else { return nil }
        return out
    }

    /// Parses `RUNE_DEV_STATE_FILE` (`parse_snapshot_path`): empty values are ignored.
    public static func parseSnapshotPath(_ value: String?) -> URL? {
        guard let value, !value.isEmpty else { return nil }
        return URL(fileURLWithPath: value)
    }

    /// Parses `RUNE_DEV_STATE_CONTROL` (`parse_control_addr`): a numeric `ip:port` (IPv6 as
    /// `[addr]:port`) on a loopback address only.
    public static func parseControlAddr(_ value: String?) -> (host: String, port: UInt16)? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let host: String
        let portText: Substring
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            guard rest.hasPrefix(":") else { return nil }
            portText = rest.dropFirst()
        } else {
            guard let colon = text.lastIndex(of: ":") else { return nil }
            host = String(text[..<colon])
            portText = text[text.index(after: colon)...]
            guard !host.contains(":") else { return nil }
        }
        guard let port = UInt16(portText) else { return nil }
        guard isLoopback(host) else { return nil }
        return (host, port)
    }

    private static func isLoopback(_ host: String) -> Bool {
        if host == "::1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else {
            // Expanded IPv6 loopback forms (`0:0:0:0:0:0:0:1`).
            let groups = host.split(separator: ":", omittingEmptySubsequences: false)
            guard groups.count == 8 else { return false }
            let values = groups.map { UInt16($0, radix: 16) }
            guard values.allSatisfy({ $0 != nil }) else { return false }
            return values.dropLast().allSatisfy { $0 == 0 } && values.last == 1
        }
        let octets = parts.compactMap { part -> UInt8? in
            guard !part.isEmpty, part.allSatisfy(\.isNumber) else { return nil }
            return UInt8(part)
        }
        return octets.count == 4 && octets[0] == 127
    }

    /// Reads, removes, and decodes the snapshot file once (`take_snapshot_file`). Missing,
    /// oversized, or corrupt files yield an empty map.
    public static func takeSnapshotFile(at url: URL) -> [String: [UInt8]] {
        var out: [String: [UInt8]] = [:]
        for entry in takeSnapshotEntries(at: url) { out[entry.key] = entry.payload }
        return out
    }

    /// Desktop window IDs compare their original UTF-8 bytes. Read the
    /// entries before projecting them into a Swift String dictionary.
    static func takeSnapshotEntries(at url: URL) -> [(key: String, payload: [UInt8])] {
        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        let data = try? handle.read(upToCount: desktopMaxFileBytes + 1)
        try? handle.close()
        removeSnapshotFile(at: url)
        guard let data, data.count <= desktopMaxFileBytes else { return [] }
        return decodeDesktopBundle([UInt8](data)) ?? []
    }

    /// Like remove_file in the desktop host, never recursively delete
    /// a directory if an invalid handoff path names one.
    private static func removeSnapshotFile(at url: URL) {
        guard url.isFileURL else { return }
        #if canImport(WinSDK)
        _ = url.path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android) || canImport(WASILibc)
        _ = url.path.withCString { unlink($0) }
        #else
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try? FileManager.default.removeItem(at: url)
        }
        #endif
    }

    /// Atomically writes `entries` (`write_snapshot_file`); an unencodable bundle removes the file.
    @discardableResult
    public static func writeSnapshotFile(at url: URL, entries: [(key: String, payload: [UInt8])]) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        guard let encoded = encodeDesktopBundle(entries) else {
            removeSnapshotFile(at: url)
            return false
        }
        let parent = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            #if os(WASI)
            // WASI only grants access to preopened directories. Publish from
            // the same directory so replacement remains a single rename.
            let staged = parent.appendingPathComponent(".rune-state-" + UUID().uuidString)
            try Data(encoded).write(to: staged, options: .withoutOverwriting)
            guard rename(staged.path, url.path) == 0 else {
                removeSnapshotFile(at: staged)
                return false
            }
            #else
            try Data(encoded).write(to: url, options: .atomic)
            #endif
            return true
        } catch {
            return false
        }
    }

    private static func appendLE(_ value: UInt32, to out: inout [UInt8]) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value >> 16))
        out.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private static func readLE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

/// What woke the UI thread to save (`window::dev_state::SaveTrigger`).
public enum DevStateSaveTrigger: Sendable {
    /// A launcher `SAVE` request; `ack` receives whether the write succeeded.
    case save(ack: (@Sendable (Bool) -> Void)?)
    /// Unix `SIGTERM`: save (unless already saved for restart) and exit.
    case saveAndExit
}

#if !os(WASI)
/// Desktop dev-state handoff bridge (`window::dev_state::DevStateBridge`): a serial writer off the
/// UI thread, the optional loopback control client, and the Unix `SIGTERM` hook.
public final class DevStateDesktopBridge: @unchecked Sendable {
    private let path: URL
    private let lock = NSLock()
    private var writer: DispatchQueue?
    private var savedForRestartFlag = false
    #if canImport(Darwin) || canImport(Glibc)
    private var sigtermSource: DispatchSourceSignal?
    #endif

    public init(path: URL) {
        self.path = path
        self.writer = DispatchQueue(label: "rune-dev-state-io")
    }

    /// Starts the bridge and, when `controlAddr` is set, a control client that turns `SAVE\n`
    /// lines into `wake(.save(ack:))` and answers `OK\n` / `ERR\n`.
    public static func start(
        path: URL,
        controlAddr: (host: String, port: UInt16)?,
        wake: @escaping @Sendable (DevStateSaveTrigger) -> Bool
    ) -> DevStateDesktopBridge {
        let bridge = DevStateDesktopBridge(path: path)
        if let controlAddr {
            DevStateControlClient.spawn(host: controlAddr.host, port: controlAddr.port, wake: wake)
        }
        return bridge
    }

    /// True once a save for the restart handoff has been enqueued (`saved_for_restart`).
    public var savedForRestart: Bool { lock.withLock { savedForRestartFlag } }

    /// Queues an atomic write of `entries` on the writer queue (`enqueue_save`).
    public func enqueueSave(_ entries: [(key: String, payload: [UInt8])], ack: (@Sendable (Bool) -> Void)?) {
        let queue: DispatchQueue? = lock.withLock {
            savedForRestartFlag = true
            return writer
        }
        guard let queue else {
            ack?(false)
            return
        }
        let path = self.path
        let sendable = SendableEntries(entries)
        queue.async {
            let ok = DevState.writeSnapshotFile(at: path, entries: sendable.entries)
            ack?(ok)
        }
    }

    /// Saves and waits up to `timeout` for the writer (`save_sync`).
    @discardableResult
    public func saveSync(_ entries: [(key: String, payload: [UInt8])], timeout: TimeInterval = DevState.saveTimeout) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let result = AckBox()
        enqueueSave(entries) { ok in
            result.set(ok)
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return false }
        return result.value
    }

    /// Unix `SIGTERM` turns into `wake(.saveAndExit)` once, only when no handler was installed
    /// before (`install_unix_sigterm`).
    public func installUnixSigterm(wake: @escaping @Sendable (DevStateSaveTrigger) -> Bool) {
        #if canImport(Darwin) || canImport(Glibc)
        // Only take SIGTERM over when nobody installed a handler before (`prev == SIG_DFL`).
        let previous = signal(SIGTERM, SIG_IGN)
        guard previous == nil else {
            signal(SIGTERM, previous)
            return
        }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            source.cancel()
            signal(SIGTERM, SIG_DFL)
            if !wake(.saveAndExit) {
                raise(SIGTERM)
            }
        }
        source.resume()
        lock.withLock { sigtermSource = source }
        #else
        _ = wake
        #endif
    }

    /// Drains pending writes and stops accepting new ones (`shutdown`).
    public func shutdown() {
        let queue: DispatchQueue? = lock.withLock {
            #if canImport(Darwin) || canImport(Glibc)
            if let source = sigtermSource {
                sigtermSource = nil
                if !source.isCancelled {
                    source.cancel()
                    signal(SIGTERM, SIG_DFL)
                }
            }
            #endif
            defer { writer = nil }
            return writer
        }
        queue?.sync {}
    }

    private final class AckBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        func set(_ ok: Bool) { lock.withLock { stored = ok } }
        var value: Bool { lock.withLock { stored } }
    }

    private struct SendableEntries: @unchecked Sendable {
        let entries: [(key: String, payload: [UInt8])]
        init(_ entries: [(key: String, payload: [UInt8])]) { self.entries = entries }
    }
}

/// Loopback control client (`spawn_control_client`): reads `SAVE` lines, asks the UI thread to
/// save, and answers `OK` / `ERR`.
enum DevStateControlClient {
    private static func request(_ wake: @Sendable (DevStateSaveTrigger) -> Bool) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let woke = wake(.save(ack: { ok in
            box.set(ok)
            done.signal()
        }))
        return woke && done.wait(timeout: .now() + DevState.saveTimeout) == .success && box.value
    }

    static func spawn(host: String, port: UInt16, wake: @escaping @Sendable (DevStateSaveTrigger) -> Bool) {
        #if os(Windows) && canImport(CRuneDev)
        let thread = Thread {
            guard let peer = rune_dev_peer_connect(host, port) else { return }
            defer { rune_dev_peer_close(peer) }
            while rune_dev_peer_wait_for_save(peer) != 0 {
                guard rune_dev_peer_reply(peer, request(wake) ? 1 : 0) != 0 else { return }
            }
        }
        thread.name = "rune-dev-state-ctl"
        thread.start()
        #elseif canImport(Darwin) || canImport(Glibc)
        let thread = Thread {
            guard let fd = connect(host: host, port: port) else { return }
            defer { close(fd) }
            var buffer: [UInt8] = []
            var chunk = [UInt8](repeating: 0, count: 256)
            while true {
                let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, 256) }
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                if buffer.count > 4_096 { break }
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[..<newline], as: UTF8.self)
                    buffer.removeSubrange(...newline)
                    guard line.trimmingCharacters(in: .whitespaces) == "SAVE" else { continue }
                    let ok = request(wake)
                    let reply = Array((ok ? "OK\n" : "ERR\n").utf8)
                    #if canImport(Glibc)
                    let written = reply.withUnsafeBytes { send(fd, $0.baseAddress, reply.count, Int32(MSG_NOSIGNAL)) }
                    #else
                    let written = reply.withUnsafeBytes { write(fd, $0.baseAddress, reply.count) }
                    #endif
                    if written != reply.count { return }
                }
            }
        }
        thread.name = "rune-dev-state-ctl"
        thread.start()
        #else
        _ = (host, port, wake)
        #endif
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        func set(_ ok: Bool) { lock.withLock { stored = ok } }
        var value: Bool { lock.withLock { stored } }
    }

    #if canImport(Darwin) || canImport(Glibc)
    private static func connect(host: String, port: UInt16) -> Int32? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(result) }
        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return nil }
        #if canImport(Darwin)
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        #endif
        guard posixConnect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private static func posixConnect(_ fd: Int32, _ addr: UnsafeMutablePointer<sockaddr>!, _ len: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.connect(fd, addr, len)
        #else
        return Glibc.connect(fd, addr, len)
        #endif
    }
    #endif
}

#endif

/// Host-side glue shared by native desktop hosts: consume the snapshot after `init`, then save
/// on control requests, `SIGTERM`, and clean exit (`window/handler.rs`, `window/startup.rs`).
public enum DevStateDesktopHandoff {
    /// Restores `state` from `RUNE_DEV_STATE_FILE` (keyed by `windowKey`) when the app installed
    /// `devState` hooks, before `setup` and the first `view`. Returns the bridge to keep alive.
    public static func begin<State>(
        hooks: DevStateHooks<State>?,
        windowKey: String,
        state: inout State,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        #if DEBUG
        guard let hooks, let path = DevState.parseSnapshotPath(environment[DevState.stateFileEnv]) else {
            return nil
        }
        let entries = DevState.takeSnapshotEntries(at: path)
        if let entry = entries.last(where: { TextUTF8Key.equalBytes($0.key, windowKey) }) {
            hooks.restore(&state, entry.payload)
        }
        return path
        #else
        _ = (hooks, windowKey, environment)
        return nil
        #endif
    }
}

#if os(macOS) && canImport(AppKit)
/// macOS single-window glue for the desktop dev-state handoff: saves on launcher `SAVE`, Unix
/// `SIGTERM` (then exits the event loop), `applicationWillTerminate`, and clean exit unless a
/// restart save already ran (`window/handler.rs` `SaveDevState` / `SaveDevStateAndExit`).
@MainActor
final class MacOSDevStateHost {
    private let bridge: DevStateDesktopBridge
    private let collect: @MainActor () -> [(key: String, payload: [UInt8])]
    private var terminateObserver: NSObjectProtocol?
    private var finished = false

    private init(bridge: DevStateDesktopBridge, collect: @escaping @MainActor () -> [(key: String, payload: [UInt8])]) {
        self.bridge = bridge
        self.collect = collect
    }

    static func start<State>(path: URL, key: String, hooks: DevStateHooks<State>, runtime: Runtime<State>) -> MacOSDevStateHost {
        let collect: @MainActor () -> [(key: String, payload: [UInt8])] = { [weak runtime] in
            guard let runtime else { return [] }
            return [(key, hooks.save(runtime.state))]
        }
        let holder = WeakHost()
        let wake: @Sendable (DevStateSaveTrigger) -> Bool = { trigger in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let host = holder.host else {
                        if case .save(let ack) = trigger { ack?(false) }
                        return
                    }
                    host.handle(trigger)
                }
            }
            return true
        }
        let bridge = DevStateDesktopBridge.start(
            path: path,
            controlAddr: DevState.parseControlAddr(ProcessInfo.processInfo.environment[DevState.stateControlEnv]),
            wake: wake
        )
        bridge.installUnixSigterm(wake: wake)
        let host = MacOSDevStateHost(bridge: bridge, collect: collect)
        holder.host = host
        host.terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { holder.host?.finish() }
        }
        return host
    }

    private func handle(_ trigger: DevStateSaveTrigger) {
        switch trigger {
        case .save(let ack):
            bridge.enqueueSave(collect(), ack: ack)
        case .saveAndExit:
            if !bridge.savedForRestart {
                bridge.saveSync(collect())
            }
            let app = NSApplication.shared
            app.stop(nil)
            if let wakeEvent = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
            ) {
                app.postEvent(wakeEvent, atStart: false)
            }
        }
    }

    /// Clean exit: save unless a restart save already ran, then drain the writer.
    func finish() {
        guard !finished else { return }
        finished = true
        if !bridge.savedForRestart {
            bridge.saveSync(collect())
        }
        bridge.shutdown()
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
        terminateObserver = nil
    }

    private final class WeakHost: @unchecked Sendable {
        weak var host: MacOSDevStateHost?
    }
}
#endif
