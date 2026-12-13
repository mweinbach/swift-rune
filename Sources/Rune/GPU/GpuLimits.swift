import Foundation

/// The app can raise a limit up to the adapter's capability. The renderer's
/// own baseline is a floor, including alignments where *smaller* is better.
public enum GpuLimits {
    public enum Target: Sendable { case native, webGPU, webGL2 }
    public typealias Modifier = @Sendable (GpuDeviceLimits, inout GpuDeviceLimits) -> Void
    public static let maxViews: UInt32 = 16_384

    public final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var modifier: Modifier?

        public init() {}

        public func set(_ next: Modifier?) {
            // A captured object's deinit may change the limits again.
            let retired = lock.withLock {
                let previous = modifier
                modifier = next
                return previous
            }
            withExtendedLifetime(retired) {}
        }

        public func current() -> Modifier? { lock.withLock { modifier } }

        public func apply(baseline: GpuDeviceLimits, adapter: GpuDeviceLimits,
                          requiredFeatures: GpuRequiredFeatures = []) -> GpuDeviceLimits {
            guard let modifier = current() else { return baseline }
            return GpuLimits.applyWith(baseline: baseline, adapter: adapter,
                                       requiredFeatures: requiredFeatures, modify: modifier)
        }

        func install(_ modify: @escaping Modifier, invalidate: () -> Void) {
            set(modify)
            invalidate()
        }
    }

    static let store = Store()

    public static func set(_ modify: @escaping Modifier) { store.set(modify) }
    public static func clear() { store.set(nil) }
    public static func current() -> Modifier? { store.current() }

    /// WebIDL exposes the browser's supported subset. Supply default values
    /// for absent native fields while applying the modifier and send back
    /// only keys recognized by this version of the browser.
    static func webRequest(_ input: Data, policy: Store = store) throws -> Data? {
        guard let modify = policy.current() else { return nil }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        guard var raw = try JSONSerialization.jsonObject(with: encoder.encode(GpuDeviceLimits.defaults))
                as? [String: Any] else { return nil }
        let values = try decoder.decode([String: UInt64].self, from: input)
        for (key, value) in values where raw[key] != nil { raw[key] = value }
        let caps = try decoder.decode(GpuDeviceLimits.self, from: JSONSerialization.data(withJSONObject: raw))
        let result = applyWith(baseline: baseline(adapter: caps, target: .webGPU), adapter: caps, modify: modify)
        let fields = try decoder.decode([String: UInt64].self, from: encoder.encode(result))
        return try encoder.encode(fields.filter { values[$0.key] != nil })
    }

    public static func apply(baseline: GpuDeviceLimits, adapter: GpuDeviceLimits,
                             requiredFeatures: GpuRequiredFeatures = []) -> GpuDeviceLimits {
        store.apply(baseline: baseline, adapter: adapter, requiredFeatures: requiredFeatures)
    }

    public static func required(
        adapter: GpuDeviceLimits, requiredFeatures: GpuRequiredFeatures = [], target: Target = .native
    ) -> GpuDeviceLimits {
        let base = baseline(adapter: adapter, requiredFeatures: requiredFeatures, target: target)
        return apply(baseline: base, adapter: adapter, requiredFeatures: requiredFeatures)
    }

    public static func baseline(
        adapter: GpuDeviceLimits, requiredFeatures: GpuRequiredFeatures = [], target: Target = .native
    ) -> GpuDeviceLimits {
        var base = GpuDeviceLimits.defaults
        switch target {
        case .native:
            if adapter.maxInterStageShaderVariables < base.maxInterStageShaderVariables
                || adapter.maxColorAttachments < base.maxColorAttachments
                || adapter.maxComputeWorkgroupStorageSize < base.maxComputeWorkgroupStorageSize
                || adapter.maxUniformBufferBindingSize < base.maxUniformBufferBindingSize {
                base = .downlevelDefaults
            }
            base.maxImmediateSize = requiredFeatures.contains(.immediates) ? adapter.maxImmediateSize : 0
            base.maxNonSamplerBindings = min(maxViews, adapter.maxNonSamplerBindings)
        case .webGL2:
            base = .downlevelWebGL2
        case .webGPU:
            break
        }
        base.maxTextureDimension1D = adapter.maxTextureDimension1D
        base.maxTextureDimension2D = adapter.maxTextureDimension2D
        base.maxTextureDimension3D = adapter.maxTextureDimension3D
        base.minUniformBufferOffsetAlignment = adapter.minUniformBufferOffsetAlignment
        base.minStorageBufferOffsetAlignment = adapter.minStorageBufferOffsetAlignment
        // Asking for every advertised byte at startup can fail on mobile
        // browsers. The app modifier still receives the full adapter limits.
        if target == .webGPU {
            base.maxBufferSize = min(adapter.maxBufferSize, 256 << 20)
            base.maxStorageBufferBindingSize = min(adapter.maxStorageBufferBindingSize, base.maxBufferSize)
        } else {
            base.maxBufferSize = adapter.maxBufferSize
            base.maxStorageBufferBindingSize = adapter.maxStorageBufferBindingSize
        }
        return base.clamped(to: adapter)
    }

    public static func applyWith(
        baseline: GpuDeviceLimits, adapter: GpuDeviceLimits,
        requiredFeatures: GpuRequiredFeatures = [],
        modify: (GpuDeviceLimits, inout GpuDeviceLimits) -> Void
    ) -> GpuDeviceLimits {
        var requested = baseline
        modify(adapter, &requested)
        return resolveRequested(baseline: baseline, adapter: adapter, requiredFeatures: requiredFeatures,
                                requested: requested)
    }

    /// One normalization path for the native and web adapter requests.
    static func resolveRequested(
        baseline: GpuDeviceLimits, adapter: GpuDeviceLimits,
        requiredFeatures: GpuRequiredFeatures, requested: GpuDeviceLimits
    ) -> GpuDeviceLimits {
        var requested = requested
        requested.minUniformBufferOffsetAlignment = normalizedAlignment(requested.minUniformBufferOffsetAlignment)
        requested.minStorageBufferOffsetAlignment = normalizedAlignment(requested.minStorageBufferOffsetAlignment)
        var result = requested.clamped(to: adapter, floor: baseline)
        result.gate(requiredFeatures)
        return result
    }

    private static func normalizedAlignment(_ value: UInt32) -> UInt32 {
        if value <= 1 { return 1 }
        let shift = UInt32.bitWidth - (value - 1).leadingZeroBitCount
        return shift < UInt32.bitWidth ? 1 << shift : .max
    }
}

extension GpuDeviceLimits {
    public func checkLimits(_ adapter: Self) -> Bool { clamped(to: adapter) == self }

    private static var maxima: [WritableKeyPath<GpuDeviceLimits, UInt32>] {
        [
            \.maxTextureDimension1D, \.maxTextureDimension2D,
            \.maxTextureDimension3D, \.maxTextureArrayLayers,
            \.maxBindGroups, \.maxBindGroupsPlusVertexBuffers,
            \.maxBindingsPerBindGroup, \.maxDynamicUniformBuffersPerPipelineLayout,
            \.maxDynamicStorageBuffersPerPipelineLayout, \.maxSampledTexturesPerShaderStage,
            \.maxSamplersPerShaderStage, \.maxStorageBuffersPerShaderStage,
            \.maxStorageTexturesPerShaderStage, \.maxUniformBuffersPerShaderStage,
            \.maxBindingArrayElementsPerShaderStage, \.maxBindingArrayAccelerationStructureElementsPerShaderStage,
            \.maxBindingArraySamplerElementsPerShaderStage, \.maxVertexBuffers,
            \.maxVertexAttributes, \.maxVertexBufferArrayStride,
            \.maxInterStageShaderVariables, \.maxColorAttachments,
            \.maxColorAttachmentBytesPerSample, \.maxComputeWorkgroupStorageSize,
            \.maxComputeInvocationsPerWorkgroup, \.maxComputeWorkgroupSizeX,
            \.maxComputeWorkgroupSizeY, \.maxComputeWorkgroupSizeZ,
            \.maxComputeWorkgroupsPerDimension, \.maxImmediateSize,
            \.maxNonSamplerBindings, \.maxTaskWorkgroupTotalCount,
            \.maxTaskWorkgroupsPerDimension, \.maxMeshWorkgroupTotalCount,
            \.maxMeshWorkgroupsPerDimension, \.maxTaskInvocationsPerWorkgroup,
            \.maxTaskInvocationsPerDimension, \.maxMeshInvocationsPerWorkgroup,
            \.maxMeshInvocationsPerDimension, \.maxTaskPayloadSize,
            \.maxMeshOutputVertices, \.maxMeshOutputPrimitives,
            \.maxMeshOutputLayers, \.maxMeshMultiviewViewCount,
            \.maxBlasPrimitiveCount, \.maxBlasGeometryCount,
            \.maxTlasInstanceCount, \.maxAccelerationStructuresPerShaderStage,
            \.maxBuffersAndAccelerationStructuresPerShaderStage, \.maxMultiviewViewCount,
            \.maxRayDispatchCount, \.maxRayRecursionDepth,
        ]
    }

    fileprivate func clamped(to adapter: Self, floor: Self? = nil) -> Self {
        func bounded<T: Comparable>(_ key: KeyPath<Self, T>) -> T {
            let capped = min(self[keyPath: key], adapter[keyPath: key])
            guard let floor else { return capped }
            return max(floor[keyPath: key], capped)
        }
        func alignment(_ key: KeyPath<Self, UInt32>) -> UInt32 {
            let capped = max(self[keyPath: key], adapter[keyPath: key])
            guard let floor else { return capped }
            return min(floor[keyPath: key], capped)
        }
        var result = self
        for key in Self.maxima { result[keyPath: key] = bounded(key) }
        result.maxUniformBufferBindingSize = bounded(\.maxUniformBufferBindingSize)
        result.maxStorageBufferBindingSize = bounded(\.maxStorageBufferBindingSize)
        result.maxBufferSize = bounded(\.maxBufferSize)
        result.minUniformBufferOffsetAlignment = alignment(\.minUniformBufferOffsetAlignment)
        result.minStorageBufferOffsetAlignment = alignment(\.minStorageBufferOffsetAlignment)
        return result
    }

    fileprivate mutating func gate(_ features: GpuRequiredFeatures) {
        if !features.contains(.immediates) { maxImmediateSize = 0 }
        if !features.contains(.multiview) { maxMultiviewViewCount = 0 }
        let arrays: GpuRequiredFeatures = [.textureBindingArray, .bufferBindingArray,
                                            .storageResourceBindingArray, .accelerationStructureBindingArray]
        if features.isDisjoint(with: arrays) {
            maxBindingArrayElementsPerShaderStage = 0
            maxBindingArraySamplerElementsPerShaderStage = 0
        }
        if !features.contains(.accelerationStructureBindingArray) {
            maxBindingArrayAccelerationStructureElementsPerShaderStage = 0
        }
        if !features.contains(.experimentalMeshShader) {
            maxTaskWorkgroupTotalCount = 0
            maxTaskWorkgroupsPerDimension = 0
            maxMeshWorkgroupTotalCount = 0
            maxMeshWorkgroupsPerDimension = 0
            maxTaskInvocationsPerWorkgroup = 0
            maxTaskInvocationsPerDimension = 0
            maxMeshInvocationsPerWorkgroup = 0
            maxMeshInvocationsPerDimension = 0
            maxTaskPayloadSize = 0
            maxMeshOutputVertices = 0
            maxMeshOutputPrimitives = 0
            maxMeshOutputLayers = 0
        }
        if !features.contains([.experimentalMeshShader, .experimentalMeshShaderMultiview]) {
            maxMeshMultiviewViewCount = 0
        }
        if !features.contains(.experimentalRayQuery) {
            maxBlasPrimitiveCount = 0
            maxBlasGeometryCount = 0
            maxTlasInstanceCount = 0
            maxAccelerationStructuresPerShaderStage = 0
        }
        if !features.contains(.experimentalRayTracingPipelines) {
            maxRayDispatchCount = 0
            maxRayRecursionDepth = 0
        }
    }
}
