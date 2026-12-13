#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune

public struct WheelOption<Value> {
    public var value: Value
    public var label: String
    public var disabled: Bool

    public init(_ value: Value, _ label: String, disabled: Bool = false) {
        self.value = value
        self.label = label
        self.disabled = disabled
    }

    public func disabled(_ disabled: Bool = true) -> Self {
        var copy = self
        copy.disabled = disabled
        return copy
    }
}

extension WheelOption: Sendable where Value: Sendable {}
extension WheelOption: Equatable where Value: Equatable {}
extension WheelOption: Hashable where Value: Hashable {}

/// Geometry and emphasis for a wheel row, passed to custom row renderers.
public struct RowLook: Sendable, Equatable {
    public let distance: Float
    public let absDistance: Float
    public let normalized: Float
    public let selected: Bool
    public let disabled: Bool
    public let opacity: Float
    public let scale: Float
    public let verticalScale: Float
}

public enum WheelRole: Sendable, Hashable {
    case spinButton, listBox
}

public struct WheelIndicatorStyle: Sendable, Equatable {
    public var fill: Color?
    public var border: Color?
    public var borderWidth: Float = 1
    public var radius: Float?
    public var backdropBlur: Float = 0
    public var insetX: Float = 2

    public init() {}

    public static func glass(_ sigma: Float) -> Self { Self().backdropBlur(sigma) }

    public func fill(_ color: Color) -> Self { var copy = self; copy.fill = color; return copy }
    public func border(_ color: Color) -> Self { var copy = self; copy.border = color; return copy }
    public func borderWidth(_ width: Float) -> Self {
        var copy = self
        copy.borderWidth = width.isFinite ? max(0, width) : 1
        return copy
    }
    public func radius(_ radius: Float) -> Self {
        var copy = self
        copy.radius = radius.isFinite ? max(0, radius) : nil
        return copy
    }
    public func backdropBlur(_ sigma: Float) -> Self {
        var copy = self
        copy.backdropBlur = sigma.isFinite ? max(0, sigma) : 0
        return copy
    }
    public func insetX(_ inset: Float) -> Self {
        var copy = self
        copy.insetX = inset.isFinite ? max(0, inset) : 0
        return copy
    }
}

/// Display and interaction settings shared by a single wheel and the date and
/// time controls. The center indicator always has an equal count on both sides.
public struct WheelStyle: Sendable, Equatable {
    public static let defaultItemHeight: Float = 44
    public static let defaultVisibleCount = 5
    public var itemHeight: Float = Self.defaultItemHeight {
        didSet { itemHeight = itemHeight.isFinite ? max(16, min(200, itemHeight)) : Self.defaultItemHeight }
    }
    public var visibleCount = Self.defaultVisibleCount {
        didSet { visibleCount = max(1, min(15, visibleCount)) | 1 }
    }
    public var haptics = true
    public var tilt = false
    public var fade = true
    public var fadeSurface: Color?
    public var indicator = WheelIndicatorStyle()
    public var momentumPoll = false
    public var reducedMotion = false
    public var role: WheelRole = .spinButton
    public var visualState: ControlVisualState = .rest

    public init() {}
}

public protocol WheelControl {
    var wheelStyle: WheelStyle { get set }
}

public extension WheelControl {
    private func styled(_ change: (inout WheelStyle) -> Void) -> Self {
        var copy = self
        change(&copy.wheelStyle)
        return copy
    }

    func itemHeight(_ height: Float) -> Self { styled { $0.itemHeight = height } }
    func visibleCount(_ count: Int) -> Self { styled { $0.visibleCount = count } }
    func haptics(_ enabled: Bool) -> Self { styled { $0.haptics = enabled } }
    func tilt(_ enabled: Bool = true) -> Self { styled { $0.tilt = enabled } }
    func fade(_ enabled: Bool) -> Self { styled { $0.fade = enabled } }
    func fadeSurface(_ surface: Color) -> Self { styled { $0.fadeSurface = surface; $0.fade = true } }
    func indicator(_ style: WheelIndicatorStyle) -> Self { styled { $0.indicator = style } }
    func momentumPoll(_ enabled: Bool = true) -> Self { styled { $0.momentumPoll = enabled } }
    func reducedMotion(_ reduced: Bool = true) -> Self { styled { $0.reducedMotion = reduced } }
    func role(_ role: WheelRole) -> Self { styled { $0.role = role } }
    func state(_ state: ControlVisualState) -> Self { styled { $0.visualState = state } }
    func disabled(_ disabled: Bool = true) -> Self { disabled ? state(.disabled) : self }
}
#endif
