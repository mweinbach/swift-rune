import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/popover.rs` (upstream `1dcbb2c30`): headless anchored
// popover pairing a caller-supplied trigger `El` with a caller-supplied floating surface `El`.

extension Headless {
    /// Headless anchored popover builder (`headless::Popover`).
    ///
    /// Renders the trigger in place (wrapped in a keyed anchor with `aria-expanded`,
    /// `aria-haspopup`, and `aria-controls`) and, while `open` is true, pushes the caller's
    /// unstyled content surface (plus any dismiss scrim) into `layer` for mounting with `root`.
    public struct Popover<State> {
        private enum CloseKind {
            case modal((String) -> Dismiss<State>)
            case nonModal((String) -> Dismiss<State>)
        }

        private var key: String
        private var triggerEl: El<State>?
        private var contentEl: El<State>?
        private var openValue: Bool = false
        private var floatingValue = FloatingPlacement(.bottomStart)
        private var roleValue: String = "dialog"
        private var hasPopupValue: HasPopup? = .dialog
        private var labelText: String?
        private var descriptionText: String?
        private var modalValue: Bool = true
        private var modalWheelOutsideValue: Bool = false
        private var focusReturnValue: Bool = true
        private var dismissValue: Dismiss<State>?
        private var onCloseKind: CloseKind?

        /// Creates a headless popover keyed `key` (closed by default, modal dismissal, `.bottomStart`
        /// placement, `role="dialog"`, `aria-haspopup="dialog"`).
        public init(_ key: String) {
            self.key = key
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Sets the custom trigger element rendered in place.
        public func trigger(_ trigger: El<State>) -> Self { with { $0.triggerEl = trigger } }

        /// Sets the custom surface element mounted into `layer` while open.
        public func content(_ content: El<State>) -> Self { with { $0.contentEl = content } }

        /// Sets the custom surface element lazily, invoking `render` only when `open` is true.
        public func contentWith(_ render: () -> El<State>) -> Self {
            guard openValue else { return self }
            var copy = self
            copy.contentEl = render()
            return copy
        }

        /// Controls whether the floating content is mounted.
        public func open(_ open: Bool) -> Self { with { $0.openValue = open } }

        /// Preferred placement relative to the trigger (keeps existing gap and collision options).
        public func placement(_ placement: Placement) -> Self {
            with { $0.floatingValue = FloatingPlacement(placement).gap($0.floatingValue.gapPoints()) }
        }

        /// Distance in points between trigger and floating content (default `4.0`).
        public func gap(_ gap: Float) -> Self { with { $0.floatingValue = $0.floatingValue.gap(gap) } }

        /// Full `FloatingPlacement` configuration (placement, gap, boundary, fit, rounding).
        public func floating(_ floating: FloatingPlacement) -> Self { with { $0.floatingValue = floating } }

        /// ARIA role applied to the floating content surface (default `"dialog"`).
        public func role(_ role: String) -> Self { with { $0.roleValue = role } }

        /// Value for `aria-haspopup` on the trigger (default `.dialog`).
        public func hasPopup(_ popup: HasPopup?) -> Self { with { $0.hasPopupValue = popup } }

        /// Accessible label on the floating surface.
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Accessible description on the floating surface.
        public func description(_ desc: String) -> Self { with { $0.descriptionText = desc } }

        /// Whether dismissal uses a modal focus trap (`true`, default) or a non-modal Escape
        /// listener plus outside-press scrim (`false`). Set before `onClose` or `onCloseTx`, or
        /// supply a custom `Dismiss` via `dismiss`.
        public func modal(_ modal: Bool) -> Self { with { $0.modalValue = modal } }

        /// Dismisses a modal popover on outside wheel events and forwards them beneath.
        public func modalWheelOutside(_ enabled: Bool) -> Self { with { $0.modalWheelOutsideValue = enabled } }

        /// Whether closing the popover returns keyboard focus to the trigger anchor (default `true`).
        public func focusReturn(_ enabled: Bool) -> Self { with { $0.focusReturnValue = enabled } }

        /// Supplies a custom `Dismiss` strategy directly.
        public func dismiss(_ dismiss: Dismiss<State>) -> Self {
            with {
                $0.dismissValue = dismiss
                $0.onCloseKind = nil
            }
        }

        /// Registers a close callback for outside presses and Escape.
        public func onClose(_ f: @escaping (inout State) -> Void) -> Self {
            with {
                $0.dismissValue = nil
                $0.onCloseKind = $0.modalValue
                    ? .modal { k in Dismiss.modal(k, onDismiss: f) }
                    : .nonModal { k in Dismiss.nonModal(k, onDismiss: f) }
            }
        }

        /// Registers a close callback receiving `Tx` for outside presses and Escape.
        public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
            with {
                $0.dismissValue = nil
                $0.onCloseKind = $0.modalValue
                    ? .modal { k in Dismiss.modalTx(k, onDismiss: f) }
                    : .nonModal { k in Dismiss.nonModalTx(k, onDismiss: f) }
            }
        }

        /// Returns the keyed trigger wrapper and, when open, pushes the anchored floating surface
        /// (and any dismiss scrim) into `layer`.
        public func build(layer: inout [El<State>]) -> El<State> {
            let anchorKey = "\(key)-trigger"
            let panelKey = "\(key)-content"
            let open = openValue

            var anchor: El<State> = row().key(anchorKey)
            if var t = triggerEl {
                t = t.expanded(open)
                if let p = hasPopupValue { t = t.hasPopup(p) }
                if open { t = t.controls(panelKey) }
                anchor = anchor.child(t)
            }
            guard open else { return anchor }

            var surface = (contentEl ?? el()).key(panelKey).role(Headless.elementRole(roleValue))
            if let labelText { surface = surface.label(labelText) }
            if let descriptionText { surface = surface.description(descriptionText) }
            if focusReturnValue { surface = surface.focusReturn(anchorKey) }

            var dismiss = dismissValue
            if dismiss == nil, let kind = onCloseKind {
                let sk = "\(key)-scrim"
                switch kind {
                case .modal(let f), .nonModal(let f): dismiss = f(sk)
                }
            }
            if let dismiss {
                surface = dismiss.modalWheelOutside(modalWheelOutsideValue).mount(surface, layer: &layer)
            }

            layer.append(floatingValue.apply(surface, anchorKey: anchorKey))
            return anchor
        }
    }
}
