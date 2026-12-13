#if canImport(UIKit) && os(iOS)
import UIKit

/// The public Rune view implements UITextInput for embedding. Giving it
/// first responder status would summon the software keyboard. A zero-sized
/// child forwards unhandled hardware presses along the normal responder chain.
@MainActor
final class IOSHardwareResponder: UIView {
    override var canBecomeFirstResponder: Bool { true }
}

extension RuneIOSView {
    func reclaimHardwareResponder() {
        guard window != nil, lifetime.isWakeAlive, !isFirstResponder,
              keyboardResponder?.isFirstResponder != true, !hardwareResponder.isFirstResponder else { return }
        if hardwareResponder.superview == nil { addSubview(hardwareResponder) }
        _ = hardwareResponder.becomeFirstResponder()
    }

    func syncKeyboardSession(at now: Double) {
        let dismiss = runtime.takeKeyboardDismissRequest()
        let sample = runtime.iosKeyboardSample()
        var update = keyboardSession.sync(sample, fieldTap: runtime.takeFieldTap())
        if dismiss, let effect = keyboardSession.dismissActive() { update.effects.append(effect) }
        applyKeyboardUpdate(update, at: now)
    }

    func closeKeyboardSession() {
        let update = keyboardSession.sync(nil)
        applyKeyboardUpdate(update, at: nowSeconds())
    }

    private func applyKeyboardUpdate(_ update: IOSKeyboardSession.Update, at now: Double) {
        // Responder changes can synchronously call back into UITextInput.
        // Install the new identity first, keep the old view attached until
        // the handoff finishes, and never hold a mutable session borrow.
        var retired: IOSKeyboardResponder<State>?
        var reclaim = false
        for effect in update.effects {
            switch effect {
            case .retire(let id, let resign):
                guard keyboardResponder?.id == id else { continue }
                retired = keyboardResponder
                keyboardResponder = nil
                isSecureTextEntry = false
                if resign, let retired, retired.isFirstResponder {
                    reclaim = retired.resignFirstResponder()
                }
            case .open(let id, let traits):
                guard keyboardSession.active?.id == id else { continue }
                let responder = IOSKeyboardResponder(host: self, id: id, traits: traits)
                keyboardResponder = responder
                isSecureTextEntry = traits.secure
                addSubview(responder)
                _ = responder.becomeFirstResponder()
            case .dismiss(let id):
                if let keyboardResponder, keyboardResponder.id == id, keyboardResponder.isFirstResponder {
                    reclaim = keyboardResponder.resignFirstResponder()
                }
            case .reopen(let id):
                if keyboardResponder?.id == id { _ = keyboardResponder?.becomeFirstResponder() }
            case .notify(let id):
                if keyboardResponder?.id == id { keyboardResponder?.documentChanged() }
            case .reload(let id, let traits):
                if keyboardResponder?.id == id { keyboardResponder?.reload(traits) }
            }
        }
        retired?.removeFromSuperview()
        if reclaim { reclaimHardwareResponder() }
        if let old = update.closed, runtime.closeIOSKeyboard(old, at: now) { runtime.waker.wake() }
    }
}

/// A dedicated, zero-sized first responder for each input session. The
/// owning Rune view continues to handle hit tests, menus and physical keys.
/// Delayed messages to a detached responder have no route to a new field.
@MainActor
final class IOSKeyboardResponder<State>: UIView, UITextInput {
    let id: IOSKeyboardToken
    private weak var host: RuneIOSView<State>?
    weak var inputDelegate: (any UITextInputDelegate)?
    var markedTextStyle: [NSAttributedString.Key: Any]?
    private lazy var stringTokenizer = UITextInputStringTokenizer(textInput: self)
    var tokenizer: any UITextInputTokenizer { stringTokenizer }

    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var autocorrectionType: UITextAutocorrectionType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var spellCheckingType: UITextSpellCheckingType = .default
    var smartQuotesType: UITextSmartQuotesType = .default
    var smartDashesType: UITextSmartDashesType = .default
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .default
    var isSecureTextEntry = false
    var enablesReturnKeyAutomatically = false
    var textContentType: UITextContentType!

    init(host: RuneIOSView<State>, id: IOSKeyboardToken, traits: IOSKeyboardTraits) {
        self.host = host
        self.id = id
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        apply(traits)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func apply(_ traits: IOSKeyboardTraits) {
        keyboardType = UIKeyboardType(rawValue: traits.keyboard.rawValue) ?? .default
        returnKeyType = UIReturnKeyType(rawValue: traits.returnKey.rawValue) ?? .default
        autocorrectionType = traits.corrections ? .default : .no
        autocapitalizationType = traits.capitalizeSentences ? .sentences : .none
        spellCheckingType = traits.corrections ? .default : .no
        smartQuotesType = traits.corrections ? .default : .no
        smartDashesType = traits.corrections ? .default : .no
        smartInsertDeleteType = traits.corrections ? .default : .no
        isSecureTextEntry = traits.secure
        textContentType = traits.autofill?.iosContentType
    }

    func reload(_ traits: IOSKeyboardTraits) {
        apply(traits)
        if isFirstResponder { reloadInputViews() }
    }

    func documentChanged() {
        guard let delegate = inputDelegate else { return }
        delegate.selectionWillChange(self)
        delegate.textWillChange(self)
        delegate.textDidChange(self)
        delegate.selectionDidChange(self)
    }

    private var owner: RuneIOSView<State>? {
        guard let host, host.keyboardResponder === self, host.lifetime.isWakeAlive,
              let session = host.keyboardSession.active, session.id == id, !session.dismissed,
              let live = host.runtime.iosKeyboardSample(includeText: false),
              live.target == session.target, live.traits.secure == session.traits.secure else { return nil }
        return host
    }

    private var doc: IOSTextDocument? { owner?.keyboardSession.active?.document }

    override var canBecomeFirstResponder: Bool { owner != nil }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if let host, let target = host.keyboardSession.resigned(id) {
            _ = host.runtime.closeIOSKeyboard(target, at: host.nowSeconds())
            host.invalidateFrame()
        }
        return true
    }

    private func mutate(_ change: (inout IOSTextDocument) -> [IOSTextDocument.Edit]) {
        guard let host = owner, let delivery = host.keyboardSession.mutate(id, change) else { return }
        if !delivery.edits.isEmpty {
            let now = host.nowSeconds()
            _ = host.runtime.hostInput(.keyPress) { host.runtime.deliverIOSKeyboard(delivery, at: now) }
            host.invalidateFrame()
        }
        if let traits = delivery.reload, host.keyboardResponder === self { reload(traits) }
    }

    var hasText: Bool { doc?.hasText ?? false }
    func insertText(_ text: String) { mutate { $0.insert(text) } }
    func deleteBackward() { mutate { $0.deleteBackward() } }

    private func position(_ offset: Int) -> RuneTextPosition { RuneTextPosition(offset: offset, session: id) }
    private func range(_ offsets: Range<Int>) -> RuneTextRange { RuneTextRange(range: offsets, session: id) }

    private func read(_ range: UITextRange?) -> Range<Int>? {
        guard let value = range as? RuneTextRange, value.session == id, owner != nil else { return nil }
        return value.range
    }

    private func read(_ position: UITextPosition) -> Int? {
        guard let value = position as? RuneTextPosition, value.session == id, owner != nil else { return nil }
        return value.offset
    }

    var beginningOfDocument: UITextPosition { position(0) }
    var endOfDocument: UITextPosition { position(doc?.length ?? 0) }
    var selectedTextRange: UITextRange? {
        get { doc.map { range($0.selectedUTF16) } }
        set {
            guard let next = read(newValue) else { return }
            mutate { $0.select(next) }
        }
    }

    var markedTextRange: UITextRange? { doc?.markedUTF16.map(range) }

    func text(in range: UITextRange) -> String? {
        guard let offsets = read(range), let doc, doc.kind != .secure else { return nil }
        return doc.substring(offsets)
    }

    func replace(_ range: UITextRange, withText text: String) {
        guard let offsets = read(range) else { return }
        mutate { $0.replace(offsets, with: text) }
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        mutate { $0.setMarked(markedText ?? "", selectionUTF16: selectedRange) }
    }

    func unmarkText() { mutate { $0.unmark() } }

    func textRange(from start: UITextPosition, to end: UITextPosition) -> UITextRange? {
        guard let a = read(start), let b = read(end) else { return nil }
        return range(min(a, b)..<max(a, b))
    }

    func position(from original: UITextPosition, offset: Int) -> UITextPosition? {
        guard let from = read(original), let next = doc?.position(from: from, delta: offset) else { return nil }
        return position(next)
    }

    func position(from original: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left, .up: return offset == Int.min ? nil : position(from: original, offset: -offset)
        case .right, .down: return position(from: original, offset: offset)
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let a = read(position), let b = read(other) else { return .orderedSame }
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    }

    func offset(from: UITextPosition, to other: UITextPosition) -> Int {
        guard let a = read(from), let b = read(other) else { return 0 }
        return b - a
    }

    func position(within value: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let r = read(value) else { return nil }
        return position(direction == .left || direction == .up ? r.lowerBound : r.upperBound)
    }

    func characterRange(byExtending value: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let raw = read(value), let count = doc?.length else { return nil }
        let p = min(count, raw)
        return range(direction == .left || direction == .up ? 0..<p : p..<count)
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .natural
    }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // Rune's shaped field lines use whole-document UTF-16 positions. Only
    // plain fields expose a surrounding paragraph to this responder.
    private var origin: Int {
        guard let doc, doc.kind == .field, doc.baseStart > 0,
              let field = owner?.runtime.mobileEditableField(), !field.secure else { return 0 }
        return ImeUTF16Bridge.utf16Offset(in: field.edit.text, fromUTF8Offset: doc.baseStart)
    }

    private func absolute(_ value: UITextRange) -> RuneTextRange? {
        guard let r = read(value), let doc else { return nil }
        let base = origin, count = doc.length
        return RuneTextRange(range: (base + min(count, r.lowerBound))..<(base + min(count, r.upperBound)))
    }

    func firstRect(for range: UITextRange) -> CGRect {
        guard let absolute = absolute(range) else { return .zero }
        return owner?.firstRect(for: absolute) ?? .zero
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        guard let offset = read(position), let doc else { return .zero }
        let p = RuneTextPosition(offset: origin + min(doc.length, offset))
        return owner?.caretRect(for: p) ?? .zero
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let absolute = absolute(range) else { return [] }
        return owner?.selectionRects(for: absolute) ?? []
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        guard let doc, let raw = owner?.closestPosition(to: point) as? RuneTextPosition else { return nil }
        return position(max(0, min(raw.offset - origin, doc.length)))
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let doc, let absolute = absolute(range),
              let raw = owner?.closestPosition(to: point, within: absolute) as? RuneTextPosition else { return nil }
        return position(max(0, min(raw.offset - origin, doc.length)))
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let doc, let hit = owner?.characterRange(at: point) as? RuneTextRange else { return nil }
        let base = origin
        let lo = max(0, hit.range.lowerBound - base)
        let hi = min(doc.length, hit.range.upperBound - base)
        return lo < hi ? range(lo..<hi) : nil
    }

    func beginFloatingCursor(at point: CGPoint) { owner?.beginFloatingCursor(at: point) }
    func updateFloatingCursor(at point: CGPoint) { owner?.updateFloatingCursor(at: point) }
    func endFloatingCursor() { owner?.endFloatingCursor() }
}

private extension Autofill {
    var iosContentType: UITextContentType? {
        switch self {
        case .off: nil
        case .username: .username
        case .email: .emailAddress
        case .currentPassword: .password
        case .newPassword: .newPassword
        case .oneTimeCode: .oneTimeCode
        case .name: .name
        case .givenName: .givenName
        case .familyName: .familyName
        case .organization: .organizationName
        case .tel: .telephoneNumber
        case .url: .URL
        case .streetAddress: .fullStreetAddress
        case .postalCode: .postalCode
        case .country: .countryName
        }
    }
}
#endif
