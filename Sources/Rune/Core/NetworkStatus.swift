/// Last network route reported by this window's host. Unknown connectivity
/// is provisionally online so an absent platform monitor never blocks work.
public enum NetworkKind: Sendable, Hashable, CaseIterable {
    case unknown, offline, wifi, cellular, wired, other

    public static let wiFi = NetworkKind.wifi
}

public struct NetworkStatus: Sendable, Hashable {
    public var online: Bool
    public var expensive: Bool
    public var constrained: Bool
    public var kind: NetworkKind

    public init(online: Bool = true, expensive: Bool = false, constrained: Bool = false,
                kind: NetworkKind = .unknown) {
        self.online = online
        self.expensive = online && expensive
        self.constrained = online && constrained
        self.kind = online ? (kind == .offline ? .unknown : kind) : .offline
    }

    public static let unknown = Self()
    public static let offline = Self(online: false)
    public static func onlineWith(_ kind: NetworkKind) -> Self { Self(kind: kind) }
    public var isOnline: Bool { online }
    public var isOffline: Bool { !online }
    public var isMetered: Bool { expensive || constrained }

    public func sanitized() -> Self {
        Self(online: online, expensive: expensive, constrained: constrained, kind: kind)
    }
}
