import Foundation

/// The Swift Android hosts use a BaseInputConnection with document-relative
/// UTF-16 selections. Keep the full mirror for its range editing and undo
/// behavior. The native-page stack uses AndroidImeWindow for batched edits.
struct AndroidNativeField: Encodable, Equatable {
    struct Mirror: Encodable, Equatable {
        let key: String
        let session: String
        let text: String
        let secure: Bool
        let app: Bool
        let anchor: Int
        let focus: Int

        static func == (a: Self, b: Self) -> Bool {
            a.key == b.key && a.session == b.session && a.secure == b.secure && a.app == b.app
                && a.anchor == b.anchor && a.focus == b.focus && a.text.utf8.elementsEqual(b.text.utf8)
        }
    }

    var mirror: Mirror?
    var multiline = false
    var inputType: Int32 = 0
    var imeOptions: Int32 = 0
    var autofillHint: String?
    var autofillOff = false
    var acceptsContent = false
    var boundsPx: [Int32]?
    var restart = false
    var fieldTap = false

    static func sample<State>(_ runtime: Runtime<State>) -> Self {
        if let owner = runtime.inputMachines.appImeOwner, runtime.inputMachines.appIme.isComposing {
            let app = runtime.mobileAppEditor().map { runtime.flatNodes[$0] }
            if app?.path != owner || app?.el.imePurposeValue == .password || runtime.mobileEditableField() != nil {
                runtime.inputMachines.compositionGeneration &+= 1
                if runtime.cancelMobileAppComposition(owner: owner, at: runtime.currentTime) {
                    runtime.waker.wake()
                }
            }
        }
        let editor = AndroidEditor.sample(from: runtime)
        guard let config = editor.config else { return Self() }
        var result = Self()
        if let field = runtime.mobileEditableField() {
            let edit = field.edit
            let secure = field.secure
            result.mirror = Mirror(
                key: field.path, session: runtime.androidInputSession, text: secure ? "" : edit.text,
                secure: secure, app: false,
                anchor: secure ? 0 : ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: edit.anchor),
                focus: secure ? 0 : ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: edit.cursor)
            )
            result.multiline = edit.multiline
        } else if let index = runtime.mobileAppEditor() {
            let node = runtime.flatNodes[index]
            result.mirror = Mirror(key: node.path, session: runtime.androidInputSession, text: "",
                                   secure: node.el.imePurposeValue == .password, app: true, anchor: 0, focus: 0)
            result.multiline = true
        } else {
            return result
        }
        result.inputType = config.inputType
        result.imeOptions = config.imeOptions
        result.acceptsContent = config.acceptsContent
        result.autofillHint = config.autofillHint
        result.autofillOff = config.autofillOff
        result.boundsPx = editor.boundsPx.map { [$0.x, $0.y, $0.z, $0.w] }
        result.restart = editor.reset
        result.fieldTap = editor.fieldTap
        return result
    }

    /// Restart and tap are pulses. Identical consecutive taps must be
    /// delivered, but clearing a pulse alone is not a document change.
    func persistent() -> Self {
        var result = self
        result.fieldTap = false
        result.restart = false
        return result
    }
}

struct AndroidNativeEdit: Decodable {
    var key: String?
    var session: String?
    var text: String?
    var expected: String?
    var base: Int?
    var anchor: Int?
    var focus: Int?
    var number: Double?
    var before, after: Int?
    var points: Bool?
    var hint: String?
}

extension Runtime {
    var androidInputSession: String {
        "\(keymapState.focusGeneration)-\(inputMachines.compositionGeneration)"
    }

    /// Validate native edits independently of the Java connection's lifetime.
    /// A frame preceding this callback may have replaced or disabled the field.
    @discardableResult
    func androidNativeEdit(_ operation: String, edit: AndroidNativeEdit, at now: Double) -> Bool {
        flushPendingCommitIfNeeded(at: now)
        guard let key = edit.key, edit.session == androidInputSession else { return false }
        guard let field = mobileEditableField() else {
            guard let index = mobileAppEditor(), flatNodes[index].path == key else { return false }
            switch operation {
            case "return": return keyDown(KeyEvent(key: .enter), at: now)
            case "secureInsert" where flatNodes[index].el.imePurposeValue == .password:
                guard let value = edit.text, !value.isEmpty else { return false }
                return keyDown(KeyEvent(key: .text(value)), at: now)
            case "appDelete", "secureDelete":
                let before = AndroidInput.clampDeleteCount(Int32(clamping: edit.before ?? 0))
                let after = AndroidInput.clampDeleteCount(Int32(clamping: edit.after ?? 0))
                return AndroidInput.applyTextInput(.deleteSurrounding(before: before, after: after), to: self, at: now)
            case "appCommit", "preedit":
                guard flatNodes[index].el.imePurposeValue != .password else { return false }
                let text = edit.text ?? ""
                let offset = ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: edit.focus ?? text.utf16.count)
                let event = operation == "appCommit" ? ImeEvent.commit(text) :
                    .preedit(text, cursorUTF8: offset..<offset, clauses: [])
                return mobileIme(event, appOwner: key, at: now)
            default: return false
            }
        }
        guard field.path == key, field.mode != .none else { return false }
        let el = flatNodes[field.index].el
        guard let lens = el.handlers.activeEditLens(in: state) else { return false }
        let value = field.edit
        switch operation {
        case "return":
            return keyDown(KeyEvent(key: .enter), at: now)
        case "secureInsert" where field.secure:
            guard let text = edit.text, !text.isEmpty else { return false }
            return keyDown(KeyEvent(key: .text(text)), at: now)
        case "secureDelete" where field.secure:
            guard let before = edit.before, let after = edit.after, before >= 0, after >= 0 else { return false }
            var changed = value
            changed.deleteAndroidSurrounding(before: before, after: after, codePoints: edit.points == true)
            if value != changed { deliverInputEdit(el: el, previousEdit: value, newEdit: changed, editLens: lens, at: now) }
            return true
        case "autofill":
            guard let hint = edit.hint, AndroidEditor.activeConfig(for: self)?.autofillHint == hint,
                  let text = edit.text, !text.isEmpty else { return false }
            var next = value
            next.cancelPreedit()
            next.setSelectionRaw(anchor: 0, cursor: value.text.utf8.count)
            next.insertUser(text)
            if !next.text.utf8.elementsEqual(value.text.utf8) {
                deliverInputEdit(el: el, previousEdit: value, newEdit: next, editLens: lens, at: now)
            } else if value.preedit != nil || next.cursor != value.cursor || next.anchor != value.anchor {
                writeEdit(next, through: lens, path: key)
                dirtyCommit(at: now, why: CommitWhy.input)
            }
            return true
        case "preedit" where !field.secure:
            let text = edit.text ?? ""
            let cursor = ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: edit.focus ?? text.utf16.count)
            if text.isEmpty && value.preedit == nil { return true }
            return mobileIme(.preedit(text, cursorUTF8: cursor..<cursor, clauses: []), at: now)
        case "edit", "selection":
            guard !field.secure, let expected = edit.expected, edit.base == 0,
                  value.text.utf8.elementsEqual(expected.utf8),
                  let anchor = edit.anchor, let focus = edit.focus else { return false }
            if value.preedit != nil { _ = applyImeToFocusedField(.preedit("", cursorUTF8: nil, clauses: []), at: now) }
            return applyNativeFieldChange(key: key, base: 0, expected: expected,
                text: operation == "edit" ? edit.text : nil, anchor: anchor, focus: focus, at: now)
        default: return false
        }
    }
}
