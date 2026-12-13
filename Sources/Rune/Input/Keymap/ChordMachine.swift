// crates/rune/src/input/keymap/machine.rs

/// Keep all layout and fallback information needed when replaying a prefix.
public struct BufferedKey: Equatable, Sendable {
    public var event: KeyEvent
    public var physicalKey: PhysicalKeyCode?
    public var keyBase: Character?
    public var keyModifierState: KeyModifierState
    public var keyFallback: KeyFallback?
    public var chord: Chord

    public init(
        _ event: KeyEvent, physicalKey: PhysicalKeyCode? = nil, keyBase: Character? = nil,
        keyModifierState: KeyModifierState = KeyModifierState(), keyFallback: KeyFallback? = nil, chord: Chord
    ) {
        self.event = event
        self.physicalKey = physicalKey
        self.keyBase = keyBase
        self.keyModifierState = keyModifierState
        self.keyFallback = keyFallback
        self.chord = chord
    }

    public var stroke: StrokeRef {
        StrokeRef(event, keyBase: keyBase, physicalKey: physicalKey, keyModifierState: keyModifierState)
    }
}

/// A chord must stay within the focus, key layer, modal and context it started in.
public struct PendingScope: Equatable, Sendable {
    public var focusGeneration: UInt64
    public var focusPath: String?
    public var layerPath: String?
    public var modalTop: String?
    public var context: KeyContext

    public init(
        focusGeneration: UInt64 = 0, focusPath: String? = nil, layerPath: String? = nil,
        modalTop: String? = nil, context: KeyContext = KeyContext()
    ) {
        self.focusGeneration = focusGeneration
        self.focusPath = focusPath
        self.layerPath = layerPath
        self.modalTop = modalTop
        self.context = context
    }
}

public enum ChordState: Equatable, Sendable {
    case idle
    case pending(attempt: AttemptToken, due: Double, keys: [BufferedKey], exactLengths: [Int], scope: PendingScope)
}

public enum ChordEvent: Equatable, Sendable {
    case buffer(key: BufferedKey, hasExactMatch: Bool, scope: PendingScope, now: Double, timeoutSeconds: Double)
    case pop(now: Double, timeoutSeconds: Double)
    case completed
    case cancel
    case mismatch(scopeMatches: Bool)
    case due(attempt: AttemptToken, now: Double, scopeMatches: Bool)
}

public enum ChordEffect: Equatable, Sendable {
    case wakeAt(Double)
    case flush(keys: [BufferedKey], exactLength: Int?)
    case pendingChanged
}

/// Pure prefix reducer. Every edit issues a fresh attempt token, so a stale
/// wake cannot flush the keys of a later attempt, even with equal deadlines.
public struct ChordMachine: Equatable, Sendable {
    public static let maxPendingStrokes = 64
    public private(set) var state = ChordState.idle
    private var seq = Seq()

    public init() {}

    public var isPending: Bool { pendingAttempt != nil }
    public var pendingLength: Int { pendingKeys.count }
    public var pendingChords: [Chord] { pendingKeys.map(\.chord) }
    public var pendingSequence: KeySequence? { isPending ? try? KeySequence(chords: pendingChords) : nil }

    public var pendingKeys: [BufferedKey] {
        guard case .pending(_, _, let keys, _, _) = state else { return [] }
        return keys
    }

    public var pendingDeadline: Double? {
        guard case .pending(_, let due, _, _, _) = state, due.isFinite else { return nil }
        return due
    }

    public var pendingAttempt: AttemptToken? {
        guard case .pending(let attempt, _, _, _, _) = state else { return nil }
        return attempt
    }

    public var pendingScope: PendingScope? {
        guard case .pending(_, _, _, _, let scope) = state else { return nil }
        return scope
    }

    private var exactLengths: [Int] {
        guard case .pending(_, _, _, let lengths, _) = state else { return [] }
        return lengths
    }

    public var pendingLastExactLength: Int? { exactLengths.last }

    @discardableResult
    public mutating func step(_ event: ChordEvent) -> Effects<ChordEffect> {
        switch event {
        case let .buffer(key, exact, scope, now, timeout):
            guard pendingLength < Self.maxPendingStrokes else { return finish(flush: false) }
            var keys = pendingKeys
            var lengths = exactLengths
            state = .idle
            keys.append(key)
            if exact { lengths.append(keys.count) }
            return arm(keys, lengths, scope, now, timeout)
        case let .pop(now, timeout):
            guard let scope = pendingScope else { return .none }
            var keys = pendingKeys
            var lengths = exactLengths
            state = .idle
            keys.removeLast()
            if keys.isEmpty { return .one(.pendingChanged) }
            while let last = lengths.last, last > keys.count { lengths.removeLast() }
            return arm(keys, lengths, scope, now, timeout)
        case .completed, .cancel:
            return finish(flush: false)
        case .mismatch(let matches):
            return finish(flush: matches)
        case let .due(attempt, now, matches):
            guard pendingAttempt == attempt, let due = pendingDeadline, now >= due else { return .none }
            return finish(flush: matches)
        }
    }

    private mutating func finish(flush: Bool) -> Effects<ChordEffect> {
        guard isPending else { return .none }
        defer { state = .idle }
        if flush { return .two(.flush(keys: pendingKeys, exactLength: pendingLastExactLength), .pendingChanged) }
        return .one(.pendingChanged)
    }

    private mutating func arm(
        _ keys: [BufferedKey], _ lengths: [Int], _ scope: PendingScope, _ now: Double, _ timeout: Double
    ) -> Effects<ChordEffect> {
        let due: Double
        if timeout == .infinity {
            due = .infinity
        } else {
            let duration = timeout.isFinite && timeout > 0 ? timeout : Keymap.defaultChordTimeoutSeconds
            let sum = (now.isFinite ? now : 0) + duration
            due = sum.isFinite ? sum : .greatestFiniteMagnitude
        }
        state = .pending(attempt: seq.nextAttempt(), due: due, keys: keys, exactLengths: lengths, scope: scope)
        return due.isFinite ? .two(.wakeAt(due), .pendingChanged) : .one(.pendingChanged)
    }
}
