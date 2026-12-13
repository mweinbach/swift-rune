import Foundation
import Rune

/// Keep dash phase across adjoining segments and use flat caps at every
/// interruption. The heap trace stays distinct even when it overlaps RSS.
private func dashedHeap(_ points: [Vec2], into shape: inout Shape, color: Color) {
    let epsilon = 1e-6
    var phase: Double = 0
    var run: [Vec2] = []
    func flush() {
        if run.count >= 2 {
            shape.appendOp(.stroke(points: run, closed: false, width: 0.9, cap: .butt, color: color))
        }
        run = []
    }
    for (a, b) in zip(points, points.dropFirst()) {
        let x = Double(a.x), y = Double(a.y)
        let dx = Double(b.x) - x, dy = Double(b.y) - y
        let length = hypot(dx, dy)
        guard length.isFinite, length > epsilon else { continue }
        let inverse = 1 / length
        var cursor: Double = 0
        while cursor < length - epsilon {
            let on = phase < 2.5
            let remaining = (on ? 2.5 : 5) - phase
            if remaining <= epsilon {
                if on { flush() }
                phase = on ? 2.5 : 0
                continue
            }
            let next = min(length, cursor + min(length - cursor, remaining))
            guard next > cursor else { break }
            if on {
                if run.isEmpty {
                    let start = cursor * inverse
                    run.append(Vec2(Float(x + dx * start), Float(y + dy * start)))
                }
                let end = next * inverse
                run.append(Vec2(Float(x + dx * end), Float(y + dy * end)))
            } else if !run.isEmpty {
                flush()
            }
            phase += next - cursor
            if on && phase >= 2.5 - epsilon {
                phase = 2.5
                flush()
            } else if !on && phase >= 5 - epsilon {
                phase = 0
            }
            cursor = next
        }
    }
    flush()
}

/// Use the same axes and sample projections for the chart and its geometry
/// fingerprint. Only the draw pass materializes points and dash segments.
struct MemorySparkProjection {
    let kind: PrimaryMemoryKind
    let left, top, right, floor, width, height: Float
    let primaryCount, heapCount: Int
    let peak: Double?
    let start, end, elapsed, inverseCount, minimum, inverse: Double

    init?(_ samples: [MemoryPoint], size: Vec2, mini: Bool, isWindows: Bool) {
        let w = size.x, h = size.y
        // Avoid unbounded dash generation if a host passes a layout sentinel.
        guard w >= 1, h >= 1, w <= 65_536, h <= 65_536, let latest = samples.last else { return nil }
        let kind = primaryMemory(latest, isWindows: isWindows).kind
        var primaryCount = 0, heapCount = 0
        var peak: Double?
        var low = Double.infinity, high = -Double.infinity
        var start = Double.infinity, end = -Double.infinity
        for (index, sample) in samples.enumerated() {
            let at = sample.atMs.isFinite ? sample.atMs : Double(index) * 1_000
            start = min(start, at)
            end = max(end, at)
            if let bytes = Self.bytes(sample, kind) {
                primaryCount += 1
                low = min(low, Double(bytes))
                high = max(high, Double(bytes))
            }
            if !mini {
                if let top = kind == .footprint ? sample.footprintPeakBytes : (kind == .rss ? sample.residentPeakBytes : nil) {
                    peak = max(peak ?? 0, Double(top))
                }
                if let active = sample.heapLiveBytes, active >= 0 {
                    heapCount += 1
                    low = min(low, Double(active))
                    high = max(high, Double(active))
                }
            }
        }
        if let peak { high = max(high, peak) }
        guard primaryCount >= 2, low.isFinite, high.isFinite else { return nil }
        self.kind = kind
        self.primaryCount = primaryCount
        self.heapCount = heapCount
        self.start = start
        self.end = end
        self.peak = peak
        left = min((w - 1) * 0.5, mini ? 2 : 4)
        top = min((h - 1) * 0.5, mini ? 2.5 : 5)
        let bottom: Float = min(max(0, h - 1 - top), mini ? 2 : 3)
        width = max(1, w - left * 2)
        height = max(1, h - top - bottom)
        right = min(w, left + width)
        floor = min(h, top + height)
        let span = max(high - low, high * 0.08, 1)
        minimum = max(low - span * 0.08, 0)
        let range = high + span * 0.08 - minimum
        guard range.isFinite, range > 0 else { return nil }
        inverse = Double(height) / max(1, range)
        elapsed = end > start && (end - start).isFinite ? end - start : 0
        inverseCount = 1 / Double(max(1, samples.count - 1))
    }

    private static func bytes(_ sample: MemoryPoint, _ kind: PrimaryMemoryKind) -> UInt64? {
        switch kind {
        case .footprint: sample.footprintBytes
        case .privateWs: sample.anonymousResidentBytes
        case .rss: sample.residentBytes
        }
    }

    func y(_ value: Double) -> Float {
        min(floor, max(0, top + height - Float((value - minimum) * inverse)))
    }

    func restX(_ restAt: Double?) -> Float? {
        guard let at = restAt, at.isFinite, elapsed > 0, (start...end).contains(at) else { return nil }
        return left + Float((at - start) / elapsed) * width
    }

    func forEach(_ samples: [MemoryPoint], heap: Bool, _ body: (Vec2) -> Void) {
        for (i, sample) in samples.enumerated() {
            let value: Double
            if heap {
                guard let active = sample.heapLiveBytes, active >= 0 else { continue }
                value = Double(active)
            } else {
                guard let bytes = Self.bytes(sample, kind) else { continue }
                value = Double(bytes)
            }
            let at = sample.atMs.isFinite ? sample.atMs : Double(i) * 1_000
            let fraction = elapsed > 0 ? (at - start) / elapsed : Double(i) * inverseCount
            body(Vec2(min(right, max(left, left + Float(fraction) * width)), y(value)))
        }
    }
}

func buildMemorySpark(_ snapshot: PanelSnapshot, theme: PerfTheme, size: Vec2, scale: Float,
                      mini: Bool, isWindows: Bool) -> Shape {
    buildMemorySpark(process: snapshot.process, theme: theme, size: size, scale: scale, mini: mini, isWindows: isWindows)
}

func buildMemorySpark(process: ProcessMetrics, theme: PerfTheme, size: Vec2, scale: Float,
                      mini: Bool, isWindows: Bool) -> Shape {
    let w = size.x, h = size.y
    let samples = process.samples
    guard let projection = MemorySparkProjection(samples, size: size, mini: mini, isWindows: isWindows) else { return .init() }
    let left = projection.left, top = projection.top, right = projection.right, floor = projection.floor
    let lineColor = (process.slopeMbPerSec ?? 0) >= 0.25 ? theme.amber : theme.memLine
    let px = scale.isFinite && scale > 0 ? 1 / max(0.25, scale) : 1
    var shape = Shape()
    if let peak = projection.peak {
        let line = panelHairline(px, h)
        let at = min(projection.y(peak), max(0, h - line))
        var pos = left
        while pos < right {
            shape.panelRect(pos, at, min(3, right - pos), line, theme.memPeak)
            pos += 7
        }
    }
    var line = [Vec2]()
    line.reserveCapacity(projection.primaryCount)
    projection.forEach(samples, heap: false) { point in
        var pt = point
        if let last = line.last {
            pt.x = max(last.x, pt.x)
            if abs(pt.x - last.x) <= 1e-4 && abs(pt.y - last.y) <= 1e-4 { return }
        }
        line.append(pt)
    }
    guard let first = line.first, let last = line.last else { return shape }
    if line.count >= 2, last.x > first.x + 1e-4, line.contains(where: { $0.y < floor - 1e-3 }) {
        var poly = line
        if last.y < floor - 1e-4 { poly.append(Vec2(last.x, floor)) }
        if first.y < floor - 1e-4 { poly.append(Vec2(first.x, floor)) }
        let gradient = ShapeGradient.linear(Vec2(0, top), Vec2(0, floor),
                                            [(0, lineColor.alpha(theme.ramGradTop)), (1, lineColor.alpha(0))])
        shape.appendOp(.fillGradient(points: poly, gradient: gradient))
    }
    if !mini, let rest = projection.restX(process.lastRestReclaimAtMs) {
        let tick = panelHairline(px, w)
        let pos = min(max(0, rest), max(0, w - tick))
        var py = max(0, top - 1)
        while py < floor {
            shape.panelRect(pos, py, tick, min(2, floor - py), theme.memRest)
            py += 4
        }
    }
    if projection.heapCount >= 2 {
        var heap = [Vec2]()
        heap.reserveCapacity(projection.heapCount)
        projection.forEach(samples, heap: true) { heap.append($0) }
        dashedHeap(heap, into: &shape, color: theme.memHeap)
    }
    shape.panelStroke(line, width: mini ? 1.2 : 1.5, color: lineColor)
    let radius: Float = mini ? 1.6 : 2.4
    return shape.roundedRect([last.x - radius, last.y - radius, radius * 2, radius * 2],
                             radius: radius, color: lineColor)
}
