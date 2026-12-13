import Foundation
import RuneMotion

/// One sampled target row, in points relative to its scroll viewport.
internal struct ScrollRowEdges: Equatable, Sendable {
    var id: NodeId
    var top: Double
    var bottom: Double

    func shifted(_ dy: Double) -> Self { Self(id: id, top: top + dy, bottom: bottom + dy) }
}

internal struct ScrollRowSample: Equatable, Sendable {
    var edges: ScrollRowEdges
    var settled = true
    var heightSettled = true
    var shift: Double = 0
}

/// Reused by successive viewport samples. Matching a large pinned list stays linear.
internal struct ScrollPhaseScratch {
    var rows: [ScrollRowSample] = []
    var matches: [(Int, Bool)?] = []
    var priorIndex: [NodeId: Int] = [:]
}

internal struct ScrollPhaseSample {
    var tail: ScrollRowSample?
    var virtualBefore: Float = 0
    var controlsScroll = true
}

extension SnapPhase {
    /// Keep the rounded and unrounded offsets on the same side of the ±½ pixel
    /// boundary. The integer carry preserves the full displacement through nesting.
    internal struct Value: Equatable, Sendable {
        var rigid: Float = 0
        var residual: Double = 0
        var exact: Double = 0
        var shift: Int64 = 0

        static let zero = Self()

        func combining(_ other: Self) -> Self {
            let sum = exact + other.exact
            let quant = (Double(rigid) + residual - exact) + (Double(other.rigid) + other.residual - other.exact)
            let rem = SnapPhase.remainder(sum)
            let carry = SnapPhase.integer(sum - rem)
            return SnapPhase.paired(
                phase: rem, quant: quant, shift: SnapPhase.add(SnapPhase.add(shift, other.shift), carry)
            )
        }
    }

    internal static func integer(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        if value >= Double(Int64.max) { return .max }
        if value <= Double(Int64.min) { return .min }
        return Int64(value.rounded())
    }

    internal static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? (b < 0 ? .min : .max) : sum
    }

    internal static func remainder(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let result = value.truncatingRemainder(dividingBy: 1)
        return result < 0 ? result + 1 : result
    }

    internal static func center(_ phase: Double) -> Double {
        let r = remainder(phase)
        let centered = r >= 0.5 ? r - 1 : r
        return abs(centered) < 1e-9 ? 0 : centered
    }

    internal static func quantized(_ value: Double) -> (Float, Int64) {
        guard value.isFinite else { return (0, 0) }
        let units = integer(value * 64)
        let remainder = units & 63
        let centered = remainder >= 32 ? remainder - 64 : remainder
        // Divide first to avoid overflowing when the input saturates at Int64.max.
        let carry = (units >> 6) + (remainder >= 32 ? 1 : 0)
        return (Float(centered) / 64, carry)
    }

    public static func wrapPhasePx(_ px: Double) -> Float { quantized(px).0 }

    internal static func paired(phase: Double, quant: Double, shift: Int64) -> Value {
        let centered = center(phase)
        let sum = centered + (quant.isFinite ? quant : 0)
        let (rigid, wrap) = quantized(sum)
        let residual = (sum - Double(wrap)) - Double(rigid)
        let exact = centered - Double(wrap)
        let carry = remainder(phase) >= 0.5 ? Int64(1) : 0
        return Value(rigid: rigid, residual: abs(residual) < 1e-11 ? 0 : residual,
                     exact: exact == 0 ? 0 : exact, shift: add(add(shift, carry), wrap))
    }

    internal static func tolerance(_ magnitude: Double, scale: Double, floor: Double) -> Double {
        max(8 * magnitude * Double(Float.ulpOfOne) * scale, floor)
    }

    private struct Accumulator {
        var phase: Double = 0
        var quant: Double = 0
        var shift: Int64 = 0

        var value: Value { SnapPhase.paired(phase: phase, quant: quant, shift: shift) }

        mutating func advance(_ pixels: Double) {
            guard pixels.isFinite, pixels != 0 else { return }
            let total = phase + pixels
            let rem = SnapPhase.remainder(total)
            shift = SnapPhase.add(shift, SnapPhase.integer(total - rem))
            if SnapPhase.center(rem) == 0 {
                if rem >= 0.5 { shift = SnapPhase.add(shift, 1) }
                phase = 0
            } else {
                phase = rem
            }
        }

        mutating func apply(_ reflow: PinnedReflow, drawn: Double, exact: Double, scale: Double) {
            switch reflow {
            case .none: break
            case let .pure(layout, rounding):
                advance(layout * scale)
                quant += rounding * scale
            case .shared(let layout):
                advance(layout * scale)
                let c = SnapPhase.center(phase)
                guard c != 0 else { quant = 0; return }
                let residual = ((drawn * scale * 64).rounded()
                    - ((exact * scale - c) * 64).rounded()) / 64 - c
                quant = abs(residual) <= 1.0 / 32.0 + 1e-3 ? residual : 0
            }
        }
    }

    private enum PinnedReflow {
        case none
        case pure(layout: Double, rounding: Double)
        case shared(Double)
    }

    private struct ReflowContext {
        let previousDrawn: Double
        let drawn: Double
        let previousExact: Double
        let exact: Double
        let scale: Double

        /// Compare both edges. Subtree growth can anchor the bottom while the top stays
        /// put. A translated row can also coexist with an independent viewport resize.
        func compare(
            _ previous: ScrollRowEdges, _ current: ScrollRowEdges, rowShift: Double, transient: Bool
        ) -> PinnedReflow? {
            let adjusted = exact - rowShift
            let top = current.top - previous.top
            let bottom = current.bottom - previous.bottom
            let dd = drawn - rowShift - previousDrawn
            let de = adjusted - previousExact
            let magnitude = max(1, abs(previousExact), abs(adjusted), abs(previous.top), abs(current.top),
                                abs(previous.bottom), abs(current.bottom))
            let tolerance = SnapPhase.tolerance(magnitude, scale: scale, floor: 1.0 / 64)
            let follows = abs(dd - de) * scale <= 1.0 / 32 + 1e-3
            let topMatches = abs(top - de) * scale <= tolerance
            let bottomMatches = abs(bottom - de) * scale <= tolerance
            if follows && top * de > 0 && topMatches { return .pure(layout: top, rounding: dd - top) }
            if follows && bottom * de > 0 && bottomMatches { return .pure(layout: bottom, rounding: dd - bottom) }
            if abs(top - bottom) * scale <= tolerance {
                if abs(de) * scale <= tolerance && abs(top) * scale <= tolerance {
                    if transient && follows && abs(dd) * scale > 1e-9 { return .pure(layout: 0, rounding: dd) }
                    return PinnedReflow.none
                }
                if previousExact > 0 && adjusted > 0 { return .shared(top) }
                if top * de > 0 && top * dd > 0 {
                    let magnitude = min(abs(top), abs(de), abs(dd))
                    return .shared(top < 0 ? -magnitude : magnitude)
                }
                return PinnedReflow.none
            }
            // An undecided internal reshape permits falling back to an earlier common row.
            return topMatches || bottomMatches ? PinnedReflow.none : nil
        }

        func match(
            previous: SnapAnchor, tail: ScrollRowSample?, transient: Bool, tracksShift: Bool,
            scratch: inout ScrollPhaseScratch
        ) -> (PinnedReflow, Double) {
            func evaluate(_ old: ScrollRowEdges, _ row: ScrollRowSample) -> (PinnedReflow, Double)? {
                let dy = transient && tracksShift ? row.shift : 0
                guard let result = compare(old, row.edges, rowShift: dy, transient: transient) else { return nil }
                return (result, dy)
            }

            var triedTail = false
            if let last = previous.edges, let tail, last.id == tail.edges.id,
               transient ? tail.heightSettled : tail.settled {
                if let result = evaluate(last, tail) { return result }
                triedTail = true
            }
            guard !scratch.rows.isEmpty else { return (.none, 0) }
            let oldRows = previous.rows.isEmpty ? previous.edges.map { [$0] } ?? [] : previous.rows
            guard !oldRows.isEmpty else { return (.none, 0) }
            let shift = previous.rows.isEmpty ? 0 : previous.rowsShift
            if oldRows.count > 32 {
                scratch.priorIndex.removeAll(keepingCapacity: true)
                scratch.priorIndex.reserveCapacity(oldRows.count)
                for (index, row) in oldRows.enumerated() { scratch.priorIndex[row.id] = index }
            }

            // A candidate must follow all surviving predecessors and precede all
            // surviving successors. This avoids matching across a reordered region.
            scratch.matches.removeAll(keepingCapacity: true)
            scratch.matches.reserveCapacity(scratch.rows.count)
            var maxPrior = -1
            for row in scratch.rows {
                let index = oldRows.count > 32 ? scratch.priorIndex[row.edges.id]
                    : oldRows.firstIndex { $0.id == row.edges.id }
                if let index {
                    scratch.matches.append((index, index > maxPrior))
                    maxPrior = max(maxPrior, index)
                } else {
                    scratch.matches.append(nil)
                }
            }
            var suffix = Int.max
            for index in scratch.rows.indices.reversed() {
                guard let (prior, prefixOK) = scratch.matches[index] else { continue }
                let ordered = prefixOK && prior < suffix
                suffix = min(suffix, prior)
                let row = scratch.rows[index]
                guard ordered, transient ? row.heightSettled : row.settled,
                      !triedTail || index != scratch.rows.count - 1 else { continue }
                if let result = evaluate(oldRows[prior].shifted(shift), row) { return result }
            }
            return (.none, 0)
        }
    }

    internal var current: Value {
        guard case let .active(_, phase, _, anchor) = self else { return .zero }
        return Self.paired(phase: phase, quant: anchor?.quantization ?? 0, shift: anchor?.integerShift ?? 0)
    }

    public var currentPhase: Float { current.rigid }

    internal mutating func noteStill(drawn: Double, exact: Double) {
        guard case let .active(scale, phase, pending, saved) = self, var anchor = saved else { return }
        anchor.drawn64 = drawn
        anchor.exact = exact.isFinite ? exact : drawn
        self = .active(scale: scale, phasePx: phase, pendingShift: pending, anchor: anchor)
    }

    internal mutating func paint(
        commit: UInt64, drawn: Double, exact rawExact: Double, pinned: Bool,
        sample: ScrollPhaseSample, tracksShift: Bool, scale: Float,
        scratch: inout ScrollPhaseScratch
    ) -> Value {
        guard scale > 0, scale.isFinite else { self = .unseen; return .zero }
        let exact = rawExact.isFinite ? rawExact : drawn
        let settled = sample.tail?.settled ?? true
        let s = Double(scale)
        var accumulator = Accumulator()
        var previous: SnapAnchor?
        var priorDrawn = drawn
        var committed = false
        if case let .active(oldScale, phase, pending, saved) = self {
            if oldScale == scale {
                accumulator = Accumulator(phase: phase, quant: saved?.quantization ?? 0,
                                          shift: saved?.integerShift ?? 0)
            }
            accumulator.advance(pending * s)
            previous = saved
            if let saved {
                priorDrawn = oldScale == scale ? saved.drawn64 : PixelHold.grid(saved.exact - pending, scale) + pending
                if pending != 0 {
                    let residual = drawn - priorDrawn
                    let magnitude = max(1, abs(saved.exact), abs(exact))
                    let tolerance = Self.tolerance(magnitude, scale: s, floor: 1e-3)
                    if abs(exact - saved.exact) * s <= tolerance && abs(residual) * s <= 1.0 / 64 + 1e-3 {
                        accumulator.quant += residual * s
                        priorDrawn = drawn
                    }
                }
                committed = saved.commitGen != commit
                if committed {
                    accumulator.advance((Double(saved.virtualBefore) - Double(sample.virtualBefore)) * s)
                }
            }
        }
        let baseline = previous?.hasBaseline == true && previous?.pinned == true && pinned
        var output = accumulator
        if let previous, baseline, (settled ? (committed || !previous.settled)
                                   : (!scratch.rows.isEmpty || sample.tail?.heightSettled != false)) {
            let context = ReflowContext(previousDrawn: priorDrawn, drawn: drawn,
                                        previousExact: previous.exact, exact: exact, scale: s)
            let (reflow, shift) = context.match(previous: previous, tail: sample.tail, transient: !settled,
                                                tracksShift: tracksShift && sample.controlsScroll, scratch: &scratch)
            output.apply(reflow, drawn: drawn - shift, exact: exact - shift, scale: s)
        }
        var next: SnapAnchor
        if !settled, baseline, let previous {
            // A transient growth row must never replace a settled baseline. Reevaluate
            // the provisional correction against that same baseline until it lands.
            next = previous
            next.commitGen = commit
            next.drawn64 = priorDrawn
            next.settled = false
            next.virtualBefore = sample.virtualBefore
        } else {
            accumulator = output
            next = SnapAnchor(commitGen: commit, drawn: Float(drawn), pinned: pinned, tail: nil,
                              settled: settled, virtualBefore: sample.virtualBefore)
            next.drawn64 = drawn
            next.exact = exact
            next.edges = settled ? sample.tail?.edges : nil
            if settled && pinned && scratch.rows.count > 1 {
                next.rows.reserveCapacity(scratch.rows.count)
                for row in scratch.rows where row.settled { next.rows.append(row.edges) }
            }
        }
        next.quantization = accumulator.quant
        next.integerShift = accumulator.shift
        self = .active(scale: scale, phasePx: accumulator.phase, pendingShift: 0, anchor: next)
        return output.value
    }
}
