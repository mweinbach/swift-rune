/// Small, inline tables for the frequently used Metal argument slots. Shader
/// layouts can exceed these bounds. Such slots are always rebound.
struct MetalStageSlots {
    private var buffers = SIMD16<UInt>(repeating: 0)
    private var offsets = SIMD16<Int>(repeating: 0)
    private var textures = SIMD8<UInt>(repeating: 0)
    private var samplers = SIMD4<UInt>(repeating: 0)

    mutating func reset() { self = .init() }

    mutating func bindBuffer(_ slot: Int, _ address: UInt, _ offset: Int) -> Bool {
        guard buffers.indices.contains(slot) else { return true }
        if buffers[slot] == address && offsets[slot] == offset { return false }
        buffers[slot] = address
        offsets[slot] = offset
        return true
    }

    mutating func invalidateBuffer(_ slot: Int) {
        guard buffers.indices.contains(slot) else { return }
        buffers[slot] = 0
        offsets[slot] = 0
    }

    mutating func bindTexture(_ slot: Int, _ address: UInt) -> Bool {
        guard textures.indices.contains(slot) else { return true }
        if textures[slot] == address { return false }
        textures[slot] = address
        return true
    }

    mutating func bindSampler(_ slot: Int, _ address: UInt) -> Bool {
        guard samplers.indices.contains(slot) else { return true }
        if samplers[slot] == address { return false }
        samplers[slot] = address
        return true
    }
}

/// Preserve the actual raster state across a bundle reset. A bundle can change
/// cull, winding or fill, and the next pipeline may have to change them back.
struct MetalRasterState: Equatable {
    struct Changes: OptionSet {
        let rawValue: UInt8
        static let cull = Self(rawValue: 1)
        static let winding = Self(rawValue: 2)
        static let fill = Self(rawValue: 4)
        static let depthClip = Self(rawValue: 8)
        static let all: Self = [.cull, .winding, .fill, .depthClip]
    }

    // Metal defaults: no culling, clockwise front faces, solid triangles.
    var cull: UInt = 0
    var winding: UInt = 0
    var fill: UInt = 0
    var clampDepth = false

    mutating func transition(to next: Self) -> Changes {
        var changes = Changes()
        if cull != next.cull { changes.insert(.cull) }
        if winding != next.winding { changes.insert(.winding) }
        if fill != next.fill { changes.insert(.fill) }
        if clampDepth != next.clampDepth { changes.insert(.depthClip) }
        self = next
        return changes
    }

    mutating func resetDepthClip() -> Bool {
        defer { clampDepth = false }
        return clampDepth
    }
}
