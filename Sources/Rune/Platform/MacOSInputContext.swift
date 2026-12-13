// crates/rune/src/platform/macos/launch_policy_tests.rs
// vendor/winit/src/platform_impl/macos_ime.rs

/// AppKit may ask for an input context at window creation. A plain view
/// waits for an editor before it creates one. A marked composition remains
/// reachable long enough for the IME to clean it up.
struct MacOSLazyInputContext {
    enum Action { case none, activate, deactivateIfCurrent }

    private(set) var created = false
    private(set) var allowed = false

    func shouldExpose(marked: Bool) -> Bool { allowed || marked }

    mutating func didCreate() { created = true }

    mutating func setAllowed(_ value: Bool, activeFirstResponder: Bool) -> Action {
        guard value != allowed else { return .none }
        allowed = value
        if value { return activeFirstResponder ? .activate : .none }
        return created ? .deactivateIfCurrent : .none
    }
}

#if os(macOS)
import AppKit

@MainActor
final class MacOSInputContextHost {
    private var state = MacOSLazyInputContext()
    private weak var existing: NSTextInputContext?
    private var caret: NSRect?

    func expose(_ bridge: MacOSTextInputBridge, create: () -> NSTextInputContext?) -> NSTextInputContext? {
        guard state.shouldExpose(marked: bridge.isComposing), let context = create() else { return nil }
        state.didCreate()
        existing = context
        bridge.inputContext = context
        return context
    }

    func sync(_ allowed: Bool, in view: NSView, bridge: MacOSTextInputBridge, caretRect: NSRect? = nil) {
        // An adopted view can move into an NSPanel. Ask the live hosting
        // window and never deactivate the context of a sibling editor.
        let active = view.window?.isKeyWindow == true && view.window?.firstResponder === view
        let action = state.setAllowed(allowed, activeFirstResponder: active)
        if !allowed {
            caret = nil
            bridge.disable(in: view)
        }
        switch action {
        case .none: break
        case .activate:
            view.inputContext?.activate()
        case .deactivateIfCurrent:
            if let existing, existing === NSTextInputContext.current { existing.deactivate() }
        }
        if allowed, let caretRect, caret != caretRect {
            caret = caretRect
            existing?.invalidateCharacterCoordinates()
        }
    }
}
#endif
