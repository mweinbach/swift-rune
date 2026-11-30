import Foundation
#if os(Android)
import Android
#endif
#if os(macOS)
import AppKit
import ImageIO
#elseif canImport(ImageIO)
import ImageIO
#endif

/// The picture for `Cursor.image`: a PNG drawn at 2x scale (`CursorImage::png`, `input/cursor.rs:60`).
public struct CursorImage: Sendable, Hashable {
    public let bytes: [UInt8]
    public let hot: SIMD2<Float>
    internal let crisp: Bool

    public init(png bytes: [UInt8], hot: SIMD2<Float>, crisp: Bool = false) {
        self.bytes = bytes
        self.hot = hot
        self.crisp = crisp
    }

    public init(png data: Data, hot: SIMD2<Float>, crisp: Bool = false) {
        self.init(png: [UInt8](data), hot: hot, crisp: crisp)
    }

    public static func == (lhs: CursorImage, rhs: CursorImage) -> Bool {
        lhs.hot.x.bitPattern == rhs.hot.x.bitPattern
            && lhs.hot.y.bitPattern == rhs.hot.y.bitPattern
            && lhs.crisp == rhs.crisp
            && lhs.bytes == rhs.bytes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(bytes)
        hasher.combine(hot.x.bitPattern)
        hasher.combine(hot.y.bitPattern)
        hasher.combine(crisp)
    }

    /// Reads PNG pixel dimensions from an IHDR header, or `nil` if malformed.
    public func pngSize() -> (width: Int, height: Int)? {
        guard bytes.count >= 24 else { return nil }
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(bytes[0..<8]) == sig,
              bytes[12] == 0x49, bytes[13] == 0x48, bytes[14] == 0x44, bytes[15] == 0x52 else {
            return nil
        }
        func u32BE(_ offset: Int) -> Int {
            (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
        }
        return (u32BE(16), u32BE(20))
    }

    /// Validates that `bytes` holds complete PNG chunks (`IHDR`, `IDAT`, `IEND`) and decodes cleanly via ImageIO when available.
    public func isValidPNG() -> Bool {
        guard bytes.count >= 33, pngSize() != nil else { return false }
        var offset = 8
        var sawIDAT = false
        var sawIEND = false
        while offset + 12 <= bytes.count {
            let chunkLen = (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
            guard chunkLen >= 0, offset + 12 + chunkLen <= bytes.count else {
                return false
            }
            let t0 = bytes[offset + 4], t1 = bytes[offset + 5], t2 = bytes[offset + 6], t3 = bytes[offset + 7]
            if t0 == 0x49 && t1 == 0x44 && t2 == 0x41 && t3 == 0x54 { // IDAT
                sawIDAT = true
            } else if t0 == 0x49 && t1 == 0x45 && t2 == 0x4E && t3 == 0x44 { // IEND
                sawIEND = true
                break
            }
            offset += 12 + chunkLen
        }
        guard sawIDAT && sawIEND else { return false }
        #if canImport(ImageIO)
        let data = Data(bytes)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            return false
        }
        #endif
        return true
    }

    internal static func clampedHotInt(_ value: Float, limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        if value.isNaN { return 0 }
        if !value.isFinite { return value > 0 ? limit : 0 }
        let floored = floorf(max(0, value))
        if floored >= Float(limit) { return limit }
        return max(0, Int(floored))
    }

    internal static func clampedHotFloat(_ value: Float, limit: Float) -> Float {
        guard limit > 0 else { return 0 }
        if value.isNaN { return 0 }
        if !value.isFinite { return value > 0 ? limit : 0 }
        return min(max(0, value), limit)
    }

    /// Decodes dimensions (divided by 2x scale, min 1) and clamped hotspot (`image.rs:14`).
    public func decodedMetrics() throws -> (width: Int, height: Int, hot: SIMD2<Int>) {
        guard let (w, h) = pngSize(), isValidPNG() else {
            throw CursorImageError.notPNG
        }
        let maxSide = 256
        guard w > 0, h > 0, w <= maxSide, h <= maxSide else {
            throw CursorImageError.invalidDimensions(width: w, height: h, maxSide: maxSide)
        }
        let ptW = max(1, (w + 1) / 2)
        let ptH = max(1, (h + 1) / 2)
        let hx = Self.clampedHotInt(hot.x, limit: max(0, ptW - 1))
        let hy = Self.clampedHotInt(hot.y, limit: max(0, ptH - 1))
        return (ptW, ptH, SIMD2<Int>(hx, hy))
    }

    /// Clamps a hot spot in 2x-source points to `[0, sidePt - 1]` and formats a CSS `cursor` string.
    public func cssCursor(url: String) throws -> String {
        guard let (w, h) = pngSize() else {
            throw CursorImageError.notPNG
        }
        let maxSide = 256
        guard w > 0, h > 0, w <= maxSide, h <= maxSide else {
            throw CursorImageError.invalidDimensions(width: w, height: h, maxSide: maxSide)
        }
        let maxX = max(0, Int(ceil(Float(w) / 2.0)) - 1)
        let maxY = max(0, Int(ceil(Float(h) / 2.0)) - 1)
        let hx = Self.clampedHotInt(hot.x, limit: maxX)
        let hy = Self.clampedHotInt(hot.y, limit: maxY)
        return "image-set(url(\"\(url)\") 2x) \(hx) \(hy), auto"
    }
}

public enum CursorImageError: Error, Sendable, Equatable {
    case notPNG
    case invalidDimensions(width: Int, height: Int, maxSide: Int)
}

/// The pointer shape over an element (`rune::Cursor`, CSS `cursor`).
public enum Cursor: Sendable, Hashable {
    case `default`
    case pointer
    case text
    case grab
    case grabbing
    case notAllowed
    case move
    case allScroll
    case resizeColumn
    case resizeRow
    case resizeEw
    case resizeNs
    case resizeNwse
    case resizeNesw
    case resizeN
    case resizeE
    case resizeS
    case resizeW
    case crosshair
    case cell
    case zoomIn
    case zoomOut
    case alias
    case copy
    case help
    case progress
    case wait
    case hidden
    case image(CursorImage)

    /// CSS `cursor` keyword matching `rune::Cursor` (returns `nil` for `.image`).
    public var cssName: String? {
        switch self {
        case .default: return "default"
        case .pointer: return "pointer"
        case .text: return "text"
        case .grab: return "grab"
        case .grabbing: return "grabbing"
        case .notAllowed: return "not-allowed"
        case .move: return "move"
        case .allScroll: return "all-scroll"
        case .resizeColumn: return "col-resize"
        case .resizeRow: return "row-resize"
        case .resizeEw: return "ew-resize"
        case .resizeNs: return "ns-resize"
        case .resizeNwse: return "nwse-resize"
        case .resizeNesw: return "nesw-resize"
        case .resizeN: return "n-resize"
        case .resizeE: return "e-resize"
        case .resizeS: return "s-resize"
        case .resizeW: return "w-resize"
        case .crosshair: return "crosshair"
        case .cell: return "cell"
        case .zoomIn: return "zoom-in"
        case .zoomOut: return "zoom-out"
        case .alias: return "alias"
        case .copy: return "copy"
        case .help: return "help"
        case .progress: return "progress"
        case .wait: return "wait"
        case .hidden: return "none"
        case .image: return nil
        }
    }

    /// Bundled 2x PNG fallback cursor image for variants that some OSes lack natively
    /// (matches `crates/rune/src/input/cursor.rs::windows_image`).
    public static func bundledImage(for cursor: Cursor) -> CursorImage? {
        switch cursor {
        case .alias: return loadBundledPNG(named: "alias", hot: SIMD2<Float>(7, 4), crisp: true)
        case .copy: return loadBundledPNG(named: "copy", hot: SIMD2<Float>(7, 4), crisp: true)
        case .cell: return loadBundledPNG(named: "cell", hot: SIMD2<Float>(7, 7), crisp: true)
        case .grab: return loadBundledPNG(named: "grab", hot: SIMD2<Float>(13, 13), crisp: true)
        case .grabbing: return loadBundledPNG(named: "grabbing", hot: SIMD2<Float>(13, 13), crisp: true)
        case .zoomIn: return loadBundledPNG(named: "zoom_in", hot: SIMD2<Float>(6, 6), crisp: true)
        case .zoomOut: return loadBundledPNG(named: "zoom_out", hot: SIMD2<Float>(6, 6), crisp: true)
        default: return nil
        }
    }

    /// Pan cursor bitmap for middle-click autoscroll (`crates/rune/src/input/cursor.rs::pan`).
    public static func panImage(axes: (horizontal: Bool, vertical: Bool), velocity: (x: Float, y: Float)) -> CursorImage? {
        let east = velocity.x > 0
        let west = velocity.x < 0
        let south = velocity.y > 0
        let north = velocity.y < 0
        let name: String
        switch (north, south, east, west) {
        case (true, _, true, _): name = "pan_north_east"
        case (true, _, _, true): name = "pan_north_west"
        case (true, _, _, _): name = "pan_north"
        case (_, true, true, _): name = "pan_south_east"
        case (_, true, _, true): name = "pan_south_west"
        case (_, true, _, _): name = "pan_south"
        case (_, _, true, _): name = "pan_east"
        case (_, _, _, true): name = "pan_west"
        default:
            switch (axes.horizontal, axes.vertical) {
            case (true, false): name = "pan_middle_horizontal"
            case (false, true): name = "pan_middle_vertical"
            default: name = "pan_middle"
            }
        }
        return loadBundledPNG(named: name, hot: SIMD2<Float>(16, 16), crisp: true)
    }

    private static func loadBundledPNG(named name: String, hot: SIMD2<Float>, crisp: Bool) -> CursorImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Cursors")
            ?? Bundle.module.url(forResource: name, withExtension: "png"),
              let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        return CursorImage(png: data, hot: hot, crisp: crisp)
    }
}

#if os(macOS)
/// Resolves `Cursor` values into AppKit `NSCursor` instances (caching custom cursor images up to 32 entries).
@MainActor
public final class MacOSCursorCache {
    public static let shared = MacOSCursorCache()
    private static let maxEntries = 32
    private var cache: [CursorImage: NSCursor] = [:]
    private var order: [CursorImage] = []

    private init() {}

    public func cursor(for spec: Cursor) -> NSCursor {
        switch spec {
        case .default:
            return .arrow
        case .pointer:
            return .pointingHand
        case .text:
            return .iBeam
        case .grab:
            return .openHand
        case .grabbing:
            return .closedHand
        case .notAllowed:
            return .operationNotAllowed
        case .move, .allScroll:
            return .openHand
        case .resizeColumn:
            return .resizeLeftRight
        case .resizeRow:
            return .resizeUpDown
        case .resizeEw:
            return namedCursor(["resizeLeftRightCursor"]) ?? .resizeLeftRight
        case .resizeNs:
            return namedCursor(["resizeUpDownCursor"]) ?? .resizeUpDown
        case .resizeNwse:
            return namedCursor(["_windowResizeNorthWestSouthEastCursor"]) ?? .crosshair
        case .resizeNesw:
            return namedCursor(["_windowResizeNorthEastSouthWestCursor"]) ?? .crosshair
        case .resizeN:
            return .resizeUp
        case .resizeE:
            return .resizeRight
        case .resizeS:
            return .resizeDown
        case .resizeW:
            return .resizeLeft
        case .crosshair:
            return .crosshair
        case .cell:
            if let img = Cursor.bundledImage(for: .cell), let cur = customCursor(for: img) {
                return cur
            }
            return .crosshair
        case .alias:
            return .dragLink
        case .copy:
            return .dragCopy
        case .help:
            return namedCursor(["_helpCursor"]) ?? .arrow
        case .progress, .wait:
            return namedCursor(["busyButClickableCursor"]) ?? .arrow
        case .zoomIn:
            return namedCursor(["zoomInCursor", "_zoomInCursor"]) ?? .arrow
        case .zoomOut:
            return namedCursor(["zoomOutCursor", "_zoomOutCursor"]) ?? .arrow
        case .hidden:
            return transparentCursor()
        case .image(let img):
            return customCursor(for: img) ?? .arrow
        }
    }

    private func namedCursor(_ selectors: [String]) -> NSCursor? {
        for name in selectors {
            let sel = NSSelectorFromString(name)
            if NSCursor.responds(to: sel),
               let cur = NSCursor.perform(sel)?.takeUnretainedValue() as? NSCursor {
                return cur
            }
        }
        return nil
    }

    public func apply(_ spec: Cursor) {
        cursor(for: spec).set()
    }

    private func transparentCursor() -> NSCursor {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        )
        let img = NSImage(size: NSSize(width: 1, height: 1))
        if let rep {
            memset(rep.bitmapData, 0, 4)
            img.addRepresentation(rep)
        }
        return NSCursor(image: img, hotSpot: .zero)
    }

    private func customCursor(for spec: CursorImage) -> NSCursor? {
        if let cached = cache[spec] {
            return cached
        }
        guard let (w, h) = spec.pngSize(), w > 0, h > 0, w <= 256, h <= 256 else {
            return nil
        }
        let data = Data(spec.bytes)
        guard let nsImage = NSImage(data: data) else {
            return nil
        }
        let ptW = max(1.0, CGFloat(w) / 2.0)
        let ptH = max(1.0, CGFloat(h) / 2.0)
        nsImage.size = NSSize(width: ptW, height: ptH)
        let hx = CGFloat(CursorImage.clampedHotFloat(spec.hot.x, limit: Float(ptW - 1.0)))
        let hy = CGFloat(CursorImage.clampedHotFloat(spec.hot.y, limit: Float(ptH - 1.0)))
        let cur = NSCursor(image: nsImage, hotSpot: NSPoint(x: hx, y: hy))
        if cache.count >= Self.maxEntries, let oldest = order.first {
            order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cache[spec] = cur
        order.append(spec)
        return cur
    }
}
#endif
