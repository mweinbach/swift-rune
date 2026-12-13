// crates/rune/src/window/system_chrome.rs

/// Allowed interface orientations. The system decides which orientation to
/// present when several are allowed. An empty mask uses the system default.
public struct Orientations: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue & 15 }

    public static let none: Self = []
    public static let portrait = Self(rawValue: 1)
    public static let portraitUpsideDown = Self(rawValue: 2)
    public static let landscapeLeft = Self(rawValue: 4)
    public static let landscapeRight = Self(rawValue: 8)
    public static let landscape: Self = [.landscapeLeft, .landscapeRight]
    public static let allButUpsideDown: Self = [.portrait, .landscape]
    public static let all: Self = [.portrait, .portraitUpsideDown, .landscape]

    public var bits: UInt8 { rawValue }
    public static func fromBitsTruncate(_ bits: UInt8) -> Self { Self(rawValue: bits) }
    public func intersects(_ other: Self) -> Bool { !isDisjoint(with: other) }
    public func without(_ other: Self) -> Self { subtracting(other) }
    public static func | (lhs: Self, rhs: Self) -> Self { lhs.union(rhs) }
    public static func & (lhs: Self, rhs: Self) -> Self { lhs.intersection(rhs) }
    public static func |= (lhs: inout Self, rhs: Self) { lhs.formUnion(rhs) }
    public static func &= (lhs: inout Self, rhs: Self) { lhs.formIntersection(rhs) }
}

/// Edges at which the first swipe goes to the app before a system gesture.
public struct ScreenEdges: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue & 15 }

    public static let none: Self = []
    public static let top = Self(rawValue: 1)
    public static let left = Self(rawValue: 2)
    public static let bottom = Self(rawValue: 4)
    public static let right = Self(rawValue: 8)
    public static let all: Self = [.top, .left, .bottom, .right]

    public var bits: UInt8 { rawValue }
    public static func fromBitsTruncate(_ bits: UInt8) -> Self { Self(rawValue: bits) }
    public func intersects(_ other: Self) -> Bool { !isDisjoint(with: other) }
    public func without(_ other: Self) -> Self { subtracting(other) }
    public static func | (lhs: Self, rhs: Self) -> Self { lhs.union(rhs) }
    public static func & (lhs: Self, rhs: Self) -> Self { lhs.intersection(rhs) }
    public static func |= (lhs: inout Self, rhs: Self) { lhs.formUnion(rhs) }
    public static func &= (lhs: inout Self, rhs: Self) { lhs.formIntersection(rhs) }
}

public enum StatusBarStyle: UInt8, Hashable, Sendable {
    case auto, light, dark
}

/// Preferences for the system controls surrounding a mobile screen. They
/// remain readable through Cx on any host, even when the OS ignores them.
public struct SystemChrome: Hashable, Sendable {
    public var orientations: Orientations?
    public var statusBarHidden: Bool
    public var statusBarStyle: StatusBarStyle
    public var homeIndicatorAutoHidden: Bool
    public var deferredSystemGestureEdges: ScreenEdges

    public init(orientations: Orientations? = nil, statusBarHidden: Bool = false,
                statusBarStyle: StatusBarStyle = .auto, homeIndicatorAutoHidden: Bool = false,
                deferredSystemGestureEdges: ScreenEdges = []) {
        self.orientations = orientations
        self.statusBarHidden = statusBarHidden
        self.statusBarStyle = statusBarStyle
        self.homeIndicatorAutoHidden = homeIndicatorAutoHidden
        self.deferredSystemGestureEdges = deferredSystemGestureEdges
    }

    public func orientations(_ mask: Orientations) -> Self {
        var copy = self
        copy.orientations = mask
        return copy
    }

    public func defaultOrientations() -> Self {
        var copy = self
        copy.orientations = nil
        return copy
    }

    public func statusBarHidden(_ hidden: Bool) -> Self {
        var copy = self
        copy.statusBarHidden = hidden
        return copy
    }

    public func statusBarStyle(_ style: StatusBarStyle) -> Self {
        var copy = self
        copy.statusBarStyle = style
        return copy
    }

    public func homeIndicatorAutoHidden(_ hidden: Bool) -> Self {
        var copy = self
        copy.homeIndicatorAutoHidden = hidden
        return copy
    }

    public func deferredSystemGestureEdges(_ edges: ScreenEdges) -> Self {
        var copy = self
        copy.deferredSystemGestureEdges = edges
        return copy
    }

    internal func diff(_ next: Self) -> SystemChromeDiff {
        SystemChromeDiff(orientations: orientations != next.orientations,
                         statusBar: statusBarHidden != next.statusBarHidden || statusBarStyle != next.statusBarStyle,
                         homeIndicator: homeIndicatorAutoHidden != next.homeIndicatorAutoHidden,
                         deferredEdges: deferredSystemGestureEdges != next.deferredSystemGestureEdges)
    }

    /// Thirteen bits, with bit 4 distinguishing an empty mask from nil.
    internal func toPackedU16() -> UInt16 {
        var bits: UInt16 = orientations.map { UInt16($0.bits) | 16 } ?? 0
        if statusBarHidden { bits |= 32 }
        bits |= UInt16(statusBarStyle.rawValue) << 6
        if homeIndicatorAutoHidden { bits |= 256 }
        return bits | UInt16(deferredSystemGestureEdges.bits) << 9
    }

    internal static func fromPackedU16(_ bits: UInt16) -> Self {
        Self(orientations: bits & 16 == 0 ? nil : .fromBitsTruncate(UInt8(truncatingIfNeeded: bits)),
             statusBarHidden: bits & 32 != 0,
             statusBarStyle: StatusBarStyle(rawValue: UInt8((bits >> 6) & 3)) ?? .auto,
             homeIndicatorAutoHidden: bits & 256 != 0,
             deferredSystemGestureEdges: .fromBitsTruncate(UInt8(bits >> 9)))
    }
}

internal struct SystemChromeDiff: Equatable {
    var orientations: Bool
    var statusBar: Bool
    var homeIndicator: Bool
    var deferredEdges: Bool

    var any: Bool { orientations || statusBar || homeIndicator || deferredEdges }
}
