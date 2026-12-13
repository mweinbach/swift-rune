#if canImport(Metal)
@preconcurrency import Metal
import Foundation

public func supportsBgr10Xr(_ device: MTLDevice) -> Bool {
    device.supportsFamily(.apple3)
}

public func textureCompactWideColor(_ texture: MTLTexture) -> CompactWideColorFormat? {
    CompactWideColorFormat(rawValue: texture.pixelFormat.rawValue)
}

public func textureCompactWideColor(_ texture: MetalTextureResource) -> CompactWideColorFormat? {
    textureCompactWideColor(texture.texture)
}

#if canImport(QuartzCore) && (os(macOS) || os(iOS))
/// A change takes effect on the next successful surface configuration.
@discardableResult
public func setSurfaceCompactWideColor(_ surface: MetalSurface, _ compact: Bool) -> Bool {
    surface.compactWideColorRequested = compact
    return true
}

public func surfaceCompactWideColor(_ surface: MetalSurface) -> CompactWideColorFormat? {
    surface.compactWideColor
}
#endif

extension MTLPixelFormat {
    var compactWideColor: CompactWideColorFormat? { .init(rawValue: rawValue) }
    func matchesStorage(_ format: GpuTextureFormat) -> Bool {
        self == format.metalPixelFormat || (format == .rgba16Float && compactWideColor != nil)
    }
}

extension CompactWideColorFormat {
    var pixelFormat: MTLPixelFormat? { MTLPixelFormat(rawValue: metalRawValue) }
}

/// Allocates a compact offscreen texture through the same validated, lazily
/// initialized path as a normal texture. No substitute format is allocated
/// when the device or descriptor cannot honor the request.
public func createCompactWideColorTexture(
    _ queue: MetalUploadQueue, _ target: MetalWriteCheck.Target, _ compact: CompactWideColorFormat,
    usage: GpuTextureUsage = [.renderAttachment, .copySrc], label: String = "Rune compact wide color"
) -> MetalTextureResource? {
    guard supportsBgr10Xr(queue.device), target.format == .rgba16Float, target.dimension == .d2,
          target.samples == 1, compact.pixelFormat != nil else { return nil }
    var physical = target
    physical.compactXr = true
    return try? queue.makeTexture(physical, usage: usage, label: label, compact: compact)
}

/// The shader interface stays RGBA16Float. Metal also requires the exact
/// physical color target at each active attachment in its pipeline state.
final class MetalCompactSpecializer {
    private let template: MTLRenderPipelineDescriptor
    private let cache: MetalPipelineCache?
    private let lock = NSLock()
    private var states: [CompactColorTargets: MTLRenderPipelineState] = [:]

    init?(_ descriptor: MTLRenderPipelineDescriptor, cache: MetalPipelineCache?) {
        guard let copy = descriptor.copy() as? MTLRenderPipelineDescriptor else { return nil }
        template = copy
        self.cache = cache
    }

    func state(for targets: CompactColorTargets, device: MTLDevice) throws -> MTLRenderPipelineState {
        lock.lock()
        defer { lock.unlock() }
        if let state = states[targets] { return state }
        guard let descriptor = template.copy() as? MTLRenderPipelineDescriptor else {
            throw GpuCapturedError.outOfMemory("Could not copy the Metal pipeline for a compact color target")
        }
        for i in 0..<8 {
            guard let compact = targets[i] else { continue }
            guard let pixel = compact.pixelFormat, let attachment = descriptor.colorAttachments[i],
                  attachment.pixelFormat == .rgba16Float else {
                throw GpuValidationError("Unsupported compact Metal attachment \(i)")
            }
            attachment.pixelFormat = pixel
        }
        let created = try cache?.makeRenderPipelineState(descriptor: descriptor)
            ?? device.makeRenderPipelineState(descriptor: descriptor)
        states[targets] = created
        return created
    }
}

extension MetalBundlePipeline {
    func state(for targets: CompactColorTargets) throws -> MTLRenderPipelineState {
        guard !targets.isEmpty else { return state }
        try targets.validate(colors: context.colorFormats, samples: context.sampleCount)
        guard let specializer = compactSpecializer else {
            throw GpuValidationError("Compact color attachments require a pipeline created from a descriptor")
        }
        return try specializer.state(for: targets, device: state.device)
    }
}
#endif
