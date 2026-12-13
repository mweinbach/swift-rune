import Foundation
import RuneMotion

// MARK: - PlaygroundHost Parity Builders

extension PlaygroundHost {
    /// Registers an isolated `Story<P>` with its own state type `P` (`Playground::story`).
    @discardableResult
    public func story<P>(_ story: Story<P>) -> Self {
        precondition(story.isCompatible(with: State.self), "derives from another app state")
        let erased = TypedPlaygroundOwnStory<P, State>(story)
        liveSpec.orderedPages.append(
            PlaygroundPageItem(
                path: story.path,
                kind: .own(erased),
                stageLayout: story.stageLayout,
                stageFrame: story.stageFrame,
                isOverlay: erased.isOverlay
            )
        )
        let copy = PlaygroundStory<State>(
            path: story.path,
            triggers: story.triggers.map { t in
                PlaygroundTrigger<State>(key: t.key, label: t.label) { _, _ in }
            },
            variants: story.variants.map { v in
                PlaygroundVariant<State>(name: v.name) { _ in }
            },
            stageConfig: PlaygroundStageConfig(
                size: story.stageFrame,
                centered: (story.stageLayout ?? .center) != .fill
            ),
            view: { _, _, _ in el() }
        )
        _ = self.story(copy)
        return self
    }

    /// The scene equivalent of a story trigger. The labeled trigger overload also
    /// remains available to actions that only need the transaction.
    @discardableResult
    public func trigger(_ scene: String, _ key: Character, _ label: String, _ action: @escaping Step) -> Self {
        triggerPlay(scene, key: key, label: label, play: action)
    }

    /// Adds a choreography trigger (`Play<State>`) onto a scene or page (`Playground::trigger`).
    @discardableResult
    public func triggerPlay(
        _ scene: String,
        key: Character,
        label: String,
        play action: @escaping (inout State, inout Play<State>) -> Void
    ) -> Self {
        liveSpec.sceneTriggers.append((scene, playgroundTriggerKey(key, label: label), label, action))
        return self
    }

    /// Adds a `Tx`-only trigger onto a scene or page (`Playground::trigger_tx`).
    @discardableResult
    public func triggerTx(
        _ scene: String,
        key: Character,
        label: String,
        action: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        triggerPlay(scene, key: key, label: label) { state, play in
            action(&state, &play.tx)
        }
    }

    /// Attaches a side inspector receiving `(stageState, appState, cx)` onto a scene (`Playground::side_real`).
    @discardableResult
    public func sideReal(
        _ scene: String,
        view: @escaping (State, State, inout Cx<State>) -> El<State>
    ) -> Self {
        liveSpec.sceneSides.append((scene, .real(view)))
        return self
    }

    /// Attaches a keyboard-controlled side view onto a scene (`Playground::side_keys`).
    @discardableResult
    public func sideKeys(
        _ scene: String,
        onKey: @escaping (inout State, KeyEvent, inout Tx) -> Bool,
        view: @escaping (State, Bool, inout Cx<State>) -> El<State>
    ) -> Self {
        liveSpec.sceneSides.append((scene, .keys(onKey: onKey, view: view)))
        return self
    }

    @discardableResult
    public func sideKeys(
        _ scene: String,
        view: @escaping (State, Bool, inout Cx<State>) -> El<State>,
        key: @escaping (inout State, KeyEvent, inout Tx) -> Bool
    ) -> Self {
        sideKeys(scene, onKey: key, view: view)
    }

    /// Configures a scene's stage layout and optional fixed size (`Playground::stage`).
    @discardableResult
    public func stage(
        _ scene: String,
        _ layout: PlaygroundStageLayout,
        _ frame: Vec2? = nil
    ) -> Self {
        liveSpec.sceneStages.append((scene, layout, frame))
        return self
    }

    /// Adds a named variant with a `Tx` parameter onto a scene (`Playground::variant`).
    @discardableResult
    public func variant(
        _ scene: String,
        name: String,
        applyTx: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        liveSpec.sceneVariants.append((scene, name, applyTx))
        return self
    }

    /// Sets viewport size presets in the footer size menu (`Playground::sizes`).
    @discardableResult
    public func sizes(_ newSizes: [(String, Vec2)]) -> Self {
        liveSpec.hasCustomSizes = true
        return viewportPresets(newSizes.map { ViewportPreset(name: $0.0, size: $0.1) })
    }

    /// Persists folded group names (`Playground::folds`).
    @discardableResult
    public func folds(
        load: @escaping () -> [String],
        save: @escaping ([String]) -> Void
    ) -> Self {
        liveSpec.loadFoldsHook = load
        liveSpec.saveFoldsHook = save
        return self
    }

    /// Persists sidebar & side column widths (`Playground::widths`).
    @discardableResult
    public func widths(
        load: @escaping () -> (Float, Float)?,
        save: @escaping (Float, Float) -> Void
    ) -> Self {
        liveSpec.loadWidthsHook = load
        liveSpec.saveWidthsHook = save
        return self
    }

    /// Polls stage state with `Play<State>` choreography when a scene is active (`Playground::poll`).
    @discardableResult
    public func poll(
        _ hook: @escaping (inout State, Double, inout Play<State>) -> Bool
    ) -> Self {
        liveSpec.pollStageHook = hook
        return self
    }

    /// Polls stage state with `(state, play)` when a scene is active (`Playground::poll`).
    @discardableResult
    public func poll(
        _ hook: @escaping (inout State, inout Play<State>) -> Bool
    ) -> Self {
        liveSpec.pollStageHook = { state, _, play in hook(&state, &play) }
        return self
    }

    /// Controls whether the View menu includes the Playground toggle item (`Playground::shortcut_menu`).
    @discardableResult
    public func shortcutMenu(_ enabled: Bool) -> Self {
        liveSpec.shortcutMenuEnabled = enabled
        return self
    }

    /// Preserves stage edits back into app state when keeping/closing a scene (`Playground::keep`).
    @discardableResult
    public func keepScene(_ enabled: Bool = true) -> Self {
        liveSpec.keepsScene = enabled
        return self
    }
}

// MARK: - Attachment (`playground.rs::attach`)

public enum PlaygroundAttach {
    /// Attaches `PlaygroundLive<State>` onto `runtime` if permitted by environment & `host.isEnabled`.
    @discardableResult
    public static func attach<State>(
        runtime: Runtime<State>,
        host: PlaygroundHost<State>?,
        scenes: [String: (inout State, inout Tx) -> Void],
        sceneOrder: [String] = [],
        makeState: @escaping () -> State,
        appId: String? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment,
        open: String? = nil,
        openRequested: Bool = false,
        variant: String? = nil,
        stageSize: Vec2? = nil,
        windowed: Bool = false,
        forceAttach: Bool = false
    ) throws -> PlaygroundLive<State>? {
        try attach(
            runtime: runtime, host: host, registry: SceneRegistry(scenes, order: sceneOrder),
            makeState: makeState,
            appId: appId, env: env, open: open, openRequested: openRequested, variant: variant,
            stageSize: stageSize, windowed: windowed, forceAttach: forceAttach, queueLaunch: false
        )
    }

    /// Desktop and CLI launchers queue the opening. Direct Swift callers keep their
    /// eager attachment so the stage is immediately available for inspection.
    @discardableResult
    static func attach<State>(
        runtime: Runtime<State>,
        host: PlaygroundHost<State>?,
        registry: SceneRegistry<State>,
        makeState: @escaping () -> State,
        appId: String? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment,
        open: String? = nil,
        openRequested: Bool = false,
        variant: String? = nil,
        stageSize: Vec2? = nil,
        windowed: Bool = false,
        forceAttach: Bool = false,
        queueLaunch: Bool = false
    ) throws -> PlaygroundLive<State>? {
        // An explicitly sized stage is meaningful only for an enabled gallery.
        // Keep the window's original size when a release build disabled it.
        if stageSize != nil && host?.isEnabled != true { return nil }
        if let host, !host.isEnabled { return nil }
        if host == nil && registry.isEmpty && !openRequested && open == nil {
            return nil
        }
        if !forceAttach && !openRequested && open == nil && (!windowed || PlaygroundEnv.hiddenByEnv(env)) {
            return nil
        }

        let live = makeLive(host: host, registry: registry, makeState: makeState, poll: runtime.poll)
        return try install(live, runtime: runtime, appId: appId, env: env, open: open, openRequested: openRequested,
                           variant: variant, stageSize: stageSize, windowed: windowed, forceAttach: forceAttach,
                           queueLaunch: queueLaunch)
    }

    static func makeLive<State>(
        host: PlaygroundHost<State>?,
        registry: SceneRegistry<State>,
        makeState: @escaping () -> State,
        poll: ((inout State, Double, inout Tx) -> Bool)? = nil
    ) -> PlaygroundLive<State> {
        let orderedNames = registry.names
        let sceneItems: [PlaygroundSceneItem<State>] = orderedNames.compactMap { name in
            guard let apply = registry[name] else { return nil }
            return PlaygroundSceneItem(name: name, apply: apply)
        }

        var pageItems: [PlaygroundPageItem<State>] = []
        if let host {
            var seenPaths: Set<TextUTF8Key> = []
            for p in host.liveSpec.orderedPages {
                if case .legacy = p.kind,
                   let updated = host.stories.first(where: { TextUTF8Key.equalBytes($0.path, p.path) }) {
                    let layout: PlaygroundStageLayout? = (updated.stageConfig.size != nil || !updated.stageConfig.centered)
                        ? (updated.stageConfig.centered ? .center : .fill)
                        : nil
                    pageItems.append(
                        PlaygroundPageItem(
                            path: updated.path,
                            kind: .legacy(updated),
                            stageLayout: layout,
                            stageFrame: updated.stageConfig.size,
                            isOverlay: p.isOverlay
                        )
                    )
                } else {
                    pageItems.append(p)
                }
                seenPaths.insert(TextUTF8Key(p.path))
            }
            for s in host.stories where !s.isScene && !seenPaths.contains(TextUTF8Key(s.path)) {
                let layout: PlaygroundStageLayout? = (s.stageConfig.size != nil || !s.stageConfig.centered)
                    ? (s.stageConfig.centered ? .center : .fill)
                    : nil
                pageItems.append(
                    PlaygroundPageItem(
                        path: s.path,
                        kind: .legacy(s),
                        stageLayout: layout,
                        stageFrame: s.stageConfig.size,
                        isOverlay: false
                    )
                )
            }
        }

        return PlaygroundLive<State>(
            makeState: makeState,
            scenes: sceneItems,
            pages: pageItems,
            host: host,
            appPoll: poll
        )
    }

    private static func install<State>(
        _ live: PlaygroundLive<State>, runtime: Runtime<State>, appId: String?, env: [String: String],
        open: String?, openRequested: Bool, variant: String?, stageSize: Vec2?, windowed: Bool,
        forceAttach: Bool, queueLaunch: Bool
    ) throws -> PlaygroundLive<State> {
        live.appTimeScale = runtime.cxSettings.viewTimeScale
        live.time.resetStory(live.appTimeScale)

        if windowed && !forceAttach && live.loadWidthsHook == nil && live.controls.saveWidthsHook == nil {
            let prefsId = appId ?? RuneAppIdentity.appId ?? "com.rune.app"
            live.loadWidthsHook = {
                let prefs = Prefs.open(appId: prefsId, environment: env)
                // Resetting one separator removes its preference. The other keeps its size.
                let sb: Float = prefs.get(PlaygroundConst.sidebarWidthPrefKey) ?? PlaygroundConst.sidebar
                let sd: Float = prefs.get(PlaygroundConst.sideWidthPrefKey) ?? PlaygroundConst.side
                return (sb, sd)
            }
            live.controls.saveWidthsHook = { sb, sd in
                let prefs = Prefs.open(appId: prefsId, environment: env)
                if abs(sb - PlaygroundConst.sidebar) < 0.5 {
                    try? prefs.remove(PlaygroundConst.sidebarWidthPrefKey)
                } else {
                    try? prefs.set(PlaygroundConst.sidebarWidthPrefKey, value: sb)
                }
                if abs(sd - PlaygroundConst.side) < 0.5 {
                    try? prefs.remove(PlaygroundConst.sideWidthPrefKey)
                } else {
                    try? prefs.set(PlaygroundConst.sideWidthPrefKey, value: sd)
                }
            }
        }

        live.shortcutMenu = windowed && live.shortcutMenu && {
            #if os(macOS)
            return true
            #else
            return false
            #endif
        }()

        // Validate before installation so a rejected link cannot displace an existing
        // playground or resize its window. Startup requests land on the host's first frame.
        let initial: PlaygroundRequest?
        if let name = open {
            _ = try live.checkStory(name, variant: variant)
            initial = .openAt(name, variant: variant)
        } else if openRequested, let variant {
            _ = try live.pickVariant(variant, for: live.selected)
            initial = .openAt(live.path(of: live.selected), variant: variant)
        } else {
            initial = openRequested ? .open : nil
        }
        if let stageSize, initial != nil {
            let size = live.windowSizeForStage(stageSize)
            guard stageSize.x.isFinite, stageSize.y.isFinite, stageSize.x > 0, stageSize.y > 0,
                  size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 else {
                throw ToolingError.invalidArgument("--stage must be finite and above zero")
            }
            runtime.setViewport(size, pixelScale: runtime.pixelScale)
        }
        runtime.playgroundLiveStorage = live
        if let initial {
            live.enqueue(initial)
            if !queueLaunch { runtime.settlePlayground() }
        }

        return live
    }
}

// MARK: - Runtime Bridge & Lifecycle (`crates/rune/src/runtime/playground.rs` + `playground/testing.rs`)

extension Runtime {
    internal var playgroundLive: PlaygroundLive<State>? {
        playgroundLiveStorage as? PlaygroundLive<State>
    }

    public static func isPlaygroundStageKey(_ key: String?) -> Bool {
        let prefix = "playground-stage-"
        guard let key, key.hasPrefix(prefix) else { return false }
        return UInt32(key.dropFirst(prefix.count)) != nil
    }

    internal func stageElement(in all: [ElementInfo], key: String) -> ElementInfo? {
        func onStage(_ index: Int) -> Bool { Self.isInsideStage(index: index, in: all) }
        if let i = all.indices.first(where: { i in
            let item = all[i]
            return !item.exiting && (matchesAuthoredKey(item.key, key) || TextUTF8Key.equalBytes(item.path, key))
                && onStage(i)
        }) { return all[i] }
        return findTraceElement(key, in: all, accepting: onStage)
    }

    private static func isInsideStage(index: Int, in all: [ElementInfo]) -> Bool {
        var cur: Int? = index
        while let idx = cur, idx >= 0, idx < all.count {
            if isPlaygroundStageKey(all[idx].key) {
                return true
            }
            cur = all[idx].parentIndex
        }
        return false
    }

    // MARK: - Root / Under Helpers

    internal func isNodeUnder(_ index: Int, predicate: (String) -> Bool) -> Bool {
        var cur: Int? = index
        while let idx = cur, idx >= 0, idx < flatNodes.count {
            if let k = flatNodes[idx].key, predicate(k) {
                return true
            }
            cur = flatNodes[idx].parentIndex
        }
        return false
    }

    internal func playgroundAppRootNodeIndex() -> Int {
        guard let live = playgroundLive else { return 0 }
        return min(max(0, live.appRootIndex), max(0, flatNodes.count - 1))
    }

    internal func findPlaygroundAppRoot() {
        guard let live = playgroundLive else { return }
        func isWrapper(_ key: String?) -> Bool {
            guard let k = key else { return false }
            return k == "playground-closed" || k == "playground-margin" || Self.isPlaygroundStageKey(k)
        }
        if let idx = flatNodes.firstIndex(where: { node in
            guard node.key != "playground-margin", let pIdx = node.parentIndex else { return false }
            return isWrapper(flatNodes[pIdx].key)
        }) {
            live.appRootIndex = idx
        } else {
            live.appRootIndex = 0
        }
    }

    // MARK: - Request Latching & Commit Application

    internal func latchPlaygroundRequests(from tx: inout Tx) {
        if let pgReqs = tx.runtimeActions.removeValue(forKey: "playgroundRequests") as? [PlaygroundTxRequest],
           !pgReqs.isEmpty {
            playgroundRequests.append(contentsOf: pgReqs)
            if let live = playgroundLive {
                var mapped: [PlaygroundRequest] = []
                mapped.reserveCapacity(pgReqs.count)
                for req in pgReqs {
                    switch req {
                    case .open:
                        mapped.append(.open)
                    case let .openAt(story, variant):
                        mapped.append(.openAt(story, variant: variant))
                    case .close:
                        mapped.append(.close)
                    case .replay:
                        mapped.append(.replay)
                    case .trigger(let ch):
                        let lower = playgroundLetter(ch)
                        mapped.append(lower == "r" ? .replay : .trigger(lower))
                    case .toggle:
                        mapped.append(.toggle)
                    case .keep:
                        mapped.append(.keep)
                    }
                }
                live.enqueue(mapped)
                forceInitialSettle = true
                dirtyCommit(at: currentTime)
            } else if let pg = playgroundHost, pg.isEnabled {
                for req in pgReqs {
                    switch req {
                    case .open:
                        pg.open()
                    case let .openAt(story, variant):
                        do {
                            try pg.openAt(story: story, variant: variant)
                            if let fresh = pg.freshTransform {
                                state = fresh(state)
                            }
                            if let v = pg.currentVariant {
                                v.apply(&turnState)
                            }
                            dirtyCommit(at: currentTime)
                        } catch {
                            pg.open()
                        }
                    case .close:
                        pg.close()
                    case .replay:
                        var followTx = Tx()
                        pg.replay(on: &turnState, tx: &followTx)
                        applyTx(followTx, at: currentTime)
                    case .trigger(let ch):
                        var followTx = Tx()
                        if pg.fireTrigger(ch, on: &turnState, tx: &followTx) {
                            applyTx(followTx, at: currentTime)
                        }
                    case .toggle:
                        if pg.isOpen { pg.close() } else { pg.open() }
                    case .keep:
                        pg.close()
                    }
                }
            }
        }

        if let internalReqs = tx.runtimeActions.removeValue(forKey: "playgroundInternalRequests") as? [PlaygroundRequest],
           !internalReqs.isEmpty,
           let live = playgroundLive {
            live.enqueue(internalReqs)
            forceInitialSettle = true
            dirtyCommit(at: currentTime)
        }
    }

    public func windowSizeForStage(_ stage: Vec2) -> Vec2? {
        playgroundLive?.windowSizeForStage(stage)
    }

    /// Window-local CLI configuration shared by AppKit and the virtual desktop.
    /// The desktop backdrop has its own size, separate from this member's viewport.
    internal func startToolingWindow(_ spec: AppWindowSpec<State>, args: ToolingArgs, windowed: Bool) throws {
        let app = spec.appSpec
        if let scene = args.sceneName {
            guard let apply = app.sceneRegistry[scene] else {
                throw ToolingError.invalidArgument("no scene \(scene.debugDescription)")
            }
            let ((), setup, windows) = withSceneSetupWindows {
                withSceneClock(SceneClock(now: 0, dt: 0)) { update(at: 0, apply) }
            }
            mergeSceneSetup(setup)
            mergeSceneWindows(windows, owner: spec.appShared)
        }
        if let size = args.viewportOverride { setViewport(size, pixelScale: pixelScale) }
        if let dark = args.darkOverride { setSystemDark(dark) }
        if let smoothing = args.fontSmoothing { fontSmoothing = smoothing }
        textDisplayPolicy = args.applyingTextDisplayOverrides(to: spec.textDisplayPolicy)
        args.initialPreferences.apply(to: self)
        let ((), setup, windows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0, dt: 0)) {
                let setupWake = windowed ? spec.appShared?.setupWaker(waker) : nil
                runInitialSetup(app.setupState, then: app.setup, waker: setupWake ?? waker)
            }
        }
        mergeSceneSetup(setup)
        mergeSceneWindows(windows, owner: spec.appShared)
        try attachWindowPlayground(spec, args: args, windowed: windowed)
    }

    internal func attachWindowPlayground(_ spec: AppWindowSpec<State>, args: ToolingArgs, windowed: Bool) throws {
        guard windowed || args.hasPlayground else { return }
        let app = spec.appSpec
        let host = spec.desktopBuilder?.playgroundHost
        if args.hasPlayground && host == nil && app.scenes.isEmpty { throw ToolingError.playgroundNotConfigured }
        playgroundHost = host
        try PlaygroundAttach.attach(runtime: self, host: host, registry: app.sceneRegistry,
            makeState: app.makePlaygroundState, appId: RuneAppIdentity.appId ?? app.title, open: args.playgroundName,
            openRequested: args.hasPlayground, variant: args.playgroundVariant, stageSize: args.stageSize,
            windowed: windowed, queueLaunch: true)
    }

    internal func preparePlanShot(_ story: String, variant: String?, at now: Double) throws {
        guard let live = playgroundLive else {
            throw ToolingError.invalidArgument("--plan requires an enabled App.playground")
        }
        _ = try live.checkStory(story, variant: variant)
        let wasOpen = live.isOpen
        if focusedPath != nil { setFocus(path: nil, keyboard: false, at: now) }
        finishPressingForStage(at: now)
        cancelPopups()
        cancelFileDialogs(at: now)
        cancelShares(at: now)
        cancelUserPresence()
        if wasOpen {
            cxSettings.setTimeScale(live.appTimeScale, at: now)
            live.time.resetStory(live.appTimeScale)
        }
        try live.resetForPlanShot(story, variant: variant)
        needsCommit = true
        commitWhyPending |= CommitWhy.dirty
    }

    internal func applyPlaygroundIfNeeded(at now: Double) {
        guard let live = playgroundLive else { return }
        syncPlaygroundRegion()
        guard live.hasPending else { return }

        let swaps = live.pendingSwapsStage
        let focusedUnderSide: Bool = {
            guard let fp = focusedPath, let fIdx = nodeByPath[fp] else { return false }
            return isNodeUnder(fIdx) { $0 == "playground-side" }
        }()
        let keepSideFocus = live.pendingReplaysOnly && focusedUnderSide
        let wasOpen = live.isOpen
        if swaps { finishPressingForStage(at: now) }
        // Finish the departing editor against the old state before keep or replay.
        if swaps && !keepSideFocus && focusedPath != nil {
            setFocus(path: nil, keyboard: false, at: now)
        }

        let transaction = makeTx(at: now)
        let (applied, tx) = live.applyPending(at: now, appState: &turnState, transaction: transaction)
        guard applied else { return }

        clearMemo()
        if swaps {
            leavePlaygroundStage(wasOpen: wasOpen, at: now)
        }
        // The first poll of newly staged state runs on the next frame.
        if live.polls || (live.isOpen && live.time.pendingSteps > 0) {
            nextWakeDeadline = now
        }
        // playground.rs:53: applying the playground's pending change marks the state dirty.
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: true, why: CommitWhy.dirty)
        needsCommit = true
        commitWhyPending |= CommitWhy.dirty
        if live.swapsResetSettle(swaps) {
            forceInitialSettle = true
        }
        // `runtime/playground.rs` (`da870c76f`): the story's `sceneHover`/`sceneFocus` apply after layout.
        if let setup = live.pendingSceneSetup {
            live.pendingSceneSetup = nil
            mergeSceneSetup(setup)
        }
    }

    private func leavePlaygroundStage(wasOpen: Bool, at now: Double) {
        guard let live = playgroundLive else { return }
        live.restingPolledAt = nil
        live.pendingRestingKeys.removeAll()
        if wasOpen {
            cxSettings.setTimeScale(live.appTimeScale, at: now)
        } else {
            live.appTimeScale = cxSettings.viewTimeScale
        }
        live.time.resetStory(live.appTimeScale)
        for id in exitingSnapshots.keys where scene.isExiting(id) { scene.unmount(id) }
        discardStageInput(at: now)
    }

    /// A story switch and a caught handler panic both retire the current input owners.
    /// Release their holds without invoking callbacks against a different tree.
    internal func discardStageInput(at now: Double) {
        clearPointerForStage()
        dragOutSessions.removeAll()
        activeDragOut = nil
        _ = inputMachines.dragEndSink.drain()
        pendingDragOutStart = nil
        armedDragOut = nil
        activeDrag = nil
        dragClaimPress = DragClaimPress()
        dragEdge.stop()
        appDragState.clearForStage()
        selectionState.coordinator.phase.endDrag()
        selectionState.isDraggingSelection = false
        selectionState.suppressedClickOnRelease = false
        selectionState.armedForDrift = nil
        selectionState.edgeScroll.stop()
        selectionState.clearClicks()
        slice2State.autoscroll.cancel()

        endKitPressRepeat()
        clearTitlebarPress()
        pressActivations.cancel()
        pressedPath = nil
        pressedKey = nil
        pressedLink = nil
        pressedButton = .primary
        pressedPointerInside = false
        pressedByTouch = false
        pressedTint = nil
        primaryPointerHeld = false
        secondaryPointerHeld = false
        sync2921.activePressPointForTx = nil
        inputMachines.pressedWindowPoint = nil
        inputMachines.pressedClickSlop = nil
        inputMachines.pressedStillInside = true
        inputMachines.pressedLeft = false
        inputMachines.pressedTouch = false
        inputMachines.secondaryCapture = .up
        inputMachines.controlClick = .ordinary
        inputMachines.pressClicks.clear()
        inputMachines.firstDoubleClick = nil
        inputMachines.currentDoubleClickPair = nil

        activeHoverAlone = nil
        hoveredPath = nil
        hoveredKey = nil
        hoveredLink = nil
        hoveredCallbackPaths.removeAll(keepingCapacity: true)
        pendingPaintHovers.removeAll(keepingCapacity: true)
        hoverWithinPaths.removeAll(keepingCapacity: true)
        hoverDelays.clear()
        sync2921.pendingLinkHovers.removeAll(keepingCapacity: true)
        sync2921.linkHover = nil

        // The OS drag still exists. Only its targets and feedback belong to this view.
        activeDropHoverEnd = nil
        dropHoverPath = nil
        dropHoverKey = nil
        dropHoverAccepted = false
        pendingDropMovePoint = nil
        lastEmittedDropMovePoint = nil
        sync2921.activeDropHoverWithinPaths.removeAll(keepingCapacity: true)
        sync2921.activeDropOperation = nil
        fileDragSession.feedback = nil
        fileDragSession.hoverOperationOverride = nil
        fileDragSession.hoverDescriptionOverride = nil

        _ = releasePointerLock(at: now)
        gestureOwners.cancel()
        gestureBridge = GestureBridge()
        sync2921.activeEdgeDrag = nil
        sync2921.activeTouches.removeAll(keepingCapacity: true)
        sync2921.touchMultiPhase = .idle
        finishTouchKeyboardDismiss(cancelled: true)
        slice2State.touchFinger = nil
        slice2State.touchScroll = nil
        touchQueueEpoch &+= 1
        pendingTouches.removeAll(keepingCapacity: true)
        heldContacts.removeAll(keepingCapacity: true)
        touchCaptures.removeAll(keepingCapacity: true)
        longPress = LongPressState()
    }

    internal func buildPlaygroundViewIfAttached(cx: inout Cx<State>) -> El<State> {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        if panicRecovery.enabled, let fallback = panicFallbackRoot(cx: &cx) { return fallback }
        guard let live = playgroundLive else {
            return view(state, &cx)
        }
        return live.buildView(appState: state, appView: view, cx: &cx)
    }

    internal func reconcilePlaygroundAfterCommit(at now: Double) {
        guard playgroundLive != nil else { return }
        findPlaygroundAppRoot()
        syncPlaygroundSideFocus()
        syncPlaygroundRegion()
    }

    // MARK: - Poll & Choreographed Key Presses (`stage.rs`, `runtime/frame.rs`, `#1537`)

    /// Polls the open playground story during a resting window timer wake (`#1537`), running due
    /// `Play.after` steps and staging any `Play.press` keys for the frame it asks for.
    /// Returns `true` when the story changed state, queued pressed keys, or requested frame work.
    @discardableResult
    public func pollPlaygroundRestingWake(at now: Double) -> Bool {
        guard let live = playgroundLive, live.polls else { return false }
        var tx = makeTx(at: now)
        let (changed, wakeAfter) = live.pollStage(at: now, appState: &turnState, tx: &tx)
        if let wakeAfter {
            let due = now + wakeAfter
            if nextWakeDeadline == nil || due < nextWakeDeadline! {
                nextWakeDeadline = due
            }
            pendingUpdateWakes.append((scheduledAt: now, delay: wakeAfter))
        }
        let keys = live.takePressed()
        let asksFrame = changed
            || !keys.isEmpty
            || tx.isForceCommitRequested
            || tx.settleRequested
            || tx.requestUrgentFrameRequested
            || tx.requestPollRequested
            || (tx.blurFocusRequested && focusedPath != nil)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: changed, why: changed ? CommitWhy.poll : 0)
        if changed {
            framePollChanged()
        }
        if asksFrame {
            live.restingPolledAt = now
            if !keys.isEmpty {
                live.pendingRestingKeys.append(contentsOf: keys)
                needsCommit = true
                commitWhyPending |= CommitWhy.input
            }
        }
        return asksFrame
    }

    internal func pollPlaygroundIfNeeded(at now: Double) {
        guard let live = playgroundLive else { return }
        if live.restingPolledAt != nil {
            live.restingPolledAt = nil
            if !live.pendingRestingKeys.isEmpty {
                let keys = live.pendingRestingKeys
                live.pendingRestingKeys.removeAll()
                commitPolledChangeApart(at: now, routed: true)
                for ev in keys {
                    _ = routePlaygroundStageKey(ev, at: now)
                    live.played += 1
                }
            }
            return
        }
        guard live.polls else { return }
        commitInputApartFromFramePoll(at: now, polls: true)
        var tx = makeTx(at: now)
        let (changed, wakeAfter) = live.pollStage(at: now, appState: &turnState, tx: &tx)
        if let wakeAfter {
            let due = now + wakeAfter
            if nextWakeDeadline == nil || due < nextWakeDeadline! {
                nextWakeDeadline = due
            }
        }
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: changed, why: changed ? CommitWhy.poll : 0)
        // The playground's poll is a frame poll too (frame.rs:542, `why |= CommitWhy::POLL`).
        if changed { framePollChanged() }

        let keys = live.takePressed()
        if !keys.isEmpty { commitPolledChangeApart(at: now, routed: true) }
        for ev in keys {
            _ = routePlaygroundStageKey(ev, at: now)
            live.played += 1
        }
    }

    @discardableResult
    internal func routePlaygroundStageKey(_ event: KeyEvent, at now: Double) -> Bool {
        guard let live = playgroundLive, live.isOpen else {
            return keyDown(event, isRepeat: false, at: now)
        }
        let savedRegion = live.region
        let savedPath = focusedPath
        let savedKey = focusedKey
        let savedLink = focusedLinkIndex
        let savedVisible = focusVisible
        let savedEntry = inputMachines.focusMachine.entry
        let savedBlurred = blurredFocusPath
        let savedHandoff = focusHandoff
        let savedHighlight = hoveredHighlightActive
        let focusOutsideStage: Bool = {
            guard let fp = focusedPath, let fIdx = nodeByPath[fp] else { return false }
            return !isNodeUnder(fIdx) { Self.isPlaygroundStageKey($0) }
        }()
        if focusOutsideStage {
            live.parkingFocus = true
            focusedPath = nil
            live.parkingFocus = false
            focusedKey = nil
            focusedLinkIndex = nil
            focusVisible = false
            hoveredHighlightActive = false
            inputMachines.focusMachine.entry = .other
            blurredFocusPath = savedPath
            focusHandoff = false
        }
        _ = live.moved(.hold(.stage))
        live.pressing = true
        let took = keyDown(event, isRepeat: false, at: now)
        live.pressing = false

        // Only put back a parked path if nobody else took focus during delivery.
        let putBack = focusOutsideStage && focusedPath == nil
        if putBack {
            live.parkingFocus = true
            focusedPath = savedPath
            live.parkingFocus = false
            focusedKey = savedKey
            focusedLinkIndex = savedLink
            focusVisible = savedVisible
            hoveredHighlightActive = savedHighlight
            inputMachines.focusMachine.entry = savedEntry
            blurredFocusPath = savedBlurred
            focusHandoff = savedHandoff
        }
        _ = live.moved(.resume(savedRegion, back: putBack ? savedPath : nil))
        if putBack { syncPlaygroundSideFocus() }
        return took
    }

    // MARK: - Region Sync, Focus & Navigation (`nav.rs`, `region.rs`, `runtime/playground.rs`)

    /// Both pointer moves and a repaint under a stationary pointer can move the
    /// highlight to a menu-like row. Neither is a request to move the keyboard.
    private var playgroundFocusFollowsPointer: Bool {
        guard !focusVisible, let path = focusedPath else { return false }
        let machine = inputMachines.focusMachine
        return hoveredHighlightActive || (machine.hoveredHighlight && machine.highlightedPath == path)
    }

    internal func syncPlaygroundRegion() {
        guard let live = playgroundLive else { return }
        guard !live.sawFocus(focusedPath) else { return }
        let nextRegion: PlaygroundRegion?
        if !playgroundFocusFollowsPointer, let path = focusedPath, let i = nodeByPath[path] {
            nextRegion = live.regionAt(
                focusedKey: focusedKey,
                focusedUnderSide: isNodeUnder(i) { $0 == "playground-side" },
                focusedUnderStage: isNodeUnder(i) { Self.isPlaygroundStageKey($0) }
            ) ?? .list
        } else {
            nextRegion = nil
        }
        if live.moved(.focus(focus: focusedPath, region: nextRegion)) {
            needsCommit = true
            commitWhyPending |= CommitWhy.dirty
        }
    }

    /// A link can give its column the keyboard while leaving focus on a side slot.
    /// That focused slot still gets the first chance to handle keys.
    private var playgroundSideSlotHasFocus: Bool {
        guard !playgroundFocusFollowsPointer, let path = focusedPath, let i = nodeByPath[path] else { return false }
        return flatNodes[i].key?.hasPrefix("playground-slot-") == true
    }

    internal func syncPlaygroundSideFocus() {
        guard let live = playgroundLive else { return }
        if live.moved(.slot(playgroundSideSlotHasFocus)) {
            needsCommit = true
            commitWhyPending |= CommitWhy.dirty
        }
    }

    private func playgroundSidePaths() -> [String] {
        flatNodes.indices.compactMap { idx in
            // The Swift workbench lives in the column, but its toolbar is
            // outside the story's arrow-key cycle. Its buttons keep normal
            // pointer, accessibility and browser focus behavior.
            guard canFocusIndex(idx), isNodeUnder(idx, predicate: { $0 == "playground-side" }),
                  !isNodeUnder(idx, predicate: { $0 == "playground-workbench-bar" }) else {
                return nil
            }
            return flatNodes[idx].path
        }
    }

    private func toPlaygroundList(at now: Double) {
        guard let live = playgroundLive else { return }
        setFocus(path: nil, keyboard: true, at: now)
        syncPlaygroundSideFocus()
        _ = live.moved(.give(.list, seen: nil))
        dirtyCommit(at: now, why: CommitWhy.input)
    }

    @discardableResult
    internal func playgroundNav(_ event: KeyEvent, isRepeat: Bool, at now: Double) -> Bool {
        guard let live = playgroundLive else { return false }
        if live.hasPending {
            applyPlaygroundIfNeeded(at: now)
        }
        if live.pressing {
            return false
        }

        if live.isShortcut(event) {
            if !isRepeat {
                live.enqueue(.toggle)
                applyPlaygroundIfNeeded(at: now)
                dirtyCommit(at: now, why: CommitWhy.input)
            }
            return true
        }

        if live.typing(appState: state), playgroundAppKey(event, isRepeat: isRepeat, at: now) {
            return true
        }

        guard live.isOpen else { return false }
        syncPlaygroundRegion()

        if let fPath = focusedPath,
           focusedInputElement(at: fPath)?.handlers.editLens != nil {
            return filterKey(event, at: now)
        }

        if playgroundSideSlotHasFocus {
            if event.key == .escape || event.key == .tab {
                toPlaygroundList(at: now)
                return true
            }
            var tx = makeTx(at: now, mods: event.mods, isRepeat: isRepeat)
            if live.dispatchSideKey(event, tx: &tx) {
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: true)
                dirtyCommit(at: now, why: CommitWhy.input)
                return true
            }
        }

        switch live.nav(event, region: live.region) {
        case .pass:
            return false
        case .stay:
            return true
        case .filter:
            guard let path = flatNodes.first(where: { $0.key == PlaygroundConst.filterKey })?.path else { return false }
            setFocus(path: path, keyboard: true, at: now)
            _ = live.moved(.give(.list, seen: focusedPath))
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        case .intoSide:
            if let path = playgroundSidePaths().first { setFocus(path: path, keyboard: true, at: now) }
            _ = live.moved(.give(.side, seen: focusedPath))
            syncPlaygroundSideFocus()
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        case .intoStage:
            setFocus(path: nil, keyboard: true, at: now)
            _ = live.moved(.give(.stage, seen: nil))
            syncPlaygroundSideFocus()
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        case .outOfSide:
            toPlaygroundList(at: now)
            return true
        case .sideStep(let delta):
            let paths = playgroundSidePaths()
            guard !paths.isEmpty else { return true }
            let current = playgroundFocusFollowsPointer ? nil : focusedPath.flatMap { paths.firstIndex(of: $0) }
            let next = current.map { ($0 + delta + paths.count) % paths.count } ?? (delta > 0 ? 0 : paths.count - 1)
            let path = paths[next]
            setFocus(path: path, keyboard: true, at: now)
            syncPlaygroundSideFocus()
            var tx = makeTx(at: now, mods: event.mods, isRepeat: isRepeat)
            tx.scrollIntoView(path)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: true, why: CommitWhy.input)
            return true
        case .request(let req):
            if isRepeat {
                switch req {
                case .replay, .trigger: return true
                default: break
                }
            }
            live.enqueue(req)
            applyPlaygroundIfNeeded(at: now)
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        }
    }

    private func filterKey(_ event: KeyEvent, at now: Double) -> Bool {
        guard let live = playgroundLive,
              focusedKey == PlaygroundConst.filterKey,
              event.mods == .none else {
            return false
        }
        let select: Int?
        switch event.key {
        case .escape where live.clearFilter():
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        case .escape: select = nil
        case .arrowDown: select = live.firstShown()
        case .enter: select = live.firstMatch()
        default: return false
        }
        // A click on a stage link can leave the filter focused. Leaving the field
        // then keeps the column chosen by that click until the next focus change.
        setFocus(path: nil, keyboard: true, at: now)
        if let select {
            live.enqueue(.select(select))
            applyPlaygroundIfNeeded(at: now)
        }
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    @discardableResult
    internal func playgroundKey(_ event: KeyEvent, at now: Double) -> Bool {
        guard let live = playgroundLive,
              live.isOpen,
              event.key == .escape,
              event.mods == .none else {
            return false
        }
        syncPlaygroundRegion()
        if live.region != .list {
            toPlaygroundList(at: now)
        } else {
            live.enqueue(.close)
            applyPlaygroundIfNeeded(at: now)
            dirtyCommit(at: now, why: CommitWhy.input)
        }
        return true
    }

    internal func playgroundPointerDown(at pos: Vec2, at now: Double) {
        guard let live = playgroundLive, live.isOpen else { return }
        let (sidebarW, sideW) = live.widths(viewportW: viewport.x)
        let target: PlaygroundRegion
        if pos.x < sidebarW + 1.0 {
            target = .list
        } else if pos.x >= viewport.x - sideW {
            target = .side
        } else {
            target = .stage
        }
        if live.moved(.give(target, seen: focusedPath)) {
            dirtyCommit(at: now, why: CommitWhy.input)
        }
    }

    /// Route all app-level input method callbacks through the same stage state as
    /// onKey. Standalone stories have no app-typed keyboard target.
    internal var routedAppIme: ((inout State, Ime, inout Tx) -> Bool)? {
        guard let hook = onIme else { return nil }
        guard let live = playgroundLive, live.isOpen else { return hook }
        return { state, event, tx in
            guard live.stageHears(state) else { return false }
            return live.withKeyState(appState: &state) { hook(&$0, event, &tx) } ?? false
        }
    }

    /// Capture, release and normal app key callbacks share a single target.
    internal func withAppKeyState(_ body: (inout State) -> Bool) -> Bool {
        guard let live = playgroundLive, live.isOpen else { return body(&turnState) }
        return live.withKeyState(appState: &turnState, body) ?? false
    }

    internal func playgroundAppKey(_ event: KeyEvent, isRepeat: Bool, at now: Double) -> Bool {
        guard let globalOnKey else { return false }
        var tx = makeKeyTx(at: now, physicalKey: inputMachines.activePhysicalKey, isRepeat: isRepeat)
        tx.mods = event.mods
        let taken = withAppKeyState { globalOnKey(&$0, event, &tx) }
        let handled = Tx.took(taken, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled, liveOnlyLabel: "onKey")
        return handled
    }

    internal func playgroundNextWakeDeadline(after now: Double) -> Double? {
        guard let live = playgroundLive, live.isOpen else { return nil }
        if case .scene(let scene) = live.showing,
           let next = scene.staged.nextDue(after: now) {
            return max(next, now)
        }
        if let (_, _, staged) = live.currentOwn,
           let sched = staged as? AnyPlaygroundStaged,
           let next = sched.nextDue(after: now) {
            return max(next, now)
        }
        return nil
    }

    internal func playgroundWithErasedState(
        _ body: (inout Any, inout Tx) -> Void,
        at now: Double,
        why: UInt16 = CommitWhy.input
    ) -> Bool {
        guard let live = playgroundLive else { return false }
        // Both toolbar pickers belong to the chrome, even when a story owns the stage state.
        var testTx = makeTx(at: now)
        var chromeMarker: Any = PlaygroundChromePopupTarget()
        withPanicScope { body(&chromeMarker, &testTx) }
        if absorbPanic(&testTx, phase: .handler, at: now) { return true }
        let hasChromeRequests =
            (testTx.runtimeActions["playgroundInternalRequests"] != nil) ||
            (testTx.runtimeActions["playgroundRequests"] != nil) ||
            testTx.isForceCommitRequested ||
            testTx.settleRequested
        if hasChromeRequests || !(chromeMarker is PlaygroundChromePopupTarget) {
            applyTx(testTx, at: now, why: why)
            applyPlaygroundIfNeeded(at: now)
            dirtyCommit(at: now, why: why)
            return true
        }

        if live.isOpen {
            var tx = makeTx(at: now)
            let handled = withPanicScope { live.withErasedStageState(tx: &tx, body) }
            if absorbPanic(&tx, phase: .handler, at: now) { return true }
            if handled {
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: true, why: why)
                dirtyCommit(at: now, why: why)
                return true
            }
        }
        return false
    }

    // MARK: - Testing Helpers (`playground/testing.rs`)

    /// Apply the queued request on frame one. Frame two polls immediate steps at the same time.
    internal func settlePlayground() {
        _ = frame(at: currentTime)
        _ = frame(at: currentTime)
    }

    /// Opens the playground at `story` (path, name, or slug) and optional `variant` (1-based index or name).
    public func openPlayground(at story: String? = nil, variant: String? = nil) throws {
        guard let live = playgroundLive else {
            throw PlaygroundLookupError.unknownStory(name: story ?? "", available: [])
        }
        if let story {
            guard let idx = live.findStory(story) else {
                let avail = live.order.map { live.path(of: $0) }
                throw PlaygroundLookupError.unknownStory(name: story, available: avail)
            }
            if let variant {
                _ = try live.pickVariant(variant, for: idx)
            }
            live.enqueue(.openAt(story, variant: variant))
        } else if let variant {
            _ = try live.pickVariant(variant, for: live.selected)
            live.enqueue(.openAt(live.path(of: live.selected), variant: variant))
        } else {
            live.enqueue(.open)
        }
        settlePlayground()
    }

    /// Fires trigger `key` on the open story and runs two zero-dt settle frames.
    public func playgroundTrigger(_ key: Character) throws {
        guard let live = playgroundLive, live.isOpen else {
            throw PlaygroundLookupError.unknownStory(name: String(key), available: [])
        }
        let lower = playgroundLetter(key)
        guard let req = live.triggerRequest(for: lower) else {
            let avail = live.triggers().map { "'\($0.key)' (\($0.label))" }
            throw PlaygroundLookupError.unknownVariant(name: String(key), story: live.path(of: live.selected), available: avail)
        }
        live.enqueue(req)
        settlePlayground()
    }

    /// Closes the playground UI and settles cleanly back to the app view.
    public func closePlayground() {
        guard let live = playgroundLive else { return }
        live.enqueue(.close)
        settlePlayground()
    }

    /// Returns the open stage's isolated state (scene `State` or `Story<P>` state `P`), or `nil` when closed / live page.
    public func playgroundState<T>(as type: T.Type = T.self) -> T? {
        guard let live = playgroundLive, live.isOpen else { return nil }
        return live.currentStageState(as: type)
    }

    /// The environment visible inside the current stage, including its appearance override.
    public func playgroundEnv() -> Env? {
        guard let live = playgroundLive, live.isOpen else { return nil }
        let dark = live.dark ?? live.isDark(appState: state, systemDark: systemDark)
        return Env(systemDark: dark, scale: pixelScale)
    }

    internal func playgroundDispatchFocus(
        _ focused: Bool,
        hook: (inout State, Bool, inout Tx) -> Void,
        at now: Double
    ) -> Bool {
        guard let live = playgroundLive, live.isOpen, var scene = live.currentScene else {
            return false
        }
        var tx = makeTx(at: now)
        withPanicScope { hook(&scene.state, focused, &tx) }
        live.currentScene = scene
        if absorbPanic(&tx, phase: .handler, at: now) { return true }
        applyTx(tx, at: now, why: CommitWhy.dirty)
        dirtyCommit(at: now)
        return true
    }

    /// Look up a currently mounted element within the active stage by key or path.
    public func playgroundElement(_ key: String) -> ElementInfo? {
        guard let live = playgroundLive, live.isOpen else { return nil }
        return stageElement(in: elements(), key: key)
    }

    /// Number of key presses executed by `Play.press` across the playground's lifetime.
    public var playgroundPlayedKeys: Int {
        playgroundLive?.played ?? 0
    }
}

private extension PlaygroundLive {
    func swapsResetSettle(_ swaps: Bool) -> Bool {
        swaps
    }
}
