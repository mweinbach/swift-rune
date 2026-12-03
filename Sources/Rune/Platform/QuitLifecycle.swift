import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
import CRuneWin32
#endif

#if os(macOS)
import AppKit
import ObjectiveC.runtime
#endif

/// Task-local quit override for headless script replay and isolated unit tests (`quit.rs::ScopedQuit`).
public enum ScopedQuit: Sendable, Equatable {
    case none
    /// Inside `App.onQuitRequest` / `App.onQuitRequestWithReason`: `quitting()` is `false`, `quitReason()` is `reason`.
    case request(QuitReason)
    /// Inside `App.onQuit` / `App.onClose` during a quit: `quitting()` is `true`, `quitReason()` is `reason`.
    case quitting(QuitReason)
}

internal enum ScopedQuitTaskLocal {
    @TaskLocal static var current: ScopedQuit = .none
}

/// Whether the app is quitting (`rune::quitting`, `#2926`).
/// False while `App.onQuitRequest` / `App.onQuitRequestWithReason` is deciding.
public func quitting() -> Bool {
    switch ScopedQuitTaskLocal.current {
    case .request:
        return false
    case .quitting:
        return true
    case .none:
        return QuitLifecycle.isQuitting
    }
}

/// Why the app was asked to quit or is quitting, or `nil` while running normally (`rune::quit_reason`, `#2926`).
public func quitReason() -> QuitReason? {
    switch ScopedQuitTaskLocal.current {
    case .request(let reason), .quitting(let reason):
        return reason
    case .none:
        return QuitLifecycle.currentReason ?? QuitRequestController.pendingReason
    }
}

/// Whether the operating system is ending the user's session, restarting, or shutting down (`rune::session_ending`, `#2926`).
public func sessionEnding() -> Bool {
    quitReason() == .sessionEnd
}

/// macOS Apple Event four-character codes and quit-reason classifier (`quit.rs::mac_ae`, `#2926`).
public enum MacOSQuitAppleEvent {
    /// `'aevt'` (`kCoreEventClass`).
    public static let coreEventClass: UInt32 = 0x6165_7674
    /// `'quit'` (`kAEQuitApplication`).
    public static let quitApplication: UInt32 = 0x7175_6974
    /// `'why?'` (`kAEQuitReason` / `kEventParamReason`).
    public static let quitReasonKeyword: UInt32 = 0x7768_793F

    /// `'logo'` (`kAELogOut`).
    public static let logOut: UInt32 = 0x6C6F_676F
    /// `'rlgo'` (`kAEReallyLogOut`).
    public static let reallyLogOut: UInt32 = 0x726C_676F
    /// `'rrst'` (`kAEShowRestartDialog`).
    public static let showRestartDialog: UInt32 = 0x7272_7374
    /// `'rest'` (`kAERestart`).
    public static let restart: UInt32 = 0x7265_7374
    /// `'rsdn'` (`kAEShowShutdownDialog`).
    public static let showShutdownDialog: UInt32 = 0x7273_646E
    /// `'shut'` (`kAEShutDown`).
    public static let shutDown: UInt32 = 0x7368_7574

    /// Classifies an optional `kAEQuitReason` (`'why?'`) four-character code.
    public static func classifyQuitReason(_ reasonCode: UInt32?) -> QuitReason {
        guard let code = reasonCode else { return .user }
        switch code {
        case logOut, reallyLogOut, showRestartDialog, restart, showShutdownDialog, shutDown:
            return .sessionEnd
        default:
            return .unknown
        }
    }

    #if os(macOS)
    /// Classifies an `NSAppleEventDescriptor` representing the current Apple Event (or `nil` for ⌘Q / Quit menu).
    public static func classifyAppleEvent(_ event: NSAppleEventDescriptor?) -> QuitReason {
        guard let event else { return .user }
        guard event.eventClass == coreEventClass, event.eventID == quitApplication else {
            return .user
        }
        guard let desc = event.attributeDescriptor(forKeyword: quitReasonKeyword)
                ?? event.paramDescriptor(forKeyword: quitReasonKeyword) else {
            return classifyQuitReason(nil)
        }
        var code = desc.enumCodeValue
        if code == 0 {
            code = desc.typeCodeValue
        }
        return classifyQuitReason(code)
    }

    /// Synchronously captures the quit reason from `NSAppleEventManager.shared().currentAppleEvent`
    /// inside `applicationShouldTerminate:` before returning `.terminateLater`.
    @MainActor
    public static func currentQuitReason() -> QuitReason {
        classifyAppleEvent(NSAppleEventManager.shared().currentAppleEvent)
    }
    #endif
}

/// Action the Windows hidden session window takes for one Win32 message (`quit.rs::win32_session`, `#2926`).
public enum Win32SessionMessage: Sendable, Equatable {
    case query(QuitReason)
    case end(QuitReason)
    case cancel
    case other
}

/// Windows session-end message classification (`WM_QUERYENDSESSION`, `WM_ENDSESSION`, `#2926`).
public enum Win32SessionQuit {
    public static let wmQueryEndSession: UInt32 = 0x0011
    public static let wmEndSession: UInt32 = 0x0016

    public static func classifyMessage(_ message: UInt32, wParam: UInt, lParam: Int = 0) -> Win32SessionMessage {
        _ = lParam
        switch message {
        case wmQueryEndSession:
            return .query(.sessionEnd)
        case wmEndSession where wParam != 0:
            return .end(.sessionEnd)
        case wmEndSession:
            return .cancel
        default:
            return .other
        }
    }
}

/// Result of terminating/exiting the process cleanly or fast (`rune::quit`).
public enum QuitLifecycle {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state: QuitState = .running
    nonisolated(unsafe) private static var reasonStorage: QuitReason? = nil
    nonisolated(unsafe) private static var fastExitHookFn: (@Sendable () -> Void)?
    nonisolated(unsafe) private static var orderly: Bool = false
    nonisolated(unsafe) private static var quitGeneration: UInt64 = 0
    nonisolated(unsafe) private static var quitHooks: [ObjectIdentifier: @Sendable () -> Void] = [:]

    /// Registers a `last` closure to run before fast exit (`rune::fast_exit`).
    /// Calling `fastExit` after it is already set is a no-op; does not imply `orderlyExit`.
    public static func fastExit(_ last: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if fastExitHookFn == nil {
            fastExitHookFn = last
        }
    }

    /// Requests orderly teardown instead of fast process exit (`rune::orderly_exit`).
    public static func orderlyExit() {
        lock.lock()
        orderly = true
        lock.unlock()
    }

    /// Returns the fast-exit final hook if fast exit is active, or `nil` when `orderlyExit()` was called.
    public static func activeFastExitHook() -> (@Sendable () -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        guard !orderly else { return nil }
        return fastExitHookFn ?? {}
    }

    /// True once a quit has started and has not been cancelled (`rune::quitting`).
    public static var isQuitting: Bool {
        currentState != .running
    }

    public static var currentState: QuitState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// Current recorded quit reason while quitting/closed/done, or `nil` while `.running`.
    public static var currentReason: QuitReason? {
        lock.withLock {
            state == .running ? nil : reasonStorage
        }
    }

    /// Runs `body` with a task-local quit scope (for headless script replay and isolated unit tests).
    public static func withScopedQuit<T>(_ scope: ScopedQuit, _ body: () throws -> T) rethrows -> T {
        try ScopedQuitTaskLocal.$current.withValue(scope, operation: body)
    }

    #if os(Windows) || os(Linux)
    internal static func beginWindowGroup() {
        lock.withLock {
            if state == .done {
                state = .running
                reasonStorage = nil
            }
        }
    }
    #endif

    /// Resets quit lifecycle state for isolated unit tests.
    internal static func resetForTesting() {
        lock.lock()
        state = .running
        reasonStorage = nil
        fastExitHookFn = nil
        orderly = false
        quitGeneration &+= 1
        quitHooks.removeAll()
        lock.unlock()
    }

    @discardableResult
    public static func send(_ event: QuitEvent) -> [QuitEffect] {
        send(event, reason: nil)
    }

    @discardableResult
    public static func send(_ event: QuitEvent, reason: QuitReason?) -> [QuitEffect] {
        lock.lock()
        let prev = state
        let (next, effects) = QuitMachine.step(prev, event: event)
        let startedQuit = (prev == .running) && {
            if case .quitting = next { return true }
            return false
        }()
        switch (prev, event, next) {
        case (_, .cancel, .running):
            reasonStorage = nil
        case (.running, .start, .quitting):
            reasonStorage = reason ?? .user
        case (.quitting, .start, .quitting):
            let nextReason = reason ?? .user
            reasonStorage = reasonStorage.map { $0.merged(with: nextReason) } ?? nextReason
        case (.running, .exited, .done):
            reasonStorage = reason ?? .unknown
        default:
            break
        }
        state = next
        #if !os(WASI)
        if startedQuit { quitGeneration &+= 1 }
        let generation = quitGeneration
        #endif
        lock.unlock()

        if startedQuit {
            QuitMarks.record("quit.start")
            #if !os(WASI)
            startWatchThread(generation: generation)
            #endif
        }
        return effects
    }

    /// Starts a programmatic quit or relaunch, preserving any pending OS quit request's reason
    /// or defaulting to `.user` (`quit::start_programmatic_quit`, `#2926`).
    @discardableResult
    public static func startProgrammaticQuit(after: QuitAfter) -> Bool {
        let reason = QuitRequestController.pendingReason ?? .user
        _ = send(.start(ending: false, after: after), reason: reason)
        let effects = QuitRequestController.send(.programmaticQuit)
        #if os(macOS)
        if effects.contains(.scheduleReply), Thread.isMainThread {
            MainActor.assumeIsolated { MacOSQuitHook.scheduleReplyIfNeeded() }
        }
        #endif
        return effects.contains(.suppressExit)
    }

    /// Registers a per-window `on_quit` hook keyed by host/window identity.
    public static func registerQuitHook(key: AnyObject, _ hook: @escaping @Sendable () -> Void) {
        let id = ObjectIdentifier(key)
        lock.lock()
        quitHooks[id] = hook
        lock.unlock()
    }

    public static func unregisterQuitHook(key: AnyObject) {
        let id = ObjectIdentifier(key)
        lock.lock()
        quitHooks.removeValue(forKey: id)
        lock.unlock()
    }

    /// Runs every registered `on_quit` hook once and advances `QuitMachine` with `.hooksRan`.
    public static func runQuitHooksIfOwed() {
        lock.lock()
        let hooks = Array(quitHooks.values)
        lock.unlock()
        for hook in hooks {
            hook()
        }
        _ = send(.hooksRan)
    }

    #if !os(WASI)
    private static func startWatchThread(generation: UInt64) {
        let startedAt = Date()
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 3.0)
                lock.lock()
                let done = generation != quitGeneration || state == .done || state == .running
                lock.unlock()
                if done { break }
                let ms = Int(max(0.0, Date().timeIntervalSince(startedAt) * 1000.0))
                RuneStandardIO.error("rune: still quitting \(ms) ms after the quit started: \(QuitMarks.summary())\n")
            }
        }
    }

    /// Forces process exit if still alive after `seconds` (`rune::exit_deadline`).
    public static func exitDeadline(seconds: Double) {
        let delay = max(0.0, seconds)
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: delay)
            let ms = Int(delay * 1000.0)
            RuneStandardIO.error("rune: the quit didn't end within \(ms) ms of the app's last step, so the process ends itself: \(QuitMarks.summary())\n")
            QuitMarks.record("quit.deadline")
            endProcess()
        }
    }

    /// Fast exit path once hooks have run and the loop is ending (`quit::end_fast`).
    public static func endFast(_ last: @Sendable () -> Void) -> Never {
        #if os(Windows)
        rune_win_destroy_quit_windows()
        #endif
        ReadySignal.clear()
        #if os(Windows)
        WindowsSystemTray.removeAll()
        #elseif os(macOS)
        if Thread.isMainThread {
            MainActor.assumeIsolated { SystemTray.removeAllMacOSTrays() }
        }
        #endif
        let effects = send(.exited)
        if effects.contains(.relaunch) {
            RelaunchController.spawn()
        }
        #if os(Windows)
        InstanceLaunches.shared.ended()
        #endif
        QuitMarks.record("quit.last")
        last()
        endProcess()
    }

    /// Orderly teardown finalization at loop exit (`Exited` + `Relaunch` if requested).
    public static func finishOrderlyExit() {
        ReadySignal.clear()
        let effects = send(.exited)
        if effects.contains(.relaunch) {
            RelaunchController.spawn()
        }
    }

    public static func endProcess() -> Never {
        QuitMarks.record("quit.end")
        #if os(Windows)
        TerminateProcess(GetCurrentProcess(), 0)
        exit(0)
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _exit(0)
        #else
        exit(0)
        #endif
    }
    #endif
}

/// Lightweight phase mark tracker for quit diagnostics (`quit.start`, `quit.last`, `quit.end`, `quit.deadline`).
public enum QuitMarks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastMark: (name: String, at: Date)?

    public static func record(_ name: String) {
        lock.lock()
        lastMark = (name, Date())
        lock.unlock()
    }

    public static func summary() -> String {
        lock.lock()
        let current = lastMark
        lock.unlock()
        guard let current else { return "no step" }
        let ms = Int(max(0.0, Date().timeIntervalSince(current.at) * 1000.0))
        return "last step \(current.name), \(ms) ms ago"
    }
}

/// Spawns a fresh instance on relaunch and waits for the prior PID (`quit/relaunch.rs`).
public enum RelaunchController {
    public static let afterEnvVar = "RUNE_RELAUNCH_AFTER"
    public static let handedEnvVar = "RUNE_INSTANCE_HANDED"
    public static let maxWaitSeconds: Double = 10.0

    #if !os(WASI)
    private static let waitedForPrevious: Void = {
        guard
            let raw = ProcessInfo.processInfo.environment[afterEnvVar],
            let pid = UInt32(raw),
            pid > 0,
            pid != UInt32(max(0, ProcessInfo.processInfo.processIdentifier))
        else { return }
        wait(pid: pid)
    }()
    #endif

    /// Blocks up to 10s if launched with `RUNE_RELAUNCH_AFTER=<pid>`.
    public static func waitForPrevious() {
        #if !os(WASI)
        _ = waitedForPrevious
        #endif
    }

    public static func spawn(arguments: [String] = Array(CommandLine.arguments.dropFirst())) {
        #if !os(WASI)
        do {
            try start(arguments: arguments, waitVar: afterEnvVar)
        } catch {
            RuneStandardIO.error("rune: couldn't start the app again: \(error)\n")
        }
        #endif
    }

    #if os(macOS) || os(Linux) || os(Windows)
    internal static var handedFrom: UInt32? {
        guard let raw = ProcessInfo.processInfo.environment[handedEnvVar], let pid = UInt32(raw), pid > 0,
              pid != UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier) else { return nil }
        return pid
    }
    #endif

    internal static func spawnHanded(arguments: [String], cwd: String? = nil, token: String? = nil) {
        #if os(Windows) || os(Linux)
        do {
            try start(arguments: arguments, waitVar: handedEnvVar, cwd: cwd, token: token)
        } catch {
            RuneStandardIO.error("rune: could not restart for a pending launch: \(error)\n")
        }
        #endif
    }

    public static func isProcessAlive(_ pid: UInt32) -> Bool {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard let process = pid_t(exactly: pid), process > 0 else { return false }
        return kill(process, 0) == 0 || errno == EPERM
        #elseif os(Windows)
        return rune_win_instance_process_alive(pid) != 0
        #else
        return false
        #endif
    }

    #if !os(WASI)
    private static func wait(pid: UInt32) {
        #if os(Windows)
        guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, pid) else { return }
        defer { CloseHandle(process) }
        _ = WaitForSingleObject(process, DWORD(maxWaitSeconds * 1000))
        #else
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while isProcessAlive(pid) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        #endif
    }
    #endif

    #if os(macOS)
    public static func bundleURL(forExecutable executableURL: URL) -> URL? {
        MacOSLaunchPolicy.bundleURL(forExecutable: executableURL)
    }

    /// Whether this process runs from an app bundle (`<name>.app/Contents/MacOS`, `5bcecda42`).
    public static var isBundled: Bool {
        MacOSLaunchPolicy.isCurrentProcessBundled()
    }
    #endif

    #if !os(WASI) && !os(iOS) && !os(tvOS) && !os(visionOS)
    /// Starts this app again; a handed launch passes its caller's working directory and its
    /// activation token (`XDG_ACTIVATION_TOKEN`) on (upstream 239089f70 `spawn_with`).
    private static func start(arguments: [String], waitVar: String, cwd: String? = nil, token: String? = nil) throws {
        guard let exePath = Bundle.main.executablePath ?? CommandLine.arguments.first, !exePath.isEmpty else {
            return
        }
        let exeURL = URL(fileURLWithPath: exePath)
        let pidStr = String(ProcessInfo.processInfo.processIdentifier)

        #if os(macOS)
        if let bundle = bundleURL(forExecutable: exeURL) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            var procArgs = ["-n", bundle.path, "--env", "\(waitVar)=\(pidStr)"]
            if !arguments.isEmpty {
                procArgs.append("--args")
                procArgs.append(contentsOf: arguments)
            }
            proc.arguments = procArgs
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                throw NSError(domain: "RuneRelaunch", code: Int(proc.terminationStatus))
            }
            return
        }
        #endif

        let proc = Process()
        proc.executableURL = exeURL
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: afterEnvVar)
        env.removeValue(forKey: handedEnvVar)
        env[waitVar] = pidStr
        if let token {
            env["XDG_ACTIVATION_TOKEN"] = token
            env.removeValue(forKey: "DESKTOP_STARTUP_ID")
        }
        proc.environment = env
        if let cwd, !cwd.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }
    #elseif os(iOS) || os(tvOS) || os(visionOS)
    private static func start(arguments: [String], waitVar: String, cwd: String? = nil, token: String? = nil) throws {}
    #endif
}

// MARK: - OS Quit Request State Machine (`quit/request.rs`, `#2310`)

/// Re-entrancy state of the host event loop (`quit::Loop`).
public enum QuitLoopPhase: Sendable, Equatable {
    case idle
    case handling
}

/// Where a pending OS application-level quit request stands (`quit/request.rs::RequestState`).
public enum QuitRequestState: Sendable, Equatable {
    case idle
    case asking
    case replyQueued(allow: Bool)
    case waitingForIdle(allow: Bool)
}

/// Inputs to `stepQuitRequest` (`quit/request.rs::RequestEvent`).
public enum QuitRequestEvent: Sendable, Equatable {
    case osQuitRequested(hasHooks: Bool, quitting: Bool)
    case wakeFailed
    case decided(allow: Bool)
    case programmaticQuit
    case flushReply(loopState: QuitLoopPhase)
    case loopIdle
}

/// Side effects produced by `stepQuitRequest` (`quit/request.rs::RequestEffect`).
public enum QuitRequestEffect: Sendable, Equatable {
    case returnNow
    case wakeAndReturnLater
    case returnLater
    case scheduleReply
    case sendReply(allow: Bool)
    case suppressExit
}

/// Pure transition function for OS quit requests (`quit/request.rs::step`, `#2310`).
public func stepQuitRequest(
    state: inout QuitRequestState,
    event: QuitRequestEvent
) -> [QuitRequestEffect] {
    switch (state, event) {
    case (.idle, .osQuitRequested(hasHooks: true, quitting: false)):
        state = .asking
        return [.wakeAndReturnLater]
    case (.idle, .osQuitRequested):
        return [.returnNow]
    case (.asking, .osQuitRequested), (.replyQueued, .osQuitRequested), (.waitingForIdle, .osQuitRequested):
        return [.returnLater]
    case (.asking, .wakeFailed):
        state = .idle
        return [.returnNow]
    case (_, .wakeFailed):
        return []
    case (.asking, .decided(let allow)):
        state = .replyQueued(allow: allow)
        return [.scheduleReply]
    case (_, .decided):
        return []
    case (.idle, .programmaticQuit):
        return []
    case (.asking, .programmaticQuit):
        state = .replyQueued(allow: true)
        return [.scheduleReply, .suppressExit]
    case (.replyQueued, .programmaticQuit):
        state = .replyQueued(allow: true)
        return [.suppressExit]
    case (.waitingForIdle, .programmaticQuit):
        state = .waitingForIdle(allow: true)
        return [.suppressExit]
    case (.replyQueued(let allow), .flushReply(.idle)):
        state = .idle
        return [.sendReply(allow: allow)]
    case (.replyQueued(let allow), .flushReply(.handling)):
        state = .waitingForIdle(allow: allow)
        return []
    case (_, .flushReply):
        return []
    case (.waitingForIdle(let allow), .loopIdle):
        state = .replyQueued(allow: allow)
        return [.scheduleReply]
    case (_, .loopIdle):
        return []
    }
}

/// Thread-safe coordinator wrapping `QuitRequestState` and registered `App.onQuitRequest` hook presence.
public enum QuitRequestController {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stateStorage: QuitRequestState = .idle
    nonisolated(unsafe) private static var pendingReasonStorage: QuitReason? = nil
    nonisolated(unsafe) private static var hasHooksFlag: Bool = false
    nonisolated(unsafe) private static var loopPhaseStorage: QuitLoopPhase = .idle
    nonisolated(unsafe) private static var wakeHandler: (@Sendable () -> Bool)? = nil

    public static func setHasHooks(_ any: Bool) {
        lock.withLock { hasHooksFlag = any }
    }

    public static var hasHooks: Bool {
        lock.withLock { hasHooksFlag }
    }

    public static var isAsking: Bool {
        lock.withLock { stateStorage == .asking }
    }

    /// Captured `QuitReason` when currently waiting for hooks to decide, or `nil` otherwise.
    public static var askingReason: QuitReason? {
        lock.withLock {
            stateStorage == .asking ? (pendingReasonStorage ?? .user) : nil
        }
    }

    /// Active quit reason for an in-flight OS quit request (nil when idle or deferred).
    public static var pendingReason: QuitReason? {
        lock.withLock {
            switch stateStorage {
            case .idle:
                return nil
            case .asking:
                return pendingReasonStorage ?? .user
            case .replyQueued(allow: true), .waitingForIdle(allow: true):
                return pendingReasonStorage ?? .user
            case .replyQueued(allow: false), .waitingForIdle(allow: false):
                return nil
            }
        }
    }

    public static var currentState: QuitRequestState {
        lock.withLock { stateStorage }
    }

    public static func setWakeHandler(_ handler: (@Sendable () -> Bool)?) {
        lock.withLock { wakeHandler = handler }
    }

    public static func enterHandling() {
        lock.withLock { loopPhaseStorage = .handling }
    }

    public static func leaveHandling() -> [QuitRequestEffect] {
        lock.withLock {
            loopPhaseStorage = .idle
            return stepQuitRequest(state: &stateStorage, event: .loopIdle)
        }
    }

    public static var loopPhase: QuitLoopPhase {
        lock.withLock { loopPhaseStorage }
    }

    @discardableResult
    public static func send(_ event: QuitRequestEvent) -> [QuitRequestEffect] {
        send(event, reason: nil)
    }

    @discardableResult
    public static func send(_ event: QuitRequestEvent, reason: QuitReason?) -> [QuitRequestEffect] {
        lock.withLock {
            let prev = stateStorage
            let effects = stepQuitRequest(state: &stateStorage, event: event)
            switch (prev, event, stateStorage) {
            case (.idle, .osQuitRequested(hasHooks: true, quitting: false), .asking):
                pendingReasonStorage = reason ?? .user
            case (.asking, .osQuitRequested, .asking),
                 (.replyQueued(allow: true), .osQuitRequested, .replyQueued(allow: true)),
                 (.waitingForIdle(allow: true), .osQuitRequested, .waitingForIdle(allow: true)):
                let next = reason ?? .user
                pendingReasonStorage = pendingReasonStorage.map { $0.merged(with: next) } ?? next
            case (_, .wakeFailed, .idle):
                pendingReasonStorage = nil
            case (.asking, .decided(allow: false), .replyQueued(allow: false)):
                pendingReasonStorage = nil
            case (.replyQueued, .programmaticQuit, .replyQueued(allow: true)),
                 (.waitingForIdle, .programmaticQuit, .waitingForIdle(allow: true)):
                if pendingReasonStorage == nil {
                    pendingReasonStorage = .user
                }
            case (.replyQueued, .flushReply(.idle), .idle):
                pendingReasonStorage = nil
            default:
                break
            }
            return effects
        }
    }

    /// Flushes a queued reply while returning the captured `QuitReason` (if allowed) atomically.
    public static func flushReply(loopState: QuitLoopPhase) -> (effects: [QuitRequestEffect], reason: QuitReason?) {
        lock.withLock {
            let captured = pendingReasonStorage
            let effects = stepQuitRequest(state: &stateStorage, event: .flushReply(loopState: loopState))
            if stateStorage == .idle {
                pendingReasonStorage = nil
            }
            return (effects, captured)
        }
    }

    public static func resetForTesting() {
        lock.withLock {
            stateStorage = .idle
            pendingReasonStorage = nil
            hasHooksFlag = false
            loopPhaseStorage = .idle
            wakeHandler = nil
        }
    }

    internal static func wakeForQuitRequest() -> Bool {
        let fn = lock.withLock { wakeHandler }
        return fn?() ?? false
    }
}

#if os(macOS)
/// Installs `applicationShouldTerminate:` on the current `NSApp.delegate` if not already handled (`quit/mac.rs`).
public enum MacOSQuitHook {
    @MainActor
    private static var hookedClassName: String?

    @MainActor
    public static func scheduleReplyIfNeeded() {
        let runLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
            let phase = QuitRequestController.loopPhase
            let (effects, capturedReason) = QuitRequestController.flushReply(loopState: phase)
            for effect in effects {
                if case .sendReply(let allow) = effect {
                    MainActor.assumeIsolated {
                        if allow {
                            _ = QuitLifecycle.send(
                                .start(ending: false, after: .exit),
                                reason: capturedReason ?? .user
                            )
                        }
                        NSApplication.shared.reply(toApplicationShouldTerminate: allow)
                    }
                }
            }
        }
        CFRunLoopWakeUp(runLoop)
    }

    @MainActor
    public static func decide(allow: Bool) {
        let effects = QuitRequestController.send(.decided(allow: allow))
        if effects.contains(.scheduleReply) {
            scheduleReplyIfNeeded()
        }
    }

    @MainActor
    public static func install() {
        let app = NSApplication.shared
        guard let delegate = app.delegate else { return }
        let cls: AnyClass = type(of: delegate)
        let clsName = NSStringFromClass(cls)
        if hookedClassName == clsName { return }
        let selector = #selector(NSApplicationDelegate.applicationShouldTerminate(_:))
        if (delegate as AnyObject).responds(to: selector) {
            hookedClassName = clsName
            return
        }
        let imp: @convention(block) (AnyObject, NSApplication) -> NSApplication.TerminateReply = { _, _ in
            let reason = MainActor.assumeIsolated { MacOSQuitAppleEvent.currentQuitReason() }
            let effects = QuitRequestController.send(
                .osQuitRequested(hasHooks: QuitRequestController.hasHooks, quitting: QuitLifecycle.isQuitting),
                reason: reason
            )
            for effect in effects {
                switch effect {
                case .returnNow:
                    _ = QuitLifecycle.send(.start(ending: false, after: .exit), reason: reason)
                    return .terminateNow
                case .wakeAndReturnLater:
                    if QuitRequestController.wakeForQuitRequest() {
                        return .terminateLater
                    }
                    _ = QuitRequestController.send(.wakeFailed)
                    _ = QuitLifecycle.send(.start(ending: false, after: .exit), reason: reason)
                    return .terminateNow
                case .returnLater:
                    return .terminateLater
                default:
                    break
                }
            }
            _ = QuitLifecycle.send(.start(ending: false, after: .exit), reason: reason)
            return .terminateNow
        }
        let blockImp = imp_implementationWithBlock(imp)
        if class_addMethod(cls, selector, blockImp, "Q@:@") {
            hookedClassName = clsName
            // Refresh AppKit's optional-selector cache.
            app.delegate = delegate
        } else {
            RuneStandardIO.error("rune: could not add applicationShouldTerminate: to the app delegate\n")
        }
    }
}
#endif
