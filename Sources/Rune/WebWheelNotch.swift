import Foundation

extension WebMath {
    /// A discrete wheel still glides when several zoom/OS-scale combinations
    /// explain its delta. Only expose ticks if they all imply the same count.
    struct WebNotch: Equatable {
        let ticks: Float?
    }

    private enum Counts {
        case none, one(Int), ambiguous

        mutating func record(_ count: Int) {
            switch self {
            case .none: self = .one(count)
            case .one(count): break
            default: self = .ambiguous
            }
        }

        /// Chromium truncates 120 * count / zoom to an integer. Account for
        /// the float scale's rounding on either side of an integer boundary.
        mutating func match(_ wd: Double, at zoom: Double) -> Bool {
            guard (0.25 - 1e-5 ... 5 + 1e-5).contains(zoom) else { return false }
            let epsilon = (zoom * 64).rounded() == zoom * 64 ? 0 : zoom * 5e-7
            let low = zoom - epsilon, high = zoom + epsilon
            let first = max(1, Int(floor(wd * low / 120)))
            let last = min(10_000, Int(ceil((wd + 1) * high / 120)))
            guard first <= last else { return false }
            var found = false
            for k in first...last where floor(120 * Double(k) / high) <= wd && floor(120 * Double(k) / low) >= wd {
                record(k)
                found = true
            }
            return found
        }

        /// Check the continuous range of possible desktop scale factors, too.
        /// This can remove an ambiguous tick count, never introduce a notch.
        mutating func checkAmbiguity(_ wd: Double, scale: Double) {
            guard case .one = self else { return }
            let low = max(scale / 5, 0.25) - 1e-5, high = min(scale, 5) + 1e-5
            guard low <= high else { return }
            let first = max(1, Int(ceil(wd * low / 120)))
            let last = Int(ceil((wd + 1) * high / 120)) - 1
            if first < last { self = .ambiguous }
            else if first == last { record(first) }
        }
    }

    private static let browserZooms: [Double] = [
        0.25, 0.30, 0.33, 1 / 3, 0.50, 0.67, 2 / 3, 0.75, 0.80, 0.90, 1.00, 1.10, 1.20,
        1.25, 1.33, 4 / 3, 1.40, 1.50, 1.60, 1.75, 2.00, 2.25, 2.50, 3.00, 4.00, 5.00,
    ]

    private static func snappedZoom(_ zoom: Double) -> Double? {
        browserZooms.first { abs(zoom - $0) <= $0 * 5e-5 }
    }

    /// Bound the underlying single-click distance in device-independent
    /// pixels, independent of browser zoom or coalescing.
    private static func plausibleStep(_ delta: Double, _ wd: Double, isMac: Bool) -> Bool {
        let tolerance = max(0.05, delta * 1e-4)
        let low = 120 * max(0, delta - tolerance) / (wd + 1)
        let high = 120 * (delta + tolerance) / wd
        if isMac { return high >= 4 && low <= 4000 }
        guard high >= 32, low <= 4000 else { return false }
        let line = 100.0 / 3
        return max(1, ceil(low / line)) <= min(120, floor(high / line))
            || (low <= 120 && high >= 120) || (low <= 160.0 / 3 && high >= 53)
    }

    static func webPixelDeltaNotch(dx: Float, dy: Float, wheelDeltaX: Float?, wheelDeltaY: Float?,
                                   mods: Mods, scale: Float, isMac: Bool) -> WebNotch? {
        guard !(mods.ctrl && !mods.alt), scale.isFinite, scale > 0,
              dx.isFinite, dy.isFinite, (dx == 0) != (dy == 0) else { return nil }
        let vertical = dy != 0
        let delta = Double(vertical ? dy : dx)
        guard let tick = vertical ? wheelDeltaY : wheelDeltaX, tick.isFinite, tick != 0,
              (vertical ? wheelDeltaX : wheelDeltaY) ?? 0 == 0, (delta > 0) == (tick < 0) else { return nil }
        let wd = abs(Double(tick)).rounded()
        guard (1...120_000).contains(wd), abs(abs(Double(tick)) - wd) < 0.01,
              abs(Double(tick) + 3 * delta) > 1.25,
              plausibleStep(abs(delta), wd, isMac: isMac) else { return nil }

        var counts = Counts.none
        let scale = Double(scale)
        var matched = (isMac || scale >= 1 - 1e-6) && counts.match(wd, at: 1)
        if isMac {
            for factor in 1...3 {
                let raw = scale / Double(factor)
                if let zoom = snappedZoom(raw), counts.match(wd, at: zoom) { matched = true }
                // An arbitrary Retina split can only disambiguate a known match.
                _ = counts.match(wd, at: raw)
            }
        } else {
            if counts.match(wd, at: scale) { matched = true }
            for eighths in 8...40 {
                if let zoom = snappedZoom(scale / (Double(eighths) / 8)), counts.match(wd, at: zoom) {
                    matched = true
                }
            }
            counts.checkAmbiguity(wd, scale: scale)
        }
        guard matched else { return nil }
        if !vertical { return WebNotch(ticks: 0) }
        guard case .one(let k) = counts else { return WebNotch(ticks: nil) }
        return WebNotch(ticks: tick < 0 ? -Float(k) : Float(k))
    }
}
