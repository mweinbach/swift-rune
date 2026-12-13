import Foundation
import RuneMotion

// MARK: - Core Hot-Reload Types & Runtime Hooks

/// How structural layout/exit animations behave across a hot view swap.
public enum HotSettleMode: String, Sendable, Equatable, Codable {
    /// Cut structural layout/exit animations while keeping existing scroll offsets (default).
    case keepScroll
    /// Cut all animations and clear scroll pinning.
    case cutAll
    /// Allow normal Rune layout/style transitions across the hot swap.
    case animate
}

/// Fine-grained runtime subsystems that can be selectively reset during a hot reload.
public struct HotResetMask: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// Re-run `App.makeState` to reset application domain state.
    public static let appState     = HotResetMask(rawValue: 1 << 0)
    /// Clear retained scroll offsets, glides, and bottom-pin tracking.
    public static let scroll       = HotResetMask(rawValue: 1 << 1)
    /// Clear keyboard focus and return stack.
    public static let focus        = HotResetMask(rawValue: 1 << 2)
    /// Clear active selectable-text selection.
    public static let selection    = HotResetMask(rawValue: 1 << 3)
    /// Clear scene, scroll, live, and loop animation tracks.
    public static let animations   = HotResetMask(rawValue: 1 << 4)
    /// Invalidate `runtime.memo` and `MemoCache.shared`.
    public static let memos        = HotResetMask(rawValue: 1 << 5)
    /// Clear measured virtual list row heights and fold/growth states.
    public static let virtualLists = HotResetMask(rawValue: 1 << 6)
    /// Reset deduplicated layout/virtual/region warning sets.
    public static let diagnostics  = HotResetMask(rawValue: 1 << 7)

    public static let standardDesignSwap: HotResetMask = [.memos, .diagnostics]
    public static let hardRestart: HotResetMask = [
        .appState, .scroll, .focus, .selection, .animations, .memos, .virtualLists, .diagnostics,
    ]
}

/// Configuration for `Runtime.hotSwap(...)`.
public struct HotSwapOptions: Sendable, Equatable {
    public var settleMode: HotSettleMode
    public var reset: HotResetMask
    public var cancelPointer: Bool

    public init(
        settleMode: HotSettleMode = .keepScroll,
        reset: HotResetMask = .standardDesignSwap,
        cancelPointer: Bool = true
    ) {
        self.settleMode = settleMode
        self.reset = reset
        self.cancelPointer = cancelPointer
    }
}

/// Structured diagnostic shown in the non-destructive hot-reload overlay when a reload fails.
public struct HotBuildError: Error, Sendable, Equatable, Codable, CustomStringConvertible {
    /// Origin subsystem, e.g. `"swift"`, `"metal"`, `"glsl"`, `"theme"`, `"luau"`, `"image"`, `"font"`.
    public let source: String
    public let file: String?
    public let line: Int?
    public let message: String
    public let timestamp: Double

    public var description: String {
        var header = "[\(source)]"
        if let file {
            header += " \(file)"
            if let line { header += ":\(line)" }
        }
        return "\(header) \(message)"
    }

    public init(
        source: String,
        file: String? = nil,
        line: Int? = nil,
        message: String,
        timestamp: Double = Date().timeIntervalSinceReferenceDate
    ) {
        self.source = source
        self.file = file
        self.line = line
        self.message = message
        self.timestamp = timestamp
    }
}

/// Current state of the non-destructive in-window hot-reload banner/overlay.
public enum HotOverlayStatus: Sendable, Equatable {
    case idle
    case rebuilding(label: String)
    case failed([HotBuildError])

    public var isVisible: Bool {
        switch self {
        case .idle: return false
        case .rebuilding: return true
        case .failed(let errs): return !errs.isEmpty
        }
    }
}

/// Thread-safe registry of hot-swappable named subtree builders backed by `Tracked<UInt64>`
/// revisions so only `region`s reading a replaced slot rebuild.
public final class HotSubtreeRegistry: @unchecked Sendable {
    public static let shared = HotSubtreeRegistry()

    private struct SlotBox {
        var version: Tracked<UInt64>
        var builder: Any
    }

    private let lock = NSLock()
    private var slots: [String: SlotBox] = [:]

    public init() {}

    public func register<State>(
        _ id: String,
        builder: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        replace(id, with: builder)
    }

    /// A thrown patch retries this slot's original builder with its original
    /// context, including when the patch had already built memoized content.
    public func registerPatch<State>(
        _ id: String,
        builder: @escaping (State, inout Cx<State>) throws -> El<State>
    ) {
        replace(id, with: builder)
    }

    private func replace(_ id: String, with builder: Any) {
        let old = lock.withLock {
            slots.updateValue(SlotBox(version: slots[id]?.version ?? Tracked(1), builder: builder), forKey: id)
        }
        // Notifying readers or releasing a registered closure may reenter
        // this registry. Publish the replacement before doing either.
        old?.version.value &+= 1
    }

    public func unregister(_ id: String) {
        let old = lock.withLock { slots.removeValue(forKey: id) }
        old?.version.value &+= 1
    }

    public func clear() {
        lock.lock()
        let old = slots.values
        slots.removeAll()
        lock.unlock()
        for slot in old {
            slot.version.value &+= 1
        }
    }

    public func build<State>(
        _ id: String,
        state: State,
        cx: inout Cx<State>,
        fallback: (State, inout Cx<State>) -> El<State>
    ) -> El<State> {
        lock.lock()
        let slot = slots[id]
        lock.unlock()
        guard let slot, !HotDispatch.originalsOnly else {
            return fallback(state, &cx)
        }
        _ = slot.version.value
        if let fn = slot.builder as? (State, inout Cx<State>) -> El<State> {
            return fn(state, &cx)
        }
        if let fn = slot.builder as? (State, inout Cx<State>) throws -> El<State> {
            return HotDispatch.view(id, state, &cx, patch: fn, original: fallback)
        }
        return fallback(state, &cx)
    }
}

/// Stable mutable box used by platform hosts (e.g. Linux in-window menu/popup wrappers) so
/// `Runtime.hotSwap` swaps the inner content view without stripping host-layered chrome.
internal final class HotRootViewBox<State> {
    var content: (State, inout Cx<State>) -> El<State>
    init(_ content: @escaping (State, inout Cx<State>) -> El<State>) {
        self.content = content
    }
}

extension Cx {
    /// Renders a hot-swappable named subtree from `registry`, falling back to `fallback`.
    public mutating func hotSlot(
        _ id: String,
        state: State,
        registry: HotSubtreeRegistry = .shared,
        fallback: (State, inout Cx<State>) -> El<State>
    ) -> El<State> {
        registry.build(id, state: state, cx: &self, fallback: fallback)
    }
}

// MARK: - Runtime Hot-Swap, Theme & Overlay API

extension Runtime {
    public typealias PollFn = (inout State, Double, inout Tx) -> Bool

    /// Atomically swaps the runtime's view closure (and optional app hooks), flushing all
    /// memo, resize-relayout, retained-layout, and exiting-closure caches while preserving live state.
    public func hotSwap(
        view newView: ViewFn? = nil,
        globalOnKey newOnKey: KeyHandlerFn?? = nil,
        onKeyCapture newOnKeyCapture: KeyHandlerFn?? = nil,
        onKeyUpCapture newOnKeyUpCapture: KeyHandlerFn?? = nil,
        poll newPoll: PollFn?? = nil,
        setup newSetup: ((Waker) -> Void)?? = nil,
        options: HotSwapOptions = HotSwapOptions(),
        at now: Double? = nil
    ) {
        let t = now ?? currentTime
        hotGeneration &+= 1

        if options.cancelPointer {
            cancelPointer(at: t)
            cancelPreparedText()
            kitHooks.hoverDelayCallbacks.removeAll()
        }

        if let newView {
            if let setter = hotContentViewSetter {
                setter(newView)
            } else {
                self.view = newView
            }
        }
        if let newOnKey {
            self.globalOnKey = newOnKey
        }
        if let newOnKeyCapture {
            self.onKeyCapture = newOnKeyCapture
        }
        if let newOnKeyUpCapture {
            self.onKeyUpCapture = newOnKeyUpCapture
        }
        if let newPoll {
            self.poll = newPoll
        }
        if let newSetup {
            self.hotSetup = newSetup
        }

        // Always flush caches that could retain stale El<State> or closures from a previous dylib.
        if options.reset.contains(.memos) || newView != nil {
            memo.invalidateAll()
            clearVirtualHeightCaches()
            MemoCache.shared.invalidateAll()
        }
        cachedResizeBuild = nil
        flatMemoPaths.removeAll()
        nativePaintTopology = nil
        alternatePaintTopology = nil
        retainedLayout.invalidateForHotReload()
        // The new view can assign the same node and bytes to different ink
        // or layout runs. Start without any prior glyph ownership.
        labelDraws = [:]
        spareLabelDraws = [:]
        paragraphDraws?.clear()
        syncTextQuadGauge(drawBytes: 0)

        if options.settleMode != .animate {
            // Clear exiting snapshots immediately so no old-dylib closures linger during exit fades.
            exitingSnapshots.removeAll()
            exitingParents.removeAll()
            hasActiveExitingNodes = false
            pendingSettle = (options.settleMode == .keepScroll) ? .keepScroll : .pinBottom
            forceInitialSettle = true
        }

        applyHotResetMask(options.reset)
        // A live edit re-runs `setup` before the patched view recommits (`fde24b224`).
        rerunHotSetup(at: t)

        // Successful swap clears any prior failed build overlay.
        if case .failed = hotOverlayStatus {
            hotOverlayStatus = .idle
            hotOverlayDismissed = false
            hotOverlayRevision &+= 1
        }

        stateUnchangedSinceBuild = false
        pendingResizeRelayout = false
        pendingGrowthRelayout = false
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
    }

    /// Applies a selective `HotResetMask` without swapping view code.
    public func hotReset(_ mask: HotResetMask, at now: Double? = nil) {
        let t = now ?? currentTime
        applyHotResetMask(mask)
        cachedResizeBuild = nil
        retainedLayout.invalidateForHotReload()
        stateUnchangedSinceBuild = false
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
    }

    private func applyHotResetMask(_ mask: HotResetMask) {
        if mask.contains(.appState), let make = makeInitialState {
            state = make()
        }
        if mask.contains(.scroll) {
            scrollOffsets.removeAll()
            snapPhases.removeAll()
            slice2State.pixelHolds.removeAll()
            scrollPhaseScratch = ScrollPhaseScratch()
            wasPinnedToBottom.removeAll()
            scrollStore.clear()
            scrollGlidingPaths.removeAll()
        }
        if mask.contains(.focus) {
            focusedPath = nil
            editorFocusMemory = EditorFocusMemory()
            focusedKey = nil
            focusVisible = false
            focusReturnStack.removeAll()
            pendingTxFocusScope = nil
            pendingTxFocusKey = nil
            pendingFocusWhenShown = nil
        }
        if mask.contains(.selection) {
            selectionState.coordinator.phase.clear()
            selectionState.coordinator.pick.clear()
        }
        if mask.contains(.animations) {
            scene.store.clear()
            scrollStore.clear()
            resetLiveBindingTracks()
            loopRuntime = LoopRuntime()
            exitingSnapshots.removeAll()
            exitingParents.removeAll()
            hasActiveExitingNodes = false
        }
        if mask.contains(.memos) {
            memo.invalidateAll()
            clearVirtualHeightCaches()
            MemoCache.shared.invalidateAll()
        }
        if mask.contains(.virtualLists) {
            windowedItems.reset()
            virtualLists.removeAll()
            activeVirtualPaths.removeAll()
            wideScrollLayouts.removeAll()
            recentVirtuals.clear()
            syncVirtualsGauge()
            growthRows.removeAll()
            growthStacks.removeAll()
            foldHeaders.removeAll()
            kitHooks.growthStacks.removeAll()
        }
        if mask.contains(.diagnostics) {
            LayoutDiagnostics.resetWarnedSitesForTesting()
            VirtualStackDiagnostics.resetForTesting()
            clearRegionWarnings()
        }
    }

    /// Updates the live runtime theme (`cx.theme()`), bumps `themeRevision` (invalidating
    /// `MemoScope` & `ResizeBuildEnv`), optionally animates colors via Rune's OKLab color spring,
    /// and wakes the window.
    public func setTheme(
        _ theme: JsonTheme?,
        animateColors spring: Spring? = nil,
        at now: Double? = nil
    ) {
        let t = now ?? currentTime
        cxSettings.theme = theme
        cxSettings.themeRevision &+= 1
        if let spring {
            pendingColorMotionSpring = spring
        }
        cachedResizeBuild = nil
        stateUnchangedSinceBuild = false
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
    }

    /// Current live theme assigned to this runtime (if any).
    public var currentTheme: JsonTheme? {
        cxSettings.theme
    }

    /// Monotonic revision bumped on every `setTheme` call.
    public var currentThemeRevision: UInt64 {
        cxSettings.themeRevision
    }

    /// Applies a named `App.scene(...)` preset at runtime without restarting.
    @discardableResult
    public func applyScene(_ name: String, at now: Double? = nil) -> Bool {
        guard let sceneFn = registeredScenes[name] else { return false }
        let t = now ?? currentTime
        var tx = makeTx(at: t)
        withSceneClock(SceneClock(now: t, dt: 0.0)) {
            invokeInputHandler(&tx, sceneFn)
        }
        applyTx(tx, at: t)
        cachedResizeBuild = nil
        stateUnchangedSinceBuild = false
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
        return true
    }

    /// Updates the non-destructive hot-reload status/error overlay.
    public func setHotOverlayStatus(
        _ status: HotOverlayStatus,
        onRetry: (() -> Void)? = nil,
        at now: Double? = nil
    ) {
        let t = now ?? currentTime
        hotOverlayStatus = status
        hotOverlayDismissed = false
        if let onRetry {
            hotOverlayRetryHandler = onRetry
        }
        hotOverlayRevision &+= 1
        cachedResizeBuild = nil
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
    }

    /// Clears any visible hot-reload status/error overlay.
    public func clearHotOverlay(at now: Double? = nil) {
        setHotOverlayStatus(.idle, at: now)
    }

    /// Current hot-reload overlay status.
    public var currentHotOverlayStatus: HotOverlayStatus {
        hotOverlayStatus
    }

    /// Appends the hot-reload status/error overlay as a raised trailing child of `rootEl`
    /// (keyed `"__rune_hot_overlay"`) so all underlying app element paths and `NodeId`s stay
    /// 100% identical when the overlay appears or disappears.
    internal func appendHotOverlayIfNeeded(to rootEl: El<State>, cx: inout Cx<State>) -> El<State> {
        guard hotOverlayStatus.isVisible, !hotOverlayDismissed else {
            return rootEl
        }
        var out = rootEl
        out.children.append(buildHotOverlayElement())
        return out
    }

    private func buildHotOverlayElement() -> El<State> {
        switch hotOverlayStatus {
        case .idle:
            return el().key("__rune_hot_overlay")

        case .rebuilding(let label):
            let pill: El<State> = row()
                .gap(6)
                .centerY()
                .px(12)
                .py(6)
                .bg(Color.srgb(0.11, 0.12, 0.15, 0.92))
                .border(1, Color.srgb(0.98, 0.78, 0.24, 0.5))
                .rounded(8)
                .child(text("●").font(Tok.Typography.label).color(Color.srgb(0.98, 0.78, 0.24)))
                .child(text("Reloading \(label)…").font(Tok.Typography.label).color(Color.srgb(0.96, 0.96, 0.98)))

            let container: El<State> = col()
                .key("__rune_hot_overlay")
                .pin(top: 12, right: 12)
                .itemsEnd()
                .raise()
                .child(pill)
            return container

        case .failed(let errors):
            let primary = errors.first
            let titleText = primary.map { "Hot Reload Failed (\($0.source.uppercased()))" } ?? "Hot Reload Failed"

            var buttonsRow: El<State> = row().gap(6).centerY()
            if let retry = hotOverlayRetryHandler {
                buttonsRow = buttonsRow.child(
                    row()
                        .key("__rune_hot_overlay_retry")
                        .px(10)
                        .py(4)
                        .bg(Color.srgb(0.25, 0.45, 0.85))
                        .rounded(5)
                        .role(.button)
                        .label("Retry hot reload")
                        .onClick { _, _ in retry() }
                        .child(text("Retry").font(Tok.Typography.label).color(Color.white))
                )
            }
            buttonsRow = buttonsRow.child(
                row()
                    .key("__rune_hot_overlay_dismiss")
                    .px(10)
                    .py(4)
                    .bg(Color.srgb(0.24, 0.25, 0.29))
                    .rounded(5)
                    .role(.button)
                    .label("Dismiss hot reload overlay")
                    .onClick { [weak self] _, _ in
                        self?.hotOverlayDismissed = true
                        self?.hotOverlayRevision &+= 1
                    }
                    .child(text("Dismiss").font(Tok.Typography.label).color(Color.srgb(0.92, 0.92, 0.95)))
            )

            let header: El<State> = row()
                .wFull()
                .centerY()
                .justifyBetween()
                .child(text(titleText).font(Tok.Typography.body).color(Color.srgb(1.0, 0.48, 0.48)))
                .child(buttonsRow)

            var panel: El<State> = col()
                .gap(8)
                .p(14)
                .maxW(680)
                .wFull()
                .bg(Color.srgb(0.09, 0.09, 0.11, 0.96))
                .border(1.5, Color.srgb(0.92, 0.30, 0.30, 0.85))
                .rounded(10)
                .child(header)

            for (idx, err) in errors.prefix(6).enumerated() {
                var loc = "[\(err.source)]"
                if let f = err.file {
                    loc += " \(URL(fileURLWithPath: f).lastPathComponent)"
                    if let l = err.line { loc += ":\(l)" }
                }
                let card: El<State> = col()
                    .key("__rune_hot_err_\(idx)")
                    .gap(3)
                    .px(10)
                    .py(8)
                    .bg(Color.srgb(0.14, 0.11, 0.13, 0.96))
                    .border(1, Color.srgb(0.85, 0.28, 0.28, 0.45))
                    .rounded(6)
                    .wFull()
                    .child(text(loc).font(Tok.Typography.label).color(Color.srgb(0.98, 0.75, 0.55)))
                    .child(text(err.message).font(Tok.Typography.label).color(Color.srgb(0.93, 0.94, 0.97)).wrap(.wrap))
                panel = panel.child(card)
            }
            if errors.count > 6 {
                panel = panel.child(
                    text("+ \(errors.count - 6) more error(s)")
                        .font(Tok.Typography.label)
                        .color(Color.srgb(0.75, 0.77, 0.82))
                )
            }

            return col()
                .key("__rune_hot_overlay")
                .pin(top: 16, right: 16, left: 16)
                .centerX()
                .raise()
                .child(panel)
        }
    }
}
