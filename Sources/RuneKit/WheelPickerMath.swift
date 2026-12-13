#if !RuneKitCoreOnly || RuneKitWheelPicker
import Foundation

/// A wheel position is measured in rows, so resizing does not change selection.
public func wrapOffset(_ offset: Double, len: Int) -> Double {
    guard len > 0, offset.isFinite else { return 0 }
    let count = Double(len)
    var wrapped = offset.truncatingRemainder(dividingBy: count)
    if wrapped < 0 { wrapped += count }
    return wrapped < count ? wrapped : 0
}

/// Signed shortest arc. An exact half-turn travels forward.
public func circularDelta(from: Double, to: Double, len: Int) -> Double {
    guard len > 0, from.isFinite, to.isFinite else { return 0 }
    let distance = wrapOffset(to - from, len: len)
    return distance > Double(len) * 0.5 ? distance - Double(len) : distance
}

public func projectLandingOffset(_ offset: Double, velocityRowsPerSec: Double) -> Double {
    guard offset.isFinite else { return 0 }
    guard velocityRowsPerSec.isFinite, abs(velocityRowsPerSec) >= 0.6 else { return offset }
    return offset + max(-40, min(40, velocityRowsPerSec / 5.5))
}

public func snapNearestIndex(
    _ offset: Double, len: Int, looping: Bool, isDisabled: (Int) -> Bool = { _ in false }
) -> Int? {
    guard len > 0 else { return nil }
    let safe = offset.isFinite ? offset : 0
    let normalized = looping ? wrapOffset(safe, len: len) : max(0, min(Double(len - 1), safe))
    var best: Int?
    var bestDistance = Double.infinity
    for i in 0..<len where !isDisabled(i) {
        let delta = looping ? circularDelta(from: normalized, to: Double(i), len: len) : Double(i) - normalized
        // Ascending iteration and a strict improvement preserve lower-index ties.
        if abs(delta) + 1e-9 < bestDistance {
            best = i
            bestDistance = abs(delta)
        }
    }
    return best
}

public func edgeEnabledIndex(
    last: Bool, len: Int, isDisabled: (Int) -> Bool = { _ in false }
) -> Int? {
    guard len > 0 else { return nil }
    return last ? (0..<len).last { !isDisabled($0) } : (0..<len).first { !isDisabled($0) }
}

public func stepEnabledIndex(
    _ current: Int?, delta: Int, len: Int, looping: Bool, isDisabled: (Int) -> Bool = { _ in false }
) -> Int? {
    guard len > 0 else { return nil }
    if delta == 0 {
        if let current, (0..<len).contains(current), !isDisabled(current) { return current }
        return snapNearestIndex(Double(current ?? 0), len: len, looping: looping, isDisabled: isDisabled)
    }
    guard let current, (0..<len).contains(current) else {
        return edgeEnabledIndex(last: delta < 0, len: len, isDisabled: isDisabled)
    }
    let direction = delta > 0 ? 1 : -1
    if looping {
        // Reduce before adding to keep even Int.min / Int.max jumps in range.
        let shift = delta % len
        var target = shift >= len - current ? shift - (len - current) : current + shift
        if target < 0 { target += len }
        for _ in 0..<len {
            if !isDisabled(target) { return target }
            target += direction
            if target == len { target = 0 }
            else if target < 0 { target = len - 1 }
        }
        return nil
    }
    var target = current + max(-current, min(len - 1 - current, delta))
    while (0..<len).contains(target) {
        if !isDisabled(target) { return target }
        target += direction
    }
    return edgeEnabledIndex(last: delta > 0, len: len, isDisabled: isDisabled)
}

func applyWheelBounds(_ offset: Double, len: Int, looping: Bool, rubberBand: Bool) -> Double {
    guard len > 0, offset.isFinite else { return 0 }
    if looping { return wrapOffset(offset, len: len) }
    let edge = min(Double(len - 1), max(0, offset))
    let overshoot = offset - edge
    return rubberBand ? edge + overshoot * 0.35 / (1 + abs(overshoot) * 0.25) : edge
}

func computeRowLook(
    distance: Float, halfVisible: Int, selected: Bool, disabled: Bool, minOpacity: Float,
    minScale: Float, tilt: Bool, highContrast: Bool, forcedColors: Bool
) -> (look: RowLook, yFactor: Float) {
    let span = Float(max(1, halfVisible))
    let normalized = min(1.5, abs(distance) / span)
    let t = min(normalized, 1)
    let minimum = forcedColors ? 1 : highContrast ? max(minOpacity, 0.85) : minOpacity
    let base = normalized <= 1
        ? 1 - (1 - minimum) * t
        : max(forcedColors ? 1 : 0.2, minimum * (1 - 0.6 * (normalized - 1)))
    let cap: Float = forcedColors ? 0.8 : highContrast ? 0.65 : 0.42
    let opacity = disabled ? max(0.15, min(base * cap, 1)) : max(0, min(base, 1))
    let scale: Float, vertical: Float, y: Float
    if tilt {
        let maxAngle = Float.pi / 3
        let angle = max(-1, min(1, distance / (span + 1))) * maxAngle
        vertical = max(0.35, cos(angle))
        scale = 1 - (1 - minScale) * (1 - vertical)
        y = sin(angle) * ((span + 1) / sin(maxAngle))
    } else {
        vertical = 1
        scale = 1 - (1 - minScale) * t
        y = distance
    }
    return (RowLook(
        distance: distance, absDistance: abs(distance), normalized: normalized, selected: selected,
        disabled: disabled, opacity: opacity, scale: scale, verticalScale: vertical
    ), y)
}
#endif
