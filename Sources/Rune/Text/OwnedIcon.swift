import Foundation
#if os(Android)
import Android
#endif

/// Serial allocation across all windows keeps old handles distinct after slot reuse.
final class IconGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func next() -> UInt64 {
        lock.withLock {
            value &+= 1
            if value == 0 { value = 1 }
            return value
        }
    }
}

/// A retained runtime SVG. A mounted element owns this handle independently of its cache slot.
public final class OwnedIcon: Sendable, Hashable {
    private static let generations = IconGeneration()
    public let id: UInt64
    public let name: String
    public let view: Float
    public let body: String
    public let contentHash: UInt64

    /// Use for trusted, host-generated geometry. Untrusted documents should enter via
    /// `fromRestrictedSVG(_:_:limits:)`.
    public init(name: String, view: Float, body: String) {
        self.id = Self.generations.next()
        self.name = name
        self.view = view
        self.body = body
        var h = Hasher()
        var name = name
        var body = body
        name.withUTF8 { h.combine(bytes: UnsafeRawBufferPointer($0)) }
        h.combine(Self.viewBits(view))
        body.withUTF8 { h.combine(bytes: UnsafeRawBufferPointer($0)) }
        self.contentHash = UInt64(bitPattern: Int64(h.finalize()))
    }

    private static func viewBits(_ view: Float) -> UInt32 {
        if view == 0 { return 0 }
        return view.isNaN ? Float.nan.bitPattern : view.bitPattern
    }

    public static func fromParts(_ name: String, view: Float, body: String) -> OwnedIcon {
        OwnedIcon(name: name, view: view, body: body)
    }

    /// A complete, trusted SVG document with a root viewBox.
    public static func svg(_ name: String, _ body: String) -> OwnedIcon {
        OwnedIcon(name: name, view: 0, body: body)
    }

    public static func fromSanitized(_ name: String, _ svg: SanitizedSVG) -> OwnedIcon {
        OwnedIcon(name: name, view: svg.view, body: svg.body)
    }

    public static func fromRestrictedSVG(
        _ name: String, _ raw: String, limits: SVGLimits = .defaultIcon
    ) throws -> OwnedIcon {
        try fromSanitized(name, sanitizeSVG(raw, limits: limits))
    }

    public var viewBox: SVGViewBox.Rect? { SVGViewBox.resolve(body: body, view: view) }

    /// Includes the reference-counted allocation header, fixed fields and UTF-8 payloads.
    public var approxBytes: Int {
        let fields = 2 * MemoryLayout<UInt>.size + 2 * MemoryLayout<UInt64>.stride
            + 2 * MemoryLayout<String>.stride + MemoryLayout<Float>.stride
        return fields + name.utf8.count + body.utf8.count
    }

    /// Diagnostic estimate, including live handles held by cache slots and mounted views.
    public var strongCount: Int { max(1, Int(_getRetainCount(self)) - 1) }

    public func coverage(_ pixelSize: Int, strokeScale: Float = 1) -> [UInt8] {
        let (_, scale) = SVGStrokeScale.quantize(strokeScale)
        return GlyphAtlas.rasterizeIconBitmap(SVGIcon(self), pixelSize: pixelSize, strokeScale: scale)
    }

    public func coverageScaled(_ pixelSize: Int, strokeScale: Float) -> [UInt8] {
        coverage(pixelSize, strokeScale: strokeScale)
    }

    func sameContent(_ other: OwnedIcon) -> Bool {
        contentHash == other.contentHash && Self.viewBits(view) == Self.viewBits(other.view)
            && name.utf8.elementsEqual(other.name.utf8) && body.utf8.elementsEqual(other.body.utf8)
    }

    public static func == (lhs: OwnedIcon, rhs: OwnedIcon) -> Bool { lhs.id == rhs.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

/// Catalog values keep Swift's existing value equality. Derived dynamic cache keys contain
/// only a generation token, so rasterizing a document never extends its source lifetime.
public enum IconCacheKey: Sendable, Hashable {
    case `static`(SVGIcon)
    case dynamic(UInt64)

    var dynamicID: UInt64? {
        if case .dynamic(let id) = self { return id }
        return nil
    }
}

public enum IconSource: Sendable, Hashable {
    case `static`(SVGIcon)
    case dynamic(OwnedIcon)

    public init(_ icon: SVGIcon) { self = icon.owned.map(Self.dynamic) ?? .static(icon) }
    public init(_ icon: OwnedIcon) { self = .dynamic(icon) }

    public var isStatic: Bool { asDynamic == nil }
    public var isDynamic: Bool { !isStatic }
    public var asStatic: SVGIcon? {
        if case .static(let icon) = self { return icon }
        return nil
    }
    public var asDynamic: OwnedIcon? {
        if case .dynamic(let icon) = self { return icon }
        return nil
    }
    public var icon: SVGIcon {
        switch self {
        case .static(let value): return value
        case .dynamic(let handle): return SVGIcon(handle)
        }
    }
    public var name: String { icon.name }
    public var view: Float { icon.viewBox }
    public var body: String { icon.body ?? "" }
    public var viewBox: SVGViewBox.Rect? { SVGViewBox.resolve(body: icon.body, view: view) }
    public var cacheKey: IconCacheKey { icon.cacheKey }
    public func sameIdentity(_ other: IconSource) -> Bool { cacheKey == other.cacheKey }
}

public typealias Icon = SVGIcon

extension SVGIcon {
    public init(_ icon: OwnedIcon) {
        self.init(name: icon.name, view: icon.view, body: icon.body)
        self.owned = icon
    }
    /// Name an existing path-based icon for paint snapshots and diagnostics.
    /// Its geometry remains available through the original path array.
    public init(name: String, viewBox: Float = 24, paths: [String], strokeWidth: Float? = 2) {
        self.init(viewBox: viewBox, paths: paths, strokeWidth: strokeWidth)
        self.catalogName = name
    }
    public init(name: String, view: Float, body: String) {
        self.init(viewBox: view, body: body)
        self.viewBox = view
        self.catalogName = name
    }
    public static func svg(_ name: String, _ body: String) -> SVGIcon {
        SVGIcon(name: name, view: 0, body: body)
    }
    public static func fromRestrictedSVG(
        _ name: String, _ raw: String, limits: SVGLimits = .defaultIcon
    ) throws -> OwnedIcon {
        try OwnedIcon.fromRestrictedSVG(name, raw, limits: limits)
    }
    public var resolvedViewBox: SVGViewBox.Rect? { SVGViewBox.resolve(body: body, view: viewBox) }
    public var name: String { owned?.name ?? catalogName }
    public var source: IconSource { IconSource(self) }
    var cacheKey: IconCacheKey {
        if let owned { return .dynamic(owned.id) }
        return .static(self)
    }
}

public func icon<State>(_ owned: OwnedIcon, size: Float = 16) -> El<State> {
    icon(SVGIcon(owned), size: size)
}

public func icon<State>(_ source: IconSource, size: Float = 16) -> El<State> {
    icon(source.icon, size: size)
}
