import Foundation

/// A copied request shares its open bit with the delivered menu. The
/// window's bit lives longer, across replacements. Read dependencies for
/// these two observations must therefore be independent.
final class PopupOpenSignal: @unchecked Sendable {
    private let current: Tracked<Bool>
    private let lock = NSLock()
    private var path: [Int] = []

    var submenu: [Int] {
        get { lock.withLock { path } }
        set { lock.withLock { path = newValue } }
    }

    func update(_ open: Bool?, at branch: [Int]) {
        lock.withLock {
            let includesBranch = path.starts(with: branch)
            if open ?? !includesBranch {
                path = branch
            } else if includesBranch {
                path = Array(branch.dropLast())
            }
        }
    }

    init(_ initial: Bool) { current = Tracked(initial) }

    func read() -> Bool {
        if let memo = MemoScope.current {
            memo.record(.tracked(cellId: current.id, version: current.version))
        }
        return current.value
    }

    func set(_ open: Bool) { current.set(open) }
}

extension Cx {
    /// Whether the app is currently presenting an in-window menu. A
    /// deferred pick has already closed the menu, even before its callback.
    public func popupMenuFallbackOpen() -> Bool { envState.popupOpen?.read() ?? false }
}

enum PopupFallbackEvent {
    case open(anchorKey: String?, fieldPath: String?, queuedBehind: Int)
    case resolve(String?, deferred: Bool)
    case postCommit, supersede, dismiss
}

enum PopupFallbackEffect: Equatable {
    case deliver
    case resolve(String?)
}

enum PopupFallbackState: Equatable {
    case idle
    case open(token: UInt64, anchorKey: String?, fieldPath: String?, queuedBehind: Int)
    case deferredPick(token: UInt64, id: String, fieldPath: String?)

    var isActive: Bool { self != .idle }

    var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    mutating func step(_ event: PopupFallbackEvent, sequence: inout UInt64) -> PopupFallbackEffect? {
        switch event {
        case let .open(anchor, field, count):
            guard !isActive else { return nil }
            sequence &+= 1
            self = .open(token: sequence, anchorKey: anchor, fieldPath: field, queuedBehind: count)
            return .deliver
        case let .resolve(picked, deferred):
            switch self {
            case .idle: return nil
            case let .open(token, _, field, _):
                if let picked, deferred {
                    self = .deferredPick(token: token, id: picked, fieldPath: field)
                    return nil
                }
            case .deferredPick:
                guard picked == nil else { return nil }
            }
            self = .idle
            return .resolve(picked)
        case .postCommit:
            guard case .deferredPick(_, let picked, _) = self else { return nil }
            self = .idle
            return .resolve(picked)
        case .dismiss, .supersede:
            guard isActive else { return nil }
            self = .idle
            return .resolve(nil)
        }
    }
}

/// The application menu is an owner of the ordinary popup queue. Native
/// presenters therefore never open another copy of its current request.
final class PopupFallback {
    private var nextToken: UInt64 = 0
    private(set) var state: PopupFallbackState = .idle
    let open = PopupOpenSignal(false)
    var request: PopupOpenSignal?
    var inWindow = false

    deinit { request?.set(false) }

    /// Hand a native in-window presenter’s answer to the same post-commit
    /// step used by an application popup. Its own modal still blocks the
    /// field until the closing commit, and it never owned the app open bit.
    func deferFieldPick(_ id: String, field: String) -> Bool {
        guard !state.isActive else { return false }
        nextToken &+= 1
        state = .deferredPick(token: nextToken, id: id, fieldPath: field)
        return true
    }

    func step(_ event: PopupFallbackEvent) -> PopupFallbackEffect? {
        let wasOpen = state.isOpen
        let effect = state.step(event, sequence: &nextToken)
        if state.isOpen != wasOpen {
            open.set(state.isOpen)
            if !state.isOpen {
                request?.set(false)
                request = nil
            }
        }
        return effect
    }
}

extension Runtime {
    var popupFallbackActive: Bool { popupFallback.state.isActive }

    /// The preference is independent of whether a callback is installed.
    public func inWindowPopupMenus() -> Bool { popupFallback.inWindow }

    var usesPopupFallback: Bool {
        guard onPopupMenu != nil else { return false }
        if forcePopupMenuFallback { return true }
        #if os(WASI)
        return false
        #else
        return !browserOwnsOverlays && (popupFallback.inWindow || !popupMenuSupported())
        #endif
    }

    @discardableResult
    private func stepPopupFallback(_ event: PopupFallbackEvent) -> PopupFallbackEffect? {
        let was = popupFallback.state.isOpen
        let effect = popupFallback.step(event)
        if was != popupFallback.state.isOpen {
            dirtyCommit(at: currentTime, inputChange: false)
        }
        return effect
    }

    func clearPopupFallback() {
        if popupFallbackActive { stepPopupFallback(.dismiss) }
    }

    func dismissPopupFallback(superseded: Bool = false) {
        guard popupFallbackActive else { return }
        if case .resolve = stepPopupFallback(superseded ? .supersede : .dismiss) {
            try? resolvePopup(nil)
        }
    }

    func latchPopupResolution(_ picked: String?) {
        guard popupFallbackActive else { return }
        if let picked {
            guard let front = popupQueue.front,
                  (try? front.menu.checkSelectable(id: picked)) != nil else { return }
        }
        if case let .resolve(id) = stepPopupFallback(.resolve(picked, deferred: activeModalPath != nil)) {
            try? resolvePopup(id)
        }
    }

    /// Incoming requests supersede an app-delivered menu. Requests in
    /// one transaction stay ordered behind the first, without dismissal.
    func supersedePopupBeforeEnqueue() {
        guard !OffscreenScope.dialogsSuppressed else { return }
        if popupFallbackActive {
            dismissPopupFallback(superseded: true)
        } else if frontIsTextMenu() {
            try? resolvePopup(nil)
        }
    }

    @discardableResult
    private func commitPopupChanges(at now: Double) -> Bool {
        guard needsCommit else { return false }
        hasExternalDirtyCommit = false
        popupNeedsLayout = false
        flushPendingCommitIfNeeded(at: now, routed: false)
        return true
    }

    /// Process a valid deferred pick only after the modal has had its
    /// closing commit. This lets cut, paste and focus target the field
    /// underneath. Never target a replacement field after unmount.
    private func finishDeferredPopup(at now: Double) -> Bool {
        guard case .deferredPick(_, _, let field) = popupFallback.state,
              case .resolve(let id) = stepPopupFallback(.postCommit) else { return false }
        let missing = field.map { path in
            guard let i = nodeByPath[path] else { return true }
            return flatNodes[i].isHidden || subtreeExiting(i)
        } ?? false
        do { try resolvePopup(missing ? nil : id) }
        catch { try? resolvePopup(nil) }
        return commitPopupChanges(at: now)
    }

    /// Give the application the same validated request and projected
    /// anchor as the native presenter. Synchronous replies, including
    /// replies that open another menu, share this frame's transaction.
    @discardableResult
    func deliverPopupFallbackAndReleasePointerIfNeeded(at now: Double) -> Bool {
        guard !OffscreenScope.dialogsSuppressed else { return false }
        var changed = false
        if finishDeferredFieldMenu(at: now) { changed = commitPopupChanges(at: now) }
        changed = finishDeferredPopup(at: now) || changed
        if case let .open(_, anchor, _, queuedBehind) = popupFallback.state {
            if popupQueue.count > queuedBehind + 1 {
                dismissPopupFallback(superseded: true)
                changed = commitPopupChanges(at: now) || changed
            } else if let anchor, anchorRect(forKey: anchor) == nil {
                dismissPopupFallback()
                changed = commitPopupChanges(at: now) || changed
            }
        }
        guard !popupQueue.isEmpty else {
            clearPopupFallback()
            return changed
        }
        guard usesPopupFallback else {
            if !popupFallbackActive { releasePointerForPopup(at: now) }
            return changed
        }

        // A handler may answer immediately and enqueue another menu.
        // Yield a long chain to the next frame.
        for _ in 0..<16 {
            guard !popupFallbackActive, !frontIsTextMenu(), !popupWaitsForLayout,
                  let hook = onPopupMenu, let head = popupQueue.front,
                  let result = takePopupForPresentation(fallback: true) else { break }
            if case let .success(show) = result {
                let key: String?
                if case .key(let anchor) = head.anchor { key = anchor } else { key = nil }
                let field = head.fieldPath
                let event = PopupFallbackEvent.open(anchorKey: key, fieldPath: field,
                                                    queuedBehind: max(0, popupQueue.count - 1))
                guard stepPopupFallback(event) == .deliver else { break }
                let request = PopupMenuRequest.fromShow(show, anchor: head.anchor, zoom: zoom())
                popupFallback.request = request.openSignal
                var tx = makeTx(at: now)
                tx.instant()
                invokeInputHandler(&tx) { state, tx in hook(&state, request, &tx) }
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
            }
            changed = commitPopupChanges(at: now) || changed
        }
        if !popupFallbackActive && !popupQueue.isEmpty && !frontIsTextMenu() { waker.wake() }
        return changed
    }
}
