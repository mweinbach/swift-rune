#if canImport(Metal)
@preconcurrency import Metal

private final class MetalImportedSurfaceOwner {
    let surface: ImportedSurface
    init(_ surface: ImportedSurface) { self.surface = surface }
}

public extension ExternalTexture {
    /// Snapshot the same imported planes used by the media and grading paths.
    /// Queue the producer wait before opening a render or compute encoder.
    func makeMetalExternalTexture(
        on commands: MTLCommandBuffer, features: GpuRequiredFeatures
    ) throws -> MetalExternalTexture {
        guard let imported = bindingResource else {
            throw GpuValidationError("Cannot bind a destroyed external texture")
        }
        let owner = MetalImportedSurfaceOwner(imported)
        let formats: [GpuTextureFormat]
        switch imported.format {
        case .bgra: formats = [.bgra8Unorm]
        case .rgba: formats = [.rgba8Unorm]
        case .rgba16Float: formats = [.rgba16Float]
        case .nv12Full, .nv12Video: formats = [.r8Unorm, .rg8Unorm]
        case .p010Full, .p010Video: formats = [.r16Unorm, .rg16Unorm]
        }
        guard imported.planes.count == formats.count else {
            throw GpuValidationError("Imported surface is missing a native Metal texture plane")
        }
        let planes = try zip(imported.planes, formats).map { texture, format in
            try MetalTextureBinding(texture, format: format, owner: owner)
        }
        let result = try MetalExternalTexture(device: commands.device, descriptor: descriptor,
                                              planes: planes, features: features)
        imported.encodeWait(on: commands)
        return result
    }
}
#endif
