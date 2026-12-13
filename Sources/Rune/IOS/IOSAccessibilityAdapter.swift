import Foundation
import RuneMotion

// MARK: - iOS accessibility adapter (`a11y/ios.rs` `IosAdapter`, upstream f64ce275d)
//
// Per-view adapter uniting the tree mirror, the shared 100 ms scroll-pacing state machine
// (`AndroidA11yThrottle`, upstream `a11y::android::throttle`) and a queue of requests UIKit
// callbacks synthesized. UIKit calls arrive on the main thread inside the host view's own
// callbacks; requests are queued, the host is woken, and the next turn runs them on the runtime
// (`AccessibilityLink::queue_action` + `receive`).

/// Fraction of a scroll viewport one accessibility page scroll moves (`PAGE_FRACTION`, `scroll/x.rs`).
public let iosAccessibilityPageFraction: Float = 0.875

public final class IOSAccessibilityAdapter {
    public private(set) var tree = IOSAccessibilityTreeState()
    private var throttle = AndroidA11yThrottle.State.rest
    private var seq = Seq()
    public private(set) var isActive = false
    private var pending: [IOSAccessibilityRequest] = []
    private var settingsPending = false

    // RuneIOSView keeps table and list containers. Hand it the same projection
    // the adapter walked, only when the native host requests that hierarchy.
    internal var exportsHierarchy = false
    internal private(set) var hierarchy: AccessibilityNode?

    internal func takeHierarchy() -> AccessibilityNode? {
        defer { hierarchy = nil }
        return hierarchy
    }

    /// A settings notification is independent of assistive client activation.
    /// Read preferences on the runtime turn, outside UIKit's notification.
    public func requestSettingsRefresh() {
        guard !settingsPending else { return }
        settingsPending = true
        wake()
    }
    private weak var owner: AccessibilityActivity?
    private var lastFrame: AccessibilityFrameStamp?
    private var detach: (() -> Void)?
    private let wake: @Sendable () -> Void

    public init(wake: @escaping @Sendable () -> Void = {}) {
        self.wake = wake
    }

    public var elements: [IOSAccessibilityElement] { tree.elements }
    public var hasModal: Bool { tree.hasModal }

    public func activate() {
        guard !isActive else { return }
        isActive = true
    }

    /// Drops the mirrored tree when the assistive client disconnects or turns off.
    public func deactivate() {
        guard isActive else { return }
        isActive = false
        detach?()
        detach = nil
        owner = nil
        hierarchy = nil
        lastFrame = nil
        tree.clear()
        pending.removeAll()
        resetThrottle()
    }

    /// Queues one request and wakes the host to run it on its next turn (`queue_action`).
    public func queue(_ request: IOSAccessibilityRequest) {
        guard isActive, tree.frame(ofNode: request.target) != nil else { return }
        pending.append(request)
        wake()
    }

    /// Runs every queued request on `runtime` (`AccessibilityLink::receive`). Returns whether any ran.
    @discardableResult
    public func receive<State>(_ runtime: Runtime<State>, at now: Double = 0) -> Bool {
        var ran = false
        if settingsPending {
            settingsPending = false
            ran = runtime.readSystemAccessibilitySettings()
        }
        guard isActive, !pending.isEmpty else { return ran }
        guard owner === runtime.accessibilityActivity, !runtime.accessibilityActivity.viewChanged else {
            pending.removeAll()
            return ran
        }
        let requests = pending
        pending.removeAll()
        for request in requests {
            guard let frame = tree.frame(ofNode: request.target) else { continue }
            if runtime.performIOSAccessibilityRequest(request, targetFrame: frame, at: now) { ran = true }
        }
        return ran
    }

    /// Activates (if needed), drains queued requests, and builds the current element list
    /// immediately when UIKit queries `accessibilityElements` (`sync_immediate`).
    public func syncImmediate<State>(_ runtime: Runtime<State>, at now: Double = 0) -> IOSAccessibilitySyncOutcome {
        activate()
        receive(runtime, at: now)
        return apply(runtime)
    }

    /// Scroll-paced synchronization at the end of a UI frame (`sync_on_frame`).
    /// `scrolling` is true while any viewport has active scroll motion (`a11y_scroll_active`).
    public func syncOnFrame<State>(_ runtime: Runtime<State>, now: Double, scrolling: Bool) -> IOSAccessibilitySyncOutcome {
        guard isActive else { return IOSAccessibilitySyncOutcome() }
        if runtime.a11yAnnouncement.needsDelivery {
            resetThrottle()
            return apply(runtime)
        }
        return applyThrottle(runtime, event: .frame(now: now, scrolling: scrolling))
    }

    /// Runs a scheduled scroll-pacing flush wake for `attempt` (`sync_on_wake`).
    public func syncOnWake<State>(_ runtime: Runtime<State>, attempt: AttemptToken, now: Double, scrolling: Bool) -> IOSAccessibilitySyncOutcome {
        guard isActive else { return IOSAccessibilitySyncOutcome() }
        return applyThrottle(runtime, event: .wake(attempt: attempt, now: now, scrolling: scrolling))
    }

    /// Drops any pending scroll-hold timer (background, detach, shutdown).
    public func resetThrottle() {
        _ = AndroidA11yThrottle.step(seq: &seq, state: &throttle, event: .reset)
    }

    private func apply<State>(_ runtime: Runtime<State>) -> IOSAccessibilitySyncOutcome {
        if owner !== runtime.accessibilityActivity {
            detach?()
            tree.clear()
            pending.removeAll()
            owner = runtime.accessibilityActivity
            hierarchy = nil
            lastFrame = nil
            detach = { [weak runtime] in
                runtime?.setAccessibilityActive(false)
                runtime?.announcementConsumerActive = false
            }
        }
        runtime.setAccessibilityActive(true)
        guard !runtime.accessibilityActivity.viewChanged else { return IOSAccessibilitySyncOutcome() }
        let announcement = runtime.nextNativeAnnouncement()
        let stamp = runtime.accessibilityFrameStamp(title: runtime.windowTitle, announcement: announcement)
        if let stamp, stamp == lastFrame {
            runtime.finishNativeAnnouncement()
            return IOSAccessibilitySyncOutcome()
        }
        let root = runtime.nativeAccessibilitySnapshot()
        if exportsHierarchy { hierarchy = root }
        let applied = tree.apply(root: root, announcement: announcement)
        lastFrame = stamp
        runtime.finishNativeAnnouncement()
        var out = IOSAccessibilitySyncOutcome()
        out.changed = applied.changed
        out.notifications = applied.notifications
        return out
    }

    private func applyThrottle<State>(_ runtime: Runtime<State>, event: AndroidA11yThrottle.Event) -> IOSAccessibilitySyncOutcome {
        var out = IOSAccessibilitySyncOutcome()
        for effect in AndroidA11yThrottle.step(seq: &seq, state: &throttle, event: event) {
            switch effect {
            case .syncNow:
                let applied = apply(runtime)
                out.changed = out.changed || applied.changed
                out.notifications += applied.notifications
            case .wakeAfter(let attempt, let delay):
                out.wakeAfter = (attempt, delay)
            }
        }
        return out
    }

    // MARK: UIKit callback entry points

    public func activateAction(_ id: String) -> IOSAccessibilityRequest? { tree.activateRequest(id) }
    public func incrementAction(_ id: String) -> IOSAccessibilityRequest? { tree.incrementRequest(id) }
    public func decrementAction(_ id: String) -> IOSAccessibilityRequest? { tree.decrementRequest(id) }
    public func contextMenu(_ id: String) -> IOSAccessibilityRequest? { tree.contextMenuRequest(id) }

    public func customAction(_ id: String, actionID: Int32) -> IOSAccessibilityRequest? {
        tree.customActionRequest(id, actionID: actionID)
    }
    public func focusActions(_ id: String) -> [IOSAccessibilityRequest] { tree.focusRequests(id) }
    public func scrollAction(_ target: String?, rawDirection: Int) -> IOSAccessibilityRequest? {
        tree.scrollRequest(target, rawDirection: rawDirection)
    }
}

public extension Runtime {
    /// Deliver directly to the reader's mounted scroll container, even if a floating
    /// control covers its center. `targetFrame` remains accepted for source compatibility.
    @discardableResult
    func performIOSAccessibilityRequest(
        _ request: IOSAccessibilityRequest,
        targetFrame: IOSAccessibilityFrame? = nil,
        at now: Double = 0
    ) -> Bool {
        switch request.action {
        case .press: return accessibilityAction(request.target, .press, at: now)
        case .expand: return accessibilityAction(request.target, .expand, at: now)
        case .collapse: return accessibilityAction(request.target, .collapse, at: now)
        case .focus: return accessibilityAction(request.target, .focus, at: now)
        case .increment: return accessibilityAction(request.target, .increment, at: now)
        case .decrement: return accessibilityAction(request.target, .decrement, at: now)
        case .scrollIntoView: return accessibilityAction(request.target, .scrollIntoView, at: now)
        case .showContextMenu: return accessibilityAction(request.target, .showContextMenu, at: now)
        case .customAction(let id): return accessibilityCustomAction(request.target, actionID: id, at: now)
        case .scrollPage(let direction):
            let action: AccessibilityAction = switch direction {
            case .scrollUp: .scrollUp
            case .scrollDown: .scrollDown
            case .scrollLeft: .scrollLeft
            case .scrollRight: .scrollRight
            }
            return accessibilityAction(request.target, action, at: now)
        }
    }
}
