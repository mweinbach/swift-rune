import Foundation
import Testing
@testable import Rune

/// Port of upstream `crates/rune/src/platform/web_math/islands_tests.rs` (40eb4ae5b,
/// multi-canvas web islands) plus the `WebIsland` / `IslandHandle` surface.
@Suite("Sync 3355 Mobile/Web Host Islands")
struct Sync3355MobileWebHostIslandsTests {
    struct CounterState {
        var count: Int32 = 0
        var pollTicks: Int32 = 0
        var liveMoves: Int32 = 0
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n: Int = 0
        var value: Int {
            get { lock.withLock { n } }
            set { lock.withLock { n = newValue } }
        }
        func increment() { lock.withLock { n += 1 } }
    }

    static func listView(_ s: CounterState, _ cx: inout Cx<CounterState>) -> El<CounterState> {
        col().key("list-root")
            .w(200)
            .h(80)
            .child(
                el().key("inc-btn")
                    .w(120)
                    .h(40)
                    .onClick { (state: inout CounterState) in
                        state.count += 1
                    }
                    .child(text("List: \(s.count)"))
            )
            .child(
                el().key("live-btn")
                    .w(120)
                    .h(40)
                    .onClick { (state: inout CounterState, tx: inout Tx) in
                        state.liveMoves += 1
                        tx.liveOnly()
                    }
                    .child(text("Live"))
            )
    }

    static func boardView(_ s: CounterState, _ cx: inout Cx<CounterState>) -> El<CounterState> {
        el().key("board-root")
            .w(300)
            .h(100)
            .child(text("Board: \(s.count)"))
    }

    struct Pair {
        let a: SharedIslandRuntime<CounterState>
        let b: SharedIslandRuntime<CounterState>
        let handle: AppHandle<CounterState>
        let notifies: Counter
    }

    static func makePair(poll: ((inout CounterState, Double, inout Tx) -> Bool)? = nil) -> Pair {
        let app = App<CounterState>("Islands", size: Vec2(200, 80), init: { CounterState() }, view: listView)
            .canvasId("list")
        let handle = app.handle()
        let rt = app.makeRuntime(viewport: Vec2(200, 80), pixelScale: 1, systemDark: false)
        rt.poll = poll
        let defaults = SharedIslandDefaults(
            fontFamilies: [],
            srgbBlend: false,
            testIdAttribute: nil,
            webAutomation: false,
            keepAwake: false
        )
        let primary = SharedIslandRuntime.fromPrimary(runtime: rt, shared: app.sharedHandle.shared, defaults: defaults)
        let notifies = Counter()
        primary.setOnMutate { _ in notifies.increment() }
        let islandSpec = WebIsland<CounterState>("board", view: boardView).size(Vec2(300, 100))
        let sibling = primary.spawnSibling(
            island: islandSpec,
            viewport: Vec2(300, 100),
            env: Env(systemDark: false, scale: 1),
            liveWake: Waker()
        )
        return Pair(a: primary, b: sibling, handle: handle, notifies: notifies)
    }

    @discardableResult
    static func frameIsland(_ island: SharedIslandRuntime<CounterState>, at t: Double) -> Bool {
        island.withDriver { rt in
            _ = rt.frame(at: t)
            return rt.hasPendingCommit
        }
    }

    @Test("shared_state_mutation_in_island_a_dirties_island_b_without_ping_pong")
    func sharedStateMutationInIslandADirtiesIslandBWithoutPingPong() {
        let p = Self.makePair()
        let (islandA, islandB, notifies) = (p.a, p.b, p.notifies)

        // Initial frames settle both islands.
        Self.frameIsland(islandA, at: 0.0)
        Self.frameIsland(islandB, at: 0.0)
        #expect(notifies.value == 0, "initial view builds must not report state mutations")
        #expect(!islandB.syncFromShared(), "sibling starts in sync")
        let bCommits0 = islandB.runtime.viewCommitCount

        // Click inc-btn in Island A -> mutates shared CounterState.
        islandA.withDriver { rt in
            rt.pointerMove(to: Vec2(20, 20), at: 0.1)
            rt.pointerDown(at: Vec2(20, 20), at: 0.1)
            rt.pointerUp(at: Vec2(20, 20), at: 0.1)
            _ = rt.frame(at: 0.116)
        }
        #expect(islandA.state.state.count == 1)
        #expect(notifies.value >= 1, "mutating shared state in island A must notify sibling group")

        // Island B sees the bumped version, invalidates, and commits once on its next frame.
        #expect(islandB.syncFromShared(), "island B must become dirty after island A mutates S")
        let notifiesBeforeBRebuild = notifies.value
        Self.frameIsland(islandB, at: 0.116)
        #expect(islandB.runtime.viewCommitCount == bCommits0 + 1, "island B commits once for the new shared state")
        #expect(islandB.runtime.state.count == 1, "island B renders the shared state")
        #expect(notifies.value == notifiesBeforeBRebuild, "island B view rebuild must NOT ping-pong back to island A")
        #expect(!islandA.syncFromShared(), "island A stays clean after island B rebuilds")
    }

    @Test("live_only_handler_in_island_a_does_not_dirty_island_b")
    func liveOnlyHandlerInIslandADoesNotDirtyIslandB() {
        let p = Self.makePair()
        let (islandA, islandB, notifies) = (p.a, p.b, p.notifies)
        Self.frameIsland(islandA, at: 0.0)
        Self.frameIsland(islandB, at: 0.0)
        notifies.value = 0

        // Click live-btn (y=55, inside second 40px child) which calls tx.liveOnly().
        islandA.withDriver { rt in
            rt.pointerMove(to: Vec2(20, 55), at: 0.1)
            rt.pointerDown(at: Vec2(20, 55), at: 0.1)
            rt.pointerUp(at: Vec2(20, 55), at: 0.1)
            _ = rt.frame(at: 0.116)
        }
        #expect(islandA.runtime.focusedPath != nil, "Swift's press focus still commits island A's own visuals")
        #expect(islandA.state.state.liveMoves == 1)
        #expect(notifies.value == 0, "live_only handler must not broadcast state invalidation")
        #expect(!islandB.syncFromShared(), "island B remains clean on live_only")
    }

    @Test("app_handle_update_and_update_if_fan_out_cleanly")
    func appHandleUpdateAndUpdateIfFanOutCleanly() {
        let p = Self.makePair()
        let (islandA, islandB, handle, notifies) = (p.a, p.b, p.handle, p.notifies)
        Self.frameIsland(islandA, at: 0.0)
        Self.frameIsland(islandB, at: 0.0)
        notifies.value = 0

        // update_if returning false does not dirty sibling.
        handle.updateIf { _, _ in false }
        #expect(islandA.drainUpdates())
        #expect(notifies.value == 0)
        #expect(!islandB.syncFromShared())

        // update returning true dirties sibling and advances shared state.
        handle.update { s, _ in s.count = 42 }
        #expect(islandA.drainUpdates())
        #expect(islandA.state.state.count == 42)
        #expect(notifies.value == 1)
        #expect(islandB.syncFromShared())

        // Nothing queued: drain is a no-op, and siblings never drain the primary's queue.
        #expect(!islandA.drainUpdates())
        handle.update { s, _ in s.count = 43 }
        #expect(!islandB.drainUpdates())
        #expect(islandA.drainUpdates())
        #expect(islandA.state.state.count == 43)
    }

    @Test("poll_mutation_dirties_sibling_while_idle_poll_does_not")
    func pollMutationDirtiesSiblingWhileIdlePollDoesNot() {
        let pollFn: (inout CounterState, Double, inout Tx) -> Bool = { s, _, _ in
            s.pollTicks += 1
            if s.pollTicks == 2 {
                s.count = 7
                return true
            }
            return false
        }
        let p = Self.makePair(poll: pollFn)
        let (islandA, islandB, notifies) = (p.a, p.b, p.notifies)
        // Frame 1: pollTicks=1 returns false.
        Self.frameIsland(islandA, at: 0.0)
        Self.frameIsland(islandB, at: 0.0)
        #expect(islandA.state.state.pollTicks == 1)
        #expect(notifies.value == 0)
        #expect(!islandB.syncFromShared())

        // Frame 2: pollTicks=2 returns true -> mutates S and notifies sibling.
        Self.frameIsland(islandA, at: 0.016)
        #expect(islandA.state.state.count == 7)
        #expect(notifies.value == 1)
        #expect(islandB.syncFromShared())
        // The poll wrapper is removed once the driver scope ends.
        #expect(islandA.runtime.poll != nil)
    }

    @Test("app_handle_mount_web_island_queues_and_island_handle_unmount_flags_idempotently")
    func appHandleMountWebIslandQueuesAndIslandHandleUnmountFlagsIdempotently() {
        let p = Self.makePair()
        let islandA = p.a
        let islandHandle = p.handle.mountWebIsland(
            WebIsland<CounterState>("summary", view: Self.boardView).fitContentHeight().transparent(true)
        )
        #expect(islandHandle.canvasId == "summary")
        let queued = islandA.takeQueuedIslands()
        #expect(queued.count == 1)
        #expect(queued[0].island.canvasId == "summary")
        #expect(queued[0].island.isFitContentHeight)
        #expect(queued[0].island.isTransparent)
        #expect(islandA.takeQueuedIslands().isEmpty, "queue drains once")

        // Simulate live mount + redraw request + clean idempotent unmount.
        let woken = Counter()
        queued[0].handle.inner.connect { woken.increment() }
        queued[0].handle.inner.markMounted(true)
        #expect(islandHandle.isMounted)

        islandHandle.requestRedraw()
        #expect(queued[0].handle.inner.takeRedrawRequested())
        #expect(woken.value == 1)

        islandHandle.unmount()
        #expect(!islandHandle.isMounted)
        #expect(queued[0].handle.inner.unmountRequested)
        #expect(woken.value == 2)

        // Second unmount and post-unmount redraw are no-ops.
        islandHandle.unmount()
        islandHandle.requestRedraw()
        #expect(woken.value == 2)
    }

    @Test("island_registry_guards_duplicates_frees_on_unmount_and_exits_when_last_leaves")
    func islandRegistryGuardsDuplicatesFreesOnUnmountAndExitsWhenLastLeaves() throws {
        var reg = IslandRegistry(primaryCanvas: "list", primaryAlive: true, primaryInline: true)
        #expect(throws: WebIslandError("web island canvas_id must not be empty"), "empty canvas_id rejected") {
            try reg.register(1, canvasId: "")
        }
        #expect(throws: WebIslandError("canvas #list is already mounted by a Rune island"), "duplicate of primary canvas rejected") {
            try reg.register(1, canvasId: "list")
        }
        try reg.register(1, canvasId: "board")
        #expect(throws: WebIslandError("canvas #board is already mounted by a Rune island"), "duplicate of sibling island rejected") {
            try reg.register(2, canvasId: "board")
        }
        #expect(try reg.canAttachInlineApp(canvasId: "chart", embedded: true, document: false))
        #expect(throws: WebIslandError.self) {
            try reg.canAttachInlineApp(canvasId: "board", embedded: true, document: false)
        }
        #expect(try !reg.canAttachInlineApp(canvasId: "chart", embedded: false, document: false), "full-viewport app does not attach as island")
        #expect(try !reg.canAttachInlineApp(canvasId: "chart", embedded: true, document: true), "web_document does not attach as island")

        // Retiring primary leaves island 1 alive; loop must not exit yet.
        reg.retirePrimary()
        #expect(!reg.shouldExitLoop)
        #expect(!reg.hasCanvas("list"), "retired primary canvas_id freed for remount")

        // Unmounting island 1 frees its canvas_id and lets the loop exit.
        let removed = reg.unregister(1)
        #expect(removed)
        #expect(!reg.hasCanvas("board"))
        #expect(reg.shouldExitLoop)

        // Remounting onto the previously unmounted canvas_id succeeds cleanly.
        try reg.register(3, canvasId: "board")
        #expect(!reg.shouldExitLoop)
    }

    @Test("App.webIsland queues startup islands with distinct handles; group/version invariants")
    func appWebIslandQueuesAndCellVersionInvariants() {
        var app = App<CounterState>("Islands", size: Vec2(200, 80), init: { CounterState() }, view: Self.listView)
        let h1 = app.webIsland("chart", view: Self.boardView)
        let h2 = app.webIslandWith(WebIsland<CounterState>("summary", view: Self.boardView).size(Vec2(320, 90)))
        #expect(h1 != h2)
        #expect(h1.canvasId == "chart")
        #expect(!h1.isMounted, "not mounted until a host mounts it")
        let queued = app.takeWebIslands()
        #expect(queued.map(\.island.canvasId) == ["chart", "summary"])
        #expect(queued[1].island.fallbackSize == Vec2(320, 90))
        #expect(queued[0].island.fallbackSize == Vec2(640, 480))
        #expect(queued[0].handle == h1)
        #expect(app.takeWebIslands().isEmpty)

        // Unmount before mount is safe and connect() delivers the pending wake.
        let woken = Counter()
        h1.unmount()
        h1.inner.connect { woken.increment() }
        #expect(woken.value == 1)

        let c1 = SharedStateCell(CounterState())
        let c2 = SharedStateCell(CounterState())
        #expect(c1.groupId != c2.groupId)
        #expect(c1.version == 1)
        #expect(c1.bump() == 2)
        #expect(c1.version == 2)
    }
}
