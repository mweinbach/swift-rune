import RuneMotion

/// The horizontal point of the shaped line that sits at a path's start offset.
public enum TextAnchor: UInt8, Hashable, Sendable {
    case start, middle, end
}

/// Places each shaped cluster at its advance midpoint and turns it along
/// the path's tangent. Distances are measured forward from the path start.
public struct TextPath: Sendable, Hashable {
    public let path: Path
    public private(set) var textAnchor: TextAnchor = .start
    public private(set) var viewBoxSize: Vec2?
    private let pathBits: UInt64
    private var fractional = false
    private var offset: Float = 0
    private(set) var baseline: Float = 0

    public init(_ path: Path) {
        self.path = path
        self.pathBits = path.hashBits()
    }

    public static func new(_ path: Path) -> Self { Self(path) }

    public static func arc(center: Vec2, radius: Float, startAngle: Float, endAngle: Float) -> Self {
        Self(.arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle))
    }

    public static func arc(center: [Float], radius: Float, startAngle: Float, endAngle: Float) -> Self {
        Self(.arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle))
    }

    public static func arc(_ center: Vec2, _ radius: Float, _ startAngle: Float, _ endAngle: Float) -> Self {
        arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    public static func arc(_ center: [Float], _ radius: Float, _ startAngle: Float, _ endAngle: Float) -> Self {
        arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    public func anchor(_ anchor: TextAnchor) -> Self {
        var copy = self
        copy.textAnchor = anchor
        return copy
    }

    private static func normal(_ value: Float) -> Float {
        value.isFinite && value != 0 ? value : 0
    }

    /// Positions the anchor a distance in points from the start of the path.
    public func startOffset(_ points: Float) -> Self {
        var copy = self
        copy.fractional = false
        copy.offset = Self.normal(points)
        return copy
    }

    /// Positions the anchor at this fraction of the transformed path length.
    public func startOffsetFrac(_ fraction: Float) -> Self {
        var copy = self
        copy.fractional = true
        copy.offset = Self.normal(fraction)
        return copy
    }

    public func baselineOffset(_ points: Float) -> Self {
        var copy = self
        copy.baseline = Self.normal(points)
        return copy
    }

    /// Scales the path coordinates to fit the label's content box.
    public func viewBox(_ width: Float, _ height: Float) -> Self {
        var copy = self
        copy.viewBoxSize = width.isFinite && height.isFinite && width > 0 && height > 0 ? Vec2(width, height) : nil
        return copy
    }

    func resolveStartPx(_ length: Float, _ advance: Float, _ scale: Float) -> Float {
        let base = offset * (fractional ? length : scale)
        switch textAnchor {
        case .start: return base
        case .middle: return base - 0.5 * advance
        case .end: return base - advance
        }
    }

    func intrinsicSize(_ style: TextStyle) -> Vec2 {
        if let size = viewBoxSize { return size }
        guard let box = path.bounds else { return .zero }
        return Vec2(max(0, box.x + box.z), max(0, box.y + box.w, style.size, style.linePx()))
    }

    func hashBits() -> UInt64 {
        var h = Path.mixBits(pathBits, UInt64(textAnchor.rawValue))
        h = Path.mixBits(h, UInt64(offset.bitPattern) << 8 | (fractional ? 1 : 0))
        h = Path.mixBits(h, UInt64(baseline.bitPattern))
        if let size = viewBoxSize { return Path.mixBits(Path.mixBits(h, 1), Path.bits(size)) }
        return Path.mixBits(h, 0)
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(hashBits()) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pathBits == rhs.pathBits && lhs.textAnchor == rhs.textAnchor && lhs.viewBoxSize == rhs.viewBoxSize &&
        lhs.fractional == rhs.fractional && lhs.offset == rhs.offset && lhs.baseline == rhs.baseline &&
        lhs.path.eqBits(rhs.path)
    }
}

extension El {
    private static var textPathKey: String { "rune.text.path" }

    public var textPathSpec: TextPath? { runtimeExtra(Self.textPathKey) as? TextPath }
    public var hasTextPath: Bool { runtimeExtra(Self.textPathKey) != nil }

    /// Lays out the first line of a static or rich label along a path. Curved
    /// labels are nonselectable. Editable fields retain their ordinary layout.
    public func textPath(_ path: TextPath) -> Self {
        var copy = self
        copy.setTextPath(path)
        return copy
    }

    public mutating func setTextPath(_ path: TextPath?) {
        guard !hasEditAccess, carriesTextSpec || liveText != nil else { return }
        if let path {
            setSelectable(false)
            if textPathSpec != path { runtimeExtras[Self.textPathKey] = path }
        } else if hasTextPath {
            runtimeExtras.removeValue(forKey: Self.textPathKey)
        }
    }

    /// Enforce single-line measurement at commit so modifier order is immaterial.
    mutating func normalizeTextPath() {
        if textStyle.wrap != .noWrap || textStyle.maxLines != 0 || textStyle.align != .leading {
            var style = textStyle
            style.wrap = .noWrap
            style.maxLines = 0
            style.align = .leading
            textStyle = style
        }
        if isByLine { isByLine = false }
        if isTruncateFadeEnabled { isTruncateFadeEnabled = false }
    }
}
