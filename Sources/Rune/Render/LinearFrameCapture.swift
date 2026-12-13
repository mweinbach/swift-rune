import Foundation
import RuneRef

/// A straight-alpha frame in extended linear sRGB. RGB components can
/// exceed one or be negative. Each array element is one RGBA pixel.
public struct LinearFramePixels: Sendable, Equatable {
    public var width: UInt32
    public var height: UInt32
    public var scale: Float
    public var rgba: [SIMD4<Float>]

    public init(width: UInt32, height: UInt32, scale: Float, rgba: [SIMD4<Float>]) {
        self.width = width
        self.height = height
        self.scale = scale
        self.rgba = rgba
    }

    public func pixel(_ x: UInt32, _ y: UInt32) -> SIMD4<Float>? {
        guard x < width, y < height else { return nil }
        let offset = UInt64(y) * UInt64(width) + UInt64(x)
        guard offset < UInt64(rgba.count) else { return nil }
        return rgba[Int(offset)]
    }

    public func pixelColor(_ x: UInt32, _ y: UInt32) -> Color? {
        guard let p = pixel(x, y) else { return nil }
        return Color(r: p.x, g: p.y, b: p.z, a: p.w)
    }
}

/// The callback's requested representation. A single surface readback
/// can serve both 8-bit and floating-point requests.
public enum CaptureKind: Sendable, Equatable {
    case srgb8
    case linearF32
}

public enum CapturedData: Sendable, Equatable {
    case srgb8(FramePixels)
    case linearF32(LinearFramePixels)

    func bytes() -> Result<FramePixels, CaptureError> {
        guard case .srgb8(let frame) = self else { return .failure(.failed("capture format mismatch")) }
        return .success(frame)
    }

    func linear() -> Result<LinearFramePixels, CaptureError> {
        guard case .linearF32(let frame) = self else { return .failure(.failed("capture format mismatch")) }
        return .success(frame)
    }
}

extension CaptureFormat {
    public init?(textureFormat: GpuTextureFormat) {
        switch textureFormat {
        case .rgba8Unorm: self = .rgba8Unorm
        case .rgba8UnormSrgb: self = .rgba8UnormSrgb
        case .bgra8Unorm: self = .bgra8Unorm
        case .bgra8UnormSrgb: self = .bgra8UnormSrgb
        case .rgb10a2Unorm: self = .rgb10a2Unorm
        case .rgba16Float: self = .rgba16Float
        default: return nil
        }
    }
}

extension FrameCapture {
    /// Check the complete mapped span before reserving memory. This also
    /// prevents an invalid crop from trapping on a 32-bit target.
    struct ReadRegion {
        let origin: Int
        let span: Int
        let rows: Int
        let count: Int

        init(length: Int, rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat,
             resultSize: Int) throws(CaptureError) {
            guard region.z != 0, region.w != 0 else { throw .emptyRect }
            let pixels = UInt64(region.z) * UInt64(region.w)
            guard pixels <= UInt64(Int.max / resultSize) else { throw .failed("capture buffer size overflow") }
            let bpp = UInt64(format.bytesPerPixel)
            guard let bytes = Int(exactly: UInt64(region.z) * bpp) else { throw .failed("capture row size overflow") }
            guard let x = Int(exactly: UInt64(region.x) * bpp) else { throw .failed("capture offset overflow") }
            let short = CaptureError.failed("mapped readback buffer shorter than expected")
            guard rowBytes >= 0 else { throw short }
            guard let y = Int(exactly: region.y), let h = Int(exactly: region.w) else {
                throw .failed("capture row offset overflow")
            }
            let (last, a) = y.addingReportingOverflow(h - 1)
            let (lastRow, b) = last.multipliedReportingOverflow(by: rowBytes)
            let (lastStart, c) = lastRow.addingReportingOverflow(x)
            guard !a, !b, !c else { throw .failed("capture row offset overflow") }
            guard bytes <= length, lastStart <= length - bytes,
                  h == 1 || (bytes <= rowBytes && x <= rowBytes - bytes) else { throw short }
            origin = y * rowBytes + x
            span = bytes
            rows = h
            count = Int(pixels)
        }
    }

    /// BGR10_XR is opaque. Code 384 means zero, 894 means one and both
    /// ends of the range carry extended-sRGB values outside normal gamut.
    static func decodeXr10Channel(_ raw: UInt32) -> Float {
        (Float(raw & 1023) - 384) / 510
    }

    static func unpackBgr10Xr(_ src: UnsafeBufferPointer<UInt8>, at i: Int) -> SIMD3<Float> {
        let value = UInt32(src[i]) | UInt32(src[i + 1]) << 8 |
            UInt32(src[i + 2]) << 16 | UInt32(src[i + 3]) << 24
        return SIMD3(decodeXr10Channel(value >> 20), decodeXr10Channel(value >> 10), decodeXr10Channel(value))
    }

    /// Extract a crop of premultiplied surface pixels without an intermediate
    /// 8-bit conversion. For RGBA16F, srgbBlend identifies gamma-encoded
    /// extended sRGB input. SDR textures carry their transfer in the format.
    public static func decodeRegionToStraightLinear(
        _ src: [UInt8], rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat,
        srgbBlend: Bool = false
    ) -> Result<[SIMD4<Float>], CaptureError> {
        src.withUnsafeBufferPointer {
            decodeLinear($0, rowBytes: rowBytes, region: region, format: format, srgbBlend: srgbBlend)
        }
    }

    static func decodeLinear(
        _ src: UnsafeBufferPointer<UInt8>, rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat,
        srgbBlend: Bool
    ) -> Result<[SIMD4<Float>], CaptureError> {
        let layout: ReadRegion
        do {
            layout = try ReadRegion(length: src.count, rowBytes: rowBytes, region: region,
                                    format: format, resultSize: MemoryLayout<SIMD4<Float>>.stride)
        } catch { return .failure(error) }
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(layout.count)
        for row in 0..<layout.rows {
            let start = layout.origin + row * rowBytes
            let end = start + layout.span
            switch format {
            case .rgba8Unorm, .bgra8Unorm, .rgba8UnormSrgb, .bgra8UnormSrgb:
                let red = format.isBGRA ? 2 : 0
                let blue = 2 - red
                let isSRGB = format.isSRGB
                for i in stride(from: start, to: end, by: 4) {
                    let a = src[i + 3]
                    if a == 0 { out.append(.zero); continue }
                    let alpha = Float(a) / 255
                    func decode(_ c: UInt8) -> Float {
                        if a == 255 { return CapturePixels.srgbDecodeTable[Int(c)] }
                        if isSRGB { return min(1, CapturePixels.srgbDecodeTable[Int(c)] / alpha) }
                        return Color.extendedSrgbDecode(min(1, Float(c) / Float(a)))
                    }
                    out.append(SIMD4(decode(src[i + red]), decode(src[i + 1]), decode(src[i + blue]), alpha))
                }
            case .rgba16Float:
                for i in stride(from: start, to: end, by: 8) {
                    func half(_ p: Int) -> Float { f16BitsToF32(UInt16(src[p]) | (UInt16(src[p + 1]) << 8)) }
                    let alpha = half(i + 6)
                    guard alpha > 0, alpha.isFinite else { out.append(.zero); continue }
                    func decode(_ index: Int) -> Float {
                        let value = half(index) / alpha
                        return srgbBlend ? Color.extendedSrgbDecode(value) : value
                    }
                    out.append(SIMD4(decode(i), decode(i + 2), decode(i + 4), alpha))
                }
            case .bgr10Xr:
                for i in stride(from: start, to: end, by: 4) {
                    let pixel = unpackBgr10Xr(src, at: i)
                    out.append(SIMD4(Color.extendedSrgbDecode(pixel.x),
                                     Color.extendedSrgbDecode(pixel.y),
                                     Color.extendedSrgbDecode(pixel.z), 1))
                }
            case .rgb10a2Unorm:
                for i in stride(from: start, to: end, by: 4) {
                    let value = UInt32(src[i]) | UInt32(src[i + 1]) << 8 |
                        UInt32(src[i + 2]) << 16 | UInt32(src[i + 3]) << 24
                    let pixel = CapturePixels.unpack10(value)
                    guard pixel.w > 0 else { out.append(.zero); continue }
                    func decode(_ c: Float) -> Float { Color.extendedSrgbDecode(min(1, c / pixel.w)) }
                    out.append(SIMD4(decode(pixel.x), decode(pixel.y), decode(pixel.z), pixel.w))
                }
            }
        }
        return .success(out)
    }

    static func decodeData(
        _ src: UnsafeBufferPointer<UInt8>, rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat,
        srgbBlend: Bool, scale: Float, kind: CaptureKind
    ) -> Result<CapturedData, CaptureError> {
        switch kind {
        case .srgb8:
            return decodeRegion(src, rowBytes: rowBytes, region: region, format: format, srgbBlend: srgbBlend).map {
                .srgb8(FramePixels(width: region.z, height: region.w, scale: scale, rgba: $0))
            }
        case .linearF32:
            return decodeLinear(src, rowBytes: rowBytes, region: region, format: format, srgbBlend: srgbBlend).map {
                .linearF32(LinearFramePixels(width: region.z, height: region.w, scale: scale, rgba: $0))
            }
        }
    }

    public static func captureCPUBufferData(
        _ bgra: [UInt8], size: (UInt32, UInt32), stride: Int, scale: Float,
        requests: [PendingFrameCapture], emit: (UInt64, Result<CapturedData, CaptureError>) -> Void
    ) {
        bgra.withUnsafeBufferPointer { source in
            for request in requests {
                let result = cropRect(request.rect, scale: scale, size: size).flatMap { region in
                    decodeData(source, rowBytes: stride, region: region, format: .bgra8Unorm,
                               srgbBlend: true, scale: scale, kind: request.kind)
                }
                emit(request.id, result)
            }
        }
    }
}

extension FramePixels {
    /// GL and reference display reads already contain straight sRGB.
    /// Avoid a second unpremultiply or an 8-bit premultiply round trip.
    func data(for kind: CaptureKind) -> Result<CapturedData, CaptureError> {
        guard pixelsRGBAByteLen(width, height) == rgba.count else { return .failure(.unsupportedFormat) }
        if kind == .srgb8 { return .success(.srgb8(self)) }
        let count = rgba.count / 4
        guard count <= Int.max / MemoryLayout<SIMD4<Float>>.stride else {
            return .failure(.failed("capture buffer size overflow"))
        }
        let table = CapturePixels.srgbDecodeTable
        var pixels: [SIMD4<Float>] = []
        pixels.reserveCapacity(count)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = rgba[i + 3]
            pixels.append(alpha == 0 ? .zero : SIMD4(table[Int(rgba[i])], table[Int(rgba[i + 1])],
                                                    table[Int(rgba[i + 2])], Float(alpha) / 255))
        }
        return .success(.linearF32(LinearFramePixels(width: width, height: height, scale: scale, rgba: pixels)))
    }
}

extension Runtime {
    func failPendingFrameCaptures(_ error: CaptureError) {
        for request in takeFrameCaptures() {
            answerCapturedData(id: request.id, result: .failure(error))
        }
    }

    func answerFrameReadback(_ raw: [UInt8], width: Int, height: Int,
                             format: CaptureFormat, srgbBlend: Bool) {
        guard hasPendingFrameCaptures else { return }
        guard let w = UInt32(exactly: width), let h = UInt32(exactly: height),
              width <= Int.max / format.bytesPerPixel else {
            failPendingFrameCaptures(.unsupportedFormat)
            return
        }
        let scale = max(pixelScale, 0.5)
        raw.withUnsafeBufferPointer { source in
            for request in takeFrameCaptures() {
                let result = FrameCapture.cropRect(request.rect, scale: scale, size: (w, h)).flatMap { region in
                    FrameCapture.decodeData(source, rowBytes: width * format.bytesPerPixel, region: region,
                                            format: format, srgbBlend: srgbBlend, scale: scale, kind: request.kind)
                }
                answerCapturedData(id: request.id, result: result)
            }
        }
    }

    /// Resolve captures against the final image, including any custom
    /// compositor. A wide target supplies straight, unquantized channels
    /// separately from the SDR preview.
    func answerRenderedCaptures(_ frame: Frame, linear: [Float]? = nil) {
        guard hasPendingFrameCaptures else { return }
        let scale = max(pixelScale, 0.5)
        for request in takeFrameCaptures() {
            let result = FrameCapture.renderedRegion(frame, scale: scale, rect: request.rect,
                                                     kind: request.kind, linear: linear)
            answerCapturedData(id: request.id, result: result)
        }
    }
}

extension FrameCapture {
    static func renderedRegion(_ frame: Frame, scale: Float, rect: SIMD4<Float>?, kind: CaptureKind,
                               linear: [Float]?) -> Result<CapturedData, CaptureError> {
        guard let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height),
              pixelsRGBAByteLen(width, height) == frame.rgba.count else { return .failure(.unsupportedFormat) }
        return cropRect(rect, scale: scale, size: (width, height)).flatMap { box in
            let w = Int(box.z), h = Int(box.w), x = Int(box.x), y = Int(box.y)
            if kind == .linearF32, let linear {
                guard linear.count == frame.rgba.count else { return .failure(.unsupportedFormat) }
                var pixels: [SIMD4<Float>] = []
                pixels.reserveCapacity(w * h)
                for row in y..<(y + h) {
                    let start = (row * frame.width + x) * 4
                    for i in stride(from: start, to: start + w * 4, by: 4) {
                        pixels.append(SIMD4(linear[i], linear[i + 1], linear[i + 2], linear[i + 3]))
                    }
                }
                return .success(.linearF32(LinearFramePixels(width: box.z, height: box.w, scale: scale, rgba: pixels)))
            }
            var bytes = [UInt8]()
            if box.z == width && box.w == height {
                bytes = frame.rgba
            } else {
                bytes.reserveCapacity(w * h * 4)
                for row in y..<(y + h) {
                    let start = (row * frame.width + x) * 4
                    bytes.append(contentsOf: frame.rgba[start..<(start + 4 * w)])
                }
            }
            return FramePixels(width: box.z, height: box.w, scale: scale, rgba: bytes).data(for: kind)
        }
    }
}

extension Tx {
    /// Requests the next frame in extended linear sRGB. On wide-gamut
    /// surfaces this retains out-of-gamut colors and HDR highlights.
    public mutating func captureFrameLinear<S>(
        _ onResult: @escaping (inout S, Result<LinearFramePixels, CaptureError>, inout Tx) -> Void
    ) {
        pushLinearFrameCapture(nil, onResult)
    }

    /// Crop in window points, rounded outward to whole device pixels.
    public mutating func captureFrameRectLinear<S>(
        _ rect: SIMD4<Float>,
        _ onResult: @escaping (inout S, Result<LinearFramePixels, CaptureError>, inout Tx) -> Void
    ) {
        pushLinearFrameCapture(rect, onResult)
    }

    public mutating func captureFrameRectLinear<S>(
        x: Float, y: Float, width: Float, height: Float,
        _ onResult: @escaping (inout S, Result<LinearFramePixels, CaptureError>, inout Tx) -> Void
    ) {
        pushLinearFrameCapture(SIMD4(x, y, width, height), onResult)
    }

    private mutating func pushLinearFrameCapture<S>(
        _ rect: SIMD4<Float>?,
        _ onResult: @escaping (inout S, Result<LinearFramePixels, CaptureError>, inout Tx) -> Void
    ) {
        let invoke: CaptureRegistry.FrameCallback = { box, result, tx in
            guard var state = box as? S else { return false }
            onResult(&state, result.flatMap { $0.linear() }, &tx)
            box = state
            return true
        }
        CaptureRegistry.enqueue(.frame(rect: rect, kind: .linearF32, invoke: invoke), into: &self)
    }
}
