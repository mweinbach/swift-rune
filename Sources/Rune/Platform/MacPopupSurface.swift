#if os(macOS)
import AppKit
import RuneMotion

@MainActor
private protocol MacPopupPanel: PopupNativeSurface {
    var panel: RuneKeyablePanel { get }
    func routeKey(_ event: NSEvent)
}

@MainActor
final class MacPopupSurface<State>: MacPopupPanel {
    private weak var owner: NSWindow?
    private weak var host: PopupHost?
    private let id: PopupId
    private let view: RuneMacView<State>
    let panel: RuneKeyablePanel
    let grabAttached: Bool
    let hasKeyboardFocus: Bool
    private(set) var configuration: PopupConfiguration
    var runtimeObject: AnyObject { view.runtime }

    init(host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?, content: AppSpec<State>) throws {
        let parent: NSWindow
        if let ancestor = spec.parent {
            guard let surface = host.surface(ancestor) as? any MacPopupPanel else { throw PopupFallbackReason.parentPopupNotMapped }
            parent = surface.panel
        } else {
            guard let number = host.parent.windowNumber,
                  let root = NSApp?.window(withWindowNumber: Int(number)) else {
                throw PopupFallbackReason.parentWindowUnavailable
            }
            parent = root
        }
        guard let renderer = LiveMetalSurfaces.parent(of: parent) else {
            throw PopupFallbackReason.noSurfaceRenderer
        }
        self.host = host
        self.id = id
        owner = parent
        grabAttached = grab != nil
        hasKeyboardFocus = grab != nil && !spec.passive
        let (frame, configuration) = try Self.frame(for: spec.placement, parent: parent, serial: 1)
        self.configuration = configuration
        let panel = RuneKeyablePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = spec.passive
        panel.allowsKeyFocus = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
        guard let view = try? RuneMacView(spec: content, frame: NSRect(origin: .zero, size: frame.size),
                                          sharingGPUWith: renderer) else {
            panel.close()
            throw PopupFallbackReason.surfaceFailed
        }
        self.view = view
        self.panel = panel
        panel.contentView = view
        panel.popupClose = { [weak host] in host?.dismiss(id) }
        view.runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
    }

    func show() throws {
        guard let owner else { throw PopupFallbackReason.parentWindowUnavailable }
        // Reuse Swift Rune's input, text, accessibility, display-link and Metal pipeline.
        // Never order a transparent, empty panel above a working parent window.
        guard view.preparePopupFrame() else { throw PopupFallbackReason.surfaceFailed }
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
    }

    func reposition(_ placement: PopupPlacement, token: UInt32) throws -> PopupConfiguration? {
        guard let owner else { throw PopupFallbackReason.parentWindowUnavailable }
        let (frame, config) = try Self.frame(for: placement, parent: owner, serial: configuration.serial &+ 1)
        configuration = config
        host?.actions.configure(id, config)
        view.runtime.markNeedsCommit()
        panel.setFrame(frame, display: true)
        try render()
        return config
    }

    func setVirtualFocus(_ focused: Bool) { view.setPopupFocus(focused) }

    func routeKey(_ event: NSEvent) {
        // AppKit's composition bridge requires a key window. Normal navigation and
        // typeahead retain the parent's key appearance until a text field requests IME.
        if view.runtime.hasImeTarget && !panel.isKeyWindow {
            panel.allowsKeyFocus = true
            panel.makeKey()
            _ = panel.makeFirstResponder(view)
        }
        view.routePopupKey(event)
    }

    func restoreOwnerFocus() {
        if let owner, owner.isVisible, owner.canBecomeKey { owner.makeKey() }
    }

    func updateEnvironment(dark: Bool?, srgbBlend: Bool?) {
        if let dark { view.runtime.systemDark = dark }
        if let srgbBlend { view.runtime.setSrgbBlend(srgbBlend) }
        requestFrame()
    }

    func requestFrame() {
        view.runtime.markNeedsCommit()
        view.requestRender()
    }

    func render() throws {
        guard view.preparePopupFrame() else { throw PopupFallbackReason.surfaceFailed }
    }

    func close() {
        panel.popupClose = nil
        panel.contentView = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.close()
    }

    private static func frame(for placement: PopupPlacement, parent: NSWindow, serial: UInt32) throws
        -> (NSRect, PopupConfiguration) {
        let displays = NSScreen.screens
        guard let height = displays.first?.frame.height, let origin = MacOSWindowOrigin(window: parent).points else {
            throw PopupFallbackReason.parentWindowUnavailable
        }
        func topLeft(_ rect: NSRect) -> MotionRect {
            .fromXYWH(Float(rect.minX), Float(height - rect.maxY), Float(rect.width), Float(rect.height))
        }
        let screens = displays.map {
            PopupScreen(frame: topLeft($0.frame), visible: topLeft($0.visibleFrame), scale: Float($0.backingScaleFactor))
        }
        let anchor = placement.anchorRect.translated(origin)
        guard let screen = PopupScreen.best(for: anchor, screens: screens) else {
            throw PopupFallbackReason.parentWindowUnavailable
        }
        let bounds = screen.visible.translated(Vec2(-origin.x, -origin.y))
        let solved = placement.resolveInBounds(bounds, scaleFactor: screen.scale)
        let maxDimension = LiveMetalSurfaces.parent(of: parent)?.gpuHandle()?.limits.maxTextureDimension2D ?? 8192
        guard solved.physicalSize.x <= maxDimension && solved.physicalSize.y <= maxDimension else {
            throw PopupFallbackReason.invalidPlacement
        }
        let global = solved.rect.translated(origin)
        guard global.x.isFinite, global.y.isFinite else { throw PopupFallbackReason.invalidPlacement }
        let rect = NSRect(x: CGFloat(global.x), y: height - CGFloat(global.bottom),
                          width: CGFloat(global.width), height: CGFloat(global.height))
        return (rect, PopupConfiguration(rect: solved.rect, scale: screen.scale, serial: serial))
    }
}

@MainActor
final class MacPopupMonitor {
    private weak var host: PopupHost?
    private weak var root: NSWindow?
    private var monitor: Any?
    private var notifications: [NSObjectProtocol] = []

    private static func serial(_ event: NSEvent) -> UInt32 {
        UInt32(truncatingIfNeeded: UInt64(max(0, event.timestamp * 1e6)))
    }

    static func currentInput(parent: WindowHandle) -> PopupSerial? {
        guard let number = parent.windowNumber, let event = NSApp?.currentEvent,
              event.windowNumber == Int(number) else { return nil }
        let kind: PopupInputKind
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .pointer
        case .keyDown: kind = .keyboard
        default: return nil
        }
        return PopupSerial(seat: 0, serial: serial(event), generation: 1, kind: kind)
    }

    init(host: PopupHost) {
        self.host = host
        guard let number = host.parent.windowNumber, let root = NSApp?.window(withWindowNumber: Int(number)) else { return }
        self.root = root
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .leftMouseUp, .rightMouseUp, .otherMouseUp, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            // AppKit invokes local monitors synchronously on the UI thread.
            nonisolated(unsafe) let local = event
            let consumed = MainActor.assumeIsolated { self?.handle(local) ?? false }
            return consumed ? nil : event
        }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, object: AnyObject?, _ body: @escaping @MainActor (PopupHost) -> Void) {
            notifications.append(center.addObserver(forName: name, object: object, queue: .main) { [weak host] _ in
                MainActor.assumeIsolated { if let host { body(host) } }
            })
        }
        observe(NSWindow.willCloseNotification, object: root) { $0.closeParent(reason: .parentClosed) }
        observe(NSWindow.didMiniaturizeNotification, object: root) { $0.dismissAll(reason: .parentClosed) }
        observe(NSApplication.didResignActiveNotification, object: NSApp) { $0.parentDeactivated() }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            observe(name, object: root) { $0.refreshGeometry() }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let host, let root else { return false }
        let inside = host.liveIds.first { id in
            (host.surface(id) as? any MacPopupPanel)?.panel.windowNumber == event.windowNumber
        }
        switch event.type {
        case .keyDown, .keyUp, .flagsChanged:
            guard event.windowNumber == root.windowNumber || inside != nil else { return false }
            if event.type == .keyDown && event.keyCode == 53 && !event.isARepeat &&
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                // Let AppKit and the promised-file drag monitor handle Escape during a drag.
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return false }
                if host.escape() { return true }
            }
            guard let target = host.keyboardTarget as? any MacPopupPanel, target.panel.windowNumber != event.windowNumber else {
                return false
            }
            var routed = event
            if event.type != .flagsChanged {
                let key = MacPopupKeyboard(code: event.keyCode, characters: event.characters,
                                           unmodified: event.charactersIgnoringModifiers,
                                           mods: MacOSKeyMapper.mods(for: event))
                guard !key.passToApplication else { return false }
                if let text = key.characters, let base = key.unmodified,
                   event.characters?.isEmpty != false || (key.mods.cmd && event.charactersIgnoringModifiers != base) {
                    routed = NSEvent.keyEvent(with: event.type, location: event.locationInWindow,
                        modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber,
                        context: nil, characters: text, charactersIgnoringModifiers: base, isARepeat: event.isARepeat,
                        keyCode: event.keyCode) ?? event
                }
            }
            if event.type == .keyDown {
                host.recordInputSerial(seat: 0, serial: Self.serial(event), kind: .keyboard)
            }
            target.routeKey(routed)
            return true
        default:
            let pressed = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
            if let inside, let surface = host.surface(inside) as? any MacPopupPanel {
                let local = event.locationInWindow
                let point = Vec2(Float(local.x), Float(surface.panel.frame.height - local.y))
                host.pointerButton(inside, seat: 0, serial: Self.serial(event), pressed: pressed, point: point)
            } else if pressed { host.outsideClick() }
            return false
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        notifications.removeAll()
    }
}
#endif
