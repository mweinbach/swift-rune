import RuneMotion

public let DEFAULT_HISTORY_CAPACITY = 16
public let MAX_HISTORY_CAPACITY = 64
public let DEFAULT_MAX_EXTRAPOLATION_S = 0.016
public let HARD_MAX_EXTRAPOLATION_S = 0.032
public let DEFAULT_CHANNEL_CAPACITY = 64
public let DEFAULT_MAX_CATCHUP_TICKS = 32
public let DEFAULT_MAX_CONFIRM_LAG_S = 0.050
public let DEFAULT_MAX_IN_FLIGHT_GPU_FRAMES = 3

// Keep resource generations and IDs distinct at call sites. Generations wrap
// naturally. Content keys reserve zero for an uninitialized backing.
public struct RetainedLayerId: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct TargetId: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct TargetGeneration: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt32
    public init(_ value: UInt32 = 0) { rawValue = value }
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt32) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(rawValue &+ 1) }
}

public struct FrameId: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(rawValue &+ 1) }
}

public struct SceneGeneration: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(rawValue &+ 1) }
}

public struct SurfaceGeneration: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(rawValue &+ 1) }
}

public struct DeviceGeneration: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(rawValue &+ 1) }
}

public struct ResourceFence: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LayerContentKey: RawRepresentable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
    public var rawValue: UInt64
    public init(_ value: UInt64 = 0) { rawValue = value }
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public func next() -> Self { Self(max(1, rawValue &+ 1)) }
}

@inline(__always)
func presentClamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
    let lo = lower.isFinite ? lower : 0
    let hi = upper.isFinite ? max(upper, lo) : lo
    return value.isFinite ? min(hi, max(lo, value)) : lo
}

@inline(__always)
func presentScale(_ value: Float) -> Float { value.isFinite && value > 0 ? value : 1 }

@inline(__always)
func presentVector(_ value: Vec2) -> Vec2 {
    Vec2(value.x.isFinite ? value.x : 0, value.y.isFinite ? value.y : 0)
}

public enum FallbackReason: Int, CaseIterable, Sendable, Hashable {
    case backdropBlur, composingIme, externalSurface, projective3D, stickyOverlap, liveReflow, nonRectangularClip
}

public struct LayerTraits: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let supported2D: Self = []
    public static let backdropBlur = Self(rawValue: 1 << 0)
    public static let composingIme = Self(rawValue: 1 << 1)
    public static let externalSurface = Self(rawValue: 1 << 2)
    public static let projective3D = Self(rawValue: 1 << 3)
    public static let stickyOverlap = Self(rawValue: 1 << 4)
    public static let liveReflow = Self(rawValue: 1 << 5)
    public static let nonRectangularClip = Self(rawValue: 1 << 6)

    public func withBackdropBlur() -> Self { union(.backdropBlur) }
    public func withComposingIme() -> Self { union(.composingIme) }
    public func withExternalSurface() -> Self { union(.externalSurface) }
    public func withProjective3D() -> Self { union(.projective3D) }
    public func withStickyOverlap() -> Self { union(.stickyOverlap) }
    public func withLiveReflow() -> Self { union(.liveReflow) }
    public func withNonRectangularClip() -> Self { union(.nonRectangularClip) }

    public var firstUnsupported: FallbackReason? { FallbackReason(rawValue: rawValue.trailingZeroBitCount) }
    public var isEligible: Bool { isEmpty }
}

public enum CompositingMode: Sendable, Equatable {
    case direct
    case isolatedGroup(groupOpacity: Float)

    public static func forOpacity(_ opacity: Float, forceIsolated: Bool) -> Self {
        let alpha = presentClamp(opacity, 0, 1)
        return forceIsolated || alpha < 1 - 1e-4 ? .isolatedGroup(groupOpacity: alpha) : .direct
    }
}

/// Composite children into a transparent group, then apply group opacity once.
public func compositeIsolatedPremul(backdrop: SIMD4<Float>, childrenPremul: [SIMD4<Float>],
                                     groupOpacity: Float) -> SIMD4<Float> {
    let opacity = presentClamp(groupOpacity, 0, 1)
    guard opacity > 0 else { return backdrop }
    var group = SIMD4<Float>.zero
    for var child in childrenPremul {
        child.w = presentClamp(child.w, 0, 1)
        group = child + group * (1 - child.w)
    }
    group *= opacity
    group.w = presentClamp(group.w, 0, 1)
    var base = backdrop
    base.w = presentClamp(base.w, 0, 1)
    return group + base * (1 - group.w)
}

public enum SnapPolicy: Sendable, Equatable {
    case wholeDevicePixelWhenSettled, subpixelSixtyFourth, unsnapped

    public func snapTranslation(_ value: Vec2, dpiScale: Float, moving: Bool) -> Vec2 {
        let scale = presentScale(dpiScale), v = presentVector(value)
        switch self {
        case .wholeDevicePixelWhenSettled where !moving:
            return Vec2((v.x * scale).rounded() / scale, (v.y * scale).rounded() / scale)
        case .wholeDevicePixelWhenSettled, .subpixelSixtyFourth:
            return Vec2(Snap.grid(v.x, scale: scale), Snap.grid(v.y, scale: scale))
        case .unsnapped: return v
        }
    }
}

public struct HitRegion: Sendable, Equatable {
    public var target: TargetId
    public var generation: TargetGeneration
    public var localRect: PresentRect
    public var pointerEvents: Bool
    public var hitTestInvisible: Bool

    public init(target: TargetId, generation: TargetGeneration, localRect: PresentRect,
                pointerEvents: Bool = true, hitTestInvisible: Bool = false) {
        self.target = target
        self.generation = generation
        self.localRect = localRect
        self.pointerEvents = pointerEvents
        self.hitTestInvisible = hitTestInvisible
    }
    public func withPointerEvents(_ enabled: Bool) -> Self { var c = self; c.pointerEvents = enabled; return c }
    public func withHitTestInvisible(_ enabled: Bool) -> Self { var c = self; c.hitTestInvisible = enabled; return c }
}

public struct ScrollConfig: Sendable, Equatable {
    public var populated: PopulatedRange
    public var initialOffset: Vec2
    public var decay: Decay
    public var resetOnSnapshot: Bool

    public init(populated: PopulatedRange, initialOffset: Vec2 = .zero, decay: Decay = .IOS_NORMAL,
                resetOnSnapshot: Bool = false) {
        self.populated = populated
        self.initialOffset = initialOffset
        self.decay = decay
        self.resetOnSnapshot = resetOnSnapshot
    }
    public static func vertical(_ populated: PopulatedRange, initialY: Float) -> Self {
        Self(populated: populated, initialOffset: Vec2(populated.minX, initialY))
    }
    public func withDecay(_ decay: Decay) -> Self { var c = self; c.decay = decay; return c }
    public func withResetOnSnapshot(_ reset: Bool) -> Self { var c = self; c.resetOnSnapshot = reset; return c }
}

public struct RetainedLayerDesc: Sendable, Equatable {
    public var id: RetainedLayerId
    public var contentId: UInt64?
    public var generation: TargetGeneration
    public var localBounds: PresentRect
    public var clipRect: PresentRect
    public var translation: Vec2 = .zero
    public var opacity: Float = 1
    public var forceIsolated = false
    public var pinnedForComposition = false
    public var scroll: ScrollConfig?
    public var hitRegions: [HitRegion] = []
    public var resourceFences: [ResourceFence] = []
    public var traits: LayerTraits = .supported2D

    public init(id: RetainedLayerId, generation: TargetGeneration, localBounds: PresentRect, clipRect: PresentRect) {
        self.id = id
        self.generation = generation
        self.localBounds = localBounds
        self.clipRect = clipRect
    }
    public func withContentId(_ id: UInt64) -> Self { var c = self; c.contentId = id; return c }
    public func withTranslation(_ value: Vec2) -> Self { var c = self; c.translation = presentVector(value); return c }
    public func withOpacity(_ value: Float) -> Self { var c = self; c.opacity = presentClamp(value, 0, 1); return c }
    public func withForceIsolated(_ isolated: Bool) -> Self { var c = self; c.forceIsolated = isolated; return c }
    public func withPinnedForComposition(_ pinned: Bool) -> Self { var c = self; c.pinnedForComposition = pinned; return c }
    public func withScroll(_ config: ScrollConfig) -> Self { var c = self; c.scroll = config; return c }
    public func withHitRegion(_ region: HitRegion) -> Self { var c = self; c.hitRegions.append(region); return c }
    public func withHitRegions(_ regions: [HitRegion]) -> Self { var c = self; c.hitRegions = regions; return c }
    public func withResourceFence(_ fence: ResourceFence) -> Self { var c = self; c.resourceFences.append(fence); return c }
    public func withTraits(_ traits: LayerTraits) -> Self { var c = self; c.traits = traits; return c }
}
