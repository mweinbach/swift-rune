#if canImport(Metal)
@preconcurrency import Metal
#endif

public extension MetalWriteCheck {
    /// Validates the base image and enabled features before a compressed
    /// allocation. Only the base image must contain a whole number of blocks.
    static func validateCompressedTexture(
        _ target: Target, usage: GpuTextureUsage, deviceFeatures: GpuRequiredFeatures,
        viewFormats: [GpuTextureFormat] = [], label: String = "texture"
    ) throws {
        let format = target.format
        guard let compression = format.compression else { return }
        var name: String { "\(label): compressed texture format \(format.rawValue)" }
        guard !format.requiredFeatures.isEmpty, deviceFeatures.isSuperset(of: format.requiredFeatures) else {
            throw GpuValidationError(reporting: "\(name) requires \(format.requiredFeatures) on this Metal device")
        }
        switch target.dimension {
        case .d2: break
        case .d1: throw GpuValidationError(reporting: "\(name) cannot be created with dimension D1")
        case .d3:
            let sliced: GpuRequiredFeatures
            switch compression {
            case .bc: sliced = .textureCompressionBCSliced3D
            case .astc: sliced = .textureCompressionASTCSliced3D
            case .etc2: throw GpuValidationError(reporting: "\(name) cannot be created with dimension D3")
            }
            guard deviceFeatures.contains(sliced) else {
                throw GpuValidationError(reporting: "\(name) requires sliced 3D support on this Metal device")
            }
        }
        guard !usage.isEmpty else { throw GpuValidationError(reporting: "\(label): texture usage must not be empty") }
        guard usage.isSubset(of: .sampleAndCopy) else {
            throw GpuValidationError(reporting: "\(name) allows only COPY_SRC, COPY_DST and TEXTURE_BINDING")
        }
        guard target.samples <= 1 else { throw GpuValidationError(reporting: "\(name) cannot be multisampled") }
        let size = target.size
        guard size.width > 0, size.height > 0, size.depthOrArrayLayers > 0 else {
            throw GpuValidationError(reporting: "\(name) has zero extent")
        }
        let (bw, bh) = format.blockDimensions
        guard size.width.isMultiple(of: bw), size.height.isMultiple(of: bh) else {
            throw GpuValidationError(reporting: "\(name) extent must be a multiple of block size \(bw)x\(bh)")
        }
        let extent = max(size.width, size.height, target.dimension == .d3 ? size.depthOrArrayLayers : 1)
        let maxMips = UInt32(UInt32.bitWidth - extent.leadingZeroBitCount)
        guard target.mips >= 1, target.mips <= maxMips else {
            throw GpuValidationError(reporting: "\(name) mip level count \(target.mips) out of range 1...\(maxMips)")
        }
        for view in viewFormats where view.removingSrgbSuffix() != format.removingSrgbSuffix() {
            throw GpuValidationError(reporting: "\(label): view format \(view.rawValue) is incompatible with \(format.rawValue)")
        }
    }

    /// Buffer transfers into a compressed mip use its unrounded size in
    /// Metal, even when the caller specifies a whole physical block.
    static func clampCopySizeToMipVirtual(
        textureSize: GpuExtent3D, mip: UInt32, origin: GpuOrigin3D, size: GpuExtent3D
    ) -> GpuExtent3D {
        func clamp(_ base: UInt32, _ at: UInt32, _ length: UInt32) -> UInt32 {
            let extent = mip < 32 ? max(base >> mip, 1) : 1
            return at >= extent ? 0 : min(extent - at, length)
        }
        return .init(width: clamp(textureSize.width, origin.x, size.width),
                     height: clamp(textureSize.height, origin.y, size.height),
                     depthOrArrayLayers: size.depthOrArrayLayers)
    }

    /// Returns a packed copy only if a stride that the GPU cannot use will
    /// actually be stepped. Validate the last row before allocating anything.
    static func packBlockRows<C: RandomAccessCollection>(
        _ data: C, format: GpuTextureFormat, size: GpuExtent3D,
        rowStride: Int, imageStride: Int
    ) -> (packed: [UInt8], rowBytes: Int, imageBytes: Int)? where C.Element == UInt8 {
        guard format.isCompressed, let block = format.blockCopySize(),
              rowStride >= 0, imageStride >= 0, !rowStride.isMultiple(of: Int(block)),
              size.width > 0, size.height > 0, size.depthOrArrayLayers > 0 else { return nil }
        let (bw, bh) = format.blockDimensions
        let width = (UInt64(size.width) + UInt64(bw) - 1) / UInt64(bw)
        let height = (UInt64(size.height) + UInt64(bh) - 1) / UInt64(bh)
        guard let row = Int(exactly: width * UInt64(block)), let rows = Int(exactly: height),
              let slices = Int(exactly: size.depthOrArrayLayers), rows > 1 || slices > 1,
              rowStride >= row else { return nil }
        let (lastSlice, sliceOverflow) = (slices - 1).multipliedReportingOverflow(by: imageStride)
        let (lastRow, rowOverflow) = (rows - 1).multipliedReportingOverflow(by: rowStride)
        guard !sliceOverflow, !rowOverflow, lastSlice <= data.count,
              lastRow <= data.count - lastSlice, row <= data.count - lastSlice - lastRow,
              slices <= 1 || imageStride >= lastRow + row else { return nil }
        // Each source row and slice is disjoint, bounding packed length by data.count.
        let image = rows * row
        var bytes = [UInt8]()
        bytes.reserveCapacity(image * slices)
        for slice in 0..<slices {
            for index in 0..<rows {
                let start = data.index(data.startIndex, offsetBy: slice * imageStride + index * rowStride)
                bytes.append(contentsOf: data[start..<data.index(start, offsetBy: row)])
            }
        }
        return (bytes, row, image)
    }

    struct PreparedWrite: Sendable, Equatable {
        public let data: [UInt8]
        public let span: Span
        public let size: GpuExtent3D
        public let fullMip: Bool
    }

    /// The existing array storage is lent to Metal unless compressed block
    /// rows have an odd stride. An empty, valid write has no executable work.
    static func prepareWrite(
        place: Place, size: GpuExtent3D, layout: GpuTexelCopyLayout, data: [UInt8]
    ) throws -> PreparedWrite? {
        guard var span = try checkWrite(place: place, size: size, layout: layout, dataLength: data.count).get()
        else { return nil }
        var bytes = data
        let format = place.target.format
        if format.isCompressed, let block = format.blockCopySize() {
            let (bw, bh) = format.blockDimensions
            if size.height <= bh && size.depthOrArrayLayers == 1 {
                let row = Int(UInt64(size.width / bw) * UInt64(block))
                span = Span(offset: span.offset, end: span.end, row: row, image: row)
            } else if !span.row.isMultiple(of: Int(block)) {
                guard let packed = packBlockRows(
                    data[span.bytes], format: format, size: size, rowStride: span.row, imageStride: span.image
                ) else { throw WriteError.overflow }
                bytes = packed.packed
                span = .packed(len: bytes.count, row: packed.rowBytes, image: packed.imageBytes)
            }
        }
        let virtual = clampCopySizeToMipVirtual(textureSize: place.target.size, mip: place.mip,
                                                 origin: place.origin, size: size)
        let full = isFullMip(target: place.target, mip: place.mip, origin: place.origin, size: size)
        return PreparedWrite(data: bytes, span: span, size: virtual, fullMip: full)
    }
}

#if canImport(Metal)
public extension MetalWriteCheck.Target {
    init?(texture: MTLTexture, format: GpuTextureFormat) {
        guard texture.pixelFormat.matchesStorage(format),
              let width = UInt32(exactly: texture.width), let height = UInt32(exactly: texture.height),
              let mips = UInt32(exactly: texture.mipmapLevelCount),
              let samples = UInt32(exactly: texture.sampleCount) else { return nil }
        let dimension: GpuTextureDimension
        let layers: Int
        switch texture.textureType {
        case .type1D, .type1DArray:
            dimension = .d1
            layers = texture.arrayLength
        case .type2D, .type2DArray, .type2DMultisample, .type2DMultisampleArray:
            dimension = .d2
            layers = texture.arrayLength
        case .typeCube, .typeCubeArray:
            guard texture.arrayLength <= Int.max / 6 else { return nil }
            dimension = .d2
            layers = texture.arrayLength * 6
        case .type3D:
            dimension = .d3
            layers = texture.depth
        default: return nil
        }
        let compact = textureCompactWideColor(texture) != nil
        guard let depth = UInt32(exactly: layers), !compact || (dimension == .d2 && samples == 1) else { return nil }
        self.init(format: format, dimension: dimension,
                  size: .init(width: width, height: height, depthOrArrayLayers: depth),
                  mips: mips, samples: samples, compactXr: compact)
    }
}

public extension MetalDeviceCapabilities {
    /// Direct CPU uploads to a shared or managed texture. The caller retains
    /// ownership of synchronization with readers on the command queue.
    static func writeTexture(
        _ texture: MTLTexture, format: GpuTextureFormat, usage: GpuTextureUsage,
        mip: UInt32 = 0, origin: GpuOrigin3D = .zero, size: GpuExtent3D,
        layout: GpuTexelCopyLayout, data: [UInt8]
    ) throws {
        guard let target = MetalWriteCheck.Target(texture: texture, format: format) else {
            throw MetalWriteCheck.WriteError.format
        }
        let accessible: Bool
        #if os(macOS) && !targetEnvironment(macCatalyst)
        accessible = texture.storageMode == .shared || texture.storageMode == .managed
        #else
        accessible = texture.storageMode == .shared
        #endif
        guard accessible, !texture.isFramebufferOnly else { throw MetalWriteCheck.WriteError.usage }
        let place = MetalWriteCheck.Place(target: target, usage: usage, mip: mip, origin: origin)
        guard let write = try MetalWriteCheck.prepareWrite(place: place, size: size, layout: layout, data: data)
        else { return }
        let volume = target.dimension == .d3
        let layerCount = Int(write.size.depthOrArrayLayers)
        let at = MTLOrigin(x: Int(origin.x), y: Int(origin.y), z: volume ? Int(origin.z) : 0)
        let extent = MTLSize(width: Int(write.size.width), height: Int(write.size.height), depth: volume ? layerCount : 1)
        write.data.withUnsafeBytes { bytes in
            guard let ptr = bytes.baseAddress?.advanced(by: write.span.offset) else { return }
            for i in 0..<(volume ? 1 : layerCount) {
                replaceTextureRect(texture: texture, origin: at, size: extent, mipmapLevel: Int(mip),
                                   slice: volume ? 0 : Int(origin.z) + i,
                                   bytes: ptr.advanced(by: write.span.image * i),
                                   bytesPerRow: target.dimension == .d1 ? 0 : write.span.row,
                                   bytesPerImage: extent.depth > 1 ? write.span.image : 0)
            }
        }
    }
}
#endif
