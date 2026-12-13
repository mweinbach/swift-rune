/// Format and array-slice checks shared by native D3D11 producers, D3D12
/// shared handles and the decoder staging bridge. Separate from the native
/// ABI so producers can validate descriptors before opening a device.
internal enum WindowsTextureFormat: Int32, Sendable, CaseIterable {
    case rgba16Float = 10
    case bgra = 87
    case nv12 = 103
    case p010 = 104

    enum Plane: Sendable, Equatable {
        case bgra8Unorm, rgba16Float, r8Unorm, rg8Unorm, r16Unorm, rg16Unorm
    }

    init(dxgi: Int32) throws {
        guard let result = Self(rawValue: dxgi) else {
            throw NativeSurfaceError.importFailed("unsupported DXGI format \(dxgi), expected BGRA8, RGBA16F, NV12 or P010")
        }
        self = result
    }

    init(_ format: SurfacePixelFormat) throws {
        switch format {
        case .bgra: self = .bgra
        case .rgba16Float: self = .rgba16Float
        case .nv12Video, .nv12Full: self = .nv12
        case .p010Video, .p010Full: self = .p010
        case .rgba: throw NativeSurfaceError.importFailed("shared D3D textures require BGRA8, RGBA16F, NV12 or P010")
        }
    }

    var label: String {
        switch self {
        case .bgra: "BGRA8"
        case .rgba16Float: "RGBA16F"
        case .nv12: "NV12"
        case .p010: "P010"
        }
    }

    var copyPlanes: [Plane] {
        switch self {
        case .bgra: [.bgra8Unorm]
        case .rgba16Float: [.rgba16Float]
        case .nv12: [.r8Unorm, .rg8Unorm]
        case .p010: [.r16Unorm, .rg16Unorm]
        }
    }

    var defaultColor: SurfaceColorInfo {
        switch self {
        case .bgra: .srgb
        case .rgba16Float: .init(transfer: .linear)
        case .nv12, .p010: .bt709
        }
    }

    func format(fullRange: Bool = false) -> SurfacePixelFormat {
        switch self {
        case .bgra: .bgra
        case .rgba16Float: .rgba16Float
        case .nv12: fullRange ? .nv12Full : .nv12Video
        case .p010: fullRange ? .p010Full : .p010Video
        }
    }

    static func validHandle(_ raw: UnsafeMutableRawPointer?) -> Bool {
        let bits = UInt(bitPattern: raw)
        return bits != 0 && bits != .max
    }

    func validateDimensions(_ size: (UInt32, UInt32)) throws {
        guard (1...MAX_FRAME_DIMENSION).contains(size.0), (1...MAX_FRAME_DIMENSION).contains(size.1) else {
            throw NativeSurfaceError.dimensionsOutOfRange(width: size.0, height: size.1)
        }
        _ = try format().planeByteSizes(width: size.0, height: size.1)
    }

    func validateCrop(_ crop: CropRect, size: (UInt32, UInt32)) throws {
        try validateDimensions(crop.size)
        if format().isBiplanar, (crop.x | crop.y) & 1 != 0 {
            throw NativeSurfaceError.importFailed("NV12/P010 crop origin must be even")
        }
        guard crop.width <= size.0, crop.height <= size.1, crop.x <= size.0 - crop.width,
              crop.y <= size.1 - crop.height else { throw FrameError.invalidCrop }
    }
}

internal struct WindowsTextureDescriptor: Sendable {
    var width, height: UInt32
    var arraySize: UInt32 = 1
    var mipLevels: UInt32 = 1
    var sampleCount: UInt32 = 1
    var format: WindowsTextureFormat

    /// D3D11CalcSubresource(0, slice, mipLevels) with overflow detection.
    func subresource(slice: UInt32) throws -> UInt32 {
        guard arraySize > 0, slice < arraySize else {
            throw NativeSurfaceError.importFailed("texture array slice \(slice) out of bounds for array size \(arraySize)")
        }
        let (index, overflow) = slice.multipliedReportingOverflow(by: mipLevels)
        guard !overflow else { throw NativeSurfaceError.importFailed("D3D11 subresource index overflow") }
        return index
    }

    func validate(slice: UInt32, singleMip: Bool = true) throws {
        try format.validateDimensions((width, height))
        guard sampleCount == 1 else {
            throw NativeSurfaceError.importFailed("multisampled textures are unsupported for native surface import")
        }
        guard mipLevels > 0, !singleMip || mipLevels == 1 else {
            throw NativeSurfaceError.importFailed("shared texture must have exactly one mip level")
        }
        _ = try subresource(slice: slice)
    }

    func validateShared(size: (UInt32, UInt32), expected: SurfacePixelFormat, slice: UInt32) throws {
        let kind = try WindowsTextureFormat(expected)
        guard size == (width, height), format == kind else {
            throw NativeSurfaceError.importFailed("expected a \(size.0)x\(size.1) \(kind.label) shared texture")
        }
        try validate(slice: slice)
    }
}
