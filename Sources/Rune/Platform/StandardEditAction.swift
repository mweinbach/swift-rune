// crates/rune/src/native_menu/{edit_actions,mod}.rs
public enum StandardEditAction: String, Sendable, Hashable, CaseIterable {
    case smartQuotes = "edit.substitutions.smart-quotes"
    case smartDashes = "edit.substitutions.smart-dashes"
    case textReplacement = "edit.substitutions.text-replacement"
    case checkSpellingWhileTyping = "edit.spelling.check-while-typing"

    public var id: String { rawValue }

    public var selector: String {
        switch self {
        case .smartQuotes: return "toggleAutomaticQuoteSubstitution:"
        case .smartDashes: return "toggleAutomaticDashSubstitution:"
        case .textReplacement: return "toggleAutomaticTextReplacement:"
        case .checkSpellingWhileTyping: return "toggleContinuousSpellChecking:"
        }
    }

    public static func fromSelector(_ selector: String) -> Self? {
        Self.allCases.first { $0.selector == selector }
    }

    public var label: RuneLabel {
        switch self {
        case .smartQuotes: return .smartQuotes
        case .smartDashes: return .smartDashes
        case .textReplacement: return .textReplacement
        case .checkSpellingWhileTyping: return .checkSpellingWhileTyping
        }
    }

    /// Returns the new check state. Spell checking belongs to the editor
    /// and has no corresponding text substitution.
    @discardableResult
    public func toggleSubstitutions(_ preferences: inout TextSubstitutions) -> Bool? {
        switch self {
        case .smartQuotes:
            preferences.smartQuotes.toggle()
            return preferences.smartQuotes
        case .smartDashes:
            preferences.smartDashes.toggle()
            return preferences.smartDashes
        case .textReplacement:
            preferences.textReplacement.toggle()
            return preferences.textReplacement
        case .checkSpellingWhileTyping:
            return nil
        }
    }
}

/// Retain an action independently of the declarative menu tree. The caller
/// of a detached action is responsible for validating the current menu.
public struct MenuItemAction<State> {
    fileprivate let action: (inout State, inout Tx) -> Void

    public func call(_ state: inout State, _ tx: inout Tx) {
        action(&state, &tx)
    }

    public func callAsFunction(_ state: inout State, _ tx: inout Tx) {
        call(&state, &tx)
    }
}

public extension NativeMenuItem {
    var itemId: String { id }
    var afterAnchor: String? { afterId }
    var isKeysFirst: Bool { keysFirst }
    var isEnabled: Bool { enabled }
    var isChecked: Bool { checked }
    var isAbout: Bool { replacesAbout }
    var children: [Self]? { submenuItems }
    /// The existing Swift action property also holds empty callbacks for
    /// structural items. This accessor returns only actionable entries.
    var actionHandle: MenuItemAction<State>? {
        isSeparator || isSubmenu ? nil : MenuItemAction(action: action)
    }

    @discardableResult
    func invoke(_ state: inout State, _ tx: inout Tx) -> Bool {
        guard enabled, let action = actionHandle else { return false }
        action(&state, &tx)
        return true
    }

    static func standardEditAction(_ kind: StandardEditAction, checked: Bool,
                                   onToggle: @escaping (inout State, inout Tx) -> Void) -> Self {
        Self(id: kind.id, title: RuneLabels.shared.label(for: kind.label),
             checked: checked, action: onToggle)
    }

    static func substitutionsSubmenu(
        _ preferences: TextSubstitutions,
        onToggle: @escaping (inout State, StandardEditAction, inout Tx) -> Void
    ) -> Self {
        func item(_ kind: StandardEditAction, _ checked: Bool) -> Self {
            .standardEditAction(kind, checked: checked) { state, tx in onToggle(&state, kind, &tx) }
        }
        return .submenu(id: "edit.substitutions", title: RuneLabels.shared.label(for: .substitutions),
                        location: .named("Edit"), items: [
                            item(.smartQuotes, preferences.smartQuotes),
                            item(.smartDashes, preferences.smartDashes),
                            item(.textReplacement, preferences.textReplacement)
                        ])
    }

    static func spellingSubmenu(checkWhileTyping: Bool,
                                onToggle: @escaping (inout State, inout Tx) -> Void) -> Self {
        .submenu(id: "edit.spelling", title: RuneLabels.shared.label(for: .spellingAndGrammar),
                 location: .named("Edit"), items: [
                    .standardEditAction(.checkSpellingWhileTyping, checked: checkWhileTyping, onToggle: onToggle)
                 ])
    }
}
