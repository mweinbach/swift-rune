#if os(Windows)
import Foundation
import CRuneWin32
import RuneMotion

@MainActor
private protocol WindowsPopupWindow: DesktopPopupSurface {
    var popupWindow: OpaquePointer { get }
    func syncIme()
}

extension DesktopPopupRegistry {
    /// A routed but untranslated key must reach TranslateMessage for WM_CHAR.
    /// Returning nil keeps the window's normal accelerator/menu dispatch.
    func routeWin32(_ event: RuneWinEvent) -> Int32? {
        switch event.kind {
        case RUNE_WIN_DOWN, RUNE_WIN_NONCLIENT_PRESS:
            record(.pointer, seat: 1)
            outsideClick()
        case RUNE_WIN_TOUCH_DOWN:
            record(event.pen == 0 ? .touch : .pointer, seat: 1)
            outsideClick()
        case RUNE_WIN_POSITION, RUNE_WIN_SIZE, RUNE_WIN_DISPLAY_CHANGE:
            if hasPopups { refreshGeometry() }
        case RUNE_WIN_VISIBILITY where event.value == 0:
            parentHidden()
        case RUNE_WIN_FOCUS where event.value == 0:
            parentDeactivated()
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP, RUNE_WIN_CHAR, RUNE_WIN_IME_COMMIT, RUNE_WIN_IME_PREEDIT,
             RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            let fresh = event.kind == RUNE_WIN_KEY_DOWN && event.repeated == 0
            if fresh { record(.keyboard, seat: 1) }
            // Alt+Space and Alt+F4 retain native non-client behavior.
            guard event.system_key == 0 else { return nil }
            let escape = fresh && event.value == 0x1b && Win32KeyMap.modifiers(event.mods) == .none
            if let handled = keyboardInput(event, escape: escape) { return handled ? 1 : 0 }
        default: break
        }
        return nil
    }

    func syncPopupIme() -> Bool {
        guard let target = keyboardTarget as? any WindowsPopupWindow else { return false }
        target.syncIme()
        return true
    }
}

/// WS_POPUP + GWLP_HWNDPARENT and a dedicated RGBA drawable. The top-level
/// HWND keeps native keyboard focus, including its input method context.
@MainActor
final class WindowsPopupSurface<State>: Win32Callback, WindowsPopupWindow {
    private weak var host: PopupHost?
    private let root: DesktopPopupRegistry
    private let owner: OpaquePointer
    private let id: PopupId
    private let passive: Bool
    let popupWindow: OpaquePointer
    let grabAttached: Bool
    private(set) var hasKeyboardFocus: Bool
    private(set) var configuration: PopupConfiguration
    private var geometry: PopupDesktopGeometry
    private let content: DesktopPopupContent<State>
    private let renderer: PortableGLRenderer
    private let wake: Win32Wake
    private let accessibility: WindowsAccessibilityHost
    private var runtime: Runtime<State> { content.runtime }
    var runtimeObject: AnyObject { runtime }
    private var keyboard = Win32Keyboard()
    private let imeHost = WindowsImeHost()
    private var cursor: Cursor?
    private var nativeCursor = Win32Cursor()
    private var lastPoint: Vec2 = .zero
    private var closed = false
    private var presenting = false
    private var showing = false
    private var pendingConfiguration = false
    private var dpi: UInt32 { UInt32((max(0.5, configuration.scale) * 96).rounded()) }
    var needsFrame: Bool { wake.isPending || runtime.isAnimating || runtime.hasPendingCommit }

    private static func geometry(_ placement: PopupPlacement, owner: OpaquePointer,
                                 scaleOverride: Float? = nil) throws -> PopupDesktopGeometry {
        var x: Int32 = 0, y: Int32 = 0, dpi: UInt32 = 0
        guard rune_win_panel_origin(owner, &x, &y, &dpi) != 0 else { throw PopupFallbackReason.parentWindowUnavailable }
        let parent = SIMD2(x, y)
        let scale = scaleOverride ?? Win32DpiScale.scaleFactor(forDPI: dpi)
        let point = PopupDesktopGeometry.probe(parent: parent, anchor: placement.anchorRect, scale: scale)
        var area = RuneWinPopupWorkArea()
        guard rune_win_panel_work_area(point.x, point.y, &area) != 0 else { throw PopupFallbackReason.backendError }
        return PopupDesktopGeometry(placement, parent: parent, workMin: .init(area.left, area.top),
                                    workMax: .init(area.right, area.bottom), scale: scale)
    }

    init(root: DesktopPopupRegistry, host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?,
         content app: AppSpec<State>) throws {
        self.host = host
        self.root = root
        self.id = id
        passive = spec.passive
        grabAttached = grab != nil
        hasKeyboardFocus = grab != nil && !spec.passive
        let owner: OpaquePointer
        if let ancestor = spec.parent {
            guard let above = host.surface(ancestor) as? any WindowsPopupWindow else {
                throw PopupFallbackReason.parentPopupNotMapped
            }
            owner = above.popupWindow
        } else { owner = root.window }
        self.owner = owner
        let geometry = try Self.geometry(spec.placement, owner: owner)
        self.geometry = geometry
        let config = PopupConfiguration(rect: geometry.rect, scale: geometry.scale, serial: 1)
        configuration = config
        var previous = RuneOverlayGLBinding()
        rune_win_panel_save_context(&previous)
        defer { rune_win_overlay_restore(previous) }
        var error = [CChar](repeating: 0, count: 512)
        guard let window = (Array(app.title.utf16) + [0]).withUnsafeBufferPointer({
            rune_win_create($0.baseAddress, 1, 1, 1, 1, app.dark == true ? 1 : 0, &error, 512)
        }) else { throw PopupFallbackReason.surfaceFailed }
        popupWindow = window
        guard rune_win_panel_setup(window, owner, spec.passive ? 1 : 0) != 0,
              rune_win_panel_place(window, geometry.origin.x, geometry.origin.y,
                                   geometry.size.x, geometry.size.y, 0) != 0 else {
            rune_win_destroy(window)
            throw PopupFallbackReason.surfaceFailed
        }
        do {
            renderer = try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false)
        } catch {
            rune_win_destroy(window)
            throw PopupFallbackReason.noSurfaceRenderer
        }
        let wake = Win32Wake(window)
        self.wake = wake
        let content = DesktopPopupContent(app, configuration: config, waker: Waker { wake.post() })
        self.content = content
        accessibility = WindowsAccessibilityHost(window: rune_win_hwnd(window), runtime: content.runtime)
        super.init()
        rune_win_start(window, Unmanaged.passUnretained(self).toOpaque(), dispatchWin32, 1, 0)
    }

    func show() throws {
        content.setVirtualFocus(hasKeyboardFocus)
        try render()
        guard !closed, rune_win_panel_place(popupWindow, geometry.origin.x, geometry.origin.y,
                                          geometry.size.x, geometry.size.y, 1) != 0 else {
            throw PopupFallbackReason.surfaceFailed
        }
        showing = true
    }

    func reposition(_ placement: PopupPlacement, token: UInt32) throws -> PopupConfiguration? {
        guard !closed else { throw PopupFallbackReason.parentPopupNotMapped }
        let next = try Self.geometry(placement, owner: owner)
        guard next != geometry || token != 0 else { return nil }
        guard rune_win_panel_place(popupWindow, next.origin.x, next.origin.y, next.size.x, next.size.y, 0) != 0 else {
            throw PopupFallbackReason.backendError
        }
        geometry = next
        pendingConfiguration = false
        configuration = PopupConfiguration(rect: next.rect, scale: next.scale, serial: configuration.serial &+ 1)
        try render()
        return configuration
    }

    func requestFrame() { content.requestFrame() }
    func updateEnvironment(dark: Bool?, srgbBlend: Bool?) {
        content.updateEnvironment(dark: dark, srgbBlend: srgbBlend)
    }

    func setVirtualFocus(_ focused: Bool) {
        hasKeyboardFocus = focused
        if !focused { keyboard = Win32Keyboard() }
        content.setVirtualFocus(focused)
    }

    func syncIme() {
        imeHost.sync(runtime, window: root.window, panel: popupWindow, focused: hasKeyboardFocus,
                     scale: Win32DpiScale.scaleFactor(forDPI: dpi))
    }

    func render() throws {
        guard !closed, !presenting else { return }
        presenting = true
        defer {
            presenting = false
            if closed { releaseResources() }
        }
        var previous = RuneOverlayGLBinding()
        guard rune_win_overlay_bind(popupWindow, &previous) != 0 else { throw PopupFallbackReason.surfaceFailed }
        defer { rune_win_overlay_restore(previous) }
        _ = accessibility.drainActions(runtime, at: content.elapsed)
        runtime.setWindowPixels((geometry.origin.x, geometry.origin.y))
        host?.actions.configure(id, configuration)
        try content.submit(configuration: configuration, renderer: renderer) {
            guard !closed && rune_win_swap(popupWindow) != 0 else { return false }
            GpuEvents.presented()
            return true
        }
        if pendingConfiguration {
            pendingConfiguration = false
            host?.presented(id, configuration: configuration)
        }
        accessibility.update(runtime)
        if hasKeyboardFocus { syncIme() }
        let nextCursor = runtime.currentCursor()
        if cursor != nextCursor {
            nativeCursor.apply(nextCursor, dpi: dpi, window: popupWindow)
            cursor = nextCursor
        }
        if content.closeRequested { host?.dismiss(id) }
    }

    func parentInput(_ event: RuneWinEvent) -> Bool {
        guard !closed, !passive else { return false }
        defer {
            if content.closeRequested { host?.dismiss(id) }
            else { wake.post() }
        }
        let now = content.elapsed
        let mods = Win32KeyMap.modifiers(event.mods)
        let altGr = mods.ctrl && (event.mods & 16) != 0
        runtime.setKeyModifierState(HostKeyModifierState.win32(event.mods))
        switch event.kind {
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP:
            return keyboard.key(vk: event.value, scan: event.scan, down: event.kind == RUNE_WIN_KEY_DOWN,
                                repeated: event.repeated != 0, mods: mods, altGr: altGr,
                                layoutCharacter: UnicodeScalar(event.layout_char),
                                shortcutCharacter: UnicodeScalar(event.shortcut_char), to: runtime, at: now)
        case RUNE_WIN_CHAR:
            return keyboard.character(UInt16(truncatingIfNeeded: event.value), scan: event.scan, mods: mods,
                                      altGr: altGr, repeated: event.repeated != 0, to: runtime, at: now)
        case RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT, RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            return imeHost.dispatch(event, to: runtime, at: now)
        default: return false
        }
    }

    override func receive(_ event: RuneWinEvent) -> Int32 {
        guard !closed else { return -1 }
        let time = content.elapsed
        switch event.kind {
        case RUNE_WIN_FRAME:
            guard showing && !presenting else { return -1 }
            do { try render() }
            catch { host?.failed(id, reason: .surfaceFailed); return -2 }
            if closed { return -2 }
            if runtime.isAnimating { return RUNE_WIN_CONTINUE_MOTION }
            return content.nextWait ?? -1
        case RUNE_WIN_WAKE: wake.clear(); return 0
        case RUNE_WIN_OVERLAY_HIT: return passive ? 0 : 1
        case RUNE_WIN_CLOSE: host?.dismiss(id); return 1
        case RUNE_WIN_SIZE:
            // A monitor DPI transition can resize the HWND independently of an app reposition.
            guard showing, event.dpi != 0, event.dpi != dpi else { return 0 }
            let scale = Win32DpiScale.scaleFactor(forDPI: event.dpi)
            configuration.scale = scale
            configuration.rect = .fromXYWH(configuration.rect.x, configuration.rect.y,
                                           max(1, Float(event.x) / scale), max(1, Float(event.y) / scale))
            configuration.serial &+= 1
            pendingConfiguration = true
            cursor = nil
            requestFrame()
            return 0
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP, RUNE_WIN_CHAR, RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT,
             RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            return parentInput(event) ? 1 : 0
        default: break
        }
        guard !passive else { return 0 }
        let position = Vec2(Float(event.x) / configuration.scale, Float(event.y) / configuration.scale)
        let point = runtime.inputPoint(fromWindow: position)
        let mods = Win32KeyMap.modifiers(event.mods)
        switch event.kind {
        case RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_WHEEL:
            runtime.setKeyModifierState(HostKeyModifierState.win32(event.mods))
            lastPoint = point
        default: break
        }
        switch event.kind {
        case RUNE_WIN_MOVE: runtime.pointerMove(to: point, mods: mods, at: time)
        case RUNE_WIN_LEAVE: runtime.pointerExit(at: time)
        case RUNE_WIN_DOWN, RUNE_WIN_UP:
            let buttons: [PointerButton] = [.primary, .secondary, .middle, .back, .forward]
            guard event.value >= 0 && Int(event.value) < buttons.count else { return 0 }
            let down = event.kind == RUNE_WIN_DOWN
            if down { root.record(.pointer, seat: 1) }
            host?.pointerButton(id, seat: 1, serial: root.latestInput?.serial ?? 0, pressed: down, point: point)
            guard !closed else { return 0 }
            let button = buttons[Int(event.value)]
            if down { runtime.pointerDown(at: point, button: button, mods: mods, at: time) }
            else { runtime.pointerUp(at: point, button: button, mods: mods, at: time) }
        case RUNE_WIN_CAPTURE_LOST: runtime.pointerReleaseLost(at: lastPoint, at: time)
        case RUNE_WIN_WHEEL:
            runtime.windowsWheel(count: event.count, ticks: event.ticks, horizontal: event.horizontal != 0,
                                 at: point, mods: mods, now: time)
        case RUNE_WIN_PEN_HOVER:
            let sample = Win32TouchInput.decode(event, scale: configuration.scale * runtime.zoom())
            return runtime.dispatchPlatformHover(at: point, time: time, telemetry: sample) ? 1 : 0
        case RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL:
            let phase: TouchPhase
            switch event.kind {
            case RUNE_WIN_TOUCH_DOWN:
                root.record(event.pen == 0 ? .touch : .pointer, seat: 1)
                host?.keyboardFocusChanged(id, focused: true)
                host?.outsideClick(inside: id)
                phase = .started
            case RUNE_WIN_TOUCH_MOVE: phase = .moved
            case RUNE_WIN_TOUCH_UP: phase = .ended
            default: phase = .cancelled
            }
            let sample = Win32TouchInput.decode(event, scale: configuration.scale * runtime.zoom())
            runtime.dispatchPlatformPointer(id: sample.id, phase: phase, at: point, time: time,
                                            telemetry: sample, holdClock: time)
        default: return 0
        }
        if content.closeRequested { host?.dismiss(id) }
        return 1
    }

    func close() {
        guard !closed else { return }
        closed = true
        wake.detach()
        if !presenting { releaseResources() }
    }

    private func releaseResources() {
        accessibility.close()
        content.close()
        var previous = RuneOverlayGLBinding()
        if rune_win_overlay_bind(popupWindow, &previous) != 0 { renderer.close() }
        else { renderer.abandon() }
        // Restore before native deletion. release_gpu clears the context if it
        // also happened to be current upon entry (e.g. close during WM_PAINT).
        rune_win_overlay_restore(previous)
        rune_win_panel_close(popupWindow)
    }
}
#endif
