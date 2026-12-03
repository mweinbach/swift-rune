import Foundation

#if os(Windows)
import CRuneWin32
#endif

/// Platform adapter for incoming OS get-URL events (`open_url::Glue`).
public protocol IncomingURLGlue: AnyObject, Sendable {
    func handledElsewhere() -> Bool
    func install() -> Bool
    func remove()
}

/// Incoming URL router buffering launch links until the first window listens (`open_url::Inbox`).
public final class IncomingURLInbox: @unchecked Sendable {
    public typealias ListenerSink = @Sendable (String) -> Void

    private enum Funnel {
        case unprepared(kept: [String])
        case launch(kept: [String])
        case listening(listeners: [(id: UInt64, sink: ListenerSink)])
        case closed
    }

    public final class Listening: @unchecked Sendable {
        private weak var inbox: IncomingURLInbox?
        private let id: UInt64
        private var active = true
        private let lock = NSLock()

        fileprivate init(inbox: IncomingURLInbox, id: UInt64) {
            self.inbox = inbox
            self.id = id
        }

        public func cancel() {
            lock.lock()
            let wasActive = active
            active = false
            lock.unlock()
            guard wasActive else { return }
            inbox?.removeListener(id: id)
        }

        deinit {
            cancel()
        }
    }

    private let lock = NSLock()
    private var funnel: Funnel = .unprepared(kept: [])
    private var nextListenerID: UInt64 = 0

    public init() {}

    /// Shared process inbox.
    public static let shared = IncomingURLInbox()

    /// Begins another desktop event loop while preserving links buffered for its first window.
    func beginWindowGroup() {
        lock.withLock {
            switch funnel {
            case .closed:
                funnel = .unprepared(kept: [])
            case .listening(let listeners) where listeners.isEmpty:
                funnel = .unprepared(kept: [])
            default:
                break
            }
        }
    }

    /// Before the event loop starts: installs `glue` and buffers links until a window listens,
    /// unless something else already handles URLs (`handledElsewhere()`).
    public func prepare(glue: IncomingURLGlue) {
        lock.lock()
        switch funnel {
        case .unprepared(let kept):
            if !glue.handledElsewhere() && glue.install() {
                funnel = .launch(kept: kept)
            }
        case .launch, .listening, .closed:
            break
        }
        lock.unlock()
    }

    /// Prepends links the app was launched with ahead of any later arrivals.
    public func launched(_ urls: [String]) {
        guard !urls.isEmpty else { return }
        lock.lock()
        switch funnel {
        case .unprepared(let kept):
            funnel = .unprepared(kept: urls + kept)
        case .launch(let kept):
            funnel = .launch(kept: urls + kept)
        case .listening, .closed:
            break
        }
        lock.unlock()
    }

    /// Registers a listening sink for incoming URLs and replays buffered launch links in order.
    @discardableResult
    public func listen(glue: IncomingURLGlue, sink: @escaping ListenerSink) -> Listening? {
        lock.lock()
        var listeners: [(id: UInt64, sink: ListenerSink)] = []
        var kept: [String] = []

        switch funnel {
        case .listening(let existing):
            listeners = existing
        case .launch(let buffered):
            kept = buffered
        case .unprepared(let buffered):
            guard glue.install() else {
                lock.unlock()
                return nil
            }
            kept = buffered
        case .closed:
            guard glue.install() else {
                lock.unlock()
                return nil
            }
        }

        let id = nextListenerID
        nextListenerID += 1
        listeners.append((id: id, sink: sink))
        funnel = .listening(listeners: listeners)
        lock.unlock()

        for url in kept {
            sink(url)
        }
        return Listening(inbox: self, id: id)
    }

    /// Convenience helper wiring a `Runtime<State>` directly (`App.onOpenUrl` + `waker.wake()`).
    @discardableResult
    public func listen<State>(
        runtime: Runtime<State>,
        glue: IncomingURLGlue,
        enqueueUpdate: @escaping @Sendable (@escaping (inout State, inout Tx) -> Void) -> Void
    ) -> Listening? {
        guard let hook = runtime.onOpenUrl else { return nil }
        nonisolated(unsafe) let cb = hook
        return listen(glue: glue) { url in
            enqueueUpdate { state, tx in
                cb(&state, url, &tx)
            }
        }
    }

    /// Stops keeping links once startup windows exist, removing `glue` if nobody listens.
    public func settle(glue: IncomingURLGlue) {
        lock.lock()
        var shouldRemove = false
        switch funnel {
        case .listening(let listeners) where !listeners.isEmpty:
            break
        case .launch, .listening:
            funnel = .closed
            shouldRemove = true
        case .unprepared, .closed:
            funnel = .closed
        }
        lock.unlock()
        if shouldRemove {
            glue.remove()
        }
    }

    /// Delivers an incoming URL to the active front listener, or buffers it during startup.
    public func receive(_ url: String) {
        lock.lock()
        var targetSink: ListenerSink?
        switch funnel {
        case .unprepared(var kept):
            kept.append(url)
            funnel = .unprepared(kept: kept)
        case .launch(var kept):
            kept.append(url)
            funnel = .launch(kept: kept)
        case .listening(let listeners):
            targetSink = listeners.first?.sink
        case .closed:
            break
        }
        lock.unlock()

        targetSink?(url)
    }

    /// Like `receive`, but reports whether the URL was kept or delivered: `false` once the inbox
    /// is closed or when it is listening with no live listener (`incoming::try_receive`).
    @discardableResult
    public func tryReceive(_ url: String) -> Bool {
        lock.lock()
        var targetSink: ListenerSink?
        var kept = true
        switch funnel {
        case .unprepared(var queued):
            queued.append(url)
            funnel = .unprepared(kept: queued)
        case .launch(var queued):
            queued.append(url)
            funnel = .launch(kept: queued)
        case .listening(let listeners):
            targetSink = listeners.first?.sink
            kept = targetSink != nil
        case .closed:
            kept = false
        }
        lock.unlock()

        targetSink?(url)
        return kept
    }

    private func removeListener(id: UInt64) {
        lock.lock()
        if case .listening(var listeners) = funnel {
            listeners.removeAll { $0.id == id }
            funnel = .listening(listeners: listeners)
        }
        lock.unlock()
    }
}

/// Incoming open-files router buffering launch document batches until the first window listens
/// (`open_url/incoming.rs`, `#2048` `App::on_open_files`).
public final class IncomingFilesInbox: @unchecked Sendable {
    public typealias ListenerSink = @Sendable ([URL]) -> Void

    private enum Funnel {
        case unprepared(kept: [[URL]])
        case launch(kept: [[URL]])
        case listening(listeners: [(id: UInt64, sink: ListenerSink)])
        case closed
    }

    public final class Listening: @unchecked Sendable {
        private weak var inbox: IncomingFilesInbox?
        private let id: UInt64
        private var active = true
        private let lock = NSLock()

        fileprivate init(inbox: IncomingFilesInbox, id: UInt64) {
            self.inbox = inbox
            self.id = id
        }

        public func cancel() {
            let wasActive = lock.withLock { () -> Bool in
                let prev = active
                active = false
                return prev
            }
            guard wasActive else { return }
            inbox?.removeListener(id: id)
        }

        deinit { cancel() }
    }

    private let lock = NSLock()
    private var funnel: Funnel = .unprepared(kept: [])
    private var nextListenerID: UInt64 = 0

    public init() {}
    public static let shared = IncomingFilesInbox()

    public func prepare(glue: IncomingURLGlue) {
        lock.withLock {
            if case .unprepared(let kept) = funnel, !glue.handledElsewhere(), glue.install() {
                funnel = .launch(kept: kept)
            }
        }
    }

    public func launched(_ files: [URL]) {
        guard !files.isEmpty else { return }
        lock.withLock {
            switch funnel {
            case .unprepared(let kept): funnel = .unprepared(kept: [files] + kept)
            case .launch(let kept): funnel = .launch(kept: [files] + kept)
            case .listening, .closed: break
            }
        }
    }

    @discardableResult
    public func listen(glue: IncomingURLGlue, sink: @escaping ListenerSink) -> Listening? {
        let (listening, kept): (Listening?, [[URL]]) = lock.withLock {
            var listeners: [(id: UInt64, sink: ListenerSink)] = []
            var buffered: [[URL]] = []
            switch funnel {
            case .listening(let existing):
                listeners = existing
            case .launch(let k):
                buffered = k
            case .unprepared(let k):
                guard glue.install() else { return (nil, []) }
                buffered = k
            case .closed:
                guard glue.install() else { return (nil, []) }
            }
            let id = nextListenerID
            nextListenerID += 1
            listeners.append((id: id, sink: sink))
            funnel = .listening(listeners: listeners)
            return (Listening(inbox: self, id: id), buffered)
        }
        guard let listening else { return nil }
        for batch in kept { sink(batch) }
        return listening
    }

    public func settle(glue: IncomingURLGlue) {
        let shouldRemove = lock.withLock { () -> Bool in
            switch funnel {
            case .listening(let listeners) where !listeners.isEmpty:
                return false
            case .launch, .listening:
                funnel = .closed
                return true
            case .unprepared, .closed:
                funnel = .closed
                return false
            }
        }
        if shouldRemove { glue.remove() }
    }

    public func receive(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let targetSink: ListenerSink? = lock.withLock {
            switch funnel {
            case .unprepared(var kept):
                kept.append(files)
                funnel = .unprepared(kept: kept)
                return nil
            case .launch(var kept):
                kept.append(files)
                funnel = .launch(kept: kept)
                return nil
            case .listening(let listeners):
                return listeners.first?.sink
            case .closed:
                return nil
            }
        }
        targetSink?(files)
    }

    private func removeListener(id: UInt64) {
        lock.withLock {
            if case .listening(var listeners) = funnel {
                listeners.removeAll { $0.id == id }
                funnel = .listening(listeners: listeners)
            }
        }
    }

    /// Parses an RFC 8089 `file://` URI into a local file URL (`open_url/instance/file_uri.rs`).
    public static func fileURL(fromURI uri: String) -> URL? {
        guard uri.lowercased().hasPrefix("file://"),
              let url = URL(string: uri),
              url.isFileURL else {
            return nil
        }
        if let host = url.host, !host.isEmpty && host.lowercased() != "localhost" {
            return nil
        }
        let path = url.path
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// Cross-platform single-instance handoff (`rune::single_instance`, `rune::release_instance`).
public enum SingleInstance {
    public static let magicPrefix = Array("rune-instance 2\0".utf8)
    /// The v3 header every launch now sends (`MAGIC_V3`, upstream 239089f70).
    public static let magicPrefixV3 = InstanceFrame.magicV3
    public static let acceptedByte: UInt8 = 0x41 // 'A'
    public static let quittingByte: UInt8 = 0x51 // 'Q'
    public static let maxMessageBytes: Int = 1 << 20

    private static let lock = NSLock()
    nonisolated(unsafe) private static var relaunchHandler: (@Sendable () -> Bool)? = nil
    nonisolated(unsafe) private static var configuredUrlSchemes: Set<String>? = nil

    /// Names the app's own URL schemes (`rune::url_schemes`, `#2182`) so CLI flag values with
    /// unrelated schemes (like `--endpoint https://...`) aren't mistaken for incoming app links.
    public static func setUrlSchemes(_ schemes: [String]?) {
        lock.withLock {
            if let schemes {
                configuredUrlSchemes = Set(schemes.compactMap { raw -> String? in
                    if case .success(let normalized) = UrlSchemeRegistry.validateScheme(raw) {
                        return normalized
                    }
                    return nil
                })
            } else {
                configuredUrlSchemes = nil
            }
        }
    }

    public static var urlSchemes: Set<String>? {
        lock.withLock { configuredUrlSchemes }
    }

    /// Returns true if `arg` looks like a `scheme://...` link matching `schemes` (or any valid scheme when `nil`).
    public static func isLink(_ arg: String, schemes: Set<String>? = nil) -> Bool {
        guard let range = arg.range(of: "://") else { return false }
        let scheme = String(arg[..<range.lowerBound])
        guard scheme.count >= 2, let first = scheme.first, first.isASCII, first.isLetter else {
            return false
        }
        guard scheme.allSatisfy({ ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "+" || ch == "-" || ch == "."
        }) else {
            return false
        }
        let activeSchemes = schemes ?? lock.withLock { configuredUrlSchemes }
        if let allowed = activeSchemes {
            return allowed.contains(scheme.lowercased())
        }
        return true
    }

    /// Whether the current macOS process is running inside an `.app` bundle (`#2678`).
    public static var isRunningFromMacOSAppBundle: Bool {
        #if os(macOS)
        return Bundle.main.bundlePath.hasSuffix(".app") && Bundle.main.bundleIdentifier != nil
        #else
        return false
        #endif
    }

    /// Links among `arguments` (defaults to `CommandLine.arguments.dropFirst()`), filtered by `urlSchemes` when set (`#2182`).
    public static func launchLinks(from arguments: [String]? = nil, schemes: Set<String>? = nil) -> [String] {
        let args = arguments ?? Array(CommandLine.arguments.dropFirst())
        return args.filter { isLink($0, schemes: schemes) }
    }

    /// Encodes the upstream frame. An oversized argument list cannot be handed off.
    public static func encodeHandoffMessage(arguments: [String]) -> [UInt8] {
        let body = Array(arguments.joined(separator: "\0").utf8)
        guard body.count <= maxMessageBytes else { return [] }
        let len = UInt32(body.count).littleEndian
        var msg = magicPrefix
        withUnsafeBytes(of: len) { msg.append(contentsOf: $0) }
        msg.append(contentsOf: body)
        return msg
    }

    /// Decodes a NUL-separated UTF-8 handoff body into non-empty argument strings.
    public static func decodeHandoffArguments(_ body: [UInt8]) -> [String]? {
        guard let str = String(bytes: body, encoding: .utf8) else { return nil }
        return str.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    }

    /// Decodes a full framed handoff packet (`magicPrefix + u32_le(len) + body`).
    public static func decodeHandoffMessage(_ packet: [UInt8]) -> [String]? {
        let headerLen = magicPrefix.count + 4
        guard packet.count >= headerLen, Array(packet.prefix(magicPrefix.count)) == magicPrefix else {
            return nil
        }
        let b = packet[magicPrefix.count..<(magicPrefix.count + 4)]
        let i0 = magicPrefix.count
        let bodyLen = Int(
            UInt32(b[i0])
                | (UInt32(b[i0 + 1]) << 8)
                | (UInt32(b[i0 + 2]) << 16)
                | (UInt32(b[i0 + 3]) << 24)
        )
        guard bodyLen <= maxMessageBytes, packet.count >= headerLen + bodyLen else {
            return nil
        }
        let body = Array(packet[headerLen..<(headerLen + bodyLen)])
        return decodeHandoffArguments(body)
    }

    /// Registers a callback invoked when a secondary process launches without link arguments.
    public static func onRelaunch(_ handler: @escaping @Sendable () -> Bool) {
        lock.lock()
        relaunchHandler = handler
        lock.unlock()
    }

    /// Handles arguments forwarded from a secondary launch.
    public static func handleForwardedArguments(_ args: [String]) {
        handleForwarded(InstanceHandoff(args: args.map { OSString($0) }))
    }

    /// `handoff::relaunched`: a later launch's decoded message. A launch whose id was acted on
    /// already (it asked again because its answer didn't reach it) is skipped: `false`.
    @discardableResult
    public static func handleForwarded(message: InstanceFrame.DecodedMessage) -> Bool {
        if let id = message.id, !id.isEmpty {
            let fresh = lock.withLock { () -> Bool in
                if actedIDs.contains(id) { return false }
                actedIDs.append(id)
                if actedIDs.count > idsKept { actedIDs.removeFirst() }
                return true
            }
            guard fresh else { return false }
        }
        handleForwarded(InstanceHandoff(message: message))
        return true
    }

    /// Hands a launch to the loop, or (quitting, loop ended) starts the app again with it.
    public static func handleForwarded(_ launch: InstanceHandoff) {
        #if os(Windows) || os(Linux)
        InstanceLaunches.shared.receive(launch, deliver: deliverForwarded)
        #else
        _ = deliverForwarded(launch)
        #endif
    }

    /// `handoff::deliver`: raw `LaunchArgs` to `App.onOpenArgs`, links to `App.onOpenUrl`, or,
    /// with neither handled, a reopen.
    private static func deliverForwarded(_ launch: InstanceHandoff) -> Bool {
        let links = launch.utf8Arguments.filter { isLink($0) }
        let argsInbox = IncomingArgsInbox.shared
        let handledByArgs = launch.deliverArgs && argsInbox.hasBeenPrepared
            && argsInbox.receive(LaunchArgs(args: launch.args, cwd: launch.cwd))
        if links.isEmpty && !handledByArgs {
            let fn = lock.withLock { relaunchHandler }
            return fn?() ?? false
        }
        for link in links {
            IncomingURLInbox.shared.receive(link)
        }
        return true
    }

    /// The ids of the last launches acted on, oldest first (`ACTED`).
    nonisolated(unsafe) private static var actedIDs: [String] = []
    private static let idsKept = 64

    /// This launch's id: the same on every ask, so the running process acts on it once.
    public static let launchID: String = {
        var generator = SystemRandomNumberGenerator()
        let half = { String(generator.next() as UInt64, radix: 16) }
        let pad = { (s: String) in String(repeating: "0", count: max(0, 16 - s.count)) + s }
        return pad(half()) + pad(half())
    }()

    /// The activation token the desktop started this launch with (Linux `launch_token`).
    public static var launchToken: String? {
        #if os(Linux)
        let env = ProcessInfo.processInfo.environment
        for key in ["XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID"] {
            if let value = env[key], !value.isEmpty { return value }
        }
        #endif
        return nil
    }

    /// This launch's v3 wire message (`handoff::message`): launch id, activation token, caller
    /// working directory, and raw arguments. Empty when the body exceeds `maxMessageBytes`.
    public static func encodeLaunchMessage(
        arguments: [OSString]? = nil,
        cwd: OSString? = nil,
        token: String? = nil
    ) -> [UInt8] {
        let message = InstanceFrame.encodeV3(
            id: launchID,
            token: token ?? launchToken,
            cwd: cwd ?? InstanceFrame.currentDirectory(),
            args: arguments ?? InstanceFrame.currentArguments()
        )
        return message.count - InstanceFrame.headLen <= maxMessageBytes ? message : []
    }

    /// Claims the app's single-instance slot (`id`).
    ///
    /// On macOS inside an `.app` bundle (and iOS), the OS maintains single-process URL/reopen delivery,
    /// so this returns `true`. A macOS binary launched outside a bundle (e.g. dev/CLI) hands off via
    /// the Unix socket (`#2678`) just like Linux. Windows uses a named pipe scoped to the current user
    /// and logon session.
    public static func claim(
        id: String,
        arguments: [String]? = nil,
        baseDirectory: String? = nil,
        forceUnixSocket: Bool = false
    ) -> Bool {
        #if os(Windows) || os(Linux) || os(macOS)
        RelaunchController.waitForPrevious()
        #endif
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        if !forceUnixSocket {
            return true
        }
        #elseif os(macOS)
        if !forceUnixSocket && isRunningFromMacOSAppBundle {
            return true
        }
        #endif

        #if os(Linux) || os(macOS) || os(Windows)
        // Every launch sends protocol v3: its id, activation token, caller cwd, and raw arguments.
        let packet = encodeLaunchMessage(arguments: arguments.map { $0.map { OSString($0) } })
        #endif
        #if os(Linux) || os(macOS)
        return UnixInstance.claim(
            id: id,
            packet: packet,
            baseDirectory: baseDirectory
        )
        #elseif os(Windows)
        // The native name keeps 256 Unicode scalars including its session and SID prefix.
        return Array(id.utf16.prefix(512)).withUnsafeBufferPointer { name in
            packet.withUnsafeBufferPointer { bytes in
                rune_win_instance_claim(
                    name.baseAddress, name.count, bytes.baseAddress, UInt32(bytes.count),
                    RelaunchController.handedFrom ?? 0,
                    { QuitLifecycle.isQuitting || InstanceLaunches.shared.loopExited ? 1 : 0 },
                    { body, count, version in
                        let data = Array(UnsafeBufferPointer(start: body, count: Int(count)))
                        // v3 is byte-safe TLV; v2 and v1 are NUL-separated UTF-8.
                        let message = version == 3 ? InstanceFrame.decodeV3(data) : InstanceFrame.decodeV2(data)
                        guard let message else { return }
                        SingleInstance.handleForwarded(message: message)
                    }
                ) != 0
            }
        }
        #else
        return true
        #endif
    }

    /// Releases the process's claimed socket or named pipe (`release_instance`).
    public static func release() {
        #if os(Linux) || os(macOS)
        UnixInstance.release()
        #elseif os(Windows)
        rune_win_instance_release()
        #endif
    }

}
