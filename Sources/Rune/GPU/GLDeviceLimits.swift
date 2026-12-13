#if canImport(CRuneGL)
import CRuneGL

extension GpuDeviceLimits {
    static func gl(_ limits: RuneGLDeviceLimits) -> GpuDeviceLimits {
        // A context can have high texture and UBO limits yet lack compute.
        // Start with the matching profile before copying its queried values.
        var caps: GpuDeviceLimits = limits.workgroup_size == 0 ? .downlevelWebGL2 : .defaults
        caps.maxTextureDimension1D = limits.texture_2d
        caps.maxTextureDimension2D = limits.texture_2d
        caps.maxTextureDimension3D = limits.texture_3d
        caps.maxTextureArrayLayers = limits.array_layers
        caps.maxVertexAttributes = limits.vertex_attributes
        caps.maxColorAttachments = limits.color_attachments
        caps.maxSampledTexturesPerShaderStage = limits.sampled_textures
        caps.maxSamplersPerShaderStage = limits.sampled_textures
        caps.maxUniformBuffersPerShaderStage = limits.uniform_blocks
        caps.maxUniformBufferBindingSize = UInt64(limits.uniform_size)
        caps.minUniformBufferOffsetAlignment = max(limits.uniform_alignment, 1)
        caps.maxStorageBuffersPerShaderStage = limits.storage_blocks
        caps.maxStorageTexturesPerShaderStage = limits.storage_images
        caps.maxStorageBufferBindingSize = UInt64(limits.storage_size)
        if limits.storage_alignment != 0 { caps.minStorageBufferOffsetAlignment = limits.storage_alignment }
        caps.maxComputeInvocationsPerWorkgroup = limits.workgroup_size
        caps.maxComputeWorkgroupStorageSize = limits.workgroup_memory
        return caps
    }
}
#endif
