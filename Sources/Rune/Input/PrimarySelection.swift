import Foundation
import RuneMotion

/// Linux PRIMARY is independent of the regular clipboard, including its secret-copy timer
/// (`runtime/input/primary_selection.rs`, commit `e3e98b7d7`).
internal struct PrimarySelection {
    /// What the primary selection, while ours, is read from when asked for.
    enum Offer {
        case none
        /// The text selected, read as it was selected.
        case text(String)
        /// Selectable text reaching rows a virtual list hasn't built, read when asked for.
        case selection
        /// An app's own selection (`Tx.offerPrimarySelection`).
        case app((Any) -> String?)
    }

    var pending = false
    /// Key of the selection last claimed (UTF-8 hash for text, or path+ends for unmounted virtuals).
    var claimed: Int?
    var written: Int? {
        get { claimed }
        set { claimed = newValue }
    }
    var offer: Offer = .none
    /// Take the selection: the flush claims it from the backend without building unbuilt rows.
    var claim = false
    /// The backend's source for our claim, which a request for its text names.
    var source: UInt64?
    /// The text was asked for: the host builds it via `servePrimary()`.
    var wanted = false
    /// The text built for that request, for the flush to hand over; empty when there was none.
    var served: String?
    /// Eager write buffer kept populated for non-virtual `.text` offers (used by X11/arboard fallback).
    var write: String?
    var paste: String?
}

extension Runtime {
    private static func utf8Hash(_ text: String) -> Int {
        // String.hashValue normalizes composed/decomposed text. PRIMARY preserves UTF-8 bytes.
        var copy = text
        return copy.withUTF8 { bytes in
            var hasher = Hasher()
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
            return hasher.finalize()
        }
    }

    /// Another app took primary selection; clears our claim so a subsequent identical selection claims again.
    public func primarySelectionLost() {
        clipboardRouting.primary.claimed = nil
        clipboardRouting.primary.source = nil
        clipboardRouting.primary.claim = false; clipboardRouting.primary.wanted = false; clipboardRouting.primary.served = nil
    }

    /// Whether the focus is in, or under, a secure element.
    private func primaryFocusSecure() -> Bool {
        guard let path = focusedPath, var cur = nodeByPath[path] else { return false }
        while cur < flatNodes.count {
            if flatNodes[cur].el.isSecure { return true }
            guard let p = flatNodes[cur].parentIndex else { break }
            cur = p
        }
        return false
    }

    /// A key of what's selected, without building unbuilt virtual rows: a field's path and selected
    /// range, or selectable text's ends (`primary_selection_key`). `nil` when empty or secret.
    internal func primarySelectionKey() -> Int? {
        if let path = focusedPath, let el = focusedInputElement(at: path), let lens = el.handlers.activeEditLens(in: state) {
            if el.isSecure || primaryFocusSecure() { return nil }
            let edit = lens.get(state)
            if edit.isSecure { return nil }
            let range = edit.selectedUTF8Range
            guard !range.isEmpty else { return nil }
            var hasher = Hasher()
            hasher.combine("field")
            hasher.combine(path)
            hasher.combine(range.lowerBound)
            hasher.combine(range.upperBound)
            return hasher.finalize()
        }
        guard let s = selectionState.coordinator.phase.selection else { return nil }
        if s.anchor == s.focus && s.far == nil { return nil }
        var hasher = Hasher()
        hasher.combine("text")
        hasher.combine(s.path)
        hasher.combine(s.anchor)
        hasher.combine(s.focus)
        hasher.combine(s.far?.path)
        hasher.combine(s.betweenHash)
        hasher.combine(documentSelection(pieces: false)?.provider?.revision)
        return hasher.finalize()
    }

    /// What's selected, as the primary selection gives it (`primary_selection_text`).
    internal func primarySelectionText() -> String? {
        if let path = focusedPath, let el = focusedInputElement(at: path), let lens = el.handlers.activeEditLens(in: state) {
            guard !el.isSecure, !primaryFocusSecure() else { return nil }
            let edit = lens.get(state)
            guard !edit.isSecure else { return nil }
            let text = el._cold?.pillCopyTextLookup.map { edit.selectedWithPills($0) } ?? edit.selectedText
            return text.isEmpty ? nil : text
        }
        return primarySelectableText()
    }

    private func primarySelectableText() -> String? {
        if let document = documentSelection(pieces: false), let text = document.provider?.read(document.range) {
            return text.isEmpty ? nil : text
        }
        guard let text = selectedText(), !text.isEmpty else { return nil }
        return text
    }

    /// What's selected as the primary selection offers it, and its key (`primary_offer`).
    /// For selectable text reaching rows a virtual list hasn't built, keys by its ends and defers
    /// building rows until `servePrimary()`.
    private func primaryOffer() -> (key: Int, offer: PrimarySelection.Offer)? {
        let hasFocusedInput = focusedPath.flatMap { focusedInputElement(at: $0) } != nil
        if !hasFocusedInput && (selectionSpansUnmounted() || documentSelection(pieces: false)?.provider != nil) {
            guard let key = primarySelectionKey() else { return nil }
            return (key, .selection)
        }
        guard let text = primarySelectionText() else { return nil }
        return (Self.utf8Hash(text), .text(text))
    }

    internal func notePrimarySelection() {
        guard clipboardRouting.primary.pending else { return }
        clipboardRouting.primary.pending = false
        guard let (key, offer) = primaryOffer() else { return }
        guard key != clipboardRouting.primary.claimed else { return }
        clipboardRouting.primary.claimed = key
        clipboardRouting.primary.offer = offer
        clipboardRouting.primary.claim = true
        if case .text(let text) = offer {
            clipboardRouting.primary.write = text
        } else {
            clipboardRouting.primary.write = nil
        }
    }

    /// Claims the primary selection for an app's own selection (`Tx.offerPrimarySelection`).
    internal func offerPrimarySelection(_ provider: @escaping (Any) -> String?) {
        clipboardRouting.primary.claimed = primaryOffer()?.key
        clipboardRouting.primary.offer = .app(provider)
        clipboardRouting.primary.claim = true
        clipboardRouting.primary.write = nil
    }

    /// The backend's `source` was asked for its text: true when it matches this runtime's claim,
    /// marking `wanted = true` so the host builds it via `servePrimary()`.
    @discardableResult
    public func primaryTextWanted(source: UInt64) -> Bool {
        let ours = clipboardRouting.primary.source == source
        if ours { clipboardRouting.primary.wanted = true }
        return ours
    }

    /// Builds the text the primary selection was asked for from the currently active offer.
    @discardableResult
    public func servePrimary() -> String? {
        guard clipboardRouting.primary.wanted else { return nil }
        clipboardRouting.primary.wanted = false
        let text: String?
        switch clipboardRouting.primary.offer {
        case .none:
            text = nil
        case .text(let t):
            text = t
        case .selection:
            text = primarySelectableText()
        case .app(let provider):
            text = withTurnRead(provider)
        }
        let resolved = text ?? ""
        clipboardRouting.primary.served = resolved
        return resolved
    }

    internal func primaryPasteDown(at point: Vec2, now: Double) -> Bool {
        guard let target = primaryTargetPath(at: point), let i = nodeByPath[target],
              let idx = textboxInput(i), !subtreeExiting(idx), hoverAllowed(idx) else { return false }
        let node = flatNodes[idx]
        let path = node.path
        guard node.el.hasEditAccess, !node.el.isSecure, let lens = node.el.handlers.activeEditLens(in: state),
              !lens.get(state).isSecure else { return false }
        setFocus(path: path, keyboard: false, at: now)
        var edit = lens.get(state)
        let hit = textCaretHit(node: node, windowPos: point, edit: edit)
        edit.setCursor(hit, extendSelection: false)
        writeEdit(edit, through: lens, source: node.index)
        clipboardRouting.primary.paste = path
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    internal func queuePrimaryPaste(target: String, text: String) {
        guard !text.isEmpty else { return }
        clipboardRouting.replies.append((.paste(ClipboardContent(text), target: .some(target), primary: true), InputTime.arrival()))
    }
}
