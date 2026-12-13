/// Texture initialization for a single command buffer. A command recording
/// can be dropped or submitted after a previously recorded one. Only its
/// own later commands may depend on its writes until the queue accepts it.
final class MetalTextureActions<Resource: AnyObject> {
    typealias Cell = LazyTextureInit.Subresource
    typealias Block = LazyTextureInit.SubresourceRange
    /// Keep open texture uses with the recording. Queue admission moves this
    /// list to the submitted serial, while abandoning a recording cancels it.
    let encodedUses = MetalSubmissionKeep()
    private var writes: [(Resource, Block)] = []
    private var reads: [(Resource, Block)] = []
    private var discarded: [(Resource, Cell)] = []

    var isEmpty: Bool { writes.isEmpty && reads.isEmpty && discarded.isEmpty }

    func initialized(_ resource: Resource, _ cell: Cell) -> Bool {
        writes.contains { $0.0 === resource && $0.1.contains(cell) }
    }

    func initialized(_ resource: Resource, in block: Block) -> Bool {
        writes.contains { $0.0 === resource && $0.1.covers(block) }
    }

    func discarded(_ resource: Resource, _ cell: Cell) -> Bool {
        discarded.contains { $0.0 === resource && $0.1 == cell }
    }

    func discarded(_ resource: Resource, in block: Block) -> Bool {
        discarded.contains { $0.0 === resource && block.contains($0.1) }
    }

    func initialize(_ resource: Resource, _ block: Block) {
        guard block.mips != 0 && block.layers != 0 else { return }
        discarded.removeAll { $0.0 === resource && block.contains($0.1) }
        if !initialized(resource, in: block) { writes.append((resource, block)) }
    }

    func discard(_ resource: Resource, _ cell: Cell) {
        for index in writes.indices.reversed() {
            let (texture, range) = writes[index]
            if texture === resource && range.contains(cell) {
                writes.remove(at: index)
                for remainder in range.without(cell) { writes.append((resource, remainder)) }
            }
        }
        if !discarded(resource, cell) { discarded.append((resource, cell)) }
    }

    /// If the first use loads existing data, recheck its initialization at
    /// submission. Never zero over an earlier write in this command buffer.
    private func deferRead(_ resource: Resource, _ range: Block) {
        if reads.contains(where: { $0.0 === resource && $0.1.covers(range) }) { return }
        if !writes.contains(where: { $0.0 === resource }) && !discarded.contains(where: { $0.0 === resource }) {
            reads.append((resource, range))
            return
        }
        range.forEachSubresource { cell in
            guard !initialized(resource, cell), !discarded(resource, cell),
                  !reads.contains(where: { $0.0 === resource && $0.1.contains(cell) }) else { return }
            reads.append((resource, .single(mip: cell.mip, layer: cell.layer)))
        }
    }

    /// A discarded value from the current recording cannot be cleared on the
    /// CPU before submission. Insert its zero into the GPU command stream.
    func read(_ resource: Resource, _ range: Block, clear: (Cell) throws -> Void) rethrows {
        guard !initialized(resource, in: range) else { return }
        for (texture, cell) in discarded where texture === resource && range.contains(cell) {
            try clear(cell)
        }
        deferRead(resource, range)
        initialize(resource, range)
    }

    /// Return whether to promote the load operation to an in-pass clear.
    func prepareAttachment(_ resource: Resource, _ cell: Cell, load: LazyTextureInit.LoadKind,
                           uninitialized: @autoclosure () -> Bool) -> Bool {
        switch load {
        case .clear: return false
        case .load:
            if discarded(resource, cell) { return true }
            if !initialized(resource, cell) {
                deferRead(resource, .single(mip: cell.mip, layer: cell.layer))
            }
            return false
        case .dontCare:
            return discarded(resource, cell) || (!initialized(resource, cell) && uninitialized())
        }
    }

    func forEachResource(_ visit: (Resource) -> Void) {
        for (texture, _) in writes { visit(texture) }
        for (texture, _) in discarded { visit(texture) }
    }

    func submit(
        prepare: (Resource, Block) throws -> Void,
        mark: (Resource, Block) -> Void,
        invalidate: (Resource, Cell) -> Void
    ) rethrows {
        for (texture, block) in reads { try prepare(texture, block) }
        for (texture, block) in writes { mark(texture, block) }
        for (texture, cell) in discarded { invalidate(texture, cell) }
        reads.removeAll()
        writes.removeAll()
        discarded.removeAll()
    }
}

#if canImport(Metal)
@preconcurrency import Metal

typealias MetalSharedActions = MetalTextureActions<MetalTextureResource>

extension MetalTextureResource {
    func clearShared(_ cell: LazyTextureInit.Subresource, on commands: MTLCommandBuffer,
                     with clear: MetalTextureClearEncoder) throws {
        try clear.clear(commands, texture: texture, format: plan.target.format,
                        range: .init(baseMipLevel: cell.mip, mipLevelCount: 1,
                                     baseArrayLayer: cell.layer, arrayLayerCount: 1))
    }

    func initialized(_ range: LazyTextureInit.SubresourceRange, in actions: MetalSharedActions) {
        if plan.shared {
            actions.initialize(self, range)
        } else {
            _ = initialization?.step(.writeFull(range))
        }
    }
}
#endif
