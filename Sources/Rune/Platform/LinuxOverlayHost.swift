#if os(Linux)
import CRuneLinux
import CRuneLinuxA11y
import CRuneDesktopServices
import Foundation
import RuneMotion

@MainActor private protocol LinuxOverlayEvents: AnyObject {
    func receive(_ event: RuneOverlayEvent) -> Bool
    func drop(_ event: RuneOverlayDropEvent) -> UInt32
}

private func linuxOverlayDrop(_ context: UnsafeMutableRawPointer?,
                              _ event: UnsafePointer<RuneOverlayDropEvent>?) -> UInt32 {
    guard let context, let event else { return 0 }
    let owner = UInt(bitPattern: context)
    let address = UInt(bitPattern: event)
    return MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: owner),
              let value = UnsafePointer<RuneOverlayDropEvent>(bitPattern: address) else { return 0 }
        let panel = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        return (panel as? any LinuxOverlayEvents)?.drop(value.pointee) ?? 0
    }
}

private func linuxOverlayEvent(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<RuneOverlayEvent>?) -> Int32 {
    guard let context, let event else { return 0 }
    let address = UInt(bitPattern: context)
    // GTK calls us synchronously on its owner thread. Text in the event is
    // borrowed for this call, so inspect it only inside the actor boundary.
    let eventAddress = UInt(bitPattern: event)
    return MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address),
              let value = UnsafePointer<RuneOverlayEvent>(bitPattern: eventAddress) else { return 0 }
        let owner = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        return (owner as? any LinuxOverlayEvents)?.receive(value.pointee) == true ? 1 : 0
    }
}

// Invoked on the descriptor watcher's GLib worker thread.
private func wakeLinuxOverlayLoop(_ context: UnsafeMutableRawPointer?) {
    if let context { rune_linux_wake(0, UInt32(UInt(bitPattern: context))) }
}

/// The GLib poll descriptors and frame-clock deadlines wake SDL while its native
/// queue sleeps, including an accessory app with only layer-shell surfaces.
@MainActor enum LinuxOverlayPump {
    private static var users = 0
    private static var watch: OpaquePointer?
    private static var wakeType: UInt32 = 0

    private(set) static var sessionLock: LinuxSessionLock?
    private static var watchingSession = false
    static var needsSessionRetry: Bool { sessionLock?.needsRetry == true }
    static func pollSessionLock() {
        sessionLock?.poll()
        let active = sessionLock?.active == true
        guard active != watchingSession else { return }
        watchingSession = active
        if active { retain() } else { release() }
    }
    static func begin(_ type: UInt32) {
        wakeType = type
        sessionLock = LinuxSessionLock { rune_linux_wake(0, type) }
        WaylandPointerTrackers.clearDisplay(LinuxLayerShellPlacementState.displayKey)
    }
    static func retain() {
        users += 1
        guard users == 1, watch == nil, wakeType != 0 else { return }
        watch = rune_glib_watch_new(wakeLinuxOverlayLoop, UnsafeMutableRawPointer(bitPattern: UInt(wakeType)))
    }
    static func release() {
        users -= 1
        if users == 0, rune_desktop_linux_overlay_pump() == 0 { dropWatch() }
    }
    private static func dropWatch() {
        if let watch { rune_glib_watch_free(watch); self.watch = nil }
    }
    static func pump() {
        // A source remains valid across hide, close and keyboard leave.
        // Reuse the existing GLib descriptor watch until cancellation.
        let serving = rune_desktop_linux_overlay_pump() != 0
        guard users > 0 || serving else { dropWatch(); return }
        if watchingSession {
            rune_overlay_lock_pump()
            pollSessionLock()
        } else { rune_overlay_pump() }
        LinuxOverlayHideSync.poll()
        if let watch { rune_glib_watch_arm(watch) }
    }
    static func end() {
        sessionLock?.finish()
        sessionLock = nil
        if watchingSession { release(); watchingSession = false }
        dropWatch()
        rune_linux_backdrop_end_overlays(rune_overlay_wayland_display_open)
        rune_overlay_globals_end()
        rune_desktop_linux_overlay_end()
        wakeType = 0
    }
}

@MainActor final class RuneLinuxOverlayHost<State>: DesktopOverlayHost, LinuxOverlayEvents {
    private weak var handle: OverlayHandle<State>?

    func systemAppearance(_ settings: OverlayAppearance) {
        handle?.applySystemAppearance(settings)
    }

    private var window: OpaquePointer?
    private var renderer: PortableGLRenderer?
    private var timerRequestedFrame = false
    private let presentation = WaylandFrameClock()
    private let activation = LinuxOverlayActivation()
    private let dragSource = LinuxDragSource()
    private var dropTarget: OpaquePointer?
    private var pendingAsk = LinuxOverlayDrop.PendingAsk()
    private var backend = RuneOverlayX11
    private var sessionPanel: LinuxSessionPanel?
    private var pendingLockReveal: Double?
    private var isWayland: Bool { backend == RuneOverlayLayer || backend == RuneOverlayLock || backend == RuneOverlayToplevel }
    private var keyWatchdog: LayerShellKeyWatchdogDriver?
    private var idleInhibit = WaylandIdleInhibit.State.idle
    private var shortcutsInhibit = LayerShellShortcutsInhibit.State.idle
    private var watchdogReleased = false
    private var keyboardFocused = false
    private var pointerOwner: WaylandFocusOwner {
        WaylandFocusOwner(UInt64(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())) | (1 << 63))
    }
    private var hostImeSync = LayerShellTextInput.HostImeSync()
    private var accessibility: LinuxAccessibilityHost?
    private var nativeOrigin: (x: Int32, y: Int32) = (0, 0)
    private var logicalSize = Vec2(1, 1)
    private var followArea = Vec2.zero
    private var followOrigin: (Int32, Int32)?
    private var pointerInput = OverlayInput.none
    private var lost = false
    private var regions: [MotionRect] = []
    private var inputShape = OverlayInputShape()
    private var inputScale: Float?
    private var cursorState = NativeCursorState()
    private let cursorImages = CursorImageCache<CursorRaster>()
    private var lastPoint = Vec2.zero
    private var refollow = OverlayRefollow()
    private var modifiers = Mods.none
    /// Touchpad pinch/rotate gesture state (`layer_shell_machine/pinch.rs`, `9c5896382`).
    private var pinch = LayerShellPinch.State.idle
    /// Layer-shell bars/docks, `.atPointer`, pointer tracking and outside catcher (`68ec9b5e6`, `ae992b12f`, `1c21eea40`).
    private let layerState = LinuxLayerShellPlacementState()
    private var layerMapped = false
    private var announced = false
    private var lastDisplay: DisplayTarget?
    private var lastLayer: WaylandLayer?
    private var fallbackInput: XWaylandOverlayInput?
    private var xftScale: Float?

    private func backing(_ window: OpaquePointer) -> XWaylandOverlayScale {
        XWaylandOverlayScale(gtkScale: rune_overlay_scale(window), desktop: xftScale,
                             fractional120: rune_overlay_fractional_scale(window))
    }

    init(handle: OverlayHandle<State>) throws { self.handle = handle }

    private var now: Double { Date().timeIntervalSinceReferenceDate }
    private func open(warmGPU: Bool, prewarm: Bool) throws {
        guard let handle, window == nil else { return }
        let options = handle.desktopConfiguration().options
        let lock = handle.waylandSurface == .sessionLock
        let context = Unmanaged.passUnretained(self).toOpaque()
        let opened = lock
            ? rune_overlay_new_lock(handle.name, context, linuxOverlayEvent)
            : rune_overlay_new(handle.name, allowsXWayland(options) ? 1 : 0, context, linuxOverlayEvent)
        guard let window = opened else {
            throw DesktopWindowError(String(cString: rune_overlay_error()))
        }
        self.window = window
        layerMapped = false
        announced = false
        lastDisplay = nil
        lastLayer = nil
        lost = false
        idleInhibit = .idle
        shortcutsInhibit = .idle
        watchdogReleased = false
        keyboardFocused = false
        hostImeSync = LayerShellTextInput.HostImeSync()
        LinuxOverlayPump.retain()
        backend = rune_overlay_backend(window)
        if backend == RuneOverlayXWayland {
            fallbackInput = XWaylandOverlayInput(
                input: options.input.resolved(interactive: options.interactive), hasWake: true)
            xftScale = rune_overlay_x11_resources(window).map {
                XWaylandMonitorSelection.parseXftScale(String(cString: $0))
            }
        } else {
            fallbackInput = nil
            xftScale = nil
        }
        LinuxOverlayHideSync.remember(handle.desktopID, display: rune_overlay_wayland_display(window))
        if backend == RuneOverlayX11 || backend == RuneOverlayXWayland {
            rune_overlay_set_app_id(window, RuneAppIdentity.appId ?? handle.name)
        } else if backend == RuneOverlayToplevel, let id = RuneAppIdentity.appId {
            rune_overlay_set_app_id(window, id)
        }
        rune_desktop_linux_overlay_connect(rune_overlay_wayland_display(window))
        if !lock {
            dropTarget = rune_linux_overlay_drop_open(rune_overlay_drag_widget(window), context, linuxOverlayDrop)
        }
        handle.withLockedRuntime { runtime in
            let canDrag = LayerShellDnd.supportedOverlayBacking(
                waylandLayer: backend == RuneOverlayLayer, xwayland: backend == RuneOverlayXWayland,
                waylandToplevel: backend == RuneOverlayToplevel)
            if !lock, canDrag { dragSource.open(overlay: window, runtime: runtime) }
            else { runtime.setOsDrag(false) }
            // The regular Linux window provides its own Rune context-menu
            // view. A GTK overlay instead forwards these requests to the app.
            runtime.forcePopupMenuFallback = backend != RuneOverlayLayer
        }
        layerState.reset()
        if lock {
            configure()
            do {
                guard let session = LinuxOverlayPump.sessionLock else {
                    throw DesktopWindowError("No desktop session lock controller")
                }
                sessionPanel = try session.attach(window, configure: { [weak self] width, height in
                    self?.configureLock(width: width, height: height)
                }, stopped: { [weak self] reason in
                    self?.close()
                    if let reason { self?.handle?.desktopFailure(reason) }
                })
            } catch { close(); throw error }
        }
        // A layer gets its actual dimensions from the compositor. Native
        // prewarm still uses our private framebuffer and can run offscreen.
        if warmGPU && (backend != RuneOverlayLayer || prewarm) {
            do { try makeRenderer() } catch { close(); throw error }
        }
        accessibility = LinuxAccessibilityHost(title: handle.name, waker: handle.withLockedRuntime { $0.waker },
                                                isVisible: false, overlay: true) { [weak handle] host in
            handle?.withLockedRuntime { host.serviceDemand(runtime: $0) }
        }
        guard configure() else { return }
        if backend != RuneOverlayLayer || prewarm { announceCreated() }
    }

    private func announceCreated() {
        guard !announced, let handle, let window else { return }
        announced = true
        let options = handle.desktopConfiguration().options
        let xid = rune_overlay_xid(window)
        let name = backend == RuneOverlayLock ? "Wayland session lock" : backend == RuneOverlayLayer
            ? "Wayland layer-shell" : backend == RuneOverlayToplevel ? "Wayland toplevel"
            : backend == RuneOverlayXWayland ? "XWayland" : "X11"
        handle.desktopCreated(windowNumber: xid == 0 ? nil : xid, capabilities: capabilities(options, window: window),
                              description: "\(name) OpenGL overlay" + (renderer.map { " (\($0.adapter.device))" } ?? ""))
    }

    private func configureLock(width: UInt32, height: UInt32) {
        logicalSize = Vec2(Float(width), Float(height))
        guard let window, let handle else { return }
        if let duration = pendingLockReveal {
            pendingLockReveal = nil
            rune_overlay_show(window, 1, duration)
            requestFocus(window, options: handle.desktopConfiguration().options, held: handle.desktopKeysHeld())
        }
        rune_overlay_redraw(window)
    }

    private func capabilities(_ options: OverlayOptions, window: OpaquePointer) -> OverlayCapabilities {
        if backend == RuneOverlayToplevel {
            return .toplevel(input: options.input.resolved(interactive: options.interactive))
        }
        var caps = OverlayCapabilities.placed(
            captureExclusion: .unsupported,
            nonactivatingKeys: supportsKeys(options, window) ? .supported : .unsupported,
            globalPointer: backend == RuneOverlayX11 ? .supported : .unsupported
        )
        caps.idleInhibit = rune_overlay_supports_idle_inhibit(window) != 0 ? .supported : .unsupported
        caps.shortcutsInhibit = caps.nonactivatingKeys == .supported &&
            rune_overlay_supports_shortcuts_inhibit(window) != 0 ? .supported : .unsupported
        caps.outside = options.outsideNamespace != nil && rune_overlay_supports_outside(window) != 0 ? .supported : .unsupported
        return caps
    }

    private func supportsKeys(_ options: OverlayOptions, _ window: OpaquePointer) -> Bool {
        let hasKeys = rune_overlay_has_keys(window) != 0
        if backend != RuneOverlayLayer { return hasKeys && OverlayKeys.canTakeKeys(options.keyPolicy) }
        return OverlayKeys.layerShellSupportsKeys(policy: options.keyPolicy,
            protocolVersion: rune_overlay_layer_version(window), hasKeyboard: hasKeys)
    }

    private func syncInhibition(_ options: OverlayOptions, _ window: OpaquePointer) {
        guard backend == RuneOverlayLayer else { return }
        let idle = WaylandIdleInhibit.Event.set(inhibit: options.inhibitIdle,
            managerAvailable: rune_overlay_supports_idle_inhibit(window) != 0)
        for effect in WaylandIdleInhibit.step(state: &idleInhibit, event: idle) {
            _ = rune_overlay_set_inhibit_idle(window, effect == .create ? 1 : 0)
        }
        let shortcuts = LayerShellShortcutsInhibit.Event.set(
            inhibit: options.inhibitShortcuts && !watchdogReleased && supportsKeys(options, window),
            managerAvailable: rune_overlay_supports_shortcuts_inhibit(window) != 0)
        for effect in LayerShellShortcutsInhibit.step(state: &shortcutsInhibit, event: shortcuts) {
            _ = rune_overlay_set_inhibit_shortcuts(window, effect == .create ? 1 : 0)
        }
    }

    private func endInhibition(_ window: OpaquePointer) {
        if WaylandIdleInhibit.step(state: &idleInhibit, event: .end).contains(.destroy) {
            _ = rune_overlay_set_inhibit_idle(window, 0)
        }
        if LayerShellShortcutsInhibit.step(state: &shortcutsInhibit, event: .end).contains(.destroy) {
            _ = rune_overlay_set_inhibit_shortcuts(window, 0)
        }
    }

    private func setInteractivity(_ window: OpaquePointer, options: OverlayOptions,
                                  mode: OverlayKeys.LayerKeyboardMode) {
        guard backend == RuneOverlayLayer, let handle else { return }
        let arm = mode == .exclusive && options.releaseKeysOnStall
        if arm, keyWatchdog == nil, let input = LayerShellWatchdogFD(display: rune_overlay_watchdog_fd(window)) {
            // The display and role proxies live through stop(), before the GTK
            // surface can be unbound. Only libwayland runs on this worker.
            let address = UInt(bitPattern: window)
            let namespace = handle.name
            keyWatchdog = LayerShellKeyWatchdogDriver(
                source: input, secureFocus: handle.withLockedRuntime { $0.hasSecureFocus },
                wake: { [weak handle] in handle?.wakeForLayerKeyRelease() },
                releaseDiagnostic: {
                    guard rune_overlay_watchdog_release(OpaquePointer(bitPattern: address)) != 0 else { return nil }
                    return .init(window: namespace,
                                 message: "Overlay event loop stalled while holding exclusive keyboard access. Keys were released.")
                })
        }
        let send = { rune_overlay_set_keyboard(window, mode.rawValue) }
        if let keyWatchdog {
            if arm { keyWatchdog.armWith(send) } else { keyWatchdog.disarmWith(send) }
        } else {
            send()
        }
    }

    private func requestFocus(_ window: OpaquePointer, options: OverlayOptions, held: Bool) {
        guard supportsKeys(options, window) else { return }
        if backend == RuneOverlayLayer {
            let mode = OverlayKeys.layerShellInteractivity(policy: options.keyPolicy,
                protocolVersion: rune_overlay_layer_version(window), holdKeys: held)
            setInteractivity(window, options: options, mode: mode)
            if held {
                watchdogReleased = false
                syncInhibition(options, window)
            }
        }
        if held { rune_overlay_focus(window) }
    }

    private func reconcileRelease(_ handle: OverlayHandle<State>, window: OpaquePointer) {
        guard keyWatchdog?.takeReleased() == true else { return }
        watchdogReleased = true
        if LayerShellShortcutsInhibit.step(state: &shortcutsInhibit, event: .watchdogRelease).contains(.destroy) {
            _ = rune_overlay_set_inhibit_shortcuts(window, 0)
        }
        handle.releaseKeys()
        // A compositor can omit wl_keyboard.leave. Clear modifiers and
        // report the transition once even in that case.
        if keyboardFocused {
            keyboardFocused = false
            modifiers = .none
            handle.deliverNativeFocus(false, at: now)
        }
    }

    private func syncKeyboard(_ handle: OverlayHandle<State>) {
        guard let window else { return }
        let focused = keyboardFocused && !lost && handle.desktopPresence().isShown
        let wasEnabled = hostImeSync.isEnabled
        let operations = handle.withLockedRuntime { runtime -> [LayerShellTextInput.ImeOp] in
            let secure = runtime.hasSecureFocus
            keyWatchdog?.setSecureFocus(secure)
            guard focused || wasEnabled else { return [] }
            let step = hostImeSync.sync(runtime, area: runtime.imeCursorArea ?? runtime.imeArea,
                                        focused: focused, scale: runtime.pixelScale,
                                        nativeComposeActive: rune_overlay_ime_composing(window) != 0)
            return LayerShellTextInput.imeOps(wasEnabled: wasEnabled, step: step)
        }
        // GTK can synchronously deliver a preedit or commit. Do not hold
        // the overlay's runtime lock while calling the input method.
        for op in operations {
            switch op {
            case .cancel:
                rune_overlay_ime_reset(window)
            case .setAllowed(let enabled):
                rune_overlay_ime_allow(window, enabled ? 1 : 0)
            case .setPurpose(let purpose):
                rune_overlay_ime_purpose(window, purpose == .normal ? 0 : purpose == .password ? 1 : 2)
            case .setCursorArea(let area):
                guard area.count == 4 else { continue }
                let rect = handle.withLockedRuntime { $0.toWindow(area) }
                rune_overlay_ime_cursor(window, coordinate(rect[0]), coordinate(rect[1]),
                    max(1, coordinate(rect[2].rounded(.up))), max(1, coordinate(rect[3].rounded(.up))))
            }
        }
    }

    private func allowsXWayland(_ options: OverlayOptions) -> Bool {
        OverlayKeys.xwaylandAllowed(
            input: options.input.resolved(interactive: options.interactive),
            keyPolicy: options.keyPolicy,
            optIn: options.xwaylandInput
        )
    }

    private func makeRenderer() throws {
        guard let window, renderer == nil else { return }
        guard rune_overlay_make_current(window) != 0 else { throw DesktopWindowError(String(cString: rune_overlay_error())) }
        renderer = try PortableGLRenderer.forSurface(resolve: rune_overlay_gl_proc, isGLES: rune_overlay_uses_gles(window) != 0)
        if let renderer { handle?.withLockedRuntime { $0.installGpuTier(renderer.adapter) } }
        handle?.attachOverlayGpu(renderer?.gpuTracker)
    }

    func apply(_ command: DesktopOverlayCommand) {
        timerRequestedFrame = false
        guard let handle else { close(); return }
        let options = handle.desktopConfiguration().options
        keyWatchdog?.recordTurn()
        defer { syncKeyboard(handle) }
        let deferGPU = options.releaseGpuWhenHidden || options.releaseGpuAfter != nil
        if case .prewarm = command {
            if handle.waylandSurface == .sessionLock { return }
            if deferGPU, rune_overlay_wayland_session() != 0 { return }
        }
        // Layer surfaces may be closed by the compositor. Recreate on an explicit show.
        if window == nil || lost {
            switch command {
            case .show, .prewarm:
                if lost { close() }
                let prewarm: Bool
                if case .prewarm = command { prewarm = true } else { prewarm = false }
                do { try open(warmGPU: !prewarm || !deferGPU, prewarm: prewarm) } catch { handle.desktopFailure(String(describing: error)); return }
            default: return
            }
        }
        guard let window else { return }
        let layer = backend == RuneOverlayLayer
        if isWayland { rune_desktop_linux_overlay_scope(1) }
        defer { if isWayland { rune_desktop_linux_overlay_scope(-1) } }
        if let fallbackInput, !OverlayKeys.xwaylandAllowed(
            input: fallbackInput.active, keyPolicy: options.keyPolicy, optIn: options.xwaylandInput) {
            close()
            handle.desktopFailure("Interactive XWayland overlays require opt-in and cannot request keyboard focus")
            return
        }
        switch command {
        case .prewarm:
            guard !deferGPU, let renderer, rune_overlay_make_current(window) != 0 else { return }
            do { try handle.desktopPrewarm(at: now, viewport: logicalSize, scale: backing(window).scale, renderer: renderer) }
            catch {
                let reason = String(describing: error)
                if !handle.recordOverlayGpuFailure(.uncapturedError, reason) { handle.desktopFailure(reason) }
            }
        case let .show(duration):
            if layer && !layerMapped {
                handle.stepLayerConfigure(.start(.whole(rune_overlay_scale(window))))
                layerMapped = true
            }
            do {
                if !layer { try makeRenderer() }
            } catch {
                let reason = String(describing: error)
                if !handle.recordOverlayGpuFailure(.initFailed, reason) { handle.desktopFailure(reason) }
                return
            }
            guard configure() else { return }
            accessibility?.setVisible(true)
            rune_overlay_schedule(window, -1)
            if backend == RuneOverlayLock, sessionPanel?.role.configured != true {
                pendingLockReveal = duration
                return
            }
            // Include the keyboard mode in the initial layer commit. Once
            // mapped, requestFocus associates the role with the watchdog.
            if backend == RuneOverlayLayer, supportsKeys(options, window) {
                let mode = OverlayKeys.layerShellInteractivity(policy: options.keyPolicy,
                    protocolVersion: rune_overlay_layer_version(window), holdKeys: handle.desktopKeysHeld())
                rune_overlay_set_keyboard(window, mode.rawValue)
            }
            if fallbackInput?.show() == true {
                rune_overlay_x11_discard_input(window)
                applyInput(options)
            }
            rune_overlay_show(window, 1, duration)
            if layer { activation.mapped(window) }
            requestFocus(window, options: options, held: handle.desktopKeysHeld())
            syncOrigin()
        case let .hide(duration):
            keyboardFocused = false
            modifiers = .none
            if duration == 0 { presentation.close() }
            _ = answerShellRequests(handle, at: now)
            accessibility?.setVisible(false)
            if pendingLockReveal != nil { close(); return }
            fallbackInput?.hide()
            applyInput(handle.desktopConfiguration().options)
            setInteractivity(window, options: options, mode: .none)
            rune_overlay_show(window, 0, duration)
            layerState.reconcile(window: window, options: handle.desktopConfiguration().options, shown: false, closing: false)
            schedule(nil)
        case .activationToken(let reply):
            // The handle can already reflect a hide queued after this request.
            // Command order and the actual native mapping decide eligibility.
            guard layer, rune_overlay_wayland_surface(window) != nil else { reply.finish(nil); return }
            activation.mapped(window)
            activation.begin(reply, window: window)
            if activation.pending { rune_overlay_schedule_gpu_poll(window) }
        case .refollow:
            let target = backend == RuneOverlayLayer
                ? LinuxLayerShellPlacementState.underPointerIndex(window: window) ?? -1
                : rune_overlay_pointer_monitor(window)
            let current = layerState.monitorIndex
            if refollow.sample(current: current >= 0 ? Int(current) : nil,
                               pointer: target >= 0 ? Int(target) : nil,
                               underPointer: options.display == .underPointer) != nil {
                configure(refollow: true)
                rune_overlay_redraw(window)
            } else if options.resolvedPlacement?.isFollowPointer == true {
                // User dragging may have relinquished the native watch on this same output.
                configure()
            }
        case .pointerEdge:
            guard handle.overlayPositionManaged, options.resolvedPlacement?.pointerOffset != nil else { return }
            configure()
        case .configure:
            if layer, let display = lastDisplay, let previous = lastLayer,
               WaylandLayerSizing.shouldRecreateLayer(
                    currentDisplay: display, currentLayer: previous,
                    supportsSetLayer: rune_overlay_layer_version(window) >= 2,
                    requestedDisplay: options.display, requestedLayer: options.waylandLayer.layer,
                    isLayer: true) {
                close()
                if handle.desktopPresence().isShown { apply(.show(0)) }
                return
            }
            guard configure() else { return }
            rune_overlay_redraw(window)
        case .outside:
            guard backend != RuneOverlayLock else { return }
            layerState.reconcile(window: window, options: options, shown: handle.desktopPresence().isShown, closing: false)
        case .inhibition:
            syncInhibition(options, window)
            handle.desktopCapabilities(capabilities(options, window: window))
        case .releaseKeys:
            setInteractivity(window, options: options, mode: .none)
        case .focus:
            if handle.desktopPresence().isShown {
                requestFocus(window, options: options, held: true)
            }
        case .wake, .armTimer:
            if handle.drainShownPointers(at: now) > 0 {
                _ = answerShellRequests(handle, at: now)
                _ = handle.applyInput()
                syncKeyboard(handle)
            }
            reconcileRelease(handle, window: window)
            if let accessibility {
                var focus = false
                handle.withLockedRuntime { rt in
                    _ = accessibility.pump(runtime: rt, at: now) { focus = true }
                }
                if focus && handle.desktopPresence().isShown && OverlayKeys.canTakeKeys(handle.desktopConfiguration().options.keyPolicy) {
                    requestFocus(window, options: options, held: true)
                }
            }
            rune_overlay_redraw(window)
        case .release, .discardSurface: close()
        }
    }

    @discardableResult
    private func configure(fitted: OverlayGeometry.Placement? = nil, refollow: Bool = false) -> Bool {
        guard let handle, let window else { return false }
        let (requested, options, _) = handle.desktopConfiguration()
        if backend == RuneOverlayLock, sessionPanel != nil {
            // The assigned output cannot change during a lock role's lifetime.
            applyInput(options)
            return true
        }
        let policy = handle.overlayPointerEdge
        let retarget = handle.takeDisplayRetarget()
        // GDK retains the chosen monitor independently of the actual panel's
        // location. Its index is resolved again after every topology change.
        let pin = !retarget && lastDisplay == .underPointer && !options.followPointer &&
            !refollow && options.resolvedPlacement?.pointerOffset != nil
        lastDisplay = options.display
        lastLayer = options.waylandLayer.layer
        var index: Int32 = -1, underPointer = false, name: String?
        switch options.display {
        case .primary: break
        case .underPointer: underPointer = true
        case .index(let i): index = Int32(exactly: i) ?? -1
        case .named(let n): name = n
        case .id, .native:
            let screens = try? DesktopDisplays.connected()
            if backend == RuneOverlayLayer, let screens,
               WaylandOverlayOutput.resolve(options.display, connected: screens) == .gone {
                // Losing a targeted output hides the panel without failing its backend.
                _ = handle.stepLayerConfigure(.outputGone)
                if handle.desktopPresence().isDrawing { handle.hide() }
                return false
            }
            let native: NativeDisplayId?
            if case .native(let id) = options.display { native = id }
            else if case .id(let id) = options.display { native = id.native }
            else { native = nil }
            switch native {
            case .other(let n): index = Int32(exactly: n) ?? -1
            case .x11Crtc, .x11Output, .wayland:
                if backend == RuneOverlayXWayland, let native {
                    let screen = screens?.first { $0.matches(native) }
                    index = XWaylandMonitorSelection.fallbackIndex(window, native: native, screen: screen,
                        scale: xftScale ?? 1) ?? -1
                } else if let native, let screens,
                   let chosen = screens.first(where: { $0.matches(native) }) {
                    index = chosen.linuxDisplayIndex ?? -1
                    for alias in chosen.alternateNativeIds {
                        guard case .x11Output(let output) = alias else { continue }
                        let gtk = rune_overlay_monitor_for_output(window, output)
                        if gtk >= 0 { index = gtk; break }
                    }
                } else if case .wayland(let connector) = native, UInt32(connector) == nil {
                    name = connector
                }
            default: break
            }
        }
        var monitor = RuneOverlayRect()
        let layerBackend = backend == RuneOverlayLayer
        let wantsPointer = underPointer || options.resolvedPlacement?.pointerOffset != nil
        let trackedXWayland = backend == RuneOverlayXWayland && wantsPointer
            ? XWaylandMonitorSelection.trackedPointer(window, scale: xftScale ?? 1) : nil
        if underPointer, isWayland, let tracked = LinuxLayerShellPlacementState.underPointerIndex(window: window) {
            index = tracked
        }
        if pin, underPointer, rune_overlay_monitor_index(window) >= 0 {
            index = rune_overlay_monitor_index(window)
            underPointer = false
        } else if underPointer, let trackedXWayland {
            index = trackedXWayland.monitor
            underPointer = false
        }
        rune_overlay_monitor(window, index, underPointer ? 1 : 0, name, &monitor)
        layerState.monitorIndex = rune_overlay_monitor_index(window)
        let units = backing(window)
        let area = units.size(monitor.width, monitor.height)
        let scale = units.scale
        if backend == RuneOverlayLock {
            logicalSize = area
            _ = handle.prepareNativeFit(NativeOverlaySizing(options: options, workArea: area, scale: scale,
                                                            stretched: .both, wholePoints: true))
            applyInput(options)
            return true
        }
        if layerBackend {
            WaylandPointerTrackers.updateFocusedOutput(display: LinuxLayerShellPlacementState.displayKey,
                owner: pointerOwner, outputId: UInt32(exactly: layerState.monitorIndex))
        }
        let maxPixels = renderer?.gpuLimits.maxTextureDimension2D ?? OverlaySizing.defaultMaxPhysDim
        let sizing = NativeOverlaySizing(options: options, workArea: area, scale: scale,
            stretched: layerBackend ? options.compositorSizedAxes(edge: requested.edge) : .none, wholePoints: true,
            maxPhysDim: maxPixels)
        let liveSize = layerBackend ? layerState.configuredSpan : nil
        let placement = fitted ?? handle.prepareNativeFit(sizing, liveSize: liveSize)
        let target = sizing.fittedTarget(size: placement.size)
        let pointer: (Float, Float)?
        if target?.pointerOffset != nil, let trackedXWayland,
           trackedXWayland.monitor == layerState.monitorIndex, let point = trackedXWayland.point {
            // Coordinates reported on Wayland are already logical points.
            pointer = point
        } else if target?.pointerOffset != nil {
            pointer = layerState.pointer(window: window, layerBackend: layerBackend,
                                         projectOutside: target?.isFollowPointer == true).map {
                ($0.0 * units.pointsPerUnit, $0.1 * units.pointsPerUnit)
            }
        } else { pointer = nil }
        let r = OverlayGeometry.localRectWithPointer(at: placement, placement: target, area: area,
                                                     pointer: pointer, policy: policy)
        func position(_ p: Float) -> Int32 { coordinate((p / units.pointsPerUnit).rounded()) }
        let maxUnits = max(1, Int32(clamping: maxPixels / UInt32(max(1, rune_overlay_scale(window)))))
        func extent(_ size: Float) -> Int32 {
            if backend == RuneOverlayXWayland {
                return min(maxUnits, Int32(UInt16.max), max(1, position(size)))
            }
            return min(maxUnits, max(1, coordinate(size.rounded(.up))))
        }
        let rect = RuneOverlayRect(x: position(r[0]), y: position(r[1]), width: extent(r[2]), height: extent(r[3]))
        logicalSize = units.size(rect.width, rect.height)
        rune_overlay_level(window, Int32(options.level.rawValue))
        if backend == RuneOverlayX11 && !handle.overlayPositionManaged {
            rune_overlay_resize_in_place(window, rect.width, rect.height)
        } else {
            rune_overlay_drag_end(window)
            followArea = area
            followOrigin = (rect.x, rect.y)
            var follow: Int32 = underPointer && options.followPointer ? Int32(RuneOverlayFollowDisplay) : 0
            if target?.isFollowPointer == true { follow |= Int32(RuneOverlayFollowMotion) }
            rune_overlay_place(window, rect, target == .fullDisplay ? 1 : 0, follow)
        }
        if layerBackend {
            // zwlr_layer_surface_v1 layer, exclusive zone, anchors, margins and 0-sized stretched
            // axes (`layer_shell_machine::placement::compute_with`).
            let g = LayerShellPlacement.computeWith(at: placement, placement: target, layer: options.waylandLayer,
                                                    outputArea: (area.x, area.y), pointerAnchor: pointer, policy: policy)
            var geometry = RuneOverlayLayerGeometry(
                layer: options.waylandLayer.layer.rawValue, zone: g.exclusiveZone, anchor: g.anchor.gtkMask,
                top: g.margins.top, right: g.margins.right, bottom: g.margins.bottom, left: g.margins.left,
                width: min(maxUnits, Int32(clamping: g.width)), height: min(maxUnits, Int32(clamping: g.height)))
            rune_overlay_place_layer(window, &geometry)
            layerState.recordPlace(g)
            let stretched = options.compositorSizedAxes(edge: placement.edge)
            if stretched.any, target != .fullDisplay {
                let base = WaylandLayerSizing.stretchedBaseSize(
                    stretched: stretched, canvasSize: (logicalSize.x, logicalSize.y), liveSize: liveSize.map { ($0.x, $0.y) },
                    area: (area.x, area.y), insets: WaylandLayerSizing.spanInsetsForPlacement(
                        at: placement, placement: target, spanInsets: options.waylandLayer.spanInsets))
                logicalSize = Vec2(base.0, base.1)
            }
        }
        applyInput(options)
        syncInhibition(options, window)
        handle.desktopCapabilities(capabilities(options, window: window))
        layerState.reconcile(window: window, options: options, shown: handle.desktopPresence().isShown, closing: false)
        return true
    }

    /// This path changes only the native window origin, avoiding a fit/layout or redraw
    /// when the pointer moves within an output, even if the badge is click-through.
    private func followPointer(_ window: OpaquePointer, handle: OverlayHandle<State>) {
        guard backend == RuneOverlayX11, handle.overlayPositionManaged,
              case let .followPointer(offset) = handle.desktopConfiguration().options.resolvedPlacement else { return }
        let scale = backing(window).pointsPerUnit
        let point = layerState.pointer(window: window, layerBackend: false, projectOutside: true)
            .map { ($0.0 * scale, $0.1 * scale) }
        let origin = OverlayGeometry.placeAtPointer(
            size: (logicalSize.x, logicalSize.y), offset: offset, pointer: point,
            area: (followArea.x, followArea.y), policy: handle.overlayPointerEdge)
        let x = coordinate((origin.0 / scale).rounded()), y = coordinate((origin.1 / scale).rounded())
        guard followOrigin?.0 != x || followOrigin?.1 != y else { return }
        followOrigin = (x, y)
        rune_overlay_follow_move(window, x, y)
        // The resulting ConfigureNotify publishes the authoritative screen origin.
    }

    private func syncOrigin() {
        guard let handle, let window else { return }
        var x: Int32 = 0, y: Int32 = 0, px: Int32 = 0, py: Int32 = 0
        let known = rune_overlay_origin(window, &x, &y, &px, &py) != 0
        nativeOrigin = (x, y)
        let scale = backing(window).scale
        handle.publishScreenTransform(known && handle.desktopPresence().isShown ? ((x, y), scale) : nil)
        let origin = known ? WindowEvent.screenOrigin((x, y), primary: (px, py), scale: scale) : .zero
        handle.withLockedRuntime { runtime in
            runtime.setWindowOrigin(origin, at: now)
            runtime.setWindowPixels(known ? (x, y) : nil)
        }
    }

    private func coordinate(_ x: Float) -> Int32 {
        guard x.isFinite else { return 0 }
        return Int32(max(Double(Int32.min), min(Double(Int32.max), Double(x))))
    }

    private func applyInput(_ options: OverlayOptions) {
        guard let window else { return }
        var mode = options.input.resolved(interactive: options.interactive)
        pointerInput = mode
        if backend == RuneOverlayToplevel && mode == .regions { mode = .all }
        if fallbackInput != nil {
            fallbackInput?.setInput(options.xwaylandInput ? mode : .none)
            mode = fallbackInput?.active ?? .none
        }
        let enabled = handle?.desktopPresence().isShown == true
        rune_overlay_observe_regions(window, enabled && mode == .regions ? 1 : 0)
        let all = enabled && mode == .all
        let target = enabled && mode == .regions ? regions : []
        let scale = isWayland ? nil : backing(window).scale
        inputScale = scale
        inputShape.apply(target, all: all, x11Scale: scale) { shape in
            shape.withUnsafeBufferPointer { buffer in
                buffer.withMemoryRebound(to: RuneOverlayRect.self) { rects in
                    let count = Int32(clamping: rects.count)
                    if scale != nil {
                        return rune_overlay_x11_input(window, all ? 1 : 0, rects.baseAddress, count) != 0
                    }
                    rune_overlay_input(window, all ? 1 : 0, rects.baseAddress, count)
                    return true
                }
            }
        }
    }

    private func schedule(_ deadline: Double?) {
        guard let window, let handle else { return }
        let next = [deadline, handle.desktopPresence().deadline].compactMap { $0 }.min()
        rune_overlay_schedule(window, next.map { max(0, $0 - now) } ?? -1)
    }

    func receive(_ event: RuneOverlayEvent) -> Bool {
        guard let window, let handle else { return false }
        if isWayland { rune_desktop_linux_overlay_scope(1) }
        defer { if isWayland { rune_desktop_linux_overlay_scope(-1) } }
        keyWatchdog?.recordTurn()
        defer { syncKeyboard(handle) }
        let time = now
        // Input, configure and producer wakes supersede a due timer. A
        // compositor-owned or lock-surface redraw must restore its pixels.
        let timer = timerRequestedFrame && backend != RuneOverlayLock
        timerRequestedFrame = false
        switch event.kind {
        case RuneOverlayDraw:
            if backend == RuneOverlayLayer {
                guard layerMapped, handle.desktopPresence().isDrawing else { return true }
                if handle.configuringLayer {
                    guard case .attach? = handle.stepLayerConfigure(.configured(
                        width: UInt32(clamping: event.width), height: UInt32(clamping: event.height),
                        scale: LayerShellSurfaceScale.fractional120(rune_overlay_fractional_scale(window))
                            ?? .whole(event.scale))) else { return true }
                }
            }
            if backend == RuneOverlayLock,
               sessionPanel?.prepareDraw(width: event.width, height: event.height) != true { return true }
            if let delay = handle.overlayHoldDelay() {
                schedule(time + delay)
                return true
            }
            if backend == RuneOverlayLayer, layerState.recordConfigure(event.width, event.height) {
                layerState.reconcile(window: window, options: handle.desktopConfiguration().options,
                                     shown: handle.desktopPresence().isShown, closing: false)
            }
            let units = XWaylandOverlayScale(gtkScale: event.scale, desktop: xftScale,
                                             fractional120: rune_overlay_fractional_scale(window))
            let viewport = units.size(event.width, event.height)
            if let next = handle.prepareLiveFit(at: time, viewport: viewport, scale: units.scale),
               next.size != logicalSize {
                configure(fitted: next)
                rune_overlay_redraw(window)
                return true
            }
            do {
                try makeRenderer()
                announceCreated()
                guard let renderer, let batch = handle.desktopRenderFrame(at: time,
                    viewport: viewport, scale: units.scale, renderer: renderer, window: window,
                    refreshMilliHz: rune_overlay_refresh_millihz(window), timer: timer)
                else { return true }
                if !batch.unchanged {
                    handle.overlayTextureAcquired()
                    defer { handle.overlayTextureReleased() }
                    let activity = try handle.desktopDraw(batch.frame, at: time, renderer: renderer)
                    sessionPanel?.presented()
                    guard !handle.pollTerminalGpuLoss() else { return true }
                    let feedback = handle.withLockedRuntime { runtime in
                        presentation.prepare(runtime, reports: nil) { rune_overlay_presentation_open(window) }
                    }
                    guard rune_overlay_present(window) != 0 else {
                        throw DesktopWindowError("Unable to present a fractional Wayland panel")
                    }
                    GpuEvents.presented()
                    handle.desktopSubmitted(batch.frame, scale: units.scale, renderer: renderer,
                                            activity: activity, feedback: feedback)
                    if presentation.pending { rune_overlay_schedule_gpu_poll(window) }
                }
                if renderer.needsSurfaceCompletionPoll && renderer.pollSurfaceCompletions() {
                    rune_overlay_schedule_gpu_poll(window)
                }
                handle.withLockedRuntime { accessibility?.update(runtime: $0, windowX: nativeOrigin.x, windowY: nativeOrigin.y) }
                if inputShape.requiresRetry || regions != batch.regions || (!isWayland && inputScale != units.scale) {
                    regions = batch.regions
                    applyInput(handle.desktopConfiguration().options)
                }
                if let next = handle.takeNativeFit(), next.size != logicalSize {
                    // GTK applies the new allocation on its next configure.
                    // Request it once and wait for that surface to be drawable.
                    configure(fitted: next)
                    rune_overlay_redraw(window)
                }
                let answered = answerShellRequests(handle, at: time)
                schedule(batch.isAnimating || answered ? time : batch.nextWake)
            } catch {
                rune_overlay_show(window, 0, 0)
                let reason = String(describing: error)
                if !handle.recordOverlayGpuFailure(.surfaceFailed, reason) { handle.desktopSurfaceRefused(reason) }
            }
        case RuneOverlayPollGPU:
            activation.poll()
            if activation.pending { rune_overlay_schedule_gpu_poll(window) }
            if dragSource.active {
                handle.withLockedRuntime { dragSource.poll(runtime: $0, at: time) }
                if dragSource.active { rune_overlay_schedule_gpu_poll(window) }
                else { rune_overlay_redraw(window) }
            }
            if handle.withLockedRuntime({ presentation.poll($0) }) { rune_overlay_redraw(window) }
            if presentation.pending { rune_overlay_schedule_gpu_poll(window) }
            if let renderer, renderer.needsSurfaceCompletionPoll {
                if rune_overlay_make_current(window) == 0 {
                    handle.attachOverlayGpu(nil)
                    renderer.abandon()
                    self.renderer = nil
                } else if renderer.pollSurfaceCompletions() {
                    rune_overlay_schedule_gpu_poll(window)
                }
            }
        case RuneOverlayDue:
            handle.advanceDue(at: time)
            handle.withLockedRuntime { $0.handOverPrimaryDue() }
            if handle.desktopPresence().isDrawing {
                timerRequestedFrame = true
                rune_overlay_redraw(window)
            } else {
                // The logical deadline can precede the last GTK fade tick.
                // Commit the unmap before the queued compositor sync runs.
                rune_overlay_show(window, 0, 0)
            }
            schedule(nil)
        case RuneOverlayUnmapping:
            layerMapped = false
            layerState.clearConfigure()
            handle.stepLayerConfigure(.cancel)
            if backend == RuneOverlayLock {
                // GTK will unmap by attaching a null buffer, illegal on a live lock role.
                sessionPanel?.detach()
                sessionPanel = nil
                lost = true
            }
            activation.unmap()
            presentation.close()
            handle.withLockedRuntime { $0.releaseOverlayBackdrop() }
        case RuneOverlayGLGone:
            presentation.close()
            handle.withLockedRuntime { $0.discardPresentations() }
            handle.attachOverlayGpu(nil)
            if event.active != 0 { renderer?.close() } else { renderer?.abandon() }
            renderer = nil
        case RuneOverlayClosed:
            handle.stepLayerConfigure(.closed)
            activation.close()
            handle.withLockedRuntime { dragSource.close(runtime: $0, at: time) }
            keyWatchdog?.stop()
            keyWatchdog = nil
            endInhibition(window)
            presentation.close()
            handle.withLockedRuntime { $0.discardPresentations() }
            lost = true
            layerState.reconcile(window: window, options: handle.desktopConfiguration().options, shown: false, closing: true)
            accessibility?.setVisible(false)
            rune_overlay_show(window, 0, 0)
            handle.desktopFailure("The compositor closed the Linux overlay")
        case RuneOverlayMonitor: configure()
        case RuneOverlayFollow: followPointer(window, handle: handle)
        case RuneOverlayGeometry: handle.releaseOverlayHold(); syncOrigin()
        case RuneOverlayFocus:
            guard keyboardFocused != (event.active != 0) else { return false }
            handle.releaseOverlayHold()
            keyboardFocused = event.active != 0
            if backend == RuneOverlayLayer {
                WaylandPointerTrackers.recordFocus(display: LinuxLayerShellPlacementState.displayKey,
                    owner: pointerOwner, focused: keyboardFocused, outputId: UInt32(exactly: layerState.monitorIndex))
            }
            handle.deliverNativeFocus(keyboardFocused, at: time)
            if event.active == 0 {
                modifiers = .none
                syncKeyboard(handle)
                hostImeSync.clear()
            }
            rune_overlay_redraw(window)
        case RuneOverlayOutsideConfigure, RuneOverlayOutsideClosed, RuneOverlayOutsideMotion,
             RuneOverlayOutsideLeave, RuneOverlayOutsideButton, RuneOverlayOutsideTouch:
            // Outside-press catcher (`OverlayCore::deliver_outside_press`).
            var delivered = false
            for button in layerState.receive(event, window: window) {
                delivered = handle.deliverOutsidePress(button) || delivered
            }
            if delivered { _ = answerShellRequests(handle, at: time); rune_overlay_redraw(window) }
        default: return input(event, handle: handle, window: window, at: time)
        }
        return true
    }

    private func input(_ event: RuneOverlayEvent, handle: OverlayHandle<State>, window: OpaquePointer, at time: Double) -> Bool {
        if pointerInput == .none && (event.kind == RuneOverlayMotion || event.kind == RuneOverlayLeave) {
            return false
        }
        let mods = Mods(shift: event.modifiers & UInt32(RuneLinuxShift) != 0, ctrl: event.modifiers & UInt32(RuneLinuxControl) != 0,
                        alt: event.modifiers & UInt32(RuneLinuxAlt) != 0, logo: event.modifiers & UInt32(RuneLinuxSuper) != 0)
        if let fallbackInput, fallbackInput.active == .none || !fallbackInput.watching { return false }
        let windowPoint = backing(window).point(Float(event.x), Float(event.y))
        if event.kind == RuneOverlayMotion || (event.kind == RuneOverlayButton && event.code == 1 && event.active == 0) {
            if rune_overlay_drag_update(window) != 0 {
                handle.updateOverlayPosition(.dragMoved)
                syncOrigin()
            }
        }
        var edge: NativeInputEdge?
        var dragChanged = false
        let drew = handle.withLockedRuntime { runtime -> Bool in
            let previous = runtime.replacePointerTelemetry(LinuxOverlayInput.sample(event))
            defer { runtime.replacePointerTelemetry(previous) }
            switch event.kind {
            case RuneOverlayMotion:
                guard handle.acceptNativePointer(.move(.native)) else { return false }
                lastPoint = windowPoint
                if backend == RuneOverlayLayer { layerState.notePointer(windowPoint) }
                return runtime.overlayObserveWindowPointer(at: windowPoint, mods: mods, at: time)
            case RuneOverlayLeave:
                guard handle.acceptNativePointer(.leave(.native)) else { return false }
                // Upstream resets an in-flight pinch when the pointer leaves the surface.
                _ = LayerShellPinch.dispatch(LayerShellPinch.step(state: &pinch, event: .reset),
                                             to: runtime, at: runtime.pointerPosition, now: time)
                if runtime.hasPointerMap() { return runtime.observePointerLeave(at: time) }
                runtime.pointerExit(at: time)
            case RuneOverlayLost:
                guard handle.acceptNativePointer(.cancel(.native)) else { return false }
                edge = .pointer
                // `active` marks wl_touch.cancel: end the drag cancelled, never click (`b67f62711`).
                if event.active != 0 { runtime.cancelPointer(at: time) }
                else { runtime.windowReleaseLost(at: lastPoint, at: time) }
            case RuneOverlayPinch:
                let ev = LayerShellPinch.gdkEvent(phase: event.code, scale: event.dx, angleDeltaDegrees: event.dy)
                return LayerShellPinch.dispatch(LayerShellPinch.step(state: &pinch, event: ev),
                                                to: runtime, at: runtime.pointerPosition, now: time)
            case RuneOverlayWheel:
                guard handle.acceptNativePointer(.wheel(.native)) else { return false }
                // GDK positive Y scrolls the viewport down. Rune takes content motion.
                guard let point = runtime.mapWindowPoint(windowPoint) else { return false }
                let x = -Float(event.dx), y = -Float(event.dy)
                runtime.linuxWheel(x: x, y: y, precise: event.active != 0, at: point, mods: mods, now: time)
            case RuneOverlayButton:
                let button: PointerButton
                switch event.code {
                case 1: button = .primary
                case 2: button = .middle
                case 3: button = .secondary
                case 8: button = .back
                case 9: button = .forward
                default: return false
                }
                let ownership: OverlayOwnershipEvent = event.active != 0
                    ? .down(source: .native, button: button) : .up(source: .native, button: button)
                guard handle.acceptNativePointer(ownership) else { return false }
                edge = .pointer
                lastPoint = windowPoint
                if event.active != 0 {
                    // A click gives an X11 override-redirect overlay that may take keys the focus,
                    // as it does the macOS panel; the window manager gives an override-redirect window none (#1240).
                    if backend == RuneOverlayX11 && OverlayKeys.canTakeKeys(handle.desktopConfiguration().options.keyPolicy) {
                        rune_overlay_focus(window)
                    }
                }
                return runtime.hostInput(.pointer) {
                    runtime.dispatchMappedHostButton(
                        at: runtime.mapWindowPoint(windowPoint), button: button, pressed: event.active != 0,
                        mods: mods, at: time
                    )
                }
            case RuneOverlayKey:
                guard handle.acceptNativeKey() else { return false }
                if hostImeSync.stepKeysym(UInt32(bitPattern: event.code), pressed: event.active != 0,
                                           repeated: event.repeated != 0) {
                    rune_overlay_ime_reset(window)
                    return true
                }
                edge = .keyboard
                // GDK lock state (`GDK_LOCK_MASK`, keymap Num Lock) for `Tx.keyModifierState()` (`39ebfbf6f`).
                runtime.setKeyModifierState(HostKeyModifierState.linux(event.modifiers))
                if mods != modifiers {
                    dragChanged = runtime.dispatchLinuxModifiers(mods, refreshDrag: true, at: time)
                    modifiers = mods
                }
                return runtime.hostInput(event.active != 0 ? .keyPress : .keyRelease) {
                    LinuxOverlayInput.key(event, mods: mods, runtime: runtime, at: time)
                }
            case RuneOverlayText, RuneOverlayPreedit:
                guard handle.acceptNativeKey() else { return false }
                if event.kind == RuneOverlayText { edge = .keyboard }
                hostImeSync.stepDeadKey(.reset)
                return runtime.hostInput(.keyPress) {
                    LinuxOverlayInput.text(event, mods: mods, runtime: runtime, at: time, x11: !isWayland)
                }
            default: return false
            }
            return true
        }
        if event.kind == RuneOverlayButton && event.code == 1 && event.active != 0 || event.kind == RuneOverlayMotion {
            if handle.takeOverlayDragRequest(canMove: backend == RuneOverlayX11),
               rune_overlay_drag_begin(window) == 0 {
                handle.updateOverlayPosition(.leftReleased)
            }
        }
        if event.kind == RuneOverlayButton && event.code == 1 && event.active == 0 || event.kind == RuneOverlayLost {
            rune_overlay_drag_end(window)
            handle.updateOverlayPosition(.leftReleased)
        }
        if event.kind == RuneOverlayButton && event.active == 0 || event.kind == RuneOverlayLost { _ = handle.applyInput() }
        let immediate = edge.map { handle.dispatchOverlayInput($0, at: time) } ?? false
        if immediate {
            let next = handle.withLockedRuntime { runtime in
                accessibility?.update(runtime: runtime, windowX: nativeOrigin.x, windowY: nativeOrigin.y)
                return runtime.overlayInteractiveRegions()
            }
            if next != regions {
                regions = next
                applyInput(handle.desktopConfiguration().options)
            }
        }
        if immediate || event.kind == RuneOverlayMotion || event.kind == RuneOverlayButton {
            let cursor = handle.withLockedRuntime { $0.currentCursor() }
            let scale = backing(window).scale
            if let next = cursorState.next(cursor, active: true, scale: scale) {
                applyCursor(next, window: window, scale: scale)
            }
        }
        let answered = answerShellRequests(handle, at: time)
        if answered || drew || immediate || dragChanged { rune_overlay_redraw(window) }
        return drew
    }

    func drop(_ event: RuneOverlayDropEvent) -> UInt32 {
        guard let window, let handle, handle.desktopPresence().isShown else { return 0 }
        let at = now
        let action = handle.withLockedRuntime { runtime in
            pendingAsk.route(event, runtime: runtime, now: at, pointsPerUnit: backing(window).pointsPerUnit)
        }
        handle.releaseOverlayHold()
        rune_overlay_redraw(window)
        return UInt32(action?.rawValue ?? 0)
    }

    private func answerShellRequests(_ handle: OverlayHandle<State>, at time: Double, closing: Bool = false) -> Bool {
        let shown = !closing && handle.desktopPresence().isShown
        var startedDrag = false
        if let operation = handle.withLockedRuntime({ pendingAsk.take(runtime: $0, cancel: !shown) }) {
            rune_linux_overlay_drop_finish(dropTarget, operation)
        }
        let changed = handle.withLockedRuntime { rt in
            // A claimed primary selection is handed over in this turn, shown or hidden, without a drawn frame (4aabd469b).
            rt.handOverPrimaryDue()
            if shown, let window {
                startedDrag = dragSource.beginOverlayDrag(window: window, scale: backing(window).scale,
                                                          runtime: rt, at: time)
            } else if rt.takeDragOutStart() != nil {
                rt.finishDragOut(.cancelled, at: time)
            }
            guard rt.hasPopup else { return false }
            if shown && rt.usesPopupFallback {
                return rt.deliverPopupFallbackAndReleasePointerIfNeeded(at: time)
            }
            rt.cancelPopups()
            return true
        }
        if startedDrag, let window {
            // GDK owns the subsequent button release. Restore click-through
            // outside the interactive regions before the first drag motion.
            _ = handle.acceptNativePointer(.up(source: .native, button: .primary))
            _ = handle.applyInput()
            applyInput(handle.desktopConfiguration().options)
            if dragSource.active { rune_overlay_schedule_gpu_poll(window) }
        }
        return changed || startedDrag
    }

    private func applyCursor(_ cursor: Cursor, window: OpaquePointer, scale: Float) {
        let name: String
        switch cursor {
        case .default: name = "default"
        case .image(let image):
            guard let raster = cursorImages.raster(image, at: scale) else {
                rune_overlay_cursor(window, nil); return
            }
            let width = Int32(raster.width), height = Int32(raster.height)
            raster.rgba.withUnsafeBufferPointer { pixels in
                rune_overlay_image_cursor(window, pixels.baseAddress, width, height,
                    width, height, Int32(raster.hot.x), Int32(raster.hot.y))
            }
            return
        case .pointer: name = "pointer"
        case .text: name = "text"
        case .grab: name = "grab"
        case .grabbing: name = "grabbing"
        case .notAllowed: name = "not-allowed"
        case .move: name = "move"
        case .allScroll: name = "all-scroll"
        case .resizeColumn: name = "col-resize"
        case .resizeRow: name = "row-resize"
        case .resizeEw: name = "ew-resize"
        case .resizeNs: name = "ns-resize"
        case .resizeNwse: name = "nwse-resize"
        case .resizeNesw: name = "nesw-resize"
        case .resizeN: name = "n-resize"
        case .resizeE: name = "e-resize"
        case .resizeS: name = "s-resize"
        case .resizeW: name = "w-resize"
        case .crosshair: name = "crosshair"
        case .cell: name = "cell"
        case .zoomIn: name = "zoom-in"
        case .zoomOut: name = "zoom-out"
        case .alias: name = "alias"
        case .copy: name = "copy"
        case .help: name = "help"
        case .progress: name = "progress"
        case .wait: name = "wait"
        case .hidden: name = "none"
        }
        rune_overlay_cursor(window, name)
    }

    func supportsIdleInhibit() -> Bool {
        guard let window else { return false }
        return rune_overlay_supports_idle_inhibit(window) != 0
    }

    @discardableResult
    func setInhibitIdle(_ inhibit: Bool) -> Bool {
        guard let window else { return false }
        return rune_overlay_set_inhibit_idle(window, inhibit ? 1 : 0) != 0
    }

    func releaseGPUOnHide() -> Bool {
        guard let window, backend == RuneOverlayX11 else { return false }
        releaseRenderer(window)
        rune_overlay_park(window)
        return true
    }

    private func releaseRenderer(_ window: OpaquePointer) {
        handle?.attachOverlayGpu(nil)
        if let renderer {
            if rune_overlay_make_current(window) != 0 { renderer.close() } else { renderer.abandon() }
        }
        renderer = nil
    }

    func close() {
        activation.close()
        guard let window else { return }
        pendingLockReveal = nil
        sessionPanel?.detach()
        sessionPanel = nil
        if let handle {
            _ = handle.withLockedRuntime { pendingAsk.take(runtime: $0, cancel: true) }
        }
        rune_linux_overlay_drop_close(dropTarget)
        dropTarget = nil
        if let handle { handle.withLockedRuntime { dragSource.close(runtime: $0, at: now) } }
        else { _ = dragSource.disconnect() }
        keyWatchdog?.stop()
        keyWatchdog = nil
        endInhibition(window)
        presentation.close()
        if let handle {
            handle.withLockedRuntime { $0.releaseOverlayBackdrop() }
            let layer = isWayland
            if layer { rune_desktop_linux_overlay_scope(1) }
            defer { if layer { rune_desktop_linux_overlay_scope(-1) } }
            _ = answerShellRequests(handle, at: now, closing: true)
        }
        releaseRenderer(window)
        layerState.reconcile(window: window, options: handle?.desktopConfiguration().options ?? OverlayOptions(),
                             shown: false, closing: true)
        accessibility = nil
        WaylandPointerTrackers.clearFocus(display: LinuxLayerShellPlacementState.displayKey, owner: pointerOwner)
        self.window = nil
        inputShape = OverlayInputShape()
        inputScale = nil
        rune_overlay_free(window)
        LinuxOverlayPump.release()
        handle?.desktopClosed()
    }
}
#endif
