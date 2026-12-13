/// A crop may start in the middle of an allocation. UVs use texel origin and
/// extent, while the optional source clamp bounds store four absolute edges.
struct ImageShelfRemap {
    private let pages: [Int: [RelocatedSlot]]

    init(_ moves: [RelocatedSlot]) {
        pages = Dictionary(grouping: moves, by: \.page)
    }

    private func delta(_ draw: RenderInstance) -> SIMD2<Float>? {
        guard draw.params.y == KIND_IMAGE, let page = Int(exactly: draw.params.x), page >= 0,
              let moves = pages[page], draw.uv.x.isFinite, draw.uv.y.isFinite,
              draw.uv.z > 0, draw.uv.w > 0 else { return nil }
        for move in moves {
            let old = SIMD4<Float>(move.old)
            if draw.uv.x >= old.x && draw.uv.x < old.x + old.z &&
                draw.uv.y >= old.y && draw.uv.y < old.y + old.w {
                return SIMD2(Float(move.new.x) - old.x, Float(move.new.y) - old.y)
            }
        }
        return nil
    }

    func needsRemap(_ draws: [RenderInstance]) -> Bool {
        draws.contains { delta($0) != nil }
    }

    @discardableResult
    func remap(_ draws: inout [RenderInstance]) -> Bool {
        var changed = false
        for index in draws.indices {
            guard let shift = delta(draws[index]) else { continue }
            draws[index].uv.x += shift.x
            draws[index].uv.y += shift.y
            // Wrapped image tiles keep the screen-space sampling rectangle.
            if draws[index].params.w < Float(IMAGE_WRAP_EXTEND) && draws[index].border != .zero {
                draws[index].border += SIMD4(shift.x, shift.y, shift.x, shift.y)
            }
            changed = true
        }
        return changed
    }
}

extension Runtime {
    /// Hosts can recompose a retained subtree on wake before the next paint.
    /// Remap the owned streams and leave all previously published frame values
    /// paired with their original immutable image snapshots.
    func trimImageShelves(atRest: Bool) {
        let previous = imagePacker.revision
        let moves: [RelocatedSlot]
        if atRest {
            moves = imagePacker.restWithMoves()
        } else {
            imagePacker.trimUnused()
            moves = []
        }
        guard previous != imagePacker.revision else { return }
        idlePaint.invalidate()
        if !moves.isEmpty {
            let change = ImageShelfRemap(moves)
            if var current = retainedFrame.take() {
                change.remap(&current.instances)
                retainedFrame = current
            }
            presentBridge?.remapSavedInstances(needsRemap: change.needsRemap, remap: change.remap)
            cyclePaint.bumpPaint()
            paintCommands = nil
            uploadPrefixTracker.invalidate()
        }
        if var frame = retainedFrame.take() {
            frame.images = imagePacker.atlas
            frame.imagePages = []
            frame.imageRevision = imagePacker.revision
            imagePacker.publish(into: &frame)
            retainedFrame = frame
        }
    }
}
