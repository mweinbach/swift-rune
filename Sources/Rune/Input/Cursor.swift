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
        guard let url = Bundle.runeModule.url(forResource: name, withExtension: "png", subdirectory: "Cursors")
            ?? Bundle.runeModule.url(forResource: name, withExtension: "png"),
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
    private let cache = CursorImageCache<NSCursor>()
    private lazy var moveCursor = systemImage(named: "move") ?? NSCursor.openHand
    private lazy var cellCursor = systemImage(named: "cell") ?? Cursor.bundledImage(for: .cell)
        .flatMap { self.customCursor(for: $0) } ?? NSCursor.crosshair
    private lazy var hiddenCursor = transparentCursor()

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
            return moveCursor
        case .resizeColumn:
            return namedCursor(["columnResizeCursor"]) ?? .resizeLeftRight
        case .resizeRow:
            return namedCursor(["rowResizeCursor"]) ?? .resizeUpDown
        case .resizeEw:
            return frameResize(.left) ?? .resizeLeftRight
        case .resizeNs:
            return frameResize(.top) ?? .resizeUpDown
        case .resizeNwse:
            return frameResize(.topLeft) ?? namedCursor(["_windowResizeNorthWestSouthEastCursor"]) ?? .crosshair
        case .resizeNesw:
            return frameResize(.topRight) ?? namedCursor(["_windowResizeNorthEastSouthWestCursor"]) ?? .crosshair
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
            return cellCursor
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
            return hiddenCursor
        case .image(let img):
            return customCursor(for: img) ?? .arrow
        }
    }

    // NSCursorFrameResizePosition is an NSUInteger bit mask in AppKit.
    // Resolve the macOS 15 selectors lazily so older SDKs still build.
    private enum ResizePosition: UInt {
        case top = 1, left = 2, topLeft = 3, topRight = 9
    }

    private func frameResize(_ position: ResizePosition) -> NSCursor? {
        let selector = NSSelectorFromString("frameResizeCursorFromPosition:inDirections:")
        guard let method = class_getClassMethod(NSCursor.self, selector) else { return nil }
        typealias Get = @convention(c) (AnyObject, Selector, UInt, UInt) -> Unmanaged<NSCursor>?
        let get = unsafeBitCast(method_getImplementation(method), to: Get.self)
        return get(NSCursor.self as AnyObject, selector, position.rawValue, 3)?.takeUnretainedValue()
    }

    private func systemImage(named name: String) -> NSCursor? {
        let root = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/"
            + "HIServices.framework/Versions/A/Resources/cursors/"
        guard let image = NSImage(contentsOfFile: root + name + "/cursor.pdf"), image.isValid else { return nil }
        return NSCursor(image: image, hotSpot: NSPoint(x: image.size.width * 0.5, y: image.size.height * 0.5))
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
        #if RUNE_MACOS_BACKGROUND_CURSOR
        _ = Self.backgroundCursor
        #endif
        cursor(for: spec).set()
    }

    #if RUNE_MACOS_BACKGROUND_CURSOR
    // Like Rust's optional macos-background-cursor feature, opt in only when
    // a nonactivating panel must own the pointer in an inactive application.
    private static let backgroundCursor: Void = {
        let symbols = UnsafeMutableRawPointer(bitPattern: -2)
        guard let main = dlsym(symbols, "_CGSDefaultConnection"),
              let set = dlsym(symbols, "CGSSetConnectionProperty") else { return }
        typealias Get = @convention(c) () -> Int32
        typealias Set = @convention(c) (Int32, Int32, CFString, CFBoolean) -> Int32
        let id = unsafeBitCast(main, to: Get.self)()
        _ = unsafeBitCast(set, to: Set.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()
    #endif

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

    func customCursor(for spec: CursorImage) -> NSCursor? {
        cache.get(spec, scale: 2) { raster in
            let width = raster.width, height = raster.height
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bitmapFormat: [], bytesPerRow: width * 4,
                bitsPerPixel: 32
            ), let data = rep.bitmapData, rep.bytesPerRow >= width * 4 else { return nil }
            for y in 0..<height {
                for x in 0..<width {
                    let src = (y * width + x) * 4
                    let dst = y * rep.bytesPerRow + x * 4
                    let alpha = Int(raster.rgba[src + 3])
                    for channel in 0..<3 {
                        data[dst + channel] = UInt8((Int(raster.rgba[src + channel]) * alpha + 127) / 255)
                    }
                    data[dst + 3] = UInt8(alpha)
                }
            }
            let scale = CGFloat(raster.scale)
            let image = NSImage(size: NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale))
            let retag = NSSelectorFromString("bitmapImageRepByRetaggingWithColorSpace:")
            if rep.responds(to: retag), let srgb = rep.perform(retag, with: NSColorSpace.sRGB)?
                .takeUnretainedValue() as? NSBitmapImageRep {
                image.addRepresentation(srgb)
            } else {
                image.addRepresentation(rep)
            }
            return NSCursor(image: image, hotSpot: NSPoint(
                x: CGFloat(raster.hot.x) / scale, y: CGFloat(raster.hot.y) / scale))
        }
    }
}
#endif

extension CursorImage {
    /// Both the browser object URL and native cursor paths cache rejected
    /// images. Report each failure once while the cache entry is resident.
    @discardableResult
    func reportRejection(_ error: Error?) -> String {
        let problem: String
        switch error as? CursorImageError {
        case .notPNG:
            problem = "not a valid PNG"
        case .invalidDimensions(let w, let h, let maxSide):
            let qualifier = w == 0 || h == 0 ? "empty or over" : "over"
            problem = "\(w)×\(h) px is \(qualifier) the \(maxSide) px limit"
        case nil:
            problem = error.map { String(describing: $0) } ?? "the system rejected the cursor"
        }
        let message = "cursor image (\(bytes.count) bytes) shows the arrow instead: \(problem)"
        #if !os(WASI)
        FileHandle.standardError.write(Data("rune: \(message)\n".utf8))
        #endif
        Diagnostic.emit(.image, .degraded, .imageCursorRejected, message: message)
        return message
    }
}
