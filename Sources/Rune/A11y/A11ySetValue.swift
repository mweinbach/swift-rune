import Foundation

// MARK: - Assistive SetValue & Text-Field Roles (`rune::a11y::{actions, node, roles}`)

/// Data an assistive client sends with an action request
/// (`accesskit::ActionData::Value` / `accesskit::ActionData::NumericValue`).
public enum AccessibilityActionValue: Sendable, Equatable {
    /// A new value for an editable text field (`ActionData::Value`).
    case text(String)
    /// A number for a stepped range such as a slider (`ActionData::NumericValue`).
    case number(Double)
    /// Directional scrolls default to pages. One item is 40 logical points.
    case scrollUnit(AccessibilityScrollUnit)
    /// Logical, nonnegative distances from the viewport's start edges.
    case scrollOffset(x: Double, y: Double)
}

public extension AccessibilityTreeBuilder {
    internal static func roleActivation(_ role: ElementRole, focusable: Bool) -> Bool {
        guard focusable else { return false }
        switch role {
        case .button, .checkbox, .switchControl, .radio, .tab, .menuItem, .menuItemCheckbox, .menuItemRadio:
            return true
        default:
            return false
        }
    }

    /// The role an editable text field reads as (`a11y/roles.rs`, commit faf055366): a secure field
    /// is always a password input (even on combobox/spinbutton), a searchbox stays a searchbox,
    /// combobox and spinbutton keep their roles, a field that is not single-line is a multi-line
    /// text input, else a text input.
    static func textFieldRole(secure: Bool, multiline: Bool, authoredRole: ElementRole = .textInput) -> ElementRole {
        if secure { return .passwordInput }
        if authoredRole == .searchbox { return .searchbox }
        if authoredRole == .combobox { return .combobox }
        if authoredRole == .spinbutton { return .spinbutton }
        return multiline ? .multilineTextInput : .textInput
    }

    /// Whether an element offers `SetValue` (`a11y/node.rs`, commits 5b4bf76d9, 7be8b01be, 09c3da724):
    /// an enabled non-read-only field with edit access does, an enabled `onSetValue` control with
    /// usable bounds (or no range) does, and an enabled `onStep` control with a usable positive step does.
    static func offersSetValue(
        enabled: Bool,
        editable: Bool,
        readOnly: Bool = false,
        steps: Bool,
        setsValue: Bool = false,
        range: A11yRange?
    ) -> Bool {
        guard enabled else { return false }
        if editable && !readOnly { return true }
        if setsValue && (range.map { $0.usableBounds() != nil } ?? true) { return true }
        if steps, let range, range.usableStep() != nil { return true }
        return false
    }

    /// Clamps a direct numeric `SetValue` target into `range.usableBounds()` (`a11y/actions.rs`,
    /// commits 5b4bf76d9 & 7be8b01be). Non-finite targets or unusable bounds return `nil`.
    static func setNumericValue(target: Double, range: A11yRange?) -> Double? {
        guard target.isFinite else { return nil }
        guard let range else { return target }
        guard let bounds = range.usableBounds() else { return nil }
        return min(max(target, bounds.min), bounds.max)
    }

    /// A number asked of a stepped range as that many steps from its value (`a11y/actions.rs`,
    /// commit 7be8b01be): ignores non-finite targets and unusable ranges (NaN/infinite bounds,
    /// `min > max`, non-finite value, or non-positive/non-finite step) instead of panicking in clamp.
    static func setValueSteps(target: Double, range: A11yRange?) -> Int? {
        guard target.isFinite, let range, let step = range.usableStep() else { return nil }
        let clamped = min(max(target, range.min), range.max)
        let raw = ((clamped - range.value) / step).rounded()
        guard !raw.isNaN else { return nil }
        let delta: Int
        if raw <= Double(Int32.min) {
            delta = Int(Int32.min)
        } else if raw >= Double(Int32.max) {
            delta = Int(Int32.max)
        } else {
            delta = Int(raw)
        }
        return delta == 0 ? nil : delta
    }

    /// Appends `action` once, as AccessKit's action set holds each action at most once.
    internal static func appendAction(_ action: AccessibilityAction, to actions: inout [AccessibilityAction]) {
        if !actions.contains(action) { actions.append(action) }
    }
}

/// Cold reference storage for rare Wave 1B accessibility attributes on `ElementA11yInput`.
/// Boxing these keeps `ElementA11yInput` / `ElementInfo` stack frames small during paint.
private final class ElementA11yWave1BExtra: @unchecked Sendable, Equatable {
    var setsValue = false
    var scrollAxes: ScrollAxes = []
    var rawRole: String?
    var explicitGroup = false
    var roleDescription: String?
    var ariaDisabled = false
    var multiselectable = false
    var required = false
    var hasPopup: HasPopup?
    var orientation: Orientation?
    var autoComplete: AutoComplete?
    var current: Current?
    var controls: String?
    var owns: String?
    var listStart: UInt64?
    var rowCount: Int?
    var columnCount: Int?
    var rowIndex: Int?
    var columnIndex: Int?
    var rowSpan: Int?
    var columnSpan: Int?
    var inputMode: InputMode?
    var autofill: Autofill?
    var liveRegion: LiveRegionPoliteness?
    var liveRegionOff = false
    var readOnly = false
    var helpWhenTruncated = false
    var customActions: [AccessibilityCustomAction] = []
    var hasSecondaryPress = false
    var hasActionDelegate = false
    var proxy: AccessibilityProxy?
    var hidden = false

    var isDefault: Bool {
        !setsValue && scrollAxes.isEmpty && rawRole == nil && !explicitGroup && roleDescription == nil &&
        !ariaDisabled && !multiselectable && !required && hasPopup == nil && orientation == nil &&
        autoComplete == nil && current == nil && controls == nil && owns == nil && listStart == nil &&
        rowCount == nil && columnCount == nil && rowIndex == nil && columnIndex == nil &&
        rowSpan == nil && columnSpan == nil &&
        inputMode == nil && autofill == nil && liveRegion == nil && !liveRegionOff && !readOnly &&
        !helpWhenTruncated && customActions.isEmpty && !hasSecondaryPress && !hasActionDelegate && proxy == nil && !hidden
    }

    static func == (lhs: ElementA11yWave1BExtra, rhs: ElementA11yWave1BExtra) -> Bool {
        lhs === rhs || (
            lhs.setsValue == rhs.setsValue &&
            lhs.scrollAxes == rhs.scrollAxes &&
            lhs.rawRole == rhs.rawRole &&
            lhs.explicitGroup == rhs.explicitGroup &&
            lhs.roleDescription == rhs.roleDescription &&
            lhs.ariaDisabled == rhs.ariaDisabled &&
            lhs.multiselectable == rhs.multiselectable &&
            lhs.required == rhs.required &&
            lhs.hasPopup == rhs.hasPopup &&
            lhs.orientation == rhs.orientation &&
            lhs.autoComplete == rhs.autoComplete &&
            lhs.current == rhs.current &&
            lhs.controls == rhs.controls &&
            lhs.owns == rhs.owns &&
            lhs.listStart == rhs.listStart &&
            lhs.rowCount == rhs.rowCount &&
            lhs.columnCount == rhs.columnCount &&
            lhs.rowIndex == rhs.rowIndex &&
            lhs.columnIndex == rhs.columnIndex &&
            lhs.rowSpan == rhs.rowSpan &&
            lhs.columnSpan == rhs.columnSpan &&
            lhs.inputMode == rhs.inputMode &&
            lhs.autofill == rhs.autofill &&
            lhs.liveRegion == rhs.liveRegion &&
            lhs.liveRegionOff == rhs.liveRegionOff &&
            lhs.readOnly == rhs.readOnly &&
            lhs.helpWhenTruncated == rhs.helpWhenTruncated &&
            lhs.customActions == rhs.customActions &&
            lhs.hasSecondaryPress == rhs.hasSecondaryPress &&
            lhs.hasActionDelegate == rhs.hasActionDelegate &&
            lhs.proxy == rhs.proxy && lhs.hidden == rhs.hidden
        )
    }

    @inline(never)
    static func capture<State>(_ el: El<State>, secure: Bool) -> ElementA11yWave1BExtra? {
        let cold = el._cold
        let setsValue = el.hasAuthoredHandlers && el.handlers.onSetValue != nil
        let scrollAxes = el.layout.scrollAxes
        let effLive = el.effectiveA11yLiveRegion
        let readOnly = el.a11yReadOnly || (el.hasEditLens && !el.hasEditAccess)
        let customActions = secure ? [] : el.resolvedCustomA11yActions.map(\.action)
        let hasSecondaryPress = (el.hasAuthoredHandlers && el.handlers.onSecondaryClick != nil) || cold?.imageMenu != nil
        let hasActionDelegate = el.a11yActionDelegate != nil
        let rawRole = el.a11yRawRole
        let explicitGroup = el.a11yExplicitGroup
        let roleDescription = secure ? nil : el.a11yRoleDescription
        let ariaDisabled = el.isAriaDisabled
        let multiselectable = cold?.a11yMultiselectable ?? false
        let required = cold?.a11yRequired ?? false
        let hasPopup = cold?.a11yHasPopup
        let orientation = cold?.a11yOrientation
        let autoComplete = cold?.a11yAutoComplete
        let current = cold?.a11yCurrent
        let controls = cold?.a11yControls
        let owns = cold?.a11yOwns
        let listStart = cold?.a11yListStart
        let rowCount = cold?.a11yRowCount
        let columnCount = cold?.a11yColumnCount
        let rowIndex = cold?.a11yRowIndex.map { max(1, $0) - 1 }
        let columnIndex = cold?.a11yColumnIndex.map { max(1, $0) - 1 }
        let rowSpan = el.a11yRowSpanValue
        let columnSpan = el.a11yColumnSpanValue
        let inputMode = cold?.inputMode
        let autofill = cold?.autofill
        let helpWhenTruncated = el.isHelpWhenTruncated
        let box = ElementA11yWave1BExtra()
        box.setsValue = setsValue
        box.proxy = cold?.a11yProxy
        box.hidden = el.layout.displayNone
        box.scrollAxes = scrollAxes
        box.rawRole = rawRole
        box.explicitGroup = explicitGroup
        box.roleDescription = roleDescription
        box.ariaDisabled = ariaDisabled
        box.multiselectable = multiselectable
        box.required = required
        box.hasPopup = hasPopup
        box.orientation = orientation
        box.autoComplete = autoComplete
        box.current = current
        box.controls = controls
        box.owns = owns
        box.listStart = listStart
        box.rowCount = rowCount
        box.columnCount = columnCount
        box.rowIndex = rowIndex
        box.columnIndex = columnIndex
        box.rowSpan = rowSpan
        box.columnSpan = columnSpan
        box.inputMode = inputMode
        box.autofill = autofill
        box.liveRegion = effLive?.politeness
        box.liveRegionOff = effLive == .off
        box.readOnly = readOnly
        box.helpWhenTruncated = helpWhenTruncated
        box.customActions = customActions
        box.hasSecondaryPress = hasSecondaryPress
        box.hasActionDelegate = hasActionDelegate
        return box.isDefault ? nil : box
    }
}

/// What the element-list tree (`AccessibilityTreeBuilder.project(elements:)`) needs of an element
/// to read its role and actions as the live tree does (`a11y/node.rs`).
public struct ElementA11yInput: Sendable, Equatable {
    /// It has an editor (`input.is_some()`).
    public var isInput: Bool
    /// Its editor takes edits (`input.access.is_some()`).
    public var editable: Bool
    /// It is a field that is not single-line (`RoleCtx::multiline`).
    public var multiline: Bool
    /// It has its own primary press handler (`on_press`).
    public var pressable: Bool
    /// It steps (`focus.step.is_some()`).
    public var steps: Bool
    internal var keepsControlContent = false
    internal var scrolls = false
    internal var isDefaultButton = false
    internal var labelledBy: String?
    internal var describedBy: String?
    internal var description: String?
    internal var positionInSet: Int?
    internal var sizeOfSet: Int?
    internal var modalMember: Bool?
    internal var explicitFocus = false
    internal var rolePressable = false
    internal var hasImage = false
    internal var hasTerminalGrid = false
    internal var explicitInert = false
    internal var isModal = false
    public var range: A11yRange?
    private var _extra: ElementA11yWave1BExtra?

    internal var setsValue: Bool { _extra?.setsValue ?? false }
    internal var scrollAxes: ScrollAxes { _extra?.scrollAxes ?? [] }
    internal var rawRole: String? { _extra?.rawRole }
    internal var explicitGroup: Bool { _extra?.explicitGroup ?? false }
    internal var roleDescription: String? { _extra?.roleDescription }
    internal var ariaDisabled: Bool { _extra?.ariaDisabled ?? false }
    internal var multiselectable: Bool { _extra?.multiselectable ?? false }
    internal var required: Bool { _extra?.required ?? false }
    internal var hasPopup: HasPopup? { _extra?.hasPopup }
    internal var orientation: Orientation? { _extra?.orientation }
    internal var autoComplete: AutoComplete? { _extra?.autoComplete }
    internal var current: Current? { _extra?.current }
    internal var controls: String? { _extra?.controls }
    internal var owns: String? { _extra?.owns }
    internal var listStart: UInt64? { _extra?.listStart }
    internal var rowCount: Int? { _extra?.rowCount }
    internal var columnCount: Int? { _extra?.columnCount }
    internal var rowIndex: Int? { _extra?.rowIndex }
    internal var columnIndex: Int? { _extra?.columnIndex }
    internal var rowSpan: Int? { _extra?.rowSpan }
    internal var columnSpan: Int? { _extra?.columnSpan }
    internal var inputMode: InputMode? { _extra?.inputMode }
    internal var autofill: Autofill? { _extra?.autofill }
    internal var liveRegion: LiveRegionPoliteness? { _extra?.liveRegion }
    internal var liveRegionOff: Bool { _extra?.liveRegionOff ?? false }
    internal var readOnly: Bool { _extra?.readOnly ?? false }
    internal var helpWhenTruncated: Bool { _extra?.helpWhenTruncated ?? false }
    internal var customActions: [AccessibilityCustomAction] { _extra?.customActions ?? [] }
    internal var hasSecondaryPress: Bool { _extra?.hasSecondaryPress ?? false }
    internal var proxy: AccessibilityProxy? { _extra?.proxy }
    internal var hidden: Bool { _extra?.hidden ?? false }
    internal var hasActionDelegate: Bool { _extra?.hasActionDelegate ?? false }

    public init(isInput: Bool, editable: Bool, multiline: Bool, pressable: Bool, steps: Bool, range: A11yRange?) {
        self.isInput = isInput
        self.editable = editable
        self.multiline = multiline
        self.pressable = pressable
        rolePressable = pressable
        self.steps = steps
        self.range = range
    }

    @inline(never)
    internal init<State>(_ el: El<State>, edit: TextEdit? = nil, modalMember: Bool? = nil) {
        self.init(el, edit: edit, modalMember: modalMember,
                  secure: el.isSecure || el.inheritsSecureText || edit?.isSecure == true)
    }

    /// ElementInfo is exported by diagnostics and can be reflected. Its auxiliary
    /// accessibility data must obey the same protection as the top-level fields.
    /// Live accessibility builds its announcements from the original element.
    @inline(never)
    internal init<State>(_ el: El<State>, edit: TextEdit? = nil, modalMember: Bool? = nil, secure: Bool) {
        self.init(
            isInput: el.handlers.editLens != nil,
            editable: el.hasEditAccess,
            multiline: edit?.multiline ?? el.isMultilineField,
            pressable: el.handlers.hasPress,
            steps: el.handlers.onStep != nil,
            range: el.effectiveA11yRange
        )
        let primaryHandler = el.a11yHasPrimaryHandler
        hasTerminalGrid = el.terminalGridPayload != nil
        keepsControlContent = primaryHandler || hasTerminalGrid || !el.textLinks.isEmpty
        scrolls = !el.layout.scrollAxes.isEmpty
        isDefaultButton = el.isDefaultButton && AccessibilityRoleRules.role(for: el, focusable: el.focusable && !el.a11yDisabled) == .button
        labelledBy = el.a11yLabelledBy
        describedBy = el.a11yDescribedBy
        description = secure ? nil : el.a11yDescription
        positionInSet = el.a11yPosInSet.map { max(1, $0.position) - 1 }
        sizeOfSet = el.a11yPosInSet?.size
        self.modalMember = modalMember
        explicitInert = el.isInert
        explicitFocus = el.explicitlyFocusable
        rolePressable = primaryHandler && !el.a11yOwnsKeys
        hasImage = el.pixelsPayload != nil || el.imagePayload != nil || el.surfacePayload != nil
        isModal = el.isModal
        _extra = ElementA11yWave1BExtra.capture(el, secure: secure)
    }
}

public extension El {
    /// Keeps the field's editor on screen but takes no edits through it, as an upstream field
    /// without `on_edit` (`Input::access == None`). Kit fields set this when disabled, as upstream
    /// `Edits::apply` leaves a disabled field's handlers off (`rune-kit/src/text_input.rs:102-110`).
    func withoutEditAccess(_ on: Bool = true) -> Self {
        var c = self
        c.editAccessWithheld = on
        return c
    }

    /// The field can be edited (`input.access.is_some()`).
    internal var hasEditAccess: Bool { hasEditLens && !editAccessWithheld }

    /// `RoleCtx::multiline` (`a11y/node.rs:31`): a field that is not `singleLine()`.
    internal var isMultilineField: Bool { hasEditLens && !isSingleLineInput }
}

public extension Runtime {
    /// Native paint defers accessibility records until a caller inspects the frame.
    /// Synthetic text ranges and departing nodes keep the records captured at paint.
    internal func completeNativeAccessibilityRecord(_ info: inout ElementInfo) {
        guard !info.exiting, let index = nodeByPath[info.path] else { return }
        let el = flatNodes[index].el
        var input = info.a11yInput ?? ElementA11yInput(el, secure: info.secure)
        input.modalMember = a11yModalMember(info.path)
        applyScopedModalA11yState(&input, path: info.path)
        info.a11yInput = input
        info.modalAncestor = a11yModalAncestor(info.path)
        // Link-bearing text delegates focus to its individual synthetic links.
        if linkBoxesByPath.isEmpty || linkBoxesByPath[info.path]?.isEmpty != false {
            info.focusable = !info.inert && canFocusIndex(index)
        }
        info.label = info.secure ? nil : el.a11yLabel
    }

    /// Asks what an assistive client would of the element keyed (or at path) `id`, with the data
    /// the request carries (`Runtime::accessibility_action(key, action, data)`). Returns whether
    /// anything ran. `setValue` and `setScrollOffset` require matching data.
    @discardableResult
    func accessibilityAction(
        _ id: String,
        _ action: AccessibilityAction,
        value: AccessibilityActionValue?,
        at now: Double = 0
    ) -> Bool {
        let handled: Bool
        if action.isViewportScroll {
            return performAccessibilityScroll(id, action: action, value: value, at: now)
        } else if action == .setValue {
            handled = performAccessibilitySetValue(id, value: value, at: now)
        } else {
            handled = performAccessibilityAction(id, action: action, at: now)
        }
        if handled { noteUnstampedInput() }
        return handled
    }

    /// Applies a reader's selection expressed in UTF-8 bytes of the field's value.
    /// Read-only fields keep selection/navigation (commit 09c3da724); secure and disabled fields reject it.
    @discardableResult
    func accessibilitySelectText(_ id: String, range: Range<Int>, at now: Double = 0) -> Bool {
        accessibilitySelectText(id, anchor: range.lowerBound, focus: range.upperBound, at: now)
    }

    /// Directional UTF-8 selection in the field's accessible, displayed value.
    @discardableResult
    func accessibilitySelectText(_ id: String, anchor: Int, focus: Int, at now: Double = 0) -> Bool {
        guard let i = a11yTargetIndex(id), a11yAllowed(i) else { return false }
        let el = flatNodes[i].el
        guard el._cold?.a11yProxy?.actions == nil else { return false }
        if el.isCaretBrowsingHost {
            let texts = caretBrowsingTexts(i)
            let focusedText = selectionState.coordinator.phase.selection.map { $0.far?.path ?? $0.path }
            guard let text = texts.first(where: { flatNodes[$0].path == focusedText }) ?? texts.first else { return false }
            let path = flatNodes[text].path
            return accessibilitySelectText(id, anchor: .init(path: path, byteOffset: anchor),
                                            focus: .init(path: path, byteOffset: focus), at: now)
        }
        guard !isNodeDisabled(i), el.hasEditAccess, !el.isSecure,
              let lens = el.handlers.editLens, !lens.get(state).isSecure else { return false }
        return a11yEdit(index: i, at: now) { edit in
            // A field showing concealed/replaced ranges exposes its visible text: the reader's
            // bytes are display bytes, mapped back to the model (`a11y/actions.rs`, 226090a5e).
            let saved = el.applyEditDisplayOverrides(to: &edit)
            let mapped = edit.modelSelection(forDisplayAnchor: anchor, focus: focus)
            edit.setSelectionRaw(anchor: mapped.anchor, cursor: mapped.focus)
            edit.snapToPills()
            edit.typingStyle = .inherited
            edit.caretColumn = .free
            edit.caretAffinity = .downstream
            edit.restoreDisplayTransforms(saved)
        }
    }

    /// Whether node `idx` is read-only via `El.readOnly(true)` on itself or an ancestor (`runtime/input/keys.rs::is_node_read_only`).
    internal func isNodeReadOnly(_ idx: Int) -> Bool {
        var walk: Int? = idx
        while let cur = walk, cur >= 0, cur < flatNodes.count {
            if flatNodes[cur].el.a11yReadOnly { return true }
            walk = flatNodes[cur].ancestorIndex
        }
        return false
    }

    /// Whether node `idx` is disabled via `El.disabled(true)` or `El.ariaDisabled(true)` on itself or an ancestor (`runtime/input/secondary.rs::node_disabled`).
    internal func isNodeDisabled(_ idx: Int) -> Bool {
        var walk: Int? = idx
        while let cur = walk, cur >= 0, cur < flatNodes.count {
            if flatNodes[cur].el.isA11yEffectivelyDisabled { return true }
            walk = flatNodes[cur].ancestorIndex
        }
        return false
    }

    /// Whether node `idx` is hard-disabled via `El.disabled(true)` on itself or an ancestor (blocks focus in addition to activation).
    internal func isNodeHardDisabled(_ idx: Int) -> Bool {
        var walk: Int? = idx
        while let cur = walk, cur >= 0, cur < flatNodes.count {
            if flatNodes[cur].el.a11yDisabled { return true }
            walk = flatNodes[cur].ancestorIndex
        }
        return false
    }

    /// Runs `SetValue` (`a11y/actions.rs`, commits 5b4bf76d9, 7be8b01be, 09c3da724, 23493b069):
    /// - Disabled (`disabled(true)` or `ariaDisabled(true)` on self or ancestor) controls reject `SetValue`.
    /// - An editable non-read-only field takes `.text(...)` and replaces its text through its editor.
    /// - A control with `El.onSetValue` takes `.number(...)` directly, clamped to usable bounds.
    /// - A control with `El.onStep` takes `.number(...)` as whole steps from its current value,
    ///   updating the mounted range value in place so repeated pre-commit `SetValue` requests do not stack.
    /// - Unhandled `SetValue` on non-read-only, non-range elements delegates to ancestor `El.onA11yAction`.
    @discardableResult
    internal func performAccessibilitySetValue(
        _ id: String,
        value: AccessibilityActionValue?,
        at now: Double
    ) -> Bool {
        guard let idx = a11yTargetIndex(id), a11yAllowed(idx) else { return false }
        let node = flatNodes[idx]
        guard node.el._cold?.a11yProxy?.actions == nil, !isNodeDisabled(idx) else { return false }
        let readOnly = isNodeReadOnly(idx)

        if node.el.hasEditAccess, !readOnly, case .text(let text)? = value {
            return a11yEdit(index: idx, at: now) { edit in
                // `e.set_selection(0, e.text.len()); e.paste(&value)`.
                edit.selectAll()
                edit.paste(text)
            }
        }
        if node.el.hasAuthoredHandlers, let onSetValue = node.el.handlers.onSetValue {
            guard case .number(let target)? = value,
                  let clamped = AccessibilityTreeBuilder.setNumericValue(target: target, range: node.el.effectiveA11yRange) else {
                return false
            }
            var tx = makeTx(at: now, source: idx)
            invokeInputHandler(&tx) { state, tx in onSetValue(&state, clamped, &tx) }
            applyTx(tx, at: now)
            dirtyCommit(at: now)
            return true
        }
        if node.el.hasAuthoredHandlers, let onStep = node.el.handlers.onStep {
            guard case .number(let target)? = value else { return false }
            let range = node.el.effectiveA11yRange
            guard let delta = AccessibilityTreeBuilder.setValueSteps(target: target, range: range) else {
                return false
            }
            if var updatedRange = range, let step = updatedRange.usableStep() {
                let stepped = min(max(updatedRange.value + Double(delta) * step, updatedRange.min), updatedRange.max)
                updatedRange.value = stepped
                flatNodes[idx].el.a11yRange = updatedRange
            }
            var tx = makeTx(at: now, source: idx)
            invokeInputHandler(&tx) { state, tx in onStep(&state, delta, &tx) }
            applyTx(tx, at: now)
            dirtyCommit(at: now)
            return true
        }
        if node.el.hasEditAccess && readOnly {
            return false
        }
        return dispatchDelegatedA11yAction(for: idx, action: .setValue, at: now)
    }

    /// Invokes a custom accessibility action registered via `El.a11yAction` / `El.onA11yAction`
    /// by its deterministic 32-bit FNV-1a `actionID` (commit ca29ccaaa). Custom actions never delegate.
    @discardableResult
    func accessibilityCustomAction(_ id: String, actionID: Int32, at now: Double = 0) -> Bool {
        guard let idx = a11yTargetIndex(id), a11yAllowed(idx) else { return false }
        let node = flatNodes[idx]
        guard !isNodeDisabled(idx) else { return false }
        guard let match = node.el.resolvedCustomA11yActions.first(where: { $0.action.id == actionID }) else {
            return false
        }
        var tx = makeTx(at: now, source: idx)
        invokeInputHandler(&tx) { state, tx in match.handler(&state, &tx) }
        applyTx(tx, at: now)
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Invokes a custom accessibility action registered via `El.a11yAction` / `El.onA11yAction`
    /// by its authored string `name` (commit ca29ccaaa).
    @discardableResult
    func accessibilityCustomAction(_ id: String, name: String, at now: Double = 0) -> Bool {
        guard let idx = a11yTargetIndex(id), a11yAllowed(idx) else { return false }
        let node = flatNodes[idx]
        guard !isNodeDisabled(idx) else { return false }
        guard let match = node.el.resolvedCustomA11yActions.first(where: { TextUTF8Key.equalBytes($0.action.name, name) }) else {
            return false
        }
        var tx = makeTx(at: now, source: idx)
        invokeInputHandler(&tx) { state, tx in match.handler(&state, &tx) }
        applyTx(tx, at: now)
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Nearest live, enabled, allowed strict ancestor of `idx` with `El.onA11yAction` delegate (commit 793c9eb0f).
    internal func a11yActionAncestor(of idx: Int) -> Int? {
        guard flatNodes.indices.contains(idx), !isNodeDisabled(idx) else { return nil }
        var walk = flatNodes[idx].ancestorIndex
        while let anc = walk, flatNodes.indices.contains(anc) {
            guard a11yAllowed(anc) else { return nil }
            let el = flatNodes[anc].el
            if !isNodeDisabled(anc) && el.a11yActionDelegate != nil {
                return anc
            }
            walk = flatNodes[anc].ancestorIndex
        }
        return nil
    }

    /// Dispatches an unhandled action on `idx` to enclosing enabled `El.onA11yAction` ancestor delegates,
    /// bubbling innermost-first until one returns `true` (commit 793c9eb0f).
    internal func dispatchDelegatedA11yAction(for idx: Int, action: AccessibilityAction, at now: Double) -> Bool {
        guard a11yAllowed(idx) else { return false }
        let targetNode = flatNodes[idx]
        guard !isNodeDisabled(idx) else { return false }
        var delegates: [ErasedA11yActionDelegate<State>] = []
        var walk = targetNode.ancestorIndex
        while let anc = walk, flatNodes.indices.contains(anc) {
            guard a11yAllowed(anc) else { break }
            let el = flatNodes[anc].el
            if !isNodeDisabled(anc), let delegate = el.a11yActionDelegate {
                delegates.append(delegate)
            }
            walk = flatNodes[anc].ancestorIndex
        }
        guard !delegates.isEmpty else { return false }
        let targetKey = targetNode.key ?? targetNode.path
        var tx = makeTx(at: now, source: idx)
        var handled = false
        for delegate in delegates {
            if invokeInputHandler(&tx, onFailure: true, { state, tx in delegate.handle(&state, targetKey, action, &tx) }) {
                handled = true
                break
            }
        }
        if handled {
            applyTx(tx, at: now)
            dirtyCommit(at: now, why: CommitWhy.input)
        }
        return handled
    }

    /// Native adapters send the full path. An author key remains available to direct callers.
    internal func a11yTargetIndex(_ id: String) -> Int? {
        if let index = nodeByPath[id] {
            if TextUTF8Key.equalBytes(flatNodes[index].path, id) { return index }
            // Swift.String can map two authored UTF-8 paths to the same dictionary slot.
            if let exact = flatNodes.firstIndex(where: { TextUTF8Key.equalBytes($0.path, id) }) { return exact }
        }
        return flatNodes.firstIndex(where: { matchesAuthoredKey($0.key, id) })
    }

    /// Whether an assistive action may reach node `idx` (`a11y_action`: `allowed(i)` — outside any
    /// inert subtree and inside the modal — and `!subtree_exiting(i)`).
    internal func a11yAllowed(_ idx: Int) -> Bool {
        guard idx >= 0, idx < flatNodes.count else { return false }
        let node = flatNodes[idx]
        if node.effectiveInert { return false }
        if activeModalPath != nil && !modalMemberPaths.contains(node.path) { return false }
        // `subtree_exiting(i)`: the node or an ancestor is animating out.
        var walk: Int? = idx
        while let cur = walk, cur >= 0, cur < flatNodes.count {
            let current = flatNodes[cur]
            if current.isHidden || scene.isExiting(current.nodeId) { return false }
            guard current.parentIndex == current.ancestorIndex else { return false }
            walk = current.ancestorIndex
        }
        return true
    }

    /// `pressable` in `a11y_action` / `a11y_node` (`a11y/actions.rs:43`, `node.rs:225`): the element
    /// has its own primary press handler (`El::on_press`, Swift `onClick` / `onClickPress`).
    internal func a11yPressable(_ el: El<State>) -> Bool {
        guard el.hasAuthoredHandlers else { return false }
        let handlers = el.handlers
        return handlers.hasPress
    }

    /// What a pointer or keyboard user can do to node `node`, as the tree advertises it
    /// (`a11y/node.rs`, commits 5b4bf76d9, 7be8b01be, 793c9eb0f, 23493b069, 09c3da724).
    internal func a11yNodeActions(
        _ node: FlatNode,
        resolvedRole: ElementRole? = nil,
        allowed: Bool = true,
        delegatedA11y: Bool = false,
        readOnly: Bool? = nil
    ) -> [AccessibilityAction] {
        let el = node.el
        guard allowed && !node.effectiveInert else { return [] }
        var actions: [AccessibilityAction] = []
        // `El.ariaDisabled` keeps `.focus` while gating activation actions behind `enabled`.
        let focusAllowed = !isNodeHardDisabled(node.index)
        let enabled = !isNodeDisabled(node.index)
        if focusAllowed && (el.focusable || (el.hasEditAccess && enabled)) {
            if el.focusable { actions.append(.focus) }
        }
        guard enabled else { return actions }

        let role = resolvedRole ?? el.role
        let steps = el.hasAuthoredHandlers && el.handlers.onStep != nil
        let setsValue = el.hasAuthoredHandlers && el.handlers.onSetValue != nil
        let isReadOnly = (readOnly ?? isNodeReadOnly(node.index)) || (el.hasEditLens && !el.hasEditAccess)
        let pressable = a11yPressable(el)
        if (el.hasAuthoredHandlers && el.handlers.onSecondaryClick != nil) || el._cold?.imageMenu != nil {
            AccessibilityTreeBuilder.appendAction(.showContextMenu, to: &actions)
        }
        let hasDelegatedClick = delegatedA11y && AccessibilityRoleRules.compositeItem(role)
        // Preserve activation for focusable Swift controls, but don't advertise a
        // synthetic click on a passive marker that supplies no activation target.
        if pressable || el.hasEditLens || hasDelegatedClick ||
           AccessibilityTreeBuilder.roleActivation(el.role, focusable: el.focusable) {
            AccessibilityTreeBuilder.appendAction(.press, to: &actions)
        }
        if let disclosure = AccessibilityAction.disclosure(expanded: el.a11yExpanded, pressable: pressable) {
            AccessibilityTreeBuilder.appendAction(disclosure, to: &actions)
        }
        if el.role == .slider || steps {
            AccessibilityTreeBuilder.appendAction(.increment, to: &actions)
            AccessibilityTreeBuilder.appendAction(.decrement, to: &actions)
        }
        if AccessibilityTreeBuilder.offersSetValue(
            enabled: enabled,
            editable: el.hasEditAccess,
            readOnly: isReadOnly,
            steps: steps,
            setsValue: setsValue,
            range: el.effectiveA11yRange
        ) {
            AccessibilityTreeBuilder.appendAction(.setValue, to: &actions)
        }
        return actions
    }

    /// Additional canonical dump action names beyond `AccessibilityAction` cases (`a11y/dump.rs::ACTIONS`).
    internal func a11yNodeExtraActions(_ node: FlatNode, allowed: Bool = true, isSecure: Bool = false,
                                      readOnly: Bool? = nil, xTravel: Float? = nil) -> [String] {
        let el = node.el
        let enabled = allowed && !isNodeDisabled(node.index) && !node.effectiveInert
        guard enabled else { return [] }
        var extra: [String] = []
        if !el.resolvedCustomA11yActions.isEmpty {
            extra.append("custom-action")
        }
        let isReadOnly = (readOnly ?? isNodeReadOnly(node.index)) || (el.hasEditLens && !el.hasEditAccess)
        if el.hasEditAccess {
            if !isReadOnly { extra.append("replace-selected-text") }
            if !isSecure { extra.append("set-text-selection") }
        } else if !isSecure, el.isCaretBrowsingHost {
            extra.append("set-text-selection")
        }
        if !el.layout.scrollAxes.isEmpty {
            if el.layout.scrollAxes.contains(.vertical) {
                extra.append("scroll-up")
                extra.append("scroll-down")
            }
            if el.layout.scrollAxes.contains(.horizontal), (xTravel ?? 0) > 0 {
                extra.append("scroll-left")
                extra.append("scroll-right")
            }
            extra.append("set-scroll-offset")
        }
        return extra
    }

    /// Whether `a11y_action` takes `action` on node `node` (`a11y/actions.rs`, commit 23493b069):
    /// disabled controls (`disabled(true)` or `ariaDisabled(true)` on self or ancestor) reject activation
    /// actions while `ariaDisabled(true)` still permits `.focus`.
    internal func a11yTakes(_ action: AccessibilityAction, on node: FlatNode) -> Bool {
        let el = node.el
        let enabled = !isNodeDisabled(node.index)
        switch action {
        // `(Click, None) if pressable` / `(Click, None) if input` (focus).
        case .press: return enabled && (a11yPressable(el) || el.handlers.editLens != nil)
        case .expand, .collapse:
            return enabled && action == AccessibilityAction.disclosure(expanded: el.a11yExpanded, pressable: a11yPressable(el))
        // `(Focus, None) if focusable`: `ariaDisabled` stays focusable when `focusable` is true.
        case .focus: return !isNodeHardDisabled(node.index) && (el.focusable || (enabled && el.hasEditAccess))
        // `(Increment | Decrement, None) if steps`.
        case .increment, .decrement: return enabled && el.handlers.onStep != nil
        case .setValue:
            return AccessibilityTreeBuilder.offersSetValue(
                enabled: enabled,
                editable: el.hasEditAccess,
                readOnly: isNodeReadOnly(node.index) || (el.hasEditLens && !el.hasEditAccess),
                steps: el.hasAuthoredHandlers && el.handlers.onStep != nil,
                setsValue: el.hasAuthoredHandlers && el.handlers.onSetValue != nil,
                range: el.effectiveA11yRange
            )
        case .showContextMenu: return enabled && (el.handlers.onSecondaryClick != nil || el._cold?.imageMenu != nil)
        case .scrollIntoView: return true
        case .scrollUp, .scrollDown, .scrollLeft, .scrollRight, .setScrollOffset:
            return a11yScrollEnabled(action, on: node)
        }
    }

    /// A keyboard focus move or a text field takes the selection's keyboard ownership.
    /// A pointer highlighting another row leaves the selection alone, and so does a menu item
    /// (a context menu opened over the selection acts on it, as a browser's does, `dbfc78698`).
    internal func assignFocusPath(_ path: String?, keyboard: Bool, selectAll: Bool? = nil) {
        if focusedPath != path {
            if selectAll ?? keyboard { selectAllForMovedFocus(path) }
            caretBlinkMachine.activity()
        }
        if let path, focusedPath != path, selectionState.coordinator.phase.selection != nil,
           keyboard || focusedInputElement(at: path)?.handlers.editLens != nil,
           !isMenuItemPath(path),
           let held = textSelection(), held.path != path, !caretBrowseOwnsSelection(at: path) {
            selectionState.edgeScroll.stop()
            clearTextSelectionPhase()
        }
        focusedPath = path
    }

    /// Moves focus to `path` (or clears it), as keyboard focus when `keyboard`
    /// (`Runtime::set_focus(path, keyboard)`): an open composition in the field left finishes, the
    /// IME resets, and kit fields hear the focus change.
    internal func setFocus(path: String?, keyboard: Bool, at now: Double, linkIndex: Int? = nil) {
        defer { notifyLinkFocus(at: now) }
        fillTextNearPath(path)
        if focusedPath == path {
            if let linkIndex {
                focusedLinkIndex = linkIndex
                syncFocusedLinkIndex()
            }
            let visible = keyboard && path != nil
            guard focusKeyboard != keyboard || focusVisible != visible else { return }
            inputMachines.focusMachine.step(.set(path: path, keyboard: keyboard))
            focusVisible = visible
            refreshFocusInteraction(at: now)
            return
        }
        let prevNode = focusedPath.flatMap(currentNodeIndex).map { flatNodes[$0] }
        if keyboard { selectAllForMovedFocus(path) }
        handleKitFocusTransition(prevNode: prevNode, newPath: path, at: now, newLink: linkIndex)
        finishPreeditIfNeeded(forPath: focusedPath, at: now)
        imeReset = true
        assignFocusPath(path, keyboard: keyboard, selectAll: false)
        focusedKey = path.flatMap(currentNodeIndex).flatMap { flatNodes[$0].key }
            ?? path.flatMap { virtualInputs[$0]?.key }
        focusedLinkIndex = linkIndex
        syncFocusedLinkIndex()
        inputMachines.focusMachine.step(.set(path: path, keyboard: keyboard))
        focusVisible = keyboard && path != nil
        blurredFocusPath = nil
        focusHandoff = false
        refreshFocusInteraction(at: now)
    }

    /// Focuses field `idx` (as a reader focuses it first) and edits the focused field through its
    /// editor (`a11y_edit` → `with_focused`): its change handlers run only when the text changed.
    internal func a11yEdit(index idx: Int, at now: Double, _ apply: (inout TextEdit) -> Void) -> Bool {
        guard flatNodes[idx].el._cold?.a11yProxy?.actions == nil else { return false }
        let path = flatNodes[idx].path
        if focusedPath != path { setFocus(path: path, keyboard: true, at: now) }
        guard let fp = focusedPath, TextUTF8Key.equalBytes(fp, path), currentNodeIndex(fp) == idx,
              let el = focusedInputElement(at: fp),
              el.hasEditAccess,
              let editLens = el.handlers.editLens else {
            return false
        }
        let prevEdit = editLens.get(state)
        var edit = prevEdit
        let stateRevealed = edit.isRevealed
        if el.isSecure && !edit.isSecure { edit.isSecure = true }
        if let rev = el.revealedOverride { edit.isRevealed = rev }
        apply(&edit)
        edit.isRevealed = stateRevealed
        if !TextUTF8Key.equalBytes(edit.text, prevEdit.text) {
            deliverInputEdit(el: el, previousEdit: prevEdit, newEdit: edit, editLens: editLens, at: now)
        } else {
            // The selection moved but nothing changed: no change handler (`with_focused`).
            writeEdit(edit, through: editLens, source: idx)
            pendingCaretFollow = true
            dirtyCommit(at: now)
        }
        return true
    }
}
