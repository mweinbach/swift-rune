import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/{mod,controls}.rs` plus the newly public `lib.rs`
// utilities (`Acts`, `over`, `press_over`) from upstream `1dcbb2c30`.

/// Composable headless behavioural primitives and reusable interaction utilities
/// (`rune_kit::headless`).
///
/// Everything in `Headless` is decoupled from `Kit`'s default visual chrome: apps building custom
/// design systems supply any `El` appearance while reusing WAI-ARIA roles and attributes,
/// disabled-safe handler wiring, roving keyboard navigation, floating placement math, disclosure
/// state machines, and outside-press / Escape dismissal.
///
/// Styled components in `RuneKit` remain unchanged and share the underlying utilities (such as
/// `KitListNav`, `Grip`, `ButtonSkin`, `Acts`, and `Kit` visual-state helpers).
public enum Headless {
    public typealias Grip<T: Sendable> = RuneKit.Grip<T>
    public typealias DisclosurePhase = RuneKit.DisclosurePhase
    public typealias DisclosureEvent = RuneKit.DisclosureEvent
    public typealias DisclosureEffect = RuneKit.DisclosureEffect
    public typealias DisclosureState = RuneKit.DisclosureState
    public typealias Dismiss<State> = RuneKit.Dismiss<State>
    public typealias FloatingPlacement = RuneKit.FloatingPlacement
    public typealias FloatingRect = RuneKit.FloatingRect
    public typealias ListNav = RuneKit.ListNav
    public typealias RovingAxis = RuneKit.RovingAxis
    public typealias RovingFocus = RuneKit.RovingFocus
    public typealias RovingOutcome = RuneKit.RovingOutcome

    /// Default viewport margin in points (`headless::DEFAULT_MARGIN`).
    public static let defaultMargin: Float = FloatingPlacement.defaultMargin
}

// MARK: - Public lib.rs utilities

/// Handlers collected by a builder and attached to its root once built, unless disabled
/// (`rune_kit::Acts`).
public struct Acts<State> {
    private var list: [(El<State>) -> El<State>] = []

    /// Creates an empty handler collection.
    public init() {}

    /// Returns whether no handlers have been registered.
    public var isEmpty: Bool { list.isEmpty }

    /// Queues a state-typed press handler.
    public mutating func press(_ f: @escaping (inout State) -> Void) {
        list.append { e in e.onClick(f) }
    }

    /// Queues a state-typed press handler receiving `Tx`.
    public mutating func pressTx(_ f: @escaping (inout State, inout Tx) -> Void) {
        list.append { e in e.onClick(f) }
    }

    /// Queues a state-independent press handler receiving `Tx`.
    public mutating func pressTxAny(_ f: @escaping (inout Tx) -> Void) {
        let handler: (inout State, inout Tx) -> Void = { _, tx in f(&tx) }
        list.append { e in e.onClick(handler) }
    }

    /// Attaches all queued handlers to `e` when `enabled` is true; drops them when disabled.
    public func apply(_ e: El<State>, enabled: Bool) -> El<State> {
        guard enabled else { return e }
        var out = e
        for f in list {
            out = f(out)
        }
        return out
    }
}

/// Source-over of straight-alpha colours (for forced states and static layering), mixed as the
/// window blends the same layers (`rune_kit::over`).
public func over(_ top: Color, _ bottom: Color) -> Color {
    kitOver(top, bottom)
}

/// The press overlay that, composited over the hover overlay the runtime already shows, gives
/// `pressed` over the fill (`rune_kit::press_over`).
public func pressOver(_ hover: Color, _ pressed: Color) -> Color {
    kitPressOver(hover, pressed)
}

// MARK: - Role helper

extension Headless {
    /// Maps an upstream ARIA role string to the closest `ElementRole`.
    ///
    /// TODO(core API): `"tabpanel"` has no `ElementRole` case in `Sources/Rune` yet; it maps to
    /// `.group` until `ElementRole.tabPanel` (or a public `El.role(_ rawRole: String)`) exists.
    internal static func elementRole(_ raw: String) -> ElementRole {
        switch raw {
        case "button": .button
        case "switch": .switchControl
        case "checkbox": .checkbox
        case "region": .region
        case "group": .group
        case "listbox": .listbox
        case "option": .option
        case "menu": .menu
        case "menuitem": .menuItem
        case "tablist": .tabList
        case "tab": .tab
        case "dialog": .dialog
        case "alertdialog": .alertDialog
        case "tooltip": .tooltip
        case "tabpanel": .group
        default: ElementRole(rawValue: raw) ?? .group
        }
    }
}

// MARK: - Headless controls (`headless/controls.rs`)

extension Headless {
    /// Headless button wrapping an arbitrary visual `El` with `role="button"`, focusability,
    /// keyboard activation (`Space` and optional `Enter`), ARIA states (`aria-expanded`,
    /// `aria-pressed`, `aria-controls`, `aria-haspopup`), and disabled-safe press handling
    /// (`headless::Button`).
    public struct Button<State> {
        private var content: El<State>
        private var labelText: String?
        private var descriptionText: String?
        private var shortcutText: String?
        private var expandedValue: Bool?
        private var pressedValue: Bool?
        private var controlsKey: String?
        private var hasPopupValue: HasPopup?
        private var disabledValue: Bool = false
        private var ariaDisabledValue: Bool = false
        private var returnActivates: Bool = true
        internal var acts = Acts<State>()

        /// Wraps `content` with headless button behaviour and ARIA semantics.
        public init(_ content: El<State>) {
            self.content = content
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Accessible name (`aria-label`).
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Accessible description (`aria-description`).
        public func description(_ desc: String) -> Self { with { $0.descriptionText = desc } }

        /// Shortcut hint exposed to assistive technology (accepts display text or accelerator syntax).
        public func shortcut(_ shortcut: String) -> Self { with { $0.shortcutText = kitNonblank(shortcut) } }

        /// Disclosure / popup open state (`aria-expanded`).
        public func expanded(_ open: Bool) -> Self { with { $0.expandedValue = open } }

        /// Toggle button pressed state (`aria-pressed`).
        public func pressed(_ pressed: Bool) -> Self { with { $0.pressedValue = pressed } }

        /// Key of the element controlled by this button (`aria-controls`).
        public func controls(_ key: String) -> Self { with { $0.controlsKey = kitNonblank(key) } }

        /// Kind of popup triggered by this button (`aria-haspopup`).
        public func hasPopup(_ kind: HasPopup) -> Self { with { $0.hasPopupValue = kind } }

        /// Hard-disables the button: removes it from Tab order, marks it disabled to assistive
        /// technology, and drops press handlers.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Marks the button `aria-disabled` while keeping it focusable (WAI-ARIA focusable disabled
        /// pattern), still dropping press handlers.
        public func ariaDisabled(_ disabled: Bool) -> Self { with { $0.ariaDisabledValue = disabled } }

        /// Whether `Enter` activates this button while focused in addition to `Space` (default `true`).
        public func pressOnReturn(_ enabled: Bool) -> Self { with { $0.returnActivates = enabled } }

        /// Press handler (invoked on click, `Space`, and `Enter` when enabled).
        public func onPress(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }

        /// Press handler receiving `Tx`.
        public func onPressTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

        /// State-independent press handler.
        public func onPressTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }

        /// Returns the caller's `El` decorated with headless button behaviour and ARIA attributes.
        public func build() -> El<State> {
            let interactive = !disabledValue && !ariaDisabledValue
            var e = content.role(.button)
            if let labelText { e = e.label(labelText) }
            if let descriptionText { e = e.description(descriptionText) }
            if let sc = shortcutText.map(formatActionShortcut), !sc.isEmpty { e = e.shortcutHint(sc) }
            if let expandedValue { e = e.expanded(expandedValue) }
            if let pressedValue { e = e.checked(pressedValue) }
            if let controlsKey { e = e.controls(controlsKey) }
            if let hasPopupValue { e = e.hasPopup(hasPopupValue) }
            if disabledValue {
                e = e.focusable(false).disabled(true)
            } else if ariaDisabledValue {
                e = e.focusable(true).ariaDisabled(true)
            } else {
                e = e.focusable(true).disabled(false)
                if returnActivates {
                    e = e.pressOnReturn()
                }
            }
            return acts.apply(e, enabled: interactive)
        }
    }

    /// Headless toggle button (`role="button"`, `aria-pressed`) wrapping a caller-supplied visual
    /// `El` (`headless::Toggle`).
    public struct Toggle<State> {
        private var pressedValue: Bool
        private var content: El<State>
        private var labelText: String?
        private var descriptionText: String?
        private var disabledValue: Bool = false
        private var acts = Acts<State>()

        /// Creates a headless toggle button in state `pressed` around `content`.
        public init(_ pressed: Bool, _ content: El<State>) {
            self.pressedValue = pressed
            self.content = content
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Accessible name (`aria-label`).
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Accessible description (`aria-description`).
        public func description(_ desc: String) -> Self { with { $0.descriptionText = desc } }

        /// Disables the toggle and drops toggle handlers.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Called on click, `Space`, or `Enter` when enabled.
        public func onToggle(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }

        /// `onToggle` with `Tx`.
        public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

        /// State-independent toggle handler.
        public func onToggleTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }

        /// Returns `content` decorated as an accessible toggle button.
        public func build() -> El<State> {
            var btn = Button(content).pressed(pressedValue).disabled(disabledValue)
            if let labelText { btn = btn.label(labelText) }
            if let descriptionText { btn = btn.description(descriptionText) }
            btn.acts = acts
            return btn.build()
        }
    }

    /// Headless switch (`role="switch"`, `aria-checked`) wrapping a caller-supplied visual `El`
    /// (`headless::Switch`).
    public struct Switch<State> {
        private var checkedValue: Bool
        private var content: El<State>
        private var labelText: String?
        private var descriptionText: String?
        private var disabledValue: Bool = false
        private var acts = Acts<State>()

        /// Creates a headless switch in state `checked` around `content`.
        public init(_ checked: Bool, _ content: El<State>) {
            self.checkedValue = checked
            self.content = content
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Accessible name (`aria-label`).
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Accessible description (`aria-description`).
        public func description(_ desc: String) -> Self { with { $0.descriptionText = desc } }

        /// Disables the switch and drops toggle handlers.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Called on click, `Space`, or `Enter` when enabled.
        public func onToggle(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }

        /// `onToggle` with `Tx`.
        public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

        /// State-independent toggle handler.
        public func onToggleTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }

        /// Returns `content` decorated with `role="switch"` and `aria-checked`.
        public func build() -> El<State> {
            let enabled = !disabledValue
            var e = content
                .role(.switchControl)
                .checked(checkedValue)
                .focusable(enabled)
                .disabled(disabledValue)
            if enabled { e = e.pressOnReturn() }
            if let labelText { e = e.label(labelText) }
            if let descriptionText { e = e.description(descriptionText) }
            return acts.apply(e, enabled: enabled)
        }
    }

    /// Headless checkbox (`role="checkbox"`, `aria-checked="true"|"false"|"mixed"`) wrapping a
    /// caller-supplied visual `El` (`headless::Checkbox`).
    public struct Checkbox<State> {
        private var checkedValue: Bool
        private var indeterminateValue: Bool = false
        private var content: El<State>
        private var labelText: String?
        private var descriptionText: String?
        private var disabledValue: Bool = false
        private var acts = Acts<State>()

        /// Creates a headless checkbox in state `checked` around `content`.
        public init(_ checked: Bool, _ content: El<State>) {
            self.checkedValue = checked
            self.content = content
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Sets the mixed / indeterminate state (`aria-checked="mixed"`, taking precedence over
        /// `checked`).
        public func indeterminate(_ indeterminate: Bool) -> Self { with { $0.indeterminateValue = indeterminate } }

        /// Accessible name (`aria-label`).
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Accessible description (`aria-description`).
        public func description(_ desc: String) -> Self { with { $0.descriptionText = desc } }

        /// Disables the checkbox and drops toggle handlers.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Called on click or `Space` when enabled.
        public func onToggle(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }

        /// `onToggle` with `Tx`.
        public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

        /// State-independent toggle handler.
        public func onToggleTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }

        /// Returns `content` decorated with `role="checkbox"` and its checked/mixed state.
        public func build() -> El<State> {
            let enabled = !disabledValue
            var e = content.role(.checkbox).focusable(enabled).disabled(disabledValue)
            e = indeterminateValue ? e.checkedMixed() : e.checked(checkedValue)
            if let labelText { e = e.label(labelText) }
            if let descriptionText { e = e.description(descriptionText) }
            return acts.apply(e, enabled: enabled)
        }
    }
}
