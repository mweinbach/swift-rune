import RuneMotion

/// Anchor locations and popup expansion directions, in parent-local logical points.
public enum PopupAnchorEdge: Sendable, Equatable {
    case none, top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight

    fileprivate var x: Float {
        switch self {
        case .left, .topLeft, .bottomLeft: 0
        case .right, .topRight, .bottomRight: 1
        default: 0.5
        }
    }
    fileprivate var y: Float {
        switch self {
        case .top, .topLeft, .topRight: 0
        case .bottom, .bottomLeft, .bottomRight: 1
        default: 0.5
        }
    }

    public var flippedX: Self {
        switch self {
        case .topLeft: .topRight
        case .topRight: .topLeft
        case .left: .right
        case .right: .left
        case .bottomLeft: .bottomRight
        case .bottomRight: .bottomLeft
        default: self
        }
    }

    public var flippedY: Self {
        switch self {
        case .topLeft: .bottomLeft
        case .bottomLeft: .topLeft
        case .top: .bottom
        case .bottom: .top
        case .topRight: .bottomRight
        case .bottomRight: .topRight
        default: self
        }
    }
}

public typealias PopupGravity = PopupAnchorEdge
public typealias PopupAnchorRect = MotionRect

/// Raw bit values match xdg_positioner.constraint_adjustment.
public struct PopupConstraintAdjustment: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let slideX = Self(rawValue: 1)
    public static let slideY = Self(rawValue: 2)
    public static let flipX = Self(rawValue: 4)
    public static let flipY = Self(rawValue: 8)
    public static let resizeX = Self(rawValue: 16)
    public static let resizeY = Self(rawValue: 32)
    public static let `default`: Self = [.slideX, .slideY, .flipX, .flipY]
    public static let all: Self = [.default, .resizeX, .resizeY]
}

public struct ResolvedPopupPlacement: Sendable, Equatable {
    public let rect: MotionRect
    public let physicalSize: SIMD2<UInt32>
    public let scaleFactor: Float
    public let adjustments: PopupConstraintAdjustment
    public let constrained: Bool
}

/// Deterministic placement shared by native panels and in-window fallbacks. The anchor rectangle
/// and usable area are both measured from the top left of the immediate parent's content.
public struct PopupPlacement: Sendable, Equatable {
    public var anchorRect: MotionRect
    public var size: Vec2
    public var minSize = Vec2(1, 1)
    public var anchor: PopupAnchorEdge = .bottomLeft
    public var gravity: PopupGravity = .bottomRight
    public var offset: Vec2 = .zero
    public var gap: Vec2 = .zero
    public var constraints: PopupConstraintAdjustment = .default
    /// Hints for xdg_positioner v3 and newer. The serial is from a parent configure,
    /// independent of the input serial that authorized a grab.
    public var reactive = false
    public var parentSize: Vec2?
    public var parentConfigureSerial: UInt32?

    public init(_ anchorRect: MotionRect, size: Vec2) {
        self.anchorRect = anchorRect
        self.size = size
    }

    public static func below(_ anchor: MotionRect, size: Vec2, gap: Float = 0) -> Self {
        var placement = Self(anchor, size: size)
        placement.gap.y = gap
        return placement
    }

    public static func above(_ anchor: MotionRect, size: Vec2, gap: Float = 0) -> Self {
        var placement = below(anchor, size: size, gap: gap)
        placement.anchor = .topLeft
        placement.gravity = .topRight
        return placement
    }

    public static func rightOf(_ anchor: MotionRect, size: Vec2, gap: Float = 0) -> Self {
        var placement = Self(anchor, size: size)
        placement.anchor = .topRight
        placement.gap.x = gap
        return placement
    }

    public static func leftOf(_ anchor: MotionRect, size: Vec2, gap: Float = 0) -> Self {
        var placement = rightOf(anchor, size: size, gap: gap)
        placement.anchor = .topLeft
        placement.gravity = .bottomLeft
        return placement
    }

    public static func atPoint(_ point: Vec2, size: Vec2) -> Self {
        Self(.fromXYWH(point.x, point.y, 0, 0), size: size)
    }

    public var isValid: Bool {
        if let parentSize, !parentSize.x.isFinite || !parentSize.y.isFinite || parentSize.x <= 0 || parentSize.y <= 0 {
            return false
        }
        return anchorRect.left.isFinite && anchorRect.top.isFinite && anchorRect.right.isFinite && anchorRect.bottom.isFinite
            && anchorRect.right >= anchorRect.left && anchorRect.bottom >= anchorRect.top
            && anchorRect.width.isFinite && anchorRect.height.isFinite
            && size.x.isFinite && size.y.isFinite && size.x > 0 && size.y > 0
            && minSize.x.isFinite && minSize.y.isFinite && minSize.x >= 0 && minSize.y >= 0
            && gap.x.isFinite && gap.y.isFinite && gap.x >= 0 && gap.y >= 0
            && offset.x.isFinite && offset.y.isFinite
    }

    public var effectiveAnchorRect: MotionRect {
        let gx = gap.x.isFinite ? max(0, gap.x) : 0
        let gy = gap.y.isFinite ? max(0, gap.y) : 0
        return .fromXYWH(anchorRect.x - gx, anchorRect.y - gy,
                         anchorRect.width + gx * 2, anchorRect.height + gy * 2)
    }

    /// Flip only when the opposite side fits. Then slide and finally shrink when permitted.
    public func resolveInBounds(_ bounds: MotionRect, scaleFactor: Float = 1) -> ResolvedPopupPlacement {
        var applied: PopupConstraintAdjustment = []
        func resolve(_ a: Float, _ b: Float, anchor: Float, gravity: Float, gap: Float, offset: Float,
                     size: Float, minimum: Float, low: Float, high: Float,
                     flip: PopupConstraintAdjustment, slide: PopupConstraintAdjustment,
                     resize: PopupConstraintAdjustment) -> (Float, Float) {
            var length = max(1, size)
            func start(_ edge: Float, _ direction: Float) -> Float {
                a - gap + (b - a + 2 * gap) * edge - (1 - direction) * length + offset
            }
            func fits(_ pos: Float) -> Bool { pos >= low && pos + length <= high }
            var pos = start(anchor, gravity)
            if !fits(pos), constraints.contains(flip) {
                let candidate = start(1 - anchor, 1 - gravity)
                if fits(candidate) {
                    pos = candidate
                    applied.insert(flip)
                }
            }
            if !fits(pos), constraints.contains(slide) {
                // A box wider than the screen slides only until both sides are constrained.
                let near = min(low, high - length)
                let far = max(low, high - length)
                let candidate = min(max(pos, near), far)
                if abs(pos - candidate) > Float.ulpOfOne { applied.insert(slide); pos = candidate }
            }
            if !fits(pos), constraints.contains(resize) {
                let available = max(0, high - low)
                let floor = max(1, min(available, minimum))
                let end = min(pos + length, high)
                var clipped = max(pos, low)
                let clippedLength = max(floor, end - clipped)
                if clipped + clippedLength > high && available >= clippedLength { clipped = high - clippedLength }
                if abs(clipped - pos) > Float.ulpOfOne || abs(clippedLength - length) > Float.ulpOfOne {
                    applied.insert(resize)
                    pos = clipped
                    length = clippedLength
                }
            }
            return (pos, length)
        }

        let (x, w) = resolve(anchorRect.left, anchorRect.right, anchor: anchor.x, gravity: gravity.x,
                             gap: gap.x, offset: offset.x, size: size.x, minimum: minSize.x,
                             low: bounds.left, high: bounds.right, flip: .flipX, slide: .slideX, resize: .resizeX)
        let (y, h) = resolve(anchorRect.top, anchorRect.bottom, anchor: anchor.y, gravity: gravity.y,
                             gap: gap.y, offset: offset.y, size: size.y, minimum: minSize.y,
                             low: bounds.top, high: bounds.bottom, flip: .flipY, slide: .slideY, resize: .resizeY)
        let scale = scaleFactor.isFinite && scaleFactor > 0 ? scaleFactor : 1
        func pixels(_ value: Float) -> UInt32 {
            let n = (value * scale).rounded()
            return n < Float(UInt32.max) ? UInt32(max(1, n)) : UInt32.max
        }
        return ResolvedPopupPlacement(rect: .fromXYWH(x, y, w, h), physicalSize: .init(pixels(w), pixels(h)),
                                      scaleFactor: scale, adjustments: applied,
                                      constrained: x < bounds.left || x + w > bounds.right ||
                                          y < bounds.top || y + h > bounds.bottom)
    }
}

/// Coordinates are in global top-left Rune points. Screens may be above or left of the primary.
struct PopupScreen {
    var frame: MotionRect
    var visible: MotionRect
    var scale: Float

    static func best(for anchor: MotionRect, screens: [Self]) -> Self? {
        var best: Self?
        var largest: Float = 0
        var nearest: Float = .infinity
        for screen in screens {
            let frame = screen.frame
            guard frame.width > 0, frame.height > 0, screen.visible.width > 0, screen.visible.height > 0 else { continue }
            let point = anchor.center
            if anchor.width == 0 || anchor.height == 0 {
                if point.x >= frame.left && point.x < frame.right && point.y >= frame.top && point.y < frame.bottom {
                    return screen
                }
            }
            let width = max(0, min(anchor.right, frame.right) - max(anchor.left, frame.left))
            let height = max(0, min(anchor.bottom, frame.bottom) - max(anchor.top, frame.top))
            let distance = Vec2(frame.center.x - point.x, frame.center.y - point.y)
            let squared = distance.x * distance.x + distance.y * distance.y
            if width * height > largest || (largest == 0 && squared < nearest) {
                largest = width * height
                nearest = squared
                best = screen
            }
        }
        return best
    }
}

/// Physical work area and client origin of one monitor. All native integer conversions
/// clamp before narrowing, including negative monitor origins and mixed-DPI edges.
struct PopupDesktopGeometry: Equatable {
    typealias Point = SIMD2<Int32>
    let origin: Point
    let size: Point
    let rect: MotionRect
    let scale: Float

    private static func rounded(_ n: Float) -> Int64 {
        guard !n.isNaN else { return 0 }
        // Leave enough room for adding an Int32 desktop origin and a window extent.
        let limit = Float(Int64.max / 4)
        return Int64(min(max(n, -limit), limit).rounded())
    }

    static func probe(parent: Point, anchor: MotionRect, scale: Float) -> Point {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        return Point(Int32(clamping: Int64(parent.x) + rounded(anchor.center.x * scale)),
                     Int32(clamping: Int64(parent.y) + rounded(anchor.center.y * scale)))
    }

    init(_ placement: PopupPlacement, parent: Point, workMin: Point, workMax: Point,
         scale: Float, maximumDimension: Int32 = 16_384) {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        self.scale = scale
        let hasWorkArea = workMin.x < workMax.x && workMin.y < workMax.y
        let area = hasWorkArea
            ? MotionRect.fromXYWH(Float(Int64(workMin.x) - Int64(parent.x)) / scale,
                                  Float(Int64(workMin.y) - Int64(parent.y)) / scale,
                                  Float(Int64(workMax.x) - Int64(workMin.x)) / scale,
                                  Float(Int64(workMax.y) - Int64(workMin.y)) / scale)
            : MotionRect.fromXYWH(-1e6, -1e6, 2e6, 2e6)
        let resolution = placement.resolveInBounds(area, scaleFactor: scale)
        let logical = resolution.rect
        func axis(_ i: Int, _ offset: Float, fits: Bool, slide: PopupConstraintAdjustment,
                  resize: PopupConstraintAdjustment) -> (Int32, Int32) {
            var pos = Int64(parent[i]) + Self.rounded(offset * scale)
            var length = min(Int64(resolution.physicalSize[i]), Int64(max(1, maximumDimension)))
            if hasWorkArea {
                let low = Int64(workMin[i]), high = Int64(workMax[i])
                // Rounding position and size independently can add a pixel to a fitted right edge.
                if fits || placement.constraints.contains(resize) { length = min(length, high - low) }
                if fits || placement.constraints.contains(slide) { pos = max(low, min(pos, high - length)) }
            }
            return (Int32(clamping: pos), Int32(length))
        }
        let (x, w) = axis(0, logical.left, fits: logical.left >= area.left - 0.5 && logical.right <= area.right + 0.5,
                          slide: .slideX, resize: .resizeX)
        let (y, h) = axis(1, logical.top, fits: logical.top >= area.top - 0.5 && logical.bottom <= area.bottom + 0.5,
                          slide: .slideY, resize: .resizeY)
        origin = Point(x, y)
        size = Point(w, h)
        rect = .fromXYWH(Float(Int64(x) - Int64(parent.x)) / scale, Float(Int64(y) - Int64(parent.y)) / scale,
                         max(1, Float(w) / scale), max(1, Float(h) / scale))
    }
}
