import Foundation
#if os(macOS) && canImport(CoreGraphics)
import CoreGraphics
#endif

public enum PdfPreviewError: Error, Equatable, Sendable, CustomStringConvertible {
    case unsupported
    case invalidPdf
    case pageOutOfRange
    case invalidDimensions
    case tooLarge
    case renderFailed

    public var description: String {
        switch self {
        case .unsupported: "PDF preview rasterization is unsupported on this target"
        case .invalidPdf: "invalid, empty, or password-locked PDF document"
        case .pageOutOfRange: "PDF page index out of range"
        case .invalidDimensions: "invalid PDF page or target preview dimensions"
        case .tooLarge: "PDF input or requested preview size exceeds limits"
        case .renderFailed: "PDF page rasterization failed"
        }
    }
}

extension ImageLoadError {
    public init(_ error: PdfPreviewError) { self.init(error.description) }
}

/// A page composited over opaque white in straight-alpha sRGB, ready for ImageCache.rgba.
public struct PageImage: Equatable, Sendable {
    public let width: UInt32
    public let height: UInt32
    public let rgba: [UInt8]

    public init(width: UInt32, height: UInt32, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// An in-memory document for synchronous, zero-based page previews. Open and
/// rasterize on a background worker. Calls sharing one document are serialized.
public final class PdfPreview: @unchecked Sendable {
    public static let maxInputBytes = 64 * 1024 * 1024
    public static let maxEdgePx: UInt32 = 4096
    public static let maxPixels = UInt64(maxEdgePx) * UInt64(maxEdgePx)
    public let pageCount: Int

    #if os(macOS) && canImport(CoreGraphics)
    public static let isSupported = true
    private let document: CGPDFDocument
    private let lock = NSLock()

    private init(document: CGPDFDocument) {
        self.document = document
        self.pageCount = document.numberOfPages
    }
    #else
    public static let isSupported = false
    private init() { pageCount = 0 }
    #endif

    public static func open(_ bytes: Data) throws(PdfPreviewError) -> PdfPreview {
        try validateInput(bytes)
        #if os(macOS) && canImport(CoreGraphics)
        guard let provider = CGDataProvider(data: bytes as CFData) else { throw .renderFailed }
        guard let document = CGPDFDocument(provider) else { throw .invalidPdf }
        if document.isEncrypted && !document.isUnlocked && !document.unlockWithPassword("") {
            throw .invalidPdf
        }
        guard document.numberOfPages > 0 else { throw .invalidPdf }
        return PdfPreview(document: document)
        #else
        throw .unsupported
        #endif
    }

    public func rasterize(_ index: Int, maxEdgePx: UInt32) throws(PdfPreviewError) -> PageImage {
        #if os(macOS) && canImport(CoreGraphics)
        guard index >= 0, index < pageCount else { throw .pageOutOfRange }
        try Self.validateEdge(maxEdgePx)
        return try drawPage(index, maxEdgePx: maxEdgePx)
        #else
        try Self.validateEdge(maxEdgePx)
        throw .unsupported
        #endif
    }

    static func validateInput(_ bytes: Data, limit: Int = maxInputBytes) throws(PdfPreviewError) {
        guard !bytes.isEmpty else { throw .invalidPdf }
        guard bytes.count <= limit else { throw .tooLarge }
        guard bytes.prefix(1_024).range(of: Data("%PDF-".utf8)) != nil else { throw .invalidPdf }
    }

    static func validateEdge(_ px: UInt32) throws(PdfPreviewError) {
        guard px > 0 else { throw .invalidDimensions }
        guard px <= maxEdgePx else { throw .tooLarge }
    }

    static func rotation(_ degrees: Int32) -> Int {
        let angle = (Int(degrees % 360) + 360) % 360
        return ((angle + 45) / 90) % 4 * 90
    }

    struct Crop {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        func size(rotation: Int32) throws(PdfPreviewError) -> (Double, Double) {
            guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0,
                  (x + width).isFinite, (y + height).isFinite else { throw .invalidDimensions }
            let angle = PdfPreview.rotation(rotation)
            return angle == 90 || angle == 270 ? (height, width) : (width, height)
        }

        func fit(rotation: Int32, edge: UInt32) throws(PdfPreviewError) -> (width: UInt32, height: UInt32, count: Int) {
            try PdfPreview.validateEdge(edge)
            let (w, h) = try size(rotation: rotation)
            let ratio = min(w, h) / max(w, h)
            let shorter = UInt32(max(1, (Double(edge) * ratio).rounded()))
            let (outW, outH) = w >= h ? (edge, shorter) : (shorter, edge)
            let pixels = UInt64(outW) * UInt64(outH)
            guard pixels > 0, pixels <= PdfPreview.maxPixels,
                  let count = Int(exactly: pixels * 4) else { throw .tooLarge }
            return (outW, outH, count)
        }

        func transform(rotation: Int32, width outW: UInt32, height outH: UInt32) throws(PdfPreviewError) -> Transform {
            guard outW > 0, outH > 0 else { throw .invalidDimensions }
            let (w, h) = try size(rotation: rotation)
            let sx = Double(outW) / w
            let sy = Double(outH) / h
            let mapping: Transform
            switch PdfPreview.rotation(rotation) {
            case 90:
                mapping = .init(a: 0, b: -sy, c: sx, d: 0, tx: -sx * y, ty: sy * (x + width))
            case 180:
                mapping = .init(a: -sx, b: 0, c: 0, d: -sy, tx: sx * (x + width), ty: sy * (y + height))
            case 270:
                mapping = .init(a: 0, b: sy, c: -sx, d: 0, tx: sx * (y + height), ty: -sy * x)
            default:
                mapping = .init(a: sx, b: 0, c: 0, d: sy, tx: -sx * x, ty: -sy * y)
            }
            guard sx.isFinite, sy.isFinite, mapping.tx.isFinite, mapping.ty.isFinite else {
                throw .invalidDimensions
            }
            return mapping
        }
    }

    struct Transform {
        let a, b, c, d, tx, ty: Double
        func apply(_ x: Double, _ y: Double) -> SIMD2<Double> {
            SIMD2(a * x + c * y + tx, b * x + d * y + ty)
        }
    }

    static func unpremultiply(_ rgba: inout [UInt8]) {
        for i in stride(from: 0, to: rgba.count - rgba.count % 4, by: 4) {
            let alpha = Int(rgba[i + 3])
            if alpha == 255 { continue }
            for c in i..<(i + 3) {
                rgba[c] = alpha == 0 ? 0 : UInt8(clamping: (Int(rgba[c]) * 255 + alpha / 2) / alpha)
            }
        }
    }
}

#if os(macOS) && canImport(CoreGraphics)
private extension PdfPreview {
    func drawPage(_ index: Int, maxEdgePx: UInt32) throws(PdfPreviewError) -> PageImage {
        lock.lock()
        defer { lock.unlock() }
        guard let page = document.page(at: index + 1) else { throw .renderFailed }
        let box = page.getBoxRect(.cropBox)
        let crop = Crop(x: box.origin.x, y: box.origin.y, width: box.width, height: box.height)
        let rotation = Int32(clamping: page.rotationAngle)
        let (w, h, count) = try crop.fit(rotation: rotation, edge: maxEdgePx)
        let t = try crop.transform(rotation: rotation, width: w, height: h)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw .renderFailed }
        var rgba = [UInt8](repeating: 0, count: count)
        let rendered = rgba.withUnsafeMutableBytes { buffer -> Bool in
            let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let ctx = CGContext(data: buffer.baseAddress, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                      bytesPerRow: Int(w) * 4, space: space, bitmapInfo: bitmap) else { return false }
            let target = CGRect(x: 0, y: 0, width: Int(w), height: Int(h))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(target)
            ctx.saveGState()
            ctx.clip(to: target)
            ctx.concatenate(CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx, ty: t.ty))
            ctx.clip(to: box)
            ctx.interpolationQuality = .high
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            return true
        }
        guard rendered else { throw .renderFailed }
        Self.unpremultiply(&rgba)
        return PageImage(width: w, height: h, rgba: rgba)
    }
}
#endif
