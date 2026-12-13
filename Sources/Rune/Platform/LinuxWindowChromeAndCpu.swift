import Foundation

// =============================================================================
// Linux Window-Manager State, Custom Titlebar Chrome, CPU Frames & GPU Handover
// (`window/chrome/linux_wm_state.rs`, `window/titlebar/linux.rs`,
//  `platform/cpu_frames.rs`, `window/linux/handover.rs`)
// =============================================================================

// MARK: - Wayland `xdg_toplevel` / `xdg-decoration` WM State (`linux_wm_state.rs`)

public enum LinuxWaylandWmState {
    public static let capWindowMenu: UInt16 = 1 << 0
    public static let capMaximize: UInt16 = 1 << 1
    public static let capFullscreen: UInt16 = 1 << 2
    public static let capMinimize: UInt16 = 1 << 3

    /// Raw Wayland configure state plus window policy reported for a configured `xdg_toplevel`.
    public struct ConfigureState: Sendable, Equatable {
        public var serverDecorations: Bool
        /// `[top, right, bottom, left]` when `xdg_toplevel` version >= 2, else `nil`.
        public var tiledEdges: [Bool]?
        /// `wm_capabilities` bitfield when `xdg_toplevel` version >= 5, else `nil`.
        public var capabilities: UInt16?
        public var resizable: Bool
        public var closeable: Bool

        public init(
            serverDecorations: Bool,
            tiledEdges: [Bool]? = nil,
            capabilities: UInt16? = nil,
            resizable: Bool = true,
            closeable: Bool = true
        ) {
            self.serverDecorations = serverDecorations
            self.tiledEdges = tiledEdges
            self.capabilities = capabilities
            self.resizable = resizable
            self.closeable = closeable
        }
    }

    /// Decodes raw Wayland configure state (or `nil` before initial configure) into `WindowManagerState`.
    public static func decode(_ raw: ConfigureState?) -> WindowManagerState {
        guard let raw else { return .default }
        let decorationMode: DecorationMode = raw.serverDecorations ? .server : .client
        let tiledEdges: TiledEdges? = raw.tiledEdges.flatMap { arr in
            guard arr.count == 4 else { return nil }
            return TiledEdges(top: arr[0], right: arr[1], bottom: arr[2], left: arr[3])
        }
        let windowMenu: Bool?
        let capMaximize: Bool?
        let minimize: Bool?
        let fullscreen: Bool?
        if let bits = raw.capabilities {
            windowMenu = (bits & capWindowMenu) != 0
            capMaximize = (bits & capMaximizeMask) != 0
            minimize = (bits & capMinimize) != 0
            fullscreen = (bits & capFullscreen) != 0
        } else {
            windowMenu = nil
            capMaximize = nil
            minimize = nil
            fullscreen = nil
        }
        let maximize: Bool? = raw.resizable ? capMaximize : false
        let actions = WindowActions(
            windowMenu: windowMenu,
            maximize: maximize,
            minimize: minimize,
            fullscreen: fullscreen,
            close: raw.closeable
        )
        return WindowManagerState(
            decorationMode: decorationMode,
            tiledEdges: tiledEdges,
            actions: actions
        )
    }

    private static let capMaximizeMask: UInt16 = capMaximize

    /// Pure protocol-version gate matching vendored winit's `WindowState::wayland_wm_state`.
    public static func gateConfigure(
        serverDecorations: Bool,
        tiledEdges: [Bool],
        capabilitiesBits: UInt16,
        xdgToplevelVersion: UInt32
    ) -> ConfigureState {
        ConfigureState(
            serverDecorations: serverDecorations,
            tiledEdges: xdgToplevelVersion >= 2 ? tiledEdges : nil,
            capabilities: xdgToplevelVersion >= 5 ? capabilitiesBits : nil,
            resizable: true,
            closeable: true
        )
    }
}

// MARK: - Linux CSD Titlebar Chrome (`window/titlebar/linux.rs`)

public enum LinuxTitlebar {
    /// Points along the window's edges, inside it, that resize it.
    public static let edge: Float = 5.0
    /// Points from a corner, along either edge, that resize the window diagonally.
    public static let corner: Float = 16.0

    public enum CaptionButton: String, Sendable, Equatable, Hashable {
        case minimize
        case maximize
        case close

        public static let all: [CaptionButton] = [.minimize, .maximize, .close]
    }

    /// Caption buttons shown on a Linux CSD frame and which side they sit on.
    public struct ButtonLayout: Sendable, Equatable, Hashable {
        /// Up to 3 buttons ordered from titlebar middle toward the edge they sit at.
        public var buttons: [CaptionButton?]
        /// `true` when placed on the leading (left in LTR) edge.
        public var leading: Bool

        public static let `default` = ButtonLayout(
            buttons: [.minimize, .maximize, .close],
            leading: false
        )

        public init(buttons: [CaptionButton?], leading: Bool) {
            var padded = Array(buttons.prefix(3))
            while padded.count < 3 { padded.append(nil) }
            self.buttons = padded
            self.leading = leading
        }

        /// Parses GNOME `org.gnome.desktop.wm.preferences` `button-layout` strings
        /// (e.g. `"appmenu:close"`, `"close,minimize,maximize:"`).
        public static func parse(_ layout: String) -> ButtonLayout {
            let halves = layout.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let left = halves.first?.split(separator: ",").map(String.init) ?? []
            let right = halves.count == 2 ? halves[1].split(separator: ",").map(String.init) : []
            return fromSides(leading: left, trailing: right)
        }

        /// Both the XDG tuple and GNOME layout place a button at most once.
        /// Deduplicate across sides before choosing the side with Close.
        public static func fromSides(leading: [String], trailing: [String]) -> ButtonLayout {
            var seen: Set<CaptionButton> = []
            func parse(_ names: [String]) -> [CaptionButton] {
                names.compactMap { raw in
                    guard let button = CaptionButton(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                          seen.insert(button).inserted else { return nil }
                    return button
                }
            }
            let left = parse(leading)
            let right = parse(trailing)
            let useLeft = left.contains(.close) || (!right.contains(.close) && left.count > right.count)
            return ButtonLayout(buttons: useLeft ? Array(left.reversed()) : right, leading: useLeft)
        }
    }

    /// Sides of the window: tiled edges or resizable edges.
    public struct Sides: Sendable, Equatable, Hashable {
        public var top: Bool
        public var right: Bool
        public var bottom: Bool
        public var left: Bool

        public static let none = Sides(top: false, right: false, bottom: false, left: false)
        public static let all = Sides(top: true, right: true, bottom: true, left: true)

        public init(top: Bool = false, right: Bool = false, bottom: Bool = false, left: Bool = false) {
            self.top = top
            self.right = right
            self.bottom = bottom
            self.left = left
        }

        public var any: Bool { top || right || bottom || left }
    }

    /// What the frame's caption needs of its window.
    public struct WindowState: Sendable, Equatable {
        public var maximized: Bool
        public var fullScreen: Bool
        public var resizable: Bool
        public var minimizable: Bool
        public var maximizable: Bool
        public var tiled: Sides

        public init(
            maximized: Bool = false,
            fullScreen: Bool = false,
            resizable: Bool = true,
            minimizable: Bool = true,
            maximizable: Bool = true,
            tiled: Sides = .none
        ) {
            self.maximized = maximized
            self.fullScreen = fullScreen
            self.resizable = resizable
            self.minimizable = minimizable
            self.maximizable = maximizable
            self.tiled = tiled
        }
    }

    /// Parses `RUNE_LINUX_FRAME`: `"0"` -> `false`, `"1"` -> `true`, anything else -> `nil`.
    public static func forced(_ value: String?) -> Bool? {
        switch value {
        case "0": return false
        case "1": return true
        default: return nil
        }
    }

    enum LayoutSource: Int, Sendable {
        case none, fallback, portalGnome, portalPlacement
    }

    struct LayoutSlot: Sendable {
        private(set) var layout: ButtonLayout = .default
        private(set) var source: LayoutSource = .none
        private(set) var generation: UInt64 = 0

        var hasPortal: Bool { source.rawValue >= LayoutSource.portalGnome.rawValue }

        mutating func record(_ layout: ButtonLayout, source: LayoutSource) -> Bool {
            guard source.rawValue >= self.source.rawValue else { return false }
            self.source = source
            guard self.layout != layout else { return false }
            self.layout = layout
            generation &+= 1
            return true
        }
    }

    private static let layoutLock = NSLock()
    nonisolated(unsafe) private static var desktop = LayoutSlot()

    @discardableResult
    static func recordLayout(_ layout: ButtonLayout, source: LayoutSource) -> Bool {
        layoutLock.withLock { desktop.record(layout, source: source) }
    }

    /// Updates the desktop's GNOME button layout. The XDG tuple has priority.
    @discardableResult
    public static func setDesktopLayout(_ layout: String) -> Bool {
        recordLayout(.parse(layout), source: .portalGnome)
    }

    public static var desktopLayout: ButtonLayout { layoutLock.withLock { desktop.layout } }
    public static var desktopLayoutGeneration: UInt64 { layoutLock.withLock { desktop.generation } }
    public static var hasPortalDesktopLayout: Bool { layoutLock.withLock { desktop.hasPortal } }

    internal static func resetDesktopLayoutForTesting() {
        layoutLock.withLock { desktop = LayoutSlot() }
    }
}

// MARK: - Linux CPU Frames & Background GPU Handover (`cpu_frames.rs`, `window/linux/handover.rs`)

/// Pure state machines and geometry helpers for Linux CPU-first frames and GPU handover.
public enum LinuxCpuHandover {
    /// Past this (20 s), a background GPU build thread is logged as slow.
    public static let buildSlowTimeout: TimeInterval = 20.0
    /// Backoff before retrying a failed GPU startup (30 s).
    public static let retryAfter: TimeInterval = 30.0
    /// Maximum automatic GPU startup retries before staying on CPU permanently.
    public static let maxTries: UInt8 = 3
    /// Maximum X11 CPU frame buffer allocation (256 MiB: 8192x8192 at 32 bpp)
    /// (`platform/cpu_frames/x11.rs::MAX_FRAME_BYTES`, `5a3d1d898`).
    public static let maxX11FrameBytes: Int = 256 * 1024 * 1024

    /// Computes the byte length of an X11 BGRX frame (`width * height * 4`), returning `nil` if
    /// multiplication overflows `Int` or exceeds `maxX11FrameBytes` (`256 MiB`)
    /// (`platform/cpu_frames/x11.rs::frame_len`, `5a3d1d898`).
    public static func x11FrameLength(width: UInt32, height: UInt32) -> Int? {
        guard let w = Int(exactly: width), let h = Int(exactly: height) else { return nil }
        let (stride, strideOverflow) = w.multipliedReportingOverflow(by: 4)
        guard !strideOverflow else { return nil }
        let (len, lenOverflow) = stride.multipliedReportingOverflow(by: h)
        guard !lenOverflow, len <= maxX11FrameBytes else { return nil }
        return len
    }

    /// GPU adapter selection policy (`gpu::fallback::Policy`).
    public enum AdapterPolicy: Sendable, Equatable {
        case automatic
        case pinned
    }

    /// Smallest bounding rectangle around `rects` (`[x0, y0, x1, y1)`), clamped to `size`.
    /// Returns `nil` when empty or clipped away.
    public static func dirtyBounds(_ rects: [[UInt32]], size: (UInt32, UInt32)) -> [UInt32]? {
        guard !rects.isEmpty else { return nil }
        var x0 = UInt32.max
        var y0 = UInt32.max
        var x1: UInt32 = 0
        var y1: UInt32 = 0
        for r in rects where r.count == 4 {
            x0 = min(x0, r[0])
            y0 = min(y0, r[1])
            x1 = max(x1, r[2])
            y1 = max(y1, r[3])
        }
        let cx0 = min(x0, size.0)
        let cy0 = min(y0, size.1)
        let cx1 = min(x1, size.0)
        let cy1 = min(y1, size.1)
        return (cx1 > cx0 && cy1 > cy0) ? [cx0, cy0, cx1, cy1] : nil
    }

    /// Retired CPU frame buffers: enforces the Wayland explicit-sync rule that a surface
    /// whose compositor supports `wp_linux_drm_syncobj_manager_v1` can never revive CPU frames
    /// after a Vulkan surface was created on it.
    public struct RetiredFrames: Sendable, Equatable {
        public let explicitSync: Bool
        public let hasAlpha: Bool
        public let paced: Bool

        public init(explicitSync: Bool, hasAlpha: Bool = false, paced: Bool = true) {
            self.explicitSync = explicitSync
            self.hasAlpha = hasAlpha
            self.paced = paced
        }

        /// Returns `true` when CPU frames may safely be revived (X11 or Wayland without
        /// explicit synchronization); `false` when explicit sync requires staying retired.
        public var canRevive: Bool { !explicitSync }
    }

    /// Shared state between background GPU build thread and UI thread preventing an unwarmed
    /// software GPU switch race.
    public enum PickState: Sendable, Equatable {
        case pending(deferSoftware: Bool)
        case deferred(needsGpuArrived: Bool)
        case warmed
    }

    public enum PickEvent: Sendable, Equatable {
        case needsGpu
        case adapterFound(software: Bool)
        case noHardwareAdapter
        case ready
    }

    public enum PickEffect: Sendable, Equatable {
        case runWarmFrame
        case skipWarmFrame
        case deferSoftware
        case switchToGpu
        case restartForWarmFrame
    }

    /// Pure transition for `PickState`: keeps `warm_frame` and `gpu_ready` in lockstep.
    public static func stepPick(state: inout PickState, event: PickEvent) -> Effects<PickEffect> {
        switch (state, event) {
        case (.pending, .needsGpu):
            state = .pending(deferSoftware: false)
            return .none
        case (.deferred, .needsGpu):
            state = .deferred(needsGpuArrived: true)
            return .none
        case (.warmed, .needsGpu):
            return .none
        case (.pending(let deferSoftware), .noHardwareAdapter):
            // A GPU-only frame may race a worker restricted to hardware.
            // It needs a fresh warmup allowing software, not a cold attach.
            state = .deferred(needsGpuArrived: !deferSoftware)
            return .none
        case (.deferred, .noHardwareAdapter), (.warmed, .noHardwareAdapter):
            return .none
        case (.pending(deferSoftware: true), .adapterFound(software: true)):
            state = .deferred(needsGpuArrived: false)
            return .one(.skipWarmFrame)
        case (.pending, .adapterFound):
            state = .warmed
            return .one(.runWarmFrame)
        case (.deferred, .adapterFound):
            return .one(.skipWarmFrame)
        case (.warmed, .adapterFound):
            return .one(.runWarmFrame)
        case (.deferred(needsGpuArrived: false), .ready):
            return .one(.deferSoftware)
        case (.deferred(needsGpuArrived: true), .ready):
            return .one(.restartForWarmFrame)
        case (.warmed, .ready), (.pending, .ready):
            return .one(.switchToGpu)
        }
    }

    /// A real exposure repays a visible buffer, never a hidden window.
    static func frameCovered(_ life: WindowLife, minimized: Bool, owed: Bool) -> Bool {
        !life.isShown || minimized || (!owed && !life.isUncovered)
    }

    /// Whether an idle handover defers a software GPU (automatic adapter, CPU-first launch).
    public static func defersSoftware(mode: CpuFirst, policy: AdapterPolicy) -> Bool {
        (mode == .auto || mode == .gpu) && policy == .automatic
    }

    /// Action produced by `watchStep` at the start of an event-loop turn.
    public enum WatchAction: Sendable, Equatable {
        case none
        case markBuildSlow
        case startRetry
        case failLostHanding(tries: UInt8)
    }

    /// Classification of the attached GPU device right after `reattach`.
    public enum AttachedGpuCheck: Sendable, Equatable {
        case healthy
        case lostTerminal
        case lostRecover
    }

    public static func checkAttachedGpu(gpuLost: Bool, terminal: Bool) -> AttachedGpuCheck {
        if !gpuLost { return .healthy }
        return terminal ? .lostTerminal : .lostRecover
    }

    /// Pure watch-step evaluator for background GPU handover timers and lost-handing detection.
    public enum JobPhase: Sendable, Equatable {
        case waiting(tries: UInt8, retryAt: Double?)
        case building(tries: UInt8, since: Double, slowLogged: Bool)
        case softwareDeferred
        case failed
        case handing(tries: UInt8)
        case gpu

        public var cpuDraws: Bool {
            switch self {
            case .handing, .gpu: return false
            case .waiting, .building, .softwareDeferred, .failed: return true
            }
        }

        /// Retire CPU submissions once, before the first device-owned
        /// surface is created, even if attaching the surface then fails.
        @discardableResult
        public mutating func switchToGPU() -> UInt8? {
            guard case .building(let tries, _, _) = self else { return nil }
            self = .handing(tries: tries)
            return tries
        }
    }

    /// A reached deadline is handled at the beginning of a turn. Returning
    /// it again at the end would keep an otherwise idle event loop awake.
    public static func handoverDeadline(phase: JobPhase, now: Double) -> Double? {
        let deadline: Double
        switch phase {
        case .building(_, let since, slowLogged: false): deadline = since + buildSlowTimeout
        case .waiting(_, let retry?): deadline = retry
        default: return nil
        }
        return deadline > now ? deadline : nil
    }

    public enum NextCpuFrame: Sendable, Equatable {
        case idle, requestRedraw, backoff
    }

    public static func nextCpuFrame(idle: Bool, paced: Bool) -> NextCpuFrame {
        if idle { return .idle }
        return paced ? .requestRedraw : .backoff
    }

    public static func watchStep(
        phase: inout JobPhase,
        now: Double,
        firstFrameDrawn: Bool,
        gpuLost: Bool
    ) -> WatchAction {
        switch phase {
        case .waiting(_, let retryAt?):
            if firstFrameDrawn && now >= retryAt {
                return .startRetry
            }
            return .none
        case .building(let tries, let since, slowLogged: false):
            if now >= since + buildSlowTimeout {
                phase = .building(tries: tries, since: since, slowLogged: true)
                return .markBuildSlow
            }
            return .none
        case .handing(let tries) where gpuLost:
            return .failLostHanding(tries: tries)
        case .waiting, .building, .softwareDeferred, .failed, .handing, .gpu:
            return .none
        }
    }
}
