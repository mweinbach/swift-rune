// Semantic paint stream from rune/src/runtime/paint/build/snapshot.rs.
import Foundation

/// A single frame resolved by Runtime.frameSnapshot(at:).
public struct SnapshotFrame: Equatable, Sendable {
    public let animating: Bool
    public let snapshot: FrameSnapshot
}

/// A pre-raster paint pass. Coordinates are in logical points and colors
/// are straight-alpha linear sRGB, regardless of the host's blend mode.
public struct FrameSnapshot: Equatable, Sendable {
    public let viewport: Vec2
    public let deviceScale: Float
    public let clearColor: Color
    public let srgbBlend: Bool
    /// Back-to-front painter order. Each push has one matching pop.
    public let commands: [PaintCommand]
    /// Features that require a GPU-specific or deferred pass. A strict
    /// exporter can reject a frame with nonempty diagnostics.
    public let diagnostics: [UnsupportedPaint]
}

public struct UnsupportedPaint: Equatable, Sendable {
    public let feature: String
    public let elementKey: String?
}

/// Rectangles use x, y, width, height. Corner radii start at top-left
/// and run clockwise.
public struct RoundedBox: Equatable, Sendable {
    public var rect: SIMD4<Float>
    public var radii: SIMD4<Float>

    public init(rect: SIMD4<Float>, radii: SIMD4<Float> = .zero) {
        let w = max(0, rect.z)
        let h = max(0, rect.w)
        let limit = min(w, h) * 0.5
        self.rect = SIMD4(rect.x, rect.y, w, h)
        self.radii = SIMD4(min(limit, max(0, radii.x)), min(limit, max(0, radii.y)),
                           min(limit, max(0, radii.z)), min(limit, max(0, radii.w)))
    }
}

public struct PaintCluster: Equatable, Sendable {
    /// UTF-8 byte offsets in the owning run's display string.
    public let bytes: Range<Int>
    /// Offset from the run's baseline origin in visual order.
    public let x: Float
    public let advance: Float
}

public struct PaintTextRun: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let key: String?
    public let lineIndex: Int
    /// Secure fields carry only their masked display string. The original
    /// secret and associated URLs are never part of this value.
    public let display: String
    public let bytes: Range<Int>
    public let baselineOrigin: Vec2
    public let style: TextStyle
    public let resolvedFamily: String
    public internal(set) var color: Color
    public let underline: DecorationStyle?
    public let strikethrough: DecorationStyle?
    public let overline: DecorationStyle?
    public let linkURL: String?
    public let rtl: Bool
    public let redacted: Bool
    public let placeholder: Bool
    public let marker: Bool
    public let clusters: [PaintCluster]
}

public enum CaretKind: Hashable, Sendable {
    case primary, secondary, browse
}

public struct PaintFill: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let key: String?
    /// Surface, text-line decoration, selection, highlight, block or tooltip.
    public let role: String
    public let shape: RoundedBox
    public internal(set) var color: Color
    public let textLineIndex: Int?
    public let decorationStyle: DecorationStyle?
}

public struct PaintBorder: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let shape: RoundedBox
    /// Top, right, bottom, left.
    public let widths: SIMD4<Float>
    public internal(set) var color: Color
    public let dash: Vec2?
}

public struct PaintOutline: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let shape: RoundedBox
    public let width: Float
    public let offset: Float
    public internal(set) var color: Color
}

public struct PaintCaret: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let rect: SIMD4<Float>
    public internal(set) var color: Color
    public let style: CaretStyle
    public let kind: CaretKind
}

public struct PaintIcon: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let rect: SIMD4<Float>
    public let name: String
    public let svg: String
    public let viewBox: SIMD4<Float>
    public internal(set) var tint: Color?
    public let rotation: Float
}

public struct PaintImage: Equatable, Sendable {
    public internal(set) var elementIndex: Int?
    public let rect: SIMD4<Float>
    public let sizePx: SIMD2<UInt32>
    /// The full straight-alpha image. `crop` selects the part drawn into `rect`.
    public let rgba8: [UInt8]
    /// Normalized source edges `[left, top, right, bottom]` before rasterization.
    public let crop: SIMD4<Float>
    public internal(set) var tint: Color?
}

public enum PaintCommand: Equatable, Sendable {
    /// Row-major [a, b, c, d, tx, ty] maps (x,y) to
    /// (a*x + b*y + tx, c*x + d*y + ty).
    case pushTransform([Float])
    case pushClip(RoundedBox)
    case pushOpacityGroup(Float)
    case pop
    case fill(PaintFill)
    case border(PaintBorder)
    case outline(PaintOutline)
    indirect case text(PaintTextRun)
    case caret(PaintCaret)
    case icon(PaintIcon)
    case image(PaintImage)

    /// Index into Runtime.elements(), absent for synthetic commands.
    public var elementIndex: Int? {
        switch self {
        case .fill(let value): value.elementIndex
        case .border(let value): value.elementIndex
        case .outline(let value): value.elementIndex
        case .text(let value): value.elementIndex
        case .caret(let value): value.elementIndex
        case .icon(let value): value.elementIndex
        case .image(let value): value.elementIndex
        case .pushTransform, .pushClip, .pushOpacityGroup, .pop: nil
        }
    }

    mutating func remap(to index: Int?) {
        switch self {
        case .fill(var value): value.elementIndex = index; self = .fill(value)
        case .border(var value): value.elementIndex = index; self = .border(value)
        case .outline(var value): value.elementIndex = index; self = .outline(value)
        case .text(var value): value.elementIndex = index; self = .text(value)
        case .caret(var value): value.elementIndex = index; self = .caret(value)
        case .icon(var value): value.elementIndex = index; self = .icon(value)
        case .image(var value): value.elementIndex = index; self = .image(value)
        case .pushTransform, .pushClip, .pushOpacityGroup, .pop: break
        }
    }
}
