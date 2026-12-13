import Foundation

/// The bridge transfers only immutable frame data. The Java Image and its
/// direct buffers may be released as soon as the worker has copied the planes.
public enum AndroidFramePixels: Sendable {
    case yuv420(y: Data, yRowStride: Int, u: Data, uRowStride: Int, uPixelStride: Int,
                v: Data, vRowStride: Int, vPixelStride: Int)
    case rgba8(data: Data, rowStride: Int)
}

public struct AndroidDecodedFrame: Sendable {
    public let width: UInt32
    public let height: UInt32
    public let rotationDegrees: Int32
    public let ptsUs: Int64
    public let color: SurfaceColorInfo
    public let fullRange: Bool
    public let pixels: AndroidFramePixels

    public init(
        width: UInt32, height: UInt32, rotationDegrees: Int32 = 0, ptsUs: Int64 = 0,
        color: SurfaceColorInfo = .bt709, fullRange: Bool = false, pixels: AndroidFramePixels
    ) {
        self.width = width
        self.height = height
        self.rotationDegrees = rotationDegrees
        self.ptsUs = ptsUs
        self.color = color
        self.fullRange = fullRange
        self.pixels = pixels
    }

    public var orientation: Orient { AndroidMedia.orientation(degrees: rotationDegrees) }
    public var presentationTime: Double { AndroidMedia.seconds(ptsUs) ?? 0 }

    /// Convert I420, NV12, NV21 or arbitrary YUV_420_888 chroma strides
    /// directly to the tightly packed surface format. Each chroma plane starts
    /// at its first sample, including when two views refer to interleaved data.
    public func byteFrame() throws -> ByteFrame {
        let (width, height) = try AndroidMedia.validateFrameDimensions(width: width, height: height)
        var output: Data
        var info = color
        switch pixels {
        case .rgba8(let data, let stride):
            try AndroidMedia.checkPlaneBounds(
                "RGBA", length: data.count, columns: width * 4, rows: height, rowStride: stride, pixelStride: 1
            )
            output = Data(count: width * height * 4)
            output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
                data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                    for y in 0..<height {
                        for x in 0..<width {
                            let src = y * stride + x * 4
                            let dst = (y * width + x) * 4
                            destination[dst] = source[src + 2]
                            destination[dst + 1] = source[src + 1]
                            destination[dst + 2] = source[src]
                            destination[dst + 3] = source[src + 3]
                        }
                    }
                }
            }
        case let .yuv420(y, sy, u, su, pu, v, sv, pv):
            try AndroidMedia.checkPlaneBounds(
                "Y", length: y.count, columns: width, rows: height, rowStride: sy, pixelStride: 1
            )
            let cw = (width + 1) / 2, ch = (height + 1) / 2
            try AndroidMedia.checkPlaneBounds("U", length: u.count, columns: cw, rows: ch, rowStride: su, pixelStride: pu)
            try AndroidMedia.checkPlaneBounds("V", length: v.count, columns: cw, rows: ch, rowStride: sv, pixelStride: pv)
            output = Data(count: width * height * 4)
            let transform = Transform(matrix: color.matrix, fullRange: fullRange)
            output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                y.withUnsafeBytes { (ys: UnsafeRawBufferPointer) in
                    u.withUnsafeBytes { (us: UnsafeRawBufferPointer) in
                        v.withUnsafeBytes { (vs: UnsafeRawBufferPointer) in
                            for j in 0..<height {
                                let uRow = (j / 2) * su, vRow = (j / 2) * sv
                                for i in 0..<width {
                                    transform.write(
                                        y: ys[j * sy + i], u: us[uRow + (i / 2) * pu], v: vs[vRow + (i / 2) * pv],
                                        into: out, offset: (j * width + i) * 4
                                    )
                                }
                            }
                        }
                    }
                }
            }
            // The YUV matrix has already been applied. The transfer curve and
            // gamut remain encoded and are resolved by the native renderer.
            info.matrix = .bt709
        }
        return try ByteFrame(width: self.width, height: self.height, format: .bgra, color: info, planes: [output])
    }

    private struct Transform {
        let redV: Float
        let greenU: Float
        let greenV: Float
        let blueU: Float
        let yOffset: Float
        let yRange: Float
        let chromaRange: Float

        init(matrix: SurfaceMatrix, fullRange: Bool) {
            let (kr, kb) = matrix.redAndBlueWeights
            let kg = 1 - kr - kb
            redV = 2 * (1 - kr)
            greenU = -2 * kb * (1 - kb) / kg
            greenV = -2 * kr * (1 - kr) / kg
            blueU = 2 * (1 - kb)
            yOffset = fullRange ? 0 : 16
            yRange = fullRange ? 255 : 219
            chromaRange = fullRange ? 255 : 224
        }

        @inline(__always)
        func write(y: UInt8, u: UInt8, v: UInt8, into out: UnsafeMutableRawBufferPointer, offset: Int) {
            let luma = (Float(y) - yOffset) / yRange
            let cb = (Float(u) - 128) / chromaRange
            let cr = (Float(v) - 128) / chromaRange
            out[offset] = UInt8((max(0, min(1, luma + blueU * cb)) * 255).rounded())
            out[offset + 1] = UInt8((max(0, min(1, luma + greenU * cb + greenV * cr)) * 255).rounded())
            out[offset + 2] = UInt8((max(0, min(1, luma + redV * cr)) * 255).rounded())
            out[offset + 3] = 255
        }
    }
}

public struct AndroidMediaError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
}

/// Shared admission checks for a JNI packet and for custom Android decoders.
public enum AndroidMedia {
    public static let maxVideoDimension: UInt32 = 16_384
    public static let maxFramePixels = 33_554_432
    public static let maxFrameBytes = maxFramePixels * 4

    @discardableResult
    public static func validateFrameDimensions(width: UInt32, height: UInt32) throws -> (Int, Int) {
        guard width > 0, height > 0 else { throw AndroidMediaError("decoded video frame has zero dimensions") }
        guard width <= maxVideoDimension, height <= maxVideoDimension else {
            throw AndroidMediaError("decoded video frame \(width)×\(height) exceeds the dimension limit")
        }
        guard Int(width) * Int(height) <= maxFramePixels else {
            throw AndroidMediaError("decoded video frame \(width)×\(height) exceeds the pixel limit")
        }
        return (Int(width), Int(height))
    }

    public static func checkPlaneBounds(
        _ plane: String, length: Int, columns: Int, rows: Int, rowStride: Int, pixelStride: Int
    ) throws {
        guard length >= 0, columns >= 0, rows >= 0 else { throw AndroidMediaError("negative \(plane) geometry") }
        guard columns > 0, rows > 0 else { return }
        guard pixelStride > 0, rowStride > 0 else { throw AndroidMediaError("invalid \(plane) stride") }
        let (last, overflow) = (columns - 1).multipliedReportingOverflow(by: pixelStride)
        guard !overflow, last < rowStride else { throw AndroidMediaError("\(plane) row stride is too small") }
        let (base, badBase) = (rows - 1).multipliedReportingOverflow(by: rowStride)
        guard !badBase, base < length, last < length - base else {
            throw AndroidMediaError("\(plane) plane is too small")
        }
    }

    public static func colorInfoFromMediaFormat(
        standard: Int32, range: Int32, transfer: Int32
    ) -> (fullRange: Bool, color: SurfaceColorInfo) {
        let matrix: SurfaceMatrix = switch standard {
        case 2, 4: .bt601
        case 6: .bt2020
        default: .bt709
        }
        let curve: SurfaceTransfer = switch transfer {
        case 1: .linear
        case 6: .pq
        case 7: .hlg
        default: .bt709
        }
        return (range == 1, .init(matrix: matrix, transfer: curve, gamut: matrix == .bt2020 ? .bt2020 : .srgb))
    }
}
