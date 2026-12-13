import Foundation
import RuneMotion
#if canImport(simd)
import simd
#endif

// MARK: - System Material Parity (`system_material/mod.rs`)

public let MAX_NATIVE_MATERIALS: Int = 4

/// Hard upper bound on per-window native material views (`system_material::MAX_NATIVE_MATERIALS_CAP`, #1918).
public let MAX_NATIVE_MATERIALS_CAP: Int = 64

/// Minimum effective element opacity required to remain in a Wayland compositor blur region (`WAYLAND_BLUR_MIN_OPACITY`).
public let WAYLAND_BLUR_MIN_OPACITY: Float = 0.10

/// Clamps a configured per-window native material cap to `[0, MAX_NATIVE_MATERIALS_CAP]` (`clamp_max_native_materials`).
public func clampMaxNativeMaterials(_ max: Int) -> Int {
    min(Swift.max(0, max), MAX_NATIVE_MATERIALS_CAP)
}

/// AppKit `NSVisualEffectView` `(material, blendingMode, state)` for non-Glass materials (`visual_effect_config`, #1918).
public struct VisualEffectConfig: Sendable, Equatable, Hashable {
    public let materialRaw: Int
    public let blendingModeRaw: Int
    public let stateRaw: Int

    public init(materialRaw: Int, blendingModeRaw: Int, stateRaw: Int) {
        self.materialRaw = materialRaw
        self.blendingModeRaw = blendingModeRaw
        self.stateRaw = stateRaw
    }

    /// - `sidebar`: `NSVisualEffectMaterialSidebar` (7), `BehindWindow` (0), `FollowsWindowActiveState` (0).
    /// - `popover` (and any non-Glass fallback): `NSVisualEffectMaterialPopover` (6), `BehindWindow` (0), `Active` (1).
    public static func forMaterial(_ material: SystemMaterial) -> VisualEffectConfig {
        switch material {
        case .sidebar:
            return VisualEffectConfig(materialRaw: 7, blendingModeRaw: 0, stateRaw: 0)
        default:
            return VisualEffectConfig(materialRaw: 6, blendingModeRaw: 0, stateRaw: 1)
        }
    }
}

/// One-time stderr notice when visible `El.systemMaterial` elements exceed the per-window cap (`fallback_notice`).
public func systemMaterialFallbackNotice(fallen: Int, total: Int, limit: Int) -> String {
    let first = limit + 1
    if fallen == 1 {
        return "rune: native system material \(first) of \(total) exceeded limit \(limit) and fell back to its fill (raise with App::max_native_materials)"
    }
    return "rune: \(fallen) of \(total) native system materials (\(first)..=\(total)) exceeded limit \(limit) and fell back to their fill (raise with App::max_native_materials)"
}

extension MaterialParams {
    /// Maximum backdrop saturation multiplier supported by `MaterialParams.saturation` (`MAX_MATERIAL_SATURATION`).
    public static let maxSaturation: Float = 4.0

    /// Clamps a material parameter to `0...maxValue`; returns `nil` when non-finite.
    public static func clampParam(_ value: Float, max maxValue: Float) -> Float? {
        guard value.isFinite else { return nil }
        if value <= 0.0 { return 0.0 }
        if value > maxValue { return maxValue }
        return value
    }

    /// Returns a copy with all fields validated and clamped according to upstream `MaterialParams` rules
    /// (`tintOpacity` / `luminosityOpacity` in `0...1`, `saturation` in `0...4`, non-finite -> `nil`).
    public func normalized() -> MaterialParams {
        MaterialParams(tint: tint, tintOpacity: tintOpacity,
                       luminosityOpacity: luminosityOpacity, saturation: saturation)
    }
}

/// Controls whether `El.systemMaterial` uses native macOS material views or shader fallback fills.
public enum MaterialMode: String, Sendable, Equatable, Codable {
    case auto
    case native
    case legacy
    case unsynced
    case fallback

    /// The application runner reads its launch configuration once.
    static let launchMode = fromEnv()

    /// Parses `RUNE_SYSTEM_MATERIAL` (`auto` | `native` | `legacy` | `unsynced` | `fallback` | `off`).
    public static func fromEnv(_ env: [String: String] = ProcessInfo.processInfo.environment) -> MaterialMode {
        guard let raw = env["RUNE_SYSTEM_MATERIAL"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty
        else {
            return .auto
        }
        switch raw {
        case "fallback", "off", "0", "false", "shader":
            return .fallback
        case "legacy":
            return .legacy
        case "unsynced":
            return .unsynced
        case "native", "on", "1", "true":
            return .native
        default:
            return .auto
        }
    }

    /// Resolves which native material backs `material` given whether `NSGlassEffectView` is available
    /// (`Mode::resolve_with`, #1918): `glass` falls back to `popover` before macOS 26 and in legacy mode,
    /// while `popover` and `sidebar` stay as requested.
    public func resolveWith(_ material: SystemMaterial, hasGlass: Bool) -> SystemMaterial {
        if material == .glass && (self == .legacy || !hasGlass) {
            return .popover
        }
        return material
    }
}

/// Coordinates AppKit `NSVisualEffectView` / `NSGlassEffectView` geometry updates with Metal presentation.
public enum PresentFlag: Sendable, Equatable {
    /// Normal immediate present (commit `CATransaction` alongside Metal drawable).
    case immediate
    /// Inside AppKit live-resize or appearance transition; commit synchronized `CATransaction`.
    case synchronized
    /// No native material slots changed or active; skip extra `CATransaction` churn.
    case skipped
}

/// Shared `CAMetalLayer.presentsWithTransaction` gate (`system_material::PresentFlag`).
public struct PresentSyncFlag: Sendable, Equatable {
    public var moving: Bool
    public var materials: Bool
    public var live: Bool
    public var dotCycles: Bool
    public var nativeViews: Bool
    public var launch: Bool

    public init(moving: Bool = false, materials: Bool = false, live: Bool = false, dotCycles: Bool = false,
                nativeViews: Bool = false, launch: Bool = false) {
        self.moving = moving
        self.materials = materials
        self.live = live
        self.dotCycles = dotCycles
        self.nativeViews = nativeViews
        self.launch = launch
    }

    public var isSynced: Bool {
        moving || materials || live || dotCycles || nativeViews || launch
    }

    public mutating func setLaunch(_ active: Bool) -> Bool? {
        let before = isSynced
        launch = active
        return isSynced == before ? nil : isSynced
    }

    public mutating func setNativeViews(_ active: Bool) -> Bool? {
        let before = isSynced
        nativeViews = active
        return isSynced == before ? nil : isSynced
    }

    public mutating func setDotCycles(_ active: Bool) -> Bool? {
        let before = isSynced
        dotCycles = active
        let after = isSynced
        return after == before ? nil : after
    }

    public mutating func setMoving(_ active: Bool) -> Bool? {
        let before = isSynced
        moving = active
        let after = isSynced
        return after == before ? nil : after
    }

    public mutating func setMaterials(_ active: Bool) -> Bool? {
        let before = isSynced
        materials = active
        let after = isSynced
        return after == before ? nil : after
    }

    public mutating func setLive(_ active: Bool) -> Bool? {
        let before = isSynced
        live = active
        let after = isSynced
        return after == before ? nil : after
    }
}

/// Assignment result of mapping arbitrary frame `MaterialDraw` requests onto the bounded 4-slot native pool.
public struct MaterialAssignment: Sendable, Equatable {
    public struct SlotBinding: Sendable, Equatable {
        public let slotIndex: Int
        public let draw: MaterialDraw
        public let clampedRadius: Float

        public init(slotIndex: Int, draw: MaterialDraw, clampedRadius: Float) {
            self.slotIndex = slotIndex
            self.draw = draw
            self.clampedRadius = clampedRadius
        }
    }

    public let nativeSlots: [SlotBinding]
    public let fallbackDraws: [MaterialDraw]
    public let presentFlag: PresentFlag

    public init(nativeSlots: [SlotBinding], fallbackDraws: [MaterialDraw], presentFlag: PresentFlag) {
        self.nativeSlots = nativeSlots
        self.fallbackDraws = fallbackDraws
        self.presentFlag = presentFlag
    }
}

public enum MaterialMath {
    /// Clamps material corner radius to `[0, min(w, h) * 0.5]` (`system_material::clamp_radius`).
    @inlinable
    public static func clampRadius(_ radius: Float, width: Float, height: Float) -> Float {
        let half = max(0.0, min(width, height) * 0.5)
        return min(max(radius, 0.0), half)
    }

    /// Clamps the maximum corner radius across `[tl, tr, br, bl]` (including negative continuous signs).
    @inlinable
    public static func clampRadius(_ radii: [Float], width: Float, height: Float) -> Float {
        var maxR: Float = 0.0
        for r in radii {
            let a = abs(r)
            if a > maxR { maxR = a }
        }
        return clampRadius(maxR, width: width, height: height)
    }

    /// Fallback translucent fill color matching `system_material::fallback_fill` when native views are disabled
    /// or `MAX_NATIVE_MATERIALS` (`4`) is exceeded.
    public static func fallbackFill(
        material: SystemMaterial,
        fill: SIMD4<Float>? = nil,
        dark: Bool = true,
        opacity: Float = 1.0
    ) -> SIMD4<Float> {
        let _ = material
        let a = min(max(opacity, 0.0), 1.0)
        if let fill, fill.w > 0.0 {
            return SIMD4<Float>(fill.x, fill.y, fill.z, fill.w * a)
        }
        let base = dark
            ? SIMD4<Float>(0.16, 0.16, 0.17, 0.94)
            : SIMD4<Float>(0.96, 0.96, 0.97, 0.94)
        return SIMD4<Float>(base.x, base.y, base.z, base.w * a)
    }

    /// Deterministically assigns visible `MaterialDraw` entries up to `maxSlots` (clamped to `MAX_NATIVE_MATERIALS_CAP`)
    /// and routes overflow / fallback-mode / zero-area draws to `fallbackDraws`.
    public static func assignSlots(
        _ draws: [MaterialDraw],
        mode: MaterialMode = .auto,
        liveResize: Bool = false,
        previousIds: [UInt64] = [],
        maxSlots: Int = MAX_NATIVE_MATERIALS
    ) -> MaterialAssignment {
        assignSlots(
            draws,
            mode: mode,
            liveResize: liveResize,
            owners: previousIds.map(Optional.some),
            materials: [],
            maxSlots: maxSlots
        )
    }

    fileprivate static func assignSlots(
        _ draws: [MaterialDraw], mode: MaterialMode, liveResize: Bool,
        owners: [UInt64?], materials: [SystemMaterial?],
        maxSlots: Int = MAX_NATIVE_MATERIALS
    ) -> MaterialAssignment {
        let cap = clampMaxNativeMaterials(maxSlots)
        let hasActive = owners.contains { $0 != nil }
        guard !draws.isEmpty else {
            return MaterialAssignment(
                nativeSlots: [],
                fallbackDraws: [],
                presentFlag: hasActive ? .immediate : .skipped
            )
        }
        if mode == .fallback || cap == 0 {
            return MaterialAssignment(
                nativeSlots: [],
                fallbackDraws: draws,
                presentFlag: hasActive ? .immediate : .skipped
            )
        }

        // Preserve slot index stability across frames for matching `id`s (matches `system_material::assign`).
        var chosen: [MaterialAssignment.SlotBinding] = []
        var usedSlots = Set<Int>()
        var remaining: [MaterialDraw] = []

        let visible = draws.filter { $0.rect.width > 0 && $0.rect.height > 0 && $0.opacity > 0.001 }
        for draw in visible.prefix(cap) {
            if let prevSlot = owners.indices.prefix(cap).first(where: { i in
                owners[i] == draw.id && (materials.isEmpty || i < materials.count && materials[i] == draw.material) && !usedSlots.contains(i)
            }) {
                usedSlots.insert(prevSlot)
                let r = clampRadius(draw.radius, width: Float(draw.rect.width), height: Float(draw.rect.height))
                chosen.append(.init(slotIndex: prevSlot, draw: draw, clampedRadius: r))
            } else {
                remaining.append(draw)
            }
        }

        let fallback = Array(visible.dropFirst(cap))
        for draw in remaining {
            let available = (0..<cap).filter { !usedSlots.contains($0) }
            if let freeSlot = available.first(where: { $0 < materials.count && materials[$0] == draw.material })
                ?? available.first(where: { $0 < materials.count && materials[$0] == nil })
                ?? available.first {
                usedSlots.insert(freeSlot)
                let r = clampRadius(draw.radius, width: Float(draw.rect.width), height: Float(draw.rect.height))
                chosen.append(.init(slotIndex: freeSlot, draw: draw, clampedRadius: r))
            }
        }

        chosen.sort { $0.slotIndex < $1.slotIndex }
        let flag: PresentFlag = chosen.isEmpty && !hasActive
            ? .skipped
            : (liveResize ? .synchronized : .immediate)
        return MaterialAssignment(nativeSlots: chosen, fallbackDraws: fallback, presentFlag: flag)
    }
}

#if os(macOS)
import AppKit
@preconcurrency import ObjectiveC
import QuartzCore

/// Ends live-resize presentation on AppKit's notification. Frame motion is held
/// until its last step has drawn, including steps that move the window's origin.
@MainActor
public final class MaterialPresentWatcher {
    public var flag: PresentSyncFlag
    public weak var metalLayer: CAMetalLayer?
    private weak var windowObject: AnyObject?
    private var tokens: [NSObjectProtocol] = []

    public init(window: AnyObject? = nil, metalLayer: CAMetalLayer? = nil, flag: PresentSyncFlag = PresentSyncFlag()) {
        self.flag = flag
        self.metalLayer = metalLayer
        if let window {
            attach(window: window, metalLayer: metalLayer)
        }
    }

    isolated deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func attach(window: AnyObject, metalLayer: CAMetalLayer? = nil) {
        if let metalLayer {
            self.metalLayer = metalLayer
        }
        guard windowObject !== window else { return }
        detach()
        windowObject = window
        let center = NotificationCenter.default
        let liveEnd = center.addObserver(
            forName: NSWindow.didEndLiveResizeNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.setLive(false)
            }
        }
        tokens = [liveEnd]
    }

    public func detach() {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens.removeAll()
        windowObject = nil
    }

    @discardableResult
    public func setLive(_ active: Bool, unsynced: Bool = false) -> Bool? {
        let changed = flag.setLive(active)
        if !unsynced, let v = changed {
            metalLayer?.presentsWithTransaction = v
        }
        return changed
    }

    @discardableResult
    public func setMaterials(_ active: Bool, unsynced: Bool = false) -> Bool? {
        let changed = flag.setMaterials(active)
        if !unsynced, let v = changed {
            metalLayer?.presentsWithTransaction = v
        }
        return changed
    }

    @discardableResult
    public func setMoving(_ active: Bool, unsynced: Bool = false) -> Bool? {
        let changed = flag.setMoving(active)
        if !unsynced, let v = changed {
            metalLayer?.presentsWithTransaction = v
        }
        return changed
    }
}

@MainActor
private final class RuneMetalContentView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Flipped, hit-test-transparent `NSView` container hosting native `NSVisualEffectView` / `NSGlassEffectView` slots
/// behind the transparent Metal surface (`system_material/macos.rs`).
@MainActor
public final class RuneMaterialHost: NSView {
    private struct SlotEntry {
        let material: SystemMaterial
        let view: NSView
        var draw: MaterialDraw?
    }

    private var slots: [SlotEntry?] = Array(repeating: nil, count: MAX_NATIVE_MATERIALS)
    private var spares: [SystemMaterial: NSView] = [:]
    private var settlement = MaterialSettlement()
    private var presenting = false
    private var preparedDrawable = false
    private var isLiveResizing: Bool = false
    private weak var observedWindow: NSWindow?
    private weak var attachedMetalLayer: CAMetalLayer?
    public let syncWatcher = MaterialPresentWatcher()
    /// Per-window native material cap (clamped to `MAX_NATIVE_MATERIALS_CAP`, #1918).
    public var maxNativeMaterials: Int = MAX_NATIVE_MATERIALS {
        didSet {
            let clamped = clampMaxNativeMaterials(maxNativeMaterials)
            if maxNativeMaterials != clamped {
                maxNativeMaterials = clamped
            }
            if slots.count < clamped {
                slots.append(contentsOf: Array(repeating: nil, count: clamped - slots.count))
            }
        }
    }

    public override var isFlipped: Bool { true }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        // Material backdrops never intercept pointer/scroll events.
        nil
    }

    // Hidden from AppKit accessibility so backdrop effect views neither appear in VoiceOver
    // nor capture accessibility hit tests (`system_material/macos.rs`, #2633).
    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityChildren() -> [Any]? { [] }
    public override func accessibilityChildrenInNavigationOrder() -> [any NSAccessibilityElementProtocol]? { [] }
    public override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Transparent windows stack native backdrops and the Metal view as siblings.
    /// A subview of a Metal-backed content view would composite above its drawable.
    internal static func install(_ metalView: NSView, in window: NSWindow) {
        guard !window.isOpaque else {
            window.contentView = metalView
            return
        }
        let content = RuneMetalContentView(frame: metalView.frame)
        content.wantsLayer = true
        window.contentView = content
        metalView.frame = content.bounds
        metalView.autoresizingMask = [.width, .height]
        content.addSubview(metalView)
    }

    /// Keep AppKit geometry and Metal pixels in the same transaction while a
    /// window spring or a live resize changes its frame, even on opaque windows.
    internal static func syncWindowFrame(moving: Bool, live: Bool, host: RuneMaterialHost?, layer: CAMetalLayer) {
        let unsynced = MaterialMode.launchMode == .unsynced
        _ = host?.syncWatcher.setMoving(moving, unsynced: unsynced)
        let synced = !unsynced && (moving || live || host?.syncWatcher.flag.isSynced == true)
        if layer.presentsWithTransaction != synced { layer.presentsWithTransaction = synced }
    }

    private var shown: Bool { slots.contains { $0?.draw != nil } }

    private func matches(_ draws: [MaterialDraw], scale: CGFloat, mode: MaterialMode) -> Bool {
        guard superview != nil else { return false }
        let glass = Self.hasGlassClass
        return MaterialSettlement.matches(slotCount: slots.count, slotAt: { slots[$0]?.draw },
                                          draws: draws, scale: Float(scale), limit: maxNativeMaterials,
                                          resolve: { mode.resolveWith($0, hasGlass: glass) })
    }

    func requiresSync(mode: MaterialMode) -> Bool {
        settlement.requiresSync(mode: mode, hasHost: superview != nil, shown: shown,
                                flag: syncWatcher.flag)
    }

    func canRest(draws: [MaterialDraw], scale: CGFloat, mode: MaterialMode) -> Bool {
        !requiresSync(mode: mode) && matches(draws, scale: scale, mode: mode)
    }

    /// Metal can read the transaction flag during nextDrawable. Preview
    /// the exact slot transition before waiting, then advance the actual
    /// settlement count only when the frame is presented.
    static func prepareForDrawable(host: inout RuneMaterialHost?, draws: [MaterialDraw], in view: NSView,
                                   layer: CAMetalLayer, scale: CGFloat, mode: MaterialMode, limit: Int,
                                   moving: Bool = false, launch: Bool = false) -> Bool {
        let inherited = layer.presentsWithTransaction
        let enabled = view.window?.isOpaque == false && mode != .fallback && limit > 0
        if host == nil && enabled && !draws.isEmpty { host = RuneMaterialHost(frame: view.bounds) }
        var needed = inherited || launch
        if let host {
            host.preparedDrawable = true
            host.maxNativeMaterials = limit
            host.syncWatcher.flag.launch = launch
            host.syncWatcher.flag.moving = moving
            host.syncWatcher.flag.live = view.inLiveResize
            var flag = host.syncWatcher.flag
            var preview = host.settlement
            let same = host.matches(draws, scale: scale, mode: mode)
            preview.step(mode: mode, visible: enabled && !draws.isEmpty, shown: host.shown,
                         matches: same, flag: &flag)
            needed = mode == .unsynced ? launch : flag.isSynced
        }
        if needed != inherited { layer.presentsWithTransaction = needed }
        return inherited
    }

    static func finishDrawable(host: RuneMaterialHost?, layer: CAMetalLayer,
                               mode: MaterialMode, inherited: Bool) {
        host?.preparedDrawable = false
        host?.syncWatcher.flag.launch = false
        let needed = host.map { mode != .unsynced && $0.syncWatcher.flag.isSynced } ?? inherited
        if needed != layer.presentsWithTransaction { layer.presentsWithTransaction = needed }
    }

    private func finishHiding() {
        if let value = settlement.finishHide(flag: &syncWatcher.flag) {
            attachedMetalLayer?.presentsWithTransaction = value
        }
    }

    /// A CPU layer uses the same sibling host and native slots as the GPU.
    /// Retain a hidden host for reuse. First use does not need a Metal device.
    static func forCPU(_ host: inout RuneMaterialHost?, active: Bool, in view: NSView) -> RuneMaterialHost? {
        if host == nil && active { host = RuneMaterialHost(frame: view.bounds) }
        return host
    }

    func presentCPU<T>(draws: [MaterialDraw], in view: NSView, layer: CALayer, scale: CGFloat,
                       mode: MaterialMode, limit: Int, _ submit: () -> T) -> T {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        maxNativeMaterials = limit
        syncWatcher.metalLayer = nil
        attachedMetalLayer = nil
        setLiveResizing(view.inLiveResize, mode: mode)
        if let window = view.window, !window.isOpaque, !draws.isEmpty, mode != .fallback, limit > 0 {
            attach(to: window, below: view)
            if layer.zPosition != 1 { layer.zPosition = 1 }
            apply(draws, scale: scale, mode: mode)
        } else {
            hideAll(mode: mode)
        }
        return submit()
    }

    /// AppKit geometry and the corresponding Metal drawable become visible in one transaction.
    internal static func present<T>(
        host: inout RuneMaterialHost?, draws: [MaterialDraw], in view: NSView,
        layer: CAMetalLayer, scale: CGFloat, mode: MaterialMode, _ draw: (Bool) -> T
    ) -> T {
        if host == nil && draws.isEmpty { return draw(layer.presentsWithTransaction && mode != .unsynced) }
        let native = view.window?.isOpaque == false && mode != .fallback
        if host == nil && native && !draws.isEmpty { host = RuneMaterialHost(frame: view.bounds) }
        guard let host else { return draw(layer.presentsWithTransaction && mode != .unsynced) }
        if mode == .unsynced {
            host.update(draws: draws, in: view, layer: layer, scale: scale, mode: mode)
            return draw(host.syncWatcher.flag.launch)
        }
        if native && host.canRest(draws: draws, scale: scale, mode: mode) {
            return draw(layer.presentsWithTransaction)
        }
        // A direct update without a prepared drawable retains its immediate
        // hide behavior. Native hosts keep the transaction through submission.
        host.presenting = host.preparedDrawable
        defer { host.presenting = false; host.finishHiding() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        host.update(draws: draws, in: view, layer: layer, scale: scale, mode: mode)
        return draw(layer.presentsWithTransaction)
    }

    internal func update(draws: [MaterialDraw], in view: NSView, layer: CAMetalLayer, scale: CGFloat, mode: MaterialMode) {
        guard let window = view.window else { return }
        setLiveResizing(view.inLiveResize, mode: mode)
        guard !window.isOpaque, mode != .fallback, !draws.isEmpty else {
            hideAll(mode: mode)
            return
        }
        attach(to: window, below: view, metalLayer: layer)
        apply(draws, scale: scale, mode: mode)
    }

    public func attach(to window: NSWindow, below metalView: NSView, metalLayer: CAMetalLayer? = nil) {
        guard let contentView = window.contentView else { return }
        if superview !== contentView {
            removeFromSuperview()
            frame = contentView.bounds
            autoresizingMask = [.width, .height]
            contentView.addSubview(self, positioned: .below, relativeTo: metalView.superview === contentView ? metalView : nil)
        }
        attachedMetalLayer = metalLayer
        metalLayer?.zPosition = 1.0
        syncWatcher.attach(window: window, metalLayer: metalLayer)
        if observedWindow !== window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndLiveResizeNotification, object: observedWindow)
            observedWindow = window
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleEndLiveResize),
                name: NSWindow.didEndLiveResizeNotification,
                object: window
            )
        }
    }

    @objc private func handleEndLiveResize(_ notification: Notification) {
        isLiveResizing = false
        _ = syncWatcher.setLive(false, unsynced: MaterialMode.fromEnv() == .unsynced)
    }

    public func setLiveResizing(_ active: Bool, mode: MaterialMode = MaterialMode.fromEnv()) {
        isLiveResizing = active
        _ = syncWatcher.setLive(active, unsynced: mode == .unsynced)
    }

    /// Applies physical-pixel `draws` (converted to points by `scale`) onto pooled native material slots
    /// inside an action-disabled `CATransaction`.
    @discardableResult
    public func apply(
        _ draws: [MaterialDraw],
        scale: CGFloat = 1.0,
        mode: MaterialMode = MaterialMode.fromEnv()
    ) -> MaterialAssignment {
        let cap = clampMaxNativeMaterials(maxNativeMaterials)
        if slots.count < cap {
            slots.append(contentsOf: Array(repeating: nil, count: cap - slots.count))
        }
        let pointDraws = draws.map {
            var draw = $0.points(scale: Float(scale))
            draw.material = mode.resolveWith(draw.material, hasGlass: Self.hasGlassClass)
            return draw
        }
        let assignment = MaterialMath.assignSlots(
            pointDraws,
            mode: mode,
            liveResize: isLiveResizing,
            owners: slots.map { $0?.draw?.id },
            materials: slots.map { $0?.material },
            maxSlots: cap
        )
        let same = matches(draws, scale: scale, mode: mode)
        if let value = settlement.step(mode: mode, visible: !assignment.nativeSlots.isEmpty,
                                       shown: shown, matches: same, flag: &syncWatcher.flag),
           mode != .unsynced {
            attachedMetalLayer?.presentsWithTransaction = value
        }
        defer { if !presenting { finishHiding() } }

        guard assignment.presentFlag != .skipped, !same || assignment.nativeSlots.isEmpty else {
            return assignment
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        attachedMetalLayer?.zPosition = 1.0

        var active = Set<Int>()
        for binding in assignment.nativeSlots {
            let idx = binding.slotIndex
            let draw = binding.draw
            active.insert(idx)
            if let old = slots[idx], old.material != draw.material {
                old.view.alphaValue = 0
                keepSpare(old.view, material: old.material)
                slots[idx] = nil
            }
            if slots[idx] == nil {
                let view = spares.removeValue(forKey: draw.material) ?? makeView(material: draw.material)
                if view.superview !== self { addSubview(view) }
                slots[idx] = SlotEntry(material: draw.material, view: view, draw: nil)
            }
            guard var slot = slots[idx] else { continue }
            let view = slot.view
            if slot.draw?.opacity != draw.opacity { view.alphaValue = CGFloat(draw.opacity.clamped(to: 0...1)) }
            if slot.draw?.rect != draw.rect || slot.draw?.radius != draw.radius ||
                slot.draw?.continuous != draw.continuous || slot.draw?.blending != draw.blending {
                view.frame = NSRect(x: CGFloat(draw.rect.x), y: CGFloat(draw.rect.y),
                                    width: CGFloat(draw.rect.width), height: CGFloat(draw.rect.height))
                if draw.material == .glass {
                    Self.setGlassCornerRadius(view, radius: CGFloat(binding.clampedRadius))
                } else if let effect = view as? NSVisualEffectView {
                    effect.blendingMode = draw.nsBlendingMode
                    effect.layer?.cornerRadius = CGFloat(binding.clampedRadius)
                    effect.layer?.cornerCurve = draw.continuous ? .continuous : .circular
                    effect.layer?.masksToBounds = binding.clampedRadius > 0
                }
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
            }
            slot.draw = draw
            slots[idx] = slot
        }

        for i in slots.indices where !active.contains(i) {
            if let slot = slots[i] {
                if slot.draw != nil { slot.view.alphaValue = 0 }
                keepSpare(slot.view, material: slot.material)
                slots[i] = nil
            }
        }
        return assignment
    }

    public func hideAll(mode: MaterialMode = MaterialMode.fromEnv()) {
        guard slots.contains(where: { $0 != nil }) else { return }
        _ = apply([], mode: mode)
    }

    private func keepSpare(_ view: NSView, material: SystemMaterial) {
        if let old = spares.updateValue(view, forKey: material), old !== view { old.removeFromSuperview() }
    }

    private func makeView(material: SystemMaterial) -> NSView {
        if material == .glass, let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let view = type.init(frame: .zero)
            view.wantsLayer = true
            Self.setGlassStyle(view, style: 0)
            return view
        }
        let effect = NSVisualEffectView(frame: .zero)
        effect.wantsLayer = true
        effect.material = Self.nsMaterial(for: material)
        effect.blendingMode = .behindWindow
        // Sidebar vibrancy follows window active state (matching Finder/Mail, #1918); others stay active.
        effect.state = (material == .sidebar) ? .followsWindowActiveState : .active
        effect.layer?.masksToBounds = true
        return effect
    }

    private static var hasGlassClass: Bool {
        NSClassFromString("NSGlassEffectView") is NSView.Type
    }

    private static func setGlassCornerRadius(_ view: NSView, radius: CGFloat) {
        let sel = NSSelectorFromString("setCornerRadius:")
        guard view.responds(to: sel), let cls = object_getClass(view) else {
            view.layer?.cornerRadius = radius
            return
        }
        let imp = class_getMethodImplementation(cls, sel)
        typealias SetCornerRadiusFn = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        let fn = unsafeBitCast(imp, to: SetCornerRadiusFn.self)
        fn(view, sel, radius)
    }

    private static func setGlassStyle(_ view: NSView, style: Int) {
        let sel = NSSelectorFromString("setStyle:")
        guard view.responds(to: sel), let cls = object_getClass(view) else { return }
        let imp = class_getMethodImplementation(cls, sel)
        typealias SetStyleFn = @convention(c) (AnyObject, Selector, Int) -> Void
        let fn = unsafeBitCast(imp, to: SetStyleFn.self)
        fn(view, sel, style)
    }

    private static func nsMaterial(for material: SystemMaterial) -> NSVisualEffectView.Material {
        switch material {
        case .glass:
            return .popover
        case .popover:
            return .popover
        case .hudWindow:
            return .hudWindow
        case .sidebar:
            return .sidebar
        case .underWindowBackground:
            return .underWindowBackground
        case .menu:
            return .menu
        }
    }
}
#endif
