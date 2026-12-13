import Foundation

/// One selectable text element's slice within a `TextSelection`
/// (`crates/rune/src/runtime/selection/text_selection.rs`).
public struct SelectedText: Equatable, Hashable, Sendable {
    public var path: String
    public var key: String?
    public var range: Range<Int>
    public var len: Int
    public var whole: Bool
    public var text: String
    /// The selected UTF-8 bytes as drawn, including spans excluded from copying.
    public var content: String

    public init(
        path: String,
        key: String? = nil,
        range: Range<Int>,
        len: Int,
        whole: Bool,
        text: String,
        content: String
    ) {
        self.path = path
        self.key = key
        self.range = range
        self.len = len
        self.whole = whole
        self.text = text
        self.content = content
    }

    /// True when the text element contains no bytes (`SelectedText::is_empty`).
    public var isEmpty: Bool { len == 0 }

    /// True when at least one byte is selected in this text (`SelectedText::is_selected`).
    public var isSelected: Bool { !range.isEmpty }

    /// True when every copiable byte of this text is covered (`SelectedText::is_whole`).
    public var isWhole: Bool { whole }

    /// Builds a persistent `SelectionMark` for rendering custom CSS-like highlight boxes later.
    public func mark() -> SelectionMark {
        SelectionMark(path: path, range: range, text: content)
    }
}

/// Snapshot of the active selectable-text selection across one text or `selectionGroup`
/// (`crates/rune/src/runtime/selection/text_selection.rs`).
public struct TextSelection: Equatable, Hashable, Sendable {
    public var texts: [SelectedText]
    public var text: String
    public var backward: Bool
    /// True when virtual-row collection hit its row or byte cap (`TextSelection::truncated`, #1888).
    public var isTruncated: Bool

    public init(texts: [SelectedText], text: String, backward: Bool = false, truncated: Bool = false) {
        self.texts = texts
        self.text = text
        self.backward = backward
        self.isTruncated = truncated
    }

    public var isEmpty: Bool {
        text.isEmpty || texts.isEmpty
    }

    /// Reports whether virtual-row selection collection hit its row or byte cap (`TextSelection::truncated`).
    public func truncated() -> Bool {
        isTruncated
    }
}

/// Payload delivered to `El.onSelectionChange` handlers (`crates/rune/src/runtime/selection/text_selection.rs`).
public struct SelectionChange: Equatable, Sendable {
    private var full: TextSelection?
    private var lazyDocument: LazyDocumentSelection?
    public var selection: TextSelection? {
        get { full ?? lazyDocument?.read() }
        set { full = newValue; lazyDocument = nil }
    }

    /// Only reads position metadata, without asking the document to produce selected text.
    public var virtualDocumentSelection: VirtualDocumentCopyRange? { lazyDocument?.range }
    public var was: Bool
    public var isDragging: Bool

    public init(selection: TextSelection?, was: Bool, isDragging: Bool) {
        self.full = selection
        self.was = was
        self.isDragging = isDragging
    }

    internal init(snapshot: SelectionSnapshot?, was: Bool, isDragging: Bool) {
        self.full = snapshot?.skipEager == true && snapshot?.document != nil ? nil : snapshot?.text
        self.lazyDocument = snapshot?.document
        self.was = was
        self.isDragging = isDragging
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.was == rhs.was && lhs.isDragging == rhs.isDragging &&
        lhs.virtualDocumentSelection == rhs.virtualDocumentSelection && lhs.selection == rhs.selection
    }

    /// True on the frame a selection newly entered this element's subtree.
    public var started: Bool {
        !was && (full != nil || lazyDocument != nil)
    }

    /// True on the frame a selection left or cleared from this element's subtree.
    public var cleared: Bool {
        was && full == nil && lazyDocument == nil
    }
}

/// A marked UTF-8 byte slice of a text element to highlight persistently (`text_marks.rs`).
/// Named `SelectionMark` to stay distinct from `Edit.swift`'s inline `TextMark`.
public struct SelectionMark: Equatable, Hashable, Sendable {
    public var path: String
    public var range: Range<Int>
    public var text: String

    public static func new(_ path: String, _ range: Range<Int>, _ text: String) -> Self {
        Self(path: path, range: range, text: text)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && TextUTF8Key.equalBytes(lhs.path, rhs.path)
            && TextUTF8Key.equalBytes(lhs.text, rhs.text)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(range)
        hasher.combine(TextUTF8Key(path))
        hasher.combine(TextUTF8Key(text))
    }

    /// Exclude trailing line breaks without relying on Swift's grapheme
    /// boundaries. In particular CRLF is one Character but two UTF-8 bytes.
    /// Call after validating the stored range with matches(_:).
    internal func forEachPaintRange(_ visit: (Range<Int>) -> Void) {
        var start = range.lowerBound, end = start, next = start
        for byte in text.utf8 {
            next += 1
            if byte == 10 {
                if end > start { visit(start..<end) }
                start = next
                end = next
            } else if byte != 13 {
                end = next
            }
        }
        if end > start { visit(start..<end) }
    }

    /// The stored bytes guard against applying a mark to replacement text.
    /// Cache invalidation and both paint paths must accept the same ranges.
    internal func matches(_ content: String) -> Bool {
        let lo = range.lowerBound, hi = range.upperBound
        let bytes = content.utf8
        guard lo >= 0, hi <= bytes.count, lo < hi, range.count == text.utf8.count,
              SelectionMath.floorCharBoundary(in: content, offset: lo) == lo,
              SelectionMath.floorCharBoundary(in: content, offset: hi) == hi else { return false }
        let start = bytes.index(bytes.startIndex, offsetBy: lo)
        return bytes[start..<bytes.index(start, offsetBy: range.count)].elementsEqual(text.utf8)
    }

    public init(path: String, range: Range<Int>, text: String) {
        self.path = path
        self.range = range
        self.text = text
    }
}

public extension Tx {
    internal static let selectTextActionKey = "rune.selectText"
    internal static let selectAllTextActionKey = "rune.selectAllText"
    internal static let clearTextSelectionActionKey = "rune.clearTextSelection"
    internal static let currentSelectionActionKey = "rune.currentTextSelection"

    /// Programmatically selects UTF-8 byte `range` in the selectable text keyed `key` (`Tx::select_text`).
    mutating func selectText(_ key: String, range: Range<Int>) {
        let clamped = max(0, range.lowerBound)..<max(max(0, range.lowerBound), range.upperBound)
        runtimeActions[Self.selectTextActionKey] = (key: key, range: clamped)
        runtimeActions.removeValue(forKey: Self.selectAllTextActionKey)
        runtimeActions.removeValue(forKey: Self.clearTextSelectionActionKey)
    }

    /// Programmatically selects all selectable text under element/group keyed `key` (`Tx::select_all_text`).
    mutating func selectAllText(_ key: String) {
        runtimeActions[Self.selectAllTextActionKey] = key
        runtimeActions.removeValue(forKey: Self.selectTextActionKey)
        runtimeActions.removeValue(forKey: Self.clearTextSelectionActionKey)
    }

    /// Clears any active `El.selectable` text selection (`Tx::clear_selection`).
    mutating func clearTextSelection() {
        runtimeActions[Self.clearTextSelectionActionKey] = true
        runtimeActions.removeValue(forKey: Self.selectTextActionKey)
        runtimeActions.removeValue(forKey: Self.selectAllTextActionKey)
    }

    /// Current `TextSelection` snapshot exposed to handlers during event dispatch (`Tx::text_selection`).
    func textSelection() -> TextSelection? {
        runtimeActions[Self.currentSelectionActionKey] as? TextSelection
            ?? (runtimeActions[Self.virtualSelectionKey] as? LazyDocumentSelection)?.read()
    }

    internal static let virtualSelectionKey = "rune.documentSelection"

    /// Returns the selected document range without materializing the text.
    func virtualDocumentSelection() -> VirtualDocumentCopyRange? {
        (runtimeActions[Self.virtualSelectionKey] as? LazyDocumentSelection)?.range
    }

    internal var pendingSelectTextRequest: (key: String, range: Range<Int>)? {
        runtimeActions[Self.selectTextActionKey] as? (key: String, range: Range<Int>)
    }

    internal var pendingSelectAllTextKey: String? {
        runtimeActions[Self.selectAllTextActionKey] as? String
    }

    internal var clearTextSelectionRequested: Bool {
        (runtimeActions[Self.clearTextSelectionActionKey] as? Bool) ?? false
    }

    internal mutating func setCurrentTextSelection(_ selection: TextSelection?) {
        if let selection {
            runtimeActions[Self.currentSelectionActionKey] = selection
        } else {
            runtimeActions.removeValue(forKey: Self.currentSelectionActionKey)
        }
    }
}
