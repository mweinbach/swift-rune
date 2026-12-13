#if canImport(Metal)
@preconcurrency import Metal
#endif

public extension MetalBindingLayout.Stage {
    /// Storage buffer lengths use a separate binding after the ordinary
    /// resources. The immediate constant slot already counts as a buffer.
    var occupiedBufferCount: Int {
        Int(counts.buffers) + (sizesBuffer == nil ? 0 : 1)
    }

    func validateBufferSlots(_ vertices: MetalVertexLayout? = nil) throws {
        let available = vertices?.slots.map(\.index).min() ?? MetalVertexBindings.bufferCount
        guard occupiedBufferCount <= available else {
            throw GpuValidationError("Metal stage requires \(occupiedBufferCount) buffer slots, only \(available) remain")
        }
    }
}

public extension GpuPassContext {
    /// Run the same attachment checks before building a pipeline as before
    /// opening a bundle. Sparse attachments keep their original indices.
    func validatePipeline(
        limits: GpuDeviceLimits = .defaults, features: GpuRequiredFeatures,
        samples: MetalSampleCounts, blending: Set<Int> = [],
        layout: MetalBindingLayout, vertices: MetalVertexLayout? = nil
    ) throws {
        try validateBundle(limits: limits, features: features, samples: samples)
        try layout.vertex.validateBufferSlots(vertices)
        try layout.fragment.validateBufferSlots()
        for index in blending {
            guard colorFormats.indices.contains(index), let format = colorFormats[index],
                  format.features(adapter: features, samples: samples).flags.contains(.blendable) else {
                throw GpuValidationError("Color attachment \(index) cannot use blending")
            }
        }
    }
}

#if canImport(Metal)
public extension MetalBundlePipeline {
    /// Build the native state together with its layout and the pass
    /// compatibility information used when replaying render bundles.
    init(
        device: MTLDevice, context: GpuPassContext, layout: MetalBindingLayout,
        vertex: MTLFunction, fragment: MTLFunction?,
        vertexBuffers: [MetalVertexLayout.Buffer?] = [], primitive: MTLPrimitiveType = .triangle,
        depthStencil: MTLDepthStencilDescriptor? = nil, alphaToCoverage: Bool = false,
        label: String = "Rune render pipeline", cache: MetalPipelineCache? = nil,
        configureTarget: (Int, MTLRenderPipelineColorAttachmentDescriptor) -> Void = { _, _ in }
    ) throws {
        guard vertex.device === device, fragment.map({ $0.device === device }) ?? true else {
            throw GpuValidationError("\(label): shader functions belong to a different Metal device")
        }
        let limits = GpuDeviceLimits.metal(device)
        let samples = MetalSampleCounts(device: device)
        let features = MetalCapabilities(device: device, includeCounters: false).features.intersection(layout.features)
        let vertices = try MetalVertexLayout(vertexBuffers, limits: limits)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = label
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.vertexDescriptor = try vertices.makeDescriptor()
        descriptor.rasterSampleCount = Int(context.sampleCount)
        descriptor.isAlphaToCoverageEnabled = alphaToCoverage
        switch primitive {
        case .point: descriptor.inputPrimitiveTopology = .point
        case .line, .lineStrip: descriptor.inputPrimitiveTopology = .line
        case .triangle, .triangleStrip: descriptor.inputPrimitiveTopology = .triangle
        @unknown default: throw GpuValidationError("\(label): unknown primitive topology")
        }
        // Metal exposes eight slots, even on systems with a lower active
        // limit. Never index this fixed array before checking the slot.
        var blending: Set<Int> = []
        for (index, format) in context.colorFormats.enumerated() {
            guard let format else { continue }
            guard index < 8, let pixel = format.metalPixelFormat, let target = descriptor.colorAttachments[index] else {
                throw GpuValidationError("\(label): unsupported color target at \(index)")
            }
            configureTarget(index, target)
            target.pixelFormat = pixel
            if target.isBlendingEnabled { blending.insert(index) }
        }
        try context.validatePipeline(limits: limits, features: features, samples: samples, blending: blending,
                                     layout: layout, vertices: vertices)
        if let format = context.depthStencil {
            guard let pixel = format.metalPixelFormat else {
                throw GpuValidationError("\(label): unsupported depth-stencil target")
            }
            if format.hasDepthAspect { descriptor.depthAttachmentPixelFormat = pixel }
            if format.hasStencilAspect { descriptor.stencilAttachmentPixelFormat = pixel }
        }
        var depthState: MTLDepthStencilState?
        if let depthStencil {
            guard context.depthStencil != nil,
                  let state = device.makeDepthStencilState(descriptor: depthStencil) else {
                throw GpuValidationError("\(label): invalid depth-stencil configuration")
            }
            depthState = state
        }
        let state = try cache?.makeRenderPipelineState(descriptor: descriptor)
            ?? device.makeRenderPipelineState(descriptor: descriptor)
        self.init(state: state, context: context, layout: layout)
        if context.colorFormats.contains(.rgba16Float), supportsBgr10Xr(device), context.sampleCount == 1 {
            compactSpecializer = MetalCompactSpecializer(descriptor, cache: cache)
        }
        self.primitive = primitive
        for slot in vertices.slots {
            requiredVertices |= MetalVertexBindings.clobberMask(at: slot.index)
        }
        self.depthStencil = depthState
        writesDepth = context.depthStencil?.hasDepthAspect == true && depthStencil?.isDepthWriteEnabled == true
        writesStencil = context.depthStencil?.hasStencilAspect == true
            && [depthStencil?.frontFaceStencil, depthStencil?.backFaceStencil].contains {
                guard let face = $0, face.writeMask != 0 else { return false }
                return face.stencilFailureOperation != .keep || face.depthFailureOperation != .keep
                    || face.depthStencilPassOperation != .keep
            }
    }
}
#endif
