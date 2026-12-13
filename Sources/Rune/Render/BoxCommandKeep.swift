// crates/rune/src/runtime/paint/{keep,keep_rebuilt,shift,reclip}.rs
import RuneMotion

/// Capture a box's own commands before enclosing layers fold, clip or
/// recolor them. Geometry, hit testing, marks and the layer stack are
/// rebuilt for this frame, even when the commands survive a reparent.
final class BoxCommandKeep {
    struct Sample: Equatable {
        var size: SIMD2<Float>
        var radii: SIMD4<Float>
        var scale: Float
        var stretch: Vec2
        var opacity: Float
        var background: Color
        var border: Color
        var softness: Float
        var srgb: Bool
        var shadows: [Shadow]
        var screenStroke: Bool
    }

    /// A banded shadow can expand to a different number of commands when
    /// its caster scrolls through a clip edge. All bands share the original
    /// command except for uv. Retain the span relative to this box.
    struct ShadowSpan {
        let range: Range<Int>
        let caster: SIMD4<Float>
    }

    struct Record {
        var sample: Sample
        var origin: SIMD2<Float>
        var commands: Range<Int>
        var bands: [ShadowSpan]
    }

    /// An empty span needs its own validity proof. Scrolling can expose a
    /// previously clipped row without changing its material or committing.
    struct RasterCull: Equatable {
        let isBox: Bool
        let band: SIMD2<Float>
        let scale: Float
        let limits: SIMD2<Float>
        let padding: Float

        // Test the new geometry, preserving the original order of floating
        // point operations at the two boundaries of a padded text run.
        func excludes(_ rect: MotionRect) -> Bool {
            rect.bottom * scale + max(0, padding) < limits.x ||
                rect.top * scale + min(0, padding) > limits.y
        }
    }

    enum Culled: Equatable {
        case leaf(RasterCull)
        case label(bounds: MotionRect, span: SIMD2<Float>, scale: Float, edges: SIMD4<Float>)
        case background(bounds: SIMD4<Float>, clip: SIMD4<Float>, width: Int, height: Int)
    }

    private struct Buffer {
        var commit = -1
        var records: [NodeId: Record] = [:]
        var commands: [RenderInstance] = []
        var clipped: [NodeId: Culled] = [:]

        mutating func clear() {
            clipped.removeAll(keepingCapacity: clipped.capacity / 4 <= max(32, clipped.count))
            commands.removeAll(keepingCapacity: commands.capacity / 4 <= max(64, commands.count))
            records.removeAll(keepingCapacity: records.capacity / 4 <= max(32, records.count))
        }
    }

    private var last = Buffer()
    private var current = Buffer()
    private(set) var shifted = 0
    private(set) var reclipped = 0

    var retainedBytes: Int {
        PaintKeep.bytes(last.clipped) + PaintKeep.bytes(current.clipped) +
            PaintKeep.bytes(last.records) + PaintKeep.bytes(current.records) +
            PaintKeep.bytes(last.commands) + PaintKeep.bytes(current.commands)
    }

    func trimUnused() {
        PaintKeep.shrinkDict(&current.clipped, maxCapacity: 32)
        PaintKeep.trimSpare(&last.clipped, live: current.clipped.count, floor: 32, idle: false)
        PaintKeep.trimLive(&current.commands)
        PaintKeep.shrinkDict(&current.records, maxCapacity: 32)
        PaintKeep.trimSpare(&last.commands, live: current.commands.count, idle: false)
        PaintKeep.trimSpare(&last.records, live: current.records.count, floor: 32, idle: false)
    }

    func begin(commit: Int) {
        swap(&last, &current)
        current.clear()
        current.commit = commit
        shifted = 0
        reclipped = 0
    }

    /// Restrict empty spans to this tree. A fresh commit can give the same
    /// ID new ink, an editor, a frame surface, or a larger paint outset.
    func keptEmpty(_ id: NodeId, _ proof: Culled) -> Bool {
        guard last.commit == current.commit, let prior = last.clipped[id] else { return false }
        if prior == proof { return true }
        // Both passes independently rejected this container against the
        // viewport before looking up its decoration commands. Their empty
        // spans can move with the scroll offset under the same clip.
        guard case let .background(previous, oldClip, w, h) = prior,
              case let .background(current, clip, width, height) = proof,
              oldClip == clip, w == width, h == height else { return false }
        let shift = current - previous
        return shift.x == shift.z && shift.y == shift.w
    }

    func keptLeaf(_ id: NodeId, bounds: MotionRect, band: SIMD2<Float>, scale: Float) -> RasterCull? {
        guard last.commit == current.commit,
              case let .leaf(old) = last.clipped[id],
              old.band == band, old.scale == scale, old.excludes(bounds) else { return nil }
        return old
    }

    func keptLabel(_ id: NodeId, bounds: MotionRect, span: SIMD2<Float>, scale: Float) -> SIMD4<Float>? {
        guard last.commit == current.commit,
              case let .label(rect, band, pixelScale, edges) = last.clipped[id],
              rect == bounds, band == span, pixelScale == scale else { return nil }
        return edges
    }

    func recordEmpty(_ id: NodeId, _ proof: Culled) {
        if current.clipped.count < 4096 { current.clipped[id] = proof }
    }

    /// A damage comparison covers exactly one commit. When several commits
    /// run before paint, the immediately preceding tree is no longer ours.
    func match(_ id: NodeId, sample: Sample, damage: CommitDamage, at origin: SIMD2<Float>,
               snap: PixelSnap.Inherit? = nil, glides: PixelSnap.Glides? = nil) -> Record? {
        guard last.commit == current.commit || (last.commit &+ 1 == current.commit && damage != .repainted),
              let old = last.records[id], old.sample == sample else { return nil }
        let delta = origin - old.origin
        if delta != .zero {
            // Translate between snapped origins. Shadows can be offset
            // from either origin on PixelSnap.quantizePx's 1/64 px grid
            // (a two-point shadow at 125% is 2.5 px). Within this range
            // both endpoints and their integral translation are exact.
            if !exactGrid(old.origin, units: 1) || !exactGrid(origin, units: 1) {
                // A contained pane can have a fractional on-grid origin even
                // when the complete pane moves by an integer pixel. The Swift
                // walk already computed the new box and clip, so compare the
                // actual two device-space endpoints before replaying commands.
                guard let snap, sample.shadows.isEmpty, delta.y == 0,
                      delta.x.rounded(.towardZero) == delta.x, snap.selfDelta == .zero,
                      !snap.rigidGliding.x, snap.rigidCorr.x == 0, !snap.off,
                      snap.contain.x != 0 || snap.selfOrigin.x != 0 || snap.layer != 0,
                      snap.layer == 0 || glides?.layerHorizontalShiftOK(snap.layer, pixels: delta.x) == true,
                      exactGrid(old.origin, units: 64), exactGrid(origin, units: 64),
                      PaintContainShift.preservesPhase(from: old.origin.x, to: origin.x,
                                                       pixels: delta.x, scale: 1) else { return nil }
                let rigid = snap.rigid.x * sample.scale
                guard PaintContainShift.preservesPhase(from: rigid - delta.x, to: rigid,
                                                        pixels: delta.x, scale: 1) else { return nil }
            }
            for command in last.commands[old.commands] {
                let point = SIMD2(command.rect.x, command.rect.y)
                guard exactGrid(point, units: 64), exactGrid(point + delta, units: 64) else { return nil }
            }
            shifted += 1
        }
        return old
    }

    private func exactGrid(_ p: SIMD2<Float>, units: Float) -> Bool {
        guard abs(p.x) < 131_072, abs(p.y) < 131_072 else { return false }
        let scaled = p * units
        return scaled.x.rounded() == scaled.x && scaled.y.rounded() == scaled.y
    }

    /// Ring UVs, slants and gradients are local to the box. Shadow holes
    /// also depend on the fully covered pixels of the current clip.
    func replay(_ record: Record, at origin: SIMD2<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
                into instances: inout [RenderInstance], marks: inout [UInt32], bands: inout [ShadowSpan]) {
        let delta = origin - record.origin
        let previousClip = last.commands[record.commands.lowerBound].clip
        if previousClip != clip { reclipped += 1 }
        let start = instances.count
        let resplit = !record.bands.isEmpty && (delta != .zero || previousClip != clip)
        if !resplit { bands = record.bands }
        var next = 0
        var offset = 0
        while offset < record.commands.count {
            var command = last.commands[record.commands.lowerBound + offset]
            if delta != .zero { command.translateGeometry(dx: delta.x, dy: delta.y) }
            command.clip = clip
            command.fade = fade
            if resplit, next < record.bands.count, record.bands[next].range.lowerBound == offset {
                let span = record.bands[next]
                let first = instances.count - start
                command.uv = .zero
                PaintBands.pushShadowRel(into: &instances, marks: &marks, inst: command,
                                         casterRel: span.caster, radii: record.sample.radii)
                bands.append(ShadowSpan(range: first..<(instances.count - start), caster: span.caster))
                offset = span.range.upperBound
                next += 1
            } else {
                instances.append(command)
                marks.append(0)
                offset += 1
            }
        }
    }

    func record(_ id: NodeId, sample: Sample, at origin: SIMD2<Float>, clip: SIMD4<Float>,
                fade: SIMD4<UInt32>, commands: ArraySlice<RenderInstance>, bands: [ShadowSpan]) {
        // Bound the additional double-buffered storage, including during
        // scroll through long virtual lists. Never keep layers or atlas UVs.
        guard !commands.isEmpty, commands.count + current.commands.count <= 8192,
              current.records.count < 4096,
              !bands.contains(where: { $0.range.isEmpty }),
              commands.allSatisfy({ q in
                  q.clip == clip && q.fade == fade &&
                  (q.params.y == KIND_RECT || q.params.y == KIND_DASHED ||
                   q.params.y == KIND_SHADOW || q.params.y == KIND_INSET || q.params.y == KIND_GRADIENT ||
                   q.params.y == KIND_RADIAL)
              }) else { return }
        let start = current.commands.count
        current.commands.append(contentsOf: commands)
        current.records[id] = Record(sample: sample, origin: origin, commands: start..<current.commands.count,
                                     bands: bands)
    }
}
