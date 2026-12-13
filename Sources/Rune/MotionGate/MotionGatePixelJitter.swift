// crates/rune/src/motion_gate/check/jitter.rs
import Foundation

/// Device-pixel ink bounds and the ordered top-left corners of the glyph quads.
public struct MotionGateGlyphProbe: Sendable, Equatable {
    public var bounds: SIMD4<Float>
    public var origins: [SIMD2<Float>]

    public init(bounds: SIMD4<Float>, origins: [SIMD2<Float>]) {
        self.bounds = bounds
        self.origins = origins
    }
}

/// The coarse motion grid can miss a single moving glyph. Compare the exact
/// edges, painted edges, and each glyph before the recording is downsampled.
enum MotionGatePixelJitter {
    private static let rule = "pixel-jitter"
    private static let threshold = motionGateRule(rule)
    private static let stationary: Float = 1e-4
    private static let edges = ["x0", "y0", "x1", "y1"]
    private static let axes = ["x", "y"]

    private struct Change {
        var axis: String
        var delta: Float = 0

        mutating func take(_ name: String, _ value: Float) {
            if abs(value) > abs(delta) { axis = name; delta = value }
        }

        func shift(_ what: String) -> String {
            "\(what) \(axis) shifted \(String(format: "%+.2f", delta)) px while exact rect held still"
        }

        func drift(_ what: String) -> String {
            "\(what) \(axis) drifted \(String(format: "%.2f", delta)) px while exact rect held still"
        }
    }

    private static func edgeDelta(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Change {
        var change = Change(axis: edges[0])
        for i in 0..<4 { change.take(edges[i], b[i] - a[i]) }
        return change
    }

    private static func originDelta(_ a: [SIMD2<Float>], _ b: [SIMD2<Float>]) -> Change {
        var change = Change(axis: axes[0])
        for i in a.indices {
            for axis in 0..<2 { change.take(axes[axis], b[i][axis] - a[i][axis]) }
        }
        return change
    }

    /// A sequence of subpixel moves can drift by more than a pixel even
    /// though each pair is within tolerance. Keep extrema for the whole hold.
    private struct GlyphSpan {
        var lo: SIMD4<Float>
        var hi: SIMD4<Float>
        var minOrigins: [SIMD2<Float>]
        var maxOrigins: [SIMD2<Float>]

        init(_ probe: MotionGateGlyphProbe) {
            lo = probe.bounds
            hi = probe.bounds
            minOrigins = probe.origins
            maxOrigins = probe.origins
        }

        mutating func check(_ a: MotionGateGlyphProbe, _ b: MotionGateGlyphProbe) -> String? {
            if minOrigins.count != b.origins.count { self = Self(a) }
            let bounds = edgeDelta(a.bounds, b.bounds)
            if abs(bounds.delta) >= threshold { return bounds.shift("glyph") }
            for i in 0..<4 {
                lo[i] = min(lo[i], b.bounds[i])
                hi[i] = max(hi[i], b.bounds[i])
            }
            let span = edgeDelta(lo, hi)
            if span.delta >= threshold { return span.drift("glyph") }
            if a.origins == b.origins { return nil }
            let step = originDelta(a.origins, b.origins)
            if abs(step.delta) >= threshold { return step.shift("interior glyph") }
            var drift = Change(axis: axes[0])
            for i in b.origins.indices {
                for axis in 0..<2 {
                    let v = b.origins[i][axis]
                    minOrigins[i][axis] = min(minOrigins[i][axis], v)
                    maxOrigins[i][axis] = max(maxOrigins[i][axis], v)
                    drift.take(axes[axis], maxOrigins[i][axis] - minOrigins[i][axis])
                }
            }
            return drift.delta >= threshold ? drift.drift("interior glyph") : nil
        }
    }

    private struct Hit {
        var frame: Int
        var detail: String
    }

    private struct ExactSteps {
        var previous = SIMD4<Float>.zero
        var hasPrevious = false
        var pending = SIMD4<Float>.zero
        var started = SIMD4<Int>.zero
        var still = SIMD4<UInt8>.zero
        var retarget: UInt8 = 0
        var pendingRetarget: UInt8 = 0
        var pendingFromRest: UInt8 = 0

        mutating func reset(continuous: Bool = false, input: Bool = false) {
            let budget = input ? 15 : (continuous ? retarget : 0)
            self = ExactSteps()
            retarget = budget
        }

        /// An input can interrupt a spring while it is still in flight. Allow
        /// one smooth reversal per edge if it continues toward the new target.
        /// Slow holds, a second reversal and an out-and-back at rest still count.
        mutating func step(_ rec: MotionGateRecording, _ track: MotionGateTrack,
                           _ index: Int, _ delta: SIMD4<Float>) -> Hit? {
            let k = track.frames[index].0
            let input = MotionGateCheckHelpers.userInputBetween(rec, k, k)
            if input { retarget = 15 }
            var best: Hit?
            var largest: Float = 0
            var checkedNext = false
            var next: SIMD4<Float>?
            for i in 0..<4 {
                let bit: UInt8 = 1 << i
                let d = delta[i]
                let old = previous[i]
                if abs(d) < stationary {
                    if k - started[i] > 3 { pending[i] = 0 }
                    previous[i] = 0
                    still[i] = min(2, still[i] + 1)
                    if !input && still[i] >= 2 { retarget &= ~bit }
                    continue
                }
                previous[i] = d
                still[i] = 0
                if abs(d) < threshold {
                    pending[i] = 0
                    continue
                }
                if pending[i] * d < 0 {
                    let interrupted = MotionGateCheckHelpers.userInputBetween(rec, started[i] + 1, k)
                    var smooth = false
                    if !interrupted && pendingRetarget & bit != 0 && started[i] == k - 1 {
                        if !checkedNext {
                            checkedNext = true
                            if let following = pair(rec, track, index + 1), following.exact {
                                next = following.y - following.x
                            }
                        }
                        let moving = pendingFromRest & bit == 0
                        if let next {
                            let k2 = track.frames[index + 1].0
                            smooth = abs(next[i]) >= stationary && (next[i] * d > 0 ||
                                (moving && MotionGateCheckHelpers.userInputBetween(rec, k2, k2)))
                        } else {
                            smooth = moving
                        }
                    }
                    let magnitude = max(abs(d), abs(pending[i]))
                    if !interrupted && !smooth && magnitude > largest {
                        largest = magnitude
                        let detail = String(format: "exact rect \(edges[i]) jittered %+.2f px then %+.2f px", pending[i], d)
                        best = Hit(frame: started[i], detail: detail)
                    }
                    if smooth { retarget &= ~bit }
                    pending[i] = 0
                    continue
                }
                let fromRest = hasPrevious ? abs(old) < threshold * 0.5 : k - 1 == rec.start
                if fromRest || (hasPrevious && old * d < 0) {
                    pendingRetarget = (pendingRetarget & ~bit) | (retarget & bit)
                    pendingFromRest = (pendingFromRest & ~bit) | (fromRest ? bit : 0)
                    if !input { retarget &= ~bit }
                    pending[i] = d
                    started[i] = k
                } else {
                    pending[i] = 0
                }
            }
            hasPrevious = true
            return best
        }
    }

    private struct Pair {
        let a, b: MotionGatePaint
        let x, y: SIMD4<Float>
        let surface, exact: Bool
    }

    /// Both the main check and the one-frame look-ahead require the same
    /// uninterrupted, visible pair. An ineligible pair cannot prove a reversal.
    private static func pair(_ rec: MotionGateRecording, _ t: MotionGateTrack, _ i: Int) -> Pair? {
        typealias Flags = MotionGateSnapFlags
        guard i > 0, i < t.frames.count else { return nil }
        let (k0, s0) = t.frames[i - 1], (k, s1) = t.frames[i]
        let flags = s0.flags | s1.flags
        guard k == k0 + 1, k > rec.start,
              !rec.instant.indices.contains(k) || !rec.instant[k],
              !rec.loads.contains(where: { k >= $0 && k - $0 <= 2 }),
              flags & (Flags.exiting | Flags.live | Flags.virtual) == 0,
              MotionGateCheckHelpers.seen(s0, rec.size), MotionGateCheckHelpers.seen(s1, rec.size),
              min(s0.op, s1.op) >= motionGateRule("faint"),
              abs(s0.scale - s1.scale) <= 1e-5, !scaledAncestor(rec, t, k),
              !t.words.contains(where: { $0.0 == k }), !t.edits.contains(where: { $0.0 == k }),
              i < t.paint.count, let a = t.paint[i - 1], let b = t.paint[i],
              !a.instant, !b.instant, !MotionGatePainted.marked(t, frame: k, kind: rule),
              let x = a.exactPx, let y = b.exactPx else { return nil }
        let surface = a.paintsBox || b.paintsBox || a.colors[MotionGatePaint.cText].a > 0.02
            || b.colors[MotionGatePaint.cText].a > 0.02
        let exact = flags & Flags.scrolling == 0 && (surface || a.glyphPx != nil || b.glyphPx != nil)
        return Pair(a: a, b: b, x: x, y: y, surface: surface, exact: exact)
    }

    private static func scaledAncestor(_ rec: MotionGateRecording, _ t: MotionGateTrack, _ k: Int) -> Bool {
        var parent = t.parent
        var depth = 0
        while let i = parent, rec.tracks.indices.contains(i), depth < rec.tracks.count {
            let track = rec.tracks[i]
            if let a = track.at(k - 1), let b = track.at(k), abs(a.scale - b.scale) > 1e-5 { return true }
            parent = track.parent
            depth += 1
        }
        return false
    }

    private static func stationaryShift(
        _ a: MotionGatePaint, _ b: MotionGatePaint, surface: Bool, text: Bool, span: inout GlyphSpan?
    ) -> String? {
        if let x = a.glyphPx, let y = b.glyphPx, !x.origins.isEmpty, x.origins.count == y.origins.count {
            if text {
                if span == nil { span = GlyphSpan(x) }
                if let detail = span?.check(x, y) { return detail }
            } else {
                span = nil
                let bounds = edgeDelta(x.bounds, y.bounds)
                if abs(bounds.delta) >= threshold { return bounds.shift("glyph") }
                let origins = originDelta(x.origins, y.origins)
                if abs(origins.delta) >= threshold { return origins.shift("interior glyph") }
            }
        } else {
            span = nil
        }
        if surface, let x = a.boxPx, let y = b.boxPx {
            let box = edgeDelta(x, y)
            if abs(box.delta) >= threshold { return box.shift("box") }
        }
        return nil
    }

    static func check(_ rec: MotionGateRecording, loops: Set<Int>, out: inout [MotionGateFinding]) {
        typealias Flags = MotionGateSnapFlags
        for (index, t) in rec.tracks.enumerated() {
            guard !loops.contains(index), !t.paint.isEmpty, t.role != "textbox" else { continue }
            var first: Hit?
            var later = 0
            var span: GlyphSpan?
            var steps = ExactSteps()
            for i in t.frames.indices.dropFirst() {
                let (k0, s0) = t.frames[i - 1], (k, s1) = t.frames[i]
                let flags = s0.flags | s1.flags
                guard let pair = pair(rec, t, i) else {
                    span = nil
                    let continuous = k == k0 + 1 && flags & Flags.scrolling == 0
                        && MotionGateCheckHelpers.seen(s0, rec.size) && MotionGateCheckHelpers.seen(s1, rec.size)
                    steps.reset(continuous: continuous,
                                input: continuous && MotionGateCheckHelpers.userInputBetween(rec, k, k))
                    continue
                }
                let (a, b, x, y, surface) = (pair.a, pair.b, pair.x, pair.y, pair.surface)
                var hit: Hit?
                if pair.exact {
                    hit = steps.step(rec, t, i, y - x)
                } else {
                    steps.reset()
                }
                if abs(edgeDelta(x, y).delta) < stationary {
                    let label = t.role != "icon" && (t.text != nil || flags & Flags.text != 0)
                    if let detail = stationaryShift(a, b, surface: surface, text: label, span: &span) {
                        hit = Hit(frame: k, detail: detail)
                    }
                } else {
                    span = nil
                }
                if let hit {
                    if first == nil { first = hit } else { later += 1 }
                }
            }
            if let first {
                let suffix = later == 0 ? "" : " (and \(later) later frames)"
                out.append(MotionGateFinding(kind: rule, element: motionGateShort(t.path),
                                             frame: first.frame, detail: first.detail + suffix))
            }
        }
    }
}
