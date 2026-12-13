#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import Foundation

extension MetalRenderer {
    /// Schedules a copy from the preceding retained image into a second texture.
    /// The redraw scissors are the exposed strips and any changed content. The
    /// scrolled destination is included in presentation damage, not in redraw.
    @discardableResult
    public func armDamageScrollCulled(
        instances: [RenderInstance], blit: ScrollBlit, rects: [SIMD4<UInt32>], clear: SIMD4<Float>,
        size: (UInt32, UInt32), format: MTLPixelFormat, copyDst: Bool
    ) -> Bool {
        guard gpuPose.staged == nil, copyDst, supportsDamageClear(clear), blit.isValidFor(size),
              scrollBlitFits(size, format), !rects.isEmpty, rects.count <= FrameDamage.maxRects,
              renderEngine.damageLock.withLock({ renderEngine.damage.slots == .off }) else { return false }
        renderEngine.armDamageCulled(instances: instances, rects: rects, clear: clear,
                                     size: size, format: format, copyDst: true, scroll: true)
        return renderEngine.armScrollCopy(blit)
    }

    public var lastScrollBlit: ScrollBlit? {
        renderEngine.damageLock.withLock { renderEngine.damage.lastScroll }
    }
}

extension RenderFrameEngine {
    /// Cold arms draw a complete frame. Defer the second allocation until
    /// there are actual retained pixels to move.
    func armScrollCopy(_ blit: ScrollBlit) -> Bool {
        damageLock.withLock {
            guard !damage.armed.isEmpty, damage.slots == .off else {
                damage.disarm()
                return false
            }
            guard let kept = damage.retained, kept.current, damage.direct == nil else { return true }
            guard blit.isValidFor((UInt32(kept.texture.width), UInt32(kept.texture.height))) else {
                damage.disarm()
                return false
            }
            if kept.scrollBack == nil {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: kept.format, width: kept.texture.width,
                    height: kept.texture.height, mipmapped: false)
                descriptor.usage = [.renderTarget, .shaderRead]
                descriptor.storageMode = .private
                guard let back = device.makeTexture(descriptor: descriptor) else {
                    damage.disarm()
                    return false
                }
                back.label = "rune.damage.scroll-back"
                damage.retained?.scrollBack = back
            }
            damage.scroll = blit
            return true
        }
    }

    /// Never read from the same texture that is being updated. Since the
    /// destination is a private texture, this preserves the Metal fullscreen
    /// shader restore for drawable targets without requiring blit access to them.
    static func encodeScrollCopy(
        _ blit: ScrollBlit, kept: RetainedDamageTarget, rects: [SIMD4<UInt32>],
        command: MTLCommandBuffer
    ) -> MTLTexture? {
        let front = kept.texture
        let size = (UInt32(front.width), UInt32(front.height))
        guard let back = kept.scrollBack, back !== front, back.pixelFormat == front.pixelFormat,
              back.width == front.width, back.height == front.height, blit.isValidFor(size),
              let encoder = command.makeRuneBlitCommandEncoder() else { return nil }
        func copy(_ src: SIMD4<UInt32>, _ x: UInt32, _ y: UInt32) {
            encoder.copy(from: front, sourceSlice: 0, sourceLevel: 0,
                         sourceOrigin: MTLOrigin(x: Int(src.x), y: Int(src.y), z: 0),
                         sourceSize: MTLSize(width: Int(src.z), height: Int(src.w), depth: 1),
                         to: back, destinationSlice: 0, destinationLevel: 0,
                         destinationOrigin: MTLOrigin(x: Int(x), y: Int(y), z: 0))
        }
        copy(blit.srcXYWH(), blit.dstX, blit.dstY)
        blit.forEachComplement(size) { strip in
            if !ScrollBlit.stripCoveredByDirty(strip, rects) { copy(strip, strip.x, strip.y) }
        }
        encoder.endEncoding()
        return back
    }
}

extension RenderFrameEngine.RetainedDamageTarget {
    mutating func finishScroll(_ blit: ScrollBlit?, partial: Bool) {
        if blit != nil, partial, let back = scrollBack {
            scrollBack = texture
            texture = back
            scrollIdle = 0
        } else if let _ = scrollBack {
            scrollIdle += 1
            if !partial || scrollIdle >= SCROLL_BACK_IDLE_FRAMES {
                scrollBack = nil
                scrollIdle = 0
            }
        }
    }
}
#endif
