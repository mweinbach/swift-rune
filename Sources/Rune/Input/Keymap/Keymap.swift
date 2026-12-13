// crates/rune/src/input/keymap.rs

/// Typed IDs share the same action namespace as commands loaded from preferences.
public protocol Action {
    static var id: String { get }
}

/// Where a binding can be handled within this window.
public enum ActionScope: Hashable, Sendable {
    /// Dispatch up the focus chain, stopping at an active modal or key layer.
    case focusLocal
    /// Try the outer window ancestors only if local actions, handlers,
    /// navigation and editing all decline the key.
    case windowFallback
}

public struct KeyBinding: Hashable, Sendable {
    public let sequence: KeySequence
    /// A nil action explicitly unbinds a lower-precedence shortcut.
    public let action: String?
    public private(set) var predicate: KeyPredicate?
    public private(set) var targetPlatform: KeyPlatform?
    public private(set) var priorityValue: Int32 = 0
    public private(set) var actionScope: ActionScope = .focusLocal
    fileprivate var alternativeRank = 0

    public init(_ sequence: KeySequence, action: String?) {
        self.sequence = sequence
        self.action = action
    }

    public static func unbind(_ sequence: KeySequence) -> Self { Self(sequence, action: nil) }

    public func when(_ predicate: KeyPredicate) -> Self {
        var copy = self
        copy.predicate = predicate
        return copy
    }

    public func when(_ expression: String) throws -> Self { try when(KeyPredicate.parse(expression)) }

    public func platform(_ platform: KeyPlatform) -> Self {
        var copy = self
        copy.targetPlatform = platform
        return copy
    }

    public func priority(_ value: Int32) -> Self {
        var copy = self
        copy.priorityValue = value
        return copy
    }

    public func scope(_ scope: ActionScope) -> Self {
        var copy = self
        copy.actionScope = scope
        return copy
    }

    fileprivate func participates(in scope: ActionScope) -> Bool {
        // A normal explicit unbind also masks the window shortcut.
        actionScope == scope || (scope == .windowFallback && action == nil)
    }

    func active(on platform: KeyPlatform) -> Bool { targetPlatform == nil || targetPlatform == platform }
}

public struct StrokeRef: Equatable, Sendable {
    public var event: KeyEvent
    public var keyBase: Character?
    public var physicalKey: PhysicalKeyCode?
    public var keyModifierState: KeyModifierState
    public var keyPlatform: KeyPlatform?

    public init(
        _ event: KeyEvent, keyBase: Character? = nil, physicalKey: PhysicalKeyCode? = nil,
        keyModifierState: KeyModifierState = KeyModifierState(), keyPlatform: KeyPlatform? = nil
    ) {
        self.event = event
        self.keyBase = keyBase
        self.physicalKey = physicalKey
        self.keyModifierState = keyModifierState
        self.keyPlatform = keyPlatform
    }

    public init(_ event: KeyEvent, tx: Tx) {
        self.init(event, keyBase: tx.keyBase(), physicalKey: tx.physicalKey(),
                  keyModifierState: tx.keyModifierState(), keyPlatform: tx.keyPlatform())
    }

    public func matches(_ chord: Chord, on platform: KeyPlatform) -> Bool {
        chord.matches(event, base: keyBase, physical: physicalKey, keyModifierState: keyModifierState, on: platform)
    }
}

public struct StrokeMatch: Equatable, Sendable {
    /// Ordered candidates. An explicit unbind (nil) stops fallthrough.
    public var exact: [String?] = []
    public var hasLongerPrefix = false
    public var lastChord: Chord?

    public init() {}
}

/// Declarative shortcuts in registration order. A more local, more specific
/// predicate wins at equal priority. Equally specific bindings are tried newest first.
public struct Keymap: Equatable, Sendable {
    public static let defaultChordTimeoutSeconds: Double = 1
    public private(set) var bindings: [KeyBinding] = []
    public private(set) var timeout: Duration = .seconds(1)
    private(set) var targetPlatform: KeyPlatform?

    public init() {}
    public var count: Int { bindings.count }
    public var isEmpty: Bool { bindings.isEmpty }
    public var effectivePlatform: KeyPlatform { targetPlatform ?? .current }
    var timeoutSeconds: Double {
        let parts = timeout.components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }

    public func platform(_ platform: KeyPlatform) -> Self {
        var copy = self
        copy.targetPlatform = platform
        return copy
    }

    public func chordTimeout(_ timeout: Duration) -> Self {
        var copy = self
        copy.setChordTimeout(timeout)
        return copy
    }

    public mutating func setChordTimeout(_ timeout: Duration) {
        self.timeout = timeout > .zero ? timeout : .seconds(1)
    }

    public func bind(_ sequence: String, when condition: String? = nil, _ action: String) -> Self {
        do { return try tryBind(sequence, when: condition, action) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public func bind<A: Action>(_ sequence: String, when condition: String? = nil, _ action: A.Type) -> Self {
        bind(sequence, when: condition, A.id)
    }

    public func tryBind(_ sequence: String, when condition: String? = nil, _ action: String) throws -> Self {
        var binding = try KeyBinding(KeySequence.parse(sequence), action: action)
        if let condition { binding = try binding.when(condition) }
        return withBinding(binding)
    }

    public func bindAlternatives(_ spec: String, when condition: String? = nil, _ action: String) -> Self {
        do { return try tryBindAlternatives(spec, when: condition, action) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public func tryBindAlternatives(_ spec: String, when condition: String? = nil, _ action: String) throws -> Self {
        let parsed = try KeyBindings.parse(spec)
        let predicate = try condition.map(KeyPredicate.parse)
        var copy = self
        copy.appendAlternatives(parsed, action: action) { entry in
            predicate.map(entry.when) ?? entry
        }
        return copy
    }

    public func unbind(_ sequence: String, when condition: String? = nil) -> Self {
        var binding = KeyBinding.unbind(KeySequence(sequence))
        if let condition { binding = binding.when(KeyPredicate(condition)) }
        return withBinding(binding)
    }

    public func withBinding(_ binding: KeyBinding) -> Self {
        var copy = self
        copy.push(binding)
        return copy
    }

    public mutating func push(_ binding: KeyBinding) { bindings.append(binding) }

    public mutating func extendBindings<S: Sequence>(_ entries: S) where S.Element == KeyBinding {
        bindings.append(contentsOf: entries)
    }

    public mutating func pushAlternatives(_ alternatives: KeyBindings, action: String) {
        appendAlternatives(alternatives, action: action) { $0 }
    }

    private mutating func appendAlternatives(
        _ alternatives: KeyBindings, action: String, configure: (KeyBinding) -> KeyBinding
    ) {
        for (rank, sequence) in alternatives.enumerated() {
            var entry = configure(KeyBinding(sequence, action: action))
            entry.alternativeRank = rank
            bindings.append(entry)
        }
    }

    public func bindings(for action: String) -> [KeyBinding] { bindings.filter { $0.action == action } }

    public var hasWindowFallback: Bool { bindings.contains { $0.actionScope == .windowFallback } }

    /// Editing shortcuts preserves the first applicable binding's context,
    /// platform, priority and scope. Passing empty alternatives clears the action.
    public mutating func replaceActionBindings(_ action: String, with alternatives: KeyBindings) {
        let candidates = bindings(for: action)
        let template = candidates.first { $0.active(on: effectivePlatform) } ?? candidates.first
        replaceActionBindings(action, with: alternatives) { entry in
            guard let template else { return entry }
            var value = entry.priority(template.priorityValue).scope(template.actionScope)
            if let predicate = template.predicate { value = value.when(predicate) }
            if let platform = template.targetPlatform { value = value.platform(platform) }
            return value
        }
    }

    public mutating func replaceActionBindings(
        _ action: String, with alternatives: KeyBindings, configure: (KeyBinding) -> KeyBinding
    ) {
        bindings.removeAll { $0.action == action }
        appendAlternatives(alternatives, action: action, configure: configure)
    }

    struct Candidate {
        let index: Int
        let binding: KeyBinding
        let depth: Int

        init(_ index: Int, _ binding: KeyBinding, _ chain: [KeyContext]) {
            self.index = index
            self.binding = binding
            self.depth = binding.predicate?.deepestSetterDepth(chain) ?? -1
        }

        private var specificity: Int { binding.predicate?.specificity ?? -1 }

        func precedes(_ other: Candidate) -> Bool {
            (binding.priorityValue, depth, specificity, index)
                > (other.binding.priorityValue, other.depth, other.specificity, other.index)
        }

        // For the label only, prefer the first sequence in the newest
        // alternative group, even though later entries win during dispatch.
        func labelPrecedes(_ other: Candidate) -> Bool {
            let rank = binding.alternativeRank
            let otherRank = other.binding.alternativeRank
            return (binding.priorityValue, depth, specificity, max(0, index - rank), -rank)
                > (other.binding.priorityValue, other.depth, other.specificity, max(0, other.index - otherRank), -otherRank)
        }

        func shadowed(by candidates: [Candidate], on platform: KeyPlatform, unbindOnly: Bool) -> Bool {
            candidates.contains { other in
                (unbindOnly ? other.binding.action == nil : other.binding.action != binding.action)
                    && other.precedes(self) && other.binding.sequence.sameKeys(binding.sequence, on: platform)
            }
        }
    }

    func activeCandidates(
        on platform: KeyPlatform, in context: KeyContext, chain: [KeyContext],
        scope: ActionScope? = nil, matching filter: (KeySequence) -> Bool = { _ in true }
    ) -> [Candidate] {
        var active: [Candidate] = []
        for (index, binding) in bindings.enumerated() {
            if let scope, !binding.participates(in: scope) { continue }
            if binding.active(on: platform), filter(binding.sequence), binding.predicate?.matches(context) != false {
                active.append(Candidate(index, binding, chain))
            }
        }
        return active
    }

    public func shortcutLabel(
        _ action: String, context: KeyContext = KeyContext(), rootToLeaf: [KeyContext]? = nil,
        on fallbackPlatform: KeyPlatform = .current
    ) -> String? {
        let platform = targetPlatform ?? fallbackPlatform
        let active = activeCandidates(on: platform, in: context, chain: rootToLeaf ?? [context])
        var best: Candidate?
        for item in active where item.binding.action == action {
            if !item.shadowed(by: active, on: platform, unbindOnly: false),
               best.map(item.labelPrecedes) ?? true { best = item }
        }
        return best?.binding.sequence.label(on: platform)
    }

    public func matchStrokes(
        _ strokes: [StrokeRef], resolved: KeyContext = KeyContext(), rootToLeaf: [KeyContext]? = nil,
        suppressFirst: (Chord) -> Bool = { _ in false }
    ) -> StrokeMatch {
        matchStrokes(strokes, resolved: resolved, rootToLeaf: rootToLeaf, scope: nil, suppressFirst: suppressFirst)
    }

    func matchStrokes(
        _ strokes: [StrokeRef], resolved: KeyContext, rootToLeaf: [KeyContext]?, scope: ActionScope?,
        suppressFirst: (Chord) -> Bool = { _ in false }
    ) -> StrokeMatch {
        var result = StrokeMatch()
        let n = strokes.count
        guard n > 0, !bindings.isEmpty else { return result }
        let platform = targetPlatform ?? strokes.last(where: { $0.keyPlatform != nil })?.keyPlatform ?? .current
        let active = activeCandidates(on: platform, in: resolved, chain: rootToLeaf ?? [resolved], scope: scope) { sequence in
            guard sequence.count >= n, n != 1 || !suppressFirst(sequence.chords[0]) else { return false }
            return zip(strokes, sequence.chords).allSatisfy { $0.matches($1, on: platform) }
        }.sorted { $0.precedes($1) }
        for candidate in active {
            let binding = candidate.binding
            if binding.sequence.count == n {
                result.exact.append(binding.action)
                if result.lastChord == nil { result.lastChord = binding.sequence.chords[n - 1] }
            } else if !result.hasLongerPrefix, binding.action != nil,
                      !candidate.shadowed(by: active, on: platform, unbindOnly: true) {
                result.hasLongerPrefix = true
                result.lastChord = binding.sequence.chords[n - 1]
            }
        }
        return result
    }
}
