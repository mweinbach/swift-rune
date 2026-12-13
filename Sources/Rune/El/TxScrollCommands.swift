import RuneMotion

/// Spring, input origin and long-distance policy for a viewport glide.
public struct ScrollGlide: Sendable, Equatable {
    public private(set) var spring = MotionTokens.GLIDE
    public private(set) var hand = false
    public private(set) var preJump = true

    public init() {}
    public static func new() -> Self { Self() }
    public static let `default` = Self()
    public func spring(_ spring: Spring) -> Self { var c = self; c.spring = spring; return c }
    public func hand(_ on: Bool = true) -> Self { var c = self; c.hand = on; return c }
    /// Disable to start the spring at the displayed offset even for distant targets.
    public func preJump(_ on: Bool) -> Self { var c = self; c.preJump = on; return c }
}

/// A keyed position independent of the current row order and estimated heights.
/// Positive local offsets mean the viewport starts inside the row.
public struct ScrollAnchor: Sendable, Equatable, Hashable {
    public var key: String
    public var localOffset: Double

    public init(_ key: String, localOffset: Double = 0) {
        self.key = key
        self.localOffset = localOffset.isFinite ? localOffset : 0
    }

    public init(key: String, localOffset: Double) { self.init(key, localOffset: localOffset) }

    public static func fromViewportOffset(_ key: String, _ viewportRelativeStart: Double) -> Self {
        Self(key, localOffset: viewportRelativeStart == 0 ? 0 : -viewportRelativeStart)
    }

    public var viewportRelativeStart: Double {
        localOffset.isFinite && localOffset != 0 ? -localOffset : 0
    }
}

extension El {
    /// Let wheel, magnify and rotate gestures reach the next painted surface.
    /// Clicks, hover, edge drags and middle-button scrolling still see this layer.
    public func wheelPassesBelow(_ on: Bool = true) -> Self {
        var copy = self
        if on != passesWheelBelow { copy.runtimeExtras["wheelPassesBelow"] = on ? true : nil }
        return copy
    }

    public var passesWheelBelow: Bool { runtimeExtra("wheelPassesBelow") as? Bool == true }
}

internal enum WheelRoute {
    case forwardTo(String)
    case release
}

extension Tx {
    internal static let wheelRouteKey = "wheelRoute"
    internal static let scrollReleaseKey = "scrollReleases"
    internal static let scrollBarPagesKey = "scrollBarPages"

    internal mutating func takeWheelRoute() -> WheelRoute? {
        runtimeActions.removeValue(forKey: Self.wheelRouteKey) as? WheelRoute
    }
    internal var directScrollPages: Set<Int> {
        get { runtimeActions[Self.scrollBarPagesKey] as? Set<Int> ?? [] }
        set { runtimeActions[Self.scrollBarPagesKey] = newValue }
    }
    public internal(set) var scrollReleaseKeys: [String] {
        get { runtimeActions[Self.scrollReleaseKey] as? [String] ?? [] }
        set { runtimeActions[Self.scrollReleaseKey] = newValue }
    }

    public mutating func scrollToGlide(_ key: String, x: Float, y: Float, options: ScrollGlide = .default) {
        var request = ScrollOffsetRequest(key: key, x: x, y: y, glide: options.spring, hand: options.hand)
        request.preJump = options.preJump
        scrollOffsetRequests.append(request)
    }

    public mutating func scrollToXF64(_ key: String, _ x: Double) {
        scrollOffsetRequests.append(.init(key: key, x64: x, y64: nil))
    }

    public mutating func scrollToYF64(_ key: String, _ y: Double) {
        scrollOffsetRequests.append(.init(key: key, x64: nil, y64: y))
    }

    public mutating func scrollToInstantF64(_ key: String, x: Double, y: Double) {
        scrollOffsetRequests.append(.init(key: key, x64: x, y64: y))
    }

    internal mutating func scrollByF64(_ key: String, dx: Double?, dy: Double?) {
        var request = ScrollOffsetRequest(key: key, x64: dx, y64: dy)
        request.relative = true
        scrollOffsetRequests.append(request)
    }

    public mutating func scrollToAnchor(_ anchor: ScrollAnchor) {
        scrollOffsetRequests.append(.init(key: anchor.key, x64: nil, y64: anchor.viewportRelativeStart, anchor: true))
    }

    /// A scrollbar action is a direct manipulation even if it jumps without a spring.
    public mutating func scrollBarTo(_ key: String, x: Float, y: Float) {
        var request = ScrollOffsetRequest(key: key, x: x, y: y)
        request.source = .direct
        scrollOffsetRequests.append(request)
    }

    public mutating func scrollBarTo(_ key: String, offset: Vec2) {
        scrollBarTo(key, x: offset.x, y: offset.y)
    }

    public mutating func scrollBarPage(_ key: String, _ pages: Int) {
        directScrollPages.insert(scrollPageRequests.count)
        scrollPage(key, pages)
    }

    /// Detach from the bottom without moving the viewport. Reading resumes at
    /// the same position when the next rows arrive, even before first overflow.
    public mutating func releaseStickBottom(_ key: String) { scrollReleaseKeys.append(key) }

    /// Forward this wheel event and the rest of its gesture to a named viewport.
    public mutating func forwardWheelTo(_ key: String) {
        runtimeActions[Self.wheelRouteKey] = WheelRoute.forwardTo(key)
    }

    /// Re-hit-test this wheel event without visiting the same handler twice.
    public mutating func releaseWheelOwner() { runtimeActions[Self.wheelRouteKey] = WheelRoute.release }
}
