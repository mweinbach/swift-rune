#if canImport(Metal)
@preconcurrency import Metal
#endif

/// The state returned by the driver describes the allocation *before* the request.
/// In particular, a nonvolatile request returning empty must be followed by a reload.
public enum PurgeableState: UInt, Sendable, Equatable, Hashable {
    case keepCurrent = 1
    case nonVolatile = 2
    case volatile = 3
    case empty = 4

    public init(metalRaw: UInt) {
        self = Self(rawValue: metalRaw) ?? .nonVolatile
    }
}

public func supportsPurgeableTextures(_ device: GpuHandle) -> Bool {
    #if canImport(Metal)
    return device.with { _, _ in true } ?? false
    #else
    return false
    #endif
}

#if canImport(Metal)
public func supportsPurgeableTextures(_ device: MTLDevice) -> Bool { true }

@discardableResult
public func setTexturePurgeable(_ texture: MTLTexture, _ state: PurgeableState) -> PurgeableState? {
    guard let requested = MTLPurgeableState(rawValue: state.rawValue) else { return nil }
    return PurgeableState(metalRaw: texture.setPurgeableState(requested).rawValue)
}

@discardableResult
public func setTexturePurgeable(_ texture: MetalTextureResource, _ state: PurgeableState) -> PurgeableState? {
    setTexturePurgeable(texture.texture, state)
}
#endif
