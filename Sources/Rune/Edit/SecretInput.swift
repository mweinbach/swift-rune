/// Controls display of a secure input. Copy, cut, history, IME and text
/// inspection remain restricted while the contents are revealed.
public enum SecretVisibility: Sendable, Hashable {
    case hidden, revealed
    public var isRevealed: Bool { self == .revealed }
    @discardableResult public mutating func toggle() -> Self {
        self = isRevealed ? .hidden : .revealed
        return self
    }
}

public enum Masking: Sendable, Equatable {
    case plain, shown, hidden(multiline: Bool)
}

public extension TextEdit {
    var masking: Masking { !isSecure ? .plain : isRevealed ? .shown : .hidden(multiline: multiline) }
    mutating func setRevealed(_ shown: Bool) { isRevealed = shown }
}

/// A reference to one secure editor. Storing it in application state never
/// copies its bytes. The persistent editor metadata holds no plaintext.
/// Input processing materializes a temporary secure TextEdit. Swift cannot
/// guarantee erasure of its transient String storage or of caller copies.
public final class SecretInput: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var bytes: SecretString
    private var metadata: TextEdit
    public private(set) var revision: UInt64 = 0
    public private(set) var isPristine: Bool
    public var isEmpty: Bool { bytes.isEmpty }
    public var len: Int { bytes.len }
    public var charCount: Int { bytes.charCount }
    public var capacity: Int { bytes.capacity }
    public var isFocused: Bool { metadata.focused }
    public var isSingleLine: Bool { !metadata.multiline }
    public var inputBudget: InputBudget? { metadata.inputBudget }
    public var masking: Masking { metadata.masking }
    public var visibility: SecretVisibility { metadata.isRevealed ? .revealed : .hidden }
    public var isRevealed: Bool { visibility.isRevealed }
    public var selectionRange: Range<Int> {
        min(metadata.anchor, metadata.cursor)..<max(metadata.anchor, metadata.cursor)
    }
    public var hasSelection: Bool { !selectionRange.isEmpty }
    public var description: String { "Secret(***)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .class) }

    public convenience init(_ value: String = "") { self.init(SecretString(value)) }

    /// Transfer a secret into a field, leaving the original owner empty.
    public init(_ source: SecretString) {
        bytes = source.take()
        isPristine = !bytes.isEmpty
        metadata = TextEdit("", multiline: false)
        metadata.isSecure = true
        metadata.setSelectionRaw(anchor: bytes.len, cursor: bytes.len)
    }

    public static func empty() -> SecretInput { SecretInput() }

    @discardableResult public func singleLine() -> Self { setSingleLine(true); return self }
    @discardableResult public func multiline() -> Self { setSingleLine(false); return self }
    @discardableResult public func focused(_ focused: Bool) -> Self { setFocused(focused); return self }
    @discardableResult public func withInputBudget(_ budget: InputBudget) -> Self { setInputBudget(budget); return self }
    @discardableResult public func withVisibility(_ visibility: SecretVisibility) -> Self { setVisibility(visibility); return self }

    public func setSingleLine(_ single: Bool) { metadata.multiline = !single }
    public func setFocused(_ focused: Bool) { metadata.focused = focused }
    public func setInputBudget(_ budget: InputBudget?) { metadata.inputBudget = budget }
    public func setVisibility(_ value: SecretVisibility) { setRevealed(value.isRevealed) }
    public func setRevealed(_ value: Bool) {
        if metadata.isRevealed != value {
            metadata.isRevealed = value
            revision &+= 1
        }
    }

    @discardableResult public func toggleVisibility() -> SecretVisibility {
        setRevealed(!isRevealed)
        return visibility
    }

    public func setCaret(_ byte: Int) { update { $0.setCaret(byte) } }
    public func setSelection(anchor: Int, focus: Int) { update { $0.setSelection(anchor: anchor, focus: focus) } }
    public func exposeSecret<R>(_ body: (String) throws -> R) rethrows -> R { try bytes.exposeSecret(body) }
    public func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R { try bytes.withUTF8(body) }

    public func withDisplay<R>(_ body: (String) throws -> R) rethrows -> R {
        if isRevealed { return try exposeSecret(body) }
        if isEmpty { return try body("") }
        return try body(isSingleLine ? String(repeating: "•", count: charCount) : TextEdit.multilineSecureMask)
    }

    public func ctEqSecret(_ other: SecretString) -> Bool { bytes.ctEq(other) }
    public func ctEq(_ other: SecretInput) -> Bool { bytes.ctEq(other.bytes) }

    /// Transfer the backing allocation without exposing it as a String.
    public func takeSecret() -> SecretString {
        let result = bytes.take()
        resetEditor()
        setRevealed(false)
        return result
    }

    public func replace(_ next: SecretString) {
        bytes.clearAndShrink()
        bytes = next.take()
        resetEditor()
    }

    /// Replacing an entire field always wipes and retires its previous buffer.
    /// In-place typing and SecretString's capacity-preserving edits are separate.
    public func replaceStr(_ value: String) {
        replace(SecretString(value))
    }

    public func clear() {
        bytes.clearAndShrink()
        resetEditor()
    }

    public func clearAndHide() { clear(); setRevealed(false) }

    /// Discard the original content while keeping the mask visible.
    public func conceal() {
        setRevealed(false)
        let mask = withDisplay { $0 }
        replaceStr(mask)
    }

    public func insert(_ value: String) { update { $0.insert(value) } }

    @discardableResult public func key(
        _ event: KeyEvent, layout: ShapedText? = nil, platform: KeyPlatform = .current
    ) -> TextEdit.EditOutcome {
        update { $0.keyInOn(event, layout: layout, platform: platform) }
    }

    @discardableResult public func paste(_ value: String) -> TextEdit.EditOutcome {
        let previous = revision
        update { $0.paste(value) }
        return revision == previous ? .ignored : .modified
    }

    /// Secure fields cannot participate in an IME session.
    @discardableResult public func ime(_ event: Ime) -> TextEdit.EditOutcome { .ignored }

    private func resetEditor() {
        metadata.replaceText("")
        metadata.setSelectionRaw(anchor: len, cursor: len)
        isPristine = !isEmpty
        revision &+= 1
    }

    private func update<R>(_ action: (inout TextEdit) -> R) -> R {
        var edit = secureEdit()
        let result = action(&edit)
        store(edit)
        return result
    }

    internal func secureEdit() -> TextEdit {
        var edit = metadata
        bytes.exposeSecret { edit.setTextStorageRaw($0) }
        return edit
    }

    internal func store(_ value: TextEdit) {
        var edit = value
        edit.isSecure = true
        if !bytes.ctEqStr(edit.text) {
            bytes.replaceStr(edit.text)
            revision &+= 1
        }
        if edit.isRevealed != metadata.isRevealed { revision &+= 1 }
        isPristine = edit.isPristine
        edit.setTextStorageRaw("")
        metadata = edit
    }
}
