import Foundation

#if os(macOS) && canImport(AppKit)
import AppKit
#endif

extension OptionAsAlt {
    /// NSEvent's .option flag is independent of the NX device-specific
    /// modifier bits. An event with no device bits can still match .both.
    func matches(pressed: Bool, flags: UInt) -> Bool {
        guard pressed else { return false }
        switch self {
        case .none: return false
        case .left: return flags & 0x20 != 0  // NX_DEVICELALTKEYMASK
        case .right: return flags & 0x40 != 0 // NX_DEVICERALTKEYMASK
        case .both: return true
        }
    }

    #if os(macOS) && canImport(AppKit)
    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        matches(pressed: flags.contains(.option), flags: flags.rawValue)
    }
    #endif
}

/// Input method event delivered to the focused `TextEdit` or editor (`rune::edit::Ime`).
public enum ImeEvent: Sendable, Equatable {
    /// Active marked text (not yet committed), cursor/selection UTF-8 byte range inside it, and clauses.
    case preedit(String, cursorUTF8: Range<Int>?, clauses: [ImeClause])
    /// Committed string to insert at the caret (replacing any active preedit).
    case commit(String)
    /// Reconversion selection range in document UTF-8 byte coordinates.
    case select(Range<Int>)
    /// Input method enabled for the focused text input.
    case enabled
    /// Input method disabled.
    case disabled
}

/// Keyboard input-source change gate for macOS IME (`platform_impl::macos_ime::MacosIme::
/// on_input_source_changed`, `0ce170aca`, #3090).
///
/// Called when `selectedKeyboardInputSource` differs from the last recorded source at the start
/// of `keyDown:`. An active marked-text composition stays enabled so `interpretKeyEvents:` can
/// commit it through `insertText:replacementRange:`; once marked text is gone the IME disables
/// and the call returns `true` so the host records the new source and emits `.disabled`.
public struct MacOSImeInputSourceGate: Sendable, Equatable {
    public private(set) var isEnabled: Bool

    public init(enabled: Bool = false) {
        self.isEnabled = enabled
    }

    public mutating func enable() { isEnabled = true }

    /// Returns `true` when the IME was disabled (marked text gone), `false` when it stays as is.
    public mutating func onInputSourceChanged(hasMarkedText: Bool) -> Bool {
        if isEnabled && !hasMarkedText {
            isEnabled = false
            return true
        }
        return false
    }
}

/// Pure-Swift UTF-16 <-> UTF-8, clause extraction, and reconversion helpers (`rune::platform::ime`).
public enum ImeUTF16Bridge {
    /// Converts a UTF-16 code unit offset in `string` to a scalar-aligned UTF-8 byte offset.
    public static func utf8Offset(in string: String, fromUTF16Offset utf16: Int) -> Int {
        guard utf16 > 0 else { return 0 }
        let clamped = min(utf16, string.utf16.count)
        let u16Idx = string.utf16.index(string.utf16.startIndex, offsetBy: clamped)
        if let scalarIdx = u16Idx.samePosition(in: string.unicodeScalars) {
            return string.utf8.distance(from: string.utf8.startIndex, to: scalarIdx.samePosition(in: string.utf8) ?? string.utf8.endIndex)
        }
        // If `utf16` landed inside a surrogate pair, snap back to the preceding scalar boundary.
        var count = 0
        var utf8 = 0
        for scalar in string.unicodeScalars {
            let next = count + scalar.utf16.count
            if next > clamped { break }
            count = next
            utf8 += scalar.utf8.count
        }
        return utf8
    }

    /// The upper edge of a nonempty native replacement includes a partially
    /// covered surrogate pair. A caret always uses the lower edge.
    public static func utf8OffsetCeiling(in string: String, fromUTF16Offset offset: Int) -> Int {
        guard offset > 0 else { return 0 }
        var utf16 = 0, utf8 = 0
        for scalar in string.unicodeScalars {
            utf16 += scalar.utf16.count
            utf8 += scalar.utf8.count
            if utf16 >= offset { break }
        }
        return utf8
    }

    /// Converts a UTF-8 byte offset in `string` to a UTF-16 code unit offset.
    public static func utf16Offset(in string: String, fromUTF8Offset utf8: Int) -> Int {
        guard utf8 > 0 else { return 0 }
        let clamped = min(utf8, string.utf8.count)
        // Walk scalar boundaries so non-boundary offsets round down cleanly.
        var bytes = 0
        var u16 = 0
        for scalar in string.unicodeScalars {
            let next = bytes + scalar.utf8.count
            if next > clamped { break }
            bytes = next
            u16 += scalar.utf16.count
        }
        return u16
    }

    /// Converts an `NSRange` (UTF-16 units) in `string` to a UTF-8 byte range, or `nil` if `location == NSNotFound`.
    public static func utf8Range(in string: String, fromNSRange nsRange: NSRange) -> Range<Int>? {
        guard nsRange.location != NSNotFound, nsRange.location >= 0, nsRange.length >= 0,
              nsRange.length <= Int.max - nsRange.location else { return nil }
        let start = utf8Offset(in: string, fromUTF16Offset: nsRange.location)
        let end = nsRange.length == 0 ? start :
            utf8OffsetCeiling(in: string, fromUTF16Offset: nsRange.location + nsRange.length)
        return min(start, end)..<max(start, end)
    }

    /// Converts a UTF-8 byte range in `string` to an `NSRange` in UTF-16 code units.
    public static func nsRange(in string: String, fromUTF8Range utf8Range: Range<Int>) -> NSRange {
        let lo = utf16Offset(in: string, fromUTF8Offset: utf8Range.lowerBound)
        let hi = utf16Offset(in: string, fromUTF8Offset: utf8Range.upperBound)
        return NSRange(location: lo, length: max(0, hi - lo))
    }

    /// Slices the paragraph around `selectionUTF8` (up to `maxContextBytes` per side) for IME reconversion.
    public static func imeTextSlice(
        text: String,
        selectionUTF8: Range<Int>,
        maxContextBytes: Int = 1024
    ) -> ImeText {
        let bytes = text.utf8
        let len = bytes.count
        // Bound the scan to the context on each side, even in a large
        // document. UTF-8 continuation bytes cannot equal a newline.
        func floorBoundary(_ offset: Int) -> Int {
            var i = max(0, min(len, offset))
            while i > 0 && i < len && bytes[bytes.index(bytes.startIndex, offsetBy: i)] & 0xc0 == 0x80 {
                i -= 1
            }
            return i
        }
        let lower = floorBoundary(selectionUTF8.lowerBound)
        let upper = floorBoundary(selectionUTF8.upperBound)
        let context = max(0, maxContextBytes)
        var start = lower - min(context, lower)
        var end = floorBoundary(upper + min(context, len - upper))
        while start < lower && bytes[bytes.index(bytes.startIndex, offsetBy: start)] & 0xc0 == 0x80 {
            start += 1
        }
        func index(_ offset: Int) -> String.Index { bytes.index(bytes.startIndex, offsetBy: offset) }
        if let lf = bytes[index(start)..<index(lower)].lastIndex(of: 10) {
            start = bytes.distance(from: bytes.startIndex, to: lf) + 1
        }
        if let lf = bytes[index(upper)..<index(end)].firstIndex(of: 10) {
            end = bytes.distance(from: bytes.startIndex, to: lf)
        }
        return ImeText(
            startUTF8: start,
            text: String(decoding: bytes[index(start)..<index(end)], as: UTF8.self),
            selectionUTF8: (lower - start)..<(upper - start)
        )
    }

    /// Resolves an AppKit `replacementRange` (UTF-16 relative to `imeText.text`) into a document UTF-8 range.
    public static func resolveReplacement(_ replacementRange: NSRange, in imeText: ImeText?) -> Range<Int>? {
        guard let imeText, replacementRange.location != NSNotFound else { return nil }
        guard let rel = utf8Range(in: imeText.text, fromNSRange: replacementRange),
              imeText.startUTF8 >= 0, rel.upperBound <= Int.max - imeText.startUTF8 else { return nil }
        return (imeText.startUTF8 + rel.lowerBound)..<(imeText.startUTF8 + rel.upperBound)
    }

    /// Extracts IME clauses from an `NSAttributedString` (marking `.markedClauseSegment` / thick underline).
    public static func clauses(from attributed: NSAttributedString, preedit: String) -> [ImeClause] {
        guard !preedit.isEmpty else { return [] }
        let fullLen = (attributed.string as NSString).length
        guard fullLen > 0 else { return [] }

        var result: [ImeClause] = []
        var pos = 0
        while pos < fullLen {
            var effective = NSRange(location: 0, length: 0)
            let attrs = attributed.attributes(at: pos, effectiveRange: &effective)
            let clampedStart = max(pos, effective.location)
            let clampedEnd = min(fullLen, effective.location + max(1, effective.length))
            let segRange = NSRange(location: clampedStart, length: clampedEnd - clampedStart)

            #if os(macOS) && canImport(AppKit)
            let isThickUnderline: Bool
            if let styleRaw = attrs[.underlineStyle] as? Int {
                let style = NSUnderlineStyle(rawValue: styleRaw)
                isThickUnderline = style.contains(.thick)
            } else {
                isThickUnderline = false
            }
            let hasClause = attrs[NSAttributedString.Key(rawValue: "NSMarkedClauseSegment")] != nil ||
                attrs[.markedClauseSegment] != nil ||
                isThickUnderline
            #else
            let isThickUnderline = false
            let hasClause = attrs[NSAttributedString.Key(rawValue: "NSMarkedClauseSegment")] != nil
            #endif

            if hasClause, let utf8 = utf8Range(in: preedit, fromNSRange: segRange), !utf8.isEmpty {
                result.append(ImeClause(utf8Range: utf8, isTarget: isThickUnderline))
            }
            pos = clampedEnd
        }

        // Only return clauses when the IME actually emitted segment/target attributes.
        if result.count == 1 && !result[0].isTarget {
            return []
        }
        return result
    }
}

#if os(macOS) && canImport(AppKit)

/// Result of routing an `NSEvent` through `MacOSTextInputBridge.processKeyDown(_:in:)`.
public enum MacOSKeyInterceptResult: Sendable, Equatable {
    /// Consumed by the macOS IME / dead-key / emoji picker / dictation pipeline.
    case handledByIME
    /// Not consumed as composed text; host should dispatch via `Runtime.keyDown`.
    case forwardKeyDown
}

/// AppKit `NSTextInputClient` bridge implementing preedit, clauses, reconversion, and caret anchoring.
@MainActor
public final class MacOSTextInputBridge {
    private var imeText: ImeText?
    private var markedString: String = ""
    private var markedAttributed = NSMutableAttributedString(string: "")
    private var markedSelectionUTF16 = NSRange(location: 0, length: 0)
    private var candidateScreenRect: NSRect = .zero

    // Per-`interpretKeyEvents` dispatch state
    private var keyPass: MacOSKeyPass?
    private var inputSource = MacOSImeInputSourceGate()
    private var activeSource: AnyHashable?
    weak var inputContext: NSTextInputContext?
    // AppKit sometimes leaves the marked string in place when a selector
    // returns the key to the application. Its release must still be sent.
    private(set) var suppressesKeyUp = false
    private(set) var editingCommands: KeyCommands = KeyCommands()
    private var isCanceling = false
    private var mousePress = MacOSMarkedPress()

    public var onEvent: ((ImeEvent) -> Void)?

    public init(onEvent: ((ImeEvent) -> Void)? = nil) {
        self.onEvent = onEvent
    }

    public var isComposing: Bool { !markedString.isEmpty }
    public var currentMarkedText: String { markedString }
    public var isTrackingKeyEvent: Bool { keyPass != nil }

    /// Publishes focused field context & screen-space caret rect to AppKit IME (`rune::platform::ime::sync`).
    public func sync(
        imeText: ImeText?,
        caretScreenRect: NSRect,
        cancelExisting: Bool = false,
        in view: NSView? = nil
    ) {
        let key = view.map { $0.window?.isKeyWindow == true } ?? true
        self.imeText = key ? imeText : nil
        self.candidateScreenRect = key ? caretScreenRect : .zero
        if cancelExisting || !key { cancel(in: key ? view : nil) }
    }

    /// Discards any active OS composition when Rune loses focus or clears preedit (`rune::platform::ime::cancel`).
    public func cancel(in view: NSView? = nil) {
        mousePress.cancel()
        // Asking for inputContext can create an expensive input method.
        // Keep it lazy when unmarked and never discard a sibling's text.
        guard !isCanceling, isComposing else { return }
        isCanceling = true
        defer { isCanceling = false }
        if let view, view.window?.isKeyWindow == true { view.inputContext?.discardMarkedText() }
        clearMark()
    }

    func disable(in view: NSView) {
        cancel(in: view)
        guard inputSource.isEnabled else { return }
        inputSource = MacOSImeInputSourceGate()
        onEvent?(.disabled)
    }

    private func clearMark() {
        suppressesKeyUp = false
        markedString = ""
        markedAttributed = NSMutableAttributedString(string: "")
        markedSelectionUTF16 = NSRange(location: 0, length: 0)
    }

    /// Flush the current editor before a primary, secondary or auxiliary
    /// press can transfer focus. AppKit callbacks reenter this bridge.
    func finishMarkedText(on event: NSEvent, in view: NSView) {
        guard !isCanceling, mousePress.begin(marked: isComposing) else { return }
        var fallback = markedString
        if view.window?.isKeyWindow == true, let context = view.inputContext {
            _ = context.handleEvent(event)
            if isComposing && mousePress.handling {
                fallback = markedString
                context.discardMarkedText()
            }
        }
        if isComposing { fallback = markedString }
        let action = mousePress.finish(marked: isComposing, fallback: fallback)
        if action == .clear || action == .clearAndCommit {
            clearMark()
            onEvent?(.preedit("", cursorUTF8: nil, clauses: []))
        }
        if action == .commit || action == .clearAndCommit { onEvent?(.commit(fallback)) }
    }

    /// Routes an `NSEvent` keyDown through `NSTextInputContext` when appropriate.
    public func processKeyDown(_ event: NSEvent, in view: NSView, optionAsAlt: Bool = false) -> MacOSKeyInterceptResult {
        if inputSource.isEnabled {
            let current: AnyHashable? = inputContext?.selectedKeyboardInputSource
            if current != activeSource, inputSource.onInputSourceChanged(hasMarkedText: isComposing) {
                onEvent?(.disabled)
            }
        }
        editingCommands.removeAll(keepingCapacity: true)
        let flags = event.modifierFlags
        // A focused text field can bind Control through DefaultKeyBinding.dict. A custom IME
        // cursor still receives its own Control shortcuts. Command stays with the app/menu.
        if (flags.contains(.command) || (flags.contains(.control) && imeText == nil) ||
            (optionAsAlt && flags.contains(.option))) && !isComposing {
            return .forwardKeyDown
        }

        // Rune fields honor DefaultKeyBinding.dict for navigation and
        // editing keys too. A custom editor handles its own navigation.
        if !isComposing && imeText == nil {
            switch event.keyCode {
            case 36, 76, 48, 53, 51, 117, 123, 124, 125, 126, 115, 119, 116, 121:
                return .forwardKeyDown
            default:
                break
            }
        }

        // The bridge belongs to this view. Reentrant key events temporarily
        // replace its pass and cannot consume each other's pending inserts.
        let previous = keyPass
        keyPass = MacOSKeyPass(characters: event.characters, ignoringModifiers: event.charactersIgnoringModifiers,
                               control: flags.contains(.control), command: flags.contains(.command),
                               option: flags.contains(.option), optionAsAlt: optionAsAlt, beganMarked: suppressesKeyUp,
                               beganEnabled: inputSource.isEnabled)
        defer { keyPass = previous }
        view.interpretKeyEvents([event])
        guard let pass = keyPass else { return .forwardKeyDown }
        let shouldDeliver = pass.deliversInput(marked: suppressesKeyUp)
        if shouldDeliver && !pass.direct.isEmpty { onEvent?(.commit(pass.direct)) }
        editingCommands = shouldDeliver ? pass.commands : KeyCommands()
        return pass.forwardsKey(marked: suppressesKeyUp) ? .forwardKeyDown : .handledByIME
    }

    // MARK: - NSTextInputClient Forwarding Surface

    public func insertText(_ string: Any, replacementRange: NSRange) {
        guard !isCanceling else { return }
        let text: String
        if let attr = string as? NSAttributedString {
            text = attr.string
        } else if let str = string as? String {
            text = str
        } else {
            text = ""
        }

        let selection = ImeUTF16Bridge.resolveReplacement(replacementRange, in: imeText)
        let marked = isComposing
        if keyPass != nil {
            guard keyPass?.insert(text, marked: marked, replacement: selection != nil) == true else { return }
        } else {
            // A picker, dictation service or mouse-selected candidate can
            // call insertText outside keyDown. Leave the next key untouched.
            guard (marked || !text.isEmpty), !MacOSKeyPass.containsControl(text) else { return }
        }
        mousePress.inserted()
        clearMark()
        if marked { onEvent?(.preedit("", cursorUTF8: nil, clauses: [])) }
        if let selection { onEvent?(.select(selection)) }
        onEvent?(.commit(text))
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !isCanceling else { return }
        let attr: NSAttributedString
        if let a = string as? NSAttributedString {
            attr = a
        } else if let s = string as? String {
            attr = NSAttributedString(string: s)
        } else {
            attr = NSAttributedString(string: "")
        }

        if !isComposing, let sel = ImeUTF16Bridge.resolveReplacement(replacementRange, in: imeText) {
            onEvent?(.select(sel))
        }

        markedString = attr.string
        markedAttributed = NSMutableAttributedString(attributedString: attr)
        markedSelectionUTF16 = selectedRange
        suppressesKeyUp = isComposing
        keyPass?.mark(markedString)
        if !inputSource.isEnabled {
            activeSource = inputContext?.selectedKeyboardInputSource
            inputSource.enable()
            onEvent?(.enabled)
        }

        let cursorUTF8 = markedString.isEmpty ? nil : ImeUTF16Bridge.utf8Range(in: markedString, fromNSRange: selectedRange)
        let clauses = ImeUTF16Bridge.clauses(from: attr, preedit: markedString)
        onEvent?(.preedit(markedString, cursorUTF8: cursorUTF8, clauses: clauses))
    }

    public func unmarkText() {
        let previous = markedString
        clearMark()
        if !isCanceling && !previous.isEmpty {
            if mousePress.handling || isTrackingKeyEvent { onEvent?(.preedit("", cursorUTF8: nil, clauses: [])) }
            else { onEvent?(.commit(previous)) }
        }
    }

    public func selectedRange() -> NSRange {
        if isComposing {
            return markedSelectionUTF16
        }
        guard let imeText else { return NSRange(location: 0, length: 0) }
        return ImeUTF16Bridge.nsRange(in: imeText.text, fromUTF8Range: imeText.selectionUTF8)
    }

    public func markedRange() -> NSRange {
        guard isComposing else { return NSRange(location: NSNotFound, length: 0) }
        let caretLoc = imeText.map {
            ImeUTF16Bridge.utf16Offset(in: $0.text, fromUTF8Offset: $0.selectionUTF8.lowerBound)
        } ?? 0
        return NSRange(location: caretLoc, length: (markedString as NSString).length)
    }

    public func hasMarkedText() -> Bool {
        isComposing
    }

    public func attributedSubstring(
        forProposedRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        guard let imeText, range.location != NSNotFound else { return nil }
        let totalU16 = (imeText.text as NSString).length
        let loc = min(max(0, range.location), totalU16)
        let clamped = NSRange(location: loc, length: min(totalU16 - loc, max(0, range.length)))
        actualRange?.pointee = clamped
        guard clamped.length > 0 else { return NSAttributedString(string: "") }
        let sub = (imeText.text as NSString).substring(with: clamped)
        return NSAttributedString(string: sub)
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [
            .markedClauseSegment,
            .underlineStyle,
            .underlineColor,
            .backgroundColor,
        ]
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        return candidateScreenRect
    }

    public func characterIndex(for point: NSPoint) -> Int {
        _ = point
        return 0
    }

    public func doCommand(by selector: Selector) {
        guard !isCanceling else { return }
        let name = NSStringFromSelector(selector)
        guard name != "noop:" || keyPass?.committed != true else { return }
        suppressesKeyUp = false
        keyPass?.selector(name, field: imeText != nil)
    }
}

#endif
