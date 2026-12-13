import Rune

/// Activity over the last two seconds. A phantom wake is an unchanged frame
/// attempted while the draw rate is at or below the configured quiet rate.
public enum Activity: Sendable, Equatable {
    case unknown
    case rest
    case idle
    case active(drawnHz: Double)
    case phantomWake(unchangedHz: Double)
}

/// Eight 250 ms buckets keep rates independent of display refresh rate.
struct ActivityTracker {
    private struct SurfaceWindow {
        let at: Double
        let totals: SurfaceCounts
        var drawnDelta: UInt64
        let span: Double
    }

    private var resting = false
    private var startedAt: Double?
    private var headStart: Double?
    private var head = 0
    private var draws = SIMD8<UInt32>.zero
    private var unchanged = SIMD8<UInt32>.zero
    private var surface: SurfaceWindow?

    mutating func reset() { self = Self() }

    mutating func onRest(at: Double) {
        resting = true
        draws = .zero
        unchanged = .zero
        headStart = at
        if startedAt == nil { startedAt = at }
        surface?.drawnDelta = 0
    }

    mutating func onOutcome(at: Double, outcome: FrameOutcome) {
        if startedAt == nil { startedAt = at }
        if outcome == .drawn || outcome == .unchanged { resting = false }
        advance(to: at)
        switch outcome {
        case .drawn:
            if draws[head] < .max { draws[head] += 1 }
        case .unchanged:
            if unchanged[head] < .max { unchanged[head] += 1 }
        case .skipped:
            break
        }
    }

    mutating func onSurface(at: Double, totals: SurfaceCounts) {
        if startedAt == nil { startedAt = at }
        var new = SurfaceWindow(at: at, totals: totals, drawnDelta: 0, span: 0)
        if let old = surface, at > old.at, totals.presents >= old.totals.presents {
            new = SurfaceWindow(at: at, totals: totals, drawnDelta: totals.presents - old.totals.presents,
                                span: at - old.at)
            if new.drawnDelta > 0 { resting = false }
        }
        surface = new
    }

    func classify(now: Double, config: MonitorConfig) -> Activity {
        if resting { return .rest }
        guard let startedAt, now - startedAt >= 0.5 else { return .unknown }
        let coverage = min(now - startedAt, 2)
        let (drawCount, unchangedCount, covered) = recent(now: now, coverage: coverage)
        let seconds = max(covered, 1e-6)
        var drawnHz = Double(drawCount) / seconds
        let unchangedHz = Double(unchangedCount) / seconds
        if drawCount == 0, let surface, surface.drawnDelta > 0, surface.span > 0, now - surface.at < 2 {
            drawnHz = Double(surface.drawnDelta) / surface.span
        }
        let quietHz = drawCount > 0 ? Double(drawCount) / coverage : drawnHz
        if config.unchangedHzThreshold > 0, unchangedCount > 0, unchangedHz >= config.unchangedHzThreshold,
           quietHz <= config.quietDrawnHz {
            return .phantomWake(unchangedHz: unchangedHz)
        }
        return drawnHz > 0 ? .active(drawnHz: drawnHz) : .idle
    }

    private mutating func advance(to at: Double) {
        guard let headStart else {
            self.headStart = at
            head = 0
            return
        }
        let elapsed = at - headStart
        guard elapsed >= 0.25 else { return }
        if elapsed >= 2 {
            draws = .zero
            unchanged = .zero
            head = 0
            self.headStart = at
            return
        }
        let steps = Int(elapsed * 4)
        for _ in 0..<steps {
            head = (head + 1) % 8
            draws[head] = 0
            unchanged[head] = 0
        }
        self.headStart = headStart + Double(steps) * 0.25
    }

    private func recent(now: Double, coverage: Double) -> (UInt32, UInt32, Double) {
        guard let headStart, now - headStart < 2 else { return (0, 0, coverage) }
        let age = max(0, now - headStart)
        let keep = 8 - Int(age * 4)
        var drawn: UInt32 = 0
        var skipped: UInt32 = 0
        for offset in 0..<keep {
            let index = (head + 8 - offset) % 8
            drawn += min(.max - drawn, draws[index])
            skipped += min(.max - skipped, unchanged[index])
        }
        let span = now < headStart ? coverage : min(coverage, Double(keep - 1) * 0.25 + age)
        return (drawn, skipped, span)
    }
}
