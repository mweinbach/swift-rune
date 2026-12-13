// rune-mermaid/src/wire/mod.rs, encode.rs
import Foundation
import Rune

/// The parser runs in its own WebAssembly instance. Pass only little-endian
/// values and counted UTF-8 strings across the two independent memories.
enum MermaidWire {
    static let magic = Array("MD01".utf8)
    static let geometryMagic = Array("MD02".utf8)
    static let maxSource = 512 * 1024
    static let maxStyle = (2 << 20) + 4096
    static let maxWire = 16 << 20
    static let maxString = 64 << 10
    static let maxNodes = 4096
    static let maxPieces = 16_384
    static let maxOperations = 131_072
    static let maxPoints = 65_536
    static let maxTotalPoints = 2_000_000
    static let maxCommands = 65_536

    enum Failure: Error, Equatable {
        case badMagic, badKind, truncated, trailingBytes, invalidTag, nonFiniteFloat
        case negativeDimension, nonPositiveScale, invalidUTF8, invalidCodeRange
        case invalidLabelIndex, limitExceeded
    }

    struct Request {
        let style: MermaidTheme
        let hover: (MermaidHover, Color)?
        let previous: SteadyMemory?
    }

    struct Response {
        let result: Result<MermaidScene, MermaidError>
        let steady: SteadyMemory?
    }

    enum Kind: UInt8 {
        case style = 1, scene, svg
        var limit: Int { self == .style ? maxStyle : maxWire }
    }

    struct Writer {
        let limit: Int
        private(set) var bytes: [UInt8]

        init(_ kind: Kind, customFlowchart: Bool = false) {
            limit = kind.limit
            bytes = (customFlowchart ? geometryMagic : magic) + [kind.rawValue]
            bytes.reserveCapacity(256)
        }

        mutating func byte(_ value: UInt8) throws {
            guard bytes.count < limit else { throw Failure.limitExceeded }
            bytes.append(value)
        }

        mutating func flag(_ value: Bool) throws { try byte(value ? 1 : 0) }

        private mutating func word(_ value: UInt32) throws {
            guard bytes.count <= limit - 4 else { throw Failure.limitExceeded }
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func count(_ value: Int, max: Int = Int.max) throws {
            guard value <= max, let n = UInt32(exactly: value) else { throw Failure.limitExceeded }
            try word(n)
        }

        mutating func float(_ value: Float, allowInfinity: Bool = false) throws {
            guard value.isFinite || allowInfinity && value == .infinity else { throw Failure.nonFiniteFloat }
            try word(value.bitPattern)
        }

        mutating func point(_ value: Vec2, size: Bool = false) throws {
            if size, value.x < 0 || value.y < 0 { throw Failure.negativeDimension }
            try float(value.x)
            try float(value.y)
        }

        mutating func color(_ value: Color) throws {
            try float(value.r)
            try float(value.g)
            try float(value.b)
            try float(value.a)
        }

        mutating func string(_ value: String, max: Int = maxString) throws {
            let length = value.utf8.count
            try count(length, max: max)
            guard length <= limit - bytes.count else { throw Failure.limitExceeded }
            bytes.append(contentsOf: value.utf8)
        }

        mutating func budget(_ value: PathBudget) throws {
            try count(value.maxCurvesPerBand)
            try count(value.maxTotalCurves)
            guard value.maxProjectedAreaPx >= 0 else { throw Failure.nonFiniteFloat }
            try float(value.maxProjectedAreaPx)
            try count(value.maxRecordTexels)
            try count(value.minStoreHeadroomTexels)
        }

        mutating func steady(_ value: SteadyMemory) throws {
            try count(value.layouts.count, max: 256)
            for memo in value.layouts {
                try count(memo.rank.count, max: maxNodes)
                for rank in memo.rank { try count(rank, max: maxNodes) }
                try count(memo.along.count, max: maxNodes)
                for position in memo.along {
                    try flag(position != nil)
                    if let position { try float(position) }
                }
                try count(memo.depth.count, max: maxNodes)
                for depth in memo.depth { try float(depth) }
                try count(memo.ids.count, max: maxNodes)
                for id in memo.ids { try string(id) }
            }
            try flag(value.turned)
            try flag(value.origin != nil)
            if let origin = value.origin { try point(origin) }
            try point(value.size, size: true)
        }

        mutating func metrics(_ font: TextStyle) throws {
            let lh = font.lineHeight ?? 0
            guard font.size.isFinite, font.weight.isFinite, lh.isFinite else { throw Failure.nonFiniteFloat }
            guard font.size > 0, font.weight >= 0 else { throw Failure.negativeDimension }
            try float(font.size)
            try float(font.weight)
            try float(max(lh, 0))
        }
    }

    static func encodeStyleRequest(
        _ style: MermaidTheme, hover: (MermaidHover, Color)? = nil, previous: SteadyMemory? = nil
    ) throws -> [UInt8] {
        let geometry = style.flowchart
        var writer = Writer(.style, customFlowchart: geometry != .default)
        for color in [style.text, style.muted, style.surface, style.surfaceBorder, style.nodeFill,
                      style.nodeBorder, style.line, style.clusterFill, style.noteFill, style.noteBorder] {
            try writer.color(color)
        }
        let font = style.font
        try writer.metrics(font)
        try writer.float(font.letterSpacing)
        try writer.flag(font.italic)
        switch font.family {
        case .systemUI: try writer.byte(0)
        case .monospace: try writer.byte(1)
        case .systemMono: try writer.byte(2)
        case .custom(let family):
            try writer.byte(3)
            try writer.string(family)
        }
        switch font.opticalSize {
        case .auto: try writer.byte(0)
        case .fontDefault: try writer.byte(1)
        case .fixed(let size):
            try writer.byte(2)
            try writer.float(size)
        }
        guard style.maxWidth != -.infinity else { throw Failure.nonFiniteFloat }
        guard !(style.maxWidth < 0) else { throw Failure.negativeDimension }
        try writer.float(style.maxWidth, allowInfinity: true)
        try writer.float(style.minScale)
        try writer.count(style.maxItems)
        try writer.flag(style.analyticFills)
        try writer.budget(style.pathBudget)
        try writer.flag(hover != nil)
        if let (mode, color) = hover {
            switch mode {
            case .off: try writer.byte(0)
            case .edges: try writer.byte(1)
            case .neighbours: try writer.byte(2)
            }
            try writer.color(color)
        }
        try writer.flag(previous != nil)
        if let previous { try writer.steady(previous) }
        if geometry != .default {
            for metric in [geometry.rectMinSize.x, geometry.rectMinSize.y,
                           geometry.rectPadding.x, geometry.rectPadding.y,
                           geometry.rectRadius, geometry.nodeSpacing, geometry.rankSpacing] {
                try writer.float(metric)
            }
        }
        return writer.bytes
    }
}
