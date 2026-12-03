#if (os(Linux) || os(Windows) || os(Android)) && !canImport(CRuneDesktopText)
#error("Rune requires the CRuneDesktopText native font backend on this platform")
#endif
#if os(WASI) && RUNE_BROWSER_TEXT && !canImport(CRuneDesktopText)
#error("The Rune browser text bridge is missing from the WASI target dependencies")
#endif
#if canImport(CRuneDesktopText) && !canImport(CoreText)
import CRuneDesktopText
import Foundation

/// A shaped line retains its native font fallback, kerning and bidi layout until its masks
/// have been copied into the shared Rune glyph atlas. Atlas tiles can span many graphemes.
struct DesktopFont: Hashable {
    #if os(Windows)
    let chromiumMask: Bool
    let clearType: Bool
    let pixelGeometry: Int32
    let textGamma: Float
    let enhancedContrast: Float
    #endif
    #if os(Linux) || os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT)
    // Font providers can distinguish canonically equivalent family names.
    private let familyName: TextUTF8Key
    var family: String { familyName.source }
    #else
    let family: String
    #endif
    let mono: Bool
    let sizePx: Float
    let weight: Int32
    let italic: Bool
    let direction: Int32
    let language: String
    let features: String
    let variations: String
    // A newly registered font can change the fallback and its palette for the same family name.
    let settingsEpoch: UInt64

    #if os(Linux) || os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT)
    /// Family resolution and CSS/HarfBuzz normalization are shared by many independent lines.
    /// The key contains only descriptor inputs, so syntax colors and the text itself can vary.
    private struct Request: Hashable {
        let stack: TextUTF8Key
        let monospace: Bool
        let sizePx, weight: Float
        let italic: Bool
        let direction: TextFlow?
        let language, features, variations: TextUTF8Key
        let opticalSize: OpticalSize
        let epoch: UInt64
        #if os(Windows)
        let clearType: Bool
        let chromiumMask: Bool
        let pixelGeometry: Int32
        let textGamma: Float
        let enhancedContrast: Float
        #endif
    }

    private final class ResolvedFonts: @unchecked Sendable {
        private let lock = NSLock()
        private var fonts: [Request: DesktopFont] = [:]

        func get(_ key: Request) -> DesktopFont? { lock.withLock { fonts[key] } }

        func put(_ descriptor: DesktopFont, for key: Request) {
            lock.withLock {
                if fonts.count >= 64 { fonts.removeAll(keepingCapacity: true) }
                fonts[key] = descriptor
            }
        }
    }

    private static let resolved = ResolvedFonts()
    #endif

    init(style: TextStyle, span: TextSpan?, families: (sans: String, mono: String), language: String?, scale: Float,
         displayContext: ResolvedTextContext = .headlessDefault) {
        let epoch = FontFamiliesRegistry.settingsEpoch
        let requested = span?.monospace == true ? FontFamily.monospace : style.family
        let stack = requested.stack(sans: families.sans, mono: families.mono)
        let requestedWeight = span?.weight ?? style.weight
        let size = (span?.size ?? style.size) * scale
        let slanted = span?.italic == true || style.italic
        #if os(Windows)
        let ctSubpixel = displayContext.effectiveSubpixel(for: style.fontSmoothing, dualSourceSupported: true)
        let wantsClearType = ctSubpixel.isHorizontal
            && (style.fontSmoothing == .clearType || (style.fontSmoothing == .systemDefault && displayContext.liveWindowsClearTypeLCD))
        let wantsPixelGeometry = wantsClearType
            ? Int32(ctSubpixel == .bgr ? RUNE_WINDOWS_PIXEL_GEOMETRY_BGR : RUNE_WINDOWS_PIXEL_GEOMETRY_RGB)
            : Int32(RUNE_WINDOWS_PIXEL_GEOMETRY_FLAT)
        let wantsChromiumMask = wantsClearType || style.fontSmoothing == .directWrite || style.fontSmoothing == .clearType || style.fontSmoothing == .systemDefault
        let wantsTextGamma = displayContext.profile.osTextGamma ?? 0
        let wantsEnhancedContrast = displayContext.profile.osEnhancedContrast ?? -1
        #endif
        #if os(Linux) || os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT)
        #if os(Windows)
        let key = Request(stack: TextUTF8Key(stack), monospace: requested.isMonospace,
                          sizePx: size, weight: requestedWeight, italic: slanted,
                          direction: style.direction, language: TextUTF8Key(language ?? ""),
                          features: TextUTF8Key(style.features), variations: TextUTF8Key(style.variations),
                          opticalSize: style.opticalSize, epoch: epoch,
                          clearType: wantsClearType, chromiumMask: wantsChromiumMask,
                          pixelGeometry: wantsPixelGeometry, textGamma: wantsTextGamma,
                          enhancedContrast: wantsEnhancedContrast)
        #else
        let key = Request(stack: TextUTF8Key(stack), monospace: requested.isMonospace,
                          sizePx: size, weight: requestedWeight, italic: slanted,
                          direction: style.direction, language: TextUTF8Key(language ?? ""),
                          features: TextUTF8Key(style.features), variations: TextUTF8Key(style.variations),
                          opticalSize: style.opticalSize, epoch: epoch)
        #endif
        if let cached = Self.resolved.get(key) { self = cached; return }
        #endif
        #if os(Windows)
        clearType = wantsClearType
        pixelGeometry = wantsPixelGeometry
        chromiumMask = wantsChromiumMask
        textGamma = wantsTextGamma
        enhancedContrast = wantsEnhancedContrast
        #endif
        settingsEpoch = epoch
        mono = requested.isMonospace
        let candidates = FontFamiliesRegistry.resolveFamilyCandidates(FontFamily.candidates(in: stack))
        let resolvedStack = candidates.joined(separator: ", ")
        #if os(Linux)
        // Pango separates families on every comma. Skip an unrepresentable literal
        // name so its fragments cannot match unrelated installed faces.
        familyName = TextUTF8Key(candidates.filter { !$0.contains(",") }.joined(separator: ", "))
        #elseif os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT)
        familyName = TextUTF8Key(resolvedStack.isEmpty ? stack : resolvedStack)
        #else
        family = resolvedStack.isEmpty ? stack : resolvedStack
        #endif
        sizePx = size
        let declared = candidates.first.flatMap {
            FaceWeightsRegistry.declaredFace(in: TextSystem.faceWeights, family: $0, requestedWeight: requestedWeight)
        }
        let matchedWeight = declared?.weight ?? requestedWeight
        let cssWeight = matchedWeight.isFinite ? min(900, max(100, matchedWeight)) : 400
        #if os(Linux)
        // Pango's face selector accepts integer weights. Preserve which side of
        // an available static cut CSS searches first (Fontique's 400/500 rule).
        weight = Int32(cssWeight.rounded(cssWeight < 400 ? .down : .up))
        #else
        weight = Int32(cssWeight)
        #endif
        italic = slanted
        direction = style.direction.map { $0 == .rtl ? 2 : 1 } ?? 0
        self.language = language ?? ""
        // Both CSS ('kern' 0) and HarfBuzz (kern=0) spellings are accepted by Rune.
        func settings(_ raw: String) -> [String] {
            guard !raw.isEmpty else { return [] }
            return raw.split(separator: ",").compactMap { item in
                let parts = item.split { $0.isWhitespace || $0 == "=" || $0 == "'" || $0 == "\"" }
                guard let tag = parts.first, tag.utf8.count == 4 else { return nil }
                let raw = parts.count > 1 ? String(parts[1]) : "1"
                let value = raw == "off" ? "0" : (raw == "on" ? "1" : raw)
                guard let numeric = Double(value), numeric.isFinite else { return nil }
                return "\(tag)=\(value)"
            }
        }
        let rawFeatures = style.shapingFeatures(monospace: mono)
        features = rawFeatures.isEmpty ? "" : settings(rawFeatures).joined(separator: ",")
        var axes = style.variations.isEmpty ? [] : settings(style.variations)
        #if os(Linux)
        // A variable face can represent the exact weight; an authored axis wins.
        if !axes.contains(where: { $0.hasPrefix("wght=") }) {
            axes.append("wght=\(cssWeight)")
        }
        #endif
        if case .fixed(let points) = style.opticalSize, points.isFinite,
           !axes.contains(where: { $0.hasPrefix("opsz=") }) { axes.append("opsz=\(points)") }
        variations = axes.isEmpty ? "" : axes.joined(separator: ",")
        #if os(Linux) || os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT)
        Self.resolved.put(self, for: key)
        #endif
    }
}

struct DesktopMaskKey: Hashable {
    let text: TextUTF8Key
    let font: DesktopFont
    let x: Int
    let y: Int
    var phase = SIMD2<Int>.zero
    var sourceColumns: Range<Int>? = nil
    var inkOwner: Range<Int32>? = nil
    var outlineMode: FontSmoothing? = nil
    var inkBucket: UInt8 = 0
    var displayProfileBits: UInt16 = 0
    var subpixelMode: UInt8 = 0
    var lcdFilterMode: UInt8 = 0
    var geometryHash: UInt32 = 0
    #if os(WASI)
    var browserRGB: UInt32 = 0xffffff
    var browserCell: SIMD4<Int32>? = nil
    #endif
}

/// Native rasterizers return integer-aligned coverage. Carry a moving line's fractional
/// position in the atlas mask so native-size GPU quads can retain exact texel sampling.
private struct DesktopGlyphGlide {
    let whole: SIMD2<Int>
    let phase: SIMD2<Int>

    init(_ offset: Vec2, horizontalPhase: UInt8 = 0) {
        let quarters = SIMD2(Int(exactly: (offset.x * 4).rounded()) ?? 0,
                             Int(exactly: (offset.y * 4).rounded()) ?? 0)
        let x = (quarters.x & 3) * 15 + Int(horizontalPhase)
        whole = SIMD2((quarters.x >> 2) + x / 60, quarters.y >> 2)
        phase = SIMD2(x % 60, quarters.y & 3)
    }

    /// The source includes its neighbor on the left and/or top. Adjacent output tiles use
    /// the same samples on their shared edge, including when a ligature spans two cells.
    static func translate(_ source: [UInt8], width: Int, height: Int, channels: Int, phase: SIMD2<Int>,
                          x: Int, sourceColumns: Range<Int>?) -> [UInt8] {
        guard phase != .zero else { return source }
        let dx = phase.x == 0 ? 0 : channels
        let sourceStride = width * channels + dx
        let dy = phase.y == 0 ? 0 : sourceStride
        // An independently painted grapheme can sit inside a ligature. Discard its
        // neighbor's columns before filtering, including on the first and last tiles.
        var input = source
        if let sourceColumns {
            let left = x - (phase.x == 0 ? 0 : 1)
            let start = max(0, min(sourceStride, (sourceColumns.lowerBound - left) * channels))
            let end = max(0, min(sourceStride, (sourceColumns.upperBound - left) * channels))
            if start > 0 || end < sourceStride {
                for row in stride(from: 0, to: input.count, by: sourceStride) {
                    for i in 0..<start { input[row + i] = 0 }
                    for i in end..<sourceStride { input[row + i] = 0 }
                }
            }
        }
        // Sixtieths horizontally cover both the classic ppem-dependent pen and Skia
        // quarters. The moving vertical baseline uses four steps in either mode.
        let weights = ((60 - phase.x) * (4 - phase.y), phase.x * (4 - phase.y),
                       (60 - phase.x) * phase.y, phase.x * phase.y)
        var output = [UInt8](repeating: 0, count: width * height * channels)
        for y in 0..<height {
            var src = y * sourceStride + dy + dx
            var dst = y * width * channels
            for _ in 0..<(width * channels) {
                let sum = Int(input[src]) * weights.0 + Int(input[src - dx]) * weights.1
                    + Int(input[src - dy]) * weights.2 + Int(input[src - dx - dy]) * weights.3
                output[dst] = UInt8((sum + 120) / 240)
                src += 1
                dst += 1
            }
        }
        return output
    }
}

/// Tab stops are counted in the authored paragraph, before wrapping or inserting pill markers.
struct DesktopTabStops {
    fileprivate let columns: [Int: Int]
    var isEmpty: Bool { columns.isEmpty }

    init(_ text: String, start: Int = 0, monospace: (Int) -> Bool) {
        var widths: [Int: Int] = [:]
        if text.utf8.contains(9) {
            var column = 0, byte = start
            for scalar in text.unicodeScalars {
                let mono = monospace(byte)
                if scalar == "\t" {
                    let width = mono ? 4 - column % 4 : 1
                    widths[byte] = width
                    column = mono ? column + width : 0
                } else {
                    column = mono && !CharacterSet.newlines.contains(scalar) ? column + 1 : 0
                }
                byte += scalar.utf8.count
            }
        }
        columns = widths
    }
}

#if os(Linux) || os(Windows) || os(Android)
/// Coverage from the same shaped glyph and fractional pen survives virtual-row
/// remounts. The store lock serializes access, and its generation recycles IDs.
struct DesktopOutlineCoverageCache {
    struct Key: Hashable {
        let record, hint, coverage: UInt32
        let scale, radius: Float
        let pen: SIMD2<Float>
        let width, height: Int
    }
    private var generation: UInt64 = 0
    private var entries: [Key: [UInt8]] = [:]
    private var keys: [Key] = []
    private var oldest = 0
    private var bytes = 0

    mutating func pixels(_ key: Key, generation: UInt64, fill: () -> [UInt8]) -> [UInt8] {
        if generation != self.generation {
            self = Self()
            self.generation = generation
        }
        if let pixels = entries[key] { return pixels }
        let pixels = fill()
        let budget = 4 * 1024 * 1024
        guard pixels.count <= budget else { return pixels }
        while bytes + pixels.count > budget || entries.count >= 4096 {
            if let removed = entries.removeValue(forKey: keys[oldest]) { bytes -= removed.count }
            oldest += 1
        }
        if oldest >= 2048 {
            keys.removeFirst(oldest)
            oldest = 0
        }
        entries[key] = pixels
        keys.append(key)
        bytes += pixels.count
        return pixels
    }
}

/// The interval index is built only for a line that actually draws vector text. A
/// native ink tile can cross cluster boundaries (italic overhangs, split ligatures).
private final class DesktopOutlineIndex {
    struct Region {
        let bytes: Range<Int32>
        let left, right, top, bottom: Float
        var maxRight: Float
    }

    struct Tile: Hashable {
        let bounds: SIMD4<Float>
        let owner: Range<Int32>?
        let smoothing: FontSmoothing
        let inkBucket: UInt8
        let displayProfileBits: UInt16
        let subpixelMode: UInt8
        let lcdFilterMode: UInt8
        let geometryHash: UInt32
    }

    private let lock = NSLock()
    private var cacheStore: UUID?
    private var cacheGeneration: UInt64 = 0
    private var groups: [Tile: TextOutlineGroup] = [:]
    struct Source {
        let key: OutlineStore.Key
        let anchor: SIMD2<Float>
        let intrinsic: Bool
        let cjk: Bool
    }
    private var sources: [Int32: Source] = [:]
    private var metricsByFace: [UInt64: MacOSHintMetrics?] = [:]

    func hintMetrics(for source: Source, region: Region, run: DesktopTextRun) -> MacOSHintMetrics? {
        guard source.intrinsic else { return nil }
        let face = source.key.font
        if let hit = lock.withLock({ metricsByFace[face] }) { return hit }
        let metrics = run.hintMetrics(at: region.bytes.lowerBound)
        lock.withLock { metricsByFace[face] = .some(metrics) }
        return metrics
    }

    func source(for region: Region, run: DesktopTextRun) -> Source {
        let byte = region.bytes.lowerBound
        if let source = lock.withLock({ sources[byte] }) { return source }
        let fallback = Source(key: OutlineStore.Key(font: id, index: UInt32.max, glyph: UInt32(byte)),
                              anchor: SIMD2(region.left, run.layoutMetrics.ascent), intrinsic: false, cjk: false)
        // Intrinsic curves are shared even when virtualized rows have different pens.
        let result = run.singleOutline(at: byte) ?? fallback
        lock.withLock { sources[byte] = result }
        return result
    }


    func group(for tile: Tile, store: OutlineStore) -> TextOutlineGroup? {
        lock.withLock {
            if cacheStore != store.storeID || cacheGeneration != store.generation {
                groups.removeAll(keepingCapacity: true)
                cacheStore = store.storeID
                cacheGeneration = store.generation
            }
            return groups[tile]
        }
    }

    func remember(_ group: TextOutlineGroup, for tile: Tile, store: OutlineStore) {
        lock.withLock {
            guard cacheStore == store.storeID && cacheGeneration == store.generation,
                  groups.count < 2048 else { return }
            groups[tile] = group
        }
    }

    private static let serialLock = NSLock()
    nonisolated(unsafe) private static var nextID: UInt64 = 0
    let id = serialLock.withLock {
        nextID &+= 1
        return nextID
    }
    let regions: [Region]

    init(_ run: DesktopTextRun) {
        var regions: [Region]
        if let native = run.outlineRegions() {
            regions = native
        } else {
            regions = []
            var byte: Int32 = 0
            for character in run.text {
                let next = byte + Int32(character.utf8.count)
                let range = byte..<next
                byte = next
                guard let view = run.ownedInk(range) else { continue }
                let m = view.metrics
                guard m.ink_width > 0 && m.ink_height > 0 else { continue }
                regions.append(Region(bytes: range, left: Float(m.ink_x),
                    right: Float(m.ink_x) + Float(m.ink_width), top: Float(m.ink_y),
                    bottom: Float(m.ink_y) + Float(m.ink_height), maxRight: 0))
            }
        }
        regions.sort { $0.left < $1.left }
        var right = -Float.infinity
        for i in regions.indices {
            right = max(right, regions[i].right)
            regions[i].maxRight = right
        }
        self.regions = regions
    }
}

private final class DesktopOutlineCommands {
    let anchor: SIMD2<Double>
    var commands: [OutlinePathCommand] = []

    init(anchor: SIMD2<Float>) { self.anchor = SIMD2<Double>(anchor) }

    func point(_ x: Float, _ y: Float) -> SIMD2<Double> {
        SIMD2(Double(x) - anchor.x, anchor.y - Double(y))
    }
}
#endif

private final class DesktopTextRun {
    struct InkPlanes {
        let mask: [UInt8]
        let color: [UInt8]
        let width, height: Int

        func hasMask(in columns: Range<Int>) -> Bool {
            for y in 0..<height {
                let start = y * width
                if mask[(start + columns.lowerBound)..<(start + columns.upperBound)].contains(where: { $0 != 0 }) {
                    return true
                }
            }
            return false
        }

        /// Crop the premultiplied sRGB tile to this grapheme's visual cell.
        func colorBitmap(in columns: Range<Int>) -> Data? {
            let count = columns.count
            var result = Data()
            for y in 0..<height {
                for x in columns {
                    let src = (y * width + x) * 4
                    let alpha = Int(color[src + 3])
                    if alpha == 0 { continue }
                    if result.isEmpty { result = Data(count: count * height * 4) }
                    let dst = (y * count + x - columns.lowerBound) * 4
                    for channel in 0..<4 { result[dst + channel] = color[src + channel] }
                }
            }
            return result.isEmpty ? nil : result
        }
    }

    let textKey: TextUTF8Key
    var text: String { textKey.source }
    let font: DesktopFont
    private let renderLock: NSLock
    let native: OpaquePointer
    let layoutMetrics: RuneDesktopLineMetrics
    #if os(Windows)
    let allUnitClusters: Bool
    private var inkState: (metrics: RuneDesktopLineMetrics, hasColor: Bool)?
    var metrics: RuneDesktopLineMetrics { resolvedInk().metrics }
    var hasColor: Bool { resolvedInk().hasColor }

    private func resolvedInk() -> (metrics: RuneDesktopLineMetrics, hasColor: Bool) {
        renderLock.withLock {
            if let inkState { return inkState }
            let state = (rune_desktop_line_metrics(native), rune_desktop_line_has_color(native) != 0)
            inkState = state
            return state
        }
    }
    #else
    var metrics: RuneDesktopLineMetrics { layoutMetrics }
    let hasColor: Bool
    #endif
    #if os(WASI)
    static let singleCell = TextUTF8Key("")
    private(set) var fixedPitchBytes: [UInt8]?
    private(set) var geometryStyle: Int32 = 0
    #endif
    let inkOwner: Range<Int32>?
    private var lastOwnedInk: DesktopTextRun?
    #if os(Linux) || os(Windows) || os(Android)
    private var outlineIndex: DesktopOutlineIndex?
    #endif
    private let tabPadding: [(offset: Int, cumulative: Int)]
    private typealias ColorTile = (rect: SIMD4<Int>, phase: SIMD2<Int>, sourceColumns: Range<Int>?, planes: InkPlanes)
    // Mixed text can use one shifted grayscale tile and one whole-pixel emoji tile
    // for every cell in the same run. Keep both until the run moves to a new tile.
    private var lastColorTile: ColorTile?
    private var previousColorTile: ColorTile?

    var boxMetrics: (ascentPx: Float, descentPx: Float) {
        if layoutMetrics.font_ascent > 0 { return (layoutMetrics.font_ascent, layoutMetrics.font_descent) }
        return (layoutMetrics.ascent, layoutMetrics.descent)
    }

    init?(text authored: String, font: DesktopFont, start: Int = 0,
          marked: TextSystem.MarkedPillText? = nil, tabs: DesktopTabStops? = nil) {
        var text = marked?.text ?? authored
        var padding: [(offset: Int, cumulative: Int)] = []
        if let tabs, !tabs.columns.isEmpty, authored.utf8.contains(9) {
            // All font backends shape the same spaces. Map native positions back to the
            // single authored byte so clicking, selecting and copying still see one tab.
            let source = text.utf8
            var expanded: [UInt8] = []
            expanded.reserveCapacity(source.count)
            var cursor = source.startIndex, cursorOffset = 0, added = 0
            for (i, value) in authored.utf8.enumerated() where value == 9 {
                let offset = marked?.byteOffset(i) ?? i
                let index = source.index(cursor, offsetBy: offset - cursorOffset)
                expanded.append(contentsOf: source[cursor..<index])
                let width = tabs.columns[start + i] ?? 1
                expanded.append(contentsOf: repeatElement(UInt8(32), count: width))
                if width > 1 {
                    added += width - 1
                    padding.append((offset, added))
                }
                cursor = source.index(after: index)
                cursorOffset = offset + 1
            }
            expanded.append(contentsOf: source[cursor...])
            text = String(decoding: expanded, as: UTF8.self)
        }
        renderLock = NSLock()
        inkOwner = nil
        tabPadding = padding
        guard let length = Int32(exactly: text.utf8.count), font.sizePx.isFinite else { return nil }
        #if os(Windows)
        let result = rune_windows_line_create_display(text, length, font.family, font.sizePx,
            font.weight, font.italic ? 1 : 0, font.mono ? 1 : 0, font.direction, font.chromiumMask ? 1 : 0,
            font.pixelGeometry, font.textGamma, font.enhancedContrast,
            font.language, font.features, font.variations)
        #elseif os(Linux)
        let result = rune_linux_line_create_configured(text, length, font.family, font.sizePx,
            font.weight, font.italic ? 1 : 0, font.mono ? 1 : 0, font.direction, font.language, font.features, font.variations)
        #elseif os(WASI)
        let result = rune_browser_line_create_configured(text, length, font.family, font.sizePx,
            font.weight, font.italic ? 1 : 0, font.mono ? 1 : 0, font.direction, font.language, font.features, font.variations)
        #else
        let result = rune_desktop_line_create(text, length, font.family, font.sizePx,
            font.weight, font.italic ? 1 : 0, font.mono ? 1 : 0, font.direction)
        #endif
        guard let line = result else { return nil }
        self.textKey = TextUTF8Key(text)
        self.font = font
        native = line
        #if !os(Linux) && !os(Windows) && !os(WASI)
        if !font.language.isEmpty || !font.features.isEmpty || !font.variations.isEmpty {
            rune_desktop_line_configure(line, font.language, font.features, font.variations)
        }
        #endif
        #if os(Windows)
        layoutMetrics = rune_windows_line_layout_metrics(line)
        allUnitClusters = rune_windows_line_is_unit_clusters(line) != 0
        #else
        layoutMetrics = rune_desktop_line_metrics(line)
        hasColor = rune_desktop_line_has_color(line) != 0
        #endif
        #if os(WASI)
        if FontSmoothing.classic == .on, !hasColor, tabPadding.isEmpty,
           (10...128).contains(font.sizePx) {
            let capability = rune_browser_line_geometry_style(line)
            if capability >= 2 {
                fixedPitchBytes = Array(text.utf8)
                if capability >= 3 { geometryStyle = capability }
            }
        }
        #endif
    }

    private init(native: OpaquePointer, source: DesktopTextRun, owner: Range<Int32>) {
        self.native = native
        renderLock = source.renderLock
        textKey = source.textKey
        font = source.font
        tabPadding = []
        inkOwner = owner
        let m = rune_desktop_line_metrics(native)
        layoutMetrics = m
        #if os(Windows)
        allUnitClusters = false
        inkState = (m, rune_desktop_line_has_color(native) != 0)
        #else
        hasColor = rune_desktop_line_has_color(native) != 0
        #endif
    }

    func ownedInk(_ bytes: Range<Int32>) -> DesktopTextRun? {
        renderLock.withLock {
            if let cached = lastOwnedInk, cached.inkOwner == bytes { return cached }
            guard let ink = rune_desktop_line_extract_ink(native, bytes.lowerBound, bytes.upperBound) else { return nil }
            let run = DesktopTextRun(native: ink, source: self, owner: bytes)
            lastOwnedInk = run
            return run
        }
    }

    #if os(Linux) || os(Windows) || os(Android)
    func singleOutline(at byte: Int32) -> DesktopOutlineIndex.Source? {
        var font: UInt64 = 0, glyph: UInt32 = 0
        var x: Float = 0, y: Float = 0
        let flags = rune_desktop_line_outline_single(native, byte, &font, &glyph, &x, &y)
        guard flags != 0 else { return nil }
        return .init(key: .init(font: font, index: UInt32.max - 1, glyph: glyph),
                     anchor: SIMD2(x, y), intrinsic: true, cjk: flags & 2 != 0)
    }

    func hintMetrics(at owner: Int32) -> MacOSHintMetrics? {
        var values = [Double](repeating: 0, count: 5)
        let valid = values.withUnsafeMutableBufferPointer {
            rune_desktop_line_apple_hint_metrics(native, owner, $0.baseAddress)
        }
        guard valid != 0 else { return nil }
        return MacOSHintMetrics(upem: values[0], xHeight: values[1], capHeight: values[2],
                                maxY: values[3], stemHeight: values[4])
    }

    func outlineRegions() -> [DesktopOutlineIndex.Region]? {
        var bounds: [DesktopOutlineIndex.Region] = []
        let ok = renderLock.withLock {
            withUnsafeMutablePointer(to: &bounds) { records in
                rune_desktop_line_outline_regions(native, { state, byte, left, top, right, bottom in
                    guard let state else { return }
                    let result = state.assumingMemoryBound(to: [DesktopOutlineIndex.Region].self)
                    result.pointee.append(.init(bytes: byte..<(byte + 1), left: left, right: right,
                                                top: top, bottom: bottom, maxRight: 0))
                }, records)
            }
        }
        guard ok != 0 else { return nil }
        // Native clusters name their first UTF-8 byte. Extend to the next scalar
        // boundary before querying its outlines, including on JNI and DirectWrite.
        var bytes = text
        return bytes.withUTF8 { utf8 in
            for i in bounds.indices {
                let start = Int(bounds[i].bytes.lowerBound)
                guard start >= 0 && start < utf8.count else { return nil }
                var end = start + 1
                while end < utf8.count && utf8[end] & 0xC0 == 0x80 { end += 1 }
                let r = bounds[i]
                bounds[i] = .init(bytes: Int32(start)..<Int32(end), left: r.left, right: r.right,
                                  top: r.top, bottom: r.bottom, maxRight: r.maxRight)
            }
            return bounds
        }
    }

    private func vectorPath(anchor: SIMD2<Float>, look: Int32, intrinsicOwner: Int32? = nil) -> BuiltOutline? {
        let path = DesktopOutlineCommands(anchor: anchor)
        let emit: RuneOutlineEmit = { context, command, x1, y1, x2, y2, x3, y3 in
            guard let context else { return }
            let path = Unmanaged<DesktopOutlineCommands>.fromOpaque(context).takeUnretainedValue()
            switch command {
            case 0: path.commands.append(.moveTo(path.point(x1, y1)))
            case 1: path.commands.append(.lineTo(path.point(x1, y1)))
            case 2: path.commands.append(.quadTo(path.point(x1, y1), path.point(x2, y2)))
            case 3: path.commands.append(.curveTo(path.point(x1, y1), path.point(x2, y2), path.point(x3, y3)))
            case 4: path.commands.append(.close)
            default: break
            }
        }
        let exported = renderLock.withLock {
            let context = Unmanaged.passUnretained(path).toOpaque()
            #if os(Linux)
            return rune_linux_line_outline_fitted(native, intrinsicOwner ?? -1, font.sizePx, look, emit, context)
            #else
            if let intrinsicOwner {
                return rune_desktop_line_outline_unplaced(native, intrinsicOwner, emit, context)
            }
            return rune_desktop_line_outline(native, emit, context)
            #endif
        }
        guard exported != 0 else { return nil }
        return OutlineBuilder.build(commands: path.commands, upem: 1)
    }

    func outlineTile(x: Int, y: Int, width: Int, height: Int, phase: SIMD2<Int>,
                     owner: Range<Int32>?, smoothing: FontSmoothing, inkBucket: UInt8 = 0, atlas: GlyphAtlas) -> DesktopOutlineTile? {
        let bounds = SIMD4(Float(x) - Float(phase.x) / 60, Float(y) - Float(phase.y) / Float(GlyphAtlas.glidePhases),
                           Float(width), Float(height))
        guard let group = outlines(in: bounds, only: owner, smoothing: smoothing, inkBucket: inkBucket, atlas: atlas) else { return nil }
        return DesktopOutlineTile(group: group, width: width, height: height)
    }

    /// Composites only glyph bounds, retaining native fallback coverage on CPU-only renderers.
    func vectorMask(tile: DesktopOutlineTile, width: Int, height: Int, atlas: GlyphAtlas) -> [UInt8]? {
        return atlas.withOutlineStore { store in
            guard tile.generation == store.generation else { return nil }
            var result = [UInt8](repeating: 0, count: width * height)
            var writtenRight = [Int](repeating: 0, count: height)
            for part in tile.components {
                let b = part.rect
                let left = b.x, top = b.y, right = b.x + b.z, bottom = b.y + b.w
                let fill = part.fill
                let rowWidth = right - left
                let key = DesktopOutlineCoverageCache.Key(record: fill.record, hint: fill.hint, coverage: fill.coverage,
                    scale: fill.scale, radius: fill.radius, pen: fill.pen, width: rowWidth, height: bottom - top)
                let pixels = store.desktopCoverage.pixels(key, generation: store.generation) {
                    OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0,
                        width: UInt32(rowWidth), height: UInt32(bottom - top))
                }
                // Most of each letter lands on untouched texels. Only overhangs
                // or marks crossing earlier ink need per-pixel source-over.
                pixels.withUnsafeBufferPointer { source in
                    result.withUnsafeMutableBufferPointer { destination in
                        for row in top..<bottom {
                            let src = source.baseAddress! + (row - top) * rowWidth
                            let dst = destination.baseAddress! + row * width + left
                            let overlap = max(0, min(rowWidth, writtenRight[row] - left))
                            for col in 0..<overlap where src[col] != 0 {
                                let a = Int(src[col])
                                dst[col] = UInt8(a + (Int(dst[col]) * (255 - a) + 127) / 255)
                            }
                            if overlap < rowWidth {
                                (dst + overlap).update(from: src + overlap, count: rowWidth - overlap)
                            }
                            writtenRight[row] = max(writtenRight[row], right)
                        }
                    }
                }
            }
            return result
        }
    }

    func outlines(in tile: SIMD4<Float>, only owner: Range<Int32>?, smoothing: FontSmoothing,
                  inkBucket: UInt8 = 0, atlas: GlyphAtlas) -> TextOutlineGroup? {
        #if os(Android)
        guard rune_android_text_outlines_available() != 0 else { return nil }
        #endif
        #if os(Windows) || os(Android)
        // Native design outlines omit the light-autohinted glyph shape. Keep the
        // platform's rasterized coverage for the modes that require fitted curves.
        guard smoothing != .hinted && smoothing != .hintedGpu else { return nil }
        #endif
        // A color cluster inside this tile refuses its outline below. Monochrome
        // clusters remain eligible even when the same shaped line contains emoji.
        guard tile.z > 0, tile.w > 0 else { return nil }
        let index: DesktopOutlineIndex
        if let existing = renderLock.withLock({ outlineIndex }) {
            index = existing
        } else {
            // Indexing snapshots shaped clusters, which also acquire the run lock.
            let candidate = DesktopOutlineIndex(self)
            index = renderLock.withLock {
                if let outlineIndex { return outlineIndex }
                outlineIndex = candidate
                return candidate
            }
        }
        let look: Int32
        #if os(Linux)
        switch smoothing {
        case .hinted, .hintedGpu: look = Int32(RUNE_LINUX_HINT_AUTO)
        case .windfoilChromium, .windfoilRgb: look = Int32(RUNE_LINUX_HINT_CHROMIUM)
        default: look = Int32(RUNE_LINUX_HINT_DESIGN)
        }
        #else
        look = 0
        #endif
        let ctx = atlas.displayContext
        let profile = ctx.profile
        let effectiveSubpixel = ctx.effectiveSubpixel(for: smoothing, dualSourceSupported: true)
        let lcdFilter = ctx.effectiveLcdFilter
        let subpixelActive = effectiveSubpixel.isSubpixel && smoothing != .slug
        let packedCoverage = subpixelActive ? lcdOutlineCoverageMode(layout: effectiveSubpixel, filter: lcdFilter) : 0
        let firPad = subpixelActive ? GlyphOutline.firPadding(forCoverage: packedCoverage) : (padX: Float(0), padY: Float(0))
        let usesOLEDDilation = profile.oledMode && profile.stemDarkeningEnabled
        let size = SIMD2(tile.z, tile.w)
        let coverage: UInt32 = smoothing == .slug ? 1 : (subpixelActive ? 2 : 0)
        let keyDisc = ctx.desktopMaskKeyDiscriminator(for: smoothing)
        let tileKey = DesktopOutlineIndex.Tile(bounds: tile, owner: owner, smoothing: smoothing,
                                               inkBucket: inkBucket, displayProfileBits: keyDisc.profileBits,
                                               subpixelMode: keyDisc.subpixelMode, lcdFilterMode: keyDisc.lcdFilterMode,
                                               geometryHash: keyDisc.geometryHash)
        let reach: Float = (smoothing == .windfoil || usesOLEDDilation || firPad.padX > 0 || firPad.padY > 0) ? 2 : 0
        return atlas.withOutlineStore { store -> TextOutlineGroup? in
            if let group = index.group(for: tileKey, store: store) { return group }
            let first = partitionPoint(index.regions) { $0.maxRight + reach <= tile.x }
            var glyphs: [TextOutlineGlyph] = []
            for region in index.regions[first...] {
                if region.left - reach >= tile.x + tile.z { break }
                if region.right + reach <= tile.x || region.top - reach >= tile.y + tile.w || region.bottom + reach <= tile.y { continue }
                if let owner, !owner.overlaps(region.bytes) { continue }
                let source = index.source(for: region, run: self)
                #if os(Windows) || os(Android)
                // At small sizes Rust uses the font's fitted CJK outline.
                if source.cjk && font.sizePx <= 24 { return nil }
                #endif
                var key = source.key
                key.hinted = UInt64(look)
                let found = store.glyph(key) {
                    if source.intrinsic {
                        return vectorPath(anchor: .zero, look: look, intrinsicOwner: region.bytes.lowerBound)
                    }
                    return ownedInk(region.bytes)?.vectorPath(anchor: source.anchor, look: look)
                }
                // Spaces have no region. A nonempty native mask without a vector
                // path (e.g. a bitmap-only face) must continue using the whole tile.
                guard case .outline(let entry) = found else { return nil }
                var pen = source.anchor - SIMD2(tile.x, tile.y)
                if source.intrinsic {
                    let whole = smoothing == .hinted || (source.cjk && font.sizePx <= 24 && smoothing != .hintedGpu)
                    pen.x = whole ? pen.x.rounded() : (pen.x * 4).rounded() / 4
                }
                let radius: Double
                if smoothing == .windfoil {
                    radius = profile.oledMode
                        ? OutlineDilation.appleDilation(ppem: font.sizePx, inkBucket: inkBucket,
                                                        ttHinted: source.cjk && font.sizePx <= 24,
                                                        oledHalationCompensation: profile.halationCompensationEnabled,
                                                        scale: ctx.scale)
                        : GlyphOutline.dilation(ppem: font.sizePx, inkBucket: inkBucket, ttHinted: source.cjk && font.sizePx <= 24)
                } else if usesOLEDDilation && (smoothing == .windfoilChromium || smoothing == .windfoilRgb || smoothing == .slug) {
                    radius = OutlineDilation.oledRadius(ppem: font.sizePx, inkBucket: inkBucket, scale: ctx.scale, enabled: true)
                } else {
                    radius = 0
                }
                var hint: UInt32 = 0
                if smoothing == .windfoil, !profile.disableHardYSnapping, !(source.cjk && font.sizePx <= 24),
                   MacOSHinter.eligible(ppem: Double(font.sizePx)),
                   let metrics = index.hintMetrics(for: source, region: region, run: self),
                   let transform = MacOSHinter.autohint(metrics, ppem: Double(font.sizePx), d: radius) {
                    hint = store.hint(transform.values)
                }
                let outline = GlyphOutline(pen: pen, scale: 1,
                    zoom: 1, record: entry.record, hint: hint, radius: Float(radius), coverage: coverage)
                let bounds = outline.rect(bbox: entry.bbox, padX: firPad.padX, padY: firPad.padY)
                let left = max(0, bounds.x), top = max(0, bounds.y)
                let right = min(size.x, bounds.x + bounds.z), bottom = min(size.y, bounds.y + bounds.w)
                if right > left && bottom > top {
                    glyphs.append(TextOutlineGlyph(rect: SIMD4(left, top, right - left, bottom - top), outline: outline))
                }
            }
            guard !glyphs.isEmpty else { return nil }
            let group = TextOutlineGroup(size: size, glyphs: glyphs, smoothing: smoothing, generation: store.generation)
            index.remember(group, for: tileKey, store: store)
            return group
        }
    }
    #endif

    deinit { rune_desktop_line_destroy(native) }

    func maskEntry(key: DesktopMaskKey, size: SIMD2<Int>, owner: Range<Int32>?, cache: Bool, atlas: GlyphAtlas,
                   shareBrowserCoverage: Bool = false, fallback: () -> [UInt8]?) -> GlyphAtlas.Entry? {
        var prepared: DesktopOutlineTile?
        func tile() -> DesktopOutlineTile? {
            #if os(Linux) || os(Windows) || os(Android)
            guard let mode = key.outlineMode else { return nil }
            if prepared == nil {
                prepared = outlineTile(x: key.x, y: key.y, width: size.x, height: size.y, phase: key.phase,
                                       owner: owner, smoothing: mode, inkBucket: key.inkBucket, atlas: atlas)
            }
            #endif
            return prepared
        }
        return atlas.desktopMask(key: cache ? key : nil, width: size.x, height: size.y,
                                 shareBrowserCoverage: shareBrowserCoverage, deferredTile: tile) {
            #if os(Linux) || os(Windows) || os(Android)
            if let tile = tile(), let bytes = vectorMask(tile: tile, width: size.x, height: size.y, atlas: atlas) { return bytes }
            #endif
            return fallback()
        }
    }

    func nativeByte(_ byte: Int) -> Int32 {
        guard !tabPadding.isEmpty else { return Int32(byte) }
        let count = partitionPoint(tabPadding) { $0.offset < byte }
        return Int32(byte + (count == 0 ? 0 : tabPadding[count - 1].cumulative))
    }

    #if os(Windows)
    func windowsCells(for text: String, startingAt first: Int, marked: TextSystem.MarkedPillText?, isPureASCII: Bool = false) -> [RuneWindowsCell] {
        let hasMarked = marked != nil
        let hasTabs = !tabPadding.isEmpty
        if isPureASCII && !hasMarked && !hasTabs {
            let n = text.utf8.count
            guard n > 0 else { return [] }
            var cells = [RuneWindowsCell](unsafeUninitializedCapacity: n) { buf, count in
                let ptr = buf.baseAddress!
                let base = Int32(first)
                for i in 0..<n {
                    let s = base &+ Int32(i)
                    ptr[i] = RuneWindowsCell(start: s, end: s &+ 1, left: 0, advance: 0, caret: 0, end_caret: 0, direction: 0)
                }
                count = n
            }
            cells.withUnsafeMutableBufferPointer { buf in
                rune_windows_line_cells(native, buf.baseAddress, Int32(n))
            }
            return cells
        }
        var cells: [RuneWindowsCell] = []
        cells.reserveCapacity(text.utf8.count)
        var byte = first
        if !hasMarked && !hasTabs {
            for character in text {
                let length = character.utf8.count
                let start = Int32(byte)
                byte += length
                cells.append(RuneWindowsCell(start: start, end: Int32(byte),
                                             left: 0, advance: 0, caret: 0, end_caret: 0, direction: 0))
            }
        } else {
            for character in text {
                let length = character.utf8.count
                let start = marked?.byteOffset(byte) ?? byte
                byte += length
                cells.append(RuneWindowsCell(start: nativeByte(start), end: nativeByte(start + length),
                                             left: 0, advance: 0, caret: 0, end_caret: 0, direction: 0))
            }
        }
        if !cells.isEmpty {
            let count = Int32(cells.count)
            cells.withUnsafeMutableBufferPointer { buf in
                rune_windows_line_cells(native, buf.baseAddress, count)
            }
        }
        return cells
    }
    #endif

    #if os(WASI)
    func browserCells(for text: String, startingAt first: Int, marked: TextSystem.MarkedPillText?,
                      reportSource: Bool) -> [RuneBrowserCell] {
        var byte = first
        var cells = text.map { character in
            let length = character.utf8.count
            let start = marked?.byteOffset(byte) ?? byte
            byte += length
            return RuneBrowserCell(start: nativeByte(start), end: nativeByte(start + length),
                                  left: 0, advance: 0, caret: 0, end_caret: 0, direction: 0)
        }
        let count = Int32(cells.count)
        rune_browser_line_cells(native, &cells, count, reportSource ? 1 : 0)
        return cells
    }
    #endif

    func mask(x: Int, y: Int, width: Int, height: Int, phase: SIMD2<Int> = .zero,
              sourceColumns: Range<Int>? = nil, browserRGB: UInt32 = 0xffffff) -> [UInt8]? {
        renderLock.lock()
        defer { renderLock.unlock() }
        let dx = phase.x == 0 ? 0 : 1, dy = phase.y == 0 ? 0 : 1
        var pixels = [UInt8](repeating: 0, count: (width + dx) * (height + dy))
        let left = Int32(x - dx), top = Int32(y - dy), w = Int32(width + dx), h = Int32(height + dy)
        #if os(WASI)
        guard rune_browser_line_mask_ink(native, left, top, w, h, browserRGB, &pixels) != 0 else { return nil }
        #else
        guard rune_desktop_line_mask(native, left, top, w, h, &pixels) != 0 else { return nil }
        #endif
        return DesktopGlyphGlide.translate(pixels, width: width, height: height, channels: 1, phase: phase,
                                           x: x, sourceColumns: sourceColumns)
    }

    #if os(WASI)
    private weak var lastBrowserMask: BrowserGlyphMask?

    func browserMask(key: DesktopMaskKey, entry: GlyphAtlas.Entry) -> BrowserGlyphMask {
        renderLock.withLock {
            if let cached = lastBrowserMask, cached.key == key, cached.uv == entry.uv { return cached }
            let source = BrowserGlyphMask(run: self, key: key, entry: entry)
            lastBrowserMask = source
            return source
        }
    }
    #endif

    #if os(Windows)
    private weak var lastWindowsMask: WindowsGlyphMask?
    func windowsMask(bounds: SIMD4<Int32>, rect: SIMD4<Int>, phase: SIMD2<Int>, columns: Range<Int>?) -> WindowsGlyphMask {
        renderLock.withLock {
            if let tile = lastWindowsMask, tile.bounds == bounds, tile.rect == rect, tile.phase == phase, tile.columns == columns { return tile }
            // Never bilinearly smear 3-channel ClearType RGB across whole-pixel horizontal strides during
            // sub-pixel X glide; fall back to crisp grayscale R8 when phase.x != 0 and keep ClearType for
            // resting or pure vertical glide (phase.x == 0).
            let rgb: (() -> [UInt8]?)? = (font.clearType && phase.x == 0) ? { [self] in
                lcdMask(x: rect.x, y: rect.y, width: rect.z, height: rect.w, phase: phase, columns: columns)
            } : nil
            let tile = WindowsGlyphMask(bounds: bounds, rect: rect, phase: phase, columns: columns, rgb: rgb)
            lastWindowsMask = tile
            return tile
        }
    }

    private func lcdMask(x: Int, y: Int, width: Int, height: Int, phase: SIMD2<Int>, columns: Range<Int>?) -> [UInt8]? {
        renderLock.withLock {
            // Integer-snap X for 3-channel ClearType so R/G/B subpixels are never smeared horizontally.
            let safePhase = SIMD2(0, phase.y)
            let dy = safePhase.y == 0 ? 0 : 1
            var rgb = [UInt8](repeating: 0, count: width * (height + dy) * 3)
            guard rune_windows_line_lcd(native, Int32(x), Int32(y - dy), Int32(width), Int32(height + dy), &rgb) != 0 else { return nil }
            return DesktopGlyphGlide.translate(rgb, width: width, height: height, channels: 3, phase: safePhase, x: x, sourceColumns: columns)
        }
    }
    #endif

    func inkPlanes(x: Int, y: Int, width: Int, height: Int, phase: SIMD2<Int> = .zero, sourceColumns: Range<Int>? = nil) -> InkPlanes? {
        guard hasColor else { return nil }
        return renderLock.withLock {
            let rect = SIMD4(x, y, width, height)
            if let cached = lastColorTile, cached.rect == rect, cached.phase == phase, cached.sourceColumns == sourceColumns {
                return cached.planes
            }
            if let cached = previousColorTile, cached.rect == rect, cached.phase == phase, cached.sourceColumns == sourceColumns {
                previousColorTile = lastColorTile
                lastColorTile = cached
                return cached.planes
            }
            let dx = phase.x == 0 ? 0 : 1, dy = phase.y == 0 ? 0 : 1
            let w = Int32(width + dx), h = Int32(height + dy), left = Int32(x - dx), top = Int32(y - dy)
            var mask = [UInt8](repeating: 0, count: Int(w) * Int(h))
            var color = [UInt8](repeating: 0, count: mask.count * 4)
            guard rune_desktop_line_mask(native, left, top, w, h, &mask) != 0,
                  rune_desktop_line_color(native, left, top, w, h, &color) != 0 else {
                return nil
            }
            for pixel in stride(from: 0, to: color.count, by: 4) {
                let alpha = Int(color[pixel + 3])
                for i in pixel..<(pixel + 3) { color[i] = UInt8((Int(color[i]) * alpha + 127) / 255) }
            }
            let planes = InkPlanes(mask: DesktopGlyphGlide.translate(mask, width: width, height: height, channels: 1, phase: phase, x: x, sourceColumns: sourceColumns),
                                   color: DesktopGlyphGlide.translate(color, width: width, height: height, channels: 4, phase: phase, x: x, sourceColumns: sourceColumns),
                                   width: width, height: height)
            previousColorTile = lastColorTile
            lastColorTile = (rect, phase, sourceColumns, planes)
            return planes
        }
    }
}

#if os(WASI)
/// On desktop macOS the browser rasterizes different coverage for dark and light foregrounds.
/// All glyphs in the tile share a source, including selections and later recolors.
final class BrowserGlyphMask: @unchecked Sendable {
    private let run: DesktopTextRun
    fileprivate let key: DesktopMaskKey
    fileprivate let uv: SIMD4<Float>
    let size: SIMD2<Int>

    fileprivate init(run: DesktopTextRun, key: DesktopMaskKey, entry: GlyphAtlas.Entry) {
        self.run = run
        self.key = key
        self.uv = entry.uv
        self.size = entry.pixelSize
    }

    var geometryStyle: Int32 { run.geometryStyle }

    /// The host returns zero when it needs the complete native raster, one for an empty
    /// crop, or exclusive row bounds packed into a positive integer.
    func whiteRowBounds(_ columns: Range<Int>) -> Int32 {
        guard key.browserCell != nil, key.sourceColumns == nil else { return 0 }
        return rune_browser_line_mask_rows(run.native, Int32(key.x), Int32(key.y), Int32(size.x), Int32(size.y),
                                           Int32(columns.lowerBound), Int32(columns.upperBound), Int32(key.phase.x), Int32(key.phase.y))
    }

    func whiteMask() -> [UInt8]? {
        run.mask(x: key.x, y: key.y, width: size.x, height: size.y, phase: key.phase, sourceColumns: key.sourceColumns)
    }

    func sharesGeometry(with other: BrowserGlyphMask) -> Bool {
        self === other || (run === other.run && size == other.size && key.x == other.key.x && key.y == other.key.y
                           && key.phase == other.key.phase && key.sourceColumns == other.key.sourceColumns)
    }

    static func rgb(ink: SIMD4<Float>, encoded: Bool) -> UInt32? {
        func byte(_ value: Float) -> UInt32 {
            let v = encoded ? min(1, max(0, value)) : RefShader.linearToSRGB(value)
            return UInt32((v * 255).rounded())
        }
        guard ink.x.isFinite, ink.y.isFinite, ink.z.isFinite else { return nil }
        return (byte(ink.x) << 16) | (byte(ink.y) << 8) | byte(ink.z)
    }

    func resolve(ink: SIMD4<Float>, encoded: Bool, atlas: GlyphAtlas) -> (offset: SIMD4<Float>, page: UInt16)? {
        guard let rgb = Self.rgb(ink: ink, encoded: encoded), rgb != key.browserRGB else { return nil }
        guard let entry = atlas.browserMask(source: self, rgb: rgb, key: key, size: size, bitmap: {
            run.mask(x: key.x, y: key.y, width: size.x, height: size.y, phase: key.phase,
                     sourceColumns: key.sourceColumns, browserRGB: rgb)
        }) else { return nil }
        return (entry.uv - uv, entry.page)
    }
}
#endif

/// The paragraph strut and an inline element's own box use their declared faces, even if
/// a fallback face draws some of their text. Share these probes across wraps of one layout.
#if os(Linux) || os(Windows) || os(Android)
/// A shaped coverage tile can be painted several times with different foregrounds.
/// Preserve its native cluster and crop, then reuse the same curves and mask allocator at paint time.
final class DesktopGlyphInk: @unchecked Sendable {
    private let run: DesktopTextRun
    private let key: DesktopMaskKey
    private let size: SIMD2<Int>
    private let owner: Range<Int32>?
    private let columns, rows: Range<Int>

    fileprivate init(run: DesktopTextRun, key: DesktopMaskKey, size: SIMD2<Int>, owner: Range<Int32>?,
                     columns: Range<Int>, rows: Range<Int>) {
        self.run = run
        self.key = key
        self.size = size
        self.owner = owner
        self.columns = columns
        self.rows = rows
    }

    func resolve(_ source: PositionedGlyph, rect: SIMD4<Float>, bucket: UInt8, atlas: GlyphAtlas)
        -> (PositionedGlyph, SIMD4<Float>) {
        let displayCtx = atlas.displayContext
        let profile = displayCtx.profile
        let targetBucket = profile.oledMode ? min(4, bucket) : GlyphAtlas.dilationBucket(bucket, ppem: key.font.sizePx)
        let currentBucket = profile.oledMode ? min(4, key.inkBucket) : GlyphAtlas.dilationBucket(key.inkBucket, ppem: key.font.sizePx)
        guard targetBucket != currentBucket else { return (source, rect) }
        var variant = key
        variant.inkBucket = targetBucket
        let disc = displayCtx.desktopMaskKeyDiscriminator(for: key.outlineMode ?? .windfoil)
        variant.displayProfileBits = disc.profileBits
        variant.subpixelMode = disc.subpixelMode
        variant.lcdFilterMode = disc.lcdFilterMode
        variant.geometryHash = disc.geometryHash
        guard let entry = run.maskEntry(key: variant, size: size, owner: owner, cache: true, atlas: atlas, fallback: { nil }),
              let covered = atlas.desktopCoveredRows(of: entry, columns: columns) else { return (source, rect) }
        var glyph = source
        let du = (entry.uv.z - entry.uv.x) / Float(size.x)
        let dv = (entry.uv.w - entry.uv.y) / Float(size.y)
        glyph.uv = SIMD4(entry.uv.x + Float(columns.lowerBound) * du, entry.uv.y + Float(covered.lowerBound) * dv,
                         entry.uv.x + Float(columns.upperBound) * du, entry.uv.y + Float(covered.upperBound) * dv)
        glyph.atlasPage = entry.page
        let clipped = SIMD4(Float(key.x + columns.lowerBound) - Float(key.phase.x) / 60,
                            Float(key.y + covered.lowerBound) - Float(key.phase.y) / Float(GlyphAtlas.glidePhases),
                            Float(columns.count), Float(covered.count))
        glyph.outlineGroup = run.outlines(in: clipped, only: owner, smoothing: key.outlineMode ?? .windfoil, inkBucket: targetBucket, atlas: atlas)
        let pixel = rect.w / Float(rows.count)
        let offset = Float(covered.lowerBound - rows.lowerBound)
        return (glyph, SIMD4(rect.x, rect.y + offset * pixel, rect.z, Float(covered.count) * pixel))
    }
}
#endif

final class DesktopFaceBoxes {
    typealias Box = (ascentPx: Float, descentPx: Float)
    private var measured: [DesktopFont: Box] = [:]
    #if os(WASI)
    // A TextSystem replaces this cache at each font epoch. The host token identifies
    // its registered face, CSS pixel size and DPR within this reactor and document.
    // Swift also keys by the run length, logical scale and registered-ink reporting.
    fileprivate typealias GeometryKey = SIMD4<UInt32>
    fileprivate typealias Geometry = (samples: [RuneBrowserCell], offsets: [Float])
    private var browserGeometry: [GeometryKey: Geometry] = [:]

    fileprivate func geometry(_ key: GeometryKey) -> Geometry? {
        lock.withLock { browserGeometry[key] }
    }

    fileprivate func remember(_ geometry: Geometry, as key: GeometryKey) {
        lock.withLock {
            if browserGeometry.count >= 128 { browserGeometry.removeAll(keepingCapacity: true) }
            browserGeometry[key] = geometry
        }
    }
    #endif
    #if os(Windows) || os(Linux) || os(WASI)
    private let lock = NSLock()
    #endif

    func box(for font: DesktopFont) -> Box? {
        #if os(Windows) || os(Linux) || os(WASI)
        lock.lock()
        defer { lock.unlock() }
        #endif
        if let box = measured[font] { return box }
        guard let box = DesktopTextRun(text: " ", font: font)?.boxMetrics else { return nil }
        #if os(Windows) || os(Linux) || os(WASI)
        if measured.count >= 64 { measured.removeAll(keepingCapacity: true) }
        #endif
        measured[font] = box
        return box
    }
}

final class DesktopTextLine {
    struct MarkerPosition {
        let left: Float
        let width: Float
        let rtl: Bool
    }

    struct Cell {
        let character: Character
        let byte: Int
        let byteEnd: Int
        let advance: Float
        let left: Float
        let right: Float
        let caret: Float
        // The sign is the visual direction. On the web, magnitude two records a
        // registered face in the original run even when a bidi reference supplies the sign.
        fileprivate let direction: Int8
        var isRTL: Bool { direction < 0 }
        let endCaret: Float
        fileprivate let run: DesktopTextRun
        fileprivate let nativeBytes: Range<Int32>
        fileprivate let localLeft, localRight: Float
        #if os(Linux) || os(Windows)
        var qualityGlyphSource: (handle: OpaquePointer, bytes: Range<Int32>, ascent: Float) {
            (run.native, nativeBytes, run.layoutMetrics.ascent)
        }
        #endif
    }

    /// Native cells stay in visual order. A single-byte LTR line also has one
    /// cell per successive UTF-8 offset, so a byte lookup can index it directly.
    #if os(WASI)
    /// A measured LTR label only needs its native selection advances and editing offsets.
    /// Keep the run once and project a full cell only for consumers that need its ink.
    fileprivate final class BrowserCells {
        let run: DesktopTextRun
        let bytes: [UInt8]
        let start: Int
        let samples: [RuneBrowserCell]
        let offsets: [Float]
        let scale: Float

        init?(run: DesktopTextRun, text: String, start: Int, samples: [RuneBrowserCell], scale: Float) {
            guard !samples.isEmpty, samples.count == text.utf8.count else { return nil }
            if run.fixedPitchBytes == nil, !text.utf8.allSatisfy({ (32...126).contains($0) }) { return nil }
            // A native selection may overhang its trailing caret by a subpixel.
            // Keep both quantities and use the full layout's ordered-edge test.
            func edge(_ x: Float) -> Int64 { Int64((Double(x) * 1024).rounded()) }
            var previousEnd = samples[0].caret
            var previousRight = Int64.min
            var pen: Float = 0
            var offsets: [Float] = [0]
            offsets.reserveCapacity(samples.count + 1)
            for (i, sample) in samples.enumerated() {
                let lo = edge(sample.left), hi = edge(sample.end_caret), right = edge(sample.left + sample.advance)
                guard sample.start == i, sample.end == i + 1, sample.direction == 1 || sample.direction == 2,
                      sample.caret == sample.left, sample.caret == previousEnd,
                      hi > lo, right > lo, hi > previousRight else { return nil }
                previousEnd = sample.end_caret
                previousRight = max(previousRight, right)
                pen += sample.advance / scale
                offsets.append(pen)
            }
            self.run = run
            self.bytes = run.fixedPitchBytes ?? Array(text.utf8)
            self.start = start
            self.samples = samples
            self.offsets = offsets
            self.scale = scale
        }

        init(run: DesktopTextRun, bytes: [UInt8], start: Int, geometry: DesktopFaceBoxes.Geometry, scale: Float) {
            self.run = run
            self.bytes = bytes
            self.start = start
            self.samples = geometry.samples
            self.offsets = geometry.offsets
            self.scale = scale
        }

        func cell(_ i: Int) -> Cell {
            let sample = samples[i], byte = start + i
            let character = Character(Unicode.Scalar(bytes[i]))
            return Cell(character: character, byte: byte, byteEnd: byte + 1,
                advance: sample.advance / scale, left: offsets[i], right: offsets[i + 1],
                caret: offsets[i], direction: Int8(sample.direction), endCaret: offsets[i + 1],
                run: run, nativeBytes: sample.start..<sample.end,
                localLeft: sample.left, localRight: sample.left + sample.advance)
        }
    }
    #endif

    struct Cells {
        private let stored: [Cell]
        #if os(WASI)
        private let compact: BrowserCells?
        var measuredOffsets: [Float]? { compact?.offsets }
        fileprivate init(_ compact: BrowserCells) {
            self.compact = compact
            stored = []
            start = compact.start
            indexByByte = nil
            hasRTL = false
        }
        #endif
        #if os(WASI)
        struct Values: RandomAccessCollection {
            fileprivate let stored: [Cell]
            fileprivate let compact: BrowserCells?

            var startIndex: Int { 0 }
            var endIndex: Int { compact?.samples.count ?? stored.count }
            subscript(index: Int) -> Cell { compact?.cell(index) ?? stored[index] }
        }
        var values: Values { Values(stored: stored, compact: compact) }
        #else
        var values: [Cell] { stored }
        #endif
        let hasRTL: Bool
        var isUnitByte: Bool { indexByByte == nil }
        private let start: Int
        private let indexByByte: [Int: Int]?

        init(_ values: [Cell], start: Int) {
            self.stored = values
            #if os(WASI)
            compact = nil
            #endif
            self.start = start
            self.hasRTL = values.contains(where: \.isRTL)
            if values.indices.allSatisfy({ values[$0].byte == start + $0 }) {
                indexByByte = nil
            } else {
                var index = Dictionary<Int, Int>(minimumCapacity: values.count)
                for i in values.indices { index[values[i].byte] = i }
                indexByByte = index
            }
        }

        subscript(byte: Int) -> Cell? {
            if let indexByByte { return indexByByte[byte].map { stored[$0] } }
            let (index, overflow) = byte.subtractingReportingOverflow(start)
            guard !overflow else { return nil }
            #if os(WASI)
            if let compact { return compact.samples.indices.contains(index) ? compact.cell(index) : nil }
            #endif
            return stored.indices.contains(index) ? stored[index] : nil
        }
    }

    let cells: Cells
    let leadingMarkers: [Int: MarkerPosition]
    let trailingMarkers: [Int: MarkerPosition]
    let width: Float
    let baseline: Float
    let strutBaselinePx: Float
    /// Vertical extents relative to the baseline, taken from the native rasterizer's
    /// run metrics without allocating a mask. A line of spaces has an empty interval.
    #if os(Windows)
    private let runs: [DesktopTextRun]
    private let inkBoundsLock = NSLock()
    private var cachedInkBoundsPx: (top: Float, bottom: Float)?
    fileprivate var inkBoundsPx: (top: Float, bottom: Float) {
        inkBoundsLock.withLock {
            if let cached = cachedInkBoundsPx { return cached }
            var top = Float.infinity, bottom = -Float.infinity
            for run in runs {
                let m = run.metrics
                if m.ink_height > 0, m.ink_width > 0 {
                    let t = Float(m.ink_y) - m.ascent
                    top = min(top, t)
                    bottom = max(bottom, t + Float(m.ink_height))
                }
            }
            let result = (top, bottom)
            cachedInkBoundsPx = result
            return result
        }
    }
    fileprivate var inkTopPx: Float { inkBoundsPx.top }
    fileprivate var inkBottomPx: Float { inkBoundsPx.bottom }
    #else
    fileprivate let inkTopPx, inkBottomPx: Float
    #endif
    let strutAscentPt: Float
    let strutFontHeightPt: Float
    let glyphEndPt: Float
    let growth: (over: Float, under: Float)
    // Secret text may reuse tiles within this layout call, without inserting its contents
    // into the persistent atlas lookup. TextRun's persistent cell path uses cache == true.
    private var transientTiles: [DesktopMaskKey: GlyphAtlas.Entry] = [:]
    private let scale: Float
    private let smoothing: FontSmoothing

    init?(text: String, start: Int, style: TextStyle, families: (sans: String, mono: String), language: String?, scale: Float,
          faceBoxes: DesktopFaceBoxes = DesktopFaceBoxes(), cutsCodePadding: Bool = false,
          pillRanges: [Range<Int>] = [], tabs: DesktopTabStops? = nil, span: ((Int) -> TextSpan?)? = nil,
          stretch requestedStretch: ((Character, Int) -> Float)? = nil,
          extra: ((Int, Int) -> (leading: Float, trailing: Float))? = nil,
          displayContext: ResolvedTextContext = .headlessDefault) {
        guard !text.isEmpty else { return nil }
        let stretch = requestedStretch ?? { _, _ in 0 }
        #if os(WASI)
        var compact: BrowserCells?
        #endif
        self.scale = scale
        self.smoothing = style.fontSmoothing
        DefaultFonts.registerIfNeeded()
        // Keep spans with equal font settings together. Decoration and color boundaries
        // can then divide the same shaped ligature without changing its advance.
        var groups: [(start: Int, font: DesktopFont, text: String, inlineHeightPx: Float?)] = []
        let baseFont = DesktopFont(style: style, span: nil, families: families, language: language, scale: scale, displayContext: displayContext)
        let tabs = tabs ?? DesktopTabStops(text, start: start) { style.family.isMonospace || span?($0)?.monospace == true }
        let lineHeightPx = style.resolvedLineHeight * scale
        if let span {
            var byte = start
            var lastSpan: TextSpan?
            var font = baseFont
            var inlineHeightPx: Float?
            var groupStartIdx = text.startIndex
            var groupStartByte = start
            var groupFont: DesktopFont?
            var groupInlineHeightPx: Float?
            var idx = text.startIndex
            while idx < text.endIndex {
                let nextIdx = text.index(after: idx)
                let ch = text[idx]
                let nextSpan = span(byte)
                if nextSpan != lastSpan {
                    font = DesktopFont(style: style, span: nextSpan, families: families, language: language, scale: scale, displayContext: displayContext)
                    inlineHeightPx = nil
                    if let nextSpan, nextSpan.monospace || nextSpan.size != nil {
                        let isPadding = cutsCodePadding && !nextSpan.monospace
                            && (nextSpan.size ?? style.size) < style.size
                            && nextSpan.text.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
                        if !isPadding {
                            // Resolve relative line height at the authored point size, before the
                            // device scale can round the span size across a quantization boundary.
                            inlineHeightPx = nextSpan.size.map { lineHeightPx / style.size * $0 } ?? lineHeightPx
                        }
                    }
                    lastSpan = nextSpan
                }
                if let currentFont = groupFont {
                    if currentFont == font {
                        if let inlineHeightPx { groupInlineHeightPx = inlineHeightPx }
                    } else {
                        groups.append((groupStartByte, currentFont, String(text[groupStartIdx..<idx]), groupInlineHeightPx))
                        groupStartIdx = idx
                        groupStartByte = byte
                        groupFont = font
                        groupInlineHeightPx = inlineHeightPx
                    }
                } else {
                    groupStartIdx = idx
                    groupStartByte = byte
                    groupFont = font
                    groupInlineHeightPx = inlineHeightPx
                }
                byte += ch.utf8.count
                idx = nextIdx
            }
            if let currentFont = groupFont {
                groups.append((groupStartByte, currentFont, String(text[groupStartIdx..<text.endIndex]), groupInlineHeightPx))
            }
        } else {
            groups.append((start, baseFont, text, nil))
        }
        // Resolve the paragraph's visual order before dividing it into font runs.
        // A change of weight or family in the middle of Hebrew in an English sentence
        // must not turn those two styled runs into independent LTR paragraphs.
        // Pure-ASCII LTR text without pill markers never reorders across font groups,
        // so it skips the extra whole-line bidi DirectWrite layout and O(N log N) sort.
        let isolateLabels = style.byParagraphStart != nil
        let marked = TextSystem.MarkedPillText(text, start: start, ranges: pillRanges, isolateLabels: isolateLabels, padding: extra ?? { _, _ in (0, 0) })
        let hasMarkers = !(marked?.markers.isEmpty ?? true)
        let isPureASCII = text.utf8.allSatisfy { $0 < 0x80 && $0 != 13 }
        let needsBidi = hasMarkers || (groups.count > 1 && (style.direction == .rtl || !isPureASCII))
        let bidi = needsBidi ? DesktopTextRun(text: text, font: baseFont, start: start, marked: marked, tabs: tabs) : nil
        if hasMarkers && bidi == nil { return nil }
        struct PlacedCell {
            let character: Character
            let byte, end: Int
            let nativeBytes: Range<Int32>
            let left, right, advance, refLeft, refWidth, caret, endCaret: Float
            let run: DesktopTextRun
            let direction: Int8
            var isRTL: Bool { direction < 0 }
        }
        #if os(WASI)
        let reportInkSource = FontSmoothing.classic == .on && (style.fontSmoothing == .on || style.fontSmoothing == .systemDefault)
        #endif
        var visual: [PlacedCell] = []
        visual.reserveCapacity(text.utf8.count)
        #if os(Windows)
        var collectedRuns: [DesktopTextRun] = []
        collectedRuns.reserveCapacity(groups.count)
        #else
        var inkTop = Float.infinity, inkBottom = -Float.infinity
        #endif
        var boxes: [(ascentPx: Float, descentPx: Float, lineHeightPx: Float)] = []
        var ltrGroupOffset: Float = 0
        for group in groups {
            let groupIsolates: TextSystem.MarkedPillText?
            if isolateLabels {
                groupIsolates = groups.count == 1 && !hasMarkers ? marked
                    : TextSystem.MarkedPillText(group.text, start: group.start, ranges: pillRanges)
            } else {
                groupIsolates = nil
            }
            guard let run = DesktopTextRun(text: group.text, font: group.font, start: group.start, marked: groupIsolates, tabs: tabs) else { return nil }
            #if os(Windows)
            collectedRuns.append(run)
            #else
            let m = run.metrics
            if m.ink_height > 0, m.ink_width > 0 {
                let top = Float(m.ink_y) - m.ascent
                inkTop = min(inkTop, top)
                inkBottom = max(inkBottom, top + Float(m.ink_height))
            }
            #endif
            if let inlineHeightPx = group.inlineHeightPx {
                let metrics = faceBoxes.box(for: group.font) ?? run.boxMetrics
                boxes.append((metrics.ascentPx, metrics.descentPx, inlineHeightPx))
            }
            #if os(WASI)
            let ordinary = groups.count == 1 && bidi == nil && groupIsolates == nil && extra == nil
                && requestedStretch == nil && style.letterSpacing == 0
            var geometryKey: DesktopFaceBoxes.GeometryKey?
            if ordinary, let bytes = run.fixedPitchBytes {
                let token = run.geometryStyle
                if token != 0 {
                    let key = DesktopFaceBoxes.GeometryKey(UInt32(token), UInt32(bytes.count), scale.bitPattern, reportInkSource ? 1 : 0)
                    if let positions = faceBoxes.geometry(key) {
                        compact = BrowserCells(run: run, bytes: bytes, start: group.start, geometry: positions, scale: scale)
                        continue
                    }
                    geometryKey = key
                }
            }
            let samples = run.browserCells(for: group.text, startingAt: 0, marked: groupIsolates, reportSource: reportInkSource)
            let referenceSamples = bidi?.browserCells(for: group.text, startingAt: group.start - start, marked: marked, reportSource: false)
            if ordinary, let geometry = BrowserCells(run: run, text: group.text, start: group.start, samples: samples, scale: scale) {
                if let geometryKey { faceBoxes.remember((geometry.samples, geometry.offsets), as: geometryKey) }
                compact = geometry
                continue
            }
            #elseif os(Windows)
            let samples = run.windowsCells(for: group.text, startingAt: 0, marked: groupIsolates, isPureASCII: isPureASCII)
            let referenceSamples = bidi?.windowsCells(for: group.text, startingAt: group.start - start, marked: marked, isPureASCII: isPureASCII)
            #endif
            let offsetShift = bidi == nil ? ltrGroupOffset : 0
            var lastGroupEndCaret: Float = 0
            #if os(Windows)
            if isPureASCII && groupIsolates == nil && tabs.columns.isEmpty {
                let utf8Bytes = Array(group.text.utf8)
                for index in 0..<utf8Bytes.count {
                    let b = utf8Bytes[index]
                    let ch = Character(Unicode.Scalar(b))
                    let byte = group.start + index
                    let sample = samples[index], reference = referenceSamples?[index] ?? sample
                    let nativeBytes = sample.start..<sample.end
                    let left = sample.left, right = left + sample.advance
                    let advance = sample.advance
                    let direction = reference.direction
                    let refLeft = reference.left + offsetShift, refWidth = reference.advance
                    let caret = reference.caret + offsetShift, endCaret = reference.end_caret + offsetShift
                    lastGroupEndCaret = reference.end_caret
                    visual.append(PlacedCell(character: ch, byte: byte, end: byte + 1, nativeBytes: nativeBytes,
                        left: left, right: right, advance: advance, refLeft: refLeft, refWidth: refWidth,
                        caret: caret, endCaret: endCaret, run: run, direction: direction < 0 ? -1 : 1))
                }
                if bidi == nil { ltrGroupOffset += lastGroupEndCaret }
                continue
            }
            #endif
            var local = 0
            for (index, ch) in group.text.enumerated() {
                let end = local + ch.utf8.count
                let byte = group.start + local
                #if os(WASI)
                let sample = samples[index], reference = referenceSamples?[index] ?? sample
                let nativeBytes = sample.start..<sample.end
                let left = sample.left, right = left + sample.advance
                var advance = sample.advance
                let direction = reference.direction
                let magnitude: Int8 = abs(sample.direction) == 2 ? 2 : 1
                let refLeft = reference.left + offsetShift, refWidth = reference.advance
                let caret = reference.caret + offsetShift, endCaret = reference.end_caret + offsetShift
                lastGroupEndCaret = reference.end_caret
                #elseif os(Windows)
                let sample = samples[index], reference = referenceSamples?[index] ?? sample
                let nativeBytes = sample.start..<sample.end
                let left = sample.left, right = left + sample.advance
                var advance = sample.advance
                let direction = reference.direction
                let magnitude: Int8 = 1
                let refLeft = reference.left + offsetShift, refWidth = reference.advance
                let caret = reference.caret + offsetShift, endCaret = reference.end_caret + offsetShift
                lastGroupEndCaret = reference.end_caret
                #else
                var left: Float = 0, advance: Float = 0
                let localByte = groupIsolates?.byteOffset(local) ?? local
                let nativeBytes = run.nativeByte(localByte)..<run.nativeByte(localByte + ch.utf8.count)
                var direction = rune_desktop_line_cell(run.native, nativeBytes.lowerBound, nativeBytes.upperBound, &left, &advance)
                let magnitude: Int8 = 1
                let right = left + advance
                var refLeft = left + offsetShift, refWidth = advance
                let reference = bidi ?? run
                let refByte = bidi == nil ? localByte : marked?.byteOffset(byte - start) ?? (byte - start)
                let refStart = reference.nativeByte(refByte), refEnd = reference.nativeByte(refByte + ch.utf8.count)
                if bidi != nil {
                    direction = rune_desktop_line_cell(reference.native, refStart, refEnd, &refLeft, &refWidth)
                }
                let rawCaret = rune_desktop_line_caret(reference.native, refStart)
                let rawEndCaret = rune_desktop_line_caret(reference.native, refEnd)
                let caret = rawCaret + offsetShift
                let endCaret = rawEndCaret + offsetShift
                lastGroupEndCaret = rawEndCaret
                #endif
                if ch == "\t", let count = tabs.columns[byte] {
                    advance += Float(count - 1) * style.letterSpacing * scale
                }
                visual.append(PlacedCell(character: ch, byte: byte, end: group.start + end, nativeBytes: nativeBytes,
                    left: left, right: right, advance: advance, refLeft: refLeft, refWidth: refWidth,
                    caret: caret, endCaret: endCaret, run: run, direction: direction < 0 ? -magnitude : magnitude))
                local = end
            }
            if bidi == nil { ltrGroupOffset += lastGroupEndCaret }
        }
        #if os(Windows)
        runs = collectedRuns
        #else
        inkTopPx = inkTop
        inkBottomPx = inkBottom
        #endif
        guard let strut = faceBoxes.box(for: baseFont) else { return nil }
        strutAscentPt = strut.ascentPx / scale
        strutFontHeightPt = (strut.ascentPx + strut.descentPx) / scale
        strutBaselinePx = InlineCodeBox.quantizedBox(ascentPx: strut.ascentPx,
            descentPx: strut.descentPx, lineHeightPx: lineHeightPx).over
        growth = InlineCodeBox.lineGrowth(strut: strut, code: boxes, lineHeightPx: lineHeightPx)
        baseline = (strutBaselinePx + growth.over) / scale
        #if os(WASI)
        if let compact {
            leadingMarkers = [:]
            trailingMarkers = [:]
            cells = Cells(compact)
            width = compact.offsets.last!
            glyphEndPt = width
            return
        }
        #endif
        func edge(_ x: Float) -> Int64 { Int64((Double(x) * 1024).rounded()) }
        // In an ordinary LTR run each strong caret lands at the next selection's
        // leading edge. The trailing selection edge may overshoot that caret by
        // a fraction of a pixel. Keep both native values for ink and hit testing.
        if bidi == nil, extra == nil, let last = visual.last {
            var ordered = true
            var previousEnd = visual[0].caret
            var previousRight = Int64.min
            for cell in visual {
                let start = edge(cell.refLeft), end = edge(cell.endCaret)
                let right = edge(cell.refLeft + cell.refWidth)
                guard !cell.isRTL, cell.caret == cell.refLeft, cell.caret == previousEnd,
                      end > start, right > start, end > previousRight else { ordered = false; break }
                previousEnd = cell.endCaret
                previousRight = max(previousRight, right)
            }
            if ordered {
                var pen: Float = 0, glyphEnd: Float = 0
                var result: [Cell] = []
                result.reserveCapacity(visual.count)
                let terminalCaretAtRight = edge(last.endCaret) == edge(last.refLeft + last.refWidth)
                for cell in visual {
                    let left = pen, advance = cell.advance / scale
                    pen += advance + style.letterSpacing + stretch(cell.character, cell.byte)
                    glyphEnd = max(glyphEnd, pen)
                    let endCaret = cell.byte == last.byte && !terminalCaretAtRight ? left + advance : pen
                    result.append(Cell(character: cell.character, byte: cell.byte, byteEnd: cell.end,
                        advance: advance, left: left, right: pen, caret: left, direction: cell.direction, endCaret: endCaret,
                        run: cell.run, nativeBytes: cell.nativeBytes, localLeft: cell.left, localRight: cell.right))
                }
                leadingMarkers = [:]
                trailingMarkers = [:]
                cells = Cells(result, start: start)
                width = pen
                glyphEndPt = glyphEnd
                return
            }
        }
        visual.sort { $0.refLeft == $1.refLeft ? $0.byte < $1.byte : $0.refLeft < $1.refLeft }
        // The native strong caret can lie on the opposite edge of a mixed-direction run.
        // Preserve that visual edge as the actual font widths and inline spacing are applied.
        var edges: [Int64: Float] = [:]
        var intervals: [(left: Float, right: Float)] = []
        var widthPt: Float = 0
        var leading: [Int: MarkerPosition] = [:]
        var trailing: [Int: MarkerPosition] = [:]
        var marks: [(marker: TextSystem.MarkedPillText.Marker, left: Float, width: Float, rtl: Bool)] = []
        if let bidi, let marked {
            for marker in marked.markers {
                var left: Float = 0, width: Float = 0
                let direction = rune_desktop_line_cell(bidi.native, bidi.nativeByte(marker.shapedByte),
                    bidi.nativeByte(marker.shapedByte + 3), &left, &width)
                marks.append((marker, left, width, direction < 0))
            }
            marks.sort { $0.left < $1.left }
        }
        var nextMark = 0
        func placeMarks(before x: Float) {
            while nextMark < marks.count, marks[nextMark].left + marks[nextMark].width / 2 <= x {
                let mark = marks[nextMark]
                let position = MarkerPosition(left: widthPt, width: mark.marker.width, rtl: mark.rtl)
                if mark.marker.isLeading { leading[mark.marker.authoredByte] = position }
                else { trailing[mark.marker.authoredByte] = position }
                edges[edge(mark.left)] = widthPt
                widthPt += mark.marker.width
                edges[edge(mark.left + mark.width)] = widthPt
                nextMark += 1
            }
        }
        var lastGlyphEdge: Float = 0
        for cell in visual {
            placeMarks(before: cell.refLeft + cell.refWidth / 2)
            let padding: (leading: Float, trailing: Float) = hasMarkers ? (0, 0) : (extra?(cell.byte, cell.end) ?? (0, 0))
            let advance = cell.advance / scale + style.letterSpacing + stretch(cell.character, cell.byte)
            widthPt += cell.isRTL ? padding.trailing : padding.leading
            let left = widthPt
            lastGlyphEdge = max(lastGlyphEdge, left + advance)
            edges[edge(cell.refLeft)] = widthPt
            widthPt += advance + (cell.isRTL ? padding.leading : padding.trailing)
            intervals.append((left, widthPt))
            edges[edge(cell.refLeft + cell.refWidth)] = widthPt
        }
        placeMarks(before: .infinity)
        leadingMarkers = leading
        trailingMarkers = trailing
        var result: [Cell] = []
        result.reserveCapacity(visual.count)
        for (index, cell) in visual.enumerated() {
            let (left, right) = intervals[index]
            result.append(Cell(character: cell.character, byte: cell.byte, byteEnd: cell.end,
                advance: cell.advance / scale, left: left, right: right, caret: edges[edge(cell.caret)] ?? left, direction: cell.direction,
                endCaret: edges[edge(cell.endCaret)] ?? (left + cell.advance / scale),
                run: cell.run, nativeBytes: cell.nativeBytes, localLeft: cell.left, localRight: cell.right))
        }
        cells = Cells(result, start: start)
        width = widthPt
        glyphEndPt = lastGlyphEdge
    }

    /// Computes exact `InlineCodeBox.lineGrowth` for a wrapped LTR subrange of this paragraph
    /// without creating a per-line native DirectWrite layout during layout-only measurement.
    func inlineGrowth(for byteRange: Range<Int>, spans: [(utf8Range: Range<Int>, span: TextSpan)],
                      cutsCodePadding: Bool, style: TextStyle, faceBoxes: DesktopFaceBoxes) -> (over: Float, under: Float) {
        guard !spans.isEmpty, !byteRange.isEmpty else { return (0, 0) }
        let lineHeightPx = style.resolvedLineHeight * scale
        let first = partitionPoint(spans) { $0.utf8Range.upperBound <= byteRange.lowerBound }
        var boxes: [(ascentPx: Float, descentPx: Float, lineHeightPx: Float)] = []
        var i = first
        while i < spans.count && spans[i].utf8Range.lowerBound < byteRange.upperBound {
            let entry = spans[i]
            let span = entry.span
            if span.monospace || span.size != nil {
                let isPadding = cutsCodePadding && !span.monospace
                    && (span.size ?? style.size) < style.size
                    && span.text.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
                if !isPadding {
                    let overlapStart = max(byteRange.lowerBound, entry.utf8Range.lowerBound)
                    if let cell = cells[overlapStart] {
                        let inlineHeightPx = span.size.map { lineHeightPx / style.size * $0 } ?? lineHeightPx
                        let metrics = faceBoxes.box(for: cell.run.font) ?? cell.run.boxMetrics
                        boxes.append((metrics.ascentPx, metrics.descentPx, inlineHeightPx))
                    }
                }
            }
            i += 1
        }
        guard !boxes.isEmpty else { return (0, 0) }
        let strutAscentPx = strutAscentPt * scale
        let strutDescentPx = (strutFontHeightPt - strutAscentPt) * scale
        return InlineCodeBox.lineGrowth(strut: (strutAscentPx, strutDescentPx), code: boxes, lineHeightPx: lineHeightPx)
    }

    /// Projects relative UTF-8 caret offsets for an LTR wrapped slice of this paragraph.
    func sliceCharOffsets(for text: String, utf8Start: Int) -> [Float] {
        let len = text.utf8.count
        guard len > 0 else { return [0] }
        let originCaret = cells[utf8Start]?.caret ?? 0
        if cells.isUnitByte, let firstCell = cells[utf8Start] {
            let values = cells.values
            let base = utf8Start - (values.first?.byte ?? utf8Start)
            if base >= 0, base + len <= values.count, values[base].byte == firstCell.byte {
                return Array<Float>(unsafeUninitializedCapacity: len + 1) { buf, count in
                    for i in 0..<len {
                        buf[i] = values[base + i].caret - originCaret
                    }
                    buf[len] = values[base + len - 1].endCaret - originCaret
                    count = len + 1
                }
            }
        }
        var offsets = Array(repeating: Float.zero, count: len + 1)
        let lineEnd = utf8Start + len
        var byte = utf8Start
        for ch in text {
            let chLen = ch.utf8.count
            if let cell = cells[byte] {
                let rel = cell.caret - originCaret
                let first = byte - utf8Start
                for b in first..<(first + chLen) { offsets[b] = rel }
                if byte + chLen == lineEnd { offsets[first + chLen] = cell.endCaret - originCaret }
            }
            byte += chLen
        }
        return offsets
    }

    /// Join the visual cells of each decorated run before adding its CSS padding. This keeps
    /// decorations aligned to native clusters and lets the widest run determine the merged box.
    func appendDecorations(spans: [(utf8Range: Range<Int>, span: TextSpan)], index: (Int) -> Int?,
                           originX: Float, baselinePx: Float, style: TextStyle,
                           backgrounds: inout [(SIMD4<Float>, Color)], underlines: inout [SIMD4<Float>],
                           strikethroughs: inout [SIMD4<Float>], underlineEnds: inout [Float]) {
        struct Fragment {
            let spanIndex: Int
            let run: DesktopTextRun
            let left: Float
            var right: Float
        }
        var fragments: [Fragment] = []
        for cell in cells.values.sorted(by: { ($0.left, $0.byte) < ($1.left, $1.byte) }) {
            guard let i = index(cell.byte) else { continue }
            let span = spans[i].span
            guard span.background != nil || span.underline || span.strikethrough else { continue }
            if let last = fragments.last, last.spanIndex == i, last.run === cell.run,
               abs(last.right - cell.left) < 0.01 {
                fragments[fragments.count - 1].right = max(last.right, cell.right)
            } else {
                fragments.append(Fragment(spanIndex: i, run: cell.run, left: cell.left, right: cell.right))
            }
        }
        var merged: [InlineCodeBox.RunBackground] = []
        var previous: Int?
        let thickness = max(1, style.size * 0.07)
        for f in fragments where f.right - f.left > 0.01 {
            let span = spans[f.spanIndex].span, metrics = f.run.boxMetrics
            if span.underline {
                let y = baselinePx / scale + max(1, style.size * 0.12)
                underlines.append(SIMD4(originX + f.left, y, f.right - f.left, thickness))
                underlineEnds.append(originX + glyphEndPt)
            }
            if span.strikethrough {
                let y = baselinePx / scale - strutAscentPt * 0.35
                strikethroughs.append(SIMD4(originX + f.left, y, f.right - f.left, thickness))
            }
            guard let color = span.background else { continue }
            let cap = f.run.layoutMetrics.cap_height
            let v = InlineCodeBox.backgroundVertical(baselinePx: baselinePx, mono: span.monospace,
                ascentPx: metrics.ascentPx, descentPx: metrics.descentPx, capHeightPx: cap > 0 ? cap : nil,
                fontSizePx: f.run.font.sizePx)
            let pad = span.pad * scale
            let left = ((originX + f.left) * scale - pad).rounded()
            let right = ((originX + f.right) * scale + pad).rounded()
            let rect = SIMD4(left, v.top, right - left, v.bottom - v.top)
            InlineCodeBox.appendMerging(.init(rect: rect, color: color), pad: pad, into: &merged, last: &previous)
        }
        backgrounds.append(contentsOf: merged.map { ($0.rect / scale, $0.color) })
    }

    private struct Tile {
        let key: DesktopMaskKey
        let width, height, left, right: Int
    }

    // Rich paragraph paint divides line tiles at style/cell boundaries. An isolated
    // shaped cluster already contains only its owned glyphs, including overhangs.
    private func visitTiles(for cell: Cell, through endCell: Cell? = nil, size: SIMD2<Int>, phase: SIMD2<Int> = .zero, owned: DesktopTextRun? = nil, isolateCell: Bool = false, cropBrowserCell: Bool = false, _ body: (Tile) -> Void) {
        let run = owned ?? cell.run, m = run.metrics
        // A sufficiently bright Windfoil glyph can grow outside its platform ink bounds.
        let outset = smoothing == .windfoil && !run.hasColor ? 2 : 0
        let inkLeft = Int(m.ink_x) - outset, inkTop = Int(m.ink_y) - outset
        guard m.ink_width > 0, m.ink_height > 0 else { return }
        let nativeRight = Int(m.ink_x) + Int(m.ink_width) + outset
        let inkRight = nativeRight + (phase.x == 0 ? 0 : 1)
        let inkBottom = Int(m.ink_y) + Int(m.ink_height) + outset + (phase.y == 0 ? 0 : 1)
        let x0 = owned != nil || cell.localLeft < 0.01 ? inkLeft : max(inkLeft, Int(cell.localLeft.rounded()))
        let end = endCell?.localRight ?? cell.localRight
        let lastCell = owned != nil || end > m.advance - 0.01
        var x1 = lastCell ? inkRight : min(inkRight, Int(end.rounded()))
        var sourceColumns: Range<Int>?
        if isolateCell && owned == nil && phase.x != 0 {
            let right = lastCell ? nativeRight : min(nativeRight, Int(end.rounded()))
            guard x0 < right else { return }
            sourceColumns = x0..<right
            x1 = right + 1
        }
        guard x0 < x1, inkTop < inkBottom else { return }
        let firstTile = sourceColumns != nil ? x0 : inkLeft + (x0 - inkLeft) / size.x * size.x
        let tileRight = sourceColumns != nil ? x1 : inkRight
        for x in stride(from: firstTile, to: x1, by: size.x) {
            let w = min(size.x, tileRight - x)
            for y in stride(from: inkTop, to: inkBottom, by: size.y) {
                #if os(WASI)
                if cropBrowserCell, !isolateCell, owned == nil, let bytes = run.fixedPitchBytes {
                    let left = max(x0, x), right = min(x1, x + w)
                    // Keep the bilinear neighbors, including the original tile-edge gutter.
                    let start = max(x, left - 1), end = min(x + w, right + 1)
                    let height = min(size.y, inkBottom - y)
                    let pitch = m.advance / Float(bytes.count)
                    if pitch >= 5 {
                        // Derive the contributing glyphs from Canvas's native advance. DOM
                        // selection bounds can differ from the ink pen under custom page CSS.
                        // The verified ASCII face's outlines fit within one fixed-pitch cell.
                        // Include its neighbors for hinting, fractional glide and antialiasing.
                        let index = Int(cell.nativeBytes.lowerBound)
                        let sample: TextUTF8Key, first: Int, identity: Int32
                        if bytes.indices.contains(index),
                           Float(start - 1) >= Float(index - 1) * pitch + 2,
                           Float(end) <= Float(index + 2) * pitch - 2 {
                            // All source samples lie inside these three cells, with two more
                            // pixels to spare at either end for the native rasterizer.
                            let before = index > 0 ? Int32(bytes[index - 1]) : 0
                            let after = index + 1 < bytes.count ? Int32(bytes[index + 1]) : 0
                            sample = DesktopTextRun.singleCell
                            first = index
                            identity = (before << 16) | (Int32(bytes[index]) << 8) | after
                        } else {
                            first = min(bytes.count, max(0, Int(floor(Float(start - 1) / pitch)) - 1))
                            let last = min(bytes.count, max(first, Int(ceil(Float(end + 1) / pitch)) + 1))
                            sample = TextUTF8Key(String(decoding: bytes[first..<last], as: UTF8.self))
                            identity = Int32(last)
                        }
                        var key = DesktopMaskKey(text: sample, font: run.font, x: start, y: y, phase: phase)
                        key.browserCell = SIMD4(Int32(first), identity, Int32(end - start), Int32(height))
                        body(Tile(key: key, width: end - start, height: height, left: left, right: right))
                        continue
                    }
                }
                #endif
                let key = DesktopMaskKey(text: run.textKey, font: run.font, x: x, y: y,
                                         phase: phase, sourceColumns: sourceColumns, inkOwner: run.inkOwner)
                body(Tile(key: key, width: w, height: min(size.y, inkBottom - y),
                          left: max(x0, x), right: min(x1, x + w)))
            }
        }
    }

    /// Native shaping already placed and kerned the glyphs within the run. Only its
    /// translation into the layout (including justification and inline padding) is external.
    func hasVisibleInk(in window: TextRasterWindow?, baselinePx: Float, glide: Vec2) -> Bool {
        guard let window else { return true }
        let phase = DesktopGlyphGlide(glide)
        #if os(Windows)
        let (topPx, bottomPx) = inkBoundsPx
        #else
        let topPx = inkTopPx, bottomPx = inkBottomPx
        #endif
        let top = (baselinePx + topPx + Float(phase.whole.y)) / scale
        let bottom = (baselinePx + bottomPx + Float(phase.whole.y + (phase.phase.y == 0 ? 0 : 1))) / scale
        return topPx < bottomPx && window.intersects(top, bottom)
    }

    func runOriginPx(for cell: Cell, originX: Float) -> Float {
        (originX + cell.left) * scale - cell.localLeft
    }

    /// A native ligature can cover several editing cells. All its slices share its first
    /// logical byte for foreground paint and selection, including in visual RTL order.
    func clusterByte(for cell: Cell) -> Int {
        let start = cell.nativeBytes.lowerBound
        guard start > 0 else { return cell.byte }
        #if os(WASI)
        if cell.run.fixedPitchBytes != nil { return cell.byte }
        #elseif os(Windows)
        if cell.run.allUnitClusters { return cell.byte }
        #endif
        let owner = rune_desktop_line_cluster_owner(cell.run.native, start)
        guard owner >= 0, owner < start else { return cell.byte }
        let byte = cell.byte - Int(start - owner)
        if let candidate = cells[byte], candidate.run === cell.run, candidate.nativeBytes.contains(owner) {
            return byte
        }
        // Tabs and directional markers can add bytes only to the native string.
        return cells.values.first { $0.run === cell.run && $0.nativeBytes.contains(owner) }?.byte ?? cell.byte
    }

    #if os(Linux) || os(Windows) || os(Android)
    func outlineGroup(for glyph: PositionedGlyph, cell: Cell, originX: Float, baselineY: Float,
                      glide: Vec2, isolated: Bool, atlas: GlyphAtlas) -> TextOutlineGroup? {
        guard smoothing.isOutlineMode, glyph.uv != .zero else { return nil }
        let rect = glyph.rect * scale
        let run = cell.run
        let tile = SIMD4(rect.x - runOriginPx(for: cell, originX: originX) - glide.x,
            rect.y - baselineY * scale + run.layoutMetrics.ascent - glide.y, rect.z, rect.w)
        return run.outlines(in: tile, only: isolated ? cell.nativeBytes : nil, smoothing: smoothing, atlas: atlas)
    }
    #endif

    /// Per-line scratch cache so adjacent characters sharing a 256px desktop tile reuse its
    /// atlas lookup, column row bounds, and Windows mask wrapper without locking per character.
    struct LineTileCache {
        fileprivate var run: DesktopTextRun?
        fileprivate var x: Int = 0
        fileprivate var y: Int = 0
        fileprivate var width: Int = 0
        fileprivate var height: Int = 0
        fileprivate var phase: SIMD2<Int> = .zero
        fileprivate var sourceColumns: Range<Int>? = nil
        fileprivate var inkOwner: Range<Int32>? = nil
        fileprivate var outlineMode: FontSmoothing? = nil
        fileprivate var displayProfileBits: UInt16 = 0
        fileprivate var subpixelMode: UInt8 = 0
        fileprivate var lcdFilterMode: UInt8 = 0
        fileprivate var geometryHash: UInt32 = 0
        #if os(WASI)
        fileprivate var browserRGB: UInt32 = 0xffffff
        fileprivate var browserCell: SIMD4<Int32>? = nil
        #endif
        fileprivate var entry: GlyphAtlas.Entry? = nil
        #if os(Windows)
        fileprivate var windowsMask: WindowsGlyphMask? = nil
        #endif
        fileprivate var colMinRow: [UInt16] = []
        fileprivate var colMaxRow: [UInt16] = []
        fileprivate var hasColBounds: Bool = false

        init() {}
    }

    @inline(__always)
    func glyphs(for cell: Cell, through endCell: Cell? = nil, originX: Float, baselineY: Float, color: Color?,
                atlas: GlyphAtlas, cache: Bool, glidePx: Vec2 = .zero,
                restingXPx: Float? = nil, utf8Offset: Int? = nil, isolateCell: Bool = false,
                rasterWindow: TextRasterWindow? = nil) -> [PositionedGlyph] {
        var quads: [PositionedGlyph] = []
        appendGlyphs(for: cell, through: endCell, originX: originX, baselineY: baselineY,
                     color: color, atlas: atlas, cache: cache, glidePx: glidePx, restingXPx: restingXPx,
                     utf8Offset: utf8Offset, isolateCell: isolateCell, rasterWindow: rasterWindow, into: &quads)
        return quads
    }

    @inline(__always)
    func appendGlyphs(for cell: Cell, through endCell: Cell? = nil, originX: Float, baselineY: Float, color: Color?,
                      atlas: GlyphAtlas, cache: Bool, glidePx: Vec2 = .zero,
                      restingXPx: Float? = nil, utf8Offset: Int? = nil, isolateCell: Bool = false,
                      rasterWindow: TextRasterWindow? = nil, tileCache: UnsafeMutablePointer<LineTileCache>? = nil,
                      into quads: inout [PositionedGlyph]) {
        let owned = isolateCell ? cell.run.ownedInk(cell.nativeBytes) : nil
        appendGlyphs(for: cell, through: endCell, owned: owned, originX: originX, baselineY: baselineY,
                     color: color, atlas: atlas, cache: cache, glidePx: glidePx, restingXPx: restingXPx,
                     utf8Offset: utf8Offset, isolateCell: isolateCell, rasterWindow: rasterWindow,
                     tileCache: tileCache, into: &quads)
    }

    #if os(Linux)
    /// Paint Pango's glyphs in visual order. A ligature continuation owns an empty native
    /// slice; the cell at its first logical byte owns the complete mask, including overhang.
    func ownedGlyphs(originX: Float, baselineY: Float, atlas: GlyphAtlas, cache: Bool, glide: Vec2,
                     restingXPx: Float?, rasterWindow: TextRasterWindow?) -> [PositionedGlyph]? {
        var result: [PositionedGlyph] = []
        for cell in cells.values {
            guard let owned = cell.run.ownedInk(cell.nativeBytes) else { return nil }
            guard owned.metrics.ink_width > 0, owned.metrics.ink_height > 0 else { continue }
            appendGlyphs(for: cell, through: nil, owned: owned, originX: originX, baselineY: baselineY,
                         color: nil, atlas: atlas, cache: cache, glidePx: glide, restingXPx: restingXPx,
                         utf8Offset: cell.byte, isolateCell: true, rasterWindow: rasterWindow,
                         tileCache: nil, into: &result)
        }
        return result
    }
    #endif

    private func appendGlyphs(for cell: Cell, through endCell: Cell?, owned: DesktopTextRun?, originX: Float,
                              baselineY: Float, color: Color?, atlas: GlyphAtlas, cache: Bool, glidePx: Vec2,
                              restingXPx: Float?, utf8Offset: Int?, isolateCell: Bool,
                              rasterWindow: TextRasterWindow?, tileCache: UnsafeMutablePointer<LineTileCache>?,
                              into quads: inout [PositionedGlyph]) {
        let run = owned ?? cell.run
        let cluster = utf8Offset ?? (isolateCell ? cell.byte : clusterByte(for: cell))
        let localX = runOriginPx(for: cell, originX: originX)
        var maskX = localX, colorX = localX
        let colorGlide = DesktopGlyphGlide(glidePx)
        var maskGlide = colorGlide
        if let restingXPx {
            let absolute = restingXPx + localX
            let (pixel, phase) = TextBoxGeometry.glyphPen(at: absolute, ppem: run.font.sizePx, glide: glidePx.x, smoothing: smoothing)
            maskX = pixel - restingXPx
            maskGlide = DesktopGlyphGlide(Vec2(0, glidePx.y), horizontalPhase: phase)
            colorX = absolute.rounded() - restingXPx
        }
        #if os(WASI)
        // Secret layouts and system-fallback graphemes use their original transient/white masks.
        let usesBrowserInk = cache && (cell.direction == 2 || cell.direction == -2)
        let baseRGB: UInt32
        if usesBrowserInk, !run.hasColor {
            baseRGB = color.flatMap { BrowserGlyphMask.rgb(ink: SIMD4($0.r, $0.g, $0.b, $0.a), encoded: false) }
                ?? GlyphAtlas.browserBaseRGB ?? 0xffffff
        } else {
            baseRGB = 0xffffff
        }
        #else
        let usesBrowserInk = false
        #endif
        let runAscent = run.layoutMetrics.ascent
        func emit(_ glide: DesktopGlyphGlide, x: Float, mask: Bool, colorInk: Bool) {
            visitTiles(for: cell, through: endCell, size: atlas.desktopTileSize, phase: glide.phase, owned: owned, isolateCell: isolateCell, cropBrowserCell: usesBrowserInk) { tile in
                var key = tile.key
                let displayCtx = atlas.displayContext
                let displayProfile = displayCtx.profile
                let keyDisc = displayCtx.desktopMaskKeyDiscriminator(for: smoothing)
                key.displayProfileBits = keyDisc.profileBits
                key.subpixelMode = keyDisc.subpixelMode
                key.lcdFilterMode = keyDisc.lcdFilterMode
                key.geometryHash = keyDisc.geometryHash
                #if os(Linux) || os(Windows) || os(Android)
                if cache && smoothing.isOutlineMode {
                    key.outlineMode = smoothing
                }
                #elseif os(WASI)
                key.browserRGB = baseRGB
                #endif
                let rect = SIMD4((x + Float(tile.left + glide.whole.x)) / scale,
                    baselineY + (Float(key.y + glide.whole.y) - runAscent) / scale,
                    Float(tile.right - tile.left) / scale, Float(tile.height) / scale)
                if let rasterWindow, !rasterWindow.intersects(rect.y, rect.y + rect.w) { return }
                let planes = run.inkPlanes(x: key.x, y: key.y, width: tile.width, height: tile.height,
                                                phase: glide.phase, sourceColumns: key.sourceColumns)
                let columns = (tile.left - key.x)..<(tile.right - key.x)
                let drawMask = mask && (planes?.hasMask(in: columns) ?? true)
                let dimensions = SIMD2(tile.width, tile.height)
                if drawMask {
                    var hitCache = false
                    var resolvedEntry: GlyphAtlas.Entry?
                    #if os(Windows)
                    var cachedWinMask: WindowsGlyphMask?
                    #endif
                    if let tc = tileCache {
                        let c = tc.pointee
                        #if os(WASI)
                        let sameWasi = c.browserRGB == key.browserRGB && c.browserCell == key.browserCell
                        #else
                        let sameWasi = true
                        #endif
                        if let cachedEntry = c.entry, c.run === run, c.x == key.x, c.y == key.y,
                           c.width == tile.width, c.height == tile.height, c.phase == glide.phase,
                           c.sourceColumns == key.sourceColumns, c.inkOwner == key.inkOwner,
                           c.outlineMode == key.outlineMode, c.displayProfileBits == key.displayProfileBits,
                           c.subpixelMode == key.subpixelMode, c.lcdFilterMode == key.lcdFilterMode,
                           c.geometryHash == key.geometryHash, sameWasi {
                            hitCache = true
                            resolvedEntry = cachedEntry
                            #if os(Windows)
                            cachedWinMask = c.windowsMask
                            #endif
                        }
                    }
                    if !hitCache {
                        let existing = cache ? nil : transientTiles[key]
                        resolvedEntry = existing ?? cell.run.maskEntry(key: key, size: dimensions, owner: owned?.inkOwner,
                                                                       cache: cache, atlas: atlas, shareBrowserCoverage: usesBrowserInk, fallback: {
                            #if os(WASI)
                            return planes?.mask ?? run.mask(x: key.x, y: key.y, width: tile.width, height: tile.height,
                                                           phase: glide.phase, sourceColumns: key.sourceColumns, browserRGB: baseRGB)
                            #else
                            return planes?.mask ?? run.mask(x: key.x, y: key.y, width: tile.width, height: tile.height,
                                                          phase: glide.phase, sourceColumns: key.sourceColumns)
                            #endif
                        })
                        if let entry = resolvedEntry {
                            if !cache { transientTiles[key] = entry }
                            #if os(Windows)
                            if run.font.chromiumMask {
                                let bounds = SIMD4(Int32(entry.pixelOrigin.x), Int32(entry.pixelOrigin.y), Int32(tile.width), Int32(tile.height))
                                cachedWinMask = run.windowsMask(bounds: bounds, rect: SIMD4(key.x, key.y, tile.width, tile.height),
                                                                phase: glide.phase, columns: key.sourceColumns)
                            }
                            #endif
                            if let tc = tileCache {
                                tc.pointee.run = run
                                tc.pointee.x = key.x
                                tc.pointee.y = key.y
                                tc.pointee.width = tile.width
                                tc.pointee.height = tile.height
                                tc.pointee.phase = glide.phase
                                tc.pointee.sourceColumns = key.sourceColumns
                                tc.pointee.inkOwner = key.inkOwner
                                tc.pointee.outlineMode = key.outlineMode
                                tc.pointee.displayProfileBits = key.displayProfileBits
                                tc.pointee.subpixelMode = key.subpixelMode
                                tc.pointee.lcdFilterMode = key.lcdFilterMode
                                tc.pointee.geometryHash = key.geometryHash
                                #if os(WASI)
                                tc.pointee.browserRGB = key.browserRGB
                                tc.pointee.browserCell = key.browserCell
                                #endif
                                tc.pointee.entry = entry
                                #if os(Windows)
                                tc.pointee.windowsMask = cachedWinMask
                                #endif
                                if entry.desktopTile == nil && !usesBrowserInk {
                                    tc.pointee.hasColBounds = atlas.desktopTileColumnBounds(
                                        of: entry, minRows: &tc.pointee.colMinRow, maxRows: &tc.pointee.colMaxRow)
                                } else {
                                    tc.pointee.hasColBounds = false
                                }
                            }
                        }
                    }
                    if let entry = resolvedEntry {
                        #if os(WASI)
                        let browser = usesBrowserInk ? run.browserMask(key: key, entry: entry) : nil
                        let covered: Range<Int>?
                        if let browser, baseRGB != 0xffffff, key.browserCell != nil {
                            var white = key
                            white.browserRGB = 0xffffff
                            let rows = atlas.browserWhiteBounds(of: browser, key: white, columns: columns)
                            if rows > 1 {
                                let packed = Int(rows - 2)
                                covered = (packed >> 8)..<(packed & 255)
                            } else if rows == 1 {
                                covered = atlas.desktopCoveredRows(of: entry, columns: columns)
                            } else {
                                let whiteEntry = run.maskEntry(key: white, size: dimensions, owner: nil, cache: true,
                                                               atlas: atlas, shareBrowserCoverage: true, fallback: browser.whiteMask)
                                covered = whiteEntry.flatMap { atlas.desktopCoveredRows(of: $0, columns: columns) }
                                    ?? atlas.desktopCoveredRows(of: entry, columns: columns)
                            }
                        } else if let browser, baseRGB != 0xffffff {
                            covered = atlas.browserCoveredRows(of: browser, columns: columns) ?? atlas.desktopCoveredRows(of: entry, columns: columns)
                        } else if let tc = tileCache, tc.pointee.hasColBounds {
                            var lo: UInt16 = .max
                            var hi: UInt16 = 0
                            for col in columns {
                                let rLo = tc.pointee.colMinRow[col]
                                if rLo < lo { lo = rLo }
                                if rLo != .max {
                                    let rHi = tc.pointee.colMaxRow[col]
                                    if rHi > hi { hi = rHi }
                                }
                            }
                            covered = lo == .max ? nil : Int(lo)..<(Int(hi) + 1)
                        } else {
                            covered = atlas.desktopCoveredRows(of: entry, columns: columns)
                        }
                        #else
                        let covered: Range<Int>?
                        if let tc = tileCache, tc.pointee.hasColBounds {
                            var lo: UInt16 = .max
                            var hi: UInt16 = 0
                            for col in columns {
                                let rLo = tc.pointee.colMinRow[col]
                                if rLo < lo { lo = rLo }
                                if rLo != .max {
                                    let rHi = tc.pointee.colMaxRow[col]
                                    if rHi > hi { hi = rHi }
                                }
                            }
                            covered = lo == .max ? nil : Int(lo)..<(Int(hi) + 1)
                        } else {
                            covered = atlas.desktopCoveredRows(of: entry, columns: columns)
                        }
                        #endif
                        if let rows = covered {
                            let du = (entry.uv.z - entry.uv.x) / Float(tile.width)
                            let dv = (entry.uv.w - entry.uv.y) / Float(tile.height)
                            let uv = SIMD4(entry.uv.x + Float(columns.lowerBound) * du, entry.uv.y + Float(rows.lowerBound) * dv,
                                           entry.uv.x + Float(columns.upperBound) * du, entry.uv.y + Float(rows.upperBound) * dv)
                            var ink = rect
                            ink.y += Float(rows.lowerBound) / scale
                            ink.w = Float(rows.count) / scale
                            var glyph = PositionedGlyph(rect: ink, uv: uv, color: color, atlasPage: entry.page, utf8Offset: cluster)
                            glyph.maskShiftY = Float(glide.phase.y) / Float(GlyphAtlas.glidePhases)
                            #if os(Linux) || os(Windows) || os(Android)
                            if !isolateCell { glyph.desktopCellOffset = Int32(cell.byte - cluster) }
                            let usesDesktopInk = key.outlineMode == .windfoil
                                || (displayProfile.oledMode && displayProfile.stemDarkeningEnabled && key.outlineMode?.isOutlineMode == true)
                            if usesDesktopInk {
                                glyph.desktopInk = DesktopGlyphInk(run: cell.run, key: key, size: dimensions, owner: owned?.inkOwner,
                                                                   columns: columns, rows: rows)
                            }
                            #endif
                            #if os(WASI)
                            glyph.browserMask = browser
                            #endif
                            #if os(Windows)
                            if run.font.chromiumMask {
                                if let cachedWinMask {
                                    glyph.windowsMask = cachedWinMask
                                } else {
                                    let bounds = SIMD4(Int32(entry.pixelOrigin.x), Int32(entry.pixelOrigin.y), Int32(tile.width), Int32(tile.height))
                                    glyph.windowsMask = run.windowsMask(bounds: bounds, rect: SIMD4(key.x, key.y, tile.width, tile.height),
                                                                        phase: glide.phase, columns: key.sourceColumns)
                                }
                            }
                            #endif
                            if rasterWindow?.intersects(ink.y, ink.y + ink.w) ?? true {
                                quads.append(glyph)
                            }
                        }
                    }
                }
                if colorInk, let planes {
                    let cropKey = DesktopMaskKey(text: key.text, font: key.font, x: tile.left, y: key.y,
                                                 phase: glide.phase, sourceColumns: key.sourceColumns, inkOwner: key.inkOwner)
                    if let bitmap = atlas.desktopColor(key: cache ? cropKey : nil, width: columns.count, height: tile.height,
                                                       bitmap: { planes.colorBitmap(in: columns) }) {
                        quads.append(PositionedGlyph(rect: rect, colorGlyph: bitmap, color: color, utf8Offset: cluster))
                    }
                }
            }
        }
        let split = run.hasColor && (maskX != colorX || maskGlide.phase != colorGlide.phase || maskGlide.whole != colorGlide.whole)
        emit(maskGlide, x: maskX, mask: true, colorInk: !split)
        if split { emit(colorGlide, x: colorX, mask: false, colorInk: true) }
    }

    #if os(WASI) && RUNE_BROWSER_TEXT
    /// Resting label glyphs depend on the fractional pen and on the sign of each
    /// native run at a rounding tie. Keep the same origin calculation for paint and replay.
    struct LabelOrigin {
        let x: Float
        let minRunX: Float
        let maxRunX: Float
        let hasFractionalRun: Bool

        func placement(at x: Float) -> Float? {
            if x == x.rounded() && !hasFractionalRun { return nil }
            return DesktopRestingText.relativeOrigin(x, minRunX: minRunX, maxRunX: maxRunX)
        }

        func matches(_ other: Float) -> Bool {
            x == other || (other.isFinite && placement(at: x) == placement(at: other))
        }
    }

    /// Ordinary labels sample adjacent glyphs from the same shaped browser tile. A single
    /// quad can cover consecutive cells with the same source, ink, and quantized font pen.
    /// Byte positions remain in the measured line for selection and accessibility.
    func browserLabelGlyphs(_ text: String, spans: [TextSpan]?, inks: TextSpanInkMap, originX: Float, baselineY: Float,
                            restingXPx: Float, atlas: GlyphAtlas) -> (glyphs: [PositionedGlyph], origin: LabelOrigin)? {
        guard !text.isEmpty, spans?.isEmpty != true, cells.values.count == text.utf8.count, restingXPx.isFinite,
              scale == 1 || scale == 2 || scale == 4 else { return nil }
        let bytes = text.utf8.count
        // DesktopRestingText.place keeps the original run when every pen is already integral.
        var hasFractionalRun = false
        var minX = Float.infinity, maxX = -Float.infinity
        for cell in cells.values {
            guard cell.direction == 2, cell.byteEnd == cell.byte + 1, !cell.run.hasColor else { return nil }
            let x = runOriginPx(for: cell, originX: originX)
            minX = min(minX, x)
            maxX = max(maxX, x)
            if abs(x - x.rounded()) > 1e-5 { hasFractionalRun = true }
        }
        let origin = LabelOrigin(x: restingXPx, minRunX: minX, maxRunX: maxX, hasFractionalRun: hasFractionalRun)
        let absolute = origin.placement(at: restingXPx)
        func pen(_ cell: Cell) -> (Float, UInt8) {
            let x = runOriginPx(for: cell, originX: originX)
            guard let absolute else { return (x, 0) }
            return TextBoxGeometry.glyphPen(at: absolute + x, ppem: cell.run.font.sizePx, glide: 0, smoothing: smoothing)
        }
        var glyphs: [PositionedGlyph] = []
        var spanIndex = 0, spanEnd = spans?.first?.text.utf8.count ?? bytes
        var offset = 0
        while offset < bytes {
            if let spans {
                while offset >= spanEnd, spanIndex + 1 < spans.count {
                    spanIndex += 1
                    spanEnd += spans[spanIndex].text.utf8.count
                }
            }
            guard let first = cells[offset], spanEnd > offset else { return nil }
            let cluster = spans == nil ? offset : clusterByte(for: first)
            let ink: Color?
            let end: Int
            if cluster == offset {
                ink = spans?[spanIndex].color
                end = min(bytes, spanEnd)
            } else {
                // A colour edge may fall inside (for example) an "ffi". Paint its
                // continuation with the owner's ink, then resume ordinary grouping.
                ink = inks.color(at: cluster)
                end = offset + 1
            }
            var last = first
            let placement = pen(first)
            var next = offset + 1
            while next < end, let cell = cells[next], cell.run === first.run,
                  last.localRight.rounded() == cell.localLeft.rounded(), pen(cell) == placement {
                last = cell
                next += 1
            }
            glyphs += self.glyphs(for: first, through: first.byte == last.byte ? nil : last, originX: originX, baselineY: baselineY,
                                 color: ink, atlas: atlas, cache: true, restingXPx: absolute, utf8Offset: cluster)
            offset = next
        }
        return (glyphs, origin)
    }
    #endif

    /// Measures the exact masks used for painting, without populating a renderer's atlas.
    func addInk(to ink: inout TextInkAccumulator, originYPx: Float) {
        var lastKey: DesktopMaskKey?
        var coverage: [UInt8] = []
        var colors: [UInt8] = []
        for cell in cells.values.sorted(by: { $0.left < $1.left }) {
            visitTiles(for: cell, size: SIMD2(256, 128)) { tile in
                let key = tile.key
                if key != lastKey {
                    let planes = cell.run.inkPlanes(x: key.x, y: key.y, width: tile.width, height: tile.height)
                    coverage = planes?.mask ?? cell.run.mask(x: key.x, y: key.y, width: tile.width, height: tile.height) ?? []
                    colors = planes?.color ?? []
                    lastKey = key
                }
                guard !coverage.isEmpty else { return }
                let xOrigin = cell.left * scale - cell.localLeft
                let yOrigin = originYPx + baseline * scale - cell.run.layoutMetrics.ascent + Float(key.y)
                for y in 0..<tile.height {
                    for x in tile.left..<tile.right {
                        let index = y * tile.width + (x - key.x)
                        let mask = Float(coverage[index]) / 255
                        let colorAlpha = colors.isEmpty ? 0 : Float(colors[index * 4 + 3]) / 255
                        let alpha = mask + colorAlpha * (1 - mask)
                        if alpha > 0 { ink.add(x: xOrigin + Float(x), y: yOrigin + Float(y), alpha: alpha) }
                    }
                }
            }
        }
    }
}

/// An index of the actual ink in a measured paragraph. Prefix/suffix extrema remain
/// sorted even when the ascenders of a later line cross several earlier lines.
final class DesktopRasterLayout {
    private let fragments: [DesktopTextLine?]
    private let maxBottomsPx: [Float]
    private let minTopsPx: [Float]

    init?(shaped: ShapedText, paragraph: ShapedText.DesktopParagraph) {
        let count = shaped.portableLines.count
        guard count > 0, shaped.lineBaselinesPx.count == count,
              paragraph.fragments.count == count, paragraph.ranges.count == count else { return nil }
        var bottoms: [Float] = [], tops: [Float] = []
        bottoms.reserveCapacity(count)
        tops.reserveCapacity(count)
        for i in 0..<count {
            let record = shaped.portableLines[i]
            let native = paragraph.fragments[i]
            guard paragraph.ranges[i] == record.utf8Start..<(record.utf8Start + record.text.utf8.count),
                  native != nil || record.text.isEmpty else { return nil }
            let baseline = shaped.lineBaselinesPx[i]
            tops.append(baseline + (native?.inkTopPx ?? .infinity))
            bottoms.append(max(bottoms.last ?? -.infinity, baseline + (native?.inkBottomPx ?? -.infinity)))
        }
        if count > 1 {
            for i in stride(from: count - 2, through: 0, by: -1) { tops[i] = min(tops[i], tops[i + 1]) }
        }
        fragments = paragraph.fragments
        minTopsPx = tops
        maxBottomsPx = bottoms
    }

    func paint(_ measured: ShapedText, in window: TextRasterWindow, scale: Float, glide: Vec2,
               atlas: GlyphAtlas) -> ShapedText {
        let phase = DesktopGlyphGlide(glide)
        let lower = window.lowerY * scale - Float(phase.whole.y + (phase.phase.y == 0 ? 0 : 1))
        let upper = window.upperY * scale - Float(phase.whole.y)
        let first = partitionPoint(maxBottomsPx) { $0 <= lower }
        let last = max(first, partitionPoint(minTopsPx) { $0 < upper })
        var glyphs: [PositionedGlyph] = []
        var ranges = Array(repeating: 0..<0, count: fragments.count)
        let resting = DesktopRestingText(glide: glide, cache: true, rasterWindow: window, atlas: atlas)
        for i in first..<last {
            let start = glyphs.count
            let baseline = measured.lineBaselinesPx[i]
            if let line = fragments[i], line.hasVisibleInk(in: window, baselinePx: baseline, glide: glide) {
                let record = measured.portableLines[i]
                var tileCache = DesktopTextLine.LineTileCache()
                let baselineY = baseline / scale
                withUnsafeMutablePointer(to: &tileCache) { cachePtr in
                    if !line.cells.hasRTL {
                        for cell in line.cells.values {
                            line.appendGlyphs(for: cell, originX: record.originX, baselineY: baselineY,
                                              color: nil, atlas: atlas, cache: true, glidePx: glide,
                                              rasterWindow: window, tileCache: cachePtr, into: &glyphs)
                        }
                    } else {
                        var byte = record.utf8Start
                        for ch in record.text {
                            if let cell = line.cells[byte] {
                                line.appendGlyphs(for: cell, originX: record.originX, baselineY: baselineY,
                                                  color: nil, atlas: atlas, cache: true, glidePx: glide,
                                                  rasterWindow: window, tileCache: cachePtr, into: &glyphs)
                            }
                            byte += ch.utf8.count
                        }
                    }
                }
                resting.add(.init(native: line, originX: record.originX, baselineY: baselineY, colors: [:]), at: i)
            }
            ranges[i] = start..<glyphs.count
        }
        if !glyphs.isEmpty {
            let end = glyphs.count..<glyphs.count
            for i in last..<ranges.count { ranges[i] = end }
        }
        var result = measured
        result.glyphs = glyphs
        result.lineGlyphRanges = ranges
        result.desktopRestingText = resting
        return result
    }
}

/// Retains the native shaped runs so painting at a new absolute pen can choose another
/// coverage mask without laying out the paragraph again.
final class DesktopRestingText {
    struct Line {
        let native: DesktopTextLine
        let originX, baselineY: Float
        let colors: [Int: Color]
        var sourceByteOffset: Int? = nil
    }

    private var lines: [Int: Line] = [:]
    #if os(Linux) || os(Windows)
    func qualityLine(at index: Int) -> Line? { lines[index] }
    #endif
    private var hasFractionalRun = false
    private var minRunX = Float.infinity, maxRunX = -Float.infinity
    private let glide: Vec2
    private let cache: Bool
    private let inkAtByte: ((Int) -> Color?)?
    private let lock = NSLock()
    private var last: (x: Float, glyphs: [PositionedGlyph], ranges: [Range<Int>], pages: Set<UInt16>, resets: UInt64)?

    private let rasterWindow: TextRasterWindow?

    #if os(Linux)
    private weak var atlas: GlyphAtlas?
    private var ownedLines: Set<Int> = []
    private var ownedGeometry: [Int: (glyphs: [PositionedGlyph], pages: Set<UInt16>, resets: UInt64)] = [:]
    private(set) var ownedPages: (pages: Set<UInt16>, resets: UInt64)?

    #endif

    init(glide: Vec2, cache: Bool, rasterWindow: TextRasterWindow? = nil, atlas: GlyphAtlas? = nil,
         inkAtByte: ((Int) -> Color?)? = nil) {
        self.rasterWindow = rasterWindow
        self.glide = glide
        self.cache = cache
        self.inkAtByte = inkAtByte
        #if os(Linux)
        self.atlas = atlas
        #endif
    }

    /// Reuse the native runs and pen bounds. Placed quads can carry an ink-dependent mask.
    func applyingSpanInks(inkAtByte: @escaping (Int) -> Color?) -> DesktopRestingText {
        let result = DesktopRestingText(glide: glide, cache: cache, rasterWindow: rasterWindow, inkAtByte: inkAtByte)
        #if os(Linux)
        result.atlas = atlas
        #endif
        result.lines = lines
        result.minRunX = minRunX
        result.maxRunX = maxRunX
        result.hasFractionalRun = hasFractionalRun
        return result
    }

    var retainedGlyphBytes: Int {
        lock.withLock {
            var count = last?.glyphs.count ?? 0
            #if os(Linux)
            for entry in ownedGeometry.values { count += entry.glyphs.count }
            #endif
            return count * MemoryLayout<PositionedGlyph>.stride
        }
    }

    #if os(Linux)
    /// Keep color-independent Pango masks with the neutral layout. Caret cuts cannot delimit
    /// ink: an italic outline or Arabic join can cover pixels inside the next editing cell.
    func applyingOwnedForeground(to shaped: inout ShapedText, inks: TextSpanInkMap, byteOffset: Int) -> DesktopRestingText {
        let inkAtByte: (Int) -> Color? = { inks.color(at: byteOffset + $0) }
        let bound = applyingSpanInks(inkAtByte: inkAtByte)
        guard let atlas, !shaped.glyphs.isEmpty else { return bound }
        var replacements: [Int: [PositionedGlyph]] = [:]
        for (index, line) in lines where line.sourceByteOffset == nil {
            let record = shaped.portableLines[index]
            let start = byteOffset + record.utf8Start
            guard inks.varies(in: start..<(start + record.text.utf8.count)) else { continue }
            let owned = lock.withLock { () -> [PositionedGlyph]? in
                if let entry = ownedGeometry[index], atlas.retainPages(entry.pages, since: entry.resets) { return entry.glyphs }
                guard let glyphs = line.native.ownedGlyphs(originX: line.originX, baselineY: line.baselineY, atlas: atlas,
                    cache: cache, glide: glide, restingXPx: nil, rasterWindow: rasterWindow) else { return nil }
                if cache {
                    let pages = Set(glyphs.filter { $0.uv != .zero }.map(\.atlasPage))
                    ownedGeometry[index] = (glyphs, pages, atlas.resets)
                }
                return glyphs
            }
            if let owned { replacements[index] = owned }
        }
        guard !replacements.isEmpty else { return bound }
        var glyphs: [PositionedGlyph] = [], ranges: [Range<Int>] = []
        glyphs.reserveCapacity(shaped.glyphs.count)
        for (index, previous) in shaped.lineGlyphRanges.enumerated() {
            let first = glyphs.count
            if let owned = replacements[index] { glyphs += owned } else { glyphs += shaped.glyphs[previous] }
            ranges.append(first..<glyphs.count)
        }
        shaped.glyphs = glyphs
        shaped.lineGlyphRanges = ranges
        bound.ownedLines = Set(replacements.keys)
        bound.ownedPages = (Set(glyphs.filter { $0.uv != .zero }.map(\.atlasPage)), atlas.resets)
        return bound
    }
    #endif

    func add(_ line: Line, at index: Int) {
        lines[index] = line
        func record(_ cell: DesktopTextLine.Cell) {
            let pen = line.native.runOriginPx(for: cell, originX: line.originX)
            minRunX = min(minRunX, pen)
            maxRunX = max(maxRunX, pen)
            if abs(pen - pen.rounded()) > 1e-5 { hasFractionalRun = true }
        }
        if let offset = line.sourceByteOffset, let cell = line.native.cells[offset] {
            record(cell)
        } else {
            for cell in line.native.cells.values { record(cell) }
        }
    }

    #if os(Linux) || os(Windows) || os(Android)
    func outlineGroup(for glyph: PositionedGlyph, line index: Int, shaped: ShapedText,
                      atlas: GlyphAtlas) -> TextOutlineGroup? {
        guard cache, let line = lines[index],
              let cell = line.native.cells[glyph.utf8Offset + Int(glyph.desktopCellOffset) + (line.sourceByteOffset ?? 0)] else { return nil }
        var isolated = line.sourceByteOffset != nil
        #if os(Linux)
        isolated = isolated || ownedLines.contains(index)
        #endif
        return line.native.outlineGroup(for: glyph, cell: cell, originX: line.originX, baselineY: line.baselineY,
            glide: glide, isolated: isolated, atlas: atlas)
    }
    #endif

    static func relativeOrigin(_ origin: Float, minRunX: Float, maxRunX: Float) -> Float {
        let fraction = origin - floorf(origin)
        if origin + minRunX >= 0 { return fraction + max(0, ceilf(-minRunX)) }
        if origin + maxRunX < 0 { return fraction - max(1, ceilf(maxRunX) + 1) }
        return origin
    }

    func place(_ shaped: inout ShapedText, at origin: Float, atlas: GlyphAtlas) -> Bool {
        guard !lines.isEmpty, origin.isFinite, origin != origin.rounded() || hasFractionalRun else { return false }
        // Labels a whole number of pixels apart share the same local quads. Preserve the
        // sign of every pen for ties, which Rune rounds away from zero.
        let x = Self.relativeOrigin(origin, minRunX: minRunX, maxRunX: maxRunX)
        return lock.withLock {
            if let last, last.x == x, atlas.retainPages(last.pages, since: last.resets) {
                shaped.glyphs = last.glyphs
                shaped.lineGlyphRanges = last.ranges
                return true
            }
            var glyphs: [PositionedGlyph] = [], ranges: [Range<Int>] = []
            glyphs.reserveCapacity(shaped.glyphs.count)
            for (index, original) in shaped.lineGlyphRanges.enumerated() {
                let start = glyphs.count
                if let line = lines[index] {
                    #if os(Linux)
                    if ownedLines.contains(index), let owned = line.native.ownedGlyphs(originX: line.originX,
                        baselineY: line.baselineY, atlas: atlas, cache: cache, glide: glide, restingXPx: x,
                        rasterWindow: rasterWindow) {
                        for var glyph in owned {
                            glyph.color = inkAtByte?(glyph.utf8Offset)
                            glyphs.append(glyph)
                        }
                        ranges.append(start..<glyphs.count)
                        continue
                    }
                    #endif
                    let record = shaped.portableLines[index]
                    var byte = record.utf8Start
                    var tileCache = DesktopTextLine.LineTileCache()
                    withUnsafeMutablePointer(to: &tileCache) { cachePtr in
                        for character in record.text {
                            let sourceByte = byte + (line.sourceByteOffset ?? 0)
                            if let cell = line.native.cells[sourceByte] {
                                let cluster = line.sourceByteOffset == nil ? line.native.clusterByte(for: cell) : byte
                                let color: Color?
                                if let inkAtByte { color = inkAtByte(cluster) } else { color = line.colors[cluster] }
                                line.native.appendGlyphs(for: cell, originX: line.originX, baselineY: line.baselineY,
                                    color: color, atlas: atlas, cache: cache, glidePx: glide,
                                    restingXPx: x, utf8Offset: cluster, isolateCell: line.sourceByteOffset != nil,
                                    rasterWindow: rasterWindow, tileCache: cachePtr, into: &glyphs)
                            }
                            byte += character.utf8.count
                        }
                    }
                } else {
                    glyphs += shaped.glyphs[original]
                }
                ranges.append(start..<glyphs.count)
            }
            if cache {
                let pages = Set(glyphs.filter { $0.uv != .zero }.map(\.atlasPage))
                last = (x, glyphs, ranges, pages, atlas.resets)
            }
            shaped.glyphs = glyphs
            shaped.lineGlyphRanges = ranges
            return true
        }
    }
}

#if os(Linux)
extension ShapedText {
    func applyingOwnedForeground(_ inks: TextSpanInkMap, byteOffset: Int) -> ShapedText {
        var result = self
        if let resting = desktopRestingText {
            result.desktopRestingText = resting.applyingOwnedForeground(to: &result, inks: inks, byteOffset: byteOffset)
        }
        var cursor = 0
        for i in result.glyphs.indices {
            let color = inks.color(at: byteOffset + result.glyphs[i].utf8Offset, cursor: &cursor)
            if color != result.glyphs[i].color { result.glyphs[i].color = color }
        }
        return result
    }
}
#endif
#endif
