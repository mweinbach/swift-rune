import RuneRef

/// A blur radius and the straight-sRGB filter applied to the resulting backdrop.
public struct BackdropBlur: Hashable, Sendable {
    public let sigma: Float
    public private(set) var matrix: ColorMatrix = .identity

    public init(_ sigma: Float = 0) {
        self.sigma = sigma.isFinite && sigma > 0 ? sigma : 0
    }

    public func colorMatrix(_ step: ColorMatrix) -> Self {
        guard step.isFinite else { return self }
        var copy = self
        copy.matrix = matrix.then(step.canonicalized())
        return copy
    }

    public func saturate(_ amount: Float) -> Self { colorMatrix(.saturate(amount)) }
    public func contrast(_ amount: Float) -> Self { colorMatrix(.contrast(amount)) }
    public func brightness(_ amount: Float) -> Self { colorMatrix(.brightness(amount)) }
}

/// Piecewise-linear alpha in box fractions. Equal-position stops retain input order
/// so that they describe a hard edge.
public struct LinearMask: Equatable, Sendable {
    public let angle: Float
    public let stops: [(Float, Float)]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.angle == rhs.angle && lhs.stops.elementsEqual(rhs.stops, by: ==)
    }

    public var uniformAlpha: Float? {
        guard let alpha = stops.first?.1 else { return nil }
        return stops.allSatisfy { $0.1 == alpha } ? alpha : nil
    }

    public init?(angle: Float, stops: [(Float, Float)]) {
        guard angle.isFinite, !stops.isEmpty else { return nil }
        var normalized: [(Float, Float)] = []
        normalized.reserveCapacity(min(maxElGradientStops, max(2, stops.count)))
        for (position, alpha) in stops where !position.isNaN && !alpha.isNaN {
            let t = Self.unit(position)
            if normalized.count == maxElGradientStops && t >= normalized[maxElGradientStops - 1].0 { continue }
            let index = normalized.firstIndex { $0.0 > t } ?? normalized.endIndex
            if normalized.count == maxElGradientStops { normalized.removeLast() }
            normalized.insert((t, Self.unit(alpha)), at: index)
        }
        guard normalized.contains(where: { $0.1 < 1 }) else { return nil }
        if normalized.count == 1 {
            let alpha = normalized[0].1
            normalized = [(0, alpha), (1, alpha)]
        }
        self.stops = normalized
        self.angle = angle == 0 ? 0 : angle
    }

    private static func unit(_ value: Float) -> Float { value > 0 ? min(1, value) : 0 }

    static func fade(_ angle: Float, _ start: Float, _ end: Float) -> Self? {
        let s = unit(start), e = unit(end)
        if s == 0 && e == 0 { return nil }
        if e == 0 { return Self(angle: angle, stops: [(0, 0), (s, 1)]) }
        if s == 0 { return Self(angle: angle, stops: [(1 - e, 1), (1, 0)]) }
        let sum = s + e
        if sum <= 1 { return Self(angle: angle, stops: [(0, 0), (s, 1), (1 - e, 1), (1, 0)]) }
        // Overlapping ramps meet at the intersection of t / s and (1 - t) / e.
        return Self(angle: angle, stops: [(0, 0), (s / sum, 1 / sum), (1, 0)])
    }
}

public extension El {
    /// The paint-only fill does not replace a gradient or change layout.
    consuming func fill(_ color: Color) -> Self { bg(color) }
    consuming func radius(_ value: Float) -> Self { rounded(value) }

    mutating func setFill(_ color: Color) { background = color }
    mutating func setRadius(_ value: Float) { corners = .all(value) }
    mutating func setOpacity(_ value: Float) { opacity = value.clamped(to: 0...1) }
    mutating func setBorder(_ width: Float, _ color: Color) { self = border(width, color) }
    mutating func setClipSoft(_ fade: Float) { self = clipSoft(fade) }

    var shadowOutside: Bool { _cold?.shadowOutside ?? false }
    var colorMatrix: ColorMatrix? { _cold?.colorMatrix }

    /// Media defaults to keeping its original colors. Ordinary paint and
    /// tinted masks follow the system unless a subtree opts into exemption.
    internal var smartInvertExempt: Bool {
        if let explicit = _cold?.ignoresInvertColors { return explicit }
        if _cold?.nativeView != nil || surfacePayload != nil { return true }
        return (pixelsPayload != nil || imagePayload != nil) && _cold?.pixelsTint == nil
    }

    internal func smartInvertImageFlag(_ system: Bool) -> UInt32 {
        system && _cold?.pixelsTint == nil && smartInvertExempt ? IMAGE_FLAG_INVERT : 0
    }
    var backdropColorMatrix: ColorMatrix? { _cold?.backdropColorMatrix }
    var blendMode: BlendMode { _cold?.blendMode ?? .normal }
    var motionBlur: MotionBlur? { _cold?.motionBlur }
    var mask: LinearMask? { _cold?.mask }

    func shadowOutside(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled != shadowOutside { copy.ensureCold().shadowOutside = enabled }
        return copy
    }

    func blendMode(_ mode: BlendMode) -> Self {
        var copy = self
        if mode != blendMode { copy.ensureCold().blendMode = mode }
        return copy
    }

    /// Clears the configured shutter and retains any live displacement binding.
    func clearMotionBlur() -> Self { motionBlur(.none) }

    func motionBlur(_ blur: MotionBlur) -> Self {
        var copy = self
        let next: MotionBlur? = blur == .none ? nil : blur
        if next != motionBlur { copy.ensureCold().motionBlur = next }
        return copy
    }

    func backdropBlur(_ blur: BackdropBlur) -> Self {
        var copy = self
        copy.backdropBlur = blur.sigma
        let m = blur.matrix
        let matrix = blur.sigma > 0 && m.isFinite && !m.isIdentity ? m.canonicalized() : nil
        if matrix != backdropColorMatrix { copy.ensureCold().backdropColorMatrix = matrix }
        return copy
    }

    /// Replace the entire foreground filter. Identity and non-finite matrices clear it.
    func colorMatrix(_ matrix: ColorMatrix) -> Self {
        var copy = self
        let next = matrix.isFinite && !matrix.isIdentity ? matrix.canonicalized() : nil
        if next != colorMatrix { copy.ensureCold().colorMatrix = next }
        return copy
    }

    private func appendFilter(_ step: ColorMatrix) -> Self {
        guard step.isFinite, !step.isIdentity else { return self }
        return colorMatrix(colorMatrix?.then(step) ?? step)
    }

    func grayscale(_ amount: Float) -> Self { appendFilter(.grayscale(amount)) }
    func saturate(_ amount: Float) -> Self { appendFilter(.saturate(amount)) }
    func contrast(_ amount: Float) -> Self { appendFilter(.contrast(amount)) }
    func sepia(_ amount: Float) -> Self { appendFilter(.sepia(amount)) }
    func invert(_ amount: Float) -> Self { appendFilter(.invert(amount)) }
    func hueRotate(_ radians: Float) -> Self { appendFilter(.hueRotate(radians)) }

    private func replacingMask(_ mask: LinearMask?) -> Self {
        var copy = self
        if mask != nil || self.mask != nil { copy.ensureCold().mask = mask }
        return copy
    }

    func maskLinear(_ angle: Float, _ stops: [(Float, Float)]) -> Self {
        replacingMask(LinearMask(angle: angle, stops: stops))
    }

    mutating func setMaskLinear(_ angle: Float, _ stops: [(Float, Float)]) {
        self = maskLinear(angle, stops)
    }

    func maskFadeX(_ start: Float, _ end: Float) -> Self { replacingMask(.fade(.pi / 2, start, end)) }
    func maskFadeY(_ top: Float, _ bottom: Float) -> Self { replacingMask(.fade(.pi, top, bottom)) }
    func clearMask() -> Self { replacingMask(nil) }
}

extension El {
    /// Pre-invert this subtree while system Smart Invert is active. Nested
    /// overrides can opt back in to system inversion with `false`.
    public func ignoresInvertColors(_ ignore: Bool) -> Self {
        var copy = self
        copy.ensureCold().ignoresInvertColors = ignore
        return copy
    }
}
