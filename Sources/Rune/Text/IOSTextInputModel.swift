import Foundation
import RuneMotion

/// Portable UTF-16 `UITextInput` bridge backing `RuneIOSView` (and unit-testable on every platform).
///
/// Maps UTF-16 document coordinates (including active marked/preedit text) onto the focused
/// `Runtime<State>` `TextEdit` and `ImeEvent` pipeline, while never exposing secure field contents.
public enum IOSTextInputBridge {
    /// Snapshot of the focused field's display text (with preedit spliced in) in UTF-16 units.
    public struct Snapshot: Sendable, Equatable {
        /// Display string (empty for secure fields so UIKit never mirrors secrets).
        public let displayText: String
        /// Total UTF-16 code units in `displayText`.
        public let utf16Length: Int
        /// Selected range in UTF-16 code units within `displayText`.
        public let selectedUTF16: Range<Int>
        /// Active IME marked/preedit range in UTF-16 code units within `displayText`, if any.
        public let markedUTF16: Range<Int>?
        /// True when the focused field is a password / secure field.
        public let isSecure: Bool
        /// True when the focused field is multiline.
        public let isMultiline: Bool
    }

    /// Reads the current focused editor snapshot from `runtime`, or `nil` when no field is focused.
    public static func snapshot<State>(of runtime: Runtime<State>) -> Snapshot? {
        guard let fp = runtime.focusedPath,
              let idx = runtime.nodeByPath[fp],
              let lens = runtime.flatNodes[idx].el.handlers.activeEditLens(in: runtime.state) else {
            return nil
        }
        let edit = lens.get(runtime.state)
        let secure = runtime.isInSecureTextQuerySubtree(idx) || edit.isSecure
        if secure {
            return Snapshot(
                displayText: "",
                utf16Length: 0,
                selectedUTF16: 0..<0,
                markedUTF16: nil,
                isSecure: true,
                isMultiline: edit.multiline
            )
        }
        if let preedit = edit.preedit, !preedit.text.isEmpty {
            let selUTF8 = edit.selectedUTF8Range
            let loIdx = edit.stringIndex(forUTF8Offset: selUTF8.lowerBound)
            let hiIdx = edit.stringIndex(forUTF8Offset: selUTF8.upperBound)
            var display = String(edit.text[..<loIdx])
            display += preedit.text
            display += String(edit.text[hiIdx...])
            let utf16Len = display.utf16.count
            let preeditStartUTF16 = ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: selUTF8.lowerBound)
            let preeditLenUTF16 = preedit.text.utf16.count
            let markedRange = preeditStartUTF16..<(preeditStartUTF16 + preeditLenUTF16)
            let selUTF16: Range<Int>
            if let cur = preedit.cursor {
                let lo = preeditStartUTF16 + ImeUTF16Bridge.utf16Offset(in: preedit.text, fromUTF8Offset: cur.lowerBound)
                let hi = preeditStartUTF16 + ImeUTF16Bridge.utf16Offset(in: preedit.text, fromUTF8Offset: cur.upperBound)
                selUTF16 = min(lo, hi)..<max(lo, hi)
            } else {
                selUTF16 = markedRange.upperBound..<markedRange.upperBound
            }
            return Snapshot(
                displayText: display,
                utf16Length: utf16Len,
                selectedUTF16: selUTF16,
                markedUTF16: markedRange,
                isSecure: false,
                isMultiline: edit.multiline
            )
        }
        let display = edit.displayString
        let utf16Len = display.utf16.count
        let selUTF8 = edit.selectedUTF8Range
        let lo = ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: selUTF8.lowerBound)
        let hi = ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: selUTF8.upperBound)
        return Snapshot(
            displayText: display,
            utf16Length: utf16Len,
            selectedUTF16: min(lo, hi)..<max(lo, hi),
            markedUTF16: nil,
            isSecure: false,
            isMultiline: edit.multiline
        )
    }

    /// Reads the substring at the requested UTF-16 range in a non-secure editor.
    public static func text<State>(in runtime: Runtime<State>, utf16Range: Range<Int>) -> String? {
        guard let snap = snapshot(of: runtime), !snap.isSecure else { return nil }
        let lo = ImeUTF16Bridge.utf8Offset(in: snap.displayText, fromUTF16Offset: utf16Range.lowerBound)
        let hi = ImeUTF16Bridge.utf8OffsetCeiling(in: snap.displayText, fromUTF16Offset: utf16Range.upperBound)
        let bytes = snap.displayText.utf8
        let start = bytes.index(bytes.startIndex, offsetBy: lo)
        let end = bytes.index(start, offsetBy: hi - lo)
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Direct Swift callers use whole-document positions. UIKit sessions
    /// use the same operations on their own synchronously updated window.
    @discardableResult
    private static func perform<State>(
        in runtime: Runtime<State>, at now: Double, allowSecure: Bool = false,
        _ operation: (inout IOSTextDocument) -> [IOSTextDocument.Edit]
    ) -> Bool {
        runtime.flushPendingCommitIfNeeded(at: now)
        guard let sample = runtime.iosKeyboardSample(fullDocument: true),
              allowSecure || !sample.traits.secure else { return false }
        var doc = sample.document()
        let delivery = IOSKeyboardSession.Delivery(target: sample.target, secure: sample.traits.secure,
                                                    edits: operation(&doc), reload: nil)
        return runtime.deliverIOSKeyboard(delivery, at: now)
    }

    /// Inserts a key, dictation result, or final marked text as one edit.
    @discardableResult
    public static func insertText<State>(in runtime: Runtime<State>, _ text: String, at now: Double) -> Bool {
        perform(in: runtime, at: now, allowSecure: true) { $0.insert(text) }
    }

    /// Edits a live composition locally before deleting committed text.
    @discardableResult
    public static func deleteBackward<State>(in runtime: Runtime<State>, at now: Double) -> Bool {
        perform(in: runtime, at: now, allowSecure: true) { $0.deleteBackward() }
    }

    /// Updates the selection in the displayed document, including marked text.
    @discardableResult
    public static func setSelection<State>(
        in runtime: Runtime<State>, utf16Range: Range<Int>, at now: Double
    ) -> Bool {
        perform(in: runtime, at: now) { $0.select(utf16Range) }
    }

    /// Replaces a displayed range. A partial overlap with a composition
    /// commits the marked text before selecting the replacement's bytes.
    @discardableResult
    public static func replace<State>(
        in runtime: Runtime<State>, utf16Range: Range<Int>, with replacement: String, at now: Double
    ) -> Bool {
        perform(in: runtime, at: now) { $0.replace(utf16Range, with: replacement) }
    }

    /// Sets preedit text with a UTF-16 selection relative to the marked text.
    @discardableResult
    public static func setMarkedText<State>(
        in runtime: Runtime<State>, _ markedText: String?, selectedUTF16Range: NSRange, at now: Double
    ) -> Bool {
        perform(in: runtime, at: now) { $0.setMarked(markedText ?? "", selectionUTF16: selectedUTF16Range) }
    }

    /// Commits any active marked text into the focused editor.
    @discardableResult
    public static func unmarkText<State>(in runtime: Runtime<State>, at now: Double) -> Bool {
        perform(in: runtime, at: now) { $0.unmark() }
    }
}
