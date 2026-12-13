import RuneMotion

/// Sequence number of a published accessibility update in a window's runtime.
/// Incremental changes to labels, selection, scrolling or geometry keep older
/// requests valid. A new full publication starts a new generation.
public struct SemanticRevision: RawRepresentable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let none = Self(rawValue: 0)
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var description: String { "r\(rawValue)" }

    mutating func advance() {
        self = Self(rawValue: rawValue + 1)
    }
}

internal enum SemanticActionFence: Sendable, Equatable {
    case unfenced
    case generation(SemanticRevision)
}

internal enum SemanticActionRejection: Error, Equatable {
    case inactiveTree
    case resetPending
    case staleRevision(requested: SemanticRevision, current: SemanticRevision)
    case nodeUnmounted
    case unsupported
}

internal struct SemanticRequest: Sendable {
    let id: String
    let action: AccessibilityAction
    let value: String?
    let fence: SemanticActionFence
    var data: AccessibilityActionValue?
    /// Native scroll percentages can leave one axis untouched.
    var offsets: AccessibilityViewportOffsets?

    var numeric: Bool {
        guard action == .setValue else { return false }
        if case .number? = data { return true }
        return data == nil && value.flatMap(Double.init) != nil
    }

    func supersedes(_ old: Self) -> Bool {
        numeric && (old.action == .setValue || old.action == .increment || old.action == .decrement)
            && TextUTF8Key.equalBytes(old.id, id)
    }
}

internal struct QueuedSemanticAction {
    let request: SemanticRequest
    let path: String
    let nodeID: NodeId
}

/// This state lives on the runtime thread. Only the link inbox crosses threads.
/// Removing a session invalidates everything it queued, even when the same link
/// immediately adopts the runtime again.
internal final class SemanticSession {
    weak var link: AccessibilityLink?
    let tree = AccessibilityTreeState()
    var first: SemanticRevision = .none
    var current: SemanticRevision = .none
    var pending: [QueuedSemanticAction] = []

    init(link: AccessibilityLink) { self.link = link }
}

extension Runtime {
    internal func checkSemanticAction(_ id: String, fence: SemanticActionFence) throws(SemanticActionRejection) -> Int {
        let activity = accessibilityActivity
        if case .generation(let requested) = fence {
            guard activity.active, let session = activity.session else { throw .inactiveTree }
            guard session.first != .none, !activity.viewChanged else { throw .resetPending }
            guard requested != .none, requested >= session.first, requested <= session.current else {
                throw .staleRevision(requested: requested, current: session.current)
            }
        }
        guard let index = a11yTargetIndex(id), a11yAllowed(index) else { throw .nodeUnmounted }
        if case .generation = fence {
            guard activity.session?.tree.published(path: flatNodes[index].path) == true,
                  a11yProxyReachable(index) else { throw .nodeUnmounted }
        }
        return index
    }

    /// Check admission against the latest published tree, then remember the
    /// mounted identity. The eventual drain uses that exact path, never a new
    /// occurrence of an authored key.
    internal func enqueueSemanticAction(_ request: SemanticRequest) throws(SemanticActionRejection) {
        guard let session = accessibilityActivity.session else { throw .inactiveTree }
        let index = try checkSemanticAction(request.id, fence: request.fence)
        let node = flatNodes[index]
        let action = request.action
        if action.isViewportScroll {
            guard a11yScrollEnabled(action, on: node) else { throw .unsupported }
            if let offsets = request.offsets {
                guard action == .setScrollOffset, offsets.usable(on: index, in: self) else { throw .unsupported }
            } else if !action.acceptsScrollData(request.data) { throw .unsupported }
        } else if let explicit = node.el._cold?.a11yProxy?.actions {
            guard explicit.permits(action), a11yActionAncestor(of: index) != nil else { throw .unsupported }
        } else {
            guard a11yTakes(action, on: node) || a11yActionAncestor(of: index) != nil else { throw .unsupported }
        }
        if action == .setValue && request.value == nil && request.data == nil { throw .unsupported }
        if request.numeric {
            session.pending.removeAll { node.nodeId == $0.nodeID && request.supersedes($0.request) }
        }
        session.pending.append(.init(request: request, path: node.path, nodeID: node.nodeId))
    }

    internal func drainSemanticActions(at now: Double) {
        guard let session = accessibilityActivity.session, !session.pending.isEmpty else { return }
        let batch = session.pending
        session.pending.removeAll()
        for item in batch {
            // A recovery hook can restore the app immediately, without making
            // the failed turn's remaining requests valid again.
            if panicRecovery.caughtInFrame { break }
            let request = item.request
            guard accessibilityActivity.session === session,
                  let index = try? checkSemanticAction(item.path, fence: request.fence),
                  item.nodeID == flatNodes[index].nodeId,
                  TextUTF8Key.equalBytes(item.path, flatNodes[index].path) else {
                RuneDiagnosticLog.a11y("drain: dropped \(request.action.rawValue) on \(String(reflecting: item.path)) (stale target)")
                continue
            }
            if let offsets = request.offsets {
                _ = performAccessibilityOffset(item.path, offsets: offsets, at: now)
                continue
            }
            let value: AccessibilityActionValue? = request.data ?? request.value.map { value in
                if !flatNodes[index].el.hasEditLens, let number = Double(value) { return .number(number) }
                return .text(value)
            }
            _ = accessibilityAction(item.path, request.action, value: value, at: now)
        }
    }
}
