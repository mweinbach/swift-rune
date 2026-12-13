import Foundation

/// A resting browser keeps the last full GPU paint. Its cycle updates carry just a
/// stable slot number, four premultiplied channels and the opacity for that slot.
enum WebCyclePacket {
    static let magic: UInt32 = 0x31435352 // RSC1
    static func size(slotCount: Int) -> Int { 24 + slotCount * 24 }

    static func markFullPaint(_ buffer: UnsafeMutableRawPointer, byteCount: Int, serial: UInt64, opacityOnly: Bool = true) {
        let header = buffer.assumingMemoryBound(to: UInt32.self)
        header[3] |= opacityOnly ? 64 : 64 | 16384
        // The final atlas or surface payload may have an odd byte count.
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: serial).littleEndian) { source in
            (buffer + byteCount).copyMemory(from: source.baseAddress!, byteCount: 4)
        }
    }

    static func write(scene: RenderFrame, paint: CyclePaint, to buffer: UnsafeMutableRawPointer) {
        let words = buffer.assumingMemoryBound(to: UInt32.self)
        words[0] = magic
        words[1] = UInt32(scene.width)
        words[2] = UInt32(scene.height)
        words[3] = UInt32(truncatingIfNeeded: paint.serial)
        words[4] = UInt32(scene.instances.count)
        words[5] = UInt32(paint.slots.count)
        var offset = 6
        for slot in paint.slots {
            let q = scene.instances[slot.index]
            words[offset] = UInt32(slot.index)
            words[offset + 1] = q.fill.x.bitPattern
            words[offset + 2] = q.fill.y.bitPattern
            words[offset + 3] = q.fill.z.bitPattern
            words[offset + 4] = q.fill.w.bitPattern
            words[offset + 5] = q.params.w.bitPattern
            offset += 6
        }
    }
}

/// RSC2 carries complete changed instances for rotation, sliding, caret and
/// command animations. Its predecessor only carried the RGBA and alpha lanes.
/// One base is kept per canvas, including the exact preceding stream identity.
struct WebLoopPacket {
    static let magic: UInt32 = 0x32435352
    static let headerBytes = 40
    static let stride = 132

    struct Base {
        var serial: UInt64
        var generation: UInt64
        var count: Int
        var width: Int
        var height: Int
        var clear: SIMD4<Float>
        var glyphGeneration: UInt64
        var imageRevision: UInt64
        var glyphPages: [UInt64]
        var rawGlyphPages: [UInt64]
        var imagePages: [UInt64]
        var atlasSizes: SIMD4<Int>
        var imageAtlasID: UInt64?
        var outlines: WebOutlinePacket.Resident?
        var fadeStops: SIMD2<Float>
        var srgb: Bool

        init?(scene: borrowing RenderFrame, serial: UInt64) {
            guard let stream = scene.instanceStream, scene.surfaces.isEmpty,
                  scene.materials.isEmpty, scene.filters.isEmpty, scene.elementShaders.isEmpty,
                  scene.elidedLayers.isEmpty, !scene.instances.isEmpty else { return nil }
            self.serial = serial
            generation = stream.generation
            count = scene.instances.count
            width = scene.width
            height = scene.height
            clear = scene.clearColor
            glyphGeneration = scene.glyphGeneration
            imageRevision = scene.imageRevision
            glyphPages = scene.glyphPageRevisions
            rawGlyphPages = scene.rawGlyphPageRevisions
            imagePages = scene.imagePageRevisions
            imageAtlasID = scene.imageAtlasID
            atlasSizes = SIMD4(scene.baseGlyphAtlas.width, scene.webGlyphHeight, scene.images.width, scene.images.height)
            outlines = scene.outlines.map(WebOutlinePacket.Resident.init)
            fadeStops = scene.fadeStops
            srgb = scene.srgbBlend
        }
    }

    let base: Base
    let indices: [UInt32]
    let byteCount: Int
    let opacityOnly: Bool

    init?(scene: borrowing RenderFrame, previous: Base?, next: Base?,
          paint: CyclePaint, simple: Bool, extended: Bool) {
        guard let previous, let next, let stream = scene.instanceStream,
              stream.patchBase == previous.generation,
              previous.serial == next.serial, previous.count == next.count,
              previous.width == next.width, previous.height == next.height,
              previous.glyphGeneration == next.glyphGeneration,
              previous.imageRevision == next.imageRevision,
              previous.glyphPages == next.glyphPages, previous.rawGlyphPages == next.rawGlyphPages,
              previous.imagePages == next.imagePages, previous.imageAtlasID == next.imageAtlasID,
              previous.atlasSizes == next.atlasSizes, previous.outlines == next.outlines,
              previous.fadeStops == next.fadeStops, previous.srgb == next.srgb else { return nil }
        base = next
        indices = stream.patched
        opacityOnly = simple && previous.clear == next.clear && !paint.slots.isEmpty &&
            paint.slots.count == indices.count && zip(paint.slots, indices).allSatisfy {
                UInt32(exactly: $0.index) == $1 && $0.index < scene.instances.count && scene.instances[$0.index].params.y == KIND_RECT
            }
        if opacityOnly {
            byteCount = WebCyclePacket.size(slotCount: indices.count)
        } else {
            // A dense patch costs more than publishing a new full paint. Effect
            // marks are encoded separately by WebScenePacket and must use it.
            let length = Int64(Self.headerBytes) + Int64(indices.count) * Int64(Self.stride)
            guard extended, length < Int64(next.count) * 128 + 56, let bytes = Int(exactly: length),
                  MemoryLayout<RenderInstance>.stride == 128 else { return nil }
            var last = -1
            for index in indices {
                guard let position = Int(exactly: index), position < next.count, position > last,
                      scene.instances[position].params.y != KIND_EFFECT else { return nil }
                last = position
            }
            byteCount = bytes
        }
    }

    func write(scene: borrowing RenderFrame, paint: CyclePaint, to buffer: UnsafeMutableRawPointer) {
        if opacityOnly {
            WebCyclePacket.write(scene: scene, paint: paint, to: buffer)
            return
        }
        let words = buffer.assumingMemoryBound(to: UInt32.self)
        words[0] = Self.magic
        words[1] = UInt32(base.width)
        words[2] = UInt32(base.height)
        words[3] = UInt32(truncatingIfNeeded: base.serial)
        words[4] = UInt32(base.count)
        words[5] = UInt32(indices.count)
        for lane in 0..<4 { words[6 + lane] = base.clear[lane].bitPattern }
        scene.instances.withUnsafeBytes { source in
            var cursor = buffer + Self.headerBytes
            for index in indices {
                cursor.storeBytes(of: index, as: UInt32.self)
                (cursor + 4).copyMemory(from: source.baseAddress! + Int(index) * 128, byteCount: 128)
                cursor = cursor.advanced(by: Self.stride)
            }
        }
    }
}
