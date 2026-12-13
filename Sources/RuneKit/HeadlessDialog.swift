import Rune

public func dialogKey(_ key: String) -> String { "\(key)-dialog" }
public func dialogLayerKey(_ key: String) -> String { "\(key)-layer" }
public func triggerKey(_ key: String) -> String { "\(key)-trigger" }
public func scrimKey(_ key: String) -> String { "\(key)-scrim" }
public func contentKey(_ key: String) -> String { "\(key)-content" }

public func anchorTrigger<State>(_ key: String, _ trigger: El<State>?) -> El<State> {
    let anchor: El<State> = row().key(key)
    if let trigger { return anchor.child(trigger) }
    return anchor
}

/// Place this first in a custom panel to keep its blank areas from stealing
/// focus from a field or forwarding presses to a control behind the panel.
public func dialogFocusShield<State>() -> El<State> {
    el().key("surface-shield").role(.presentation)
        .pin(top: 0, right: 0, bottom: 0, left: 0)
        .a11yHidden().focusable(false).preserveFocusOnPress()
        .onPress(TxHandler.any { $0.liveOnly() })
}

public func scrimHandler<State>(_ key: String, _ close: TxHandler) -> El<State> {
    el().key(key).role(.presentation).absolute(x: 0, y: 0).wFull().hFull()
        .onPress(close)
        .onSecondaryPressLocal { (state: inout State, _: PointerPress, tx: inout Tx) in close.call(&state, &tx) }
        .a11yHidden().focusable(false)
}

public typealias Modal<State> = (El<State>) -> El<State>

public func dismissalHandler<State>(_ key: String, _ close: TxHandler) -> (scrim: El<State>, modal: Modal<State>) {
    (scrimHandler(key, close), { $0.modalHandler(true, close) })
}

public func dismissalTx<State>(
    _ key: String, _ close: @escaping (inout State, inout Tx) -> Void
) -> (scrim: El<State>, modal: Modal<State>) {
    dismissalHandler(key, TxHandler(close))
}

public func dismissal<State>(
    _ key: String, _ close: @escaping (inout State) -> Void
) -> (scrim: El<State>, modal: Modal<State>) {
    dismissalHandler(key, TxHandler(close))
}

public extension Headless {
    /// An unstyled dialog. A modal without a close callback still traps focus.
    struct Dialog<State> {
        private var key: String
        private var open = false
        private var modal = true
        private var clickOutside = true
        private var closeDisabled = false
        private var role = "dialog"
        private var label: String?
        private var description: String?
        private var labelledBy: String?
        private var describedBy: String?
        private var focusReturn: String?
        private var panel: El<State>?
        private var backdrop: El<State>?
        private var box: El<State>?
        private var close: TxHandler?

        public init(_ key: String) { self.key = key }
        public init(key: String) { self.init(key) }

        public static func alert(_ key: String) -> Self { Self(key).role("alertdialog").clickOutside(false) }
        public static func focusShield() -> El<State> { dialogFocusShield() }

        private func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func open(_ enabled: Bool = true) -> Self { with { $0.open = enabled } }
        public func modal(_ enabled: Bool = true) -> Self { with { $0.modal = enabled } }
        public func clickOutside(_ enabled: Bool) -> Self { with { $0.clickOutside = enabled } }
        public func closeDisabled(_ disabled: Bool = true) -> Self { with { $0.closeDisabled = disabled } }
        public func role(_ role: String) -> Self { with { $0.role = kitNonblank(role) ?? $0.role } }
        public func label(_ label: String) -> Self { with { $0.label = kitNonblank(label) } }
        public func description(_ detail: String) -> Self { with { $0.description = detail } }
        public func labelledBy(_ key: String) -> Self { with { $0.labelledBy = kitNonblank(key) } }
        public func describedBy(_ key: String) -> Self { with { $0.describedBy = kitNonblank(key) } }
        public func focusReturn(_ key: String) -> Self { with { $0.focusReturn = kitNonblank(key) } }
        public func content(_ panel: El<State>) -> Self { with { $0.panel = panel } }
        public func contentWith(_ render: () -> El<State>) -> Self { open ? content(render()) : self }
        public func scrim(_ scrim: El<State>) -> Self { with { $0.backdrop = scrim } }
        public func layerBox(_ container: El<State>) -> Self { with { $0.box = container } }
        public func onClose(_ close: @escaping (inout State) -> Void) -> Self { onCloseHandler(TxHandler(close)) }
        public func onCloseTx(_ close: @escaping (inout State, inout Tx) -> Void) -> Self {
            onCloseHandler(TxHandler(close))
        }
        public func onCloseHandler(_ close: TxHandler) -> Self { with { $0.close = close } }

        public func build(layer: inout [El<State>]) { build(&layer) }

        public func build(_ layer: inout [El<State>]) {
            guard open else { return }
            var surface = (panel ?? col()).key(dialogKey(key)).role(role)
            if let label { surface = surface.label(label) }
            if let description { surface = surface.description(description) }
            if let labelledBy { surface = surface.labelledBy(labelledBy) }
            if let describedBy { surface = surface.describedBy(describedBy) }
            if let focusReturn { surface = surface.focusReturn(focusReturn) }
            if modal {
                if let close, !closeDisabled { surface = surface.modalHandler(clickOutside, close) }
                else { surface = surface.modalTrap() }
                layer.append((backdrop ?? el()).key(scrimKey(key)).absolute(x: 0, y: 0)
                    .wFull().hFull().a11yHidden())
            } else {
                surface = surface.hit()
                if let close, !closeDisabled { surface = surface.onEscapeHandler(close) }
            }
            layer.append((box ?? col().center()).key(dialogLayerKey(key)).absolute(x: 0, y: 0)
                .wFull().hFull().child(surface))
        }
    }

    /// An alert is modal and requires explicit dismissal by default.
    struct AlertDialog<State> {
        private var dialog: Dialog<State>
        public init(_ key: String) { dialog = .alert(key) }
        public init(key: String) { self.init(key) }
        private func with(_ transform: (Dialog<State>) -> Dialog<State>) -> Self {
            var copy = self
            copy.dialog = transform(dialog)
            return copy
        }

        public func open(_ open: Bool = true) -> Self { with { $0.open(open) } }
        public func clickOutside(_ enabled: Bool) -> Self { with { $0.clickOutside(enabled) } }
        public func closeDisabled(_ disabled: Bool = true) -> Self { with { $0.closeDisabled(disabled) } }
        public func label(_ label: String) -> Self { with { $0.label(label) } }
        public func description(_ description: String) -> Self { with { $0.description(description) } }
        public func labelledBy(_ key: String) -> Self { with { $0.labelledBy(key) } }
        public func describedBy(_ key: String) -> Self { with { $0.describedBy(key) } }
        public func focusReturn(_ key: String) -> Self { with { $0.focusReturn(key) } }
        public func content(_ panel: El<State>) -> Self { with { $0.content(panel) } }
        public func contentWith(_ render: () -> El<State>) -> Self { with { $0.contentWith(render) } }
        public func scrim(_ scrim: El<State>) -> Self { with { $0.scrim(scrim) } }
        public func layerBox(_ box: El<State>) -> Self { with { $0.layerBox(box) } }
        public func onClose(_ close: @escaping (inout State) -> Void) -> Self { with { $0.onClose(close) } }
        public func onCloseTx(_ close: @escaping (inout State, inout Tx) -> Void) -> Self {
            with { $0.onCloseTx(close) }
        }
        public func onCloseHandler(_ close: TxHandler) -> Self { with { $0.onCloseHandler(close) } }
        public func intoDialog() -> Dialog<State> { dialog }
        public func build(_ layer: inout [El<State>]) { dialog.build(&layer) }
        public func build(layer: inout [El<State>]) { dialog.build(&layer) }
    }
}
