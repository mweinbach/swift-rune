import Foundation
#if canImport(Metal)
import Metal
#endif

// MARK: - External, app-owned GPU devices (`Gpu::try_from_wgpu`, `App::with_gpu`, `e698c68d8`)

/// Device limits Rune's renderer depends on (`wgpu::Limits` subset checked by
/// `render/gpu_loss.rs::validate_wgpu_limits`).
public struct GpuDeviceLimits: Sendable, Equatable {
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
    public static let downlevelDefaults = GpuDeviceLimits(
        maxTextureDimension2D: 2048, maxBindGroups: 4, maxBindingsPerBindGroup: 1000,
        maxUniformBuffersPerShaderStage: 12, maxSampledTexturesPerShaderStage: 16, maxSamplersPerShaderStage: 16,
        maxDynamicUniformBuffersPerPipelineLayout: 8, maxVertexBuffers: 8, maxVertexAttributes: 16,
        maxVertexBufferArrayStride: 2048, maxInterStageShaderVariables: 15, maxColorAttachments: 4,
        maxUniformBufferBindingSize: 16 << 10, maxBufferSize: 256 << 20, minUniformBufferOffsetAlignment: 256)

    /// `wgpu::Limits::downlevel_webgl2_defaults()`.
    public static let downlevelWebGL2 = GpuDeviceLimits(
        maxTextureDimension2D: 2048, maxBindGroups: 4, maxBindingsPerBindGroup: 1000,
        maxUniformBuffersPerShaderStage: 11, maxSampledTexturesPerShaderStage: 16, maxSamplersPerShaderStage: 16,
        maxDynamicUniformBuffersPerPipelineLayout: 8, maxVertexBuffers: 8, maxVertexAttributes: 16,
        maxVertexBufferArrayStride: 255, maxInterStageShaderVariables: 15, maxColorAttachments: 4,
        maxUniformBufferBindingSize: 16 << 10, maxBufferSize: 256 << 20, minUniformBufferOffsetAlignment: 256)

    #if canImport(Metal)
    /// Limits of a Metal device, from its GPU family (Metal feature set tables).
    public static func metal(_ device: MTLDevice) -> GpuDeviceLimits {
        let apple3 = device.supportsFamily(.apple3) || device.supportsFamily(.mac2)
        return GpuDeviceLimits(
            maxTextureDimension2D: apple3 ? 16_384 : 8192, maxBindGroups: 8, maxBindingsPerBindGroup: 1000,
            maxUniformBuffersPerShaderStage: 12, maxSampledTexturesPerShaderStage: apple3 ? 96 : 31,
            maxSamplersPerShaderStage: 16, maxDynamicUniformBuffersPerPipelineLayout: 8, maxVertexBuffers: 31,
            maxVertexAttributes: 31, maxVertexBufferArrayStride: 2048, maxInterStageShaderVariables: 31,
            maxColorAttachments: 8, maxUniformBufferBindingSize: 64 << 10,
            maxBufferSize: UInt64(device.maxBufferLength), minUniformBufferOffsetAlignment: 256)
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
        self.lease = GpuLease(device: device, commandQueue: commandQueue, tracker: tracker)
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
        return .success(ExternalGpu(device: device, commandQueue: queue, limits: limits))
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
