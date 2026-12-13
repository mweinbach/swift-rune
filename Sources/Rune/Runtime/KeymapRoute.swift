// crates/rune/src/runtime/input/keymap/route.rs

extension Runtime {
    /// Deliver a command from the focused leaf up to its nearest active
    /// layer boundary. Disabled handlers are skipped, and a false result
    /// allows the next handler to try the command.
    @discardableResult
    public func dispatchAction(_ id: String, at now: Double? = nil) -> Bool {
        guard !id.isEmpty, keymapState.treeHasKeymap else { return false }
        let time = now ?? currentTime
        if checksPasteOrdering, deferForPaste(.edit, at: time, { rt, now in
            _ = rt.dispatchAction(id, at: now)
        }) { return true }
        var tried = Set<KeymapAttempt>()
        return dispatchAction(id, scope: .focusLocal, tried: &tried, at: time)
    }

    private func dispatchAction(_ id: String, scope: ActionScope, tried: inout Set<KeymapAttempt>, at time: Double) -> Bool {
        guard !id.isEmpty, keymapState.treeHasKeymap else { return false }
        for index in keymapFocusChain(scope) {
            let node = flatNodes[index]
            guard !isNodeDisabled(index), let handler = node.el.handlers.keymap?.handler(for: id),
                  tried.insert(KeymapAttempt(node: node.nodeId, action: id)).inserted else { continue }
            var tx = makeKeyTx(at: time, physicalKey: inputMachines.activePhysicalKey, isRepeat: currentKeyRepeat, source: index)
            tx.keyDirectionValue = node.flow == .rtl ? .rtl : .ltr
            let traceTiming = beginInteraction("on_action", 3, focusedPath)
            defer { endInteraction(traceTiming) }
            let taken = invokeInputHandler(&tx, onFailure: true) { state, tx in handler.call(&state, &tx) }
            if Tx.took(taken, &tx) {
                if isNodeLocalOnly(index) { tx.localOnly() }
                applyTx(tx, at: time, liveOnlyLabel: "onAction")
                return true
            }
        }
        return false
    }

    @discardableResult
    public func dispatchAction<A: Action>(_ action: A.Type, at now: Double? = nil) -> Bool {
        dispatchAction(A.id, at: now)
    }

    private func dispatchCandidates(_ candidates: [String?], scope: ActionScope,
                                    tried: inout Set<KeymapAttempt>, at now: Double) -> Bool {
        for id in candidates {
            guard let id else { break }
            if dispatchAction(id, scope: scope, tried: &tried, at: now) { return true }
        }
        return false
    }

    // A nil result continues into normal editing. A non-nil result has
    // already routed the current event, even if nobody consumed it.
    func routeKeymap(_ event: KeyEvent, isRepeat: Bool, scope requested: ActionScope = .focusLocal,
                     tried: inout Set<KeymapAttempt>, at now: Double) -> Bool? {
        guard keymapState.routing else { return nil }
        if keymapState.machine.isPending && event.key == .escape && event.mods == .none {
            cancelPendingKeySequence()
            return true
        }
        guard let map = keymapState.map else {
            cancelPendingKeySequence()
            return nil
        }
        // A pending prefix always owns the next stroke, even if it started
        // after the local chain declined the previous key.
        let dispatch = keymapState.machine.isPending ? keymapState.pendingDispatch : requested
        let context = resolvedKeyContexts(keymapFocusChain(dispatch))
        let scope = currentKeymapScope(context.resolved)
        if let pending = keymapState.machine.pendingScope, pending != scope {
            cancelPendingKeySequence()
            return routeKeymap(event, isRepeat: isRepeat, tried: &tried, at: now)
        }
        let keys = keymapState.machine.pendingKeys
        if isRepeat && keys.last?.event == event { return true }
        let stroke = StrokeRef(
            event, keyBase: currentKeyBase ?? slice2State.currentKeyBase,
            physicalKey: inputMachines.activePhysicalKey ?? currentPhysicalKey,
            keyModifierState: inputMachines.keyModifierState, keyPlatform: keyPlatform
        )
        var strokes = keys.map(\.stroke)
        strokes.append(stroke)
        let protectTyping = dispatch == .windowFallback && keys.isEmpty && isEditableTextField(at: focusedPath)
        let match = map.matchStrokes(strokes, resolved: context.resolved, rootToLeaf: context.rootToLeaf,
                                     scope: dispatch) { protectTyping && $0.typesCharacter }

        if match.hasLongerPrefix, let last = match.lastChord {
            if isRepeat {
                if !keys.isEmpty { return true }
                return dispatchCandidates(match.exact, scope: dispatch, tried: &tried, at: now) ? true : nil
            }
            let key = BufferedKey(
                event, physicalKey: stroke.physicalKey, keyBase: stroke.keyBase,
                keyModifierState: stroke.keyModifierState, keyFallback: keymapState.fallback, chord: last
            )
            let exact = match.exact.first.map { $0 != nil } ?? false
            if keys.isEmpty {
                keymapState.pendingDispatch = dispatch
                keymapState.pendingFirstTried = dispatch == .windowFallback ? tried : []
            }
            advanceChord(.buffer(key: key, hasExactMatch: exact, scope: scope, now: now, timeoutSeconds: map.timeoutSeconds))
            return true
        }

        guard !keys.isEmpty else {
            return dispatchCandidates(match.exact, scope: dispatch, tried: &tried, at: now) ? true : nil
        }

        let replayed: Bool
        var retry: Set<KeymapAttempt>?
        if !match.exact.isEmpty {
            advanceChord(.completed)
            if dispatchCandidates(match.exact, scope: dispatch, tried: &tried, at: now) { return true }
            // A completed but unhandled sequence replays *all* strokes through
            // ordinary handlers. The final key must not start another chord.
            replayed = replayKeymap(keys, exact: nil, scope: dispatch, firstTried: [], at: now)
        } else {
            let firstTried = keymapState.pendingFirstTried
            let flush = advanceChord(.mismatch(scopeMatches: true))
            replayed = flush.map {
                replayKeymap($0.keys, exact: $0.exact, scope: dispatch, firstTried: firstTried, at: now)
            } ?? false
            // A mismatch can itself start a fresh sequence in either scope.
            var fresh = Set<KeymapAttempt>()
            if let current = routeKeymap(event, isRepeat: isRepeat, tried: &fresh, at: now) { return current || replayed }
            if !isAnyImeComposing && !playgroundIsTyping() { retry = fresh }
        }
        let current = routeAfterKeymap(event, isRepeat: isRepeat, at: now, windowFallback: retry)
        return current || replayed
    }

    func replayKeymap(_ keys: [BufferedKey], exact: Int?, scope dispatch: ActionScope,
                      firstTried: Set<KeymapAttempt>, at now: Double) -> Bool {
        var consumed = false
        var skip = 0
        if let n = exact, n > 0, n <= keys.count, let map = keymapState.map {
            let context = resolvedKeyContexts(keymapFocusChain(dispatch))
            var strokes = keys.prefix(n).map(\.stroke)
            strokes[n - 1].keyPlatform = keyPlatform
            let match = map.matchStrokes(strokes, resolved: context.resolved, rootToLeaf: context.rootToLeaf, scope: dispatch)
            var tried = n == 1 ? firstTried : []
            if dispatchCandidates(match.exact, scope: dispatch, tried: &tried, at: now) {
                consumed = true
                skip = n
            }
        }
        for index in keys.indices.dropFirst(skip) {
            if replayBufferedKey(keys[index], afterWindow: dispatch == .windowFallback && index == 0, at: now) {
                consumed = true
            }
        }
        return consumed
    }

    /// Prefix replay starts after capture and preview. Restore the physical
    /// identity and layout even on an idle timeout with no live keyboard event.
    private func replayBufferedKey(_ key: BufferedKey, afterWindow: Bool, at now: Double) -> Bool {
        let physical = currentPhysicalKey
        let base = currentKeyBase
        let repeating = currentKeyRepeat
        let byKeys = activeByKeys
        let layer = keyLayerRoute
        let modifiers = inputMachines.keyModifierState
        let active = inputMachines.activePhysicalKey
        let fallback = keymapState.fallback
        let slice = (slice2State.currentKeyRepeat, slice2State.currentPhysicalKey,
                     slice2State.currentKeyBase, slice2State.currentMods,
                     slice2State.currentInputTime, slice2State.currentByKeys)
        let kit = (kitHooks.isDispatchingByKeys, kitHooks.isKeyRepeat)
        let direction = sync2921.activeKeyDirection
        defer {
            currentPhysicalKey = physical
            currentKeyBase = base
            currentKeyRepeat = repeating
            activeByKeys = byKeys
            keyLayerRoute = layer
            inputMachines.keyModifierState = modifiers
            inputMachines.activePhysicalKey = active
            keymapState.fallback = fallback
            (slice2State.currentKeyRepeat, slice2State.currentPhysicalKey,
             slice2State.currentKeyBase, slice2State.currentMods,
             slice2State.currentInputTime, slice2State.currentByKeys) = slice
            (kitHooks.isDispatchingByKeys, kitHooks.isKeyRepeat) = kit
            sync2921.activeKeyDirection = direction
        }
        currentPhysicalKey = key.physicalKey
        currentKeyBase = key.keyBase
        currentKeyRepeat = false
        activeByKeys = true
        keyLayerRoute = KeyLayerRouteState(scope: activeKeymapLayer())
        inputMachines.keyModifierState = key.keyModifierState
        inputMachines.activePhysicalKey = key.physicalKey
        keymapState.fallback = key.keyFallback
        slice2State.currentKeyRepeat = false
        slice2State.currentPhysicalKey = key.physicalKey
        slice2State.currentKeyBase = key.keyBase
        slice2State.currentMods = key.event.mods
        slice2State.currentInputTime = now
        slice2State.currentByKeys = true
        kitHooks.isDispatchingByKeys = true
        kitHooks.isKeyRepeat = false
        let rtl = focusedPath.flatMap(currentNodeIndex).map { flatNodes[$0].flow == .rtl } ?? false
        sync2921.activeKeyDirection = rtl ? .rtl : .ltr
        if afterWindow {
            return routeAfterWindowFallback(key.event, isRepeat: false, at: now, appFirst: focusedPath == nil)
        }
        return routeAfterKeymap(key.event, isRepeat: false, at: now)
    }
}
