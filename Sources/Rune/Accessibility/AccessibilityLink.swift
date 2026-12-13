import Foundation

/// An assistive client's thread-safe inbox. Call `receive` and `service` on the
/// window's runtime thread. The client may post requests from any thread.
public final class AccessibilityLink: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingActivate: Bool?
    private var actions: [SemanticRequest] = []
    private var revision: SemanticRevision = .none
    private var hasClient = false
    private var active = false
    private let wake: @Sendable () -> Void

    // The detached projection API has no Runtime and keeps its own diff cache.
    private let detached = AccessibilityTreeState()
    private var detachedFirst: SemanticRevision = .none
    private weak var session: SemanticSession?

    public init(wake: @escaping @Sendable () -> Void = {}) { self.wake = wake }

    public var isActive: Bool { lock.withLock { active } }
    public var publishedRevision: SemanticRevision { lock.withLock { revision } }

    public func activate() {
        lock.withLock {
            hasClient = true
            pendingActivate = true
            revision = .none
        }
        wake()
    }

    public func deactivate() {
        lock.withLock {
            hasClient = true
            pendingActivate = false
            actions.removeAll(keepingCapacity: true)
            revision = .none
        }
        wake()
    }

    public func enqueueAction(nodeID: String, action: AccessibilityAction, value: String? = nil) {
        enqueue(nodeID, action, value: value, revision: nil)
    }

    /// Adapters that capture a revision with the event can pass it back even if
    /// subsequent incremental updates have already been published.
    public func enqueueAction(nodeID: String, action: AccessibilityAction, value: String? = nil,
                              revision: SemanticRevision) {
        enqueue(nodeID, action, value: value, revision: revision)
    }

    /// Preserve typed adapter data across the queue, including both precise viewport axes.
    public func enqueueAction(nodeID: String, action: AccessibilityAction, data: AccessibilityActionValue,
                              revision: SemanticRevision? = nil) {
        guard action.acceptsScrollData(data) else { return }
        enqueue(nodeID, action, value: nil, revision: revision, data: data)
    }

    public func enqueueNumericSetValue(nodeID: String, value: Double) {
        guard value.isFinite else { return }
        enqueueAction(nodeID: nodeID, action: .setValue, value: String(value))
    }

    private func enqueue(_ id: String, _ action: AccessibilityAction, value: String?,
                         revision captured: SemanticRevision?, data: AccessibilityActionValue? = nil) {
        lock.withLock {
            let fence: SemanticActionFence = hasClient || captured != nil
                ? .generation(captured ?? revision) : .unfenced
            let request = SemanticRequest(id: id, action: action, value: value, fence: fence, data: data)
            // Repeated numeric SetValue before a frame replaces earlier steps. Keep
            // coalescing within one fence so stale events cannot cancel a live one.
            if request.numeric {
                actions.removeAll { $0.fence == request.fence && request.supersedes($0) }
            }
            actions.append(request)
        }
        wake()
    }

    /// Enqueue a partial UIA update under the same lock and generation
    /// fence as the rest of an accessibility inbox.
    internal func enqueueScrollOffset(nodeID: String, x: Double?, y: Double?) {
        lock.withLock {
            actions.append(.init(id: nodeID, action: .setScrollOffset, value: nil,
                                 fence: .generation(revision), offsets: .init(x: x, y: y)))
        }
        wake()
    }

    private var resetPending: Bool { lock.withLock { pendingActivate != nil } }

    private func take() -> (transition: Bool?, requests: [SemanticRequest]) {
        lock.withLock {
            let change = pendingActivate
            if let change { active = change }
            pendingActivate = nil
            let batch = actions
            if !batch.isEmpty { actions = [] }
            return (change, batch)
        }
    }

    private func record(_ published: SemanticRevision) {
        lock.withLock {
            // An in-flight adapter reset owns the inbox until the next turn.
            if pendingActivate == nil && active { revision = published }
        }
    }

    /// Admit requests for the current generation. Delivery takes place in the
    /// next input turn and rechecks the mount, visibility, session and actions.
    @discardableResult
    public func receive<State>(runtime: Runtime<State>) -> Bool {
        let batch = take()
        let activity = runtime.accessibilityActivity
        if batch.transition == false {
            if activity.session?.link === self {
                runtime.setAccessibilityActive(false)
                runtime.announcementConsumerActive = false
            }
            session = nil
            return false
        }
        guard isActive else { return false }
        if batch.transition == true || session == nil || activity.session !== session {
            runtime.setAccessibilityActive(true)
            let adopted = SemanticSession(link: self)
            activity.session = adopted
            session = adopted
            lock.withLock { revision = .none }
        }

        var queued = false
        for request in batch.requests {
            guard case .generation = request.fence else { continue }
            do {
                try runtime.enqueueSemanticAction(request)
                RuneDiagnosticLog.a11y("\(request.action.rawValue) on \(String(reflecting: request.id)) queued")
                queued = true
            } catch {
                RuneDiagnosticLog.a11y("\(request.action.rawValue) on \(String(reflecting: request.id)) refused (\(error))")
                continue
            }
        }
        if queued { runtime.waker.wake() }
        return queued || activity.viewChanged
    }

    /// Publish the initial tree after a view observing `Cx.a11yActive` has rebuilt.
    /// Each emitted update advances the runtime's counter, including a new
    /// adapter adopting an already-running window.
    @discardableResult
    public func service<State>(runtime: Runtime<State>, windowTitle: String,
                               now: Double = AccessibilityAnnouncement.clock()) -> AccessibilityTreeUpdate? {
        service(runtime: runtime, windowTitle: windowTitle, now: now, paced: false)
    }

    @discardableResult
    internal func service<State>(runtime: Runtime<State>, windowTitle: String,
                                 now: Double, paced: Bool) -> AccessibilityTreeUpdate? {
        receive(runtime: runtime)
        let activity = runtime.accessibilityActivity
        guard let session, activity.session === session, activity.active, !activity.viewChanged, !resetPending else {
            return nil
        }
        if paced && !runtime.shouldSyncDesktopAccessibility(heldWords: session.tree.held, at: now) {
            return nil
        }
        let announcement = runtime.nextNativeAnnouncement(held: session.tree.held)
        let stamp = runtime.accessibilityFrameStamp(title: windowTitle, announcement: announcement)
        if session.tree.alreadyPublished(stamp) {
            runtime.finishNativeAnnouncement()
            return nil
        }
        let started = RuneDiagnosticLog.accessibility ? RuneExecutionContext.uptimeNanoseconds : nil
        let update: AccessibilityTreeUpdate?
        if let focus = session.tree.focusUpdate(stamp, runtime: runtime, windowTitle: windowTitle) {
            update = focus
        } else {
            let root = runtime.nativeAccessibilitySnapshot()
            guard activity.session === session, !activity.viewChanged, !resetPending else { return nil }
            let reusable = stamp != nil && runtime.a11yModalGatePath == nil &&
                runtime.nodeByPath.count == runtime.flatNodes.count && runtime.virtualLists.isEmpty
            update = session.tree.diffProjected(root: root, windowTitle: windowTitle, announcement: announcement, now: now,
                cache: reusable ? runtime.accessibilityProjectionCache : nil, byPath: runtime.nodeByPath)
            session.tree.lastFrame = stamp
        }
        runtime.finishNativeAnnouncement(held: session.tree.held)
        guard var result = update else { return nil }
        activity.lastRevision.advance()
        result.revision = activity.lastRevision
        session.current = result.revision
        if result.isFullTree { session.first = result.revision }
        record(result.revision)
        if let started {
            let us = (RuneExecutionContext.uptimeNanoseconds &- started) / 1_000
            RuneDiagnosticLog.a11y("update (\(result.revision)): \(result.updatedNodes.count) nodes in \(us) us")
        }
        return result
    }

    /// Service a detached tree. This also preserves direct use as a numeric
    /// action coalescer before a platform client attaches.
    public func service(
        rootNode: AccessibilityNode?,
        windowTitle: String,
        announcement: AccessibilityAnnouncement? = nil,
        now: Double = AccessibilityAnnouncement.clock(),
        actionHandler: ((String, AccessibilityAction, String?) -> Bool)? = nil
    ) -> AccessibilityTreeUpdate? {
        serviceTyped(rootNode: rootNode, windowTitle: windowTitle, announcement: announcement, now: now) {
            id, action, data in
            guard let handler = actionHandler else { return false }
            switch data {
            case nil: return handler(id, action, nil)
            case .text(let text)?: return handler(id, action, text)
            case .number(let number)?: return handler(id, action, String(number))
            case .scrollOffset?, .scrollUnit?: return false
            }
        }
    }

    /// Detached adapter variant retaining exact offsets and scroll units.
    public func serviceTyped(
        rootNode: AccessibilityNode?,
        windowTitle: String,
        announcement: AccessibilityAnnouncement? = nil,
        now: Double = AccessibilityAnnouncement.clock(),
        actionHandler: (String, AccessibilityAction, AccessibilityActionValue?) -> Bool
    ) -> AccessibilityTreeUpdate? {
        let batch = take()
        if let transition = batch.transition {
            detachedFirst = .none
            if transition { detached.forceFullUpdate() } else { detached.reset() }
        }
        for req in batch.requests {
            if case .generation(let requested) = req.fence {
                guard detachedFirst != .none, requested >= detachedFirst,
                      requested <= publishedRevision, let rootNode,
                      rootNode.containsSemanticTarget(req.id) else { continue }
            }
            _ = actionHandler(req.id, req.action, req.data ?? req.value.map(AccessibilityActionValue.text))
        }
        guard isActive, let rootNode,
              let update = detached.diff(root: rootNode, windowTitle: windowTitle, announcement: announcement, now: now)
        else { return nil }
        if update.isFullTree { detachedFirst = update.revision }
        record(update.revision)
        return update
    }

    /// A recent announcement was withheld from the initial tree and needs another frame.
    public var needsFollowUp: Bool { session?.tree.held ?? detached.held }
}

private extension AccessibilityNode {
    func containsSemanticTarget(_ target: String) -> Bool {
        if TextUTF8Key.equalBytes(id, target) || runtimePath.map({ TextUTF8Key.equalBytes($0, target) }) == true {
            return true
        }
        return children.contains { $0.containsSemanticTarget(target) }
    }
}
