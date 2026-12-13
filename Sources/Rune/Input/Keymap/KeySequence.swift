// crates/rune/src/input/keymap/{bindings,sequence}.rs
import Foundation

public struct KeymapError: Error, Equatable, CustomStringConvertible, Sendable {
    public let description: String

    init(_ kind: String, _ input: String, _ detail: String) {
        description = "invalid key \(kind) \(String(reflecting: input)): \(detail)"
    }
}

/// A nonempty sequence of chords, in the order they must be pressed.
public struct KeySequence: Hashable, Sendable, CustomStringConvertible {
    public let chords: [Chord]
    public var count: Int { chords.count }
    public var isEmpty: Bool { chords.isEmpty }
    public var description: String { chords.map(\.canonicalString).joined(separator: " ") }
    public var typesCharacter: Bool { chords[0].typesCharacter }

    public init(_ chord: Chord) { self.chords = [chord] }

    public init(chords: [Chord]) throws {
        guard !chords.isEmpty else { throw KeymapError("sequence", "", "sequence must contain at least one chord") }
        self.chords = chords
    }

    /// For literal shortcuts in application code. Use `parse` for user preferences.
    public init(_ spec: String) {
        do { self = try Self.parse(spec) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public static func single(_ chord: Chord) -> Self { Self(chord) }

    public static func parse(_ spec: String) throws -> Self {
        let strokes = try ShortcutScanner(spec).strokes()
        guard !strokes.isEmpty else { throw KeymapError("sequence", spec, "empty sequence") }
        return try Self(chords: strokes.map { token in
            do { return try Chord.parse(token) }
            catch { throw KeymapError("sequence", spec, "invalid key chord: \(token)") }
        })
    }

    public func label(on platform: KeyPlatform = .current) -> String {
        chords.map { $0.label(on: platform) }.joined(separator: " ")
    }

    public func keycaps(on platform: KeyPlatform = .current) -> [String] {
        count == 1 ? chords[0].keycaps(on: platform) : chords.map { $0.label(on: platform) }
    }

    public func sameKeys(_ other: Self, on platform: KeyPlatform = .current) -> Bool {
        count == other.count && clashes(with: other, on: platform)
    }

    public func starts(with prefix: [Chord], on platform: KeyPlatform = .current) -> Bool {
        count >= prefix.count && zip(chords, prefix).allSatisfy { $0.sameKeys($1, on: platform) }
    }

    /// True for either an exact match or one sequence being a prefix of the other.
    public func clashes(with other: Self, on platform: KeyPlatform = .current) -> Bool {
        zip(chords, other.chords).allSatisfy { $0.sameKeys($1, on: platform) }
    }
}

/// Alternative shortcuts for one action. The first sequence supplies the menu label.
public struct KeyBindings: Hashable, Sendable, CustomStringConvertible, Sequence {
    public let sequences: [KeySequence]
    public var first: KeySequence? { sequences.first }
    public var count: Int { sequences.count }
    public var isEmpty: Bool { sequences.isEmpty }
    public var description: String { isEmpty ? "none" : sequences.map(\.description).joined(separator: ", ") }
    public func makeIterator() -> IndexingIterator<[KeySequence]> { sequences.makeIterator() }

    public init(sequences: [KeySequence] = []) { self.sequences = sequences }
    public init(_ sequence: KeySequence) { self.sequences = [sequence] }
    public init(_ chord: Chord) { self.init(KeySequence(chord)) }

    public init(_ spec: String) {
        do { self = try Self.parse(spec) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public static func parse(_ spec: String) throws -> Self { try parseAlternatives(spec) }

    public static func parseAlternatives(_ spec: String) throws -> Self {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "none" { return Self() }
        let parts = ShortcutScanner(trimmed).alternatives()
        return try Self(sequences: parts.map { part in
            guard !part.isEmpty else { throw KeymapError("bindings", spec, "empty alternative") }
            do { return try KeySequence.parse(part) }
            catch { throw KeymapError("bindings", spec, String(describing: error)) }
        })
    }

    public func label(on platform: KeyPlatform = .current) -> String { first?.label(on: platform) ?? "" }
    public func keycaps(on platform: KeyPlatform = .current) -> [String] { first?.keycaps(on: platform) ?? [] }

    public func clashes(with other: Self, on platform: KeyPlatform = .current) -> Bool {
        contains { a in other.contains { a.clashes(with: $0, on: platform) } }
    }
}

// A space after a modifier keeps its following '+' attached. After a key it
// starts another stroke. A comma immediately after a modifier '+' is a key,
// whereas the one after 'mod++' separates alternatives.
struct ShortcutScanner {
    private enum State { case ready, modifier, word, expectingKey }
    private let input: String

    init(_ input: String) { self.input = input }

    func alternatives() -> [String] {
        var parts: [String] = []
        var start = input.startIndex
        scan { index, _, _, separator in
            if separator {
                parts.append(input[start..<index].trimmingCharacters(in: .whitespacesAndNewlines))
                start = input.index(after: index)
            }
        }
        parts.append(input[start...].trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    func strokes() throws -> [String] {
        var result: [String] = []
        try scan { _, token, attach, separator in
            guard !separator else {
                throw KeymapError("sequence", input, "unexpected ',' (separate strokes with spaces, use 'comma' for a bare comma key, or KeyBindings.parseAlternatives for alternatives)")
            }
            if attach && !result.isEmpty { result[result.count - 1].append(contentsOf: token) }
            else { result.append(String(token)) }
        }
        return result
    }

    private func scan(_ emit: (String.Index, Substring, Bool, Bool) throws -> Void) rethrows {
        var state = State.ready
        var space = true
        var cursor = input.startIndex
        while cursor < input.endIndex {
            let start = cursor
            let c = input[cursor]
            input.formIndex(after: &cursor)
            if c.isWhitespace {
                if state == .word { state = .ready }
                space = true
                continue
            }
            if c == "+" {
                try emit(start, input[start..<cursor], state != .ready || !space, false)
                state = state == .modifier || state == .word ? .expectingKey : .ready
            } else if c == "," {
                try emit(start, input[start..<cursor], state == .expectingKey, state != .expectingKey)
                state = .ready
            } else {
                while cursor < input.endIndex {
                    let next = input[cursor]
                    if next.isWhitespace || next == "+" || next == "," { break }
                    input.formIndex(after: &cursor)
                }
                let word = input[start..<cursor]
                try emit(start, word, state == .expectingKey || !space, false)
                state = ChordTable.modifierNamed(String(word)) == nil ? .word : .modifier
            }
            space = false
        }
    }
}

extension Chord {
    public func has(_ modifier: ChordMod) -> Bool { chordModBits & modifier.bit != 0 }

    /// Whether this stroke starts ordinary text entry (Shift is allowed).
    public var typesCharacter: Bool {
        guard chordModBits & ~ChordBits.shift == 0, case .char(let ch) = chordKey else { return false }
        return !ch.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// Some terminals send a C0 control letter instead of the corresponding
/// alphabetic key. Only fold when the platform's Control key is active.
public func foldCtrlChar(_ event: KeyEvent, on platform: KeyPlatform = .current) -> Character? {
    let bit = platform == .mac ? ChordBits.ctrl : ChordBits.primary
    guard ChordBits.held(event.mods, platform: platform) & bit != 0,
          case .char(let c) = ChordTable.chordKey(from: event.key),
          let byte = c.asciiValue, (1...26).contains(byte) else { return nil }
    return Character(UnicodeScalar(byte + 0x60))
}
