// crates/rune/src/runtime/paint/{shift,keep_scan/records}.rs
import RuneMotion

/// Reuse the emitted primitive span, before parent effects and marks are
/// folded in. Rebase from the original command coordinates on every hit.
final class ShapeCommandKeep {
    struct Slot: Hashable {
        let node: NodeId
        let index: Int
    }

    struct Key: Equatable {
        let shape: Shape
        let size: SIMD2<Float>
        let scale: Float
        let factors: Vec2
        let nonScaling: Bool
        let opacity: Float
        let tint: Color?
        let fraction: Float
        let srgb: Bool
    }

    struct Record {
        let key: Key
        let origin: SIMD2<Float>
        let commands: [RenderInstance]
    }

    private var previous: [Slot: Record] = [:]
    private var current: [Slot: Record] = [:]
    private var budget = 0
    private(set) var hits = 0
    private(set) var shifted = 0

    func begin() {
        swap(&previous, &current)
        current.removeAll(keepingCapacity: current.capacity / 4 <= max(16, current.count))
        budget = (1 << 20) / MemoryLayout<RenderInstance>.stride
        hits = 0
        shifted = 0
    }

    var retainedBytes: Int {
        var total = PaintKeep.bytes(previous) + PaintKeep.bytes(current)
        for record in current.values { total += PaintKeep.bytes(record.commands) }
        for (slot, record) in previous where current[slot] == nil { total += PaintKeep.bytes(record.commands) }
        return total
    }

    func trimUnused() {
        previous.removeAll(keepingCapacity: false)
        PaintKeep.shrinkDict(&current, maxCapacity: 32)
    }

    func accepts(_ count: Int) -> Bool { count > 0 && count <= budget }

    func record(_ slot: Slot, _ record: Record) {
        current[slot] = record
        budget -= record.commands.count
    }

    func replay(_ slot: Slot, key: Key, origin: SIMD2<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
                into instances: inout [RenderInstance], marks: inout [UInt32]) -> Bool {
        guard let old = previous[slot], accepts(old.commands.count), old.key == key else { return false }
        let delta = origin - old.origin
        for var command in old.commands {
            command.translateGeometry(dx: delta.x, dy: delta.y)
            command.clip = clip
            command.fade = fade
            instances.append(command)
            marks.append(0)
        }
        record(slot, old)
        hits += 1
        if delta != .zero { shifted += 1 }
        return true
    }

    static func onGrid(_ p: SIMD2<Float>) -> Bool {
        abs(p.x) < 65_536 && abs(p.y) < 65_536 &&
            PixelSnap.quantizePx(p.x) == p.x && PixelSnap.quantizePx(p.y) == p.y
    }

    static func translatable(_ q: RenderInstance) -> Bool {
        let box = q.rect
        guard onGrid(SIMD2(box.x, box.y)), onGrid(SIMD2(box.x + box.z, box.y + box.w)) else { return false }
        switch q.params.y {
        case KIND_SEGMENT, KIND_TRIANGLE:
            return onGrid(SIMD2(q.radii.x, q.radii.y)) && onGrid(SIMD2(q.radii.z, q.radii.w)) &&
                (q.params.y != KIND_TRIANGLE || onGrid(SIMD2(q.uv.x, q.uv.y)))
        case KIND_RECT, KIND_GRADIENT, KIND_RADIAL: return true
        default: return false
        }
    }
}

extension Runtime {
    @inline(never)
    func paintShape(_ shape: Shape, node: NodeId, index: Int, keep: ShapeCommandKeep?,
                    context: ShapePaintContext, instances: inout [RenderInstance], marks: inout [UInt32],
                    allowDiagramOutlines: Bool) -> ShapeEmitFlags {
        let boxed = shape.viewBox != nil
        let box = context.rectPx
        let origin = boxed ? SIMD2(box.x, box.y) : context.snappedOrigin
        guard let keep, context.canSnap, context.shapeStill, context.directTurn == nil,
              context.drawFrac == 1, context.shapeTrim == nil, !shape.fixedArity,
              ShapeCommandKeep.onGrid(origin), keep.accepts(shape.ops.count) else {
            return emitShape(shape, context: context, instances: &instances, marks: &marks,
                             allowDiagramOutlines: allowDiagramOutlines)
        }
        let slot = ShapeCommandKeep.Slot(node: node, index: index)
        let key = ShapeCommandKeep.Key(shape: shape, size: boxed ? SIMD2(box.z, box.w) : .zero,
            scale: context.scale, factors: context.sc, nonScaling: context.nonScalingStrokes,
            opacity: context.localOpacity, tint: context.pressTint.color, fraction: context.pressTint.frac,
            srgb: srgbBlend)
        let first = instances.count
        let markStart = marks.count
        let hit = keep.replay(slot, key: key, origin: origin, clip: context.activeClip, fade: context.activeFade,
                              into: &instances, marks: &marks)
        if hit {
            paintKeepLastKept += 1
            if !verifyPaintKeep { return ShapeEmitFlags() }
        }
        let start = instances.count
        let flags = emitShape(shape, context: context, instances: &instances, marks: &marks,
                              allowDiagramOutlines: allowDiagramOutlines)
        if hit {
            #if DEBUG
            if !instances[first..<start].elementsEqual(instances[start...]) {
                paintKeepMismatch(node, "translated shape")
            }
            #endif
            instances.removeSubrange(first..<start)
            marks.removeSubrange(markStart..<(markStart + start - first))
        } else if !flags.usedOutlines && !flags.unshiftable && !flags.unquantizedTri &&
            keep.accepts(instances.count - first) && instances[first...].allSatisfy(ShapeCommandKeep.translatable) {
            paintKeepLastMisses += 1
            keep.record(slot, .init(key: key, origin: origin, commands: Array(instances[first...])))
        }
        return flags
    }
}
