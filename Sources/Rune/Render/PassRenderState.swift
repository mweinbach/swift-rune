// crates/rune-render/src/pass.rs

/// Cache only the bindings owned by one instance encoder. An encoder split
/// creates fresh state, including when the new target uses the same format.
struct PassRenderState {
    enum VertexUpdate: Equatable { case bind, offset, unchanged }

    private struct VertexSlot {
        var resource: ObjectIdentifier?
        var offset = 0

        mutating func set(_ buffer: ObjectIdentifier, _ next: Int) -> VertexUpdate {
            if resource != buffer {
                resource = buffer
                offset = next
                return .bind
            }
            if offset == next { return .unchanged }
            offset = next
            return .offset
        }
    }

    private var pipeline: ObjectIdentifier?
    private var glyph: ObjectIdentifier?
    private var image: ObjectIdentifier?
    private var vertices = VertexSlot()
    private var stylesOrNodes = VertexSlot()
    private var trackIDs = VertexSlot()
    private var transfer: UInt32?

    mutating func changePipeline(_ id: ObjectIdentifier) -> Bool {
        guard pipeline != id else { return false }
        pipeline = id
        return true
    }

    mutating func changeTransfer(_ value: UInt32) -> Bool {
        guard transfer != value else { return false }
        transfer = value
        return true
    }

    mutating func changeTexture(_ id: ObjectIdentifier, index: Int) -> Bool {
        switch index {
        case 0:
            guard glyph != id else { return false }
            glyph = id
        case 1:
            guard image != id else { return false }
            image = id
        default: break
        }
        return true
    }

    mutating func changeVertex(_ id: ObjectIdentifier, offset: Int, index: Int) -> VertexUpdate {
        switch index {
        case 0: return vertices.set(id, offset)
        case 2: return stylesOrNodes.set(id, offset)
        case 3: return trackIDs.set(id, offset)
        default: return .bind
        }
    }

    mutating func reset() { self = Self() }
}

#if canImport(Metal)
import Metal

extension PassRenderState {
    mutating func bindPipeline(_ state: MTLRenderPipelineState, to encoder: MTLRenderCommandEncoder) {
        if changePipeline(ObjectIdentifier(state)) { encoder.setRenderPipelineState(state) }
    }

    mutating func bindTexture(_ texture: MTLTexture, index: Int, to encoder: MTLRenderCommandEncoder) {
        if changeTexture(ObjectIdentifier(texture), index: index) { encoder.setFragmentTexture(texture, index: index) }
    }

    mutating func bindVertex(_ buffer: MTLBuffer, offset: Int, index: Int, to encoder: MTLRenderCommandEncoder) {
        switch changeVertex(ObjectIdentifier(buffer), offset: offset, index: index) {
        case .bind: encoder.setVertexBuffer(buffer, offset: offset, index: index)
        case .offset: encoder.setVertexBufferOffset(offset, index: index)
        case .unchanged: break
        }
    }
}
#endif
