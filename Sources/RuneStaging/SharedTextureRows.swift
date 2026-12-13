/// Full-width, single-slice migration. A partial destination row cannot be
/// safely declared initialized. Keep scratch memory bounded even for a tall atlas.
package struct SharedTextureRows: Equatable, Sendable {
    package static let byteLimit = 65_536
    package let width: Int
    package let destinationHeight: Int
    package let copied: Int
    package let rowBytes: Int

    package init?(sourceWidth: Int, sourceHeight: Int, destinationWidth: Int, destinationHeight: Int,
                  bytesPerPixel: Int, rows: Int) {
        guard sourceWidth >= destinationWidth, destinationWidth > 0, destinationHeight > 0,
              sourceHeight > 0, rows > 0, bytesPerPixel > 0 else { return nil }
        let (pitch, overflow) = destinationWidth.multipliedReportingOverflow(by: bytesPerPixel)
        guard !overflow, pitch <= Self.byteLimit else { return nil }
        self.width = destinationWidth
        self.destinationHeight = destinationHeight
        self.copied = min(sourceHeight, destinationHeight, rows)
        self.rowBytes = pitch
    }

    package func transfer(
        initialized: Bool,
        read: (_ offset: Int, _ count: Int, _ data: UnsafeMutableRawPointer) -> Void,
        write: (_ offset: Int, _ count: Int, _ data: UnsafeRawPointer) -> Void
    ) {
        let batch = min(destinationHeight, Self.byteLimit / rowBytes)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: batch * rowBytes, alignment: 64)
        defer { scratch.deallocate() }
        var y = 0
        if initialized {
            while y < copied {
                let n = min(copied - y, batch)
                read(y, n, scratch)
                write(y, n, scratch)
                y += n
            }
        }
        if y < destinationHeight {
            scratch.initializeMemory(as: UInt8.self, repeating: 0, count: batch * rowBytes)
            while y < destinationHeight {
                let n = min(destinationHeight - y, batch)
                write(y, n, scratch)
                y += n
            }
        }
    }
}

#if canImport(Metal)
@preconcurrency import Metal

extension SharedTextureRows {
    package init?(source: MTLTexture, destination: MTLTexture, bytesPerPixel: Int, rows: Int) {
        guard source !== destination, source.device === destination.device,
              source.storageMode == .shared, destination.storageMode == .shared,
              source.sampleCount == 1, destination.sampleCount == 1,
              source.textureType == .type2D || source.textureType == .type2DArray,
              destination.textureType == .type2D || destination.textureType == .type2DArray,
              source.pixelFormat == destination.pixelFormat else { return nil }
        // Exact Metal ABI families for ordinary color textures only. Skip
        // compressed and XR formats and never trust a caller's undersized row.
        let expected: Int
        switch source.pixelFormat.rawValue {
        case 1, 10...14: expected = 1
        case 20...25, 30...34, 40...43: expected = 2
        case 53...55, 60...65, 70...74, 80, 81, 90...94: expected = 4
        case 103...105, 110...115: expected = 8
        case 123...125: expected = 16
        default: return nil
        }
        guard expected == bytesPerPixel else { return nil }
        self.init(sourceWidth: source.width, sourceHeight: source.height,
                  destinationWidth: destination.width, destinationHeight: destination.height,
                  bytesPerPixel: bytesPerPixel, rows: rows)
    }

    package func transfer(from source: MTLTexture, to destination: MTLTexture, initialized: Bool) {
        transfer(initialized: initialized) { y, count, destination in
            source.getBytes(destination, bytesPerRow: rowBytes, bytesPerImage: 0,
                            from: MTLRegionMake2D(0, y, width, count), mipmapLevel: 0, slice: 0)
        } write: { y, count, data in
            destination.replace(region: MTLRegionMake2D(0, y, width, count), mipmapLevel: 0, slice: 0,
                                withBytes: data, bytesPerRow: rowBytes, bytesPerImage: 0)
        }
    }
}
#endif
