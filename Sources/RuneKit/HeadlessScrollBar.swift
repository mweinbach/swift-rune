import Rune

/// The thumb and track are measured along the scrolling axis in points.
public struct ThumbGeometry: Sendable, Equatable {
    public var offset: Float
    public var length: Float

    public init(offset: Float = 0, length: Float = 0) {
        self.offset = offset
        self.length = length
    }

    public func travel(_ trackLength: Float) -> Float { max(0, trackLength - length) }
    public func contains(_ position: Float) -> Bool { position >= offset && position <= offset + length }
}

/// Ratio-based thumb placement with optional Chromium device pixel rounding.
/// A nonzero scroll always advances the thumb by at least one device pixel.
public func thumbGeometry(
    shown: Float, max maximum: Float, offset: Float, trackLength: Float,
    minThumb: Float, devicePixels: Float = 0
) -> ThumbGeometry {
    scrollThumbGeometry(shown: shown, maximum: maximum, offset: offset, trackLength: trackLength,
                        minThumb: minThumb, devicePixels: devicePixels, overscroll: 0)
}

/// The styled Swift bar also shortens the thumb while rubber-banding. Keeping
/// that policy separate lets custom controls request clamped geometry.
internal func scrollThumbGeometry(
    shown: Float, maximum: Float, offset: Float, trackLength: Float,
    minThumb: Float, devicePixels: Float, overscroll: Float
) -> ThumbGeometry {
    let total = max(1, shown + maximum)
    let fraction = maximum > 0 ? clampUnit(offset / maximum) : 0
    let compression = overscroll > 0 ? shown / (shown + overscroll) : 1
    if devicePixels > 0 {
        let track = (trackLength * devicePixels).rounded()
        let rawLength = (track * shown / total).rounded()
        let length = min(track, max((minThumb * devicePixels).rounded(), (rawLength * compression).rounded()))
        let position = (track - length) * fraction
        let start: Float = position > 0 && position < 1 ? 1 : position.rounded(.towardZero)
        return ThumbGeometry(offset: start / devicePixels, length: length / devicePixels)
    }
    let length = min(trackLength, max(minThumb, trackLength * shown / total * compression))
    return ThumbGeometry(offset: (trackLength - length) * fraction, length: length)
}

public func thumbAlong(
    _ position: ScrollPos, trackLength: Float, minThumb: Float, axis: Int, devicePixels: Float = 0
) -> ThumbGeometry {
    thumbGeometry(shown: axis == 0 ? position.viewport.x : position.viewport.y,
                  max: Float(position.max64[axis]), offset: Float(position.offset64[axis]),
                  trackLength: trackLength, minThumb: minThumb, devicePixels: devicePixels)
}

public func offsetFromThumb(
    shown: Float, max maximum: Float, currentOffset: Float, trackLength: Float, thumbOffset: Float,
    minThumb: Float, devicePixels: Float = 0
) -> Float {
    let thumb = thumbGeometry(shown: shown, max: maximum, offset: currentOffset,
                              trackLength: trackLength, minThumb: minThumb, devicePixels: devicePixels)
    return ScrollBarMath.offsetAlong(thumbStart: thumbOffset, trackLength: trackLength,
                                    thumbLength: thumb.length, maxScroll: maximum, currentOffset: currentOffset)
}

public func offsetAlong(
    _ position: ScrollPos, trackLength: Float, thumbOffset: Float, minThumb: Float,
    axis: Int, devicePixels: Float = 0
) -> Float {
    offsetFromThumb(shown: axis == 0 ? position.viewport.x : position.viewport.y,
                  max: Float(position.max64[axis]),
                    currentOffset: Float(position.offset64[axis]), trackLength: trackLength,
                    thumbOffset: thumbOffset, minThumb: minThumb, devicePixels: devicePixels)
}

public func trackLength(
    viewport: Float, max maximum: Float, top: Float, inset: Float, corner: Float,
    arrow: Float, minThumb: Float
) -> (length: Float, shows: Bool) {
    let length = viewport - top - 2 * inset - corner - 2 * arrow
    return (length, maximum > 0.5 && length >= minThumb)
}

public enum TrackPressAction: Sendable, Equatable {
    case page(toward: Int32)
    case jump(offset: Float, grab: Float)
    case grabThumb(offset: Float, grab: Float)
}

public func classifyTrackPress(
    _ position: Float, thumb: ThumbGeometry, jump: Bool, mapOffset: (Float) -> Float
) -> TrackPressAction {
    if thumb.contains(position) {
        let grab = position - thumb.offset
        return .grabThumb(offset: mapOffset(position - grab), grab: grab)
    }
    if jump {
        let grab = thumb.length * 0.5
        return .jump(offset: mapOffset(position - grab), grab: grab)
    }
    return .page(toward: position < thumb.offset ? -1 : 1)
}

public let NUDGE_REST_SECS = ScrollBarMetrics.nudgeRest

public func steerDrag(
    shown: Float, to: Float, lastTo: Float, dt: Double, max maximum: Float, pitch: Float
) -> Float {
    ScrollBarMath.steerDrag(shown: shown, to: to, lastTo: lastTo, dt: dt, max: maximum, pitch: pitch)
}

public func pageStep(visible: Float, pitch: Float) -> Float? {
    ScrollBarMath.pageStep(visible: visible, pitch: pitch)
}

public func pageOffset(
    current: Float, max maximum: Float, visible: Float, pitch: Float, toward: Int32
) -> Float {
    let step = pageStep(visible: visible, pitch: pitch) ?? max(1, visible * 0.9)
    return max(0, min(maximum, current + step * Float(toward)))
}

public struct ScrollBarAria: Sendable, Equatable {
    public var orientation: Orientation
    public var valueNow: Double
    public var valueMin: Double = 0
    public var valueMax: Double
    public var controls: String?
    public var label: String?

    public init(_ orientation: Orientation, valueNow: Double, valueMax: Double) {
        self.orientation = orientation
        self.valueNow = valueNow
        self.valueMax = max(0, valueMax)
    }

    public static func fromScrollPos(_ position: ScrollPos, _ orientation: Orientation) -> Self {
        let axis = orientation == .horizontal ? 0 : 1
        let maximum = max(0, position.max64[axis])
        return Self(orientation, valueNow: max(0, min(maximum, position.offset64[axis])), valueMax: maximum)
    }

    public func valueMin(_ minimum: Double) -> Self {
        var copy = self
        copy.valueMin = minimum
        return copy
    }

    public func controls(_ key: String) -> Self {
        var copy = self
        copy.controls = key
        return copy
    }

    public func label(_ label: String) -> Self {
        var copy = self
        copy.label = label
        return copy
    }

    public func apply<State>(_ element: El<State>) -> El<State> { ariaScrollBar(element, self) }
}

public func ariaScrollBar<State>(_ element: El<State>, _ spec: ScrollBarAria) -> El<State> {
    var result = element.role("scrollbar").orientation(spec.orientation)
        .rangeValue(spec.valueNow, min: spec.valueMin, max: spec.valueMax)
    if let controls = spec.controls.flatMap(kitNonblank) { result = result.controls(controls) }
    if let label = spec.label.flatMap(kitNonblank) { result = result.label(label) }
    return result
}

public extension Headless {
    typealias ThumbGeometry = RuneKit.ThumbGeometry
    typealias TrackPressAction = RuneKit.TrackPressAction
    typealias ScrollBarAria = RuneKit.ScrollBarAria
}
