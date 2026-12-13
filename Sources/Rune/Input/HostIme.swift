/// Filters native IME notifications before they enter the input transaction.
/// Desktop backends can repeat the current state and send empty acknowledgments
/// on every redraw. These must leave pending key sequences and idle fields alone.
struct HostIme {
    private var platformEnabled = false
    var emptyPreedit = false
    var deadKeyReset = false

    mutating func shouldDispatch(
        _ event: ImeEvent, composing: Bool, hasHandler: Bool, hasReplacement: Bool = false
    ) -> Bool {
        switch event {
        case .preedit, .commit, .disabled: emptyPreedit = false
        case .enabled, .select: break
        }
        switch event {
        case .preedit(let text, _, _), .commit(let text):
            if text.isEmpty && !hasReplacement { return composing }
            platformEnabled = true
            return true
        case .select:
            platformEnabled = true
            return true
        case .enabled:
            defer { platformEnabled = true }
            return !platformEnabled && hasHandler
        case .disabled:
            defer { platformEnabled = false }
            return composing || (platformEnabled && hasHandler)
        }
    }
}

extension Runtime {
    // Idle desktop focus changes move the caret within a single OS input
    // context. Reinitializing that context would lose the active IME layout.
    // Mobile hosts also use this edge to update their native editor session.
    internal func requestFocusImeReset() {
        #if os(Android) || os(iOS)
        imeReset = true
        #else
        if hasActiveOrQueuedImeComposition() { imeReset = true }
        #endif
    }

    @discardableResult
    internal func dispatchLinuxPreedit(_ text: String, cursor: Range<Int>?, x11: Bool,
                                       at now: Double) -> Bool {
        if x11, text.isEmpty, cursor == 0..<0, !hasVisibleOrQueuedImeComposition() {
            // XIM emits a Start before any text. Wayland uses the identical
            // empty range for normal idle acknowledgements.
            inputMachines.hostIme.emptyPreedit = true
            return false
        }
        return dispatchImeEvent(.preedit(text, cursorUTF8: cursor, clauses: []), at: now)
    }
}

extension ImeEvent {
    var shellEvent: Ime {
        switch self {
        case .preedit(let str, let cursorUTF8, let clauses):
            return .preedit(ImePreedit(text: str, cursorUTF8: cursorUTF8, clauses: clauses))
        case .commit(let str):
            return .commit(str)
        case .select(let range):
            return .select(range)
        case .enabled:
            return .enabled
        case .disabled:
            return .disabled
        }
    }
}

/// AppKit can synchronously insert, unmark, or replace marked text while
/// handling the mouse press. The click must not duplicate an insertion.
struct MacOSMarkedPress {
    enum Action: Equatable { case none, clear, commit, clearAndCommit }
    private enum Phase { case idle, active, committed }
    private var phase = Phase.idle
    var handling: Bool { phase != .idle }

    mutating func begin(marked: Bool) -> Bool {
        guard !handling && marked else { return false }
        phase = .active
        return true
    }

    mutating func inserted() {
        if handling { phase = .committed }
    }

    mutating func cancel() { phase = .idle }

    mutating func finish(marked: Bool, fallback: String) -> Action {
        defer { phase = .idle }
        guard handling else { return .none }
        let commit = phase != .committed && !fallback.isEmpty &&
            !fallback.unicodeScalars.contains { $0.properties.generalCategory == .control }
        if marked { return commit ? .clearAndCommit : .clear }
        return commit ? .commit : .none
    }
}
