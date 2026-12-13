import Foundation

public extension LinuxTitlebar {
    /// An explicit override wins over the app's preference. Without either,
    /// keep the native frame unless a Wayland compositor needs client chrome.
    static func decideOwnFrame(
        titlebar: Titlebar?, forced: Bool?, wayland: Bool, needsClientFrame: () -> Bool
    ) -> Bool {
        guard let titlebar else { return false }
        if let forced { return forced }
        return titlebar.hasOwnFrame || wayland && needsClientFrame()
    }

    static func caption(
        _ titlebar: Titlebar, layout: ButtonLayout, maximized: Bool, fullScreen: Bool,
        resizable: Bool, wm: WindowManagerState, rtl: Bool = RuneLabels.shared.isRTL
    ) -> TitlebarCaption {
        let tiled = wm.tiledEdges ?? .none
        return .ownFrame(
            titlebar, layout: layout, rtl: rtl,
            window: WindowState(maximized: maximized, fullScreen: fullScreen, resizable: resizable,
                                minimizable: wm.actions.minimize != false,
                                maximizable: resizable && wm.actions.maximize != false,
                                tiled: Sides(top: tiled.top, right: tiled.right,
                                             bottom: tiled.bottom, left: tiled.left)))
    }
}

public extension TitlebarCaption {
    static func ownFrame(
        _ titlebar: Titlebar, layout: LinuxTitlebar.ButtonLayout,
        rtl: Bool = RuneLabels.shared.isRTL, window: LinuxTitlebar.WindowState
    ) -> Self {
        let floating = window.resizable && !window.maximized && !window.fullScreen
        var caption = TitlebarCaption(
            height: titlebar.height, hidden: window.fullScreen || !titlebar.hasControls,
            mirrored: layout.leading != rtl, maximized: window.maximized,
            minimizable: window.minimizable, maximizable: window.maximizable)
        caption.layout = layout
        caption.edges = .init(top: floating && !window.tiled.top,
                              right: floating && !window.tiled.right,
                              bottom: floating && !window.tiled.bottom,
                              left: floating && !window.tiled.left)
        return caption
    }
}

extension Runtime {
    /// Recompute caption and resize geometry together. An empty set of edges
    /// retains the frame wrapper while maximized and keeps application keys stable.
    @discardableResult
    func syncLinuxChrome(
        titlebar: Titlebar?, ownFrame: Bool, wayland: Bool, resizable: Bool,
        maximized: Bool, fullScreen: Bool, wm: WindowManagerState,
        layout: LinuxTitlebar.ButtonLayout, noGrab: Bool, rtl: Bool = RuneLabels.shared.isRTL
    ) -> Bool {
        let changedWM = syncWindowManagerState(wm)
        setWindowMenuTrigger(wayland ? (wm.actions.windowMenu == false ? .none : .onPress) :
                                (wm.actions.windowMenu == true ? .onRelease : .none))
        let current = ownFrame ? titlebar.map { viewTitlebarOverride.over($0) } : nil
        let caption = current.map {
            LinuxTitlebar.caption($0, layout: layout, maximized: maximized, fullScreen: fullScreen,
                                  resizable: resizable, wm: wm, rtl: rtl)
        }
        let width = caption?.width(scale: windowScale()) ?? 0
        let left = caption?.mirrored == true
        let insets = ChromeInsets(leading: left ? width : 0, trailing: left ? 0 : width,
                                  height: current?.height ?? 0)
        let (policy, borderless) = resizeEdgesConfig()
        let edges = TitlebarResizeEdges.serverResizeEdges(
            policy: policy, wayland: wayland, decorationMode: wm.decorationMode,
            noGrabCompositor: noGrab, borderless: borderless, ownFrame: ownFrame || caption != nil,
            window: TitlebarWindowState(maximized: maximized, fullScreen: fullScreen, resizable: resizable))
        let changed = changedWM || isMaximized() != maximized || isFullScreen() != fullScreen ||
            windowChromeInsets() != insets || kitHooks.titlebar.caption != caption ||
            serverResizeEdgesState.edges != edges
        setTitlebarInset(0)
        setChromeInsets(insets)
        setCaption(caption)
        setServerResizeEdges(edges)
        setMaximizedState(maximized)
        setFullScreenState(fullScreen)
        return changed
    }
}

#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux

extension X11WmState {
    static func decode(_ native: RuneLinuxChrome, previous: DecorationMode) -> WindowManagerState {
        func values(_ source: RuneLinuxWmValues) -> [UInt32]? {
            guard source.reply != nil else { return nil }
            return Array(UnsafeBufferPointer(start: source.values, count: Int(source.count)))
        }
        let monitor = native.monitor_width > 0 && native.monitor_height > 0 ?
            PixelRect(x: native.monitor_x, y: native.monitor_y, width: native.monitor_width, height: native.monitor_height) : nil
        let desktop = values(native.desktop)
        let workArea = resolveWorkArea(netWorkarea: values(native.workareas),
                                       currentDesktop: desktop?.count == 1 ? desktop?.first : nil,
                                       monitor: monitor)
        let extents = values(native.extents)
        let frame = extents.flatMap { $0.count == 4 ? $0 : nil } ?? [0, 0, 0, 0]
        let outer = PixelRect(
            x: Int32(clamping: Int64(native.x) - Int64(Int32(exactly: frame[0]) ?? 0)),
            y: Int32(clamping: Int64(native.y) - Int64(Int32(exactly: frame[2]) ?? 0)),
            width: UInt32(clamping: UInt64(native.width) + UInt64(frame[0]) + UInt64(frame[1])),
            height: UInt32(clamping: UInt64(native.height) + UInt64(frame[2]) + UInt64(frame[3])))
        let atoms = ActionAtoms(
            gtkShowWindowMenu: native.menu_atom, minimize: native.minimize_atom,
            maximizeHorz: native.max_h_atom, maximizeVert: native.max_v_atom,
            fullscreen: native.fullscreen_atom, close: native.close_atom,
            stateMaximizedHorz: native.max_h_state, stateMaximizedVert: native.max_v_state,
            stateFullscreen: native.fullscreen_state)
        return decodeWmState(RawSnapshot(
            frameExtents: extents, clientEdgeConstraints: values(native.client_edges),
            frameEdgeConstraints: values(native.frame_edges), wmState: values(native.state),
            allowedActions: values(native.allowed), netSupported: values(native.supported),
            gtkEdgeConstraintsAtom: native.edges_atom, actionAtoms: atoms, requestedDecorations: native.decorated,
            hasWmFrame: native.framed, isFullscreen: native.fullscreen, previousDecorationMode: previous,
            outerRect: outer, workArea: workArea))
    }
}

/// An SDL window owns its decorations for its lifetime. Window-manager
/// property changes invalidate only the native snapshot, never the owner.
struct LinuxChromeHost {
    let ownsFrame: Bool
    let wayland: Bool
    private var decorationManager: Int32?
    private var dirty = true
    private var resizable: Bool
    private var maximized = false
    private var fullScreen = false
    private var wm = WindowManagerState.default
    private var lastScale: Float = 0
    private var generation: UInt64?
    private var rtl: Bool?

    init<State>(_ app: App<State>, environment: [String: String]) {
        let options = app.windowOptionsValue
        let borderless = options.borderless || app.chromeStyle.borderless
        resizable = options.resizable
        wayland = rune_linux_is_wayland()
        var manager: Int32?
        let titlebar = !borderless && (wayland || rune_linux_is_x11()) ? app.customTitlebar : nil
        ownsFrame = LinuxTitlebar.decideOwnFrame(
            titlebar: titlebar, forced: LinuxTitlebar.forced(environment["RUNE_LINUX_FRAME"]), wayland: wayland
        ) {
            manager = rune_linux_decoration_manager()
            return manager == 0
        }
        decorationManager = manager
    }

    mutating func invalidate() { dirty = true }

    @MainActor @discardableResult
    mutating func update<State>(_ window: OpaquePointer, app: App<State>, runtime: Runtime<State>) -> Bool {
        let waylandReport = wayland ? WaylandToplevelReporter.snapshot(window, dirty: &dirty) : nil
        let changed = runtime.takeTitlebarChanged()
        let scale = runtime.windowScale()
        let nextGeneration = ownsFrame ? LinuxTitlebar.desktopLayoutGeneration : 0
        let nextRTL = ownsFrame && RuneLabels.shared.isRTL
        guard dirty || changed || generation != nextGeneration || rtl != nextRTL || lastScale != scale else { return false }
        if dirty {
            var native = RuneLinuxChrome()
            rune_linux_chrome_read(window, &native)
            defer { rune_linux_chrome_release(&native) }
            guard native.valid else { return false }
            maximized = native.maximized
            fullScreen = native.fullscreen
            resizable = native.resizable && app.windowOptionsValue.resizable
            if native.x11 {
                wm = X11WmState.decode(native, previous: wm.decorationMode)
            } else if native.wayland {
                if !ownsFrame && native.decorated && decorationManager == nil {
                    decorationManager = rune_linux_decoration_manager()
                }
                let client = ownsFrame || !native.decorated || native.client_border || decorationManager == 0
                let decoration: DecorationMode = client ? .client : decorationManager == 1 ? .server : .unknown
                wm = (waylandReport ?? .init()).decode(
                    decoration: decoration, resizable: resizable, closeable: app.windowOptionsValue.closable)
            }
            dirty = false
        }
        generation = nextGeneration
        rtl = nextRTL
        lastScale = scale
        return runtime.syncLinuxChrome(
            titlebar: app.customTitlebar, ownFrame: ownsFrame, wayland: wayland,
            resizable: resizable, maximized: maximized, fullScreen: fullScreen, wm: wm,
            layout: ownsFrame ? LinuxTitlebar.desktopLayout : .default,
            noGrab: ResizeBands.noGrabCompositor, rtl: nextRTL)
    }
}
#endif
