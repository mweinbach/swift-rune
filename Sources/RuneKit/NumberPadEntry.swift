#if !RuneKitCoreOnly || RuneKitNumberPad
import Foundation
import Rune

/// Logical buttons shared by the visual keypad, keyboard adapter and input buffers.
public enum PadKey: Sendable, Hashable {
    case digit(UInt8), decimal, sign, backspace, clear, action

    public init?(digit: UInt8) {
        guard digit <= 9 else { return nil }
        self = .digit(digit)
    }

    public var asDigit: UInt8? {
        if case let .digit(value) = self, value <= 9 { return value }
        return nil
    }

    public var digitStr: String? { asDigit.map(String.init) }

    public var keySuffix: String {
        switch self {
        case .digit: digitStr ?? "digit"
        case .decimal: "decimal"
        case .sign: "sign"
        case .backspace: "backspace"
        case .clear: "clear"
        case .action: "action"
        }
    }

    public var letters: String? {
        switch self {
        case .digit(2): "ABC"
        case .digit(3): "DEF"
        case .digit(4): "GHI"
        case .digit(5): "JKL"
        case .digit(6): "MNO"
        case .digit(7): "PQRS"
        case .digit(8): "TUV"
        case .digit(9): "WXYZ"
        default: nil
        }
    }

    public var defaultLabel: String {
        switch self {
        case .digit: digitStr ?? "Digit"
        case .decimal: "Decimal point"
        case .sign: "Negative sign"
        case .backspace: "Delete"
        case .clear: "Clear"
        case .action: "Done"
        }
    }
}

public enum PadEntryOutcome<Value> {
    case changed(Value?), completed(Value), cleared, rejected, submitted, noop
}

extension PadEntryOutcome: Equatable where Value: Equatable {}
extension PadEntryOutcome: Sendable where Value: Sendable {}

public enum StringEditOutcome: Sendable, Equatable {
    case changed, completed, cleared, rejected, submitted, noop
}

public struct NumericEntryConfig: Sendable, Equatable {
    public var maxLen: Int?
    public var allowDecimal: Bool
    public var decimalSeparator: String
    public var leadingZeroOnDecimal: Bool
    public var allowNegative: Bool

    public init(
        maxLen: Int? = nil,
        allowDecimal: Bool = false,
        decimalSeparator: String = ".",
        leadingZeroOnDecimal: Bool = false,
        allowNegative: Bool = false
    ) {
        self.maxLen = maxLen
        self.allowDecimal = allowDecimal
        self.decimalSeparator = decimalSeparator
        self.leadingZeroOnDecimal = leadingZeroOnDecimal
        self.allowNegative = allowNegative
    }

    public var effectiveSeparator: String { decimalSeparator.isEmpty ? "." : decimalSeparator }
}

/// Edits a numeric string in place. Length limits count Unicode scalars, including
/// every scalar in the decimal separator. Backspace removes a separator as a unit.
@discardableResult
public func applyPadKeyToString(
    _ buffer: inout String, _ key: PadKey, _ config: NumericEntryConfig = .init()
) -> StringEditOutcome {
    switch key {
    case .digit:
        guard let digit = key.digitStr else { return .rejected }
        if let limit = config.maxLen {
            let count = buffer.unicodeScalars.count
            guard count < limit else { return .rejected }
            buffer += digit
            return count + 1 == limit ? .completed : .changed
        }
        buffer += digit
        return .changed
    case .decimal:
        let separator = config.effectiveSeparator
        guard config.allowDecimal, buffer.range(of: separator, options: .literal) == nil else { return .rejected }
        let zero = config.leadingZeroOnDecimal && (buffer.isEmpty || buffer == "-")
        var completed = false
        if let limit = config.maxLen {
            let next = buffer.unicodeScalars.count + separator.unicodeScalars.count + (zero ? 1 : 0)
            guard next <= limit else { return .rejected }
            completed = next == limit
        }
        if zero { buffer.append("0") }
        buffer += separator
        return completed ? .completed : .changed
    case .sign:
        guard config.allowNegative else { return .rejected }
        if buffer.unicodeScalars.first == "-" {
            buffer.unicodeScalars.removeFirst()
        } else {
            if let limit = config.maxLen, buffer.unicodeScalars.count >= limit { return .rejected }
            buffer.insert("-", at: buffer.startIndex)
        }
        return .changed
    case .backspace:
        guard !buffer.isEmpty else { return .noop }
        let separator = config.effectiveSeparator
        if config.allowDecimal, buffer.utf8.reversed().starts(with: separator.utf8.reversed()) {
            buffer.unicodeScalars.removeLast(separator.unicodeScalars.count)
        } else {
            buffer.unicodeScalars.removeLast()
        }
        return .changed
    case .clear:
        guard !buffer.isEmpty else { return .noop }
        buffer.removeAll()
        return .cleared
    case .action:
        return .submitted
    }
}

public func padKeyToKeyEvent(_ key: PadKey, decimalSeparator: String = ".") -> KeyEvent? {
    switch key {
    case .digit: key.digitStr.map { KeyEvent(key: .text($0)) }
    case .decimal: KeyEvent(key: .text(decimalSeparator.isEmpty ? "." : decimalSeparator))
    case .sign: KeyEvent(key: .text("-"))
    case .backspace: KeyEvent(key: .backspace)
    case .clear: nil
    case .action: KeyEvent(key: .enter)
    }
}

public func keyEventToPadKey(_ event: KeyEvent, decimalSeparator: String = ".") -> PadKey? {
    let mods = event.mods
    guard !mods.cmd && !mods.ctrl && !mods.alt && !mods.logo else { return nil }
    switch event.key {
    case .text(let value):
        if value.utf8.count == 1, let byte = value.utf8.first, (48...57).contains(byte) {
            return .digit(byte - 48)
        }
        if value.utf8.elementsEqual((decimalSeparator.isEmpty ? "." : decimalSeparator).utf8) { return .decimal }
        return value == "-" ? .sign : nil
    case .backspace: return .backspace
    case .delete, .escape: return .clear
    case .enter: return .action
    default: return nil
    }
}
#endif
