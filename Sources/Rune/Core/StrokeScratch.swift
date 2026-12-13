// Direct-ribbon scratch shared by adjacent calls on one paint thread.
import Foundation
import RuneMotion

/// Discard the current thread's unused stroke expansion buffers.
public func clearStrokeScratch() { StrokeExpansionScratch.clear() }

/// Keep the small working buffers used by the next direct stroke and let
/// larger allocations go while a window continues drawing.
public func trimStrokeScratch() { StrokeExpansionScratch.activeTrim() }

final class StrokeExpansionScratch {
    private static let key = "rune.shape.strokeExpansion"
    private var busy = false
    typealias Point = StrokeExpansion.Point

    var local: [Point] = []
    var clean: [Point] = []
    var dashLine: [Point] = []
    var offsets: [Double] = []
    var intervals: [(start: Double, end: Double)] = []
    var lengths: [Double] = []
    var directions: [Point] = []
    var ribbon = StrokeExpansion.Ribbon()
    var edges: [StrokeBoundary.Edge] = []

    private func trim(active: Bool) {
        let points = active ? 1_024 : 4_096
        let vertices = active ? 4_096 : 16_384
        local.removeAll(keepingCapacity: local.capacity <= points)
        clean.removeAll(keepingCapacity: clean.capacity <= points)
        dashLine.removeAll(keepingCapacity: dashLine.capacity <= points)
        offsets.removeAll(keepingCapacity: offsets.capacity <= points)
        intervals.removeAll(keepingCapacity: intervals.capacity <= points)
        lengths.removeAll(keepingCapacity: lengths.capacity <= points)
        directions.removeAll(keepingCapacity: directions.capacity <= points)
        ribbon.reset(limit: vertices)
        edges.removeAll(keepingCapacity: edges.capacity <= vertices)
    }

    static var retainedBytes: Int {
        guard let scratch = RuneExecutionContext.locals[key] as? StrokeExpansionScratch, !scratch.busy else { return 0 }
        var storage = VisualFootprint()
        storage.buffer(scratch.local)
        storage.buffer(scratch.clean)
        storage.buffer(scratch.dashLine)
        storage.buffer(scratch.offsets)
        storage.buffer(scratch.intervals)
        storage.buffer(scratch.lengths)
        storage.buffer(scratch.directions)
        storage.buffer(scratch.ribbon.right)
        storage.buffer(scratch.ribbon.left)
        storage.buffer(scratch.ribbon.sections)
        storage.buffer(scratch.ribbon.startCap)
        storage.buffer(scratch.ribbon.endCap)
        storage.buffer(scratch.edges)
        return storage.bytes
    }

    static func clear() {
        let locals = RuneExecutionContext.locals
        if let scratch = locals[key] as? StrokeExpansionScratch, !scratch.busy {
            locals.removeObject(forKey: key)
        }
    }

    static func activeTrim() {
        if let scratch = RuneExecutionContext.locals[key] as? StrokeExpansionScratch, !scratch.busy {
            scratch.trim(active: true)
        }
    }

    static func withScratch<Result>(_ body: (StrokeExpansionScratch) -> Result) -> Result {
        let locals = RuneExecutionContext.locals
        let scratch: StrokeExpansionScratch
        if let entry = locals[key] as? StrokeExpansionScratch {
            if entry.busy { return body(StrokeExpansionScratch()) }
            scratch = entry
        } else {
            scratch = StrokeExpansionScratch()
            locals[key] = scratch
        }
        scratch.busy = true
        defer {
            scratch.trim(active: false)
            scratch.busy = false
        }
        return body(scratch)
    }
}
