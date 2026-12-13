import Foundation
#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
#endif

extension NativeSurfaceVideoFrame {
    /// Returns immutable, tightly packed source planes in their original encoding.
    internal func bytePlanes() throws -> [Data] {
        switch source {
        #if os(WASI)
        case .webVideo, .webExternal:
            // This is a DOM element identifier, with pixels owned by the page until GPU import.
            throw NativeSurfaceError.importFailed("Browser video frames require a web texture import")
        #endif
        case .bytes(let bytes):
            guard size == (bytes.width, bytes.height), format == bytes.format else {
                throw NativeSurfaceError.importFailed("byte surface size or format differs from its frame")
            }
            return bytes.planes
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer:
            throw NativeSurfaceError.importFailed("AHardwareBuffer needs an Android EGL image importer")
        #endif
        case .dmabuf(let buf):
            guard size == buf.size, format == buf.format else {
                throw NativeSurfaceError.importFailed("dmabuf surface size or format differs from its frame")
            }
            return try buf.readLinearPlanes()
        #if os(Windows)
        case .shared(let frame):
            guard size == frame.texture.size, format == frame.texture.format else {
                throw NativeSurfaceError.importFailed("shared surface size or format differs from its frame")
            }
            return try frame.bytePlanes()
        #if canImport(CRuneMedia)
        case .decoded(let picture):
            guard size == (picture.width, picture.height), format == picture.format else {
                throw NativeSurfaceError.importFailed("decoded surface size or format differs from its frame")
            }
            return try picture.bytePlanes()
        #endif
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(let source):
            try source.producerFence?.requireReadyForCPU()
            let buffer = source.cvBuffer
            let planar = format.isBiplanar
            guard size == source.size, format == (try source.surfaceFormat()),
                  CVPixelBufferGetPlaneCount(buffer) == (planar ? 2 : 0) else {
                throw NativeSurfaceError.importFailed("CoreVideo surface size or format differs from its frame")
            }
            if planar && (size.0 % 2 != 0 || size.1 % 2 != 0) {
                throw NativeSurfaceError.oddNv12Dimensions(width: size.0, height: size.1)
            }
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                throw NativeSurfaceError.importFailed("CoreVideo surface could not be mapped")
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return try (0..<(planar ? 2 : 1)).map { index in
                let ptr = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, index) : CVPixelBufferGetBaseAddress(buffer)
                guard let ptr else { throw NativeSurfaceError.importFailed("CoreVideo surface plane is unavailable") }
                let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, index) : CVPixelBufferGetBytesPerRow(buffer)
                let rowBytes = Int(size.0) * format.rowBytesPerPixel
                let height = Int(size.1) / (index == 0 ? 1 : 2)
                let rows = planar ? CVPixelBufferGetHeightOfPlane(buffer, index) : CVPixelBufferGetHeight(buffer)
                guard rowBytes <= stride, height <= rows else {
                    throw NativeSurfaceError.importFailed("undersized CoreVideo surface plane")
                }
                if rowBytes == stride { return Data(bytes: ptr, count: rowBytes * height) }
                var result = Data(count: rowBytes * height)
                result.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                    for row in 0..<height {
                        dst.baseAddress!.advanced(by: row * rowBytes).copyMemory(from: ptr.advanced(by: row * stride), byteCount: rowBytes)
                    }
                }
                return result
            }
        #endif
        }
    }
}

/// Samples the original planes with the same texel centers and transfer order as surface.frag.
internal struct SurfacePlaneSampler: Sendable {
    private struct Plane: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let channels: Int
        let wordSamples: Bool

        func texel(x: Int, y: Int) -> SIMD4<Float> {
            let component = (y * width + x) * channels
            if wordSamples {
                let i = data.startIndex + component * 2
                func word(_ offset: Int) -> UInt32 {
                    UInt32(data[i + offset]) | (UInt32(data[i + offset + 1]) << 8)
                }
                if channels == 4 {
                    return SIMD4(unpackSurfaceF16(word(0)), unpackSurfaceF16(word(2)),
                                 unpackSurfaceF16(word(4)), unpackSurfaceF16(word(6)))
                }
                return SIMD4(Float(word(0)), channels == 2 ? Float(word(2)) : 0, 0, 1)
            }
            let index = data.startIndex + component
            let r = Float(data[index])
            if channels == 1 { return SIMD4(r, 0, 0, 255) }
            let g = Float(data[index + 1])
            if channels == 2 { return SIMD4(r, g, 0, 255) }
            return SIMD4(r, g, Float(data[index + 2]), Float(data[index + 3]))
        }

        func bilinear(_ uv: SIMD2<Float>) -> SIMD4<Float> {
            let fx = min(max(uv.x * Float(width) - 0.5, 0), Float(width - 1))
            let fy = min(max(uv.y * Float(height) - 0.5, 0), Float(height - 1))
            let x = Int(fx), y = Int(fy)
            let nextX = min(x + 1, width - 1), nextY = min(y + 1, height - 1)
            let tx = fx - Float(x), ty = fy - Float(y)
            let a = texel(x: x, y: y), b = texel(x: x, y: nextY)
            let top = a + (texel(x: nextX, y: y) - a) * tx
            let bottom = b + (texel(x: nextX, y: nextY) - b) * tx
            return top + (bottom - top) * ty
        }
        func nearest(_ uv: SIMD2<Float>) -> SIMD4<Float> {
            let x = Int(min(max((uv.x * Float(width)).rounded(.down), 0), Float(width - 1)))
            let y = Int(min(max((uv.y * Float(height)).rounded(.down), 0), Float(height - 1)))
            return texel(x: x, y: y)
        }
    }

    private let first: Plane
    private let retainedFrame: (any VideoFrameHandle)?
    private let crop: CropRect
    private let chroma: Plane?
    private let format: SurfacePixelFormat
    private let color: SurfaceColorInfo
    private let hdr: SIMD4<Float>
    private let srgbBlend: Bool
    private let filter: ImageFilter

    init(frame: NativeSurfaceVideoFrame, srgbBlend: Bool, filter: ImageFilter = .linear,
         edrHeadroom: Float = 1) throws {
        retainedFrame = frame.handle
        crop = frame.crop
        let planes = try frame.bytePlanes()
        let width = Int(frame.size.0), height = Int(frame.size.1)
        let expected = try frame.format.planeByteSizes(width: frame.size.0, height: frame.size.1)
        guard planes.map(\.count) == expected else {
            throw NativeSurfaceError.importFailed("source plane sizes differ from the frame format")
        }
        let planar = frame.format.isBiplanar
        let words = frame.format.isP010 || frame.format == .rgba16Float
        first = Plane(data: planes[0], width: width, height: height, channels: planar ? 1 : 4, wordSamples: words)
        chroma = planar ? Plane(data: planes[1], width: width / 2, height: height / 2,
                                channels: 2, wordSamples: words) : nil
        format = frame.format
        color = frame.color
        hdr = SurfaceHDR.uniform(transfer: color.transfer, peakNits: frame.hdrPeakNits,
                                 headroom: srgbBlend ? 1 : edrHeadroom)
        self.srgbBlend = srgbBlend
        self.filter = filter
    }

    /// External textures skip transfer conversion for a packed RGB view
    /// and apply the descriptor's matrices for biplanar imports.
    func sampleExternal(_ uv: SIMD2<Float>, linear: Bool, descriptor: ExternalTextureDescriptor) -> SIMD4<Float> {
        let pixel = linear ? first.bilinear(uv) : first.nearest(uv)
        if let chroma {
            let pair = linear ? chroma.bilinear(uv) : chroma.nearest(uv)
            let divisor: Float = format.isP010 ? 65_535 : 255
            return SIMD4(descriptor.convertYCbCr(SIMD3(pixel.x, pair.x, pair.y) / divisor), 1)
        }
        if format == .rgba16Float { return pixel }
        let rgba = format == .bgra ? SIMD4(pixel.z, pixel.y, pixel.x, pixel.w) : pixel
        return rgba / 255
    }

    private func convert(_ primary: SIMD4<Float>, chroma: SIMD4<Float>?) -> SIMD4<Float> {
        let raw: SIMD3<Float>
        let alpha: Float
        if let chroma {
            raw = color.ycbcr(y: primary.x, cb: chroma.x, cr: chroma.y, format: format)
            alpha = 1
        } else {
            let scale: Float = format == .rgba16Float ? 1 : 255
            alpha = primary.w / scale
            let red = format == .bgra ? primary.z : primary.x
            let blue = format == .bgra ? primary.x : primary.z
            raw = SIMD3(red, primary.y, blue) / scale
        }
        return SIMD4(color.convert(raw, hdr: hdr, srgbBlend: srgbBlend) * alpha, alpha)
    }

    func sample(bufferPixel: SIMD2<Float>, displaySize: SIMD2<Float>, exact: Bool) -> SIMD4<Float> {
        guard bufferPixel.x.isFinite, bufferPixel.y.isFinite, displaySize.x.isFinite, displaySize.y.isFinite else { return .zero }
        if exact {
            let x = Int(min(max(bufferPixel.x, 0), Float(crop.width - 1))) + Int(crop.x)
            let y = Int(min(max(bufferPixel.y, 0), Float(crop.height - 1))) + Int(crop.y)
            return convert(first.texel(x: x, y: y), chroma: chroma?.texel(x: x / 2, y: y / 2))
        }
        let divisor = SIMD2(max(1, displaySize.x), max(1, displaySize.y))
        let uv = bufferPixel / divisor
        let size = SIMD2(Float(crop.width), Float(crop.height))
        let origin = SIMD2(Float(crop.x), Float(crop.y))
        let coded = SIMD2(Float(first.width), Float(first.height))
        func mapped(_ point: SIMD2<Float>) -> SIMD2<Float> {
            guard origin != .zero || size != coded else { return point }
            let pos = point * size
            return (origin + SIMD2(min(max(pos.x, 0.5), size.x - 0.5),
                                    min(max(pos.y, 0.5), size.y - 0.5))) / coded
        }
        if filter == .nearest {
            let coord = mapped(uv)
            return convert(first.nearest(coord), chroma: chroma?.nearest(coord))
        }
        let tapsX = Int(min(8, max(1, (size.x / divisor.x).rounded(.up))))
        let tapsY = Int(min(8, max(1, (size.y / divisor.y).rounded(.up))))
        var sum = SIMD4<Float>.zero
        for y in 0..<tapsY {
            for x in 0..<tapsX {
                let offset = SIMD2((Float(x) + 0.5) / Float(tapsX) - 0.5, (Float(y) + 0.5) / Float(tapsY) - 0.5)
                let coord = mapped(uv + offset / divisor)
                sum += convert(first.bilinear(coord), chroma: chroma?.bilinear(coord))
            }
        }
        return sum / Float(tapsX * tapsY)
    }
}
