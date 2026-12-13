#if canImport(Metal)
@preconcurrency import Metal

/// A command may be held by an embedding compositor or submitted later.
/// Each recording therefore owns a distinct pair of mapped buffers until
/// its command completes. When all lanes are occupied the encoder falls
/// back to immediate Metal bytes without waiting or overwriting a reader.
final class MetalLayerSlabs {
    private var lanes: [MetalLayerDescriptorFrame] = []
    private var retiredWrites: UInt64 = 0
    private var retiredSkips: UInt64 = 0
    private weak var recent: MetalLayerDescriptorFrame?

    var writes: UInt64 { lanes.reduce(retiredWrites) { $0 &+ $1.commit.writes } }
    var skips: UInt64 { lanes.reduce(retiredSkips) { $0 &+ $1.commit.skips } }
    var laneCount: Int { lanes.count }

    func begin(device: MTLDevice, command: MTLCommandBuffer, dispositions: [LayerDisposition],
               tiles: Int, context: LayerDescriptorContext) -> MetalLayerDescriptorFrame? {
        guard !context.deviceLost, !dispositions.isEmpty || tiles > 0 else {
            recent = nil
            return nil
        }
        let lane: MetalLayerDescriptorFrame
        if let available = lanes.first(where: { $0.available }) {
            lane = available
        } else {
            guard lanes.count < 3 else { return nil }
            lane = MetalLayerDescriptorFrame()
            lanes.append(lane)
        }
        guard lane.prepare(device: device, command: command, dispositions: dispositions,
                           tiles: tiles, context: context) else {
            recent = nil
            return nil
        }
        recent = lane
        return lane
    }

    func trim(all: Bool) {
        for index in lanes.indices.reversed() {
            let lane = lanes[index]
            if all || (lane !== recent && lane.available) {
                retiredWrites &+= lane.commit.writes
                retiredSkips &+= lane.commit.skips
                lanes.remove(at: index)
            } else if lane.available {
                lane.trim()
            }
        }
    }

    func collect(into usage: inout GpuResourceUsage) {
        for lane in lanes {
            if let buffer = lane.projection { usage[.uniformBuffers].add(bytes: UInt64(buffer.length)) }
            if let buffer = lane.quad { usage[.instanceBuffers].add(bytes: UInt64(buffer.length)) }
            if let buffer = lane.effects { usage[.uniformBuffers].add(bytes: UInt64(buffer.length)) }
        }
    }
}

private struct MetalLayerFilterBlock: BitwiseCopyable {
    var a, b, c, d, e, f, g, h, i, j: SIMD4<Float>
    static let empty = Self(a: .zero, b: .zero, c: .zero, d: .zero, e: .zero,
                            f: .zero, g: .zero, h: .zero, i: .zero, j: .zero)
}

private struct MetalLayerEffectSlot {
    var projection: LayerDescriptorSlot<ProjectedLayerUniforms>
    var filters = LayerDescriptorSlot(empty: MetalLayerFilterBlock.empty)
}

final class MetalLayerDescriptorFrame {
    fileprivate let commit = LayerDescriptorCommit()
    private let slabs = LayerSlabs(emptyProjection: RenderGlobals(), alignment: 256)
    private var slots: [LayerSlabSlot] = []
    private var scopeIDs: [Int] = []
    private var tileCursor = 0
    private var written: [UInt8] = []
    private weak var reader: MTLCommandBuffer?
    private var context = LayerDescriptorContext()
    private var effectSlots: [Int: MetalLayerEffectSlot] = [:]
    fileprivate private(set) var projection: MTLBuffer?
    fileprivate private(set) var quad: MTLBuffer?
    fileprivate private(set) var effects: MTLBuffer?

    fileprivate var available: Bool {
        guard let reader else { return true }
        return reader.status == .completed || reader.status == .error
    }

    private func dropStorage() {
        projection = nil
        quad = nil
        effects = nil
        effectSlots = [:]
    }

    fileprivate func trim() {
        if slabs.shrinkScratch() { dropStorage() }
        if !written.contains(where: { $0 & 4 != 0 }) {
            effects = nil
            effectSlots = [:]
        }
        if scopeIDs.capacity > max(64, scopeIDs.count * 4) { scopeIDs = scopeIDs.map { $0 } }
        if slots.capacity > max(64, slots.count * 4) { slots = slots.map { $0 } }
        if written.capacity > max(64, written.count * 4) { written = written.map { $0 } }
    }

    fileprivate func prepare(device: MTLDevice, command: MTLCommandBuffer, dispositions: [LayerDisposition],
                             tiles: Int, context: LayerDescriptorContext) -> Bool {
        // Slot zero carries root globals for all child composites.
        var count = 1
        scopeIDs.removeAll(keepingCapacity: true)
        for disposition in dispositions {
            switch disposition {
            case .skip, .inline: scopeIDs.append(-1)
            case .render, .cached:
                scopeIDs.append(count)
                count += 1
            }
        }
        tileCursor = count
        count += tiles
        guard count > 1, count <= Int(LayerSlabLayout.maximumCapacity) else { return false }
        let needed = Int(LayerSlabLayout.nextCapacity(UInt32(count)))
        guard needed <= device.maxBufferLength / slabs.projectionStride else { return false }
        if reader?.status == .error {
            slabs.invalidate()
            effectSlots = [:]
        }
        if slots.count > count { slots.removeLast(slots.count - count) }
        while slots.count < count {
            guard let slot = slabs.allocate() else { return false }
            slots.append(slot)
        }
        let sizes = slabs.bufferBytes
        if projection?.length != sizes.projection || quad?.length != sizes.quad {
            dropStorage()
            guard let uniforms = device.makeBuffer(length: sizes.projection, options: .storageModeShared),
                  let vertices = device.makeBuffer(length: sizes.quad, options: .storageModeShared) else { return false }
            uniforms.label = "rune.layer.projection-slab"
            vertices.label = "rune.layer.quad-slab"
            projection = uniforms
            quad = vertices
        }
        self.context = context
        written.removeAll(keepingCapacity: true)
        written.append(contentsOf: repeatElement(0, count: count))
        reader = command
        return true
    }

    func id(for scope: Int?) -> Int? {
        guard let scope, scopeIDs.indices.contains(scope), scopeIDs[scope] >= 0 else { return nil }
        return slots[scopeIDs[scope]].index
    }

    func nextTile() -> Int? {
        guard slots.indices.contains(tileCursor) else { return nil }
        defer { tileCursor += 1 }
        return slots[tileCursor].index
    }

    /// Within a single recording the same scope may start multiple Metal
    /// render encoders. Only stage its bytes once, even before submission.
    func bindGlobals(_ globals: RenderGlobals, id: Int?, encoder: MTLRenderCommandEncoder) -> Bool {
        guard let id, written.indices.contains(id), let projection else { return false }
        if written[id] & 1 == 0 {
            slabs.writeProjection(globals, at: id, context: context, commit: commit)
            written[id] |= 1
        } else if !slabs.matchesProjection(globals, at: id) {
            return false
        }
        let offset = id * slabs.projectionStride
        encoder.setVertexBuffer(projection, offset: offset, index: 1)
        encoder.setFragmentBuffer(projection, offset: offset, index: 1)
        return true
    }

    func bindQuad(_ value: RenderInstance, id: Int?, encoder: MTLRenderCommandEncoder) -> Int? {
        guard let id, written.indices.contains(id), written[id] & 2 == 0, let quad else { return nil }
        slabs.writeQuad(value, at: id, context: context, commit: commit)
        written[id] |= 2
        // Constant-buffer offsets on some Macs require 256-byte alignment.
        // Bind at zero and select the packed 128-byte quad by instance ID.
        encoder.setVertexBuffer(quad, offset: 0, index: 0)
        return id
    }

    /// Projective transforms and filter records each occupy one aligned
    /// constant slot. Ordinary opacity layers keep this third buffer lazy.
    func bindEffects(_ uniforms: ProjectedLayerUniforms, id: Int?, data: [SIMD4<Float>]?,
                     device: MTLDevice, encoder: MTLRenderCommandEncoder) -> Bool {
        guard let id, written.indices.contains(id), written[id] & 4 == 0,
              data == nil || data?.count == 10 else { return false }
        if effects == nil {
            guard slabs.capacity <= device.maxBufferLength / 512 else { return false }
            effects = device.makeBuffer(length: slabs.capacity * 512, options: .storageModeShared)
            effects?.label = "rune.layer.effects-slab"
        }
        guard let effects else { return false }
        let filters = data?.withUnsafeBytes { $0.loadUnaligned(as: MetalLayerFilterBlock.self) } ?? .empty
        let offset = id * 512
        var pair = effectSlots[id] ?? MetalLayerEffectSlot(projection: LayerDescriptorSlot(empty: uniforms))
        let left = pair.projection.needsUpload(uniforms, context: context, commit: commit)
        let right = pair.filters.needsUpload(filters, context: context, commit: commit)
        commit.note(wrote: left)
        commit.note(wrote: right)
        if left { effects.contents().storeBytes(of: uniforms, toByteOffset: offset, as: ProjectedLayerUniforms.self) }
        if right { effects.contents().storeBytes(of: filters, toByteOffset: offset + 256, as: MetalLayerFilterBlock.self) }
        effectSlots[id] = pair
        written[id] |= 4
        encoder.setVertexBuffer(effects, offset: offset, index: 0)
        encoder.setFragmentBuffer(effects, offset: offset, index: 0)
        encoder.setVertexBuffer(effects, offset: offset + 256, index: 2)
        encoder.setFragmentBuffer(effects, offset: offset + 256, index: 2)
        return true
    }

    func finish(command: MTLCommandBuffer, valid: Bool) {
        guard let projection, let quad else { return }
        slabs.flush(context: context, commit: commit) { plane, offset, bytes in
            guard let source = bytes.baseAddress else { return }
            let destination = plane == .projection ? projection : quad
            destination.contents().advanced(by: offset).copyMemory(from: source, byteCount: bytes.count)
        }
        let batch = commit.takePending()
        if !valid {
            slabs.invalidate()
            effectSlots = [:]
        }
        // Retain our mapped storage even for a client command buffer made
        // with unretained references. Dropping a command abandons its batch.
        command.addCompletedHandler { [effects] completed in
            withExtendedLifetime((projection, quad, effects)) {
                if valid && completed.status == .completed { batch?.complete() }
            }
        }
    }
}
#endif
