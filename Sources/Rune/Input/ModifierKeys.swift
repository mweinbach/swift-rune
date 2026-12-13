import Foundation

/// Tracks standalone modifier key presses and releases (`crates/rune/src/runtime/input/modifier_keys.rs`),
/// emitting side-specific `Key.modifier(_:pressed:)` events in physical queue order after `onPhysicalInput` declines them.
public struct ModifierKeysState: Sendable {
    /// Upstream `ALL` (`39ebfbf6f` adds `altGraph`, `bcd0aec10` Hyper and XKB Meta), in bit order.
    public static let allModifiers: [ModifierKey] = [
        .shiftLeft, .shiftRight,
        .controlLeft, .controlRight,
        .altLeft, .altRight,
        .superLeft, .superRight,
        .hyperLeft, .hyperRight,
        .metaLeft, .metaRight,
        .fn, .altGraph,
    ]

    public var enabled: Bool = false
    /// Bit `i` set while `allModifiers[i]` is physically held.
    public var heldMask: UInt16 = 0
    /// Last seen `Mods` from `PhysicalInput.modifiers(_)` to synthesize releases when a flag turns off.
    public var lastMods: Mods = .none
    /// Whether queued modifier events are waiting to run.
    public var hasQueuedEvents: Bool = false
    /// Upstream `defer_releases` (`e410b2f23`): bits a `PhysicalInput.modifiers` leaves held because
    /// the matching physical key-up is expected right behind it. Upstream looks ahead in the frame's
    /// queued actions; Swift dispatches each physical event as it arrives, so the runtime holds these
    /// back (`deferredMods` carries the flags) until that key-up arrives, or until a press of the same
    /// key, focus loss, window blur or the next frame releases them as inferred.
    public var deferredReleases: UInt16 = 0
    /// The `Mods` of the `PhysicalInput.modifiers` that deferred `deferredReleases`.
    public var deferredMods: Mods = .none

    #if os(Windows)
    public static let altGrClearsFlagsDefault = true
    #else
    public static let altGrClearsFlagsDefault = false
    #endif

    public init(enabled: Bool = false) {
        self.enabled = enabled
    }

    public static func modifier(for code: PhysicalKeyCode) -> ModifierKey? {
        modifier(for: code, logical: nil)
    }

    /// The modifier a physical key reports, with a layout-level `logical` override first (AltGr,
    /// Hyper or a dedicated XKB Meta key mapped onto `AltRight`, `CapsLock` or `SuperLeft`).
    public static func modifier(for code: PhysicalKeyCode, logical: ModifierKey?) -> ModifierKey? {
        if let logical { return logical }
        switch code {
        case .shiftLeft: return .shiftLeft
        case .shiftRight: return .shiftRight
        case .controlLeft: return .controlLeft
        case .controlRight: return .controlRight
        case .altLeft: return .altLeft
        case .altRight: return .altRight
        case .superLeft: return .superLeft
        case .superRight: return .superRight
        case .hyper: return .hyperLeft
        case .fn: return .fn
        default: return nil
        }
    }

    public static func bit(_ m: ModifierKey) -> UInt16 {
        let idx = allModifiers.firstIndex(of: m) ?? 0
        return UInt16(1) << UInt16(idx)
    }

    public static func pair(_ m: ModifierKey) -> UInt16 {
        switch m {
        case .shiftLeft, .shiftRight: return bit(.shiftLeft) | bit(.shiftRight)
        case .controlLeft, .controlRight: return bit(.controlLeft) | bit(.controlRight)
        case .altLeft, .altRight: return bit(.altLeft) | bit(.altRight)
        case .superLeft, .superRight: return bit(.superLeft) | bit(.superRight)
        case .hyperLeft, .hyperRight: return bit(.hyperLeft) | bit(.hyperRight)
        case .metaLeft, .metaRight: return bit(.metaLeft) | bit(.metaRight)
        case .fn, .altGraph: return bit(m)
        }
    }

    public static func isActive(_ mods: Mods, for m: ModifierKey) -> Bool {
        switch m {
        case .shiftLeft, .shiftRight: return mods.shift
        case .controlLeft, .controlRight: return mods.ctrl
        case .altLeft, .altRight: return mods.alt
        case .superLeft, .superRight: return mods.logo
        // Fn, AltGr, Hyper and XKB Meta have no `Mods` flag.
        case .fn, .altGraph, .hyperLeft, .hyperRight, .metaLeft, .metaRight: return false
        }
    }

    public static func withModifier(_ mods: Mods, _ m: ModifierKey, on: Bool) -> Mods {
        var copy = mods
        switch m {
        case .shiftLeft, .shiftRight:
            copy.shift = on
        case .controlLeft, .controlRight:
            copy.ctrl = on
            #if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
            copy.cmd = on
            #endif
        case .altLeft, .altRight:
            copy.alt = on
        case .superLeft, .superRight:
            copy.logo = on
            #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
            copy.cmd = on
            #endif
        case .fn, .altGraph, .hyperLeft, .hyperRight, .metaLeft, .metaRight:
            break
        }
        return copy
    }

    internal func makeEvent(_ m: ModifierKey, pressed: Bool, mods: Mods) -> KeyEvent {
        let stillHeld = (heldMask & Self.pair(m)) != 0
        return KeyEvent(
            key: .modifier(m, pressed: pressed),
            mods: Self.withModifier(mods, m, on: stillHeld)
        )
    }

    /// Computes `(pressedMask, releasedMask)` without mutating state. A press while held, a release
    /// not held and a repeat change nothing. `Modifiers` releases held keys whose flag turns off
    /// (except those in `defer`, whose matching physical key-up comes right behind it; Fn has no
    /// flag, so only its key-up or focus loss ends it); `FocusLost` releases them all.
    public func changes(
        for event: PhysicalInput,
        logicalModifier: ModifierKey? = nil,
        altGrClearsFlags: Bool = altGrClearsFlagsDefault,
        defer deferMask: UInt16 = 0
    ) -> (UInt16, UInt16) {
        guard enabled else { return (0, 0) }
        switch event {
        case .key(let code, _, let pressed, let isRepeat, _, _):
            guard let m = Self.modifier(for: code, logical: logicalModifier),
                  !isRepeat,
                  ((heldMask & Self.bit(m)) != 0) != pressed else {
                return (0, 0)
            }
            return pressed ? (Self.bit(m), 0) : (0, Self.bit(m))
        case .modifiers(let now):
            let altGr = altGrClearsFlags && (heldMask & (Self.bit(.altRight) | Self.bit(.altGraph))) != 0
            var released: UInt16 = 0
            for m in Self.allModifiers {
                let clearedByAltGr: Bool
                switch m {
                case .controlLeft, .controlRight, .altLeft, .altRight:
                    clearedByAltGr = altGr
                default:
                    clearedByAltGr = false
                }
                if (heldMask & Self.bit(m)) != 0,
                   (deferMask & Self.bit(m)) == 0,
                   Self.isActive(lastMods, for: m),
                   !Self.isActive(now, for: m),
                   !clearedByAltGr {
                    released |= Self.bit(m)
                }
            }
            return (0, released)
        case .focusLost:
            return (0, heldMask)
        }
    }

    public func isPending(_ event: PhysicalInput, logicalModifier: ModifierKey? = nil) -> Bool {
        changes(for: event, logicalModifier: logicalModifier) != (0, 0)
    }

    /// Updates held state and returns `KeyEvent`s to dispatch (none if a physical handler consumed the event).
    @discardableResult
    public mutating func apply(
        _ event: PhysicalInput,
        logicalModifier: ModifierKey? = nil,
        consumed: Bool,
        altGrClearsFlags: Bool = altGrClearsFlagsDefault,
        defer deferMask: UInt16 = 0
    ) -> [KeyEvent] {
        let (pressed, released) = changes(for: event, logicalModifier: logicalModifier, altGrClearsFlags: altGrClearsFlags, defer: deferMask)
        let baseMods: Mods
        switch event {
        case .key(_, let mods, _, _, _, _):
            baseMods = mods
        case .modifiers(let now):
            lastMods = now
            baseMods = now
        case .focusLost:
            lastMods = .none
            baseMods = .none
            deferredReleases = 0
        }
        var out: [KeyEvent] = []
        for m in Self.allModifiers {
            let b = Self.bit(m)
            if (pressed & b) != 0, !consumed {
                heldMask |= b
                out.append(makeEvent(m, pressed: true, mods: baseMods))
            } else if (released & b) != 0 {
                heldMask &= ~b
                if !consumed {
                    out.append(makeEvent(m, pressed: false, mods: baseMods))
                }
            }
        }
        return out
    }

    /// Releases the deferred keys in `mask` that are still held, as upstream's `Modifiers` would
    /// have when no matching key-up followed it (inferred releases).
    internal mutating func takeDeferred(_ mask: UInt16) -> [KeyEvent] {
        let due = deferredReleases & mask
        deferredReleases &= ~mask
        guard due != 0 else { return [] }
        var out: [KeyEvent] = []
        for m in Self.allModifiers where (due & Self.bit(m)) != 0 && (heldMask & Self.bit(m)) != 0 {
            heldMask &= ~Self.bit(m)
            out.append(makeEvent(m, pressed: false, mods: deferredMods))
        }
        return out
    }
}

extension Runtime {
    /// Enables or disables standalone `Key.modifier(_:pressed:)` delivery (`Runtime::set_modifier_keys`).
    public func setModifierKeys(_ enabled: Bool) {
        if inputMachines.modifierKeys.enabled != enabled {
            inputMachines.modifierKeys.heldMask = 0
            inputMachines.modifierKeys.deferredReleases = 0
        }
        inputMachines.modifierKeys.enabled = enabled
    }

    /// Whether standalone modifier key events are delivered (`Runtime::modifier_keys`).
    public func modifierKeys() -> Bool {
        inputMachines.modifierKeys.enabled
    }

    private var hasUnfocusedKeysToClear: Bool {
        let extended = inputMachines.keyModifierState
        return inputMachines.currentMods != .none || extended.altGraph || extended.hyper ||
            extended.xkbMeta || inputMachines.hasHeldPhysicalKeys || !heldModifierKeys.isEmpty ||
            pendingSentKeys.count > inputMachines.pendingKeysLostPrefix
    }

    /// Queue the end of any live composition, then release the keyboard.
    /// A hidden or unfocused window can still receive marked text or held
    /// keys. Repeated notifications must clean those up without duplicating
    /// the window's focus callbacks.
    @discardableResult
    public func keysLost(at now: Double? = nil) -> Bool {
        cancelPendingKeySequence()
        cancelPendingPastes()
        if hasActiveOrQueuedImeComposition() {
            imeReset = true
            inputMachines.pendingKeysLostComposition = true
        }
        if !inputMachines.keysLostLatched || hasUnfocusedKeysToClear {
            inputMachines.keysLostLatched = true
            inputMachines.pendingKeysLost = true
            inputMachines.pendingKeysLostPrefix = pendingSentKeys.count
        }
        if inputMachines.hasPendingKeyLoss && inputMachines.pendingKeysLostTime == nil {
            inputMachines.pendingKeysLostTime = now
        }
        return inputMachines.hasPendingKeyLoss
    }

    @discardableResult
    internal func flushPendingKeysLost(at now: Double) -> Bool {
        // The frame's batch is over. Deferred modifier releases whose
        // physical up never came arrive before the focus loss.
        flushDeferredModifierReleases(at: now)
        guard inputMachines.hasPendingKeyLoss else { return false }
        let t = inputMachines.pendingKeysLostTime ?? now
        let release = inputMachines.pendingKeysLost
        let finish = inputMachines.pendingKeysLostComposition
        let prefix = inputMachines.pendingKeysLostPrefix
        inputMachines.pendingKeysLost = false
        inputMachines.pendingKeysLostComposition = false
        inputMachines.pendingKeysLostTime = nil
        inputMachines.pendingKeysLostPrefix = 0

        if prefix > 0 { flushPendingSentKeys(at: t, prefix: prefix) }
        var handled = false
        if finish {
            inputMachines.hostIme.emptyPreedit = false
            handled = finishComposition(at: t)
        }
        if release {
            handled = physicalWithFallback(.focusLost, fallbackKey: nil, at: t) || handled
            if !panicRecovery.caughtInFrame {
                handled = observeWindowKeysLost(at: t) || handled
            }
        }
        return handled
    }

    internal func repeatWindowBlur(at now: Double) {
        keysLost(at: now)
        flushPendingKeysLost(at: now)
        selectionState.clearClicks()
        wheelLost()
    }

    /// Includes a pending IME close even when a prior loss already released
    /// the keyboard. Hidden hosts must still drain that work.
    public var keysQueued: Bool {
        inputMachines.hasPendingKeyLoss || inputMachines.modifierKeys.hasQueuedEvents ||
            !pendingSentKeys.isEmpty || !kitHooks.pendingWindowFocusTransitions.isEmpty || hasShareAnswers
    }

    /// Action run only when no physical, focused, or global key handler consumes a key.
    public enum UnhandledKeyAction {
        case close, minimize, windowMenu
        case menu(() -> Void)

        var kind: KeyFallback {
            switch self {
            case .close: .close
            case .minimize: .minimize
            case .menu: .menu
            case .windowMenu: .windowMenu
            }
        }
    }

    /// Dispatches physical input with optional fallback key and `UnhandledKeyAction` menu fallback (`Runtime::physical_then`).
    /// `logicalModifier` is the layout-level modifier override (`physical_then_with_modifier`,
    /// `39ebfbf6f`/`bcd0aec10`): AltGr, Hyper or a dedicated XKB Meta key reported instead of the
    /// physical key's own modifier (such as `AltRight`, `CapsLock` or `SuperLeft`).
    @discardableResult
    public func physicalThen(
        _ event: PhysicalInput,
        fallbackKey: KeyEvent? = nil,
        base: Character? = nil,
        unhandled: UnhandledKeyAction? = nil,
        logicalModifier: ModifierKey? = nil,
        commands: KeyCommands = KeyCommands(),
        at now: Double = 0
    ) -> Bool {
        if event == .focusLost { cancelPendingPastes() }
        else if checksPasteOrdering, deferForPaste(.physical(event, fallback: fallbackKey, platform: keyPlatform),
                                                    at: now, { rt, time in
            _ = rt.physicalThen(event, fallbackKey: fallbackKey, base: base, unhandled: unhandled,
                                logicalModifier: logicalModifier, commands: commands, at: time)
        }) {
            inputMachines.recordBufferedPhysical(event)
            return true
        }
        let action: UnhandledKeyAction?
        if case .key(_, _, true, let repeating, _, _) = event, fallbackKey != nil,
           unhandled?.kind.fires(onRepeat: repeating) == true {
            action = unhandled
        } else {
            action = nil
        }
        let handled = withKeyFallback(action?.kind) {
            deliverPhysicalInput(event, fallbackKey: fallbackKey, baseChar: base, logicalModifier: logicalModifier,
                                 commands: commands, at: now)
        }
        guard !handled, let action else { return handled }
        var tx = makeTx(at: now)
        switch action {
        case .close: tx.requestUserClose()
        case .minimize: tx.minimize()
        case .windowMenu: kitHooks.titlebar.windowMenu = .keyboard
        case .menu(let run): run()
        }
        applyTx(tx, at: now)
        return true
    }

    /// Dispatches physical input, standalone modifier events, and optional logical key fallback (`Runtime::physical_with_fallback`).
    @discardableResult
    public func physicalWithFallback(
        _ event: PhysicalInput,
        fallbackKey: KeyEvent? = nil,
        at now: Double = 0
    ) -> Bool {
        physicalWithFallback(event, fallbackKey: fallbackKey, logicalModifier: nil, at: now)
    }

    /// `physicalWithFallback`, carrying a layout-level logical modifier override such as
    /// `ModifierKey.altGraph` when physical `AltRight` is mapped to `ISO_Level3_Shift`
    /// (`Runtime::physical_then_with_modifier`, `39ebfbf6f`).
    @discardableResult
    public func physicalWithFallback(
        _ event: PhysicalInput,
        fallbackKey: KeyEvent?,
        logicalModifier: ModifierKey?,
        commands: KeyCommands = KeyCommands(),
        at now: Double = 0
    ) -> Bool {
        if event == .focusLost { cancelPendingPastes() }
        else if checksPasteOrdering {
            let base = currentKeyBase
            if deferForPaste(.physical(event, fallback: fallbackKey, platform: keyPlatform), at: now, { rt, time in
                _ = rt.deliverPhysicalInput(event, fallbackKey: fallbackKey, baseChar: base,
                                            logicalModifier: logicalModifier, commands: commands, at: time)
            }) {
                inputMachines.recordBufferedPhysical(event)
                return true
            }
        }
        let event = event.pairingText(from: fallbackKey)
        dispatchPendingPaintHover(at: now)
        currentTime = now
        if case .key(_, _, true, _, _, _) = event, slice2State.autoscroll.key() { return true }
        if case .focusLost = event {
            slice2State.autoscroll.cancel()
            cancelPendingKeySequence()
            inputMachines.keyReleases.lost()
            inputMachines.physicalLogicalKeys.removeAll()
        }
        if case .focusLost = event, flatNodes.isEmpty {
            _ = physicalAccessKeys(event, logical: logicalModifier, consumed: true, at: now)
            inputMachines.currentMods = .none
            inputMachines.keyModifierState = inputMachines.keyModifierState.clearingHeld()
            inputMachines.focusMachine.suppressedRepeatPhysicalKeys.removeAll()
            inputMachines.focusMachine.pendingPhysicalFocusCheck = nil
            dirChord = .idle
            _ = inputMachines.modifierKeys.apply(.focusLost, consumed: true)
            inputMachines.modifierKeys.hasQueuedEvents = false
            return false
        }
        // One physical action owns both its focused handler and the logical fallback. Only this
        // press drops previously owed focus, before a routed commit can make a new request owed.
        if case .key(_, _, true, _, _, _) = event { dropOwedFocus() }
        if event == .focusLost && InputTime.arrival() == nil {
            commitPolledChangeApart(at: now, routed: true)
            defer { focusOwedFromSplit = false }
            return asInputObserver {
                routePhysicalInput(event, fallbackKey: fallbackKey, logicalModifier: logicalModifier, commands: commands, at: now, why: CommitWhy.dirty)
            }
        }
        let inputMark = noteInput(at: now, routed: true)
        defer { endInputDispatch(inputMark, queuedAction: true) }
        return routePhysicalInput(event, fallbackKey: fallbackKey, logicalModifier: logicalModifier, commands: commands, at: now, why: CommitWhy.input)
    }

    /// Releases still-held deferred modifier keys in `mask` as inferred releases (`e410b2f23`).
    @discardableResult
    internal func releaseDeferredModifiers(_ mask: UInt16, at now: Double, why: UInt16) -> Bool {
        let events = inputMachines.modifierKeys.takeDeferred(mask)
        var took = false
        for ev in events where routeModifierKey(ev, at: now, why: why, physicalKey: nil, inferred: true) {
            took = true
        }
        inputMachines.modifierKeys.hasQueuedEvents = inputMachines.modifierKeys.deferredReleases != 0
        return took
    }

    /// Delivers every deferred modifier release now, as an input action of its own: at the next
    /// frame and on window blur, which upstream's lookahead treats as the end of the batch.
    internal func flushDeferredModifierReleases(at now: Double) {
        clearDeferredAccessKeys()
        guard inputMachines.modifierKeys.deferredReleases != 0 else { return }
        let inputMark = noteInput(at: now, routed: true)
        releaseDeferredModifiers(UInt16.max, at: now, why: CommitWhy.input)
        endInputDispatch(inputMark, queuedAction: true)
    }

    private func routePhysicalInput(_ event: PhysicalInput, fallbackKey: KeyEvent?, logicalModifier: ModifierKey? = nil,
                                    commands: KeyCommands, at now: Double, why: UInt16) -> Bool {
        flushPendingCommitIfNeeded(at: now)
        // Emulate upstream's same-frame lookahead (`upcoming_physical_releases`): a release a
        // `Modifiers` deferred waits for its own key-up; that key-up first releases the other
        // deferred keys (inferred, as upstream would have at the `Modifiers`), a new press of a
        // deferred key or focus loss releases them all first.
        var deferredFlushTook = false
        if inputMachines.modifierKeys.deferredReleases != 0 {
            switch event {
            case .key(let code, _, let pressed, false, _, _):
                if let m = ModifierKeysState.modifier(for: code, logical: logicalModifier),
                   (inputMachines.modifierKeys.deferredReleases & ModifierKeysState.bit(m)) != 0 {
                    let b = ModifierKeysState.bit(m)
                    if pressed {
                        deferredFlushTook = releaseDeferredModifiers(UInt16.max, at: now, why: why)
                    } else {
                        deferredFlushTook = releaseDeferredModifiers(~b, at: now, why: why)
                        inputMachines.modifierKeys.deferredReleases &= ~b
                    }
                }
            case .focusLost:
                deferredFlushTook = releaseDeferredModifiers(UInt16.max, at: now, why: why)
            case .key, .modifiers:
                break
            }
        }
        var pressFocusBefore: String? = nil
        var isNewKeyPressCode: PhysicalKeyCode? = nil
        switch event {
        case .modifiers(let mods):
            // Hosts may already have forwarded these flags before sending
            // their physical counterpart. Deliver a direct change exactly once.
            if inputMachines.currentMods != mods { dispatchModifiers(mods, at: now) }
        case .key(let code, let mods, let pressed, let isRepeat, _, _):
            inputMachines.currentMods = mods
            if !pressed {
                inputMachines.focusMachine.suppressedRepeatPhysicalKeys.remove(code)
                if inputMachines.physicalLogicalKeys[code] == inputMachines.focusMachine.suppressedRepeatKey {
                    inputMachines.focusMachine.suppressedRepeatKey = nil
                }
                if inputMachines.focusMachine.pendingPhysicalFocusCheck?.code == code {
                    inputMachines.focusMachine.pendingPhysicalFocusCheck = nil
                }
            } else if isRepeat {
                if inputMachines.focusMachine.suppressedRepeatPhysicalKeys.contains(code) {
                    return true
                }
            } else {
                inputMachines.focusMachine.suppressedRepeatPhysicalKeys.remove(code)
                pressFocusBefore = focusedPath
                isNewKeyPressCode = code
            }
        case .focusLost:
            inputMachines.currentMods = .none
            inputMachines.keyModifierState = inputMachines.keyModifierState.clearingHeld()
            inputMachines.focusMachine.suppressedRepeatPhysicalKeys.removeAll()
            inputMachines.focusMachine.pendingPhysicalFocusCheck = nil
        }
        let handledByPhysical = dispatchPhysicalInputOnly(event, at: now, why: why)
        let menuHandled = physicalAccessKeys(event, logical: logicalModifier, consumed: handledByPhysical, at: now)
        // A `Modifiers` that turns off a held key's flag defers that release to the key's own
        // key-up when one follows (see `deferredReleases`); a consumed one ends them silently.
        var deferMask: UInt16 = 0
        if case .modifiers(let flags) = event, !handledByPhysical {
            deferMask = inputMachines.modifierKeys.changes(for: event, logicalModifier: logicalModifier).1
            inputMachines.modifierKeys.deferredMods = flags
        }
        let modEvents = inputMachines.modifierKeys.apply(event, logicalModifier: logicalModifier, consumed: handledByPhysical, defer: deferMask)
        inputMachines.modifierKeys.deferredReleases |= deferMask
        // `modifier_dispatch`: releases a `Modifiers` change or focus loss synthesizes are inferred
        // (`Tx.keyInferred()`) and carry no physical key; a physical key's own events carry it.
        let modCode: PhysicalKeyCode?
        if case .key(let code, _, _, _, _, _) = event { modCode = code } else { modCode = nil }
        let modInferred: Bool
        switch event {
        case .modifiers, .focusLost: modInferred = true
        case .key: modInferred = false
        }
        var modHandled = deferredFlushTook || menuHandled
        for ev in modEvents {
            if routeModifierKey(ev, at: now, why: why, physicalKey: modCode, inferred: modInferred) {
                modHandled = true
            }
        }
        let modPending = !modEvents.isEmpty || deferMask != 0
        inputMachines.modifierKeys.hasQueuedEvents = inputMachines.modifierKeys.deferredReleases != 0

        let recordFocusShiftSuppression: () -> Void = {
            if let code = isNewKeyPressCode {
                if self.focusedPath != pressFocusBefore {
                    self.inputMachines.focusMachine.suppressedRepeatPhysicalKeys.insert(code)
                } else if self.needsCommit {
                    self.inputMachines.focusMachine.pendingPhysicalFocusCheck = PendingPhysicalFocusCheck(
                        code: code,
                        key: fallbackKey?.key,
                        beforeFocus: pressFocusBefore
                    )
                }
            }
        }

        if handledByPhysical {
            if case .key(let code, _, let pressed, _, _, _) = event,
               !pressed,
               ModifierKeysState.modifier(for: code, logical: logicalModifier) == nil {
                let logical = fallbackKey?.key ?? inputMachines.physicalLogicalKeys[code]
                let composing = isAnyImeComposing
                inputMachines.keyReleases.releaseUnrouted(composing: composing, physical: code, logical: logical)
                inputMachines.physicalLogicalKeys.removeValue(forKey: code)
            }
            recordFocusShiftSuppression()
            return true
        }

        // Physical direction chord (Ctrl+LeftShift / Ctrl+RightShift)
        if case .key(let physCode, let mods, let pressed, let isRepeat, _, _) = event, !isRepeat {
            if let modKey = ModifierKeysState.modifier(for: physCode, logical: logicalModifier) {
                let (nextChord, flow) = stepDirChord(
                    dirChord,
                    modifier: modKey,
                    pressed: pressed,
                    ctrl: mods.ctrl,
                    shift: mods.shift
                )
                dirChord = nextChord
                if let flow,
                   let fPath = focusedPath,
                   let fIdx = nodeByPath[fPath],
                   let editLens = flatNodes[fIdx].el.handlers.activeEditLens(in: state) {
                    var edit = editLens.get(state)
                    edit.forceDir(flow)
                    writeEdit(edit, through: editLens, source: fIdx)
                    dirtyCommit(at: now, why: CommitWhy.input)
                    recordFocusShiftSuppression()
                    return true
                }
            } else if pressed {
                dirChord = .idle
            }
        }

        // Handle physical key release routing via KeyReleases (`gesture.rs:313`).
        if case .key(let code, _, let pressed, let isRepeat, _, _) = event {
            if pressed {
                if let fallbackKey, !isRepeat {
                    inputMachines.physicalLogicalKeys[code] = fallbackKey.key
                }
                if let fallbackKey {
                    let prevPhys = inputMachines.activePhysicalKey
                    inputMachines.activePhysicalKey = code
                    defer { inputMachines.activePhysicalKey = prevPhys }
                    let took = routeKeyDown(fallbackKey, isRepeat: isRepeat, at: now, commands: commands)
                    recordFocusShiftSuppression()
                    return took
                }
                if ModifierKeysState.modifier(for: code, logical: logicalModifier) == nil {
                    noteKeyDown(physical: code, logical: nil, repeating: isRepeat, composing: isAnyImeComposing)
                    if !commands.cmds.isEmpty && routeEditCommands(commands, at: now) {
                        recordFocusShiftSuppression()
                        return true
                    }
                }
                recordFocusShiftSuppression()
                return modHandled || modPending
            } else {
                let held = inputMachines.physicalLogicalKeys.removeValue(forKey: code)
                if let logical = fallbackKey {
                    let prevPhys = inputMachines.activePhysicalKey
                    inputMachines.activePhysicalKey = code
                    defer { inputMachines.activePhysicalKey = prevPhys }
                    return keyUp(logical, fromPhysicalRelease: true, at: now)
                }
                if ModifierKeysState.modifier(for: code, logical: logicalModifier) == nil {
                    let composing = isAnyImeComposing
                    inputMachines.keyReleases.releaseUnrouted(composing: composing, physical: code, logical: held)
                }
                return modHandled || modPending
            }
        }

        if let fallbackKey {
            return routeKeyDown(fallbackKey, at: now)
        }
        return modHandled || modPending
    }

    internal func routeModifierKey(
        _ ev: KeyEvent,
        at now: Double,
        why: UInt16 = CommitWhy.input,
        physicalKey: PhysicalKeyCode? = nil,
        inferred: Bool = false
    ) -> Bool {
        guard inputMachines.modifierKeys.enabled else { return false }
        let prevPhys = inputMachines.activePhysicalKey
        let prevInferred = inputMachines.activeKeyInferred
        inputMachines.activePhysicalKey = physicalKey
        inputMachines.activeKeyInferred = inferred
        defer {
            inputMachines.activePhysicalKey = prevPhys
            inputMachines.activeKeyInferred = prevInferred
        }
        let appFirst = (focusedPath == nil)
        if appFirst, activeModalPath == nil, let hook = globalOnKey {
            var tx = makeKeyTx(at: now, physicalKey: physicalKey)
            if Tx.took(invokeInputHandler(&tx, onFailure: true) { state, tx in hook(&state, ev, &tx) }, &tx) {
                applyTx(tx, at: now, why: why)
                return true
            }
        }
        if let fPath = focusedPath, let fIdx = nodeByPath[fPath] {
            var walkIdx: Int? = fIdx
            while let curIdx = walkIdx {
                if flatNodes[curIdx].effectiveInert { break }
                if let elOnKey = flatNodes[curIdx].el.handlers.onKey {
                    var tx = makeKeyTx(at: now, physicalKey: physicalKey, source: curIdx)
                    if invokeInputHandler(&tx, onFailure: true, { state, tx in elOnKey(&state, ev, &tx) }) {
                        applyTx(tx, at: now, why: why)
                        return true
                    }
                }
                if flatNodes[curIdx].el.isModal { break }
                walkIdx = flatNodes[curIdx].parentIndex
            }
            if let onInputKey = flatNodes[fIdx].el.handlers.onInputKey, !focusedInputDisabled() {
                var tx = makeKeyTx(at: now, physicalKey: physicalKey, source: fIdx)
                if runFieldKey(onInputKey, event: ev, node: flatNodes[fIdx], tx: &tx) {
                    applyTx(tx, at: now, why: why)
                    return true
                }
            }
        }
        if !appFirst, activeModalPath == nil, let hook = globalOnKey {
            var tx = makeKeyTx(at: now, physicalKey: physicalKey)
            if Tx.took(invokeInputHandler(&tx, onFailure: true) { state, tx in hook(&state, ev, &tx) }, &tx) {
                applyTx(tx, at: now, why: why)
                return true
            }
        }
        if case .modifier(_, pressed: false) = ev.key {
            return keyUp(ev, fromPhysicalRelease: false, at: now, why: why)
        }
        return false
    }
}
