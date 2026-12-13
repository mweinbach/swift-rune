// Pure multi-canvas island coordination: shared-state cell (`SharedStateCell<State>`),
// mutation-tracking driver wrapper (`SharedIslandRuntime.withDriver`, upstream `SharedDriver`),
// per-island runtime (`SharedIslandRuntime<State>`), and mounted canvas registry
// (`IslandRegistry`).
//
// Port of upstream `crates/rune/src/platform/web_math/islands.rs` (40eb4ae5b). Lives outside
// the browser host so it compiles and tests on every platform.
//
// Swift deviations:
// - Upstream islands share one `Rc<SharedStateCell<S>>` that every island's `AppDriver` borrows.
//   Swift `Runtime<State>` owns `state` by value, so each island keeps its own `Runtime` and
//   `withDriver` copies the cell's state into the runtime before the body and back afterwards.
// - Upstream's `SharedDriver` flags `touched_mut` whenever a mutable state callback runs
//   (`AppDriver::states`, key/focus/IME/menu hooks, or `poll` returning `true`). Swift has no
//   driver trait, so `withDriver` reads the runtime's `inputHandlerRuns` counter (bumped by every
//   handler `Tx` application), discounts `Tx.liveOnly()` applications (`liveOnlyEvents` +
//   `liveChecks`: Swift commits a click's focus/press visuals, so a live-only press would
//   otherwise look like a committed mutation), and wraps `runtime.poll` to discount idle polls
//   and record polls that reported a change.

import Foundation

/// Process-wide shared-state group allocator (`NEXT_GROUP_ID`).
private final class IslandGroupAllocator: @unchecked Sendable {
    static let shared = IslandGroupAllocator()
    private let lock = NSLock()
    private var next: UInt64 = 1

    func allocate() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let id = next
        next &+= 1
        return id
    }
}

/// Shared state cell owned by a primary web app and all of its shared-state `WebIsland<State>`
/// canvases (`SharedStateCell<S>`).
public final class SharedStateCell<State>: @unchecked Sendable {
    public typealias MutateHook = (UInt64) -> Void

    /// Group id shared by every island rendering this cell.
    public let groupId: UInt64
    private let lock = NSLock()
    private var storage: State
    private var versionValue: UInt64 = 1
    private var onMutate: MutateHook?
    fileprivate let turnHooks: WindowTurnHooks<State>?
    fileprivate let turnScope: ((inout State, (inout State) -> Void) -> Void)?

    fileprivate init(primary: Runtime<State>) {
        groupId = IslandGroupAllocator.shared.allocate()
        storage = primary.state
        turnHooks = primary.turnHooks
        turnScope = primary.turnScope
    }

    public init(_ state: State) {
        self.groupId = IslandGroupAllocator.shared.allocate()
        self.storage = state
        turnHooks = nil
        turnScope = nil
    }

    /// The shared state value.
    public var state: State {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    /// Mutates the shared state in place under the cell lock. Does not bump the version.
    public func withState<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&storage)
    }

    /// Monotonic (wrapping, never `0`) mutation counter; starts at `1`.
    public var version: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return versionValue
    }

    /// Installs a host callback invoked whenever shared state mutates so sibling islands sharing
    /// this group invalidate and schedule redraws (`set_on_mutate`).
    public func setOnMutate(_ f: @escaping MutateHook) {
        lock.lock()
        onMutate = f
        lock.unlock()
    }

    /// Records a mutation of the state, increments the version counter, notifies the host, and
    /// returns the new version (`bump`).
    @discardableResult
    public func bump() -> UInt64 {
        lock.lock()
        let next = max(versionValue &+ 1, 1)
        versionValue = next
        let hook = onMutate
        lock.unlock()
        hook?(groupId)
        return next
    }
}

/// Inherited font and mirror defaults copied from a primary web app to its shared-state islands
/// (`SharedIslandDefaults`).
///
/// Swift registers app fonts process-wide (`HeadlessRunner.registerFonts`), so upstream's
/// `fonts` byte slices are not carried; `fontFamilies` records the primary's family list for the
/// host. `testIdAttribute`, `webAutomation`, and `keepAwake` are browser-host mirror options the
/// host applies to the island's DOM mirror (upstream `core.host.*`).
public struct SharedIslandDefaults: Sendable, Equatable {
    public var fontFamilies: [String]
    public var srgbBlend: Bool
    public var testIdAttribute: String?
    public var webAutomation: Bool
    public var keepAwake: Bool

    public init(
        fontFamilies: [String] = [],
        srgbBlend: Bool = true,
        testIdAttribute: String? = nil,
        webAutomation: Bool = false,
        keepAwake: Bool = false
    ) {
        self.fontFamilies = fontFamilies
        self.srgbBlend = srgbBlend
        self.testIdAttribute = testIdAttribute
        self.webAutomation = webAutomation
        self.keepAwake = keepAwake
    }
}

/// One web island's retained `Runtime<State>` coupled to a shared `SharedStateCell<State>`
/// (`SharedIslandRuntime<S>`).
///
/// Single-threaded like the browser reactor that drives it: call every method from the thread
/// that owns the island runtimes.
public final class SharedIslandRuntime<State> {
    /// This island's retained tree, layout, focus, scroll, and animation clock (upstream `core`).
    public let runtime: Runtime<State>
    /// The state cell shared with every sibling island of this group.
    public let state: SharedStateCell<State>
    public private(set) var seenVersion: UInt64
    private let shared: AppShared<State>?
    public let defaults: SharedIslandDefaults

    private init(runtime: Runtime<State>, state: SharedStateCell<State>, shared: AppShared<State>?, defaults: SharedIslandDefaults) {
        self.runtime = runtime
        self.state = state
        self.seenVersion = state.version
        if runtime.webRedraw == nil { runtime.webRedraw = WebRedrawFilter(key: nil) }
        self.shared = shared
        self.defaults = defaults
    }

    /// Converts a started primary `Runtime<State>` into a shared-state island host so sibling
    /// `WebIsland<State>` canvases can share the same state (`from_primary`).
    public static func fromPrimary(
        runtime: Runtime<State>,
        shared: AppShared<State>,
        defaults: SharedIslandDefaults
    ) -> SharedIslandRuntime<State> {
        SharedIslandRuntime(runtime: runtime, state: SharedStateCell(primary: runtime), shared: shared, defaults: defaults)
    }

    /// Returns the shared state handle and inherited defaults needed to build a sibling island
    /// later without borrowing `self` (`sibling_blueprint`).
    public func siblingBlueprint() -> (state: SharedStateCell<State>, defaults: SharedIslandDefaults) {
        (state, defaults)
    }

    /// Builds a sibling island runtime from a shared state handle and defaults (`new_sibling`).
    ///
    /// The sibling gets its own `Runtime` (independent retained tree, layout, focus, scroll, and
    /// animation clock) rendering `island.view`, with `island.onKey` / `island.onFocus`, the
    /// island's fit-height and transparency, motion that needs a cause, and `liveWake` as its
    /// `Live` waker. It owns no `poll` and no `AppShared` queue: those stay on the primary.
    public static func newSibling(
        state: SharedStateCell<State>,
        defaults: SharedIslandDefaults,
        island: WebIsland<State>,
        viewport: Vec2,
        env: Env,
        liveWake: Waker
    ) -> SharedIslandRuntime<State> {
        let rt = Runtime<State>(
            state: state.state,
            viewport: viewport,
            pixelScale: env.scale,
            systemDark: env.systemDark,
            onKey: island.onKeyHandler,
            view: island.view
        )
        rt.setWindowKey(island.canvasId)
        rt.webRedraw = WebRedrawFilter(key: island.webRedrawKey)
        rt.turnHooks = state.turnHooks
        rt.turnScope = state.turnScope
        rt.setTestIdAttribute(defaults.testIdAttribute)
        rt.webAutomation = defaults.webAutomation
        rt.motionNeedsCause = true
        rt.setLiveWaker(liveWake)
        rt.srgbBlend = defaults.srgbBlend
        rt.fitHeight = island.isFitContentHeight
        if island.isTransparent {
            rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        }
        rt.onFocus = island.onFocusHandler
        rt.onFocusExit = island.onFocusExitHandler
        rt.webPage.preserveHostFocus = island.preservesHostFocus
        return SharedIslandRuntime(runtime: rt, state: state, shared: nil, defaults: defaults)
    }

    /// Builds a sibling island runtime sharing this island's `SharedStateCell` with its own
    /// independent retained tree, layout, focus, scroll, and animation clock (`spawn_sibling`).
    public func spawnSibling(island: WebIsland<State>, viewport: Vec2, env: Env, liveWake: Waker) -> SharedIslandRuntime<State> {
        let (state, defaults) = siblingBlueprint()
        return Self.newSibling(state: state, defaults: defaults, island: island, viewport: viewport, env: env, liveWake: liveWake)
    }

    /// The shared-state group id (`state_group`).
    public var stateGroup: UInt64 { state.groupId }

    /// Installs the host's sibling-invalidation callback (`set_on_mutate`).
    public func setOnMutate(_ f: @escaping (UInt64) -> Void) {
        state.setOnMutate(f)
    }

    /// Runs `body` against this island's runtime with the shared state loaded, then publishes the
    /// state back and bumps the shared version when the body ran a mutable state callback that
    /// produced (or scheduled) a commit (`with_driver` + `SharedDriver::touched_mut`).
    ///
    /// Read-only view rebuilds never bump, so sibling rebuilds do not ping-pong invalidations.
    @discardableResult
    public func withDriver<R>(_ body: (Runtime<State>) throws -> R) rethrows -> R {
        let commitsBefore = runtime.viewCommitCount
        let dirtyBefore = runtime.hasPendingCommit
        let inputBefore = runtime.inputHandlerRuns
        let liveOnlyBefore = runtime.liveOnlyEvents &+ runtime.liveChecks
        runtime.state = state.state
        runtime.enterWindowTurn()

        // `SharedDriver::poll`: a poll only counts as a mutation when it reports a change.
        let originalPoll = runtime.poll
        let pollProbe = PollProbe()
        if let poll = originalPoll {
            runtime.poll = { s, clock, tx in
                pollProbe.calls &+= 1
                let changed = poll(&s, clock, &tx)
                if changed { pollProbe.changed = true }
                return changed
            }
        }
        defer {
            runtime.poll = originalPoll
            runtime.leaveWindowTurn()
            state.state = runtime.state
            let handlerRuns = runtime.inputHandlerRuns &- inputBefore
            // Every `Tx.liveOnly()` application bumps exactly one of these counters; a live-only
            // handler promises not to change what the view reads, so it never broadcasts.
            let liveOnlyRuns = (runtime.liveOnlyEvents &+ runtime.liveChecks) &- liveOnlyBefore
            let touchedMut = pollProbe.changed || handlerRuns > pollProbe.calls &+ liveOnlyRuns
            let stateChanged = touchedMut
                && (runtime.viewCommitCount > commitsBefore || (!dirtyBefore && runtime.hasPendingCommit))
            if stateChanged {
                seenVersion = state.bump()
            }
        }
        return try body(runtime)
    }

    /// Exposes this island's retained tree with the latest shared state for
    /// frame inspection. Reading never schedules a sibling redraw. The turn's
    /// original state is restored even when the inspector throws.
    public func withRuntimeTemporarily<R>(_ body: (Runtime<State>) throws -> R) rethrows -> R {
        runtime.state = state.state
        runtime.enterWindowTurn()
        defer {
            runtime.leaveWindowTurn()
            state.state = runtime.state
        }
        return try body(runtime)
    }

    /// Drains `AppHandle.update` / `updateIf` closures against the shared state. Bumps the shared
    /// version when any update reports a change. Returns `true` when any update ran
    /// (`drain_updates`).
    @discardableResult
    public func drainUpdates(at now: Double? = nil) -> Bool {
        drainUpdatesAndRequests(at: now).applied
    }

    /// `drainUpdates` that also returns the window/activation/quit requests drained alongside
    /// the updates (`AppShared.applyStateUpdates`), for a host that services them.
    public func drainUpdatesAndRequests(at now: Double? = nil) -> (applied: Bool, requests: AppDrainedRequests<State>?) {
        guard let shared else { return (false, nil) }
        runtime.state = state.state
        let before = runtime.webRedraw?.version
        let drained = shared.applyStateUpdates(to: runtime, at: now ?? runtime.currentTime)
        state.state = runtime.state
        let applied = !drained.orderedUpdates.isEmpty || drained.hotDidDrain
        if before != runtime.webRedraw?.version {
            seenVersion = state.bump()
        }
        return (applied, drained)
    }

    /// Synchronizes this island with mutations performed by sibling islands in the same group.
    /// Returns `true` when this island was invalidated and needs a redraw (`sync_from_shared`).
    @discardableResult
    public func syncFromShared() -> Bool {
        let cur = state.version
        if seenVersion == cur { return false }
        seenVersion = cur
        runtime.state = state.state
        let unchanged = runtime.webSharedUpdateUnchanged()
        state.state = runtime.state
        if unchanged { return false }
        runtime.markNeedsCommit()
        return true
    }

    /// Drains islands queued through `App.webIsland*` / `AppHandle.mountWebIsland` on the primary
    /// app (`take_queued_islands`). Siblings own no queue and return `[]`.
    public func takeQueuedIslands() -> [(island: WebIsland<State>, handle: IslandHandle)] {
        guard let shared else { return [] }
        return takeWebIslands(for: shared).map { ($0.island, $0.handle) }
    }
}

/// Mutable counters captured by the `withDriver` poll wrapper.
private final class PollProbe {
    var calls: UInt64 = 0
    var changed = false
}

/// Error raised by `IslandRegistry` for blank or duplicate canvas ids.
public struct WebIslandError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Registry tracking mounted web canvas ids, duplicate-canvas rejection, and whether the shared
/// browser event loop still has any live canvas keeping it alive (`IslandRegistry`).
public struct IslandRegistry: Sendable, Equatable {
    public private(set) var primaryCanvas: String?
    public private(set) var primaryAlive: Bool
    public let primaryInline: Bool
    private var islands: [(id: UInt64, canvasId: String)] = []

    public init(primaryCanvas: String? = nil, primaryAlive: Bool = false, primaryInline: Bool = false) {
        self.primaryCanvas = primaryCanvas
        self.primaryAlive = primaryAlive
        self.primaryInline = primaryInline
    }

    public static func == (lhs: IslandRegistry, rhs: IslandRegistry) -> Bool {
        lhs.primaryCanvas == rhs.primaryCanvas && lhs.primaryAlive == rhs.primaryAlive
            && lhs.primaryInline == rhs.primaryInline
            && lhs.islands.map(\.id) == rhs.islands.map(\.id)
            && lhs.islands.map(\.canvasId) == rhs.islands.map(\.canvasId)
    }

    /// Validates that `canvasId` is non-empty (`validate_canvas_id`).
    public static func validateCanvasId(_ canvasId: String) throws(WebIslandError) {
        if canvasId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw WebIslandError("web island canvas_id must not be empty")
        }
    }

    /// Whether `canvasId` is claimed by the live primary canvas or any registered island.
    public func hasCanvas(_ canvasId: String) -> Bool {
        (primaryAlive && primaryCanvas == canvasId) || islands.contains { $0.canvasId == canvasId }
    }

    /// Registers a new island on `canvasId`, rejecting blank or duplicate ids (`register`).
    public mutating func register(_ islandId: UInt64, canvasId: String) throws(WebIslandError) {
        try Self.validateCanvasId(canvasId)
        if hasCanvas(canvasId) {
            throw WebIslandError("canvas #\(canvasId) is already mounted by a Rune island")
        }
        islands.append((islandId, canvasId))
    }

    /// Unregisters an island on unmount, freeing its `canvasId` for future remounts.
    @discardableResult
    public mutating func unregister(_ islandId: UInt64) -> Bool {
        let before = islands.count
        islands.removeAll { $0.id == islandId }
        return islands.count != before
    }

    /// Marks the primary canvas retired (for example when its `AppHandle.quit` runs while
    /// independent sibling islands remain mounted).
    public mutating func retirePrimary() {
        primaryAlive = false
        primaryCanvas = nil
    }

    public var activeIslandCount: Int { islands.count }

    /// `true` once neither the primary canvas nor any island remains mounted.
    public var shouldExitLoop: Bool { !primaryAlive && islands.isEmpty }

    /// Decides whether an incoming `App.run()` call can attach as an inline island on the
    /// currently running event loop instead of returning `BUSY` (`can_attach_inline_app`).
    public func canAttachInlineApp(canvasId: String?, embedded: Bool, document: Bool) throws(WebIslandError) -> Bool {
        if !embedded || document { return false }
        if primaryAlive && !primaryInline { return false }
        guard let id = canvasId else { return false }
        try Self.validateCanvasId(id)
        if hasCanvas(id) {
            throw WebIslandError("canvas #\(id) is already mounted by a Rune island")
        }
        return true
    }
}
