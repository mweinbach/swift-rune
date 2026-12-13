#if os(Linux)
import Foundation
import CRuneLinux
import RuneMotion

extension DesktopPopupRegistry {
    func pressed(_ kind: PopupInputKind) {
        if rune_linux_popups_wayland(popupGroup) { pumpNativeEvents() }
        else { record(kind, seat: 1) }
    }

    func routeLinux(_ event: RuneLinuxEvent) -> Bool {
        switch event.kind {
        case RuneLinuxButton where event.active:
            pressed(.pointer)
            outsideClick()
        case RuneLinuxTouchDown:
            pressed(.touch)
            outsideClick()
        case RuneLinuxKey, RuneLinuxText, RuneLinuxPreedit:
            let fresh = event.kind == RuneLinuxKey && event.active && !event.repeated
            if fresh { pressed(.keyboard) }
            let keyboardMods = UInt32(RuneLinuxShift | RuneLinuxControl | RuneLinuxAlt | RuneLinuxSuper |
                                      RuneLinuxAltGr | RuneLinuxHyper | RuneLinuxXkbMeta)
            let escape = fresh && event.code == 27 && event.modifiers & keyboardMods == 0
            if keyboardInput(event, escape: escape) != nil { return true }
        case RuneLinuxFocus:
            pumpNativeEvents()
            rune_linux_popups_focus(popupGroup, event.active)
            if !event.active && !rune_linux_popups_keyboard(popupGroup) { parentDeactivated() }
        case RuneLinuxVisibility where !event.active: parentHidden()
        case RuneLinuxMoved, RuneLinuxResized:
            if hasPopups { refreshGeometry() }
        default: break
        }
        return false
    }
}

private extension PopupAnchorEdge {
    var positionerValue: UInt32 {
        switch self {
        case .none: 0
        case .top: 1
        case .bottom: 2
        case .left: 3
        case .right: 4
        case .topLeft: 5
        case .bottomLeft: 6
        case .topRight: 7
        case .bottomRight: 8
        }
    }
}

private extension RuneLinuxPopupResult {
    var failure: PopupFallbackReason {
        switch self {
        case RunePopupNoBackend: .unsupportedBackend
        case RunePopupNoParent: .parentWindowUnavailable
        case RunePopupNoProtocol: .missingCompositorProtocol
        case RunePopupNoRenderer: .noSurfaceRenderer
        case RunePopupBadSerial: .staleSerial
        case RunePopupNotTopmost: .grabNotTopmost
        case RunePopupNoReposition: .repositionUnsupported
        case RunePopupNoScale: .unsupportedFractionalScale
        case RunePopupBadGeometry: .invalidPlacement
        case RunePopupSurfaceFailed: .surfaceFailed
        default: .backendError
        }
    }
}

struct LinuxPopupGeometry {
    var placement: RuneLinuxPopupPlacement
    var desktop: PopupDesktopGeometry?

    static func positioner(_ placement: PopupPlacement, scale: Float) -> RuneLinuxPopupPlacement {
        func points(_ value: Float) -> Int32 {
            if value >= Float(Int32.max) { return .max }
            if value <= Float(Int32.min) { return .min }
            return value.isFinite ? Int32(value.rounded()) : 0
        }
        let anchor = placement.effectiveAnchorRect
        var result = RuneLinuxPopupPlacement()
        result.scale = scale
        result.width = max(1, points(placement.size.x))
        result.height = max(1, points(placement.size.y))
        result.anchorX = points(anchor.x)
        result.anchorY = points(anchor.y)
        result.anchorWidth = max(0, points(anchor.width))
        result.anchorHeight = max(0, points(anchor.height))
        result.offsetX = points(placement.offset.x)
        result.offsetY = points(placement.offset.y)
        result.anchor = placement.anchor.positionerValue
        result.gravity = placement.gravity.positionerValue
        result.constraints = placement.constraints.rawValue & PopupConstraintAdjustment.all.rawValue
        result.reactive = placement.reactive
        if let size = placement.parentSize {
            result.parentWidth = max(1, points(size.x))
            result.parentHeight = max(1, points(size.y))
        }
        if let serial = placement.parentConfigureSerial {
            result.hasParentSerial = true
            result.parentSerial = serial
        }
        return result
    }

    init(_ input: PopupPlacement, group: OpaquePointer, parent: OpaquePointer?) throws {
        var x: Int32 = 0, y: Int32 = 0, scale: Float = 1
        guard rune_linux_popup_origin(group, parent, &x, &y, &scale) else {
            throw PopupFallbackReason.parentWindowUnavailable
        }
        placement = Self.positioner(input, scale: scale)
        guard !rune_linux_popups_wayland(group) else { return }
        let point = PopupDesktopGeometry.probe(parent: .init(x, y), anchor: input.anchorRect, scale: scale)
        var work = RuneLinuxPopupWorkArea()
        guard rune_linux_popup_work_area(point.x, point.y, &work) else { throw PopupFallbackReason.backendError }
        let geometry = PopupDesktopGeometry(input, parent: .init(x, y), workMin: .init(work.left, work.top),
                                            workMax: .init(work.right, work.bottom), scale: scale)
        desktop = geometry
        placement.x = geometry.origin.x
        placement.y = geometry.origin.y
        placement.pixelWidth = UInt32(geometry.size.x)
        placement.pixelHeight = UInt32(geometry.size.y)
    }

    func decoded(_ config: RuneLinuxPopupConfiguration) -> PopupConfiguration {
        let rect = desktop?.rect ?? .fromXYWH(Float(config.x), Float(config.y), Float(config.width), Float(config.height))
        return PopupConfiguration(rect: rect, scale: config.scale, serial: config.serial)
    }
}

@MainActor
private protocol LinuxPopupWindow: DesktopPopupSurface {
    var popupWindow: OpaquePointer { get }
}

@MainActor
final class LinuxPopupSurface<State>: LinuxPopupWindow {
    private weak var host: PopupHost?
    private let root: DesktopPopupRegistry
    private let group: OpaquePointer
    private let owner: OpaquePointer?
    private let id: PopupId
    private let passive: Bool
    let popupWindow: OpaquePointer
    private(set) var grabAttached: Bool
    private(set) var hasKeyboardFocus: Bool
    private(set) var configuration: PopupConfiguration
    private var geometry: LinuxPopupGeometry
    private let content: DesktopPopupContent<State>
    private let renderer: PortableGLRenderer
    private let wake = WakeGate()
    private let accessibility: LinuxAccessibilityHost
    private var runtime: Runtime<State> { content.runtime }
    var runtimeObject: AnyObject { runtime }
    private var closed = false
    private var presenting = false
    private var suppressText = false
    private var modifiers: Mods = .none
    private var deadline: Double?
    private var changed = false
    var needsFrame: Bool { changed || wake.isPending || runtime.isAnimating || runtime.hasPendingCommit }

    init(root: DesktopPopupRegistry, host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?,
         content app: AppSpec<State>) throws {
        self.host = host
        self.root = root
        self.id = id
        passive = spec.passive
        guard let group = root.popupGroup else { throw PopupFallbackReason.unsupportedBackend }
        self.group = group
        if let ancestor = spec.parent {
            guard let above = host.surface(ancestor) as? any LinuxPopupWindow else {
                throw PopupFallbackReason.parentPopupNotMapped
            }
            owner = above.popupWindow
        } else { owner = nil }
        var geometry = try LinuxPopupGeometry(spec.placement, group: group, parent: owner)
        self.geometry = geometry
        var result = RunePopupOK
        let native: OpaquePointer?
        if let grab {
            var input = RuneLinuxPopupInput(seat: grab.seat, serial: grab.serial, generation: grab.generation,
                kind: grab.kind == .keyboard ? RunePopupKeyboard : (grab.kind == .touch ? RunePopupTouch : RunePopupPointer))
            native = rune_linux_popup_create(group, owner, &geometry.placement, spec.passive, &input, &result)
        } else {
            native = rune_linux_popup_create(group, owner, &geometry.placement, spec.passive, nil, &result)
        }
        guard let window = native else { throw result.failure }
        popupWindow = window
        grabAttached = grab != nil && !spec.passive
        hasKeyboardFocus = grabAttached
        var raw = RuneLinuxPopupConfiguration()
        var previous = RuneLinuxPopupBinding()
        guard rune_linux_popup_configuration(window, &raw), rune_linux_popup_bound(window, &previous) else {
            rune_linux_popup_close(window)
            throw PopupFallbackReason.surfaceFailed
        }
        let config = geometry.decoded(raw)
        configuration = config
        do {
            defer { rune_linux_popup_restore(previous) }
            renderer = try PortableGLRenderer.forSurface(resolve: rune_linux_popup_gl_proc, isGLES: false)
        } catch {
            rune_linux_popup_close(window)
            throw PopupFallbackReason.noSurfaceRenderer
        }
        let windowID = rune_linux_id(root.window), wakeType = rune_linux_wake_type(root.window)
        let waker = wake.waker { rune_linux_wake(windowID, wakeType); return true }
        let content = DesktopPopupContent(app, configuration: config, waker: waker)
        self.content = content
        accessibility = LinuxAccessibilityHost(title: app.title, waker: waker, isVisible: false, overlay: true) {
            [weak runtime = content.runtime] host in
            if let runtime { host.serviceDemand(runtime: runtime) }
        }
    }

    func show() throws {
        content.setVirtualFocus(hasKeyboardFocus)
        try render()
        guard !closed else { throw PopupFallbackReason.surfaceFailed }
        grabAttached = rune_linux_popup_grabbed(popupWindow)
        if !grabAttached { setVirtualFocus(false) }
        accessibility.setVisible(true)
    }

    func reposition(_ placement: PopupPlacement, token: UInt32) throws -> PopupConfiguration? {
        guard !closed else { throw PopupFallbackReason.parentPopupNotMapped }
        var next = try LinuxPopupGeometry(placement, group: group, parent: owner)
        if token == 0, next.desktop == geometry.desktop { return nil }
        let result = rune_linux_popup_reposition(popupWindow, &next.placement, token)
        guard result == RunePopupOK else { throw result.failure }
        geometry = next
        // Wayland reports a new configure serial asynchronously.
        guard next.desktop != nil else { return nil }
        var config = RuneLinuxPopupConfiguration()
        guard rune_linux_popup_configuration(popupWindow, &config) else { throw PopupFallbackReason.backendError }
        configuration = geometry.decoded(config)
        try render()
        return configuration
    }

    func requestFrame() { content.requestFrame() }
    func updateEnvironment(dark: Bool?, srgbBlend: Bool?) {
        content.updateEnvironment(dark: dark, srgbBlend: srgbBlend)
    }

    func setVirtualFocus(_ focused: Bool) {
        hasKeyboardFocus = focused
        if !focused { modifiers = .none; suppressText = false }
        content.setVirtualFocus(focused)
    }

    func poll(at now: Double) -> Int32 {
        guard !closed, !presenting else { return .max }
        if rune_linux_popup_failed(popupWindow) { host?.failed(id, reason: .surfaceFailed); return .max }
        if rune_linux_popup_dismissed(popupWindow) { host?.dismiss(id, reason: .compositorDone); return .max }
        var event = RuneLinuxEvent()
        var count = 0
        while !closed && count < 64 && rune_linux_popup_next(popupWindow, &event) {
            input(event)
            rune_linux_free(event.text)
            count += 1
        }
        guard !closed else { return .max }
        var config = RuneLinuxPopupConfiguration()
        let waiting = rune_linux_popup_waiting(popupWindow)
        let configured = !waiting && rune_linux_popup_configuration(popupWindow, &config)
        if configured { configuration = geometry.decoded(config) }
        if accessibility.pump(runtime: runtime, at: content.elapsed, requestWindowFocus: {
            host?.keyboardFocusChanged(id, focused: true)
        }) { changed = true }
        if !waiting && (configured || needsFrame || deadline.map { $0 <= now } == true) {
            do {
                try render()
                if configured {
                    host?.presented(id, configuration: configuration, token: config.token == 0 ? nil : config.token)
                }
            } catch {
                host?.failed(id, reason: error as? PopupFallbackReason ?? .surfaceFailed)
                return .max
            }
        }
        guard !closed else { return .max }
        if count == 64 { return 0 }
        if rune_linux_popup_waiting(popupWindow) { return .max }
        if needsFrame { return 8 }
        return deadline.map { Int32(min(Double(Int32.max), max(1, ceil(($0 - now) * 1000)))) } ?? .max
    }

    func render() throws {
        guard !closed, !presenting else { return }
        presenting = true
        defer {
            presenting = false
            if closed { releaseResources() }
        }
        var previous = RuneLinuxPopupBinding()
        guard rune_linux_popup_bound(popupWindow, &previous) else { throw PopupFallbackReason.surfaceFailed }
        defer { rune_linux_popup_restore(previous) }
        wake.clear()
        changed = false
        let origin = geometry.desktop?.origin
        runtime.setWindowPixels(origin.map { ($0.x, $0.y) })
        host?.actions.configure(id, configuration)
        try content.submit(configuration: configuration, renderer: renderer) {
            guard !closed && rune_linux_popup_present(popupWindow) else { return false }
            GpuEvents.presented()
            return true
        }
        accessibility.update(runtime: runtime, windowX: origin?.x ?? 0, windowY: origin?.y ?? 0)
        deadline = content.nextWait.map { ProcessInfo.processInfo.systemUptime + Double($0) / 1000 }
        if content.closeRequested { host?.dismiss(id) }
    }

    func parentInput(_ event: RuneLinuxEvent) -> Bool {
        guard !closed, !passive else { return false }
        input(event)
        return true
    }

    private func input(_ event: RuneLinuxEvent) {
        changed = true
        guard !passive else { return }
        let now = content.elapsed
        let mods = Mods(shift: event.modifiers & UInt32(RuneLinuxShift) != 0,
                        ctrl: event.modifiers & UInt32(RuneLinuxControl) != 0,
                        alt: event.modifiers & UInt32(RuneLinuxAlt) != 0,
                        logo: event.modifiers & UInt32(RuneLinuxSuper) != 0)
        let point = runtime.inputPoint(fromWindow: Vec2(event.x, event.y))
        runtime.setKeyModifierState(HostKeyModifierState.linux(event.modifiers))
        switch event.kind {
        case RuneLinuxKey:
            if event.active, !event.repeated {
                if event.code == 27, mods == .none, host?.escape() == true { return }
                if rune_linux_popups_keyboard(group) { root.pressed(.keyboard) }
            }
            if mods != modifiers {
                runtime.dispatchModifiers(mods, at: now)
                modifiers = mods
            }
            let logical = LinuxDesktopKey.logical(event.code, mods: mods, scan: event.scan)
            let (handled, waitsForText) = LinuxDesktopKey.dispatch(event, logical: logical, mods: mods,
                                                                  hasAccelerator: false, runtime: runtime, at: now)
            suppressText = event.active && (handled || (logical == .space && !waitsForText))
        case RuneLinuxText:
            guard !suppressText, let utf8 = event.text else { return }
            let text = String(cString: utf8)
            if !runtime.hasImeTarget || runtime.hasSecureFocus || !runtime.dispatchImeEvent(.commit(text), at: now) {
                _ = runtime.keyDown(KeyEvent(key: .text(text), mods: mods), isRepeat: event.repeated, at: now)
            }
        case RuneLinuxPreedit:
            guard runtime.hasImeTarget, !runtime.hasSecureFocus, let utf8 = event.text else { return }
            let text = String(cString: utf8)
            let cursor = LinuxDesktopKey.preeditSelection(in: text, start: event.start, length: event.length)
            _ = runtime.dispatchImeEvent(.preedit(text, cursorUTF8: cursor, clauses: []), at: now)
        case RuneLinuxFocus: host?.keyboardFocusChanged(id, focused: event.active)
        case RuneLinuxEnter, RuneLinuxMotion: runtime.pointerMove(to: point, mods: mods, at: now)
        case RuneLinuxLeave: runtime.pointerExit(at: now)
        case RuneLinuxWheel:
            let phase: GesturePhase = event.code == 1 ? .began : event.code == 2 ? .ended : .changed
            runtime.linuxWheel(x: event.dx, y: event.dy, precise: event.active, at: point,
                               mods: mods, now: now, phase: phase)
        case RuneLinuxButton:
            if event.code == 0 { root.outsideClick(); return }
            let buttons: [PointerButton] = [.primary, .middle, .secondary, .back, .forward]
            guard event.code > 0 && event.code <= buttons.count else { return }
            if event.active { root.pressed(.pointer) }
            let serial = root.latestInput
            host?.pointerButton(id, seat: serial?.seat ?? 0, serial: serial?.serial ?? 0,
                                pressed: event.active, point: point)
            guard !closed else { return }
            let button = buttons[Int(event.code - 1)]
            if event.active { runtime.pointerDown(at: point, button: button, mods: mods, at: now) }
            else { runtime.pointerUp(at: point, button: button, mods: mods, at: now) }
        case RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
            let phase: TouchPhase
            switch event.kind {
            case RuneLinuxTouchDown:
                root.pressed(.touch)
                host?.keyboardFocusChanged(id, focused: true)
                host?.outsideClick(inside: id)
                phase = .started
            case RuneLinuxTouchMove: phase = .moved
            case RuneLinuxTouchUp: phase = .ended
            default: phase = .cancelled
            }
            runtime.touch(id: UInt64(bitPattern: event.fingerID), phase: phase, at: point, time: now, holdClock: now)
        default: break
        }
        if content.closeRequested { host?.dismiss(id) }
    }

    func close() {
        guard !closed else { return }
        closed = true
        accessibility.setVisible(false)
        if !presenting { releaseResources() }
    }

    private func releaseResources() {
        content.close()
        var previous = RuneLinuxPopupBinding()
        if rune_linux_popup_bound(popupWindow, &previous) {
            renderer.close()
            rune_linux_popup_restore(previous)
        } else { renderer.abandon() }
        rune_linux_popup_close(popupWindow)
    }
}
#endif
