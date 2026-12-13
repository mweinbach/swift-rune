import Foundation
#if os(Linux)
import CRuneDesktopText
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#endif

/// Physical stripe order for Rune's horizontal LCD text modes. A flat surface
/// uses their grayscale counterparts. Vertical and patterned panels can be
/// configured separately through `TextDisplayPolicy`.
public enum SubpixelOrder: UInt8, CaseIterable, Codable, Sendable, Hashable {
    case rgb = 1
    case bgr
    case flat

    public static let `default` = Self.rgb
    public var isBGR: Bool { self == .bgr }
    public var allowsLCD: Bool { self != .flat }

    /// Converts complete triplets in place. A partial trailing pixel is left alone.
    public static func swapLCDBGR(_ mask: inout [UInt8]) {
        for i in stride(from: 0, to: mask.count - 2, by: 3) { mask.swapAt(i, i + 2) }
    }

    public static func fromDWritePixelGeometry(_ geometry: Int32) -> Self {
        switch geometry {
        case 1: .rgb
        case 2: .bgr
        default: .flat
        }
    }

    public static func fromWindowsOrientation(_ orientation: UInt32) -> Self? {
        switch orientation {
        case 0: .bgr
        case 1: .rgb
        default: nil
        }
    }

    public static func fromWindowsSmoothing(enabled: Bool, smoothingType: UInt32, orientation: UInt32) -> Self {
        guard enabled && smoothingType == 2 else { return .flat }
        return fromWindowsOrientation(orientation) ?? .rgb
    }

    public static func fromFontconfigRGBA(_ rgba: Int32) -> Self? {
        switch rgba {
        case 1: .rgb
        case 2: .bgr
        case 3, 4, 5: .flat
        default: nil
        }
    }

    public static func parseRGBAName(_ value: String) -> Self? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "rgb": .rgb
        case "bgr": .bgr
        case "vrgb", "vbgr", "none": .flat
        default: nil
        }
    }

    /// The last valid Xft entry in the resource database takes precedence.
    public static func parseXftRGBA(_ resources: String) -> Self? {
        let prefix = "Xft.rgba:"
        for line in resources.split(whereSeparator: \.isNewline).reversed() {
            let key = line.drop(while: \.isWhitespace)
            if key.hasPrefix(prefix), let order = parseRGBAName(String(key.dropFirst(prefix.count))) {
                return order
            }
        }
        return nil
    }

    /// Reads Xft/RGBA from an XSETTINGS property. All lengths and the declared
    /// record count come from another process. Bound them by the actual payload.
    public static func parseXSettingsRGBA(_ bytes: [UInt8]) -> Self? {
        guard let value = X11Settings.string("Xft/RGBA", in: bytes) else { return nil }
        return parseRGBAName(value)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: Self?

    /// Reads the process cache without querying the display server or font system.
    public static func cachedSystemOrder() -> Self? { lock.withLock { cached } }

    public static func systemOrder() -> Self {
        cachedSystemOrder() ?? refreshSystemOrder()
    }

    @discardableResult
    public static func refreshSystemOrder() -> Self {
        let order = detectSystem()
        lock.withLock { cached = order }
        return order
    }

    public static func detectSystem() -> Self {
        #if os(Linux)
        return fromFontconfigRGBA(rune_fontconfig_rgba()) ?? .rgb
        #elseif os(Windows)
        let geometry = rune_win_text_pixel_geometry(0)
        return geometry < 0 ? .rgb : fromDWritePixelGeometry(geometry)
        #else
        return .rgb
        #endif
    }

    #if os(Windows)
    public static func detectWindowsMonitor(_ monitor: UInt) -> Self? {
        guard monitor != 0 else { return nil }
        let geometry = rune_win_text_pixel_geometry(monitor)
        return geometry < 0 ? nil : fromDWritePixelGeometry(geometry)
    }
    #elseif os(Linux)
    static func detectX11(_ window: OpaquePointer) -> Self? {
        guard rune_linux_is_x11() else { return nil }
        for settings in [true, false] {
            var count = 0
            guard let data = rune_linux_xft_property(window, settings, &count) else { continue }
            defer { free(data) }
            let bytes = UnsafeBufferPointer(start: data, count: count)
            if settings {
                if let order = parseXSettingsRGBA(Array(bytes)) { return order }
            } else {
                return parseXftRGBA(String(decoding: bytes, as: UTF8.self))
            }
        }
        return nil
    }
    #endif
}

enum SubpixelState: Equatable, Sendable {
    case auto
    case detected(SubpixelOrder)
    case explicit(SubpixelOrder)

    var isExplicit: Bool {
        if case .explicit = self { return true }
        return false
    }

    func current(respectUser: Bool) -> SubpixelOrder {
        switch self {
        case .explicit(let order): return order
        case .detected(let order) where respectUser: return order
        case .auto where respectUser: return .cachedSystemOrder() ?? .rgb
        default: return .rgb
        }
    }
}
