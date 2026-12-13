import Foundation

/// The clock advances only after the encoder has recorded all the steps in a batch.
/// The target is tracked separately to detect rewinds even during warmup.
struct FireSimClock: Sendable, Equatable {
    var time: Float?
    var target: Float?
    var remaining = 0

    struct Batch: Sendable, Equatable {
        let steps: Int
        let reset: Bool
        let anchor: Float
        let tail: Int
        let next: FireSimClock

        var start: FireSimStart {
            let t = anchor - Float(tail) * FireSim.dt
            return reset ? .reset(t0: t) : .continue(t0: t)
        }

        /// Back-count from a fixed anchor so a fixed-time 12-frame warmup exactly
        /// reproduces the timestamps of a single 72-step render, including rounding.
        func stepTime(_ k: Int) -> Float {
            anchor - Float(tail - 1 - k) * FireSim.dt
        }
    }

    func schedule(_ requested: Float, frozen: Bool, budget: Int) -> Batch {
        let latest = target.flatMap { $0.isFinite ? $0 : nil }
        let t = time.flatMap { $0.isFinite ? $0 : nil }
        let now = requested.isFinite ? requested : latest ?? t ?? 0
        let limit = frozen ? FireSim.warmupSteps : max(1, min(budget, FireSim.warmupSteps))
        func warm(_ anchor: Float, count: Int, reset: Bool = false) -> Batch {
            let steps = min(count, limit)
            let rest = count - steps
            let next = FireSimClock(time: anchor - Float(rest) * FireSim.dt, target: anchor, remaining: rest)
            return Batch(steps: steps, reset: reset, anchor: anchor, tail: count, next: next)
        }
        if let t {
            if frozen {
                guard remaining > 0 else { return Batch(steps: 0, reset: false, anchor: t, tail: 0, next: self) }
                return warm(latest ?? t + Float(remaining) * FireSim.dt, count: remaining)
            }
            if remaining > 0, let latest, now >= latest - 1e-4 {
                return warm(max(now, latest), count: remaining)
            }
            if remaining == 0, now >= t - 1e-4 {
                // Clamp before converting to Int, even a pair of finite timestamps
                // can have an infinite difference.
                let due = min(Float(FireSim.maxSteps), max(0, (now - t) / FireSim.dt + 1e-3))
                let steps = Int(due)
                let next = steps == 0 ? self : FireSimClock(time: now, target: now)
                return Batch(steps: steps, reset: false, anchor: now, tail: steps, next: next)
            }
        }
        return warm(now, count: FireSim.warmupSteps, reset: true)
    }
}

/// The grid is allocated in cells and can be reused across moderate world-size changes.
struct FireGridLayout: Equatable, Sendable {
    let size: SIMD2<UInt32>
    let cell: Float
    var extent: SIMD2<Float> { SIMD2(Float(size.x) * cell, Float(size.y) * cell) }
    private static func axis(_ v: Float) -> Double { v.isFinite ? max(1, Double(v)) : 1 }
    private static func cells(_ size: SIMD2<UInt32>) -> UInt64 { UInt64(size.x) * UInt64(size.y) }

    static func ideal(for domain: FxRect) -> Self {
        let w = axis(domain.w), h = axis(domain.h)
        let area = w * h
        let soft = max(1, min(3, sqrt(area / 16_000)))
        var cell = max(soft, sqrt(area / 65_536), max(w, h) / 512)
        func dims() -> SIMD2<UInt32> {
            SIMD2(UInt32(min(512, max(8, ceil(w / cell)))), UInt32(min(512, max(8, ceil(h / cell)))))
        }
        var n = dims()
        // Ceilings can put an otherwise valid grid over the hard cap.
        if cells(n) > 65_536 {
            cell *= sqrt(Double(cells(n)) / 65_536)
            n = dims()
            while cells(n) > 65_536 {
                cell *= 1.01
                n = dims()
            }
        }
        return FireGridLayout(size: n, cell: Float(cell))
    }

    func reusing(_ candidate: SIMD2<UInt32>, for domain: FxRect) -> Self? {
        if size == candidate { return self }
        guard candidate.x > 0, candidate.y > 0,
              Self.cells(candidate) <= Self.cells(size) * 3 else { return nil }
        let c = max(1, Self.axis(domain.w) / Double(candidate.x), Self.axis(domain.h) / Double(candidate.y))
        guard c.isFinite, c <= Double(cell) * 1.75 else { return nil }
        return FireGridLayout(size: candidate, cell: Float(c))
    }

    func needsRefinement(to desired: Self) -> Bool {
        size != desired.size && (Double(cell) > Double(desired.cell) * 1.2 ||
                                 Self.cells(size) * 2 > Self.cells(desired.size) * 3)
    }

    /// Reused grids stay centered horizontally and pinned to the base of the fire.
    func placement(in domain: FxRect, desired: Self) -> (origin: SIMD2<Float>, fadeWidth: Float) {
        let origin = SIMD2(domain.x, domain.y)
        guard size != desired.size else { return (origin, domain.w) }
        let dx = domain.w.isFinite && extent.x.isFinite ? max(0, extent.x - domain.w) * 0.5 : 0
        let dy = domain.h.isFinite && extent.y.isFinite ? max(0, extent.y - domain.h) : 0
        return (origin - SIMD2(dx, dy), domain.w + 2 * dx)
    }
}

struct FireGridPlacement {
    let index: Int
    let origin: SIMD2<Float>
    let extent: SIMD2<Float>
    let fadeWidth: Float
}
