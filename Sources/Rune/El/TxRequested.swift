public enum FocusKind: Equatable, Sendable {
    case focus, whenShown, `return`
}

public struct FocusRequest: Equatable, Sendable {
    public var scope: String?
    public var key: String
    public var ring: Bool
    public var kind: FocusKind

    public init(scope: String? = nil, key: String, ring: Bool, kind: FocusKind) {
        self.scope = scope
        self.key = key
        self.ring = ring
        self.kind = kind
    }
}

public typealias RevealRequest = ScrollRevealRequest

/// Immutable observations of a transaction, suitable for testing a handler in isolation.
public struct Requested {
    fileprivate let tx: Tx

    public func wakes() -> [Double] { tx.wakeAfterSecondsList }
    public func keyedWakes() -> [KeyedWakeRequest] { tx.keyedWakes }

    /// The shortest requested delay in seconds, excluding cancelled timers.
    public func nextWake() -> Double? {
        var soonest = tx.wakeAfterSeconds
        let sampled = tx.wallNow
        for deadline in tx.wallWakes {
            let delay = WallTime.delay(until: deadline, now: sampled)
            soonest = min(soonest ?? delay, delay)
        }
        for wake in tx.keyedWakes {
            let wall = wake.wallDeadline.map { WallTime.delay(until: $0, now: sampled) }
            if let delay = wall ?? wake.kind.delay(from: tx.clock) {
                soonest = min(soonest ?? delay, delay)
            }
        }
        return soonest
    }

    public func poll() -> Bool { tx.requestPollRequested }
    public func instant() -> Bool { tx.commitKind.snaps }
    public func settle() -> Bool { tx.commitKind.lands }
    public func animated() -> Bool { tx.askedMotion && !instant() }
    public func liveOnly() -> Bool { tx.liveOnlyRequested }
    public func localOnly() -> Bool { tx.localOnlyRequested }

    public func focus() -> FocusRequest? {
        guard let key = tx.requestedFocusKey else { return nil }
        return .init(scope: tx.requestedFocusScope, key: key, ring: tx.requestedFocusVisible,
                     kind: tx.focusAskedByReturn ? .return : tx.focusAskedWhenShown ? .whenShown : .focus)
    }

    public func blur() -> Bool { tx.blurFocusRequested }
    public func reveals() -> [RevealRequest] { tx.scrollRevealRequests }
    public func scrollsToBottom() -> [(key: String, animated: Bool)] { tx.scrollBottomRequests }
    public func shell() -> Shell? { tx.shellRequest }
    public func title() -> String? { tx.windowTitle }
    public func announcements() -> [(text: String, politeness: LiveRegionPoliteness)] { tx.announcementRequests }
    public func announcement() -> (text: String, politeness: LiveRegionPoliteness)? { tx.announcement }
}

extension Tx {
    /// Creates a transaction at a known logical clock value, without mounting a view.
    public static func at(_ clock: Double) -> Self {
        var tx = Self()
        tx.clock = clock
        return tx
    }

    /// Captures current requests, including the last operation per keyed timer.
    public func requested() -> Requested { Requested(tx: self) }

    internal static let announcementsKey = "announcements"

    internal var announcementRequests: [(text: String, politeness: LiveRegionPoliteness)] {
        get {
            if let all = runtimeActions[Self.announcementsKey] as? [(String, LiveRegionPoliteness)] { return all }
            return (announcement ?? announcementRequest).map { [$0] } ?? []
        }
        set {
            runtimeActions[Self.announcementsKey] = newValue
            announcement = newValue.last
        }
    }
}
