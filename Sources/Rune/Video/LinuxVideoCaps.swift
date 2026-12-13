#if os(Linux) && canImport(CRuneMedia)
import CRuneMedia
import Foundation

/// A mapped GStreamer sample can span multiple buffers. Its GstVideoMeta
/// supplies the plane offsets and signed strides. Copy only visible rows
/// before the native callback unmaps the frame.
internal enum LinuxVideoCaps {
    enum Format: String { case bgra = "BGRA", rgba = "RGBA", nv12 = "NV12" }

    static func colorimetry(_ raw: String?, format: Format) -> (full: Bool, color: SurfaceColorInfo) {
        let defaults: (Bool, SurfaceColorInfo) = format == .nv12 ? (false, .bt709) : (true, .srgb)
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return defaults }
        switch raw {
        case "bt601": return (false, .bt601)
        case "bt709", "smpte240m": return (false, .bt709)
        case "bt2020", "bt2020-10": return (false, .init(matrix: .bt2020, transfer: .bt709, gamut: .bt2020))
        case "bt2100-pq": return (false, .init(matrix: .bt2020, transfer: .pq, gamut: .bt2020))
        case "bt2100-hlg": return (false, .init(matrix: .bt2020, transfer: .hlg, gamut: .bt2020))
        case "srgb", "sRGB": return (true, .srgb)
        default: break
        }
        let fields = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return defaults }
        let range = UInt32(fields[0])
        let full = range == 1 || (range != 2 && defaults.0)
        var color = defaults.1
        switch UInt32(fields[1]) {
        case 2, 4: color.matrix = .bt601
        case 1, 3: color.matrix = .bt709
        case 6: color.matrix = .bt2020
        default: break
        }
        switch UInt32(fields[2]) {
        case 1: color.transfer = .linear
        case 5, 11, 13, 15: color.transfer = .bt709
        case 6: color.transfer = .srgb
        case 14: color.transfer = .pq
        case 16: color.transfer = .hlg
        default: break
        }
        switch UInt32(fields[3]) {
        case 1: color.gamut = .srgb
        case 7: color.gamut = .bt2020
        case 10, 11, 12: color.gamut = .displayP3
        default: break
        }
        return (full, color)
    }

    struct Plane {
        let first: UnsafePointer<UInt8>
        let stride, rowBytes, height: Int

        init(_ input: RuneGstPlane, rowBytes: Int, height: Int) throws {
            let stride = Int(input.stride)
            guard let base = input.base, input.offset >= 0, rowBytes > 0, input.length >= rowBytes,
                  height > 0, height <= 16_384, stride.magnitude >= rowBytes else {
                throw NativeSurfaceError.importFailed("invalid GStreamer video plane dimensions or stride")
            }
            let (tail, overflow) = stride.multipliedReportingOverflow(by: height - 1)
            let (last, wrapped) = input.offset.addingReportingOverflow(tail)
            guard !overflow, !wrapped, last >= 0, max(last, input.offset) <= input.length - rowBytes else {
                throw NativeSurfaceError.importFailed("GStreamer video plane exceeds its mapped buffer")
            }
            self.first = base + input.offset
            self.stride = stride
            self.rowBytes = rowBytes
            self.height = height
        }

        func copy(mirrored: Bool, unit: Int, swapRB: Bool = false) -> Data {
            if !mirrored && !swapRB && stride == rowBytes {
                return Data(bytes: first, count: rowBytes * height)
            }
            var output = Data(count: rowBytes * height)
            output.withUnsafeMutableBytes { raw in
                let base = raw.bindMemory(to: UInt8.self).baseAddress!
                for row in 0..<height {
                    let src = first + row * stride
                    let dst = base + row * rowBytes
                    if !mirrored && !swapRB {
                        dst.update(from: src, count: rowBytes)
                        continue
                    }
                    for index in Swift.stride(from: 0, to: rowBytes, by: unit) {
                        let source = mirrored ? rowBytes - unit - index : index
                        if swapRB {
                            dst[index] = src[source + 2]
                            dst[index + 1] = src[source + 1]
                            dst[index + 2] = src[source]
                            dst[index + 3] = src[source + 3]
                        } else {
                            (dst + index).update(from: src + source, count: unit)
                        }
                    }
                }
            }
            return output
        }
    }

    static func unpack(_ picture: RuneGstPicture) throws -> ByteFrame {
        let width = picture.width, height = picture.height
        guard width > 0 && height > 0 && width <= 16_384 && height <= 16_384 else {
            throw NativeSurfaceError.dimensionsOutOfRange(width: width, height: height)
        }
        guard let name = picture.format, let format = Format(rawValue: String(cString: name)) else {
            throw NativeSurfaceError.importFailed("unsupported GStreamer video format")
        }
        let info = colorimetry(picture.colorimetry.map(String.init(cString:)), format: format)
        let w = Int(width), h = Int(height), mirrored = picture.mirrored != 0
        if format != .nv12 {
            let plane = try Plane(picture.primary, rowBytes: w * 4, height: h)
            return try ByteFrame(width: width, height: height, format: .bgra, color: info.color,
                                 planes: [plane.copy(mirrored: mirrored, unit: 4, swapRB: format == .rgba)])
        }
        let luma = try Plane(picture.primary, rowBytes: w, height: h)
        let chroma = try Plane(picture.chroma, rowBytes: ((w + 1) / 2) * 2, height: (h + 1) / 2)
        let nv12: SurfacePixelFormat = info.full ? .nv12Full : .nv12Video
        if w.isMultiple(of: 2) && h.isMultiple(of: 2) {
            let planes = [luma.copy(mirrored: mirrored, unit: 1), chroma.copy(mirrored: mirrored, unit: 2)]
            return try ByteFrame(width: width, height: height, format: nv12, color: info.color, planes: planes)
        }

        // NativeSurface requires even dimensions for NV12. Convert the
        // matrix and range here, leaving transfer and gamut to the shader.
        var pixels = Data(count: w * h * 4)
        pixels.withUnsafeMutableBytes { out in
            for row in 0..<h {
                let y = luma.first + row * luma.stride
                let uv = chroma.first + (row / 2) * chroma.stride
                for col in 0..<w {
                    let x = mirrored ? w - col - 1 : col
                    let u = (x / 2) * 2
                    let rgb = info.color.ycbcr(y: Float(y[x]), cb: Float(uv[u]), cr: Float(uv[u + 1]), format: nv12)
                    func byte(_ x: Float) -> UInt8 { UInt8((min(1, max(0, x)) * 255).rounded()) }
                    let pixel = SIMD4(byte(rgb.z), byte(rgb.y), byte(rgb.x), UInt8(255))
                    out.storeBytes(of: pixel, toByteOffset: (row * w + col) * 4, as: SIMD4<UInt8>.self)
                }
            }
        }
        let color = SurfaceColorInfo(matrix: .bt709, transfer: info.color.transfer, gamut: info.color.gamut)
        return try ByteFrame(width: width, height: height, format: .bgra, color: color, planes: [pixels])
    }

    struct Delivery {
        var frame: ByteFrame?
        var failure: (any Error)?

        mutating func pull(_ handle: OpaquePointer, time: Double?, error: inout [CChar]) -> Int32 {
            let size = error.count
            return withUnsafeMutablePointer(to: &self) { context in
                rune_gst_frame(handle, time ?? -1, { opaque, picture in
                    guard let opaque, let picture else { return 0 }
                    let delivery = opaque.assumingMemoryBound(to: Delivery.self)
                    do {
                        delivery.pointee.frame = try LinuxVideoCaps.unpack(picture.pointee)
                        return 1
                    } catch {
                        delivery.pointee.failure = error
                        return 0
                    }
                }, context, &error, size)
            }
        }
    }
}
#endif
