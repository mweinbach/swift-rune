// SPDX-License-Identifier: MIT
import Foundation

/// One DOM text proxy serves either the focused Rune field or the app's
/// drawn IME cursor. A noneditable field blocks a cursor below it.
internal enum WebImeTarget: Equatable {
    case none, field, appCursor

    static func classify(
        hasFocusedInput: Bool,
        editable: Bool,
        hasImeArea: Bool,
        secure: Bool
    ) -> Self {
        if editable { return .field }
        if !hasFocusedInput && hasImeArea && !secure { return .appCursor }
        return .none
    }

    static func parse(
        phase: String?, text: String? = nil, start: Int? = nil, end: Int? = nil
    ) -> Ime? {
        switch phase {
        case "enabled": return .enabled
        case "disabled": return .disabled
        case "preedit":
            guard let text, !text.isEmpty else { return .preedit(.init(text: "")) }
            func byte(_ offset: Int?) -> Int? {
                let units = text.utf16
                guard let offset, offset >= 0, offset <= text.utf8.count,
                      let unit = units.index(units.startIndex, offsetBy: offset, limitedBy: units.endIndex),
                      let scalar = unit.samePosition(in: text.unicodeScalars) else { return nil }
                return text.utf8.distance(from: text.startIndex, to: scalar)
            }
            let range: Range<Int>
            if let a = byte(start), let b = byte(end) {
                range = min(a, b)..<max(a, b)
            } else {
                let count = text.utf8.count
                range = count..<count
            }
            return .preedit(.init(text: text, cursorUTF8: range))
        case "commit":
            guard let text, !text.isEmpty else { return nil }
            return .commit(text)
        default: return nil
        }
    }

    func accepts(_ ime: Ime, composing: Bool) -> Bool {
        switch ime {
        case .enabled: return self == .appCursor
        case .disabled: return true
        case .preedit(let value): return self == .appCursor || (composing && value.text.isEmpty)
        case .commit: return self == .appCursor || composing
        case .select, .cancel, .deleteSurrounding: return false
        }
    }
}

/// A malformed browser range still carries a valid preedit. Fall back to
/// its end for noninteger offsets, missing ends, and split UTF-16 scalars.
internal struct WebImeOffset: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Int.self)
    }
}

extension Runtime {
    internal var webImeTarget: WebImeTarget {
        .classify(hasFocusedInput: hasFocusedTextInput, editable: isEditableTextFieldFocused(),
                  hasImeArea: imeCursorArea != nil, secure: hasSecureFocus)
    }

    @discardableResult
    internal func webIme(phase: String?, text: String?, start: Int?, end: Int?, at now: Double) -> Bool {
        guard let event = WebImeTarget.parse(phase: phase, text: text, start: start, end: end),
              webImeTarget.accepts(event, composing: inputMachines.appIme.isComposing) else { return false }
        _ = ime(event, at: now)
        return true
    }
}
