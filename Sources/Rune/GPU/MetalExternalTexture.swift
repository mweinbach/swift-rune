#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// A particular Metal view and its Rune binding metadata. An imported
/// plane can keep its allocator or CVMetalTexture alive through completion.
public struct MetalTextureBinding {
    public let texture: MTLTexture
    public let plane: GpuExternalTexture.Plane
    public let uses: MetalResourceUseCounter?
    public let initialization: LazyTextureInit.Tracker?
    let owner: AnyObject?

    public init(_ texture: MTLTexture, format: GpuTextureFormat, aspect: GpuTextureAspect = .all,
                usage: GpuTextureUsage = .textureBinding, owner: AnyObject? = nil,
                uses: MetalResourceUseCounter? = nil, initialization: LazyTextureInit.Tracker? = nil) throws {
        guard format.hasAspect(aspect), let pixel = format.metalViewFormat(aspect: aspect),
              texture.pixelFormat == pixel || (format == .rgba16Float && textureCompactWideColor(texture) != nil),
              !texture.isFramebufferOnly,
              let samples = UInt32(exactly: texture.sampleCount),
              let mips = UInt32(exactly: texture.mipmapLevelCount) else {
            throw GpuValidationError("Metal texture does not match the requested view or has no shader access")
        }
        if !texture.usage.isEmpty && usage.contains(.textureBinding) && !texture.usage.contains(.shaderRead) {
            throw GpuValidationError("Sampled Metal texture was not created with shaderRead usage")
        }
        let dimension: GpuTextureViewDimension
        switch texture.textureType {
        case .type1D: dimension = .d1
        case .type2D, .type2DMultisample: dimension = .d2
        case .type2DArray, .type2DMultisampleArray: dimension = .d2Array
        case .type3D: dimension = .d3
        case .typeCube: dimension = .cube
        case .typeCubeArray: dimension = .cubeArray
        default: throw GpuValidationError("Unsupported Metal texture view type")
        }
        self.texture = texture
        self.plane = .init(format: format, aspect: aspect, dimension: dimension, sampleCount: samples,
                           mipLevelCount: mips, usage: usage)
        self.owner = owner
        self.uses = uses
        self.initialization = initialization
    }

    func validate(for device: MTLDevice, entry: GpuBindGroupLayoutEntry, index: Int, label: String) throws {
        let name = "\(label): binding \(entry.binding)[\(index)]"
        guard texture.device === device else {
            throw GpuValidationError("\(name) belongs to a different Metal device")
        }
        try GpuBindingArrays.validateTextureArrayElement(plane.info, entry: entry, index: index, label: label)
        if case let .storageTexture(access, _, _) = entry.type, !texture.usage.isEmpty {
            if access != .readOnly && !texture.usage.contains(.shaderWrite) {
                throw GpuValidationError("\(name) storage texture lacks shaderWrite usage")
            }
            if access != .writeOnly && !texture.usage.contains(.shaderRead) {
                throw GpuValidationError("\(name) storage texture lacks shaderRead usage")
            }
        }
    }
}

/// External textures own the native views until destroyed. A bind group's
/// snapshot remains valid even if its producer immediately retires the frame.
public final class MetalExternalTexture: @unchecked Sendable {
    struct Snapshot {
        let views: [MetalTextureBinding]
        let planes: [MTLTexture]
        let parameters: MTLBuffer

        init(device: MTLDevice, descriptor: ExternalTextureDescriptor,
             views: [MetalTextureBinding], label: String) throws {
            guard let indices = GpuExternalTexture.expandedPlaneIndices(views.count) else {
                throw GpuValidationError("\(label): missing or excess external texture planes")
            }
            self.views = views
            planes = (0..<3).map { views[indices[$0]].texture }
            let bytes = descriptor.gpuParameterBytes()
            guard let parameters = device.makeBuffer(length: bytes.count, options: .storageModeShared) else {
                throw GpuCapturedError.outOfMemory("\(label): Metal could not allocate external texture parameters")
            }
            bytes.withUnsafeBytes {
                if let base = $0.baseAddress { parameters.contents().copyMemory(from: base, byteCount: $0.count) }
            }
            parameters.label = "\(label) params"
            self.parameters = parameters
        }

        init(device: MTLDevice, view: MetalTextureBinding, binding: UInt32, label: String) throws {
            guard view.texture.device === device else {
                throw GpuValidationError("\(label): binding \(binding) texture belongs to a different Metal device")
            }
            try GpuExternalTexture.validateTextureView(view.plane, binding: binding, label: label)
            let descriptor = try ExternalTextureDescriptor(width: 0, height: 0, format: .rgba)
            try self.init(device: device, descriptor: descriptor, views: [view], label: label)
        }
    }

    private let device: MTLDevice
    private let lock = NSLock()
    private var current: Snapshot?

    public init(device: MTLDevice, descriptor: ExternalTextureDescriptor,
                planes: [MetalTextureBinding], features: GpuRequiredFeatures) throws {
        let label = descriptor.label ?? "external texture"
        try GpuExternalTexture.requireFeature(features, context: label)
        for (index, view) in planes.enumerated() where view.texture.device !== device {
            throw GpuValidationError("\(label): external texture plane \(index) belongs to a different Metal device")
        }
        try GpuExternalTexture.validate(descriptor, planes: planes.map(\.plane), features: features)
        self.device = device
        self.current = try Snapshot(device: device, descriptor: descriptor, views: planes, label: label)
    }

    public var isDestroyed: Bool { lock.withLock { current == nil } }

    public func destroy() {
        // A producer's final release may reenter the importer. Drop it outside
        // the lock so a reentrant lookup sees the already-destroyed object.
        let old = lock.withLock {
            let previous = current
            current = nil
            return previous
        }
        withExtendedLifetime(old) {}
    }

    func snapshot(for device: MTLDevice, binding: UInt32, label: String) throws -> Snapshot {
        let context = "\(label): binding \(binding) external texture"
        guard self.device === device else {
            throw GpuValidationError("\(context) belongs to a different Metal device")
        }
        guard let value = lock.withLock({ current }) else {
            throw GpuValidationError("\(context) has been destroyed")
        }
        return value
    }
}
#endif
