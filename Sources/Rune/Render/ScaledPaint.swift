import RuneMotion
import RuneRef

/// Inspect the authored effects in painter order. A zero mark is valid for
/// El.effect() and a separate Swift marks table can override a packed mark.
public func effectSlotsIn(_ instances: [RenderInstance], marks: [UInt32] = []) -> [EffectSlot] {
    var slots: [EffectSlot] = []
    for (index, instance) in instances.enumerated() {
        guard let packed = instance.effectMarkValue() else { continue }
        let mark = marks.indices.contains(index) && marks[index] != 0 ? marks[index] : packed
        slots.append(EffectSlot(index: UInt32(clamping: index), mark: mark, instance: instance))
    }
    return slots
}

/// A window or subtree repainted in its own device-pixel coordinate system.
/// Keeping the frame together also keeps all textures and glyph page leases
/// alive until the caller finishes encoding.
public struct ScaledPaint: Sendable {
    public var frame: RenderFrame
    public var scale: Float
    public var grayscaleText: Bool

    /// Extra device pixels sampled by backdrop filters outside a crop.
    /// The order is left, top, right, bottom. The published size excludes them.
    public var backdropPad: SIMD4<UInt32>

    public init(frame: RenderFrame, scale: Float, grayscaleText: Bool = true,
                backdropPad: SIMD4<UInt32> = .zero) {
        self.frame = frame
        self.scale = scale
        self.grayscaleText = grayscaleText
        self.backdropPad = backdropPad
    }

    public var size: (width: UInt32, height: UInt32) {
        (UInt32(clamping: frame.width), UInt32(clamping: frame.height))
    }
    public var instances: [RenderInstance] { frame.instances }
    public var marks: [UInt32] { frame.marks }
    public var surfaces: [SurfaceDraw] { frame.surfaces }
    public var srgbBlend: Bool { frame.srgbBlend }
    public var fadeStops: SIMD2<Float> { frame.fadeStops }
    public var elementShaders: [ElementShaderDraw] { frame.elementShaders }
    public var layerMasks: [LayerMaskDraw] { frame.filters.layerMasks }
    public var layerMotionBlurs: [LayerMotionBlurDraw] { frame.filters.layerMotionBlurs }
    public var layerDropShadows: [LayerDropShadowDraw] { frame.filters.layerDropShadows }
    public var layerScrollFadeBlurs: [LayerScrollFadeBlurDraw] { frame.filters.layerScrollFadeBlurs }
    public var backdropFilters: [BackdropFilterDraw] { frame.filters.backdropFilters }

    public func instanceRange() -> Range<UInt32> { 0..<UInt32(clamping: frame.instances.count) }

    /// A sliced draw or a user effect must keep its original target space.
    /// Reject arithmetic overflow and unsupported attachment dimensions before
    /// converting untrusted device sizes to platform-sized integers.
    func shiftedForPad(maxDimension: UInt32, range: Range<UInt32>? = nil) -> Self? {
        let pad = backdropPad
        guard pad != .zero, frame.width > 0, frame.height > 0,
              range == nil || range == instanceRange(),
              !instances.contains(where: { $0.params.y == KIND_EFFECT }) else { return nil }
        let width = UInt64(frame.width) + UInt64(pad.x) + UInt64(pad.z)
        let height = UInt64(frame.height) + UInt64(pad.y) + UInt64(pad.w)
        guard width <= maxDimension, height <= maxDimension,
              let w = Int(exactly: width), let h = Int(exactly: height) else { return nil }

        var out = self
        out.backdropPad = .zero
        out.frame.width = w
        out.frame.height = h
        return out.translated(dx: Float(pad.x), dy: Float(pad.y))
    }

    /// Move the command stream and every associated draw together, including
    /// packed layer hashes consumed by the renderer's reuse checks.
    func translated(dx: Float, dy: Float) -> Self {
        guard dx != 0 || dy != 0 else { return self }
        var out = self
        var draws = frame.instances
        for i in draws.indices { draws[i].translate(dx: dx, dy: dy) }
        func shiftClip(_ clip: inout SIMD4<Float>) {
            for j in 0..<4 where clip[j].isFinite {
                clip[j] += j.isMultiple(of: 2) ? dx : dy
            }
        }
        for i in out.frame.surfaces.indices {
            out.frame.surfaces[i].rect.x += dx
            out.frame.surfaces[i].rect.y += dy
            out.frame.surfaces[i].fadeOrigin += SIMD2(dx, dy)
            shiftClip(&out.frame.surfaces[i].clip)
        }
        for i in out.frame.materials.indices {
            out.frame.materials[i].rect = frame.materials[i].rect.offsetBy(Vec2(dx, dy))
            #if os(Linux)
            if var clip = frame.materials[i].waylandBlurClip {
                shiftClip(&clip)
                out.frame.materials[i].waylandBlurClip = clip
            }
            #endif
        }
        func stamp(_ slot: UInt32, _ state: UInt64) {
            if let i = Int(exactly: slot), draws.indices.contains(i) { draws[i].uv = packU64ToFloat4(state) }
        }
        for i in out.frame.elementShaders.indices {
            out.frame.elementShaders[i].translate(dx: dx, dy: dy)
            let d = out.frame.elementShaders[i]
            stamp(d.layerInstance, d.stateHash)
        }
        for i in out.frame.filters.layerMasks.indices {
            out.frame.filters.layerMasks[i].translate(dx: dx, dy: dy)
            let d = out.frame.filters.layerMasks[i]
            stamp(d.layerInstance, d.stateHash)
        }
        for i in out.frame.filters.layerDropShadows.indices {
            out.frame.filters.layerDropShadows[i].translate(dx: dx, dy: dy)
            let d = out.frame.filters.layerDropShadows[i]
            stamp(d.layerInstance, d.stateHash)
        }
        for i in out.frame.filters.layerMotionBlurs.indices {
            out.frame.filters.layerMotionBlurs[i].translate(dx: dx, dy: dy)
            let d = out.frame.filters.layerMotionBlurs[i]
            stamp(d.layerInstance, d.stateHash)
        }
        for i in out.frame.filters.layerScrollFadeBlurs.indices {
            out.frame.filters.layerScrollFadeBlurs[i].translate(dx: dx, dy: dy)
            let d = out.frame.filters.layerScrollFadeBlurs[i]
            stamp(d.layerInstance, d.stateHash)
        }
        out.frame.instances = draws
        out.frame.knownGlyphMaskUse = frame.knownGlyphMaskUse
        out.frame.baseGlyphUsedRows = frame.baseGlyphUsedRows
        out.frame.glyphPageRows = frame.glyphPageRows
        return out
    }

    public func effectSlots() -> [EffectSlot] { effectSlotsIn(frame.instances, marks: frame.marks) }

    public func effectSlot(mark: UInt32) -> EffectSlot? {
        effectSlots().first { $0.mark == mark }
    }
}

extension OffscreenGPURenderer {
    /// Render a retained paint stream through this backend's normal atlas
    /// upload, filter, layer and readback path.
    public func renderOffscreen(_ paint: ScaledPaint) throws -> Frame {
        #if canImport(Metal)
        let limit = metal.gpuHandle()?.limits.maxTextureDimension2D ?? MAX_SUBTREE_CAPTURE_DIM
        #elseif canImport(CRuneOffscreenGL)
        let limit = gl.gpuLimits.maxTextureDimension2D
        #else
        let limit = MAX_SUBTREE_CAPTURE_DIM
        #endif
        guard let padded = paint.shiftedForPad(maxDimension: min(limit, MAX_SUBTREE_CAPTURE_DIM)),
              UInt64(padded.frame.width) * UInt64(padded.frame.height) * 4 <= MAX_SUBTREE_CAPTURE_BYTES
        else { return try renderOffscreen(paint.frame) }
        let source = try renderOffscreen(padded.frame)
        let left = Int(paint.backdropPad.x), top = Int(paint.backdropPad.y)
        let width = paint.frame.width, height = paint.frame.height
        var rgba = [UInt8]()
        rgba.reserveCapacity(width * height * 4)
        for y in top..<(top + height) {
            let offset = (y * source.width + left) * 4
            rgba.append(contentsOf: source.rgba[offset..<(offset + width * 4)])
        }
        return Frame(width: width, height: height, rgba: rgba)
    }
}
