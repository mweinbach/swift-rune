import Foundation

/// Stable node identifier in `AnimationStore` and `Scene` (typically FNV-1a64 of element path/key).
public struct NodeId: Sendable, Hashable, Codable, CustomStringConvertible {
    public var rawValue: UInt64

    @inlinable
    public init(_ rawValue: UInt64) {
        self.rawValue = rawValue
    }

    /// Deterministic FNV-1a 64-bit hash of a string path or key.
    @inlinable
    public static func hash(_ path: String) -> NodeId {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        return NodeId(h)
    }

    @inlinable
    public func child(_ segment: String) -> NodeId {
        var h = rawValue ^ 0x2f
        h &*= 0x100000001b3
        for byte in segment.utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        return NodeId(h)
    }

    @inline(__always)
    @usableFromInline
    internal static func fnvAppendDecimal(_ h: inout UInt64, _ value: Int) {
        if value == 0 {
            h ^= 0x30
            h &*= 0x100000001b3
            return
        }
        var n: UInt
        if value < 0 {
            h ^= 0x2d
            h &*= 0x100000001b3
            n = UInt(bitPattern: 0 &- value)
        } else {
            n = UInt(bitPattern: value)
        }
        var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                     UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        withUnsafeMutableBytes(of: &digits) { ptr in
            while n > 0 {
                ptr[count] = UInt8(0x30 + (n % 10))
                n /= 10
                count += 1
            }
            var i = count - 1
            while i >= 0 {
                h ^= UInt64(ptr[i])
                h &*= 0x100000001b3
                i -= 1
            }
        }
    }

    /// Zero-allocation equivalent of `child("\(index)")`.
    @inlinable
    public func child(index: Int) -> NodeId {
        var h = rawValue ^ 0x2f
        h &*= 0x100000001b3
        Self.fnvAppendDecimal(&h, index)
        return NodeId(h)
    }

    /// Zero-allocation equivalent of `child(dup == 0 ? "@\(key)" : "@\(key)#dup\(dup)")`.
    @inlinable
    public func child(key: String, dup: Int = 0) -> NodeId {
        var h = rawValue ^ 0x2f
        h &*= 0x100000001b3
        h ^= 0x40
        h &*= 0x100000001b3
        for byte in key.utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        if dup > 0 {
            h ^= 0x23; h &*= 0x100000001b3 // '#'
            h ^= 0x64; h &*= 0x100000001b3 // 'd'
            h ^= 0x75; h &*= 0x100000001b3 // 'u'
            h ^= 0x70; h &*= 0x100000001b3 // 'p'
            Self.fnvAppendDecimal(&h, dup)
        }
        return NodeId(h)
    }

    /// Zero-allocation equivalent of `NodeId.hash(dup == 0 ? "screen:@\(key)" : "screen:@\(key)#dup\(dup)")`.
    @inlinable
    public static func screenKey(_ key: String, dup: Int = 0) -> NodeId {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in "screen:@".utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        for byte in key.utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        if dup > 0 {
            h ^= 0x23; h &*= 0x100000001b3
            h ^= 0x64; h &*= 0x100000001b3
            h ^= 0x75; h &*= 0x100000001b3
            h ^= 0x70; h &*= 0x100000001b3
            fnvAppendDecimal(&h, dup)
        }
        return NodeId(h)
    }

    public var description: String {
        String(format: "NodeId(0x%016llx)", rawValue)
    }
}

/// Property identifier within a node.
public struct PropId: Sendable, Hashable, Codable {
    public var rawValue: UInt16

    @inlinable
    public init(_ rawValue: UInt16) {
        self.rawValue = rawValue
    }
}

/// Semantic class governing perceptual settle thresholds and `prefers-reduced-motion` policy.
public enum PropClass: Sendable, Hashable, Codable {
    case spatial
    case scale
    case rotation
    case opacity
    case color
    case shape
    case blur
    case presence
    case gesture
    case other

    /// Returns `(positionEpsilon, velocityEpsilon)` scaled by `pixelScale`.
    @inlinable
    public func settleThresholds(pixelScale: Float) -> (pos: Float, vel: Float) {
        let px = 1.0 / (128.0 * max(pixelScale, 1.0))
        let pos: Float
        switch self {
        case .spatial, .shape, .gesture, .blur:
            pos = px
        case .scale, .rotation, .presence:
            pos = 1e-5
        case .opacity, .color:
            pos = 1.0 / 1024.0
        case .other:
            pos = 1e-4
        }
        return (pos, pos * 10.0)
    }

    public func reducePreservingEasing(_ curve: Curve) -> Curve {
        if !curve.isInstant, self == .opacity || self == .presence,
           case let .tween(duration, easing) = curve, easing.isMonotonicUnit {
            return .tween(duration: min(duration, Curve.REDUCED_FADE.logicalDuration), easing: easing)
        }
        return forReducedMotion(curve)
    }

    /// Maps an authored curve when `reducedMotion` is enabled: instant and zero-duration curves
    /// stay instant; spatial/scale/rotation/shape/blur cut instantly; opacity/color/presence take
    /// a short fade (capped at `REDUCED_FADE`, never lengthened); direct gesture/scroll flings
    /// and custom `.other` values stay untouched.
    @inlinable
    public func forReducedMotion(_ curve: Curve) -> Curve {
        if curve.isInstant { return .instant }
        if case .decay = curve { return curve }
        switch self {
        case .spatial, .scale, .rotation, .shape, .blur:
            return .instant
        case .opacity, .color, .presence:
            switch curve {
            case .tween(let duration, _), .hermite(let duration, _):
                if duration < 0.18 {
                    return .tween(duration: duration, easing: .easeInOut)
                }
                return .REDUCED_FADE
            default:
                return .REDUCED_FADE
            }
        case .gesture, .other:
            return curve
        }
    }
}

/// Strongly typed property key binding an `Animatable` value type, `PropId`, and `PropClass`.
public struct Prop<T: Animatable>: Sendable, Hashable {
    public let id: PropId
    public let propClass: PropClass
    public let name: String

    public init(id: PropId, propClass: PropClass, name: String = "") {
        self.id = id
        self.propClass = propClass
        self.name = name
    }

    /// Creates a custom property key. Ids below 64 are reserved for built-ins.
    public static func custom(_ id: UInt16, _ propClass: PropClass, name: String = "") -> Prop<T> {
        precondition(id >= 64, "custom property ids start at 64")
        return Prop(id: PropId(id), propClass: propClass, name: name.isEmpty ? "custom(\(id))" : name)
    }
}

public enum Props {
    /// Number of upstream built-in property ids (`0..<12`).
    public static let builtinCount = 12

    // Upstream built-in properties (`0..<12`)
    public static let OPACITY = Prop<Float>(id: PropId(0), propClass: .opacity, name: "opacity")
    public static let FRAME = Prop<MotionRect>(id: PropId(1), propClass: .spatial, name: "frame")
    public static let RECT = FRAME
    public static let OFFSET = Prop<Vec2>(id: PropId(2), propClass: .spatial, name: "offset")
    public static let UNIFORM_SCALE = Prop<Float>(id: PropId(3), propClass: .scale, name: "scale")
    public static let ROTATE = Prop<Float>(id: PropId(4), propClass: .rotation, name: "rotation")
    public static let ROTATION = ROTATE
    public static let BLUR_SCALAR = Prop<Float>(id: PropId(5), propClass: .blur, name: "blur")
    public static let CORNERS = Prop<Corners>(id: PropId(6), propClass: .shape, name: "radius")
    public static let RADIUS = CORNERS
    public static let FILL = Prop<MotionColor>(id: PropId(7), propClass: .color, name: "fill")
    public static let MASK = Prop<Sides>(id: PropId(8), propClass: .shape, name: "mask")
    public static let SCROLL = Prop<Vec2>(id: PropId(9), propClass: .gesture, name: "scroll")
    public static let PRESENCE = Prop<Float>(id: PropId(10), propClass: .presence, name: "presence")
    public static let TRAVEL = Prop<Vec2>(id: PropId(11), propClass: .scale, name: "travel")

    // Extended Rune Swift properties (`12..<64`)
    public static let BORDER = Prop<MotionColor>(id: PropId(12), propClass: .color, name: "border")
    public static let TEXT_COLOR = Prop<MotionColor>(id: PropId(13), propClass: .color, name: "textColor")
    public static let SCALE = Prop<Vec2>(id: PropId(14), propClass: .scale, name: "scale2d")
    public static let BLUR = Prop<Blur>(id: PropId(15), propClass: .blur, name: "blur2d")
    public static let HOVER = Prop<Float>(id: PropId(16), propClass: .opacity, name: "hover")
    public static let PRESS = Prop<Float>(id: PropId(17), propClass: .opacity, name: "press")
    public static let FOCUS = Prop<Float>(id: PropId(18), propClass: .opacity, name: "focus")
    public static let SIDES = Prop<Sides>(id: PropId(19), propClass: .shape, name: "sides")
    public static let TRANSFORM = Prop<Transform2D>(id: PropId(20), propClass: .spatial, name: "transform")
    public static let BORDER_BOTTOM = Prop<MotionColor>(id: PropId(21), propClass: .color, name: "borderBottom")
    public static let ICON_TURN = Prop<Float>(id: PropId(22), propClass: .rotation, name: "iconTurn")
    /// Non-spatial presence (opacity and blur). 12 is the existing Swift border property.
    public static let PRESENCE_OPACITY = Prop<Float>(id: PropId(23), propClass: .presence, name: "presenceOpacity")
    /// Y-axis projection in radians, matching the runtime custom property.
    public static let ROTATE_Y = Prop<Float>(id: PropId(107), propClass: .rotation, name: "rotateY")
    public static let CONIC_ANGLE = Prop<Float>(id: PropId(110), propClass: .rotation, name: "conicAngle")
    public static let DASH_PHASE = Prop<Float>(id: PropId(111), propClass: .spatial, name: "dashPhase")
    public static let ROTATE_X = Prop<Float>(id: PropId(112), propClass: .rotation, name: "rotateX")
    public static let GROUP_REST = Prop<Float>(id: PropId(94), propClass: .opacity, name: "groupRest")
    public static let PRESS_SCALE = Prop<Float>(id: PropId(96), propClass: .scale, name: "pressScale")
    public static let GROUP_LIT = Prop<Float>(id: PropId(97), propClass: .opacity, name: "groupLit")
    public static let PRESS_OX = Prop<Float>(id: PropId(98), propClass: .spatial, name: "pressOx")
    public static let PRESS_OY = Prop<Float>(id: PropId(99), propClass: .spatial, name: "pressOy")
}
