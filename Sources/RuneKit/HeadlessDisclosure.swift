import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/disclosure.rs` (upstream `1dcbb2c30`): disclosure
// open/close state machine and headless `Disclosure` builder.

/// Phase of a `DisclosureState` machine (`headless::DisclosurePhase`).
public enum DisclosurePhase: Sendable, Hashable {
    case closed
    case open

    /// The default phase (`.closed`).
    public init() {
        self = .closed
    }
}

/// Events accepted by `DisclosureState.step` (`headless::DisclosureEvent`).
public enum DisclosureEvent: Sendable, Hashable {
    /// Open the disclosure if closed.
    case open
    /// Close the disclosure if open and return focus to its trigger.
    case close
    /// Flip between closed and open.
    case toggle
    /// Dismiss via `Escape` (closes and requests focus return to the trigger).
    case escape
    /// Dismiss via an outside pointer press (closes without stealing focus back to the trigger).
    case outsidePress
}

/// Side effects emitted by `DisclosureState.step` (`headless::DisclosureEffect`).
public enum DisclosureEffect: Sendable, Hashable {
    /// Move focus into the newly opened content region.
    case focusContent
    /// Return focus to the disclosure trigger.
    case focusTrigger
}

/// Explicit state machine for open/close disclosures, collapsibles, accordions, and popovers
/// (`headless::DisclosureState`).
public struct DisclosureState: Sendable, Hashable {
    private var phaseValue: DisclosurePhase

    /// Creates a disclosure state starting in `open` (default closed).
    public init(_ open: Bool = false) {
        phaseValue = open ? .open : .closed
    }

    /// Returns whether the disclosure is currently open.
    public var isOpen: Bool { phaseValue == .open }

    /// Returns the current `DisclosurePhase`.
    public var phase: DisclosurePhase { phaseValue }

    /// Transitions via `DisclosureEvent.open`.
    @discardableResult
    public mutating func open() -> Effects<DisclosureEffect> { step(.open) }

    /// Transitions via `DisclosureEvent.close`.
    @discardableResult
    public mutating func close() -> Effects<DisclosureEffect> { step(.close) }

    /// Transitions via `DisclosureEvent.toggle`.
    @discardableResult
    public mutating func toggle() -> Effects<DisclosureEffect> { step(.toggle) }

    /// Advances the disclosure state machine and returns any focus side effects.
    @discardableResult
    public mutating func step(_ event: DisclosureEvent) -> Effects<DisclosureEffect> {
        switch (phaseValue, event) {
        case (.closed, .open), (.closed, .toggle):
            phaseValue = .open
            return .one(.focusContent)
        case (.open, .close), (.open, .toggle), (.open, .escape):
            phaseValue = .closed
            return .one(.focusTrigger)
        case (.open, .outsidePress):
            phaseValue = .closed
            return .none
        default:
            return .none
        }
    }
}

extension Headless {
    /// Headless disclosure builder: wires ARIA `button` + `aria-expanded` + `aria-controls` +
    /// keyboard/pointer toggle onto a caller-supplied trigger `El`, and `region` +
    /// `aria-labelledby` onto a caller-supplied content `El` without adding visual chrome
    /// (`headless::Disclosure`).
    public struct Disclosure<State> {
        private var key: String
        private var openValue: Bool
        private var triggerKeyValue: String?
        private var contentKeyValue: String?
        private var disabledValue: Bool = false
        private var labelText: String?
        private var triggerEl: El<State>?
        private var contentEl: El<State>?
        private var acts = Acts<State>()

        /// Creates a headless disclosure keyed `key` in state `open`.
        public init(_ key: String, open: Bool) {
            self.key = key
            self.openValue = open
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        public func open(_ open: Bool) -> Self { with { $0.openValue = open } }
        public func triggerKey(_ key: String) -> Self { with { $0.triggerKeyValue = kitNonblank(key) } }
        public func contentKey(_ key: String) -> Self { with { $0.contentKeyValue = kitNonblank(key) } }
        public func onToggleHandler(_ handler: TxHandler) -> Self { with { $0.acts.pressHandler(handler) } }

        /// Supplies the custom visual trigger element.
        public func trigger(_ trigger: El<State>) -> Self { with { $0.triggerEl = trigger } }

        /// Supplies the custom visual trigger element using a render closure receiving `open`.
        public func triggerWith(_ render: (Bool) -> El<State>) -> Self {
            var copy = self
            copy.triggerEl = render(openValue)
            return copy
        }

        /// Supplies the custom content element shown while `open` is true.
        public func content(_ content: El<State>) -> Self { with { $0.contentEl = content } }

        /// Supplies the custom content element lazily, invoking `render` only when `open` is true.
        public func contentWith(_ render: () -> El<State>) -> Self {
            guard openValue else { return self }
            var copy = self
            copy.contentEl = render()
            return copy
        }

        /// Sets the accessible label on the trigger (and fallback region label).
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Disables the disclosure trigger and suppresses toggle callbacks.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Callback invoked on trigger click, `Space`, or `Enter` when enabled.
        public func onToggle(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }

        /// `onToggle` with `Tx`.
        public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

        /// State-independent toggle callback.
        public func onToggleTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }

        /// Builds the trigger and optional open content separately so the caller controls layout.
        public func buildParts() -> (trigger: El<State>, content: El<State>?) {
            let triggerKey = triggerKeyValue ?? "\(key)-trigger"
            let contentKey = contentKeyValue ?? "\(key)-content"
            let enabled = !disabledValue

            var trigger = (triggerEl ?? el())
                .key(triggerKey)
                .role(.button)
                .expanded(openValue)
                .focusable(enabled)
                .disabled(disabledValue)
            if enabled { trigger = trigger.pressOnReturn() }
            if openValue { trigger = trigger.controls(contentKey) }
            if let labelText { trigger = trigger.label(labelText) }
            trigger = acts.apply(trigger, enabled: enabled)

            var content: El<State>? = nil
            if openValue {
                var region = (contentEl ?? el())
                    .key(contentKey)
                    .role(.region)
                    .labelledBy(triggerKey)
                if let labelText { region = region.label(labelText) }
                content = region
            }
            return (trigger, content)
        }

        /// Builds an unstyled column stacking the trigger and, when open, the content region.
        public func build() -> El<State> {
            let (trigger, content) = buildParts()
            var root: El<State> = col().key(key).role(.group).child(trigger)
            if let content { root = root.child(content) }
            return root
        }
    }
}
