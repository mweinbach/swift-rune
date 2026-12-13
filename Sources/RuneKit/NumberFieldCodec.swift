import Foundation
import Rune

/// An editor keeps incomplete text visible while a valid draft publishes the
/// codec's exact canonical value, even if it has no Double representation.
public enum CodecDraft: Sendable, Equatable {
    case empty, intermediate, valid(String), invalid
}

public struct CodecCommitOutcome: Sendable, Equatable {
    /// A nil outer value means no notification. A nil inner value means cleared.
    public var changedText: String??
    public var committedText: String??
    public var approxValue: Double?

    public init(changedText: String??, committedText: String??, approxValue: Double?) {
        self.changedText = changedText
        self.committedText = committedText
        self.approxValue = approxValue
    }
}

/// Canonical text is the source of truth for codecs. Numeric projections are
/// optional and are used by accessibility and approximate value callbacks.
public protocol NumberFieldCodec {
    func parseDraft(_ text: String) -> CodecDraft
    func commit(_ text: String, previous: String?) -> String?
    func step(_ current: String?, steps: Int64) -> String?
    var allowsEmpty: Bool { get }
    var pageSteps: Int64 { get }
    func atMin(_ current: String?) -> Bool
    func atMax(_ current: String?) -> Bool
    func toDouble(_ text: String) -> Double?
    var numericRange: ClosedRange<Double>? { get }
    var numericStep: Double? { get }
    func fromDouble(_ value: Double) -> String?
}

public extension NumberFieldCodec {
    var allowsEmpty: Bool { true }
    var pageSteps: Int64 { 10 }
    func atMin(_ current: String?) -> Bool { false }
    func atMax(_ current: String?) -> Bool { false }
    func toDouble(_ text: String) -> Double? { nil }
    var numericRange: ClosedRange<Double>? { nil }
    var numericStep: Double? { nil }
    func fromDouble(_ value: Double) -> String? { nil }
}

internal func projectedNumber(_ codec: any NumberFieldCodec, _ text: String?) -> Double? {
    guard let text, let number = codec.toDouble(text), number.isFinite else { return nil }
    return numberNormalizeZero(number)
}

/// Codec text may carry non-numeric tokens. Its UTF-8 bytes also determine
/// caret and selection offsets, even for canonically equivalent Unicode.
func numberTextMatches(_ lhs: String?, _ rhs: String?) -> Bool {
    switch (lhs, rhs) {
    case (.none, .none): true
    case let (.some(a), .some(b)): a.utf8.elementsEqual(b.utf8)
    default: false
    }
}

internal func effectiveCodecText(_ codec: any NumberFieldCodec, _ state: NumberFieldState) -> String? {
    let text = state.edit.text
    if numberTextMatches(text, state.committedText ?? "") { return state.committedText }
    return codec.commit(text, previous: state.committedText)
}

@discardableResult
public func applyCodecInputChange(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState
) -> (text: String?, approxValue: Double?)? {
    var invalid = false
    var change: (String?, Double?)?
    switch codec.parseDraft(state.edit.text) {
    case .empty where codec.allowsEmpty:
        if state.committedText != nil { change = (nil, nil) }
        state.committedText = nil
        state.value = nil
    case .empty, .invalid: invalid = true
    case .intermediate: break
    case let .valid(canonical):
        let approx = projectedNumber(codec, canonical)
        state.value = approx
        if !numberTextMatches(state.committedText, canonical) {
            state.committedText = canonical
            change = (canonical, approx)
        }
    }
    stepNumberDraft(&state.draft, .edited(invalid: invalid))
    return change
}

private func acceptCodecValue(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState, _ text: String?
) -> CodecCommitOutcome {
    let changed: String?? = numberTextMatches(state.committedText, text) ? nil : .some(text)
    let approx = projectedNumber(codec, text)
    state.setCommittedText(text, approxValue: approx)
    return CodecCommitOutcome(changedText: changed, committedText: .some(text), approxValue: approx)
}

@discardableResult
public func commitCodec(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState, force: Bool
) -> CodecCommitOutcome {
    guard stepNumberDraft(&state.draft, .commitAsked(force: force)) != nil else {
        return CodecCommitOutcome(changedText: nil, committedText: nil, approxValue: state.value)
    }
    let next = codec.commit(state.edit.text, previous: state.committedText)
    return acceptCodecValue(codec, &state, next)
}

internal func cancelCodecDraft(_ state: inout NumberFieldState) -> Bool {
    guard state.draft != .synced else { return false }
    state.setCommittedText(state.committedText, approxValue: state.value)
    return true
}

@discardableResult
public func stepCodecBy(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState, delta: Int
) -> CodecCommitOutcome {
    let page = max(1, codec.pageSteps)
    let steps: Int64 = delta == 10 ? page : (delta == -10 ? -page : Int64(delta))
    let base = effectiveCodecText(codec, state)
    let next = codec.step(base, steps: steps) ?? base
    return acceptCodecValue(codec, &state, next)
}

@discardableResult
public func setCodecNumeric(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState, target: Double
) -> CodecCommitOutcome? {
    guard target.isFinite, let next = codec.fromDouble(target) else { return nil }
    return acceptCodecValue(codec, &state, next)
}

@discardableResult
public func applyCodecScrub(
    _ codec: any NumberFieldCodec, _ state: inout NumberFieldState, text: String?
) -> Double? {
    acceptCodecValue(codec, &state, text).approxValue
}

public func restoreCodecScrub(
    _ state: inout NumberFieldState, committedText: String?, approxValue: Double?
) {
    state.setCommittedText(committedText, approxValue: approxValue)
}

public extension NumberFieldState {
    static func fromText(_ text: String) -> Self {
        var state = Self()
        state.setCommittedText(text.isEmpty ? nil : text, approxValue: nil)
        return state
    }

    static func withCodec(_ text: String?, _ codec: any NumberFieldCodec) -> Self {
        var state = Self()
        state.setWithCodec(text, codec)
        return state
    }

    mutating func setCommittedText(_ text: String?, approxValue: Double?) {
        let display = text ?? ""
        if !numberTextMatches(edit.text, display) { edit.replaceText(display) }
        value = text != nil ? approxValue.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil } : nil
        committedText = text
        stepNumberDraft(&draft, .settled)
    }

    mutating func setWithCodec(_ text: String?, _ codec: any NumberFieldCodec) {
        let canonical = text.flatMap { codec.commit($0, previous: nil) }
        setCommittedText(canonical, approxValue: projectedNumber(codec, canonical))
    }
}

internal struct NumberSeparators: Sendable, Equatable {
    var primary: Character = "."
    var alternate: Character?

    static func sanitized(_ char: Character) -> Character {
        guard char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first else { return "." }
        switch scalar.value {
        case 0...32, 43, 45, 48...57, 127...160, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return "."
        default: return char
        }
    }

    mutating func setAlternate(_ char: Character) {
        let separator = Self.sanitized(char)
        alternate = separator == "." ? nil : separator
    }

    func ascii(_ text: String) -> String {
        if primary == "." && alternate == nil { return text }
        var output = String()
        output.reserveCapacity(text.utf8.count)
        let main = primary.unicodeScalars.first, alt = alternate?.unicodeScalars.first
        for scalar in text.unicodeScalars {
            output.unicodeScalars.append(scalar == main || scalar == alt ? "." : scalar)
        }
        return output
    }

    func display(_ text: String) -> String {
        primary == "." ? text : text.replacingOccurrences(of: ".", with: String(primary))
    }
}
