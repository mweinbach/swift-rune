/// Insertion caret geometry in logical points. Pulse is the cycle length in seconds.
public struct CaretStyle: Sendable, Hashable {
    public static let defaultWidth: Float = 1.5
    public static let minWidth: Float = 0.5
    public static let maxWidth: Float = 64
    public static let maxInset: Float = 1024
    public static let maxRadius: Float = 64
    public static let minPulse: Double = 0.1
    public static let maxPulse: Double = 120
    public static let `default` = CaretStyle()

    public var width: Float
    public var inset: Float
    public var radius: Float
    public var pulse: Double?

    public init(width: Float = 1.5, inset: Float = 0, radius: Float = 0, pulse: Double? = nil) {
        self.width = width
        self.inset = inset
        self.radius = radius
        self.pulse = pulse
    }

    public func width(_ value: Float) -> Self { var c = self; c.width = value; return c }
    public func inset(_ value: Float) -> Self { var c = self; c.inset = value; return c }
    public func radius(_ value: Float) -> Self { var c = self; c.radius = value; return c }
    public func pulse(_ seconds: Double) -> Self { withPulse(seconds) }
    public func withPulse(_ seconds: Double?) -> Self { var c = self; c.pulse = seconds; return c }

    public func sanitized() -> Self {
        Self(
            width: width.isFinite ? min(Self.maxWidth, max(Self.minWidth, width)) : Self.defaultWidth,
            inset: inset.isFinite && inset > 0 ? min(Self.maxInset, inset) : 0,
            radius: radius.isFinite && radius > 0 ? min(Self.maxRadius, radius) : 0,
            pulse: pulse.flatMap { amount in
                amount.isFinite && amount > 0 ? min(Self.maxPulse, max(Self.minPulse, amount)) : nil
            }
        )
    }

    public var isDefault: Bool {
        width == Self.defaultWidth && inset.bitPattern == 0 && radius.bitPattern == 0 && pulse == nil
    }
}
