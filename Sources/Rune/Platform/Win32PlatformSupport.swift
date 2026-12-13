import Foundation

// =============================================================================
// Win32 Platform Core: Aspect Ratio, System Backdrop, Overlay Clicks, DWM Cloak,
// Dark Mode Menus, Window Options, Touch/Pen Input, Layered Overlays, Placement
// & Low-Level Pointer Hook
// (`platform/win32/{aspect_ratio,backdrop,clicks,cloak,dark_mode,window_options,
//   touch_input,layered,placement,pointer}.rs`)
// =============================================================================

// MARK: - Win32 Aspect Ratio (`platform/win32/aspect_ratio.rs`)

public enum Win32AspectRatio {
    /// Edge or corner being dragged in `WM_SIZING` (`WMSZ_*`).
    public enum SizingEdge: Sendable, Equatable, Hashable {
        case left
        case right
        case top
        case bottom
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight

        /// Decodes Win32 `WMSZ_*` `wParam` (`1...8`).
        public static func fromWmsz(_ wparam: UInt32) -> SizingEdge? {
            switch wparam {
            case 1: return .left
            case 2: return .right
            case 3: return .top
            case 4: return .topLeft
            case 5: return .topRight
            case 6: return .bottom
            case 7: return .bottomLeft
            case 8: return .bottomRight
            default: return nil
            }
        }
    }

    private static func saturatingAdd(_ a: Int32, _ b: Int32) -> Int32 {
        let (res, overflow) = a.addingReportingOverflow(b)
        if !overflow { return res }
        return b >= 0 ? Int32.max : Int32.min
    }

    private static func saturatingSub(_ a: Int32, _ b: Int32) -> Int32 {
        let (res, overflow) = a.subtractingReportingOverflow(b)
        if !overflow { return res }
        return b >= 0 ? Int32.min : Int32.max
    }

    /// Consume the WndProc's private rectangle copy. Zero maximums mean
    /// there is no tracking bound on that axis.
    static func adjustNativeSizingRect(
        _ rect: UnsafeMutablePointer<Int32>?, _ code: UInt32,
        _ dx: Int32, _ dy: Int32, _ width: Float, _ height: Float,
        _ minWidth: Int32, _ minHeight: Int32, _ maxWidth: Int32, _ maxHeight: Int32
    ) {
        guard let rect, let edge = SizingEdge.fromWmsz(code) else { return }
        let maxContent: (Int32, Int32)? = maxWidth > 0 || maxHeight > 0
            ? (maxWidth > 0 ? maxWidth : .max, maxHeight > 0 ? maxHeight : .max)
            : nil
        let input = Array(UnsafeBufferPointer(start: rect, count: 4))
        let adjusted = adjustSizingRect(rect: input, edge: edge, chrome: (dx, dy),
                                        ratio: (width, height), minContent: (minWidth, minHeight),
                                        maxContent: maxContent)
        for index in 0..<4 { rect[index] = adjusted[index] }
    }

    /// Adjusts a proposed Win32 `WM_SIZING` outer rectangle `[left, top, right, bottom]` so the
    /// client area holds `ratio = (w, h)` while keeping the opposite edge/corner anchored.
    public static func adjustSizingRect(
        rect: [Int32],
        edge: SizingEdge,
        chrome: (Int32, Int32),
        ratio: (Float, Float),
        minContent: (Int32, Int32)? = nil,
        maxContent: (Int32, Int32)? = nil
    ) -> [Int32] {
        guard rect.count == 4,
              ratio.0.isFinite, ratio.1.isFinite, ratio.0 > 0, ratio.1 > 0
        else { return rect }
        let r = Double(ratio.0) / Double(ratio.1)
        guard r.isFinite, r > 0 else { return rect }

        let chromeW = max(chrome.0, 0)
        let chromeH = max(chrome.1, 0)
        let propW = Double(max(Int64(rect[2]) - Int64(rect[0]) - Int64(chromeW), 1))
        let propH = Double(max(Int64(rect[3]) - Int64(rect[1]) - Int64(chromeH), 1))

        let minW = max(minContent?.0 ?? 1, 1)
        let minH = max(minContent?.1 ?? 1, 1)
        let maxBox: (Int32, Int32)? = maxContent.map { (max($0.0, minW), max($0.1, minH)) }

        let wLo = max(max(Double(minW), Double(minH) * r), max(1.0, r))
        let wHi: Double = maxBox.map { min(Double($0.0), Double($0.1) * r) } ?? .infinity

        let rawW: Double
        let rawH: Double
        switch edge {
        case .left, .right:
            rawW = propW
            rawH = propW / r
        case .top, .bottom:
            rawW = propH * r
            rawH = propH
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let h = (propW * r + propH) / (r * r + 1.0)
            rawW = h * r
            rawH = h
        }

        func contentDimension(_ proposed: Double) -> Int32 {
            Int32(min(max(proposed.rounded(), 1), Double(Int32.max)))
        }
        var cw: Int32
        var ch: Int32
        if wLo <= wHi {
            let clampedW = min(max(rawW, wLo), wHi)
            let clampedH = clampedW / r
            cw = contentDimension(clampedW)
            ch = contentDimension(clampedH)
        } else {
            cw = contentDimension(rawW)
            ch = contentDimension(rawH)
        }

        cw = max(cw, minW)
        ch = max(ch, minH)
        if let (mxW, mxH) = maxBox {
            cw = min(cw, mxW)
            ch = min(ch, mxH)
        }

        let outerW = saturatingAdd(cw, chromeW)
        let outerH = saturatingAdd(ch, chromeH)

        switch edge {
        case .left:
            return [saturatingSub(rect[2], outerW), rect[1], rect[2], saturatingAdd(rect[1], outerH)]
        case .right:
            return [rect[0], rect[1], saturatingAdd(rect[0], outerW), saturatingAdd(rect[1], outerH)]
        case .top:
            return [rect[0], saturatingSub(rect[3], outerH), saturatingAdd(rect[0], outerW), rect[3]]
        case .bottom:
            return [rect[0], rect[1], saturatingAdd(rect[0], outerW), saturatingAdd(rect[1], outerH)]
        case .topLeft:
            return [saturatingSub(rect[2], outerW), saturatingSub(rect[3], outerH), rect[2], rect[3]]
        case .topRight:
            return [rect[0], saturatingSub(rect[3], outerH), saturatingAdd(rect[0], outerW), rect[3]]
        case .bottomLeft:
            return [saturatingSub(rect[2], outerW), rect[1], rect[2], saturatingAdd(rect[1], outerH)]
        case .bottomRight:
            return [rect[0], rect[1], saturatingAdd(rect[0], outerW), saturatingAdd(rect[1], outerH)]
        }
    }
}

// MARK: - Win32 System Backdrop (`platform/win32/backdrop.rs`)

public protocol Win32BackdropSeam {
    mutating func setSystemBackdrop(hwnd: Int, value: Int32) -> Int32
    mutating func setImmersiveDarkMode(hwnd: Int, dark: Bool) -> Int32
    mutating func setNCRenderingPolicy(hwnd: Int, policy: Int32) -> Int32
}

public extension Win32BackdropSeam {
    /// Older app-provided seams may not control the non-client area.
    mutating func setNCRenderingPolicy(hwnd: Int, policy: Int32) -> Int32 { -1 }
}

public enum Win32SystemBackdrop {
    /// Minimum Windows 11 build documenting `DWMWA_SYSTEMBACKDROP_TYPE` (22H2).
    public static let minBackdropBuild: UInt32 = 22621

    public static let dwmsbtNone: Int32 = 1
    public static let dwmsbtMainWindow: Int32 = 2
    public static let dwmsbtTransientWindow: Int32 = 3
    public static let dwmsbtTabbedWindow: Int32 = 4

    /// Support bitmask for Windows-eligible backdrops (`mica | micaAlt | acrylic`).
    public static let windowsAllSupportMask: UInt8 = (1 << 0) | (1 << 1) | (1 << 2)

    public enum Dx12SwapchainKind: Sendable, Equatable {
        case dxgiFromHwnd
        case dxgiFromVisual
    }

    public enum GpuDeviceType: Sendable, Equatable {
        case discreteGpu
        case integratedGpu
        case virtualGpu
        case cpu
        case other
    }

    public struct Inputs: Sendable, Equatable {
        public var requested: WindowBackdrop
        public var build: UInt32?
        public var transparent: Bool
        public var swapchain: Dx12SwapchainKind
        public var alphaMode: SurfaceCompositeAlphaMode?
        public var cpuPainter: Bool
        public var deviceType: GpuDeviceType?

        public init(
            requested: WindowBackdrop = .none,
            build: UInt32? = 22621,
            transparent: Bool = true,
            swapchain: Dx12SwapchainKind = .dxgiFromVisual,
            alphaMode: SurfaceCompositeAlphaMode? = .preMultiplied,
            cpuPainter: Bool = false,
            deviceType: GpuDeviceType? = .discreteGpu
        ) {
            self.requested = requested
            self.build = build
            self.transparent = transparent
            self.swapchain = swapchain
            self.alphaMode = alphaMode
            self.cpuPainter = cpuPainter
            self.deviceType = deviceType
        }
    }

    public enum AppliedBackdrop: Sendable, Equatable {
        case untouched
        case cleared
        case active(WindowBackdrop)
    }

    public struct BackdropSync: Sendable, Equatable {
        public var active: WindowBackdrop
        public var opaqueFallback: Bool

        public init(active: WindowBackdrop, opaqueFallback: Bool) {
            self.active = active
            self.opaqueFallback = opaqueFallback
        }
    }

    /// The host can switch an opaque composition surface to premultiplied
    /// alpha. Advertise support before that switch, and activate only afterwards.
    public static func hostSupportsDwm(_ inputs: Inputs) -> Bool {
        guard let build = inputs.build, build >= minBackdropBuild,
              inputs.swapchain == .dxgiFromVisual, !inputs.cpuPainter,
              let device = inputs.deviceType, device != .cpu else { return false }
        return inputs.transparent ? inputs.alphaMode == .preMultiplied : inputs.alphaMode != nil
    }

    public static func surfaceSupportsDwm(_ inputs: Inputs) -> Bool {
        inputs.transparent && hostSupportsDwm(inputs)
    }

    public static func windowsSupportedMask(_ inputs: Inputs) -> UInt8 {
        hostSupportsDwm(inputs) ? windowsAllSupportMask : 0
    }

    public static func eligibleBackdrop(_ inputs: Inputs) -> WindowBackdrop? {
        switch inputs.requested {
        case .mica, .micaAlt, .acrylic:
            return surfaceSupportsDwm(inputs) ? inputs.requested : nil
        case .none, .blur:
            return nil
        }
    }

    public static func dwmBackdropValue(_ backdrop: WindowBackdrop) -> Int32 {
        switch backdrop {
        case .none, .blur: return dwmsbtNone
        case .mica: return dwmsbtMainWindow
        case .micaAlt: return dwmsbtTabbedWindow
        case .acrylic: return dwmsbtTransientWindow
        }
    }

    public static func needsOpaqueFallback(
        isOverlay: Bool,
        transparent: Bool,
        requested: WindowBackdrop,
        active: WindowBackdrop
    ) -> Bool {
        !isOverlay && transparent && requested != .none && active == .none
    }

    public enum NCRenderingPolicy: Int32, Sendable {
        case useWindowStyle = 0
        case disabled = 1
    }

    public struct WindowFrameFlags: Equatable, Sendable {
        public var isOverlay: Bool
        public var borderless: Bool
        public var ownFrame: Bool
        public var undecoratedShadow: Bool

        public init(isOverlay: Bool = false, borderless: Bool = false, ownFrame: Bool = false,
                    undecoratedShadow: Bool = false) {
            self.isOverlay = isOverlay
            self.borderless = borderless
            self.ownFrame = ownFrame
            self.undecoratedShadow = undecoratedShadow
        }

        /// Only an unframed, transparent GPU window without a material or shadow
        /// may disable non-client rendering. All other windows keep DWM's policy.
        public func policy(_ inputs: Inputs, active: WindowBackdrop) -> NCRenderingPolicy {
            inputs.transparent && borderless && !ownFrame && !undecoratedShadow
                && !inputs.requested.isActive && !active.isActive && !inputs.cpuPainter
                ? .disabled : .useWindowStyle
        }
    }

    public struct NCRenderingTracker: Equatable, Sendable {
        public private(set) var applied: NCRenderingPolicy?

        public init() {}

        public mutating func sync<S: Win32BackdropSeam>(
            hwnd: Int, target: NCRenderingPolicy, forceReapply: Bool, seam: inout S
        ) {
            let needsCall = target == .disabled ? forceReapply || applied != .disabled : applied == .disabled
            if needsCall && seam.setNCRenderingPolicy(hwnd: hwnd, policy: target.rawValue) >= 0 {
                applied = target
            }
        }
    }

    public struct BackdropTracker: Sendable, Equatable {
        public private(set) var nonClient = NCRenderingTracker()
        public private(set) var applied: AppliedBackdrop = .untouched
        public private(set) var appliedDark: Bool? = nil

        public init() {}

        public mutating func sync<S: Win32BackdropSeam>(
            hwnd: Int,
            inputs: Inputs,
            isOverlay: Bool,
            forceReapply: Bool,
            dark: Bool?,
            seam: inout S
        ) -> BackdropSync {
            sync(hwnd: hwnd, inputs: inputs, frame: WindowFrameFlags(isOverlay: isOverlay),
                 forceReapply: forceReapply, dark: dark, seam: &seam)
        }

        public mutating func sync<S: Win32BackdropSeam>(
            hwnd: Int, inputs: Inputs, frame: WindowFrameFlags, forceReapply: Bool,
            dark: Bool?, seam: inout S
        ) -> BackdropSync {
            let previous: WindowBackdrop
            if case .active(let value) = applied { previous = value } else { previous = .none }
            let before = frame.policy(inputs, active: previous)
            if before == .useWindowStyle {
                nonClient.sync(hwnd: hwnd, target: before, forceReapply: forceReapply, seam: &seam)
            }
            let target = Win32SystemBackdrop.eligibleBackdrop(inputs)
            let active: WindowBackdrop
            if let backdrop = target {
                if let isDark = dark, (forceReapply || appliedDark != isDark) {
                    _ = seam.setImmersiveDarkMode(hwnd: hwnd, dark: isDark)
                    appliedDark = isDark
                }
                let needsCall = forceReapply || applied != .active(backdrop)
                if !needsCall {
                    active = backdrop
                } else {
                    let hr = seam.setSystemBackdrop(hwnd: hwnd, value: Win32SystemBackdrop.dwmBackdropValue(backdrop))
                    if hr >= 0 {
                        applied = .active(backdrop)
                        active = backdrop
                    } else {
                        if case .active = applied {
                            _ = seam.setSystemBackdrop(hwnd: hwnd, value: dwmsbtNone)
                            applied = .cleared
                        }
                        appliedDark = nil
                        active = .none
                    }
                }
            } else {
                if case .active = applied {
                    _ = seam.setSystemBackdrop(hwnd: hwnd, value: dwmsbtNone)
                    applied = .cleared
                    appliedDark = nil
                }
                active = .none
            }
            let after = frame.policy(inputs, active: active)
            if after == .disabled || before != .useWindowStyle {
                nonClient.sync(hwnd: hwnd, target: after, forceReapply: forceReapply, seam: &seam)
            }
            let opaqueFallback = Win32SystemBackdrop.needsOpaqueFallback(
                isOverlay: frame.isOverlay,
                transparent: inputs.transparent,
                requested: inputs.requested,
                active: active
            )
            return BackdropSync(active: active, opaqueFallback: opaqueFallback)
        }
    }
}

// MARK: - Win32 Overlay Click Queue (`platform/win32/clicks.rs`)

public enum Win32Clicks {
    public struct Click: Sendable, Equatable {
        public var down: Bool
        public var x: Float
        public var y: Float

        public init(down: Bool, x: Float, y: Float) {
            self.down = down
            self.x = x
            self.y = y
        }
    }

    /// Takes the oldest click when it matches `down`; leaves mismatched clicks queued.
    public static func takeClick(_ clicks: inout [Click], down: Bool) -> (Float, Float)? {
        guard let first = clicks.first, first.down == down else { return nil }
        clicks.removeFirst()
        return (first.x, first.y)
    }
}

// MARK: - Win32 DWM Cloak (`platform/win32/cloak.rs`)

public protocol Win32CloakSeam {
    mutating func setCloaked(_ cloaked: Bool) -> Bool
    mutating func setTransitionsDisabled(_ disabled: Bool)
    mutating func dwmFlush()
    mutating func activate()
}

public enum Win32Cloak {
    public enum CloakState: Sendable, Equatable {
        case lifted
        case held(until: Double, activate: Bool, suppressTransitions: Bool)

        public var isHeld: Bool { self != .lifted }

        public var deadline: Double? {
            if case .held(let until, _, _) = self { return until }
            return nil
        }

        public func step(_ event: CloakEvent) -> (CloakState, CloakEffect) {
            switch (self, event) {
            case (.lifted, .hold(let until, let activate, let suppress)):
                return (
                    .held(until: until, activate: activate, suppressTransitions: suppress),
                    .cloak(suppressTransitions: suppress)
                )
            case (.held(_, let wasAct, let wasSup), .hold(let until, let activate, let suppress)):
                return (
                    .held(until: until, activate: wasAct || activate, suppressTransitions: wasSup || suppress),
                    (!wasSup && suppress) ? .suppressTransitions : .none
                )
            case (.held(_, let activate, let suppress), .extend(let until)):
                return (.held(until: until, activate: activate, suppressTransitions: suppress), .none)
            case (.held(_, let activate, let suppress), .lift):
                return (.lifted, .uncloak(activate: activate, restoreTransitions: suppress))
            case (.held(_, _, let suppress), .hidden):
                return (.lifted, .uncloak(activate: false, restoreTransitions: suppress))
            case (.held(let until, let activate, let suppress), .tick(let now)) where until <= now:
                return (.lifted, .uncloak(activate: activate, restoreTransitions: suppress))
            default:
                return (self, .none)
            }
        }
    }

    public enum CloakEvent: Sendable, Equatable {
        case hold(until: Double, activate: Bool, suppressTransitions: Bool)
        case extend(until: Double)
        case lift
        case hidden
        case tick(now: Double)
    }

    public enum CloakEffect: Sendable, Equatable {
        case none
        case cloak(suppressTransitions: Bool)
        case suppressTransitions
        case uncloak(activate: Bool, restoreTransitions: Bool)
    }

    public struct CloakTracker: Sendable, Equatable {
        public private(set) var state: CloakState = .lifted

        public init() {}

        public var isHeld: Bool { state.isHeld }
        public var deadline: Double? { state.deadline }

        public mutating func applyWith<S: Win32CloakSeam>(_ event: CloakEvent, seam: inout S) {
            applyWithConcealed(event, concealed: false, seam: &seam)
        }

        public mutating func applyWithConcealed<S: Win32CloakSeam>(
            _ event: CloakEvent, concealed: Bool, seam: inout S
        ) {
            let (next, effect) = state.step(event)
            switch effect {
            case .none:
                state = next
            case .cloak(let suppress):
                if suppress { seam.setTransitionsDisabled(true) }
                if seam.setCloaked(true) {
                    state = next
                } else {
                    state = .lifted
                    if suppress { seam.setTransitionsDisabled(false) }
                    if !concealed, case .held(_, activate: true, _) = next { seam.activate() }
                }
            case .suppressTransitions:
                state = next
                seam.setTransitionsDisabled(true)
            case .uncloak(let activate, let restore):
                state = next
                if !concealed { _ = seam.setCloaked(false) }
                if restore {
                    seam.dwmFlush()
                    seam.setTransitionsDisabled(false)
                }
                if activate && !concealed { seam.activate() }
            }
        }
    }

    /// Whether a presented surface size matches the window's inner size (guarding zero / > maxDim).
    public static func sizeMatches(
        surface: (UInt32, UInt32),
        windowInner: (UInt32, UInt32),
        maxDim: UInt32
    ) -> Bool {
        if windowInner.0 == 0 || windowInner.1 == 0 || windowInner.0 > maxDim || windowInner.1 > maxDim {
            return true
        }
        return surface.0 == windowInner.0 && surface.1 == windowInner.1
    }
}

// MARK: - Win32 Dark Native Menus (`platform/win32/dark_mode.rs`)

public protocol Win32UxthemeSeam {
    mutating func setPreferredAppMode(_ mode: Int32)
    mutating func refreshColorPolicy()
    mutating func flushMenuThemes()
}

public enum Win32DarkMode {
    public static let allowDark: Int32 = 1
    public static let forceDark: Int32 = 2
    public static let forceLight: Int32 = 3

    public static let firstColorPolicyBuild: UInt32 = 17763
    public static let firstPreferredAppModeBuild: UInt32 = 18362

    public enum MenuTheme: Sendable, Equatable {
        case system
        case light
        case dark

        public var preferredAppMode: Int32 {
            switch self {
            case .system: return Win32DarkMode.allowDark
            case .light: return Win32DarkMode.forceLight
            case .dark: return Win32DarkMode.forceDark
            }
        }
    }

    public struct ModeActions: Sendable, Equatable {
        public var setMode: Int32?
        public var refresh: Bool
        public var flush: Bool

        public static let none = ModeActions(setMode: nil, refresh: false, flush: false)

        public init(setMode: Int32? = nil, refresh: Bool = false, flush: Bool = false) {
            self.setMode = setMode
            self.refresh = refresh
            self.flush = flush
        }

        public func run<S: Win32UxthemeSeam>(on seam: inout S) {
            if let mode = setMode { seam.setPreferredAppMode(mode) }
            if refresh { seam.refreshColorPolicy() }
            if flush { seam.flushMenuThemes() }
        }
    }

    /// Chooses Win32 menu theme for a focused window: stays in `.system` (`ALLOW_DARK`)
    /// unless the window diverges from `systemDark`.
    public static func menuThemeForWindow(
        effectiveScheme: ColorScheme,
        backdropDark: Bool?,
        systemDark: Bool
    ) -> MenuTheme {
        switch effectiveScheme {
        case .system:
            if let dark = backdropDark, dark != systemDark {
                return dark ? .dark : .light
            }
            return .system
        case .dark:
            return (backdropDark == false) ? .light : .dark
        case .light:
            return (backdropDark == true) ? .dark : .light
        }
    }

    /// Three-layer state for process-wide `PreferredAppMode` (query scope > popup > base).
    public struct ModeController: Sendable, Equatable {
        public private(set) var base: MenuTheme = .system
        public private(set) var popup: Bool? = nil
        public private(set) var queryDepth: UInt32 = 0
        public private(set) var applied: Int32 = 0
        public private(set) var pendingFlush: Bool = false

        public init() {}

        public var resolvedMode: Int32 {
            if queryDepth > 0 { return Win32DarkMode.allowDark }
            if let dark = popup { return dark ? Win32DarkMode.forceDark : Win32DarkMode.forceLight }
            return base.preferredAppMode
        }

        private mutating func syncAfterChange() -> ModeActions {
            let target = resolvedMode
            if applied != target {
                applied = target
                return ModeActions(setMode: target, refresh: false, flush: true)
            } else {
                if queryDepth > 0 { pendingFlush = true }
                return .none
            }
        }

        public mutating func setBase(_ theme: MenuTheme) -> ModeActions {
            base = theme
            return syncAfterChange()
        }

        public mutating func pushPopup(dark: Bool) -> (previous: Bool?, actions: ModeActions) {
            let prev = popup
            popup = dark
            return (prev, syncAfterChange())
        }

        public mutating func popPopup(previous: Bool?) -> ModeActions {
            popup = previous
            return syncAfterChange()
        }

        public mutating func enterQuery(flushIfSystem: Bool) -> ModeActions {
            queryDepth = queryDepth == UInt32.max ? UInt32.max : queryDepth + 1
            let target = resolvedMode
            let setMode: Int32?
            if applied != target {
                applied = target
                setMode = target
            } else {
                setMode = nil
            }
            let flush = flushIfSystem && base == .system && popup == nil
            return ModeActions(setMode: setMode, refresh: true, flush: flush)
        }

        public mutating func exitQuery() -> ModeActions {
            if queryDepth > 0 { queryDepth -= 1 }
            let target = resolvedMode
            let setMode: Int32?
            if applied != target {
                applied = target
                setMode = target
            } else {
                setMode = nil
            }
            let flush: Bool
            if queryDepth == 0 && pendingFlush {
                pendingFlush = false
                flush = true
            } else {
                flush = false
            }
            return ModeActions(setMode: setMode, refresh: false, flush: flush)
        }
    }

    /// Returns `true` for `nil` or ASCII case-insensitive `"ImmersiveColorSet"`.
    public static func shouldRefreshColorPolicyArea(_ areaUtf16: [UInt16]?) -> Bool {
        guard let units = areaUtf16 else { return true }
        let target = Array("ImmersiveColorSet".utf8)
        guard units.count == target.count else { return false }
        for (u, b) in zip(units, target) {
            guard u <= 0x7F else { return false }
            let lu = (u >= 65 && u <= 90) ? UInt8(u + 32) : UInt8(u)
            let lb = (b >= 65 && b <= 90) ? b + 32 : b
            if lu != lb { return false }
        }
        return true
    }
}

// MARK: - Win32 Window Options & Extended Styles (`platform/win32/window_options.rs`)

public enum Win32WindowOptionsSupport {
    public static let wsExTopmost: UInt32 = 0x0000_0008
    public static let wsExTransparent: UInt32 = 0x0000_0020
    public static let wsExToolWindow: UInt32 = 0x0000_0080
    public static let wsExAppWindow: UInt32 = 0x0004_0000
    public static let wsExLayered: UInt32 = 0x0008_0000
    public static let wsExNoRedirectionBitmap: UInt32 = 0x0020_0000
    public static let wsExNoActivate: UInt32 = 0x0800_0000

    /// Updates `GWL_EXSTYLE` for `noActivate` and `toolWindow` (clearing `WS_EX_APPWINDOW`).
    public static func applyExStyle(current: UInt32, noActivate: Bool, toolWindow: Bool) -> UInt32 {
        var next = current
        if noActivate { next |= wsExNoActivate }
        if toolWindow { next = (next | wsExToolWindow) & ~wsExAppWindow }
        return next
    }

    /// A portable app or window setting overrides the initial platform preference.
    public static func effectiveExcludeFromCapture(
        options: WindowsWindowOptions,
        portable: Bool?
    ) -> Bool? {
        portable ?? options.excludeFromCapture
    }
}

// MARK: - Win32 Touch & Pointer-Source Classification (`platform/win32/touch_input.rs`)

public enum Win32TouchInput {
    public static let nidIntegratedTouch: UInt32 = 0x01
    public static let nidExternalTouch: UInt32 = 0x02
    public static let nidReady: UInt32 = 0x80

    public static let wmTouch: UInt32 = 0x0240
    public static let wmPointerUpdate: UInt32 = 0x0245
    public static let wmPointerDown: UInt32 = 0x0246
    public static let wmPointerUp: UInt32 = 0x0247

    public static let ptTouch: UInt32 = 2
    public static let ptPen: UInt32 = 3
    public static let ptMouse: UInt32 = 4
    public static let ptTouchpad: UInt32 = 5

    public struct SystemTouchMetrics: Sendable, Equatable {
        public var maxTouches: Int32
        public var digitizer: UInt32
        public var slateMode: Int32
        public var mousePresent: Int32

        public init(maxTouches: Int32, digitizer: UInt32, slateMode: Int32, mousePresent: Int32) {
            self.maxTouches = maxTouches
            self.digitizer = digitizer
            self.slateMode = slateMode
            self.mousePresent = mousePresent
        }
    }

    public enum PromotedSource: Sendable, Equatable {
        case mouse
        case pen
        case touch
    }

    public enum MessagePointerKind: Sendable, Equatable {
        case touch
        case pen
        case hover

        public var isCoarseTouch: Bool { self == .touch }
    }

    public static func hasTouchDigitizer(_ m: SystemTouchMetrics) -> Bool {
        let touchMask = nidIntegratedTouch | nidExternalTouch
        return m.maxTouches > 0 && (m.digitizer & nidReady) != 0 && (m.digitizer & touchMask) != 0
    }

    public static func isTabletPosture(_ m: SystemTouchMetrics) -> Bool {
        hasTouchDigitizer(m) && (m.slateMode == 0 || m.mousePresent == 0)
    }

    /// Classifies `GetMessageExtraInfo()` via `MI_WP_SIGNATURE` (`0xFF515700`, bit 7 = touch).
    public static func classifyExtraInfo(_ info: UInt) -> PromotedSource {
        let miWpSignature: UInt32 = 0xFF51_5700
        let signatureMask: UInt32 = 0xFFFF_FF00
        let touchBit: UInt32 = 0x0000_0080
        let low = UInt32(truncatingIfNeeded: info)
        if (low & signatureMask) != miWpSignature {
            return .mouse
        } else if (low & touchBit) != 0 {
            return .touch
        } else {
            return .pen
        }
    }

    public static func classifyWin32Message(
        message: UInt32,
        wparam: UInt,
        queryPointerType: (UInt32) -> UInt32?
    ) -> MessagePointerKind? {
        switch message {
        case wmTouch:
            return .touch
        case wmPointerDown, wmPointerUpdate, wmPointerUp:
            let pointerId = UInt32(wparam & 0xFFFF)
            switch queryPointerType(pointerId) {
            case ptTouch: return .touch
            case ptPen: return .pen
            case ptMouse, ptTouchpad: return .hover
            default: return nil
            }
        default:
            return nil
        }
    }

    public static func isTabletSettingChangeArea(_ area: String?) -> Bool {
        guard let area else { return false }
        return area.caseInsensitiveCompare("ConvertibleSlateMode") == .orderedSame
            || area.caseInsensitiveCompare("UserInteractionMode") == .orderedSame
    }
}

// MARK: - Win32 CPU Layered Overlay (`platform/win32/layered.rs`)

public enum Win32LayeredOverlay {
    public static let biRgb: UInt32 = 0
    public static let acSrcOver: UInt8 = 0x00
    public static let acSrcAlpha: UInt8 = 0x01
    public static let ulwAlpha: UInt32 = 0x0000_0002

    public static let maxLayeredDim: UInt32 = 8192
    public static let maxLayeredBytes: Int = 128 * 1024 * 1024
    private static let shrinkThresholdBytes: Int = 1024 * 1024

    public struct DibHeaderSpec: Sendable, Equatable {
        public var width: Int32
        public var height: Int32
        public var planes: UInt16
        public var bitCount: UInt16
        public var compression: UInt32

        public static func topDownBgra(width: UInt32, height: UInt32) -> DibHeaderSpec {
            let w = min(max(width, 1), maxLayeredDim)
            let h = min(max(height, 1), maxLayeredDim)
            return DibHeaderSpec(
                width: Int32(w),
                height: -Int32(h),
                planes: 1,
                bitCount: 32,
                compression: biRgb
            )
        }

        public var dimensions: (UInt32, UInt32) {
            (width.magnitude, height.magnitude)
        }
    }

    /// Validates requested DIB dimensions against `maxLayeredDim` (8,192 px) and computes the mapped
    /// BGRA8 byte length matching `DibHeaderSpec.topDownBgra` (`platform/win32/dib.rs::validated_dib_spec`, `60ccdb938`).
    /// Returns `nil` if either dimension exceeds `maxLayeredDim` or the byte length overflows.
    public static func validatedDibSpec(
        width: UInt32,
        height: UInt32
    ) -> (header: DibHeaderSpec, byteLength: Int)? {
        let w = max(width, 1)
        let h = max(height, 1)
        guard w <= maxLayeredDim, h <= maxLayeredDim else { return nil }
        let header = DibHeaderSpec.topDownBgra(width: w, height: h)
        let dims = header.dimensions
        let (pixels, pxOverflow) = Int(dims.0).multipliedReportingOverflow(by: Int(dims.1))
        guard !pxOverflow else { return nil }
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !byteOverflow else { return nil }
        return (header, bytes)
    }

    /// Computes initial CPU frame-buffer capacity `(width, height)` for a window of `size` on a
    /// monitor of `display` physical pixels, clamping `display` to `maxLayeredDim` so normal windows
    /// on >8,192 px Surround displays still boot on CPU while >8,192 px windows exceed the DIB cap
    /// (`platform/win32/dib.rs::cpu_dib_capacity`, `60ccdb938`).
    public static func cpuDibCapacity(
        size: (UInt32, UInt32),
        display: (UInt32, UInt32)
    ) -> (UInt32, UInt32) {
        let clampedDisplay = (min(display.0, maxLayeredDim), min(display.1, maxLayeredDim))
        return (max(size.0, clampedDisplay.0), max(size.1, clampedDisplay.1))
    }

    /// Whether `size` exceeds the maximum supported CPU DIB dimension (`maxLayeredDim` = 8,192 px)
    /// (`platform/win32/dib.rs::exceeds_dib_limit`, `60ccdb938`).
    public static func exceedsDibLimit(_ size: (UInt32, UInt32)) -> Bool {
        size.0 > maxLayeredDim || size.1 > maxLayeredDim
    }

    /// Compares a CPU DIB BGRA buffer against a GPU readback BGRA buffer using each buffer's own
    /// backing dimensions so a concurrent resize during handover never indexes past `dibBytes`
    /// (`window/win32/handover.rs::measure_handover_drift`, `60ccdb938`).
    public struct HandoverDrift: Sendable, Equatable {
        public var comparedPixels: Int
        public var driftedPixels: Int
        public var maxChannelDelta: UInt8

        public init(comparedPixels: Int = 0, driftedPixels: Int = 0, maxChannelDelta: UInt8 = 0) {
            self.comparedPixels = comparedPixels
            self.driftedPixels = driftedPixels
            self.maxChannelDelta = maxChannelDelta
        }
    }

    public static func measureHandoverDrift(
        dibBytes: [UInt8],
        dibSize: (UInt32, UInt32),
        dibStride: Int,
        gpuBytes: [UInt8],
        readbackSize: (UInt32, UInt32),
        readbackRow: Int,
        channelTolerance: UInt8 = 2
    ) -> HandoverDrift {
        let w = Int(min(dibSize.0, readbackSize.0))
        let h = Int(min(dibSize.1, readbackSize.1))
        guard w > 0, h > 0, dibStride >= w * 4, readbackRow >= w * 4 else {
            return HandoverDrift()
        }
        var compared = 0
        var drifted = 0
        var maxDelta: UInt8 = 0
        for y in 0..<h {
            let (dibRow, dOv) = y.multipliedReportingOverflow(by: dibStride)
            let (gpuRow, gOv) = y.multipliedReportingOverflow(by: readbackRow)
            if dOv || gOv { break }
            let dibEnd = dibRow + w * 4
            let gpuEnd = gpuRow + w * 4
            if dibEnd > dibBytes.count || gpuEnd > gpuBytes.count { break }
            for x in 0..<w {
                let dOff = dibRow + x * 4
                let gOff = gpuRow + x * 4
                let db = dibBytes[dOff] >= gpuBytes[gOff] ? dibBytes[dOff] - gpuBytes[gOff] : gpuBytes[gOff] - dibBytes[dOff]
                let dg = dibBytes[dOff + 1] >= gpuBytes[gOff + 1] ? dibBytes[dOff + 1] - gpuBytes[gOff + 1] : gpuBytes[gOff + 1] - dibBytes[dOff + 1]
                let dr = dibBytes[dOff + 2] >= gpuBytes[gOff + 2] ? dibBytes[dOff + 2] - gpuBytes[gOff + 2] : gpuBytes[gOff + 2] - dibBytes[dOff + 2]
                let da = dibBytes[dOff + 3] >= gpuBytes[gOff + 3] ? dibBytes[dOff + 3] - gpuBytes[gOff + 3] : gpuBytes[gOff + 3] - dibBytes[dOff + 3]
                let delta = max(max(db, dg), max(dr, da))
                compared += 1
                if delta > maxDelta { maxDelta = delta }
                if delta > channelTolerance { drifted += 1 }
            }
        }
        return HandoverDrift(comparedPixels: compared, driftedPixels: drifted, maxChannelDelta: maxDelta)
    }

    /// Per-registration COM STA (`OleInitialize` / `OleUninitialize`) balance tracker
    /// (`platform/win32/drop_target.rs::OleApartment`, `60ccdb938`).
    public struct OleApartment: Sendable, Equatable {
        public private(set) var isInitialized: Bool

        public init(initialized: Bool = false) {
            self.isInitialized = initialized
        }

        public static func initialized() -> OleApartment {
            OleApartment(initialized: true)
        }

        /// Consumes the initialization obligation once so every `OleInitialize` is balanced
        /// by exactly one `OleUninitialize`.
        public mutating func takeUninitialize() -> Bool {
            let was = isInitialized
            isInitialized = false
            return was
        }
    }

    public struct BlendSpec: Sendable, Equatable {
        public var blendOp: UInt8
        public var blendFlags: UInt8
        public var sourceConstantAlpha: UInt8
        public var alphaFormat: UInt8

        public static func perPixel(alpha: UInt8) -> BlendSpec {
            BlendSpec(
                blendOp: acSrcOver,
                blendFlags: 0,
                sourceConstantAlpha: alpha,
                alphaFormat: acSrcAlpha
            )
        }
    }

    public struct LayeredUpdate: Sendable, Equatable {
        public var dst: (Int32, Int32)
        public var size: (Int32, Int32)
        public var src: (Int32, Int32)
        public var blend: BlendSpec
        public var flags: UInt32
        public var dirty: [Int32]?

        public init(
            dst: (Int32, Int32),
            size: (Int32, Int32),
            src: (Int32, Int32) = (0, 0),
            blend: BlendSpec,
            flags: UInt32 = ulwAlpha,
            dirty: [Int32]? = nil
        ) {
            self.dst = dst
            self.size = size
            self.src = src
            self.blend = blend
            self.flags = flags
            self.dirty = dirty
        }

        public static func == (lhs: LayeredUpdate, rhs: LayeredUpdate) -> Bool {
            lhs.dst.0 == rhs.dst.0 && lhs.dst.1 == rhs.dst.1
                && lhs.size.0 == rhs.size.0 && lhs.size.1 == rhs.size.1
                && lhs.src.0 == rhs.src.0 && lhs.src.1 == rhs.src.1
                && lhs.blend == rhs.blend
                && lhs.flags == rhs.flags
                && lhs.dirty == rhs.dirty
        }
    }

    public struct CpuLayeredWindowFlags: Sendable, Equatable {
        public var transparent: Bool
        public var noRedirectionBitmap: Bool
    }

    public static func windowAttrsForCpuLayered() -> CpuLayeredWindowFlags {
        CpuLayeredWindowFlags(transparent: false, noRedirectionBitmap: false)
    }

    public static func overlayLayeredExStyle(
        current: UInt32,
        mode: OverlayInput,
        takesKeys: Bool
    ) -> UInt32 {
        let base = (current & ~(
            Win32WindowOptionsSupport.wsExNoRedirectionBitmap
                | Win32WindowOptionsSupport.wsExNoActivate
                | Win32WindowOptionsSupport.wsExTransparent
        ))
            | Win32WindowOptionsSupport.wsExLayered
            | Win32WindowOptionsSupport.wsExToolWindow
            | Win32WindowOptionsSupport.wsExTopmost
        let noActivate: UInt32 = takesKeys ? 0 : Win32WindowOptionsSupport.wsExNoActivate
        let through: UInt32 = (mode == .all) ? 0 : Win32WindowOptionsSupport.wsExTransparent
        return base | noActivate | through
    }

    public enum LayeredHitResult: Sendable, Equatable {
        case transparentPixel
        case passThrough
        case client
    }

    public static func layeredHitTest(
        pixelAlpha: UInt8,
        fading: Bool,
        captured: Bool,
        mode: OverlayInput,
        regions: [[Float]],
        point: (Float, Float)
    ) -> LayeredHitResult {
        if pixelAlpha == 0 { return .transparentPixel }
        let modeHit: Bool
        switch mode {
        case .all:
            modeHit = true
        case .regions:
            modeHit = regions.contains { r in
                r.count == 4 && point.0 >= r[0] && point.1 >= r[1] && point.0 < r[0] + r[2] && point.1 < r[1] + r[3]
            }
        case .none, .legacy:
            modeHit = false
        }
        return (!fading && (captured || modeHit)) ? .client : .passThrough
    }

    public static func boundedLayeredSize(logical: (Float, Float), scale: Float) -> (UInt32, UInt32) {
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        func dimension(_ value: Float) -> UInt32 {
            let pixels = (value * s).rounded()
            if pixels.isNaN || pixels <= 1 { return 1 }
            return UInt32(min(pixels, Float(maxLayeredDim)))
        }
        var w = dimension(logical.0)
        var h = dimension(logical.1)
        let bytes = Int(w) * Int(h) * 4
        if bytes > maxLayeredBytes {
            let ratio = sqrt(Double(maxLayeredBytes) / Double(bytes))
            w = max(UInt32(floor(Double(w) * ratio)), 1)
            h = max(UInt32(floor(Double(h) * ratio)), 1)
            while Int(w) * Int(h) * 4 > maxLayeredBytes {
                if w >= h && w > 1 { w -= 1 }
                else if h > 1 { h -= 1 }
                else { break }
            }
        }
        return (w, h)
    }

    public static func shouldShrinkSurface(allocated: (UInt32, UInt32), wanted: (UInt32, UInt32)) -> Bool {
        let pixels = UInt64(allocated.0) * UInt64(allocated.1)
        let desired = UInt64(wanted.0) * UInt64(wanted.1)
        guard pixels > UInt64(shrinkThresholdBytes / 4) else { return false }
        return (pixels - 1) / 4 >= desired
    }

    public static func dirtyBounds(_ rects: [[UInt32]], size: (UInt32, UInt32)) -> [Int32]? {
        guard !rects.isEmpty, size.0 > 0, size.1 > 0 else { return nil }
        var left = UInt32.max
        var top = UInt32.max
        var right: UInt32 = 0
        var bottom: UInt32 = 0
        for r in rects where r.count == 4 {
            let x0 = min(r[0], size.0)
            let y0 = min(r[1], size.1)
            let x1 = min(r[2], size.0)
            let y1 = min(r[3], size.1)
            if x1 > x0 && y1 > y0 {
                left = min(left, x0)
                top = min(top, y0)
                right = max(right, x1)
                bottom = max(bottom, y1)
            }
        }
        guard right > left, bottom > top else { return nil }
        return [Int32(left), Int32(top), Int32(right), Int32(bottom)]
    }
}

// MARK: - Win32 Atomic `SetWindowPos` Placement (`platform/win32/placement.rs`)

public enum Win32Placement {
    public static let swpNoSize: UInt32 = 0x0001
    public static let swpNoMove: UInt32 = 0x0002
    public static let swpNoZOrder: UInt32 = 0x0004
    public static let swpNoActivate: UInt32 = 0x0010
    public static let swpNoOwnerZOrder: UInt32 = 0x0200

    public struct Borders: Sendable, Equatable {
        public var left: Int32
        public var top: Int32
        public var right: Int32
        public var bottom: Int32

        public init(left: Int32 = 0, top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0) {
            self.left = left
            self.top = top
            self.right = right
            self.bottom = bottom
        }
    }

    public struct WindowPosPlan: Sendable, Equatable {
        public var x: Int32
        public var y: Int32
        public var cx: Int32
        public var cy: Int32
        public var flags: UInt32
        public var moved: Bool
        public var resized: Bool
        public var contentSize: (Float, Float)?

        public static func == (lhs: WindowPosPlan, rhs: WindowPosPlan) -> Bool {
            lhs.x == rhs.x && lhs.y == rhs.y && lhs.cx == rhs.cx && lhs.cy == rhs.cy
                && lhs.flags == rhs.flags && lhs.moved == rhs.moved && lhs.resized == rhs.resized
                && lhs.contentSize?.0 == rhs.contentSize?.0 && lhs.contentSize?.1 == rhs.contentSize?.1
        }
    }

    public static func outerSizeForContent(
        size: (Float, Float),
        scale: Double,
        borders: Borders
    ) -> (Int32, Int32) {
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        let rawW = size.0.isFinite ? (Double(size.0) * s).rounded() : 1.0
        let rawH = size.1.isFinite ? (Double(size.1) * s).rounded() : 1.0
        let cw = Int32(min(max(rawW, 1.0), Double(Int32.max)))
        let ch = Int32(min(max(rawH, 1.0), Double(Int32.max)))
        return (max(1, Int32(clamping: Int64(cw) + Int64(borders.left) + Int64(borders.right))),
                max(1, Int32(clamping: Int64(ch) + Int64(borders.top) + Int64(borders.bottom))))
    }

    public static func planWindowPos(
        current: [Int32],
        outer: (Int32, Int32)?,
        minOuter: (Int32, Int32),
        center: Bool,
        visible: [Int32],
        anchor: ResizeAnchor,
        aspect: WindowAspectConstraint? = nil
    ) -> WindowPosPlan {
        planWindowPosWithOrigin(current: current, origin: nil, outer: outer, minOuter: minOuter,
                                center: center, visible: visible, anchor: anchor, aspect: aspect)
    }

    /// Snap the leading edges for explicit positions. An anchored resize
    /// instead preserves the pinned edges as the width or height changes.
    static func snappedTarget(current: [Float], origin: (Float, Float)?, outer: (Float, Float)?,
                              minOuter: (Float, Float), center: Bool, visible: [Float],
                              anchor: ResizeAnchor, aspect: WindowAspectConstraint?) -> [Float] {
        let raw = WindowFrame.target(current: current, origin: origin, outer: outer, minOuter: minOuter,
                                     center: center, visible: visible, anchor: anchor, aspect: aspect)
        if origin != nil && !center { return WindowFrame.snapEdges(raw, scale: 1) }
        return WindowFrame.snapAnchored(raw, scale: 1, anchor: anchor)
    }

    public static func planWindowPosWithOrigin(
        current: [Int32],
        origin: (Int32, Int32)?,
        outer: (Int32, Int32)?,
        minOuter: (Int32, Int32),
        center: Bool,
        visible: [Int32],
        anchor: ResizeAnchor,
        aspect: WindowAspectConstraint? = nil
    ) -> WindowPosPlan {
        guard current.count == 4, visible.count == 4 else {
            let x = current.count > 0 ? current[0] : 0
            let y = current.count > 1 ? current[1] : 0
            let cx = current.count > 2 ? max(current[2], 1) : 1
            let cy = current.count > 3 ? max(current[3], 1) : 1
            return WindowPosPlan(
                x: x, y: y, cx: cx, cy: cy,
                flags: swpNoZOrder | swpNoActivate | swpNoOwnerZOrder | swpNoMove | swpNoSize,
                moved: false, resized: false,
                contentSize: nil
            )
        }
        let rect = snappedTarget(
            current: current.map(Float.init), origin: origin.map { (Float($0.0), Float($0.1)) },
            outer: outer.map { (Float(max($0.0, 1)), Float(max($0.1, 1))) },
            minOuter: (Float(max(minOuter.0, 0)), Float(max(minOuter.1, 0))),
            center: center, visible: visible.map(Float.init), anchor: anchor, aspect: aspect
        )
        func pixel(_ value: Float) -> Int32 {
            Int32(max(Double(Int32.min), min(Double(Int32.max), Double(value).rounded())))
        }
        return positionFlags(current, pixel(rect[0]), pixel(rect[1]),
                             max(1, pixel(rect[2])), max(1, pixel(rect[3])), resize: outer != nil)
    }

    public static func planOuterFrame(current: [Int32], position: (Double, Double),
                                      size: (Float, Float), scale: Double) -> WindowPosPlan {
        let rect = WindowFrame.physicalOuterFrame(position: position, size: size, scale: scale)
        guard current.count == 4 else {
            return planWindowPos(current: current, outer: nil, minOuter: (1, 1),
                                 center: false, visible: [], anchor: .topLeft)
        }
        return positionFlags(current, rect.x, rect.y, rect.width, rect.height, resize: true)
    }

    private static func positionFlags(_ current: [Int32], _ x: Int32, _ y: Int32,
                                      _ cx: Int32, _ cy: Int32, resize: Bool) -> WindowPosPlan {
        let moved = (x != current[0]) || (y != current[1])
        let resized = resize && ((cx != current[2]) || (cy != current[3]))
        var flags = swpNoZOrder | swpNoActivate | swpNoOwnerZOrder
        if !moved { flags |= swpNoMove }
        if !resized { flags |= swpNoSize }

        return WindowPosPlan(
            x: x, y: y, cx: cx, cy: cy,
            flags: flags, moved: moved, resized: resized,
            contentSize: nil
        )
    }

    public static func rescaled(size: (UInt32, UInt32), from: Double, to: Double) -> (UInt32, UInt32) {
        guard from.isFinite && from > 0 && to.isFinite && to > 0 else {
            return size
        }
        let rawW = (Double(size.0) / from * to).rounded()
        let rawH = (Double(size.1) / from * to).rounded()
        guard rawW.isFinite && rawH.isFinite else {
            return size
        }
        let w = UInt32(min(max(rawW, 0.0), Double(UInt32.max)))
        let h = UInt32(min(max(rawH, 0.0), Double(UInt32.max)))
        return (w, h)
    }

    public static func scaleChangeSize(
        size: (UInt32, UInt32),
        from: Double,
        to: Double,
        maximized: Bool,
        fullscreen: Bool
    ) -> (UInt32, UInt32) {
        (maximized || fullscreen) ? size : rescaled(size: size, from: from, to: to)
    }
}

// MARK: - Win32 Low-Level Mouse Hook Resolution (`platform/win32/pointer.rs`)

public enum Win32PointerHook {
    /// How long a `WH_MOUSE_LL` sample can override a pre-move `GetCursorPos` value (250 ms).
    public static let hookFreshSeconds: Double = 0.250

    public enum HookState: Sendable, Equatable {
        case idle
        case pending(
            latest: (Int32, Int32),
            stale: (Int32, Int32)?,
            prev: (Int32, Int32)?,
            at: Double
        )

        public static func == (lhs: HookState, rhs: HookState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle): return true
            case let (.pending(l1, s1, p1, a1), .pending(l2, s2, p2, a2)):
                return l1.0 == l2.0 && l1.1 == l2.1
                    && s1?.0 == s2?.0 && s1?.1 == s2?.1
                    && p1?.0 == p2?.0 && p1?.1 == p2?.1
                    && a1 == a2
            default: return false
            }
        }
    }

    /// A watch lives across hook callbacks and window-thread hit tests. Publish
    /// a move before waking the owner, and never hold the tracker lock across
    /// a system cursor read or a wake callback.
    internal final class Samples: @unchecked Sendable {
        private let lock = NSLock()
        private var tracker = HookTracker()
        let observer: PointerObserver

        init(observer: PointerObserver) { self.observer = observer }

        func record(_ point: (Int32, Int32), cursorBefore: (Int32, Int32)?, at time: Double) {
            lock.withLock { tracker.record(point: point, cursorBefore: cursorBefore, at: time) }
            observer.observe(point)
        }

        func resolve(at time: Double, read: () -> (Int32, Int32)?) -> (Int32, Int32)? {
            let generation = lock.withLock { tracker.generation }
            let cursor = read()
            return lock.withLock { tracker.finishResolve(snapGen: generation, cursor: cursor, now: time) }
        }

        // Called after the callback has been detached and joined.
        func reset() {
            lock.withLock { tracker.reset() }
            observer.resetSamples()
        }
    }

    public struct HookTracker: Sendable, Equatable {
        public private(set) var generation: UInt64 = 0
        public private(set) var state: HookState = .idle

        public init() {}

        public mutating func record(
            point: (Int32, Int32),
            cursorBefore: (Int32, Int32)?,
            at: Double
        ) {
            generation &+= 1
            if let cb = cursorBefore, cb.0 == point.0 && cb.1 == point.1 {
                state = .idle
                return
            }
            let prev: (Int32, Int32)?
            if case .pending(let latest, _, _, _) = state, (latest.0 != point.0 || latest.1 != point.1) {
                prev = latest
            } else {
                prev = nil
            }
            state = .pending(latest: point, stale: cursorBefore, prev: prev, at: at)
        }

        public mutating func reset() {
            generation &+= 1
            state = .idle
        }

        public mutating func finishResolve(
            snapGen: UInt64,
            cursor: (Int32, Int32)?,
            now: Double
        ) -> (Int32, Int32)? {
            if generation != snapGen {
                if case .pending(let latest, _, _, let at) = state, (now - at) < hookFreshSeconds {
                    return latest
                }
                return cursor
            }
            switch state {
            case .idle:
                return cursor
            case .pending(let latest, let stale, let prev, let at):
                if (now - at) >= hookFreshSeconds {
                    state = .idle
                    return cursor
                }
                if let c = cursor, c.0 == latest.0 && c.1 == latest.1 {
                    state = .idle
                    return latest
                }
                let matchesStale = cursor != nil && stale != nil && cursor!.0 == stale!.0 && cursor!.1 == stale!.1
                let matchesPrev = cursor != nil && prev != nil && cursor!.0 == prev!.0 && cursor!.1 == prev!.1
                if cursor == nil || matchesStale || matchesPrev {
                    return latest
                }
                state = .idle
                return cursor
            }
        }
    }
}

// MARK: - Win32 CustomFrame Unframed Fullscreen Action (`platform/win32/frame.rs`)

public enum Win32CustomFrame {
    public static let wmEraseBkgnd: UInt32 = 0x0014
    public static let wmNcActivate: UInt32 = 0x0086

    public enum UnframedAction: Sendable, Equatable {
        case eraseHandled
        case suppressNcActivate
        case forward
    }

    /// How `CustomFrame` handles messages while `WS_CAPTION` is stripped in full screen.
    public static func unframedAction(message: UInt32) -> UnframedAction {
        switch message {
        case wmEraseBkgnd: return .eraseHandled
        case wmNcActivate: return .suppressNcActivate
        default: return .forward
        }
    }
}
