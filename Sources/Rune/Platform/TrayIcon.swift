import Foundation

/// Straight-alpha RGBA in sRGB, with optional higher-resolution representations.
public struct TrayIcon: Sendable, Equatable {
    struct Bitmap: Sendable, Equatable {
        let width, height: UInt32
        let rgba: Data

        var area: UInt64 { UInt64(width) * UInt64(height) }
        var valid: Bool {
            width > 0 && height > 0 && width <= TrayIcon.maxSide && height <= TrayIcon.maxSide &&
                area * 4 == UInt64(rgba.count)
        }
    }
    private struct PointSize: Sendable, Equatable {
        let w, h: UInt32
        static func bits(_ n: Float) -> UInt32 {
            n == 0 ? 0 : n.isNaN ? Float.nan.bitPattern : n.bitPattern
        }
        var values: (Double, Double) { (Double(Float(bitPattern: w)), Double(Float(bitPattern: h))) }
    }

    static let maxSide: UInt32 = 8192
    public let width: UInt32
    public let height: UInt32
    public let rgba: Data
    public var isTemplate: Bool
    private(set) var variants: [Bitmap] = []
    private var size: PointSize?

    public init(width: UInt32, height: UInt32, rgba: Data, isTemplate: Bool = false) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.isTemplate = isTemplate
    }

    public static func rgba<Bytes: Sequence>(_ width: UInt32, _ height: UInt32, _ pixels: Bytes) -> Self
    where Bytes.Element == UInt8 {
        .init(width: width, height: height, rgba: Data(pixels))
    }

    public static func fromPNG<Bytes: Sequence>(_ bytes: Bytes) throws -> Self where Bytes.Element == UInt8 {
        let data = Data(bytes)
        // Reject huge PNG declarations before the decoder can allocate the first frame.
        if data.count >= 24, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            let width = data[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let height = data[20..<24].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard width > 0, height > 0 else { throw TrayError.backend("tray icon dimensions must be non-zero") }
            guard width <= maxSide, height <= maxSide else {
                throw TrayError.backend("tray icon dimensions \(width)x\(height) exceed maximum side \(maxSide)")
            }
        }
        do {
            let decoded = try pngRGBA8(data)
            return try Self.rgba(decoded.width, decoded.height, decoded.rgba).validated()
        } catch let error as TrayError { throw error }
        catch { throw TrayError.backend("invalid tray icon PNG: \(error)") }
    }

    public static func fromPNGResized<Bytes: Sequence>(_ bytes: Bytes, sizePx: UInt32) throws -> Self
    where Bytes.Element == UInt8 {
        guard sizePx > 0 else { throw TrayError.backend("tray icon dimensions must be non-zero") }
        guard sizePx <= maxSide else {
            throw TrayError.backend("tray icon target size \(sizePx) exceeds maximum side \(maxSide)")
        }
        let icon = try fromPNG(bytes)
        let side = max(icon.width, icon.height)
        if side == sizePx { return icon }
        let w = max(1, (icon.width * sizePx + side / 2) / side)
        let h = max(1, (icon.height * sizePx + side / 2) / side)
        let pixels = IconResize.rgba(icon.rgba, width: Int(icon.width), height: Int(icon.height),
                                     toWidth: Int(w), height: Int(h))
        return Self(width: w, height: h, rgba: pixels)
    }

    public func withRGBA<Bytes: Sequence>(_ width: UInt32, _ height: UInt32, _ pixels: Bytes) -> Self
    where Bytes.Element == UInt8 {
        withRepresentation(.rgba(width, height, pixels))
    }

    public func withRepresentation(_ other: Self) -> Self {
        var icon = self
        icon.variants.reserveCapacity(icon.variants.count + other.bitmapCount)
        icon.variants.append(.init(width: other.width, height: other.height, rgba: other.rgba))
        icon.variants.append(contentsOf: other.variants)
        return icon
    }

    public func pointSize(_ width: Float, _ height: Float) -> Self {
        var icon = self
        icon.size = .init(w: PointSize.bits(width), h: PointSize.bits(height))
        return icon
    }

    public func template(_ on: Bool = true) -> TrayIcon {
        var copy = self
        copy.isTemplate = on
        return copy
    }

    public var bitmapCount: Int { 1 + variants.count }
    var bitmaps: [Bitmap] { [.init(width: width, height: height, rgba: rgba)] + variants }

    func bitmap(width w: UInt32, height h: UInt32) -> Bitmap {
        let all = bitmaps
        var covering: Bitmap?
        var largest = all[0]
        for item in all {
            if item.width >= w, item.height >= h, item.area < (covering?.area ?? UInt64.max) { covering = item }
            if item.area > largest.area { largest = item }
        }
        return covering ?? largest
    }

    func resolvedPointSize(thickness: Double) -> (Double, Double)? {
        if let (w, h) = size?.values {
            return w.isFinite && h.isFinite && w > 0 && h > 0 ? (w, h) : nil
        }
        guard width > 0, height > 0, thickness > 0, thickness.isFinite else { return nil }
        let w = thickness * Double(width) / Double(height)
        return w.isFinite ? (w, thickness) : nil
    }

    public var isValid: Bool {
        resolvedPointSize(thickness: 22) != nil && bitmaps.allSatisfy(\.valid)
    }

    public func validated() throws -> TrayIcon {
        guard isValid else {
            throw TrayError.backend("invalid tray icon dimensions or RGBA length (\(width)x\(height), \(rgba.count) bytes)")
        }
        return self
    }
}
