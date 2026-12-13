/// Length accounting used by an editor's insertion budget.
public enum LengthUnit: Sendable, Hashable {
    /// Unicode scalar count. Several scalars can belong to the same grapheme.
    case chars
    /// UTF-16 code units, matching HTML maxlength.
    case utf16

    public func measure<S: StringProtocol>(_ text: S) -> Int {
        switch self {
        case .chars: text.unicodeScalars.count
        case .utf16: text.utf16.count
        }
    }

    public func charLen(_ scalar: Unicode.Scalar) -> Int {
        self == .utf16 && scalar.value > 0xFFFF ? 2 : 1
    }
}

public enum BudgetScope: Sendable, Hashable {
    case allEdits
    case userInputOnly
}

public struct InputBudget: Sendable, Hashable {
    public let max: Int
    public let unit: LengthUnit
    public let scope: BudgetScope

    public init(max: Int, unit: LengthUnit = .chars, scope: BudgetScope = .allEdits) {
        self.max = Swift.max(0, max)
        self.unit = unit
        self.scope = scope
    }

    public static func chars(_ max: Int) -> Self { Self(max: max) }
    public static func utf16(_ max: Int) -> Self { Self(max: max, unit: .utf16) }
    public static func utf16User(_ max: Int) -> Self { Self(max: max, unit: .utf16, scope: .userInputOnly) }
    public func withUnit(_ unit: LengthUnit) -> Self { Self(max: max, unit: unit, scope: scope) }
    public func withScope(_ scope: BudgetScope) -> Self { Self(max: max, unit: unit, scope: scope) }
    public func userInputOnly() -> Self { withScope(.userInputOnly) }
    public func measure<S: StringProtocol>(_ text: S) -> Int { unit.measure(text) }

    /// Stop at a grapheme boundary even when counting smaller units.
    func prefix(_ value: String, room: Int) -> String {
        guard room > 0, !value.isEmpty else { return "" }
        if value.utf8.count <= room || measure(value) <= room { return value }
        var remaining = room
        var index = value.startIndex
        while index < value.endIndex {
            let end = value.index(after: index)
            let count = measure(value[index..<end])
            if count > remaining { break }
            remaining -= count
            index = end
        }
        return String(value[..<index])
    }
}

extension TextEdit {
    public mutating func setInputBudget(_ value: InputBudget?) { inputBudget = value }

    public func withInputBudget(_ value: InputBudget) -> Self {
        var copy = self
        copy.inputBudget = value
        return copy
    }

    public mutating func setReturnInsertsNewline(_ value: Bool) { returnInsertsNewline = value }

    public func withReturnInsertsNewline(_ value: Bool = true) -> Self {
        var copy = self
        copy.returnInsertsNewline = value
        return copy
    }

    func activeBudget(userInput: Bool) -> InputBudget? {
        guard let inputBudget, userInput || inputBudget.scope == .allEdits else { return nil }
        return inputBudget
    }

    func fit(replacing range: Range<Int>, with value: String, userInput: Bool = true) -> String {
        guard !value.isEmpty, let budget = activeBudget(userInput: userInput) else { return value }
        return fit(budget, replacing: range, with: value)
    }

    func fit(_ budget: InputBudget, replacing range: Range<Int>, with value: String) -> String {
        let bytes = text.utf8
        let lo = min(bytes.count, max(0, range.lowerBound))
        let hi = min(bytes.count, max(lo, range.upperBound))
        if lo + (bytes.count - hi) + value.utf8.count <= budget.max { return value }
        let start = bytes.index(bytes.startIndex, offsetBy: lo)
        let end = bytes.index(bytes.startIndex, offsetBy: hi)
        let kept = budget.measure(text[..<start]) + budget.measure(text[end...])
        return budget.prefix(value, room: max(0, budget.max - kept))
    }

    /// Share the available room in document order, reserving the removed ranges
    /// before insertion. Preserve an unfilled selection whenever it still fits.
    func fitMulti(
        _ edits: inout [(primary: Bool, range: (Int, Int), text: String)],
        budget: InputBudget
    ) -> [Bool]? {
        var apply = Array(repeating: true, count: edits.count)
        let hasInsert = edits.contains { !$0.text.isEmpty }
        guard hasInsert else { return apply }
        let bytes = text.utf8
        func units(_ a: Int, _ b: Int) -> Int {
            let lo = bytes.index(bytes.startIndex, offsetBy: a)
            let hi = bytes.index(lo, offsetBy: b - a)
            return budget.measure(text[lo..<hi])
        }
        var previous = 0
        var kept = 0
        var hasDeletion = false
        for (_, (a, b), value) in edits {
            kept += units(previous, a)
            if value.isEmpty && a != b { hasDeletion = true }
            previous = b
        }
        kept += units(previous, bytes.count)
        var remaining = max(0, budget.max - kept)
        var inserted = false
        var empty: [Int] = []
        for i in edits.indices where !edits[i].text.isEmpty {
            let fitted = budget.prefix(edits[i].text, room: remaining)
            edits[i].text = fitted
            if fitted.isEmpty {
                empty.append(i)
            } else {
                remaining -= budget.measure(fitted)
                inserted = true
            }
        }
        guard inserted || hasDeletion else { return nil }
        for i in empty {
            let (a, b) = edits[i].range
            let length = units(a, b)
            if !inserted || length <= remaining {
                if inserted { remaining -= length }
                apply[i] = false
            }
        }
        return apply
    }
}
