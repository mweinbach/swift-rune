import Foundation
import RuneRef
#if canImport(Metal)
import Metal
#endif

// MARK: - Frame pixel readback (`crates/rune/src/frame/capture.rs`, `a06ef8f49`)
//
// A handler or `Runtime.update` queues a capture on `Tx` (`captureFrame` / `captureFrameRect`).
// The next rendered frame copies its pixels and delivers straight sRGB RGBA8 `FramePixels` on a
// later frame. Headless runtimes answer on the CPU painter right after the frame builds; a live
// host that reads back its presented GPU texture marks itself `captureHosted` and answers with
// `takeFrameCaptures()` / `MetalFrameCaptureBatch` / `answerFrameCapture(id:result:)`.

/// Pixels read back from a rendered frame (`Tx.captureFrame`, `Tx.captureFrameRect`; `FramePixels`).
public struct FramePixels: Sendable, Equatable {
    /// Width in physical (device) pixels.
    public var width: UInt32
    /// Height in physical (device) pixels.
    public var height: UInt32
    /// Device pixels per window point (`Float(width) / scale` is the logical width).
    public var scale: Float
    /// Tightly packed straight (not premultiplied) sRGB RGBA8 bytes (`width * height * 4`).
    public var rgba: [UInt8]

    public init(width: UInt32, height: UInt32, scale: Float, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.scale = scale
        self.rgba = rgba
    }

    /// Encodes these pixels as an 8-bit RGBA sRGB PNG, or `nil` when dimensions are empty or
    /// `rgba.count != width * height * 4` (`FramePixels::to_png`).
    public func toPNG() -> Data? {
        guard width > 0, height > 0, pixelsRGBAByteLen(width, height) == rgba.count else { return nil }
        return try? PortablePNG.encode(width: Int(width), height: Int(height), rgba: rgba)
    }

    /// These pixels as a `Pixels` handle (shares the byte buffer; `Pixels::from_rgba`).
    public func toPixels() -> Pixels {
        Pixels.fromRGBA(width: width, height: height, rgba: rgba)
    }
}

/// Why a `Tx.captureFrame` or `Tx.captureFrameRect` request did not return pixels (`CaptureError`).
public enum CaptureError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The requested crop rectangle was empty, non-finite, or outside the rendered frame.
    case emptyRect
    /// The window or surface closed before the captured frame finished.
    case windowClosed
    /// The surface cannot be copied on this device (framebuffer-only / lacks `COPY_SRC`).
    case unsupportedSurface
    /// The rendered surface pixel format cannot be converted to RGBA8.
    case unsupportedFormat
    /// The GPU device was lost before the readback completed.
    case deviceLost
    /// Readback failed for another platform or driver reason.
    case failed(String)

    public var description: String {
        switch self {
        case .emptyRect: return "capture rectangle is empty or outside the frame"
        case .windowClosed: return "window closed before frame capture completed"
        case .unsupportedSurface: return "surface does not support pixel readback"
        case .unsupportedFormat: return "surface pixel format is unsupported for capture"
        case .deviceLost: return "GPU device was lost during frame capture"
        case .failed(let why): return "frame capture failed: \(why)"
        }
    }
}

/// One pending capture waiting for the next rendered frame (`PendingCapture`).
public struct PendingFrameCapture: Sendable, Equatable {
    public let id: UInt64
    /// `[x, y, width, height]` in window points, or `nil` for the whole frame.
    public let rect: SIMD4<Float>?

    public let kind: CaptureKind

    public init(id: UInt64, rect: SIMD4<Float>?) {
        // Swift 6.4 on x86-64 can misalign the optional SIMD temporary
        // returned by a delegating initializer in debug builds.
        self.id = id
        self.rect = rect
        self.kind = .srgb8
    }

    public init(id: UInt64, rect: SIMD4<Float>?, kind: CaptureKind) {
        self.kind = kind
        self.id = id
        self.rect = rect
    }
}

/// Pixel formats Rune decodes to straight sRGB RGBA8 (`bytes_per_pixel` formats).
public enum CaptureFormat: Sendable, Equatable {
    case rgba8Unorm
    case rgba8UnormSrgb
    case bgra8Unorm
    case bgra8UnormSrgb
    case rgb10a2Unorm
    case rgba16Float
    /// Raw BGR10_XR and BGR10_XR_sRGB memory has one shared transfer.
    case bgr10Xr

    /// Bytes per pixel (`bytes_per_pixel`).
    public var bytesPerPixel: Int {
        switch self {
        case .rgba16Float: return 8
        default: return 4
        }
    }

    var isSRGB: Bool { self == .rgba8UnormSrgb || self == .bgra8UnormSrgb }
    var isBGRA: Bool { self == .bgra8Unorm || self == .bgra8UnormSrgb }

    #if canImport(Metal)
    /// The capture format for a Metal texture format, or `nil` when unsupported.
    public init?(_ format: MTLPixelFormat) {
        if format.compactWideColor != nil { self = .bgr10Xr; return }
        switch format {
        case .rgba8Unorm: self = .rgba8Unorm
        case .rgba8Unorm_srgb: self = .rgba8UnormSrgb
        case .bgra8Unorm: self = .bgra8Unorm
        case .bgra8Unorm_srgb: self = .bgra8UnormSrgb
        case .rgb10a2Unorm: self = .rgb10a2Unorm
        case .rgba16Float: self = .rgba16Float
        default: return nil
        }
    }
    #endif
}

public enum FrameCapture {
    /// Resolves an optional points `rect` (`[x, y, width, height]`) to whole device pixels
    /// `[x, y, width, height]` clamped to `size`, rounding outward (`crop_rect`).
    public static func cropRect(_ rect: SIMD4<Float>?, scale: Float, size: (UInt32, UInt32)) -> Result<SIMD4<UInt32>, CaptureError> {
        guard size.0 > 0, size.1 > 0 else { return .failure(.emptyRect) }
        guard let r = rect else { return .success(SIMD4(0, 0, size.0, size.1)) }
        let (x, y, w, h) = (r.x, r.y, r.z, r.w)
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, scale.isFinite, scale > 0, w > 0, h > 0 else {
            return .failure(.emptyRect)
        }
        func clamp(_ v: Float, _ limit: UInt32) -> UInt32 {
            if v <= 0 { return 0 }
            if v >= Float(limit) { return limit }
            return UInt32(v)
        }
        let x0 = clamp((x * scale).rounded(.down), size.0)
        let y0 = clamp((y * scale).rounded(.down), size.1)
        let x1 = clamp(((x + w) * scale).rounded(.up), size.0)
        let y1 = clamp(((y + h) * scale).rounded(.up), size.1)
        guard x1 > x0, y1 > y0 else { return .failure(.emptyRect) }
        return .success(SIMD4(x0, y0, x1 - x0, y1 - y0))
    }

    /// Extracts `region` (`[x, y, w, h]` in pixels) from a premultiplied frame buffer with stride
    /// `rowBytes` and pixel `format`, converting to tightly packed straight sRGB RGBA8
    /// (`decode_region_to_straight_rgba`).
    public static func decodeRegionToStraightRGBA(
        _ src: [UInt8], rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat
    ) -> Result<[UInt8], CaptureError> {
        decodeRegionToStraightRGBA(src, rowBytes: rowBytes, region: region, format: format, srgbBlend: false)
    }

    public static func decodeRegionToStraightRGBA(
        _ src: [UInt8], rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat, srgbBlend: Bool
    ) -> Result<[UInt8], CaptureError> {
        src.withUnsafeBufferPointer {
            decodeRegion($0, rowBytes: rowBytes, region: region, format: format, srgbBlend: srgbBlend)
        }
    }

    static func decodeRegion(
        _ src: UnsafeBufferPointer<UInt8>, rowBytes: Int, region: SIMD4<UInt32>, format: CaptureFormat,
        srgbBlend: Bool = false
    ) -> Result<[UInt8], CaptureError> {
        let layout: ReadRegion
        do {
            layout = try ReadRegion(length: src.count, rowBytes: rowBytes, region: region, format: format, resultSize: 4)
        } catch { return .failure(error) }
        let span = layout.span
        var out = [UInt8]()
        out.reserveCapacity(layout.count * 4)
        for row in 0..<layout.rows {
            let start = layout.origin + row * rowBytes
            switch format {
            case .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb:
                out.append(contentsOf: src[start..<(start + span)])
            case .rgba16Float:
                var i = start
                while i < start + span {
                    func half(_ o: Int) -> Float { halfToFloat(UInt16(src[i + o]) | (UInt16(src[i + o + 1]) << 8)) }
                    let r = half(0), g = half(2), b = half(4)
                    let a = min(max(half(6), 0), 1)
                    if !(a > 0) || !a.isFinite {
                        out.append(contentsOf: [0, 0, 0, 0])
                    } else {
                        func u8(_ v: Float) -> UInt8 {
                            let straight = CapturePixels.unit(v / a)
                            return CapturePixels.byte(srgbBlend ? straight : srgbEncode(straight))
                        }
                        out.append(contentsOf: [u8(r), u8(g), u8(b), UInt8((a * 255).rounded())])
                    }
                    i += 8
                }
            case .bgr10Xr:
                for i in stride(from: start, to: start + span, by: 4) {
                    let pixel = unpackBgr10Xr(src, at: i)
                    out.append(CapturePixels.byte(CapturePixels.unit(pixel.x)))
                    out.append(CapturePixels.byte(CapturePixels.unit(pixel.y)))
                    out.append(CapturePixels.byte(CapturePixels.unit(pixel.z)))
                    out.append(255)
                }
            case .rgb10a2Unorm:
                var i = start
                while i < start + span {
                    let v = UInt32(src[i]) | (UInt32(src[i + 1]) << 8) | (UInt32(src[i + 2]) << 16) | (UInt32(src[i + 3]) << 24)
                    let r = Float(v & 0x3ff) / 1023, g = Float((v >> 10) & 0x3ff) / 1023
                    let b = Float((v >> 20) & 0x3ff) / 1023, a = Float((v >> 30) & 0x3) / 3
                    if a <= 0 {
                        out.append(contentsOf: [0, 0, 0, 0])
                    } else {
                        func u8(_ c: Float) -> UInt8 { UInt8((min(max(c / a, 0), 1) * 255).rounded()) }
                        out.append(contentsOf: [u8(r), u8(g), u8(b), UInt8((a * 255).rounded())])
                    }
                    i += 4
                }
            }
        }
        switch format {
        case .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb:
            SurfaceAlpha.premulToStraightRGBA(&out, bgra: format.isBGRA, srgbTarget: format.isSRGB)
        default:
            break
        }
        return .success(out)
    }

    /// Answers `requests` from a CPU-painted premultiplied BGRA8 buffer (`capture_cpu_buffer`).
    public static func captureCPUBuffer(
        _ bgra: [UInt8], size: (UInt32, UInt32), stride: Int, scale: Float,
        requests: [PendingFrameCapture], emit: (UInt64, Result<FramePixels, CaptureError>) -> Void
    ) {
        captureCPUBufferData(bgra, size: size, stride: stride, scale: scale, requests: requests) { id, result in
            emit(id, result.flatMap { $0.bytes() })
        }
    }

    // MARK: sRGB helpers

    static func srgbEncode(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * Float(pow(Double(c), 1.0 / 2.4)) - 0.055
    }

    static func srgbDecode(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : Float(pow((Double(c) + 0.055) / 1.055, 2.4))
    }

    /// IEEE 754 binary16 to `Float` (portable; `Float16` is unavailable on x86_64 macOS).
    static func halfToFloat(_ h: UInt16) -> Float {
        f16BitsToF32(h)
    }
}

#if canImport(Metal)
/// A single staged GPU texture-to-buffer copy answering one or more capture requests for one
/// frame (`GpuCaptureBatch` / `encode_gpu_captures`). Encode after the frame's draw into the same
/// command buffer; once it completes, `decode()` yields every answer.
public final class MetalFrameCaptureBatch: @unchecked Sendable {
    struct Item { let id: UInt64; let rel: SIMD4<UInt32>; let kind: CaptureKind }
    let buffer: MTLBuffer
    let rowBytes: Int
    let format: CaptureFormat
    public let scale: Float
    let items: [Item]
    let srgbBlend: Bool

    init(buffer: MTLBuffer, rowBytes: Int, format: CaptureFormat, scale: Float, items: [Item], srgbBlend: Bool) {
        self.srgbBlend = srgbBlend
        self.buffer = buffer
        self.rowBytes = rowBytes
        self.format = format
        self.scale = scale
        self.items = items
    }

    /// The request ids this batch answers.
    public var ids: [UInt64] { items.map(\.id) }

    /// Encodes one blit covering the bounding box of every valid request. Requests with invalid
    /// rects, a framebuffer-only texture, or an unsupported format are answered via `emit`
    /// immediately; returns `nil` when nothing is left to read back.
    public static func encode(
        commandBuffer: MTLCommandBuffer, texture: MTLTexture, scale: Float,
        requests: [PendingFrameCapture], emit: (UInt64, Result<FramePixels, CaptureError>) -> Void
    ) -> MetalFrameCaptureBatch? {
        encodeData(commandBuffer: commandBuffer, texture: texture, scale: scale, srgbBlend: false,
                   requests: requests) { id, result in emit(id, result.flatMap { $0.bytes() }) }
    }

    /// Encode all requested crops into one union readback in the source
    /// format. The callback receives only requests that fail synchronously.
    public static func encodeData(
        commandBuffer: MTLCommandBuffer, texture: MTLTexture, scale: Float, srgbBlend: Bool,
        requests: [PendingFrameCapture], emit: (UInt64, Result<CapturedData, CaptureError>) -> Void
    ) -> MetalFrameCaptureBatch? {
        guard !requests.isEmpty else { return nil }
        if texture.isFramebufferOnly {
            for r in requests { emit(r.id, .failure(.unsupportedSurface)) }
            return nil
        }
        guard let format = CaptureFormat(texture.pixelFormat) else {
            for r in requests { emit(r.id, .failure(.unsupportedFormat)) }
            return nil
        }
        let size = (UInt32(texture.width), UInt32(texture.height))
        var valid: [(PendingFrameCapture, SIMD4<UInt32>)] = []
        for r in requests {
            switch FrameCapture.cropRect(r.rect, scale: scale, size: size) {
            case .success(let region): valid.append((r, region))
            case .failure(let e): emit(r.id, .failure(e))
            }
        }
        guard !valid.isEmpty else { return nil }
        var x0 = UInt32.max, y0 = UInt32.max, x1: UInt32 = 0, y1: UInt32 = 0
        for (_, r) in valid {
            x0 = min(x0, r.x); y0 = min(y0, r.y)
            x1 = max(x1, r.x + r.z); y1 = max(y1, r.y + r.w)
        }
        let w = Int(x1 - x0), h = Int(y1 - y0)
        let rowBytes = (w * format.bytesPerPixel + 255) / 256 * 256
        let (length, overflow) = rowBytes.multipliedReportingOverflow(by: h)
        guard !overflow, let buffer = texture.device.makeBuffer(length: length, options: .storageModeShared),
              let blit = commandBuffer.makeRuneBlitCommandEncoder() else {
            for (request, _) in valid { emit(request.id, .failure(.failed("cannot allocate the readback buffer"))) }
            return nil
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: Int(x0), y: Int(y0), z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes,
                  destinationBytesPerImage: length)
        blit.endEncoding()
        let items = valid.map { request, region in
            Item(id: request.id, rel: SIMD4(region.x - x0, region.y - y0, region.z, region.w), kind: request.kind)
        }
        return MetalFrameCaptureBatch(buffer: buffer, rowBytes: rowBytes, format: format,
                                      scale: scale, items: items, srgbBlend: srgbBlend)
    }

    public func decodeData() -> [(UInt64, Result<CapturedData, CaptureError>)] {
        let mapped = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: buffer.length)
        return items.map { item in
            let result = FrameCapture.decodeData(mapped, rowBytes: rowBytes, region: item.rel, format: format,
                                                 srgbBlend: srgbBlend, scale: scale, kind: item.kind)
            return (item.id, result)
        }
    }

    public func decode() -> [(UInt64, Result<FramePixels, CaptureError>)] {
        decodeData().map { ($0.0, $0.1.flatMap { $0.bytes() }) }
    }

    /// Answers every request with `error` (device loss or teardown; `GpuCaptureBatch::fail`).
    public func fail(_ error: CaptureError) -> [(UInt64, Result<FramePixels, CaptureError>)] {
        items.map { ($0.id, .failure(error)) }
    }
}
#endif

// MARK: - `Tx.captureFrame` / `Tx.captureFrameRect`

extension Tx {
    /// Captures the next rendered frame's pixels and delivers straight sRGB RGBA8 `FramePixels`
    /// to `onResult` on a later frame (`Tx::capture_frame`).
    ///
    /// State changes made in the same transaction (for example hiding a feedback overlay) take
    /// effect before the captured frame is rendered. Each request is answered once; if the window
    /// closes, the device is lost, or the surface cannot be copied, `onResult` receives a
    /// `CaptureError`.
    public mutating func captureFrame<S>(
        _ onResult: @escaping (_ state: inout S, _ result: Result<FramePixels, CaptureError>, _ tx: inout Tx) -> Void
    ) {
        pushFrameCapture(nil, onResult)
    }

    /// Like `captureFrame`, cropped to `rect` (`[x, y, width, height]` in window points), rounded
    /// out to whole device pixels and clamped to the frame bounds (`Tx::capture_frame_rect`).
    /// Delivers `CaptureError.emptyRect` when `rect` is empty, non-finite, or outside the frame.
    public mutating func captureFrameRect<S>(
        _ rect: SIMD4<Float>,
        _ onResult: @escaping (_ state: inout S, _ result: Result<FramePixels, CaptureError>, _ tx: inout Tx) -> Void
    ) {
        pushFrameCapture(rect, onResult)
    }

    /// `captureFrameRect` taking `x, y, width, height` in window points.
    public mutating func captureFrameRect<S>(
        x: Float, y: Float, width: Float, height: Float,
        _ onResult: @escaping (_ state: inout S, _ result: Result<FramePixels, CaptureError>, _ tx: inout Tx) -> Void
    ) {
        pushFrameCapture(SIMD4(x, y, width, height), onResult)
    }

    private mutating func pushFrameCapture<S>(
        _ rect: SIMD4<Float>?,
        _ onResult: @escaping (inout S, Result<FramePixels, CaptureError>, inout Tx) -> Void
    ) {
        let invoke: CaptureRegistry.FrameCallback = { box, result, tx in
            guard var typed = box as? S else { return false }
            onResult(&typed, result.flatMap { $0.bytes() }, &tx)
            box = typed
            return true
        }
        CaptureRegistry.enqueue(.frame(rect: rect, kind: .srgb8, invoke: invoke), into: &self)
    }
}
