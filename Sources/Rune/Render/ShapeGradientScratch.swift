import Foundation

/// Short gradient ramps and clipped triangles fit in eight elements. Keep
/// those values inline on deployment targets predating Swift's InlineArray.
/// The spill array can grow without imposing an artificial polygon limit.
struct GradientBuffer<Element>: RandomAccessCollection, MutableCollection {
    private var fixed: (Element, Element, Element, Element, Element, Element, Element, Element)
    private var overflow: [Element] = []
    private(set) var count = 0
    var startIndex: Int { 0 }
    var endIndex: Int { count }
    var didSpill: Bool { overflow.capacity > 0 }

    init(repeating seed: Element, capacity: Int = 8) {
        fixed = (seed, seed, seed, seed, seed, seed, seed, seed)
        if capacity > 8 { overflow.reserveCapacity(capacity - 8) }
    }

    subscript(_ index: Int) -> Element {
        @inline(__always) get {
            precondition(index >= 0 && index < count)
            switch index {
            case 0: return fixed.0
            case 1: return fixed.1
            case 2: return fixed.2
            case 3: return fixed.3
            case 4: return fixed.4
            case 5: return fixed.5
            case 6: return fixed.6
            case 7: return fixed.7
            default: return overflow[index - 8]
            }
        }
        @inline(__always) set {
            precondition(index >= 0 && index < count)
            switch index {
            case 0: fixed.0 = newValue
            case 1: fixed.1 = newValue
            case 2: fixed.2 = newValue
            case 3: fixed.3 = newValue
            case 4: fixed.4 = newValue
            case 5: fixed.5 = newValue
            case 6: fixed.6 = newValue
            case 7: fixed.7 = newValue
            default: overflow[index - 8] = newValue
            }
        }
    }

    @inline(__always)
    mutating func append(_ value: Element) {
        let index = count
        count += 1
        if index < 8 { self[index] = value } else { overflow.append(value) }
    }

    @inline(__always)
    mutating func truncate(_ newCount: Int) {
        precondition(newCount >= 0 && newCount <= count)
        if count > 8 { overflow.removeLast(count - Swift.max(newCount, 8)) }
        count = newCount
    }
}

/// Reuse a bounded set of transient arrays on the painting thread. A nested
/// paint can finish or throw without mutating its caller's geometry.
final class ShapeGradientScratch {
    static let maxPoints = 2_048
    static let maxSteps = 128
    static let maxCuts = 512
    static let maxBands = 512
    private static let key = "rune.shape.gradientScratch"

    var points = [SIMD2<Float>]()
    var projections = [Float]()
    var rawSteps = [Int]()
    var cuts = [Float]()
    var bands = [SIMD4<Float>?]()
    private var busy = false

    static func clearScratch() {
        let locals = RuneExecutionContext.locals
        if let scratch = locals[key] as? ShapeGradientScratch, !scratch.busy {
            locals.removeObject(forKey: key)
        }
    }

    func trim() {
        points.removeAll(keepingCapacity: points.capacity <= Self.maxPoints)
        projections.removeAll(keepingCapacity: projections.capacity <= Self.maxPoints)
        rawSteps.removeAll(keepingCapacity: rawSteps.capacity <= Self.maxSteps)
        cuts.removeAll(keepingCapacity: cuts.capacity <= Self.maxCuts)
        bands.removeAll(keepingCapacity: bands.capacity <= Self.maxBands)
    }

    static func withScratch<T>(_ body: (ShapeGradientScratch) throws -> T) rethrows -> T {
        let locals = RuneExecutionContext.locals
        let scratch: ShapeGradientScratch
        if let entry = locals[key] as? ShapeGradientScratch {
            if entry.busy { return try body(ShapeGradientScratch()) }
            scratch = entry
        } else {
            scratch = ShapeGradientScratch()
            locals[key] = scratch
        }
        scratch.busy = true
        defer {
            scratch.trim()
            scratch.busy = false
        }
        return try body(scratch)
    }
}
