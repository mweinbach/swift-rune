import Foundation

/// A native window owns its script for its entire lifetime. Even after the
/// last step, a system cursor leaving the window must not undo a scripted hover.
final class WindowScriptPlayback {
    struct Turn: Equatable {
        var lines: [String] = []
        var ran = false
    }

    private var clock: WindowScriptScheduler
    private var pointer = ScriptPointer(resizeFrom: .zero)
    private var replaying = false
    @MainActor private static var claimedFirst = false

    static func nowNs() -> UInt64 {
        UInt64(RuneExecutionContext.hostUptime * 1_000_000_000)
    }

    @MainActor
    static func open(_ args: ToolingArgs, key: String) throws -> WindowScriptPlayback? {
        guard let path = args.windowScriptPath,
              args.windowName.map({ TextUTF8Key.equalBytes($0, key) }) ?? !claimedFirst else { return nil }
        let events: [ScriptStep]
        do {
            events = try HeadlessRunner.readWindowScript(from: path)
        } catch {
            throw ToolingError.invalidArgument("\(path): \(error.localizedDescription)")
        }
        if args.windowName == nil { claimedFirst = true }
        let script = WindowScriptPlayback(events: events, createdNs: nowNs())
        RuneStandardIO.output("rune-script-window \(key)\n")
        return script
    }

    init(events: [ScriptStep], createdNs: UInt64) {
        clock = WindowScriptScheduler(events: events, createdNs: createdNs)
    }

    /// Start on the first successful draw. Future draws must not move the origin.
    @discardableResult
    func start(at now: UInt64 = WindowScriptPlayback.nowNs()) -> Bool {
        guard !clock.stopped, clock.startNs == nil else { return false }
        clock.start(at: now)
        return true
    }

    /// The unticked host clock also drives sleeping AppKit and Win32 loops.
    var nextDeadline: Double? {
        guard !replaying, !clock.stopped, !clock.doneReported else { return nil }
        if let start = clock.startNs, clock.nextIndex == clock.events.count {
            return Double(start) / 1_000_000_000
        }
        return clock.nextAtNs().map { Double($0) / 1_000_000_000 }
    }

    /// A nil delay lets the host sleep indefinitely. Round up to avoid spinning
    /// on sub-millisecond waits. An empty script owes one completion notice.
    func delayMilliseconds(at now: UInt64 = WindowScriptPlayback.nowNs()) -> Int32? {
        guard !replaying, !clock.stopped, !clock.doneReported else { return nil }
        if clock.startNs != nil, clock.nextIndex == clock.events.count { return 0 }
        guard let deadline = clock.nextAtNs() else { return nil }
        guard deadline > now else { return 0 }
        return Int32(clamping: (deadline - now - 1) / 1_000_000 + 1)
    }

    func pump<State>(in runtime: Runtime<State>, reports: FrameReports<State>?) -> Bool {
        let turn = replay(at: Self.nowNs(), in: runtime, reports: reports)
        if !turn.lines.isEmpty {
            RuneStandardIO.output(turn.lines.joined(separator: "\n") + "\n")
        }
        return turn.ran
    }

    func replay<State>(
        at now: UInt64, in runtime: Runtime<State>, reports: FrameReports<State>? = nil
    ) -> Turn {
        guard delayMilliseconds(at: now) == 0 else { return Turn() }
        replaying = true
        defer { replaying = false }
        let origin = clock.startNs ?? clock.createdNs
        let elapsed = Double(max(now, origin) - origin) / 1_000_000_000
        let time = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), elapsed)
        guard clock.startNs != nil else {
            clock.stop()
            return Turn(lines: ["rune-script-error 0 \(time) no frame was drawn within 10 s: the script never started"])
        }

        var turn = Turn()
        for step in clock.takeDue(at: now) {
            switch step.action {
            case .mark(let name):
                turn.lines.append("rune-mark \(name) \(Self.seconds(step.t)) \(time)")
                continue
            case .awaitKey:
                continue
            default:
                break
            }
            let stamp = step.action.stampsInputTime ? clock.eventAtNs(step).map { Double($0) / 1_000_000_000 } : nil
            do {
                try InputTime.withArrival(stamp) {
                    let point = try pointer.point(in: runtime, step)
                    if let kind = step.action.unsupportedInWindow {
                        throw ToolingError.invalidArgument("a window does not replay \(kind)")
                    }
                    reports?.note(step.action, focused: runtime.windowFocused)
                    pointer.input(in: runtime, step, at: point, scale: runtime.pixelScale, scriptTime: step.t)
                }
                turn.ran = true
            } catch {
                var reason = error.localizedDescription
                if case ToolingError.invalidArgument(let message) = error { reason = message }
                if reason.hasPrefix("script: ") { reason.removeFirst("script: ".count) }
                turn.lines.append("rune-script-error \(Self.seconds(step.t)) \(time) \(reason)")
                clock.stop()
                break
            }
        }
        if clock.takeDone() {
            turn.lines.append("rune-script-done \(Self.seconds(clock.events.last?.t ?? 0)) \(time)")
        }
        return turn
    }

    private static func seconds(_ t: Double) -> String {
        let s = String(t)
        if s.hasSuffix(".0") { return String(s.dropLast(2)) }
        if s.contains("e"), let value = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) {
            return value.description
        }
        return s
    }
}

extension ScriptStep.Action {
    /// Same input scope as the corresponding OS event. In particular a loss
    /// of keyboard focus and an accessibility preference change have no stamp.
    var stampsInputTime: Bool {
        switch self {
        case .move, .pointerLeave, .pointerMotion, .down, .up, .keyDown, .keyRepeat, .keyUp,
             .physicalKey, .paste, .ime, .scroll, .wheel, .magnify, .rotate, .smartMagnify,
             .fling, .dragFiles, .dropFiles, .dragFilesLeave:
            return true
        case .physical(let event):
            return event != .focusLost
        default:
            return false
        }
    }

    /// Pool operations cannot be delivered as input to a single OS window.
    fileprivate var unsupportedInWindow: String? {
        switch self {
        case .reopen: return "Reopen"
        case .power(let event): return "Power(\(event))"
        case .clipboardChange: return "ClipboardChange"
        case .closeRequest: return "CloseRequest"
        case .quitRequest: return "QuitRequest(None)"
        case .quitRequestWithReason(let reason): return "QuitRequest(Some(\(reason == .user ? "User" : "SessionEnd")))"
        case .openUrl(let url): return "OpenUrl(\(String(reflecting: url)))"
        case .share: return "Share"
        case .openFiles(let urls): return "OpenFiles(\(urls.map(\.path)))"
        case .service(let message, let input): return "Service { message: \(String(reflecting: message)), input: \(input) }"
        case .menu(let item): return "Menu(\(String(reflecting: item)))"
        case .popupPick(let item): return "PopupMenu(\(item.map { "Some(\(String(reflecting: $0)))" } ?? "None"))"
        case .fileDialogAnswer(let path): return "FileDialog(\(path.map { "Some(\(String(reflecting: $0.path)))" } ?? "None"))"
        case .fileDialogFiles(let urls): return "FileDialogFiles(\(urls.map(\.path)))"
        case .userPresence(let result): return "UserPresence(\(result))"
        case .shortcut(let chord): return "Shortcut(\(chord))"
        case .selectWindow(let name): return "SelectWindow(\(String(reflecting: name)))"
        case .resize(let size): return "Resize(\(size.x), \(size.y))"
        case .resizeDelta(let dw, let dh): return "Resize(\(dw), \(dh))"
        case .move, .pointerLeave, .pointerMotion, .down, .up, .keyDown, .keyRepeat, .keyUp, .physical, .physicalKey,
             .paste, .ime, .scroll, .wheel, .magnify, .rotate, .smartMagnify, .fling, .windowFocus, .focusKey,
             .prefer, .textScale, .dragFiles, .dropFiles, .dragFilesLeave, .mark, .awaitKey:
            return nil
        }
    }
}

extension ToolingArgs {
    /// Keep the system font fallback deterministic for captures and scripted runs.
    var allowsAsyncSystemFallbacks: Bool {
        scriptArg == nil && windowScriptPath == nil && tracePath == nil && frameCount == nil
    }
}

#if os(macOS)
/// A script can be the only active source of work. Wake independently of
/// the display link even for a hidden window awaiting its first drawable.
@MainActor
final class MacWindowScript {
    private let script: WindowScriptPlayback
    private let deadline = InspectionWakeDeadline()
    private let replay: @MainActor (WindowScriptPlayback) -> Void

    init(_ script: WindowScriptPlayback, replay: @escaping @MainActor (WindowScriptPlayback) -> Void) {
        self.script = script
        self.replay = replay
        schedule()
    }

    func drewFrame() {
        if script.start() { schedule() }
    }

    private func schedule() {
        deadline.schedule(script.nextDeadline) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                replay(script)
                schedule()
            }
        }
    }
}
#endif
