import Foundation
#if canImport(Metal)
import Metal
#endif

// MARK: - External, app-owned GPU devices (`Gpu::try_from_wgpu`, `App::with_gpu`, `e698c68d8`)

/// Adapter and device limits. The required subset is checked by GpuLimitsValidation.
public struct GpuDeviceLimits: Sendable, Equatable, Codable {
    public var maxTextureDimension2D: UInt32
    public var maxBindGroups: UInt32
    public var maxBindingsPerBindGroup: UInt32
    public var maxUniformBuffersPerShaderStage: UInt32
    public var maxSampledTexturesPerShaderStage: UInt32
    public var maxSamplersPerShaderStage: UInt32
    public var maxDynamicUniformBuffersPerPipelineLayout: UInt32
    public var maxVertexBuffers: UInt32
    public var maxVertexAttributes: UInt32
    public var maxVertexBufferArrayStride: UInt32
    public var maxInterStageShaderVariables: UInt32
    public var maxColorAttachments: UInt32
    public var maxUniformBufferBindingSize: UInt64
    public var maxBufferSize: UInt64
    public var minUniformBufferOffsetAlignment: UInt32
    public var maxTextureDimension1D: UInt32 = 8192
    public var maxTextureDimension3D: UInt32 = 2048
    public var maxTextureArrayLayers: UInt32 = 256
    public var maxBindGroupsPlusVertexBuffers: UInt32 = 24
    public var maxDynamicStorageBuffersPerPipelineLayout: UInt32 = 4
    public var maxStorageBuffersPerShaderStage: UInt32 = 8
    public var maxStorageTexturesPerShaderStage: UInt32 = 4
    public var maxBindingArrayElementsPerShaderStage: UInt32 = 0
    public var maxBindingArrayAccelerationStructureElementsPerShaderStage: UInt32 = 0
    public var maxBindingArraySamplerElementsPerShaderStage: UInt32 = 0
    public var maxStorageBufferBindingSize: UInt64 = 128 << 20
    public var minStorageBufferOffsetAlignment: UInt32 = 256
    public var maxColorAttachmentBytesPerSample: UInt32 = 32
    public var maxComputeWorkgroupStorageSize: UInt32 = 16384
    public var maxComputeInvocationsPerWorkgroup: UInt32 = 256
    public var maxComputeWorkgroupSizeX: UInt32 = 256
    public var maxComputeWorkgroupSizeY: UInt32 = 256
    public var maxComputeWorkgroupSizeZ: UInt32 = 64
    public var maxComputeWorkgroupsPerDimension: UInt32 = 65535
    public var maxImmediateSize: UInt32 = 0
    public var maxNonSamplerBindings: UInt32 = 1_000_000
    public var maxTaskWorkgroupTotalCount: UInt32 = 0
    public var maxTaskWorkgroupsPerDimension: UInt32 = 0
    public var maxMeshWorkgroupTotalCount: UInt32 = 0
    public var maxMeshWorkgroupsPerDimension: UInt32 = 0
    public var maxTaskInvocationsPerWorkgroup: UInt32 = 0
    public var maxTaskInvocationsPerDimension: UInt32 = 0
    public var maxMeshInvocationsPerWorkgroup: UInt32 = 0
    public var maxMeshInvocationsPerDimension: UInt32 = 0
    public var maxTaskPayloadSize: UInt32 = 0
    public var maxMeshOutputVertices: UInt32 = 0
    public var maxMeshOutputPrimitives: UInt32 = 0
    public var maxMeshOutputLayers: UInt32 = 0
    public var maxMeshMultiviewViewCount: UInt32 = 0
    public var maxBlasPrimitiveCount: UInt32 = 0
    public var maxBlasGeometryCount: UInt32 = 0
    public var maxTlasInstanceCount: UInt32 = 0
    public var maxAccelerationStructuresPerShaderStage: UInt32 = 0
    public var maxBuffersAndAccelerationStructuresPerShaderStage: UInt32 = 28
    public var maxMultiviewViewCount: UInt32 = 0
    public var maxRayDispatchCount: UInt32 = 0
    public var maxRayRecursionDepth: UInt32 = 0

    public init(
        maxTextureDimension2D: UInt32, maxBindGroups: UInt32, maxBindingsPerBindGroup: UInt32,
        maxUniformBuffersPerShaderStage: UInt32, maxSampledTexturesPerShaderStage: UInt32,
        maxSamplersPerShaderStage: UInt32, maxDynamicUniformBuffersPerPipelineLayout: UInt32,
        maxVertexBuffers: UInt32, maxVertexAttributes: UInt32, maxVertexBufferArrayStride: UInt32,
        maxInterStageShaderVariables: UInt32, maxColorAttachments: UInt32,
        maxUniformBufferBindingSize: UInt64, maxBufferSize: UInt64, minUniformBufferOffsetAlignment: UInt32
    ) {
        self.maxTextureDimension2D = maxTextureDimension2D
        self.maxBindGroups = maxBindGroups
        self.maxBindingsPerBindGroup = maxBindingsPerBindGroup
        self.maxUniformBuffersPerShaderStage = maxUniformBuffersPerShaderStage
        self.maxSampledTexturesPerShaderStage = maxSampledTexturesPerShaderStage
        self.maxSamplersPerShaderStage = maxSamplersPerShaderStage
        self.maxDynamicUniformBuffersPerPipelineLayout = maxDynamicUniformBuffersPerPipelineLayout
        self.maxVertexBuffers = maxVertexBuffers
        self.maxVertexAttributes = maxVertexAttributes
        self.maxVertexBufferArrayStride = maxVertexBufferArrayStride
        self.maxInterStageShaderVariables = maxInterStageShaderVariables
        self.maxColorAttachments = maxColorAttachments
        self.maxUniformBufferBindingSize = maxUniformBufferBindingSize
        self.maxBufferSize = maxBufferSize
        self.minUniformBufferOffsetAlignment = minUniformBufferOffsetAlignment
    }

    /// `wgpu::Limits::default()`.
    public static let defaults = GpuDeviceLimits(
        maxTextureDimension2D: 8192, maxBindGroups: 4, maxBindingsPerBindGroup: 1000,
        maxUniformBuffersPerShaderStage: 12, maxSampledTexturesPerShaderStage: 16, maxSamplersPerShaderStage: 16,
        maxDynamicUniformBuffersPerPipelineLayout: 8, maxVertexBuffers: 8, maxVertexAttributes: 16,
        maxVertexBufferArrayStride: 2048, maxInterStageShaderVariables: 16, maxColorAttachments: 8,
        maxUniformBufferBindingSize: 64 << 10, maxBufferSize: 256 << 20, minUniformBufferOffsetAlignment: 256)

    /// `wgpu::Limits::downlevel_defaults()`.
    public static let downlevelDefaults: GpuDeviceLimits = {
        var caps = GpuDeviceLimits.defaults
        caps.maxTextureDimension1D = 2048
        caps.maxTextureDimension2D = 2048
        caps.maxTextureDimension3D = 256
        caps.maxStorageBuffersPerShaderStage = 4
        caps.maxUniformBufferBindingSize = 16 << 10
        caps.maxInterStageShaderVariables = 15
        caps.maxColorAttachments = 4
        caps.maxComputeWorkgroupStorageSize = 16352
        caps.maxBuffersAndAccelerationStructuresPerShaderStage = 24
        return caps
    }()

    public static let downlevelWebGL2: GpuDeviceLimits = {
        var caps = GpuDeviceLimits.downlevelDefaults
        caps.maxUniformBuffersPerShaderStage = 11
        caps.maxStorageBuffersPerShaderStage = 0
        caps.maxStorageTexturesPerShaderStage = 0
        caps.maxDynamicStorageBuffersPerPipelineLayout = 0
        caps.maxStorageBufferBindingSize = 0
        caps.maxVertexBufferArrayStride = 255
        caps.maxComputeWorkgroupStorageSize = 0
        caps.maxComputeInvocationsPerWorkgroup = 0
        caps.maxComputeWorkgroupSizeX = 0
        caps.maxComputeWorkgroupSizeY = 0
        caps.maxComputeWorkgroupSizeZ = 0
        caps.maxComputeWorkgroupsPerDimension = 0
        caps.maxInterStageShaderVariables = 15
        caps.maxBuffersAndAccelerationStructuresPerShaderStage = 19
        return caps
    }()

    #if canImport(Metal)
    /// Limits of a Metal device, from its GPU family (Metal feature set tables).
    /// The resize hot path only needs this single limit. Avoid probing the
    /// command queue, counter sets or ray tracing when the window changes size.
    public static func metalTextureDimension(_ device: MTLDevice) -> UInt32 {
        (device.supportsFamily(.apple3) || device.supportsFamily(.mac2) || device.supportsFamily(.metal3))
            ? 16_384 : 8192
    }

    public static func metal(_ device: MTLDevice) -> GpuDeviceLimits {
        let hardware = MetalCapabilities(device: device, includeCounters: false)
        let apple3 = hardware.apple3 || hardware.mac2 || hardware.metal3
        let buffer = UInt64(UInt32(clamping: device.maxBufferLength))
        var caps = GpuDeviceLimits(
            maxTextureDimension2D: apple3 ? 16_384 : 8192, maxBindGroups: 8, maxBindingsPerBindGroup: 1000,
            maxUniformBuffersPerShaderStage: 12, maxSampledTexturesPerShaderStage: apple3 ? 96 : 31,
            maxSamplersPerShaderStage: 16, maxDynamicUniformBuffersPerPipelineLayout: 8, maxVertexBuffers: 31,
            maxVertexAttributes: 31, maxVertexBufferArrayStride: 2048, maxInterStageShaderVariables: 31,
            maxColorAttachments: hardware.maxColorAttachments, maxUniformBufferBindingSize: buffer,
            maxBufferSize: buffer, minUniformBufferOffsetAlignment: 256)
        caps.maxTextureDimension1D = caps.maxTextureDimension2D
        caps.maxTextureArrayLayers = 2048
        caps.maxStorageBufferBindingSize = buffer & ~UInt64(3)
        caps.maxColorAttachmentBytesPerSample = hardware.maxColorAttachmentBytesPerSample
        caps.maxImmediateSize = 4096
        caps.maxBindingArrayElementsPerShaderStage = hardware.maxBindingArrayElementsPerShaderStage
        caps.maxBindingArraySamplerElementsPerShaderStage = hardware.maxBindingArraySamplerElementsPerShaderStage
        caps.maxBuffersAndAccelerationStructuresPerShaderStage = 29
        let rayLimits = GpuRayQueryLimits.adapter(hardware)
        caps.maxBlasPrimitiveCount = rayLimits.maxBlasPrimitiveCount
        caps.maxBlasGeometryCount = rayLimits.maxBlasGeometryCount
        caps.maxTlasInstanceCount = rayLimits.maxTlasInstanceCount
        caps.maxAccelerationStructuresPerShaderStage = rayLimits.maxAccelerationStructuresPerShaderStage
        caps.maxComputeWorkgroupStorageSize = UInt32(clamping: device.maxThreadgroupMemoryLength)
        let group = device.maxThreadsPerThreadgroup
        caps.maxComputeWorkgroupSizeX = UInt32(clamping: group.width)
        caps.maxComputeWorkgroupSizeY = UInt32(clamping: group.height)
        caps.maxComputeWorkgroupSizeZ = UInt32(clamping: group.depth)
        caps.maxComputeInvocationsPerWorkgroup = UInt32(clamping: group.width)
        return caps
    }
    #endif
}

/// Why an external device was rejected (`Gpu::try_from_wgpu`'s `Err(String)`).
public struct ExternalGpuError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum GpuLimitsValidation {
    /// Glyph atlas side Rune allocates (`crate::text::ATLAS_SIZE`).
    public static let minTextureDimension: UInt32 = 2048
    /// Vertex attributes in the uber pipeline (`metallib::UBER_VERTEX_ATTRS`).
    public static let minVertexAttributes: UInt32 = 8
    /// One 128-byte `RenderInstance` per vertex-buffer step (`size_of::<Instance>()`).
    public static let minVertexStride: UInt32 = 128
    /// Uniform binding size Rune's blur passes bind (`layer_blur::Uniforms`, `MIN_UNIFORM_BINDING_BYTES`).
    public static let minUniformBindingBytes: UInt64 = 2080
    /// Globals, blur uniforms and the initial instance buffer (`MIN_BUFFER_BYTES`).
    public static let minBufferBytes: UInt64 = 4096
    /// Inter-stage variables `struct Out` passes (`MIN_INTER_STAGE_VARIABLES`).
    public static let minInterStageVariables: UInt32 = 9

    /// Checks that `limits` satisfies the minimum hardware limits Rune's renderer depends on,
    /// naming the first shortfall (`validate_wgpu_limits`).
    public static func validate(_ limits: GpuDeviceLimits) -> Result<Void, ExternalGpuError> {
        let checks32: [(String, UInt32, UInt32)] = [
            ("max_texture_dimension_2d", limits.maxTextureDimension2D, minTextureDimension),
            ("max_bind_groups", limits.maxBindGroups, 1),
            ("max_bindings_per_bind_group", limits.maxBindingsPerBindGroup, 5),
            ("max_uniform_buffers_per_shader_stage", limits.maxUniformBuffersPerShaderStage, 2),
            ("max_sampled_textures_per_shader_stage", limits.maxSampledTexturesPerShaderStage, 3),
            ("max_samplers_per_shader_stage", limits.maxSamplersPerShaderStage, 1),
            ("max_dynamic_uniform_buffers_per_pipeline_layout", limits.maxDynamicUniformBuffersPerPipelineLayout, 1),
            ("max_vertex_buffers", limits.maxVertexBuffers, 1),
            ("max_vertex_attributes", limits.maxVertexAttributes, minVertexAttributes),
            ("max_vertex_buffer_array_stride", limits.maxVertexBufferArrayStride, minVertexStride),
            ("max_inter_stage_shader_variables", limits.maxInterStageShaderVariables, minInterStageVariables),
            ("max_color_attachments", limits.maxColorAttachments, 1),
        ]
        for (name, actual, minimum) in checks32 where actual < minimum {
            return .failure(ExternalGpuError("GPU device limit \(name) is \(actual), but Rune requires at least \(minimum)"))
        }
        let checks64: [(String, UInt64, UInt64)] = [
            ("max_uniform_buffer_binding_size", limits.maxUniformBufferBindingSize, minUniformBindingBytes),
            ("max_buffer_size", limits.maxBufferSize, minBufferBytes),
        ]
        for (name, actual, minimum) in checks64 where actual < minimum {
            return .failure(ExternalGpuError("GPU device limit \(name) is \(actual), but Rune requires at least \(minimum)"))
        }
        let align = limits.minUniformBufferOffsetAlignment
        if align == 0 || align > 256 {
            return .failure(ExternalGpuError("GPU device limit min_uniform_buffer_offset_alignment is \(align), but Rune requires 1..=256"))
        }
        return .success(())
    }
}

#if canImport(Metal)
/// An app-owned Metal device and queue adopted by Rune (`Gpu::try_from_wgpu`, `e698c68d8`), so
/// textures the app renders can be drawn live in a `Compositor` without CPU copies. Pass it to
/// `OffscreenGPURenderer(gpu:)`, `MetalRenderer(device:)`, or the app's GPU option.
public final class ExternalGpu: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    /// Watches the device for loss (Rune's device-lost callback).
    public let tracker: GpuDeviceTracker
    public let key: DeviceKey
    public let limits: GpuDeviceLimits
    /// Held strongly: `GpuHandle` keeps only a weak reference, and a dropped lease reads as lost.
    public let lease: GpuLease

    private init(device: MTLDevice, commandQueue: MTLCommandQueue, limits: GpuDeviceLimits) {
        self.device = device
        self.commandQueue = commandQueue
        let tracker = GpuDeviceTracker(device: device)
        self.tracker = tracker
        self.key = DeviceKey.next()
        self.limits = limits
        self.lease = GpuLease(device: device, commandQueue: commandQueue, tracker: tracker, limits: limits)
    }

    /// Adopts `device` and `commandQueue` after validating that the queue belongs to the device
    /// and the device meets Rune's minimum renderer limits (`Gpu::try_from_wgpu` +
    /// `validate_wgpu_device`). `limits` overrides the limits derived from the device's family.
    public static func tryFrom(device: MTLDevice, commandQueue: MTLCommandQueue? = nil,
                               limits: GpuDeviceLimits? = nil) -> Result<ExternalGpu, ExternalGpuError> {
        if let commandQueue, commandQueue.device.registryID != device.registryID {
            return .failure(ExternalGpuError(
                "command queue device (\(commandQueue.device.name)) does not match the provided device (\(device.name))"))
        }
        let limits = limits ?? .metal(device)
        if case .failure(let why) = GpuLimitsValidation.validate(limits) {
            return .failure(why)
        }
        guard let queue = commandQueue ?? device.makeCommandQueue() else {
            return .failure(ExternalGpuError("cannot create a command queue on \(device.name)"))
        }
        let gpu = ExternalGpu(device: device, commandQueue: queue, limits: limits)
        GpuEvents.recordReady(backend: .metal)
        return .success(gpu)
    }

    /// Whether the adopted device was lost or removed.
    public var isLost: Bool { gpuHandle().isLost }

    /// A handle a compositor can use for this exact device (`GpuHandle`).
    public func gpuHandle() -> GpuHandle {
        GpuHandle(lease: lease, tracker: tracker, key: key)
    }
}

#endif

#if canImport(Metal)
extension App {
    /// Renders on an app-owned `ExternalGpu` instead of opening a new device, so textures the app
    /// renders can be drawn live in a `Compositor` without CPU copies (`App::with_gpu`,
    /// `e698c68d8`). Hosts skip CPU-first startup and prewarmed-device takeover for this window;
    /// headless runs render through `OffscreenGPURenderer(gpu:)`.
    public func withGpu(_ gpu: ExternalGpu) -> App<State> {
        var copy = self
        copy.externalGpuValue = gpu
        return copy
    }
}

extension AppWindowSpec {
    /// Renders this window on an app-owned `ExternalGpu`, like `App.withGpu`
    /// (`WindowSpec::with_gpu`, `e698c68d8`).
    public func withGpu(_ gpu: ExternalGpu) -> AppWindowSpec<State> {
        var copy = self
        copy.externalGpu = gpu
        #if os(Windows) || os(Linux) || os(macOS)
        copy.desktopBuilder?.externalGpuValue = gpu
        #endif
        return copy
    }
}
#endif
