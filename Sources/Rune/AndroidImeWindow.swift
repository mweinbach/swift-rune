import Foundation

// MARK: - Android InputConnection Multiline Window & UTF-16 Planning (`platform/android/ime_window.rs`)

/// UTF-16 selection and composing-region offsets in the active text window, matching
/// `InputMethodManager.updateSelection(view, selStart, selEnd, candidatesStart, candidatesEnd)`.
/// `composingStart` and `composingEnd` are `-1` when no composition is open.
public struct AndroidImeSelectionState: Sendable, Equatable, Hashable {
    public var selStart: Int32
    public var selEnd: Int32
    public var composingStart: Int32
    public var composingEnd: Int32

    public init(selStart: Int32, selEnd: Int32, composingStart: Int32, composingEnd: Int32) {
        self.selStart = selStart
        self.selEnd = selEnd
        self.composingStart = composingStart
        self.composingEnd = composingEnd
    }

    public func toArray() -> [Int32] {
        [selStart, selEnd, composingStart, composingEnd]
    }
}

/// Post-frame synchronization instructions emitted by `AndroidImeWindow.syncAfterFrame`.
public struct AndroidImeWindowSync: Sendable, Equatable {
    /// True when the text window's byte origin (`ImeText.startUTF8`) moved while IME stayed
    /// enabled (the caret moved near the edge of its 4 KiB context), so Android
    /// must call `InputMethodManager.restartInput(view)` to reset its UTF-16 offset origin.
    public var restartInput: Bool
    /// Updated selection/composing offsets to deliver via `InputMethodManager.updateSelection`.
    /// `nil` when unchanged or when `restartInput` is already firing on the same frame.
    public var updateSelection: AndroidImeSelectionState?

    public static let none = AndroidImeWindowSync(restartInput: false, updateSelection: nil)

    public init(restartInput: Bool = false, updateSelection: AndroidImeSelectionState? = nil) {
        self.restartInput = restartInput
        self.updateSelection = updateSelection
    }
}

/// One `InputConnection` edit request routed through `AndroidImeWindow`.
public enum AndroidImeEdit: Sendable, Equatable {
    case commitText(String)
    case setComposingText(text: String, newCursorPosition: Int32)
    case finishComposingText
    case setComposingRegion(start: Int32, end: Int32)
    case setSelection(start: Int32, end: Int32)
    case deleteSurrounding(before: Int32, after: Int32, inCodePoints: Bool)
}

/// Surrogate-pair-safe UTF-16 <-> UTF-8 helpers matching `platform/android/ime_window.rs`.
public enum AndroidImeUtf16 {
    /// Total UTF-16 code units in `s`.
    public static func utf16Length(_ s: String) -> Int {
        s.utf16.count
    }

    /// Clamps `byte` to a valid Unicode scalar boundary in `s` (rounding down).
    public static func clampScalarBoundary(_ s: String, byte: Int) -> Int {
        let utf8 = s.utf8
        var b = min(max(byte, 0), utf8.count)
        while b > 0 {
            let idx = utf8.index(utf8.startIndex, offsetBy: b)
            if idx.samePosition(in: s.unicodeScalars) != nil {
                return b
            }
            b -= 1
        }
        return 0
    }

    /// Converts a UTF-8 byte offset in `s` (clamped and floored to a scalar boundary) into its
    /// UTF-16 code-unit offset.
    public static func byteToUtf16(_ s: String, byte: Int) -> Int {
        let clamped = clampScalarBoundary(s, byte: byte)
        let utf8Idx = s.utf8.index(s.utf8.startIndex, offsetBy: clamped)
        guard let u16Idx = utf8Idx.samePosition(in: s.utf16) else {
            return s.utf16.count
        }
        return s.utf16.distance(from: s.utf16.startIndex, to: u16Idx)
    }

    /// Converts a UTF-16 code-unit offset into a UTF-8 byte offset in `s`, rounding DOWN to the
    /// start of any supplementary character whose surrogate pair would be split.
    public static func utf16ToByteFloor(_ s: String, utf16: Int) -> Int {
        guard utf16 > 0 else { return 0 }
        var acc = 0
        var bytePos = 0
        for scalar in s.unicodeScalars {
            let len16 = scalar.utf16.count
            if acc + len16 > utf16 {
                return bytePos
            }
            acc += len16
            bytePos += scalar.utf8.count
        }
        return s.utf8.count
    }

    /// Converts a UTF-16 code-unit offset into a UTF-8 byte offset in `s`, rounding UP to the
    /// end of any supplementary character whose surrogate pair would be split.
    public static func utf16ToByteCeil(_ s: String, utf16: Int) -> Int {
        guard utf16 > 0 else { return 0 }
        var acc = 0
        var bytePos = 0
        for scalar in s.unicodeScalars {
            if acc >= utf16 {
                return bytePos
            }
            acc += scalar.utf16.count
            bytePos += scalar.utf8.count
        }
        return s.utf8.count
    }

    fileprivate static func stepBackScalars(_ s: String, from: Int, count: Int) -> (pos: Int, consumed: Int) {
        let clamped = clampScalarBoundary(s, byte: from)
        guard count > 0, clamped > 0 else { return (clamped, 0) }
        let prefixEnd = s.utf8.index(s.utf8.startIndex, offsetBy: clamped)
        let scalars = s.unicodeScalars
        var idx = prefixEnd.samePosition(in: scalars) ?? scalars.endIndex
        var consumed = 0
        while consumed < count && idx > scalars.startIndex {
            idx = scalars.index(before: idx)
            consumed += 1
        }
        let pos = s.utf8.distance(from: s.utf8.startIndex, to: idx.samePosition(in: s.utf8) ?? s.utf8.startIndex)
        return (pos, consumed)
    }

    fileprivate static func stepForwardScalars(_ s: String, from: Int, count: Int) -> (pos: Int, consumed: Int) {
        let clamped = clampScalarBoundary(s, byte: from)
        guard count > 0, clamped < s.utf8.count else { return (clamped, 0) }
        let startIdx = s.utf8.index(s.utf8.startIndex, offsetBy: clamped)
        let scalars = s.unicodeScalars
        var idx = startIdx.samePosition(in: scalars) ?? scalars.endIndex
        var consumed = 0
        while consumed < count && idx < scalars.endIndex {
            idx = scalars.index(after: idx)
            consumed += 1
        }
        let pos = s.utf8.distance(from: s.utf8.startIndex, to: idx.samePosition(in: s.utf8) ?? s.utf8.endIndex)
        return (pos, consumed)
    }

    fileprivate static func sliceUTF8(_ s: String, _ range: Range<Int>) -> String {
        let lo = clampScalarBoundary(s, byte: range.lowerBound)
        let hi = max(lo, clampScalarBoundary(s, byte: range.upperBound))
        let start = s.utf8.index(s.utf8.startIndex, offsetBy: lo)
        let end = s.utf8.index(s.utf8.startIndex, offsetBy: hi)
        return String(s[start..<end])
    }

    fileprivate static func replaceUTF8(_ s: inout String, range: Range<Int>, with replacement: String) {
        let lo = clampScalarBoundary(s, byte: range.lowerBound)
        let hi = max(lo, clampScalarBoundary(s, byte: range.upperBound))
        let start = s.utf8.index(s.utf8.startIndex, offsetBy: lo)
        let end = s.utf8.index(s.utf8.startIndex, offsetBy: hi)
        s.unicodeScalars.replaceSubrange(start..<end, with: replacement.unicodeScalars)
    }

    fileprivate static func toInt32(_ offset: Int) -> Int32 {
        Int32(clamping: offset)
    }

    fileprivate static func normalizeUtf16Bounds(_ s: String, start: Int32, end: Int32) -> (Int, Int) {
        let total = utf16Length(s)
        let a = min(max(Int(start), 0), total)
        let b = min(max(Int(end), 0), total)
        return a <= b ? (a, b) : (b, a)
    }
}

/// Host-side Android IME multiline window state machine (`crates/rune/src/platform/android/ime_window.rs`).
///
/// Tracks the focused field's 4 KiB UTF-8 window around the selection, keeps its origin
/// stable across newlines, preserves the pre-composition window while a composition is open, applies
/// optimistic shadow updates across synchronous `InputConnection` batch edits, and re-anchors to
/// `Runtime` after every drawn frame.
public struct AndroidImeWindow: Sendable, Equatable {
    private struct ActiveComposition: Sendable, Equatable {
        var text: String
        var cursorStart: Int
        var cursorEnd: Int
    }

    private enum Phase: Sendable, Equatable {
        case inactive
        case committed(ImeText)
        case composing(base: ImeText, comp: ActiveComposition)
    }

    private struct VisibleWindow {
        var text: String
        var selection: Range<Int>
        var composing: Range<Int>?
    }

    private var phase: Phase = .inactive
    private var lastReported: AndroidImeSelectionState?

    public init() {}

    /// Clears all cached window and selection state (on blur, pause, or destroy).
    public mutating func clear() {
        phase = .inactive
        lastReported = nil
    }

    /// Byte offset of the committed window in the complete model.
    public var origin: Int? {
        switch phase {
        case .inactive: nil
        case .committed(let base), .composing(let base, _): base.startUTF8
        }
    }

    public var isActive: Bool {
        if case .inactive = phase { return false }
        return true
    }

    public var isComposing: Bool {
        if case .composing = phase { return true }
        return false
    }

    private func visible() -> VisibleWindow? {
        switch phase {
        case .inactive:
            return nil
        case .committed(let base):
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            return VisibleWindow(text: base.text, selection: a..<b, composing: nil)
        case .composing(let base, let comp):
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            var text = base.text
            AndroidImeUtf16.replaceUTF8(&text, range: a..<b, with: comp.text)
            let compEnd = a + comp.text.utf8.count
            let curA = AndroidImeUtf16.clampScalarBoundary(comp.text, byte: comp.cursorStart)
            let curB = max(curA, AndroidImeUtf16.clampScalarBoundary(comp.text, byte: comp.cursorEnd))
            return VisibleWindow(
                text: text,
                selection: (a + curA)..<(a + curB),
                composing: a..<compEnd
            )
        }
    }

    /// Full visible text of the active text window (including any open preedit), or `nil`
    /// when no readable text field is focused.
    public func windowText() -> String? {
        visible()?.text
    }

    /// Up to `maxUtf16` UTF-16 code units before the selection start, never splitting a
    /// surrogate pair. Returns `nil` if `maxUtf16 < 0` or the window is inactive.
    public func textBeforeCursor(_ maxUtf16: Int32) -> String? {
        guard maxUtf16 >= 0, let v = visible() else { return nil }
        let n = Int(maxUtf16)
        if n == 0 || v.selection.lowerBound == 0 {
            return ""
        }
        let selU16 = AndroidImeUtf16.byteToUtf16(v.text, byte: v.selection.lowerBound)
        let targetU16 = max(0, selU16 - n)
        let start = min(AndroidImeUtf16.utf16ToByteCeil(v.text, utf16: targetU16), v.selection.lowerBound)
        return AndroidImeUtf16.sliceUTF8(v.text, start..<v.selection.lowerBound)
    }

    /// Up to `maxUtf16` UTF-16 code units after the selection end, never splitting a surrogate
    /// pair. Returns `nil` if `maxUtf16 < 0` or the window is inactive.
    public func textAfterCursor(_ maxUtf16: Int32) -> String? {
        guard maxUtf16 >= 0, let v = visible() else { return nil }
        let n = Int(maxUtf16)
        if n == 0 || v.selection.upperBound >= v.text.utf8.count {
            return ""
        }
        let selEndU16 = AndroidImeUtf16.byteToUtf16(v.text, byte: v.selection.upperBound)
        let targetU16 = selEndU16 + n
        let end = max(AndroidImeUtf16.utf16ToByteFloor(v.text, utf16: targetU16), v.selection.upperBound)
        return AndroidImeUtf16.sliceUTF8(v.text, v.selection.upperBound..<end)
    }

    /// Currently selected text, or `nil` when the caret is collapsed or the window is inactive.
    public func selectedText() -> String? {
        guard let v = visible(), !v.selection.isEmpty else { return nil }
        return AndroidImeUtf16.sliceUTF8(v.text, v.selection)
    }

    /// Current UTF-16 selection and composing-region offsets in the active text window, or
    /// `nil` when inactive.
    public func selectionState() -> AndroidImeSelectionState? {
        guard let v = visible() else { return nil }
        let selStart = AndroidImeUtf16.toInt32(AndroidImeUtf16.byteToUtf16(v.text, byte: v.selection.lowerBound))
        let selEnd = AndroidImeUtf16.toInt32(AndroidImeUtf16.byteToUtf16(v.text, byte: v.selection.upperBound))
        let composingStart: Int32
        let composingEnd: Int32
        if let comp = v.composing {
            composingStart = AndroidImeUtf16.toInt32(AndroidImeUtf16.byteToUtf16(v.text, byte: comp.lowerBound))
            composingEnd = AndroidImeUtf16.toInt32(AndroidImeUtf16.byteToUtf16(v.text, byte: comp.upperBound))
        } else {
            composingStart = -1
            composingEnd = -1
        }
        return AndroidImeSelectionState(
            selStart: selStart,
            selEnd: selEnd,
            composingStart: composingStart,
            composingEnd: composingEnd
        )
    }

    /// Reconciles the cached window with `Runtime` after a frame completes.
    @discardableResult
    public mutating func syncAfterFrame(
        imeAllowed: Bool,
        imeText: ImeText?,
        preedit: (text: String, cursor: Range<Int>?)?,
        hostRestarted: Bool
    ) -> AndroidImeWindowSync {
        guard imeAllowed else {
            clear()
            return .none
        }

        let prevStart = origin
        let originChanged: Bool
        if let next = imeText {
            originChanged = prevStart.map { $0 != next.startUTF8 } ?? false
            phase = .committed(next)
        } else if let pre = preedit {
            let curStart: Int
            let curEnd: Int
            if let r = pre.cursor {
                curStart = AndroidImeUtf16.clampScalarBoundary(pre.text, byte: r.lowerBound)
                curEnd = max(curStart, AndroidImeUtf16.clampScalarBoundary(pre.text, byte: r.upperBound))
            } else {
                curStart = pre.text.utf8.count
                curEnd = curStart
            }
            let comp = ActiveComposition(text: pre.text, cursorStart: curStart, cursorEnd: curEnd)
            let base: ImeText
            switch phase {
            case .committed(let b), .composing(let b, _):
                base = b
            case .inactive:
                base = ImeText(startUTF8: 0, text: "", selectionUTF8: 0..<0)
            }
            phase = .composing(base: base, comp: comp)
            originChanged = false
        } else {
            clear()
            return .none
        }

        guard let sel = selectionState() else {
            lastReported = nil
            return .none
        }

        if hostRestarted || originChanged {
            lastReported = sel
            return AndroidImeWindowSync(restartInput: originChanged, updateSelection: nil)
        }

        if lastReported != sel {
            lastReported = sel
            return AndroidImeWindowSync(restartInput: false, updateSelection: sel)
        }
        return .none
    }

    private mutating func foldComposingIntoCommitted() -> (wasComposing: Bool, visibleSel: Range<Int>, afterFinishCaret: Int)? {
        switch phase {
        case .inactive:
            return nil
        case .committed(let base):
            let sel = base.selectionUTF8
            return (false, sel, sel.upperBound)
        case .composing(var base, let comp):
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            let curA = AndroidImeUtf16.clampScalarBoundary(comp.text, byte: comp.cursorStart)
            let curB = max(curA, AndroidImeUtf16.clampScalarBoundary(comp.text, byte: comp.cursorEnd))
            AndroidImeUtf16.replaceUTF8(&base.text, range: a..<b, with: comp.text)
            let afterFinishCaret = a + comp.text.utf8.count
            let visibleSel = (a + curA)..<(a + curB)
            base.selectionUTF8 = visibleSel
            phase = .committed(base)
            return (true, visibleSel, afterFinishCaret)
        }
    }

    /// Translates one Android `InputConnection` edit into ordered `AndroidTextInputAction`s while
    /// keeping the optimistic text window in sync for subsequent queries in the same batch.
    public mutating func applyEdit(_ edit: AndroidImeEdit) -> [AndroidTextInputAction] {
        switch edit {
        case .commitText(let text):
            return editCommitText(text)
        case .setComposingText(let text, let newCursorPosition):
            return editSetComposingText(text: text, newCursorPosition: newCursorPosition)
        case .finishComposingText:
            return editFinishComposingText()
        case .setComposingRegion(let start, let end):
            return editSetComposingRegion(startUtf16: start, endUtf16: end)
        case .setSelection(let start, let end):
            return editSetSelection(startUtf16: start, endUtf16: end)
        case .deleteSurrounding(let before, let after, let inCodePoints):
            return editDeleteSurrounding(beforeRaw: before, afterRaw: after, inCodePoints: inCodePoints)
        }
    }

    private mutating func clearOrDeleteEmpty(_ base: inout ImeText, a: Int, b: Int) -> [AndroidTextInputAction] {
        if a < b {
            AndroidImeUtf16.replaceUTF8(&base.text, range: a..<b, with: "")
            base.selectionUTF8 = a..<a
            phase = .committed(base)
            return [.keyDown(event: AndroidMappedKeyEvent(runeKey: .backspace), repeat: false)]
        } else {
            base.selectionUTF8 = a..<a
            phase = .committed(base)
            return [.ime(.preedit("", cursorUTF8: nil, clauses: []))]
        }
    }

    private mutating func editCommitText(_ text: String) -> [AndroidTextInputAction] {
        switch phase {
        case .inactive:
            return [.ime(AndroidInput.commitTextEvent(text: text))]
        case .committed(var base), .composing(var base, _):
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            if text.isEmpty {
                return clearOrDeleteEmpty(&base, a: a, b: b)
            }
            AndroidImeUtf16.replaceUTF8(&base.text, range: a..<b, with: text)
            let end = a + text.utf8.count
            base.selectionUTF8 = end..<end
            phase = .committed(base)
            return [.ime(AndroidInput.commitTextEvent(text: text))]
        }
    }

    private mutating func editSetComposingText(text: String, newCursorPosition: Int32) -> [AndroidTextInputAction] {
        switch phase {
        case .inactive:
            return [.ime(AndroidInput.composingTextEvent(text: text, newCursorPosition: newCursorPosition))]
        case .committed(var base), .composing(var base, _):
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            if text.isEmpty {
                return clearOrDeleteEmpty(&base, a: a, b: b)
            }
            let pos = newCursorPosition <= 0 ? 0 : text.utf8.count
            let comp = ActiveComposition(text: text, cursorStart: pos, cursorEnd: pos)
            phase = .composing(base: base, comp: comp)
            return [.ime(AndroidInput.composingTextEvent(text: text, newCursorPosition: newCursorPosition))]
        }
    }

    private mutating func editFinishComposingText() -> [AndroidTextInputAction] {
        if case .composing(var base, let comp) = phase {
            let a = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
            let b = max(a, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))
            AndroidImeUtf16.replaceUTF8(&base.text, range: a..<b, with: comp.text)
            let end = a + comp.text.utf8.count
            base.selectionUTF8 = end..<end
            phase = .committed(base)
        }
        return [.finishCompositionFromIme]
    }

    private mutating func editSetComposingRegion(startUtf16: Int32, endUtf16: Int32) -> [AndroidTextInputAction] {
        guard let folded = foldComposingIntoCommitted() else { return [] }
        var actions: [AndroidTextInputAction] = []
        if folded.wasComposing {
            actions.append(.finishCompositionFromIme)
        }
        guard case .committed(var base) = phase else { return actions }

        let (lo, hi) = AndroidImeUtf16.normalizeUtf16Bounds(base.text, start: startUtf16, end: endUtf16)
        if lo == hi {
            phase = .committed(base)
            return actions
        }
        let bStart = AndroidImeUtf16.utf16ToByteFloor(base.text, utf16: lo)
        let bEnd = AndroidImeUtf16.utf16ToByteCeil(base.text, utf16: hi)
        if bStart >= bEnd {
            phase = .committed(base)
            return actions
        }

        let caretInRegion = min(max(folded.visibleSel.upperBound, bStart), bEnd) - bStart
        let regionText = AndroidImeUtf16.sliceUTF8(base.text, bStart..<bEnd)
        let fieldRange = (base.startUTF8 + bStart)..<(base.startUTF8 + bEnd)

        actions.append(.ime(.select(fieldRange)))
        actions.append(.ime(.preedit(regionText, cursorUTF8: caretInRegion..<caretInRegion, clauses: [])))

        base.selectionUTF8 = bStart..<bEnd
        phase = .composing(
            base: base,
            comp: ActiveComposition(text: regionText, cursorStart: caretInRegion, cursorEnd: caretInRegion)
        )
        return actions
    }

    private mutating func editSetSelection(startUtf16: Int32, endUtf16: Int32) -> [AndroidTextInputAction] {
        guard let folded = foldComposingIntoCommitted() else { return [] }
        var actions: [AndroidTextInputAction] = []
        if folded.wasComposing {
            actions.append(.finishCompositionFromIme)
        }
        guard case .committed(var base) = phase else { return actions }

        let (lo, hi) = AndroidImeUtf16.normalizeUtf16Bounds(base.text, start: startUtf16, end: endUtf16)
        let bStart = AndroidImeUtf16.utf16ToByteFloor(base.text, utf16: lo)
        let bEnd = lo == hi ? bStart : AndroidImeUtf16.utf16ToByteCeil(base.text, utf16: hi)
        let fieldRange = (base.startUTF8 + bStart)..<(base.startUTF8 + bEnd)
        actions.append(.ime(.select(fieldRange)))

        base.selectionUTF8 = bStart..<bEnd
        phase = .committed(base)
        return actions
    }

    private mutating func editDeleteSurrounding(
        beforeRaw: Int32,
        afterRaw: Int32,
        inCodePoints: Bool
    ) -> [AndroidTextInputAction] {
        let before = AndroidInput.clampDeleteCount(beforeRaw)
        let after = AndroidInput.clampDeleteCount(afterRaw)
        if before == 0 && after == 0 {
            return []
        }

        guard let folded = foldComposingIntoCommitted(), case .committed(var base) = phase else {
            return [.deleteSurrounding(before: before, after: after)]
        }

        var actions: [AndroidTextInputAction] = []
        if folded.wasComposing {
            actions.append(.finishCompositionFromIme)
            if folded.visibleSel != folded.afterFinishCaret..<folded.afterFinishCaret {
                actions.append(.ime(.select(
                    (base.startUTF8 + folded.visibleSel.lowerBound)..<(base.startUTF8 + folded.visibleSel.upperBound)
                )))
            }
        }

        let selStart = AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.lowerBound)
        let selEnd = max(selStart, AndroidImeUtf16.clampScalarBoundary(base.text, byte: base.selectionUTF8.upperBound))

        let delStart: Int
        let excessBefore: Int
        let delEnd: Int
        let excessAfter: Int
        if inCodePoints {
            let (ds, consumedB) = AndroidImeUtf16.stepBackScalars(base.text, from: selStart, count: before)
            if before <= consumedB {
                excessBefore = 0
            } else if base.startUTF8 == 0 {
                excessBefore = selStart == 0 ? 1 : 0
            } else {
                excessBefore = before - consumedB
            }
            let (de, consumedA) = AndroidImeUtf16.stepForwardScalars(base.text, from: selEnd, count: after)
            excessAfter = max(0, after - consumedA)
            delStart = ds
            delEnd = de
        } else {
            let selStartU16 = AndroidImeUtf16.byteToUtf16(base.text, byte: selStart)
            let selEndU16 = AndroidImeUtf16.byteToUtf16(base.text, byte: selEnd)
            let totalU16 = AndroidImeUtf16.utf16Length(base.text)
            let afterU16 = max(0, totalU16 - selEndU16)
            delStart = min(AndroidImeUtf16.utf16ToByteFloor(base.text, utf16: max(0, selStartU16 - before)), selStart)
            if before <= selStartU16 {
                excessBefore = 0
            } else if base.startUTF8 == 0 {
                excessBefore = selStart == 0 ? 1 : 0
            } else {
                excessBefore = before - selStartU16
            }
            delEnd = max(AndroidImeUtf16.utf16ToByteCeil(base.text, utf16: min(selEndU16 + after, totalU16)), selEnd)
            excessAfter = max(0, after - afterU16)
        }

        let backspace = AndroidTextInputAction.keyDown(
            event: AndroidMappedKeyEvent(runeKey: .backspace),
            repeat: false
        )

        if selStart == selEnd {
            if delStart < delEnd {
                actions.append(.ime(.select((base.startUTF8 + delStart)..<(base.startUTF8 + delEnd))))
                actions.append(backspace)
                AndroidImeUtf16.replaceUTF8(&base.text, range: delStart..<delEnd, with: "")
                base.selectionUTF8 = delStart..<delStart
            }
            if excessBefore > 0 {
                actions.append(.deleteSurrounding(
                    before: min(excessBefore, AndroidMetaMask.maxDeleteSurrounding),
                    after: 0
                ))
            }
            if excessAfter > 0 {
                actions.append(.deleteSurrounding(
                    before: 0,
                    after: min(excessAfter, AndroidMetaMask.maxDeleteSurrounding)
                ))
            }
        } else {
            let selLen = selEnd - selStart
            if selEnd < delEnd {
                actions.append(.ime(.select((base.startUTF8 + selEnd)..<(base.startUTF8 + delEnd))))
                actions.append(backspace)
                AndroidImeUtf16.replaceUTF8(&base.text, range: selEnd..<delEnd, with: "")
            }
            if excessAfter > 0 {
                if selEnd == delEnd {
                    actions.append(.ime(.select((base.startUTF8 + selEnd)..<(base.startUTF8 + selEnd))))
                }
                actions.append(.deleteSurrounding(
                    before: 0,
                    after: min(excessAfter, AndroidMetaMask.maxDeleteSurrounding)
                ))
            }
            if delStart < selStart {
                actions.append(.ime(.select((base.startUTF8 + delStart)..<(base.startUTF8 + selStart))))
                actions.append(backspace)
                AndroidImeUtf16.replaceUTF8(&base.text, range: delStart..<selStart, with: "")
            }
            if excessBefore > 0 {
                if delStart == selStart {
                    actions.append(.ime(.select((base.startUTF8 + delStart)..<(base.startUTF8 + delStart))))
                }
                actions.append(.deleteSurrounding(
                    before: min(excessBefore, AndroidMetaMask.maxDeleteSurrounding),
                    after: 0
                ))
            }
            if excessBefore == 0 {
                let newStart = delStart
                let newEnd = delStart + selLen
                actions.append(.ime(.select((base.startUTF8 + newStart)..<(base.startUTF8 + newEnd))))
                base.selectionUTF8 = newStart..<newEnd
            }
        }

        phase = .committed(base)
        return actions
    }

    /// Applies one Android `InputConnection` edit through `self` and queues the resulting actions
    /// on `runtime`. Returns whether any action was accepted and a redraw should be scheduled.
    @discardableResult
    public mutating func apply<State>(
        _ edit: AndroidImeEdit,
        to runtime: Runtime<State>,
        at now: Double? = nil
    ) -> Bool {
        let actions = applyEdit(edit)
        var accepted = false
        for action in actions {
            if AndroidInput.applyTextInput(action, to: runtime, at: now) {
                accepted = true
            }
        }
        return accepted
    }

    /// Reconciles `self` directly from a `Runtime<State>` after a frame completes.
    @discardableResult
    public mutating func syncAfterFrame<State>(
        from runtime: Runtime<State>,
        editor: AndroidEditorSnapshot
    ) -> AndroidImeWindowSync {
        let field = runtime.mobileEditableField()
        let imeAllowed = editor.config != nil && field?.secure != true
        let imeText = imeAllowed ? field?.edit.imeTextWindow(previousStart: editor.reset ? nil : origin) : nil
        let preedit: (text: String, cursor: Range<Int>?)?
        if imeAllowed, let raw = runtime.focusedPreedit() {
            let range: Range<Int>? = raw.cursor.flatMap { c in
                c.count >= 2 ? min(c[0], c[1])..<max(c[0], c[1]) : nil
            }
            preedit = (raw.text, range)
        } else {
            preedit = nil
        }
        return syncAfterFrame(
            imeAllowed: imeAllowed,
            imeText: imeText,
            preedit: preedit,
            hostRestarted: editor.reset
        )
    }
}
