import Foundation
import RuneMotion

/// What one headless run did, available to tests and hooks (`tooling::headless_run`).
public final class HeadlessRun: @unchecked Sendable {
    // A worker can consult the run while the host is rendering or publishing
    // a desktop window. Keep Swift's mutable report API synchronized too.
    private let lock = NSLock()
    private var _windows: [HeadlessWindowFrame]
    private var _scriptPath: String?
    private var _events: [HeadlessTimedEvent]
    private var _scale: Float
    private var _exactFPS: Double
    private var _size: Vec2
    private var _start: Double
    private var _frames: Int
    private var _end: Double
    private var _desktopPath: String?

    public var scriptPath: String? {
        get { lock.withLock { _scriptPath } }
        set { lock.withLock { _scriptPath = newValue } }
    }
    /// Expanded in time order. A tap moves the pointer, presses, then releases.
    /// Typing produces one key per Unicode scalar at the requested interval.
    /// Focus a field with a tap or focus_key before typing into it.
    public var events: [HeadlessTimedEvent] {
        get { lock.withLock { _events } }
        set { lock.withLock { _events = newValue } }
    }
    public var scale: Float {
        get { lock.withLock { _scale } }
        set { lock.withLock { _scale = newValue } }
    }
    /// Frame rate in the original Swift API's scalar type.
    public var fps: Float {
        get { Float(exactFPS) }
        set { exactFPS = Double(newValue) }
    }
    /// The full-precision rate used to advance the capture clock.
    public var exactFPS: Double {
        get { lock.withLock { _exactFPS } }
        set { lock.withLock { _exactFPS = newValue } }
    }
    public var size: Vec2 {
        get { lock.withLock { _size } }
        set { lock.withLock { _size = newValue } }
    }
    public var start: Double {
        get { lock.withLock { _start } }
        set { lock.withLock { _start = newValue } }
    }
    public var frames: Int {
        get { lock.withLock { _frames } }
        set { lock.withLock { _frames = newValue } }
    }
    public var end: Double {
        get { lock.withLock { _end } }
        set { lock.withLock { _end = newValue } }
    }
    public var desktopPath: String? {
        get { lock.withLock { _desktopPath } }
        set { lock.withLock { _desktopPath = newValue } }
    }

    public init(
        scriptPath: String? = nil,
        events: [HeadlessTimedEvent] = [],
        scale: Float = 2.0,
        fps: Float = 60.0,
        size: Vec2 = Vec2(800, 600),
        start: Double = 0.0,
        frames: Int = 1,
        end: Double = 0.0,
        desktopPath: String? = nil,
        windows: [HeadlessWindowFrame] = []
    ) {
        self._scriptPath = scriptPath
        self._events = events
        self._scale = scale
        self._exactFPS = Double(fps)
        self._size = size
        self._start = start
        self._frames = frames
        self._end = end
        self._desktopPath = desktopPath
        self._windows = windows
    }

    public var windows: [HeadlessWindowFrame] {
        lock.lock()
        let copy = _windows
        lock.unlock()
        return copy
    }

    public func appendWindowFrame(_ frame: HeadlessWindowFrame) {
        lock.lock()
        _windows.append(frame)
        lock.unlock()
    }

    public func setWindowFrames(_ frames: [HeadlessWindowFrame]) {
        lock.lock()
        _windows = frames
        lock.unlock()
    }

    /// Snapshot of every window's latest frame at or before `t` seconds.
    public func windowsAt(_ t: Double) -> [HeadlessWindowFrame] {
        lock.lock()
        let snapshot = _windows
        lock.unlock()

        var latest: [TextUTF8Key: HeadlessWindowFrame] = [:]
        var order: [TextUTF8Key] = []
        for f in snapshot where f.t <= t + 1e-9 {
            let key = TextUTF8Key(f.key)
            if latest[key] == nil { order.append(key) }
            latest[key] = f
        }
        return order.compactMap { latest[$0] }
    }

    /// Script marks in time order `(name, t)`.
    public func marks() -> [(name: String, t: Double)] {
        events.compactMap { ev in
            if case .mark(let name) = ev.event {
                return (name, ev.t)
            }
            return nil
        }
    }

    /// Time in seconds of the first script mark named `name`.
    public func mark(_ name: String) -> Double? {
        marks().first(where: { TextUTF8Key.equalBytes($0.name, name) })?.t
    }

    /// The time of the script's last event (marks included), or 0 without one (`headless_run.rs::script_end`).
    public func scriptEnd() -> Double {
        events.last?.t ?? 0.0
    }

    // MARK: - Process-Global Registry

    private static let globalLock = NSLock()
    private static let threadLocalKey = "rune.headlessRun.current"
    nonisolated(unsafe) private static var _current: HeadlessRun? = nil

    /// Current published headless run, if running headlessly.
    public static var current: HeadlessRun? {
        if let scope = StartupScope.current, scope.headless { return scope.report }
        if let local = RuneExecutionContext.locals[threadLocalKey] as? HeadlessRun {
            return local
        }
        globalLock.lock()
        let run = _current
        globalLock.unlock()
        return run
    }

    /// Publishes `run` as the current headless run snapshot (for tests/hooks).
    @discardableResult
    public static func publish(_ run: HeadlessRun) -> HeadlessRun {
        if let scope = StartupScope.current, scope.headless {
            scope.report = run
            return run
        }
        RuneExecutionContext.locals[threadLocalKey] = run
        globalLock.lock()
        _current = run
        globalLock.unlock()
        return run
    }

    /// Clears the published headless run snapshot (intended for test isolation).
    public static func clearCurrent() {
        if let scope = StartupScope.current, scope.headless {
            scope.report = nil
            return
        }
        RuneExecutionContext.locals[threadLocalKey] = nil
        globalLock.lock()
        _current = nil
        globalLock.unlock()
    }
}

/// The current invocation's capture report, visible from state initialization,
/// setup, handlers and views. Nested fallible runs restore their caller's report.
public func headlessRun() -> HeadlessRun? { HeadlessRun.current }

/// One window's state in a headless desktop/multi-window run (`tooling::headless_run::WindowFrame`).
public struct HeadlessWindowFrame: Sendable, Equatable {
    public var t: Double
    public var key: String
    /// `[x, y, width, height]` in desktop output points.
    public var frame: [Float]
    public var visible: Bool
    public var focused: Bool

    public init(t: Double, key: String, frame: [Float], visible: Bool, focused: Bool) {
        self.t = t
        self.key = key
        self.frame = frame
        self.visible = visible
        self.focused = focused
    }
}

/// Script event timestamped for `HeadlessRun` introspection.
public struct HeadlessTimedEvent: Sendable, Equatable {
    public var t: Double
    public var position: HeadlessScriptPoint
    public var event: HeadlessScriptEvent {
        didSet { detail = nil }
    }

    // The existing Swift wheel and shortcut cases expose convenient summaries.
    // Retain the complete source alongside them for playback inspection.
    private enum Detail: Sendable, Equatable {
        case wheel(WheelEvent)
        case shortcut(Chord)
        case key(PhysicalInput)
    }
    private var detail: Detail?

    /// The original wheel delta, modifiers, gesture phase and momentum.
    public var wheelEvent: WheelEvent? {
        if case let .wheel(wheel) = detail { return wheel }
        return nil
    }

    /// The registered chord, before formatting it for display.
    public var shortcutChord: Chord? {
        if case let .shortcut(chord) = detail { return chord }
        return nil
    }

    /// A raw physical event or the hardware key attached to a logical key.
    public var physicalInput: PhysicalInput? {
        if case let .physical(input) = event { return input }
        if case let .key(input) = detail { return input }
        return nil
    }

    internal init(step: ScriptStep, position: HeadlessScriptPoint, event: HeadlessScriptEvent) {
        self.init(t: step.t, position: position, event: event)
        switch step.action {
        case .wheel(let wheel): detail = .wheel(wheel)
        case .shortcut(let chord): detail = .shortcut(chord)
        case .physicalKey(let key, _, _): detail = .key(key)
        default: break
        }
    }

    public init(t: Double, position: HeadlessScriptPoint = .relative(0, 0), event: HeadlessScriptEvent) {
        self.t = t
        self.position = position
        self.event = event
    }
}

public enum HeadlessScriptPoint: Sendable, Equatable {
    case xy(Float, Float)
    case key(String)
    case relative(Float, Float)
    case toward(String)
}

public enum HeadlessPointerAction: String, Sendable, Equatable {
    case move
    case leave
    case down
    case up
}

public enum HeadlessScriptEvent: Sendable, Equatable {
    case pointer(HeadlessPointerAction, button: PointerButton = .primary, mods: Mods = .none)
    case pointerMotion(dx: Float, dy: Float)
    /// Logical keys go to the focused control. In a script, cmd is the
    /// portable primary shortcut and ctrl is the physical Control key.
    /// A type event ignores its key target and uses the current focus.
    case keyDown(KeyEvent)
    case keyRepeat(KeyEvent)
    case physical(PhysicalInput)
    case ime(Ime)
    case keyUp(KeyEvent)
    case shortcut(String)
    case menu(String)
    case popupMenu(String?)
    case fileDialog(String?)
    case fileDialogFiles([URL])
    case userPresence(UserPresenceEvent)
    case paste(String)
    case pasteContent(ClipboardContent)
    case scroll(dx: Float, dy: Float)
    case wheel(dx: Float, dy: Float, mods: Mods = .none)
    case magnify(MagnifyEvent)
    case rotate(RotateEvent)
    case smartMagnify
    case fling(vx: Float, vy: Float)
    case resize(Vec2)
    case focus(Bool)
    case reopen
    case power(PowerEvent)
    case closeRequest
    case quitRequest
    case quitRequestWithReason(QuitReason)
    case openURL(String)
    /// OS clipboard change notification to all active windows.
    case clipboardChange
    case service(message: String, input: ServiceInput)
    case share(SharedContent)
    case prefer(HeadlessPreferences)
    case textScale(Float)
    case openFiles([URL])
    case fileDrop(FileDropPhase)
    case awaitKey(key: String, waitS: Double)
    case mark(String)
    /// `{"window": "KEY"}` (or `{"type": "window", "key": "KEY"}`): switch the active headless
    /// script window to the open window keyed `KEY` (`ScriptEvent::Window`, `d4cf8549d`).
    case window(String)
    /// `{"focus_key": "KEY", "ring": true}`: focus the element keyed `KEY` (as `Tx.focus`), showing
    /// its focus ring when `ring` (defaults to `true`) (`ScriptEvent::FocusKey`, `da870c76f`).
    case focusKey(key: String, ring: Bool)
}

/// Process-level CLI introspection (`rune::extra_args`, `rune::is_headless`).
public enum ToolingProcessArgs {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var published: [String]?
    nonisolated(unsafe) private static var lastParsed: [String]?

    /// Extracts application arguments using the primary tooling parser. Keep
    /// support for Swift's convenient --flag=value spelling in this helper.
    @discardableResult
    public static func parseSplit(_ argv: [String]) -> (known: ToolingArgs, extra: [String]) {
        let split = splitArguments(argv)
        if StartupScope.current == nil { setProcessExtra(split.extra) }
        return split
    }

    private static func splitArguments(_ argv: [String]) -> (known: ToolingArgs, extra: [String]) {
        #if os(WASI) && !RUNE_TOOLING
        var args = ToolingArgs()
        args.extraArgs = argv
        return (args, argv)
        #else
        var expanded = [String]()
        var expectsValue = false
        for token in argv {
            if !expectsValue, let split = token.firstIndex(of: "="),
               let flag = ToolingArgs.flag(named: String(token[..<split])), flag.value != .none {
                expanded += [flag.name, String(token[token.index(after: split)...])]
                continue
            }
            expanded.append(token)
            if !expectsValue, case .required? = ToolingArgs.flag(named: token)?.value {
                expectsValue = true
            } else { expectsValue = false }
        }
        var parsed = ToolingArgs.parse(expanded)
        let extra = parsed.extraArgs.filter { $0 != "--help" && $0 != "-h" }
        parsed.extraArgs = extra
        return (parsed, extra)
        #endif
    }

    /// Publish application arguments without interpreting any flags. The
    /// process retains the first array supplied, including an empty array.
    /// An active scoped run can temporarily override the process-wide value.
    public static func setExtraArgs(_ arguments: [String]) {
        lock.withLock {
            if published == nil { published = arguments }
        }
    }

    // Plain Swift run entry points can launch several times in this process.
    // Keep the last run inspectable after its scope unwinds, without changing
    // arguments that an embedder explicitly published for the process.
    static func setProcessExtra(_ extra: [String]) {
        lock.withLock {
            if published == nil { lastParsed = extra }
        }
    }

    /// Unrecognised arguments passed to `parseSplit` (or parsed from `CommandLine.arguments`).
    public static func extraArgs(argv: [String]? = nil) -> [String] {
        if let argv {
            return parseSplit(argv).extra
        }
        if let scope = StartupScope.current { return scope.extra }
        if let cached = lock.withLock({ published ?? lastParsed }) { return cached }
        // Preserve Swift's prelaunch convenience without using up the first
        // write. Embedders can still supply their own raw arguments later.
        #if os(WASI) && !RUNE_TOOLING
        return []
        #else
        return splitArguments(Array(CommandLine.arguments.dropFirst())).extra
        #endif
    }

    /// Whether the process (or supplied `argv`) asks for an offscreen/headless tooling run.
    public static func isHeadless(argv: [String]? = nil) -> Bool {
        if argv == nil, let scope = StartupScope.current { return scope.headless }
        #if os(WASI) && !RUNE_TOOLING
        return false
        #else
        let tokens = argv ?? Array(CommandLine.arguments.dropFirst())
        return ToolingArgs.parse(tokens).isHeadlessRequested
        #endif
    }

    /// Resets cached extra args (for unit tests).
    public static func resetForTesting() {
        lock.withLock {
            published = nil
            lastParsed = nil
        }
    }
}
