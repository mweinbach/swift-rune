#if canImport(Metal)
import Foundation
@preconcurrency import Metal

extension RenderShaders {
    /// Scissored one-to-one texel copy. Integer offsets are carried by the
    /// base instance so a batch requires no per-region buffer allocation.
    public static let backdropBlitMSL = """
    #include <metal_stdlib>
    using namespace metal;
    struct BackdropBlitOut {
        float4 position [[position]];
        int2 delta [[flat]];
    };
    vertex BackdropBlitOut backdrop_blit_vs(uint vertexID [[vertex_id]], uint packed [[instance_id]]) {
        const float2 triangle[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        BackdropBlitOut out;
        out.position = float4(triangle[vertexID], 0, 1);
        out.delta = int2(int(packed & 0xffffu), int(packed >> 16u)) - 32768;
        return out;
    }
    fragment float4 backdrop_blit_fs(BackdropBlitOut in [[stage_in]],
                                       texture2d<float, access::read> source [[texture(0)]]) {
        return source.read(uint2(int2(in.position.xy) + in.delta));
    }
    """
}

/// Copies a pass into an isolated backdrop texture. The Metal shader path
/// works without a texture-to-texture copy on sampleable drawables. Plain
/// attachment textures fall back to an ordinary blit encoder.
final class MetalBackdropCopy {
    var frameDraws: FrameDrawCounters?
    var preferBlit = true
    private(set) var lastPath: BackdropCopyPath?

    static func pipeline(device: MTLDevice, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        try ShaderLibraryCache.fullscreenState(
            named: "backdrop_blit", source: RenderShaders.backdropBlitMSL,
            vertex: "backdrop_blit_vs", fragment: "backdrop_blit_fs", format: format, on: device
        )
    }

    private static func begin(_ dst: MTLTexture, command: MTLCommandBuffer,
                              clear: Bool) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dst
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        return command.makeRenderCommandEncoder(descriptor: pass)
    }

    func encode(_ command: MTLCommandBuffer, source: MTLTexture, into dst: MTLTexture,
                origin: SIMD2<Float> = .zero, copyOrigin: SIMD2<UInt32> = .zero,
                inLayer: Bool, areas: [SIMD4<Float>]? = nil) -> Bool {
        lastPath = nil
        guard !source.isFramebufferOnly, source.storageMode != .memoryless, source !== dst,
              source.device === dst.device, source.device === command.device,
              source.textureType == .type2D, dst.textureType == .type2D else { return false }
        let size = SIMD2(UInt32(dst.width), UInt32(dst.height))
        let plan = BackdropBlurSchedule.planCopy(
            areas, origin: origin, source: [UInt32(source.width), UInt32(source.height)],
            copyOrigin: copyOrigin, copySize: size
        )
        guard inLayer || plan != .empty else { return false }
        let src: MTLTexture
        if source.pixelFormat == dst.pixelFormat {
            src = source
        } else {
            // Explicit sRGB and linear views alias the same storage. Load
            // through the destination's transfer function for an exact copy.
            guard let from = GpuTextureFormat.allCases.first(where: { $0.metalPixelFormat == source.pixelFormat }),
                  let to = GpuTextureFormat.allCases.first(where: { $0.metalPixelFormat == dst.pixelFormat }),
                  from.removingSrgbSuffix() == to.removingSrgbSuffix(),
                  source.usage.isEmpty || source.usage.contains(.pixelFormatView),
                  let view = source.makeTextureView(pixelFormat: dst.pixelFormat) else { return false }
            src = view
        }
        var usage: GpuTextureUsage = [.copySrc]
        if src.usage.isEmpty || src.usage.contains(.shaderRead) { usage.insert(.textureBinding) }
        if BackdropCopyPath.select(usage: usage, backend: .metal, blitReady: preferBlit && plan.allOffsetsPackable) == .renderPassBlit,
           dst.usage.isEmpty || dst.usage.contains(.renderTarget),
           let format = GpuTextureFormat.allCases.first(where: { $0.metalPixelFormat == src.pixelFormat }),
           BackdropCopyPath.supportsBlit(format),
           let target = MetalWriteCheck.Target(texture: src, format: format),
           BackdropCopyPath.sampleable(target, view: format),
           let state = try? Self.pipeline(device: src.device, format: dst.pixelFormat),
           let encoder = Self.begin(dst, command: command, clear: plan.clearsDestination(inLayer: inLayer, size: size)) {
            frameDraws?.addPass()
            if plan != .empty {
                encoder.setRenderPipelineState(state)
                encoder.setFragmentTexture(src, index: 0)
            }
            plan.forEach { box in
                encoder.setScissorRect(MTLScissorRect(x: Int(box.destination.x), y: Int(box.destination.y),
                                                       width: Int(box.size.x), height: Int(box.size.y)))
                frameDraws?.addDraws()
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3,
                                       instanceCount: 1, baseInstance: Int(box.packedOffset!))
            }
            encoder.endEncoding()
            lastPath = .renderPassBlit
            return true
        }
        if inLayer {
            guard let clear = Self.begin(dst, command: command, clear: true) else { return false }
            frameDraws?.addPass()
            clear.endEncoding()
            if plan == .empty {
                lastPath = .copyTexture
                return true
            }
        }
        guard let encoder = command.makeRuneBlitCommandEncoder() else { return false }
        plan.forEach { box in
            let from = MTLOrigin(x: Int(box.source.x), y: Int(box.source.y), z: 0)
            let to = MTLOrigin(x: Int(box.destination.x), y: Int(box.destination.y), z: 0)
            encoder.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: from,
                         sourceSize: MTLSize(width: Int(box.size.x), height: Int(box.size.y), depth: 1),
                         to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: to)
        }
        encoder.endEncoding()
        lastPath = .copyTexture
        return true
    }
}
#endif
