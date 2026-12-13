import Foundation

/// UIKit reads back its mutations synchronously, including edits that Rune has
/// not yet painted. The local document uses UTF-8 internally like TextEdit.
/// The exposed offsets are UTF-16, relative to the current surrounding text.
struct IOSTextDocument {
    enum Kind { case field, secure, app }
    enum Edit: Equatable {
        case key(Key)
        case ime(ImeEvent)
        case finish

        static let cancel = Self.ime(.preedit("", cursorUTF8: nil, clauses: []))
    }

    let kind: Kind
    var singleLine: Bool
    private(set) var text = ""
    private(set) var baseStart = 0
    private(set) var selection = 0..<0
    private(set) var marked: Range<Int>?
    private var secureNonempty = false

    init(kind: Kind, singleLine: Bool, surrounding: ImeText? = nil,
         preedit: ImePreedit? = nil, secureNonempty: Bool = false) {
        self.kind = kind
        self.singleLine = singleLine
        if kind == .field, preedit != nil {
            _ = reconcile(surrounding: surrounding, preedit: nil, secureNonempty: false)
        }
        _ = reconcile(surrounding: surrounding, preedit: preedit, secureNonempty: secureNonempty)
    }

    var length: Int { text.utf16.count }
    var hasText: Bool {
        switch kind {
        case .field: !text.isEmpty
        case .secure: secureNonempty
        case .app: true
        }
    }

    var selectedUTF16: Range<Int> { utf16Range(selection) }
    var markedUTF16: Range<Int>? { marked.map(utf16Range) }

    private func utf16Range(_ bytes: Range<Int>) -> Range<Int> {
        let lo = ImeUTF16Bridge.utf16Offset(in: text, fromUTF8Offset: bytes.lowerBound)
        let hi = ImeUTF16Bridge.utf16Offset(in: text, fromUTF8Offset: bytes.upperBound)
        return lo..<hi
    }

    /// Round outwards if UIKit supplied half of a surrogate pair, including
    /// a collapsed selection between its two code units.
    private static func bytes(_ utf16: Range<Int>, in text: String) -> Range<Int> {
        let lo = ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: utf16.lowerBound)
        let hi = ImeUTF16Bridge.utf8OffsetCeiling(in: text, fromUTF16Offset: utf16.upperBound)
        return lo..<hi
    }

    func fieldByte(_ utf16: Int, ceiling: Bool = false) -> Int? {
        guard kind == .field else { return nil }
        return baseStart + (ceiling
            ? ImeUTF16Bridge.utf8OffsetCeiling(in: text, fromUTF16Offset: utf16)
            : ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: utf16))
    }

    func offset(of fieldByte: Int, clamped: Bool = false) -> Int? {
        guard kind == .field else { return nil }
        if fieldByte < baseStart { return clamped ? 0 : nil }
        let local = fieldByte - baseStart
        if local > text.utf8.count { return clamped ? length : nil }
        return ImeUTF16Bridge.utf16Offset(in: text, fromUTF8Offset: local)
    }

    func position(from: Int, delta: Int) -> Int? {
        let end = length
        guard (0...end).contains(from), delta >= -from, delta <= end - from else { return nil }
        return from + delta
    }

    private func indices(_ bytes: Range<Int>) -> Range<String.Index> {
        let start = text.utf8.index(text.utf8.startIndex, offsetBy: bytes.lowerBound)
        return start..<text.utf8.index(start, offsetBy: bytes.count)
    }

    private func slice(_ bytes: Range<Int>) -> String {
        String(text.unicodeScalars[indices(bytes)])
    }

    func substring(_ utf16: Range<Int>) -> String {
        slice(Self.bytes(utf16, in: text))
    }

    /// A scalar cursor can land inside a composed character, so using the
    /// Character view to modify the string would move the replacement edges.
    private mutating func splice(_ range: Range<Int>, with value: String) {
        let bounds = indices(range)
        text.unicodeScalars.replaceSubrange(bounds, with: value.unicodeScalars)
        let end = range.lowerBound + value.utf8.count
        selection = end..<end
    }

    private func selectionEdit(_ bytes: Range<Int>) -> Edit {
        .ime(.select((baseStart + bytes.lowerBound)..<(baseStart + bytes.upperBound)))
    }

    private func preeditEdit(_ mark: Range<Int>) -> Edit {
        let lo = selection.lowerBound - mark.lowerBound
        return .ime(.preedit(slice(mark), cursorUTF8: lo..<(lo + selection.count), clauses: []))
    }

    mutating func insert(_ string: String) -> [Edit] {
        if string.isEmpty {
            guard let mark = marked else { return [] }
            splice(mark, with: "")
            marked = nil
            return [.cancel]
        }
        if let mark = marked {
            marked = nil
            splice(mark, with: kind == .app ? "" : string)
            return [.ime(.commit(string))]
        }
        let newline = string == "\n" || string == "\r"
        if newline && (singleLine || kind == .app) { return [.key(.enter)] }
        if string == "\t" && kind != .secure { return [.key(.tab)] }
        let value = newline ? "\n" : string
        if kind == .field { splice(selection, with: value) }
        if kind == .secure { secureNonempty = true }
        return [.key(.text(value))]
    }

    mutating func deleteBackward() -> [Edit] {
        guard let mark = marked else {
            if kind == .field {
                let end = selection.upperBound
                let start = selection.isEmpty ? prevBackspace(in: text, before: end) : selection.lowerBound
                splice(start..<end, with: "")
            }
            return [.key(.backspace)]
        }

        let erase: Range<Int>
        if !selection.isEmpty, selection.lowerBound >= mark.lowerBound, selection.upperBound <= mark.upperBound {
            erase = selection
        } else if selection.lowerBound > mark.lowerBound, selection.lowerBound <= mark.upperBound {
            erase = max(mark.lowerBound, prevBackspace(in: text, before: selection.lowerBound))..<selection.lowerBound
        } else {
            marked = nil
            let start = kind == .field ? prevBackspace(in: text, before: mark.lowerBound) : mark.lowerBound
            splice(start..<mark.upperBound, with: "")
            return [.cancel, .key(.backspace)]
        }
        splice(erase, with: "")
        let remaining = mark.lowerBound..<(mark.upperBound - erase.count)
        marked = remaining.isEmpty ? nil : remaining
        return remaining.isEmpty ? [.cancel] : [preeditEdit(remaining)]
    }

    mutating func setMarked(_ value: String, selectionUTF16: NSRange) -> [Edit] {
        guard kind != .secure else { return [] }
        let replace = marked ?? (kind == .app ? 0..<text.utf8.count : selection)
        splice(replace, with: value)
        guard !value.isEmpty else {
            marked = nil
            return [.cancel]
        }
        let start = replace.lowerBound
        marked = start..<(start + value.utf8.count)
        let count = value.utf16.count
        let lo = min(count, max(0, selectionUTF16.location))
        let hi = lo + min(count - lo, max(0, selectionUTF16.length))
        let range = Self.bytes(lo..<hi, in: value)
        selection = (start + range.lowerBound)..<(start + range.upperBound)
        return [.ime(.preedit(value, cursorUTF8: range, clauses: []))]
    }

    mutating func unmark() -> [Edit] {
        guard let mark = marked else { return [] }
        if kind == .app { text = "" }
        let end = kind == .app ? 0 : mark.upperBound
        selection = end..<end
        marked = nil
        return [.finish]
    }

    mutating func replace(_ utf16: Range<Int>, with value: String) -> [Edit] {
        switch kind {
        case .secure:
            if value.isEmpty { return utf16.isEmpty ? [] : [.key(.backspace)] }
            return insert(value)
        case .app:
            return insert(value)
        case .field:
            let range = Self.bytes(utf16, in: text)
            if marked == range { return insert(value) }
            var edits = unmark()
            if range.isEmpty && value.isEmpty { return edits }
            if !range.isEmpty || selection != range { edits.append(selectionEdit(range)) }
            splice(range, with: value)
            if value.isEmpty { edits.append(.key(.backspace)) }
            else if range.isEmpty { edits.append(.key(.text(value))) }
            else { edits.append(.ime(.commit(value))) }
            return edits
        }
    }

    mutating func select(_ utf16: Range<Int>) -> [Edit] {
        guard kind == .field else { return [] }
        let next = Self.bytes(utf16, in: text)
        guard next != selection else { return [] }
        if let mark = marked, next.lowerBound >= mark.lowerBound, next.upperBound <= mark.upperBound {
            selection = next
            return [preeditEdit(mark)]
        }
        var edits = unmark()
        selection = next
        edits.append(selectionEdit(next))
        return edits
    }

    private static func clamp(_ range: Range<Int>, in value: String) -> Range<Int> {
        let bytes = value.utf8
        func floor(_ byte: Int) -> Int {
            var offset = max(0, min(byte, bytes.count))
            while offset > 0, offset < bytes.count,
                  bytes[bytes.index(bytes.startIndex, offsetBy: offset)] & 0xc0 == 0x80 {
                offset -= 1
            }
            return offset
        }
        return floor(range.lowerBound)..<floor(range.upperBound)
    }

    /// Only report externally visible changes. Swift String equality folds
    /// canonically equivalent spellings whose UTF-16 positions can differ.
    mutating func reconcile(surrounding: ImeText?, preedit: ImePreedit?, secureNonempty: Bool) -> Bool {
        if kind == .secure {
            self.secureNonempty = secureNonempty
            return false
        }
        if let preedit, !preedit.text.isEmpty {
            let count = preedit.text.utf8.count
            let cursor = Self.clamp(preedit.cursorUTF8 ?? count..<count, in: preedit.text)
            let range = marked ?? selection
            let start = range.lowerBound
            let next = (start + cursor.lowerBound)..<(start + cursor.upperBound)
            if marked != nil, selection == next, slice(range).utf8.elementsEqual(preedit.text.utf8) {
                return false
            }
            splice(range, with: preedit.text)
            marked = start..<(start + count)
            selection = next
            return true
        }
        if kind == .app {
            guard marked != nil else { return false }
            _ = unmark()
            return true
        }
        guard let surrounding else { return false }
        let next = Self.clamp(surrounding.selectionUTF8, in: surrounding.text)
        let start = max(0, min(Int.max - surrounding.text.utf8.count, surrounding.startUTF8))
        if baseStart == start, selection == next, marked == nil, text.utf8.elementsEqual(surrounding.text.utf8) {
            return false
        }
        baseStart = start
        text = surrounding.text
        selection = next
        marked = nil
        return true
    }
}
