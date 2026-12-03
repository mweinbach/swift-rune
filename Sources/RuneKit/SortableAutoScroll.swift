import Foundation
import Rune

// Edge auto-scroll math and viewport scroll tracking for `SortableList`
// (`rune_kit::sortable::auto_scroll`, upstream 4f64f825d).
//
// When a pointer drag approaches (or passes) the top or bottom edge of the enclosing scroll
// viewport, `computeAutoScroll` returns the next clamped scroll offset and velocity, scaling
// smoothly with edge proximity and stopping immediately once the pointer leaves the edge band or
// the viewport reaches either scroll limit.

/// Configuration for edge auto-scroll during a pointer drag (`rune_kit::sortable::AutoScrollConfig`).
public struct AutoScrollConfig: Sendable, Equatable {
    /// Default distance from a viewport's top or bottom edge where auto-scroll engages, in points.
    public static let defaultEdgeZone: Float = 48.0
    /// Default maximum auto-scroll speed at or past the viewport edge, in points per second.
    public static let defaultMaxSpeed: Float = 600.0
    /// Default minimum auto-scroll speed right inside the edge zone, in points per second.
    public static let defaultMinSpeed: Float = 60.0
    /// Default tick interval between auto-scroll drag repeats (60 Hz).
    public static let defaultInterval: Duration = .microseconds(16_667)

    /// Distance from the top and bottom viewport edges (in points) where auto-scroll engages.
    /// Automatically capped at 40% of the viewport height so the centre stays stationary.
    public var edgeZone: Float
    /// Maximum scroll speed at or past the viewport edge, in points per second.
    public var maxSpeed: Float
    /// Minimum scroll speed just inside the edge zone, in points per second.
    public var minSpeed: Float
    /// Delay between consecutive drag-repeat auto-scroll steps.
    public var interval: Duration

    /// Creates an `AutoScrollConfig` with sensible desktop defaults (`AutoScrollConfig::new`).
    public init() {
        edgeZone = Self.defaultEdgeZone
        maxSpeed = Self.defaultMaxSpeed
        minSpeed = Self.defaultMinSpeed
        interval = Self.defaultInterval
    }

    /// Memberwise initializer.
    public init(edgeZone: Float, maxSpeed: Float, minSpeed: Float, interval: Duration) {
        self.edgeZone = edgeZone
        self.maxSpeed = maxSpeed
        self.minSpeed = minSpeed
        self.interval = interval
    }

    /// Disables edge auto-scroll completely (`AutoScrollConfig::disabled`).
    public static func disabled() -> AutoScrollConfig {
        AutoScrollConfig(edgeZone: 0.0, maxSpeed: 0.0, minSpeed: 0.0, interval: defaultInterval)
    }

    /// Sets the top/bottom edge activation zone in points (negative values clamp to `0.0`).
    public func edgeZone(_ points: Float) -> AutoScrollConfig {
        var c = self
        c.edgeZone = points.isFinite ? max(points, 0.0) : 0.0
        return c
    }

    /// Sets the maximum scroll speed in points per second (negative values clamp to `0.0`).
    public func maxSpeed(_ pointsPerSec: Float) -> AutoScrollConfig {
        var c = self
        c.maxSpeed = pointsPerSec.isFinite ? max(pointsPerSec, 0.0) : 0.0
        if c.minSpeed > c.maxSpeed {
            c.minSpeed = c.maxSpeed
        }
        return c
    }

    /// Sets the minimum scroll speed just inside the edge zone in points per second.
    public func minSpeed(_ pointsPerSec: Float) -> AutoScrollConfig {
        var c = self
        let clamped = pointsPerSec.isFinite ? max(pointsPerSec, 0.0) : 0.0
        c.minSpeed = min(clamped, c.maxSpeed)
        return c
    }

    /// Sets the tick interval between auto-scroll drag repeats (clamped to at least 1 ms).
    public func interval(_ interval: Duration) -> AutoScrollConfig {
        var c = self
        c.interval = max(interval, .milliseconds(1))
        return c
    }
}

/// One computed auto-scroll step along the vertical axis (`rune_kit::sortable::AutoScrollStep`).
public struct AutoScrollStep: Sendable, Equatable {
    /// Clamped destination vertical scroll offset in points.
    public var nextOffset: Float
    /// Signed scroll velocity in points per second (negative = up, positive = down).
    public var velocity: Float
    /// When the drag handler should repeat while the pointer stays in the edge zone.
    public var repeatAfter: Duration

    public init(nextOffset: Float, velocity: Float, repeatAfter: Duration) {
        self.nextOffset = nextOffset
        self.velocity = velocity
        self.repeatAfter = repeatAfter
    }
}

/// Computes the vertical auto-scroll step for a pointer at `pointerY` (window points) relative to
/// a scroll viewport at `viewportRect` (`[x, y, w, h]` in window points), currently scrolled to
/// `scrollOffset` out of `maxScroll`, advancing by `dtSecs` (`rune_kit::sortable::compute_auto_scroll`).
///
/// Returns `nil` when auto-scroll is disabled, the pointer is in the centre dead zone, or the
/// viewport is already at the limit in the requested direction.
public func computeAutoScroll(
    _ config: AutoScrollConfig,
    pointerY: Float,
    viewportRect: SIMD4<Float>,
    scrollOffset: Float,
    maxScroll: Float,
    dtSecs: Float
) -> AutoScrollStep? {
    let vy = viewportRect[1]
    let vh = viewportRect[3]
    if !pointerY.isFinite
        || !vy.isFinite
        || !vh.isFinite
        || !scrollOffset.isFinite
        || !maxScroll.isFinite
        || !dtSecs.isFinite
        || vh <= 0.0
        || maxScroll <= 0.0
        || dtSecs <= 0.0
        || config.maxSpeed <= 0.0
    {
        return nil
    }

    let zone = max(min(config.edgeZone, vh * 0.4), 0.0)
    if zone <= 0.0 {
        return nil
    }

    let minSpeed = min(max(config.minSpeed, 0.0), config.maxSpeed)
    let maxSpeed = config.maxSpeed
    let distTop = pointerY - vy
    let distBottom = (vy + vh) - pointerY

    let velocity: Float
    if distTop < zone && scrollOffset > 0.0 {
        let t = min(max((zone - distTop) / zone, 0.0), 1.0)
        velocity = -(minSpeed + (maxSpeed - minSpeed) * t * t)
    } else if distBottom < zone && scrollOffset < maxScroll {
        let t = min(max((zone - distBottom) / zone, 0.0), 1.0)
        velocity = minSpeed + (maxSpeed - minSpeed) * t * t
    } else {
        return nil
    }

    let nextOffset = min(max(scrollOffset + velocity * dtSecs, 0.0), maxScroll)
    if abs(nextOffset - scrollOffset) <= Float.ulpOfOne {
        return nil
    }

    return AutoScrollStep(nextOffset: nextOffset, velocity: velocity, repeatAfter: config.interval)
}

extension Duration {
    /// Seconds as `Float` (`Duration::as_secs_f32`).
    var sortableSecondsF32: Float {
        let c = components
        return Float(Double(c.seconds) + Double(c.attoseconds) * 1e-18)
    }
}
