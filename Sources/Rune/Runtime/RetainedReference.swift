import RuneMotion
import RuneRef

extension Runtime {
    /// Retained paint owns the production stream and all its hit geometry.
    /// Project that same stream for hosts using the Swift reference renderer
    /// so a headless step neither samples twice nor skips pose publication.
    internal func retainedReference(frameOut: FrameOutput, now: Double,
                                    startShapedCount: UInt64?) -> RefScene {
        let start = startShapedCount ?? textSystem.shapedCallCount
        let support = textSystem.outlineRendererSupport
        let native = nativeDotCycles
        textSystem.outlineRendererSupport = nil
        nativeDotCycles = false
        defer {
            nativeDotCycles = native
            textSystem.outlineRendererSupport = support
        }
        let frame: RenderFrame
        if retainedFrameReady, !frameHadCommitted, !hasPendingCommit,
           let current = retainedFrame, current.outlines == nil, current.elidedLayers.isEmpty,
           hostDotCycles.isEmpty {
            retainedFrameReady = false
            frame = current
        } else {
            frame = buildRenderFrame(frameOut: frameOut, now: now, publishHitGeometry: true,
                                     fromMountedScene: true, referenceProjection: true)
        }
        if let loopCheck {
            loopCheck.referenceFrame = frame
            loopCheck.painted(frame)
        }
        let pages = frame.glyphPages
        let primary = pages.first ?? frame.glyphs
        let imagePages = frame.imagePages
        let screen = SIMD4<Float>(0, 0, Float(frame.width), Float(frame.height))
        var glyphs = 0
        let primitives = frame.instances.map { instance in
            if instance.primitiveKind == .glyph { glyphs &+= 1 }
            return instance.referencePrimitive(glyph: primary, pages: pages, image: frame.images,
                                               imagePages: imagePages, screen: screen)
        }
        let shaped = UInt32(clamping: textSystem.shapedCallCount &- start)
        FrameStatsSidecar.set(self, glyphs: glyphs, shaped: shaped)
        return RefScene(width: frame.width, height: frame.height, srgbBlend: frame.srgbBlend,
                        clearColor: frame.clearColor.w == 1 ? frame.clearColor : clearColor.simd4(srgb: frame.srgbBlend),
                        glyphs: primary,
                        glyphPages: pages.count > 1 ? pages : [], images: frame.images, imagePages: imagePages,
                        primitives: primitives)
    }
}

extension RenderInstance {
    /// Production colors are premultiplied, clips contain opposing edges,
    /// image and mask atlas positions are texels, and shape coordinates
    /// occupy different lanes than the Swift reference primitives.
    func referencePrimitive(glyph: R8Atlas, pages: [R8Atlas], image: RGBA8Atlas,
                            imagePages: [RGBA8Atlas], screen: SIMD4<Float>) -> Primitive {
        func straight(_ color: SIMD4<Float>) -> SIMD4<Float> {
            guard color.w > 1e-8 else { return .zero }
            return SIMD4(color.x / color.w, color.y / color.w, color.z / color.w, color.w)
        }
        func normalized(_ w: Int, _ h: Int, mask: Bool = false) -> SIMD4<Float> {
            let width = Float(max(1, w)), height = Float(max(1, h))
            let sx = mask && uv.z == 0 ? rect.z : uv.z
            let sy = mask && uv.w == 0 ? rect.w : uv.w
            return SIMD4(uv.x / width, uv.y / height, (uv.x + sx) / width, (uv.y + sy) / height)
        }
        let bounds = clip == NO_CLIP ? screen : SIMD4(clip.x, clip.y, max(0, clip.z - clip.x), max(0, clip.w - clip.y))
        let color = straight(fill)
        switch primitiveKind {
        case .rect:
            let result = Primitive.roundedRect(rect: rect, radii: radii, fill: color,
                                                borderColor: straight(border), borderWidth: params.x,
                                                borderSides: params.x < 0 ? uv : nil, clip: bounds)
            return uv.w == -1 ? result.slant(uv.x) : result
        case .shadow:
            return .dropShadow(rect: rect, radii: radii, color: color, blur: params.z * 2, clip: bounds)
        case .inset:
            return .insetShadow(rect: rect, radii: radii, color: color, blur: params.z * 2,
                                spread: params.x, offset: SIMD2(uv.x, uv.y), clip: bounds)
        case .glyph:
            let page = Int(exactly: params.z) ?? 0
            let atlas = pages.indices.contains(page) ? pages[page] : glyph
            return .glyph(rect: rect, uv: normalized(atlas.width, atlas.height, mask: true), color: color,
                          gamma: params.w, clip: bounds, turn: params.x, nativeSize: uv.z == 0, page: page)
        case .image:
            let page = Int(exactly: params.x) ?? 0
            let atlas = imagePages.indices.contains(page) ? imagePages[page] : image
            return .image(rect: rect, radii: radii, uv: normalized(atlas.width, atlas.height), tint: color,
                          clip: bounds, sourceTexelBounds: border, page: page, flags: UInt32(exactly: params.z) ?? 0,
                          wrap: params.w)
        case .gradient:
            return .linearGradient(rect: rect, radii: radii, topColor: params.x > 0 ? straight(border) : color,
                                   bottomColor: straight(uv), borderWidth: params.x, clip: bounds)
        case .radial:
            return .multiGradientStop(rect: rect, radii: radii, startColor: fill, endColor: border,
                                      positions: SIMD2(params.x, params.w), uv: uv, clip: bounds)
        case .segment:
            return .segment(from: SIMD2(radii.x, radii.y), to: SIMD2(radii.z, radii.w), width: params.x * 2,
                            color: color, roundCap: params.z != 0, clip: bounds)
        case .triangle:
            return .triangle(v0: SIMD2(radii.x, radii.y), v1: SIMD2(radii.z, radii.w), v2: SIMD2(uv.x, uv.y),
                             aaMask: UInt8(exactly: params.x) ?? 7, color: color, clip: bounds)
        case .layer:
            if isAffineLayer || isPerspectiveLayer {
                return OraclePrimitive.fromInstance(self, node: 0, source: "layer").toInstance()
            }
            let clipRadii = SIMD4<Float>(unpackClipRadii(fade.w))
            return .layerBegin(rect: rect, radii: clipRadii, opacity: fill.w, additive: params.x == 1,
                               blurRadius: params.z, clip: bounds, turn: border.y)
        case .layerEnd: return .layerEnd(clip: bounds)
        case .dashed:
            return .dashedRing(rect: rect, radii: radii, color: color, borderWidth: params.x, dashLength: uv.x,
                               gapLength: uv.y, phase: uv.z, clip: bounds)
        case .backdropBlur:
            return Primitive(rect: rect, radii: radii, fill: fill, border: border,
                             params: SIMD4(params.x, Float(PrimitiveKind.backdropBlur.rawValue), params.z, params.w),
                             uv: uv, clip: bounds)
        case .effect, nil: return .effectSlot(rect: rect, clip: bounds)
        }
    }
}
