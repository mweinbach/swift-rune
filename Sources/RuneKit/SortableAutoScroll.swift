import Foundation
import Rune

/// Configuration for edge auto-scroll during a pointer drag (`rune_kit::sortable::AutoScrollConfig`).
public struct AutoScrollConfig: Sendable, Equatable, Codable {
    /// Default distance from a viewport's top or bottom edge where auto-scroll engages, in points.
    public static let defaultEdgeZone: Float = 48.0
    /// Default maximum auto-scroll speed at or past the viewport edge, in points per second.
    public static let defaultMaxSpeed: Float = 600.0
    /// Default minimum auto-scroll speed right inside the edge zone, in points per second.
    public static let defaultMinSpeed: Float = 60.0
    /// A zero interval requests one drag repeat on the next presentation frame.
    public static let defaultInterval: Duration = .zero
    public static let maxAutoScrollDT: Float = 0.05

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

    /// Sets the tick interval between drag repeats. Use zero for frame pacing.
    public func interval(_ interval: Duration) -> AutoScrollConfig {
        var c = self
        c.interval = max(interval, .zero)
        return c
    }

    public func framePaced() -> Self { interval(.zero) }

    public var isEnabled: Bool {
        edgeZone.isFinite && maxSpeed.isFinite && edgeZone > 0 && maxSpeed > 0
    }

    public func velocity(
        _ pointer: Float, viewportStart: Float, viewportExtent: Float,
        scrollOffset: Float, maxScroll: Float
    ) -> Float? {
        guard isEnabled, pointer.isFinite, viewportStart.isFinite,
              viewportExtent.isFinite, viewportExtent > 0, scrollOffset.isFinite,
              maxScroll.isFinite, maxScroll > 0 else { return nil }
        let speed = DragAutoScroll(edgeZone: edgeZone, maxSpeed: maxSpeed)
            .minSpeed(minSpeed).maxZoneFraction(0.4)
            .speed(pointer, edgeStart: viewportStart, edgeEnd: viewportStart + viewportExtent)
        if speed < 0 && scrollOffset > 0 || speed > 0 && scrollOffset < maxScroll {
            return speed
        }
        return nil
    }

    public func canScrollAxis(
        _ pointer: Float, viewportStart: Float, viewportExtent: Float,
        scrollOffset: Float, maxScroll: Float
    ) -> Bool {
        velocity(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                 scrollOffset: scrollOffset, maxScroll: maxScroll) != nil
    }

    public func canScroll(
        _ pointerY: Float, viewportRect: SIMD4<Float>, scrollOffset: Float, maxScroll: Float
    ) -> Bool {
        canScrollAxis(pointerY, viewportStart: viewportRect.y, viewportExtent: viewportRect.w,
                      scrollOffset: scrollOffset, maxScroll: maxScroll)
    }

    public func stepAxis(
        _ pointer: Float, viewportStart: Float, viewportExtent: Float,
        scrollOffset: Float, maxScroll: Float, dtSecs: Float
    ) -> AutoScrollStep? {
        guard dtSecs.isFinite, dtSecs > 0,
              let speed = velocity(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                                   scrollOffset: scrollOffset, maxScroll: maxScroll) else { return nil }
        let current = min(max(0, scrollOffset), maxScroll)
        let next = min(max(0, current + speed * dtSecs), maxScroll)
        guard abs(next - current) > Float.ulpOfOne else { return nil }
        return AutoScrollStep(nextOffset: next, velocity: speed, repeatAfter: interval)
    }

    public func stepVertical(
        _ pointerY: Float, viewportRect: SIMD4<Float>, scrollOffset: Float,
        maxScroll: Float, dtSecs: Float
    ) -> AutoScrollStep? {
        stepAxis(pointerY, viewportStart: viewportRect.y, viewportExtent: viewportRect.w,
                 scrollOffset: scrollOffset, maxScroll: maxScroll, dtSecs: dtSecs)
    }
}

/// One computed auto-scroll step along the requested axis.
public struct AutoScrollStep: Sendable, Equatable {
    /// Clamped destination scroll offset in points.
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
    config.stepVertical(pointerY, viewportRect: viewportRect,
                        scrollOffset: scrollOffset, maxScroll: maxScroll, dtSecs: dtSecs)
}

public func autoScrollVelocity(
    _ config: AutoScrollConfig, pointer: Float, viewportStart: Float,
    viewportExtent: Float, scrollOffset: Float, maxScroll: Float
) -> Float? {
    config.velocity(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                    scrollOffset: scrollOffset, maxScroll: maxScroll)
}

public func canAutoScrollAxis(
    _ config: AutoScrollConfig, pointer: Float, viewportStart: Float,
    viewportExtent: Float, scrollOffset: Float, maxScroll: Float
) -> Bool {
    config.canScrollAxis(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                         scrollOffset: scrollOffset, maxScroll: maxScroll)
}

public func canAutoScroll(
    _ config: AutoScrollConfig, pointerY: Float, viewportRect: SIMD4<Float>,
    scrollOffset: Float, maxScroll: Float
) -> Bool {
    config.canScroll(pointerY, viewportRect: viewportRect,
                     scrollOffset: scrollOffset, maxScroll: maxScroll)
}

public func computeAutoScrollAxis(
    _ config: AutoScrollConfig, pointer: Float, viewportStart: Float,
    viewportExtent: Float, scrollOffset: Float, maxScroll: Float, dtSecs: Float
) -> AutoScrollStep? {
    config.stepAxis(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                    scrollOffset: scrollOffset, maxScroll: maxScroll, dtSecs: dtSecs)
}

/// Headless clocks can be irregular. Bound one tick after a long stall.
public func computeAutoScrollAxis(
    _ pointer: Float, viewportStart: Float, viewportExtent: Float, scrollOffset: Float,
    maxScroll: Float, dt: Float, config: AutoScrollConfig = AutoScrollConfig()
) -> AutoScrollStep? {
    guard dt.isFinite, dt > 0 else { return nil }
    return config.stepAxis(pointer, viewportStart: viewportStart, viewportExtent: viewportExtent,
                           scrollOffset: scrollOffset, maxScroll: maxScroll,
                           dtSecs: min(dt, AutoScrollConfig.maxAutoScrollDT))
}

public func computeAutoScroll(
    _ pointerY: Float, viewportTop: Float, viewportHeight: Float, scrollOffset: Float,
    maxScroll: Float, dt: Float, config: AutoScrollConfig = AutoScrollConfig()
) -> AutoScrollStep? {
    computeAutoScrollAxis(pointerY, viewportStart: viewportTop, viewportExtent: viewportHeight,
                          scrollOffset: scrollOffset, maxScroll: maxScroll, dt: dt, config: config)
}

extension Duration {
    /// Seconds as `Float` (`Duration::as_secs_f32`).
    var sortableSecondsF32: Float {
        let c = components
        return Float(Double(c.seconds) + Double(c.attoseconds) * 1e-18)
    }
}
