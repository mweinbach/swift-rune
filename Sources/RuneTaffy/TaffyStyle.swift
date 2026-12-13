// MARK: - Compact storage

/// Lossless binary16 packing for the common layout values. Signed zeros
/// and normal half-precision values survive bit for bit. All other values
/// stay in Float storage, including subnormals, infinities and NaN payloads.
/// Integer operations keep the representation available on WASI.
internal struct ExactLayoutHalf: Sendable, Hashable {
    let bits: UInt16

    @inline(__always)
    init() { bits = 0 }

    private init(bits: UInt16) { self.bits = bits }
    static let one = Self(bits: 0x3C00)

    @inline(__always)
    init?(_ value: Float) {
        let raw = value.bitPattern
        let sign = UInt16((raw >> 16) & 0x8000)
        let magnitude = raw & 0x7FFF_FFFF
        if magnitude == 0 {
            bits = sign
            return
        }
        let exponent = magnitude >> 23
        guard exponent &- 113 <= 29, magnitude & 0x1FFF == 0 else { return nil }
        bits = sign | UInt16((magnitude >> 13) - (112 << 10))
    }

    @inline(__always)
    var value: Float {
        let sign = UInt32(bits & 0x8000) << 16
        let magnitude = UInt32(bits & 0x7FFF)
        let body: UInt32 = magnitude == 0 ? 0 : (magnitude << 13) + (112 << 23)
        return Float(bitPattern: sign | body)
    }

    @inline(__always)
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }
    func hash(into hasher: inout Hasher) { hasher.combine(value) }
}

private extension Size where T == ExactLayoutHalf {
    @inline(__always)
    init?(_ size: Size<Float>) {
        guard let w = ExactLayoutHalf(size.width), let h = ExactLayoutHalf(size.height) else { return nil }
        self.init(width: w, height: h)
    }

    @inline(__always)
    var floats: Size<Float> { Size<Float>(width: width.value, height: height.value) }
}

private extension Dimension {
    @inline(__always)
    var packedHot: (Float, UInt8)? {
        switch self {
        case .length(let n): (n, 0)
        case .percent(let n): (n, 1)
        case .auto: (0, 2)
        case .maxContent: (0, 3)
        case .minContent, .fitContent, .fitContentPx, .fitContentPercent: nil
        }
    }

    @inline(__always)
    init(_ value: Float, hotTag: UInt8) {
        switch hotTag {
        case 0: self = .length(value)
        case 1: self = .percent(value)
        case 2: self = .auto
        default: self = .maxContent
        }
    }
}

private extension LengthPercentage {
    @inline(__always)
    var packed: (Float, UInt8) {
        switch self {
        case .length(let n): (n, 0)
        case .percent(let n): (n, 1)
        }
    }

    @inline(__always)
    init(_ value: Float, tag: UInt8) {
        self = tag == 0 ? .length(value) : .percent(value)
    }
}

@inline(__always)
private func packAlignItems(_ value: AlignItems?) -> UInt8 {
    guard let value else { return 0x0F }
    return (value.safety.rawValue << 4) | value.keyword.rawValue
}

@inline(__always)
private func unpackAlignItems(_ raw: UInt8) -> AlignItems? {
    guard let keyword = AlignItemsKeyword(rawValue: raw & 0x0F) else { return nil }
    let safety = AlignmentSafety(rawValue: (raw >> 4) & 0b11) ?? .default
    return AlignItems(keyword: keyword, safety: safety)
}

@inline(__always)
private func packAlignContent(_ value: AlignContent?) -> UInt8 {
    guard let value else { return 0x0F }
    return (value.safety.rawValue << 4) | value.keyword.rawValue
}

@inline(__always)
private func unpackAlignContent(_ raw: UInt8) -> AlignContent? {
    guard let keyword = AlignContentKeyword(rawValue: raw & 0x0F) else { return nil }
    let safety = AlignmentSafety(rawValue: (raw >> 4) & 0b11) ?? .default
    return AlignContent(keyword: keyword, safety: safety)
}

/// Bit positions and widths of the fields sharing the eight-byte tag word.
private struct StyleField {
    let shift: Int
    let mask: UInt64

    init(_ shift: Int, _ width: Int) {
        self.shift = shift
        mask = (1 << width) - 1
    }

    // The size, min-size and max-size pairs occupy bits 0–11 (2 bits each); padding units use 12–15.
    static let display = Self(16, 3)
    static let position = Self(19, 2)
    static let direction = Self(21, 2)
    static let wrap = Self(23, 2)
    static let overflowX = Self(25, 2)
    static let overflowY = Self(27, 2)
    static let gapWidth = Self(29, 1)
    static let gapHeight = Self(30, 1)
    static let basisZero = Self(31, 1)
    static let wholeRows = Self(32, 1)
    // Each alignment field packs 2 bits of AlignmentSafety (bits 4..5) + 4 bits of keyword (bits 0..3, 0xF = nil).
    static let alignItems = Self(33, 6)
    static let alignSelf = Self(39, 6)
    static let alignContent = Self(45, 6)
    static let justifyContent = Self(51, 6)
    static let extendedGap = Self(57, 1)
    static let extendedGrow = Self(58, 1)
    static let extendedShrink = Self(59, 1)
    static let extendedBasis = Self(60, 1)
    static let basisNegative = Self(61, 1)
    static let extendedDims = Self(62, 1)
    static let extendedPadding = Self(63, 1)
}

private struct StyleTags: Sendable, Hashable {
    // All six dimensions are auto (2-bit tag 2 -> 0x0AAA); optional alignment fields use 0x0F (default safety, nil keyword).
    private static let defaultBits: UInt64 =
        0x0AAA
        | (UInt64(0x0F) << StyleField.alignItems.shift)
        | (UInt64(0x0F) << StyleField.alignSelf.shift)
        | (UInt64(0x0F) << StyleField.alignContent.shift)
        | (UInt64(0x0F) << StyleField.justifyContent.shift)

    private var bits: UInt64 = StyleTags.defaultBits

    subscript(_ field: StyleField) -> UInt8 {
        @inline(__always) get { UInt8((bits >> field.shift) & field.mask) }
        @inline(__always) set {
            bits = (bits & ~(field.mask << field.shift)) | (UInt64(newValue) << field.shift)
        }
    }

    func dimensions(_ values: Size<Float>, at shift: Int) -> Size<Dimension> {
        Size(
            width: Dimension(values.width, hotTag: self[StyleField(shift, 2)]),
            height: Dimension(values.height, hotTag: self[StyleField(shift + 2, 2)])
        )
    }

    func resolve(_ values: Size<Float>, at shift: Int, parent: Size<Float?>, adjustment: Size<Float>) -> Size<Float?> {
        let units = self[StyleField(shift, 4)]
        if units == 0 {
            return Size(width: values.width + adjustment.width, height: values.height + adjustment.height)
        }
        if units == 0b10_10 { return .none }
        func resolve(_ value: Float, unit: UInt8, parent: Float?, adjustment: Float) -> Float? {
            switch unit {
            case 0: return value + adjustment
            case 1: return parent.map { value * $0 + adjustment }
            default: return nil
            }
        }
        return Size(
            width: resolve(values.width, unit: units & 0b11, parent: parent.width, adjustment: adjustment.width),
            height: resolve(values.height, unit: units >> 2, parent: parent.height, adjustment: adjustment.height)
        )
    }

    var hasPercentPadding: Bool { bits & (0xF << 12) != 0 }

    // Preserve signed zero when reading a flex basis, and Float's equality/hash for the style.
    @inline(__always)
    private var equalityBits: UInt64 { bits & ~(UInt64(1) << StyleField.basisNegative.shift) }
    @inline(__always)
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.equalityBits == rhs.equalityBits }
    func hash(into hasher: inout Hasher) { hasher.combine(equalityBits) }
}

/// A border or an aspect ratio should not allocate every grid track and placement field.
private struct GridFields: Sendable, Hashable {
    var gridTemplateRows: [GridTemplateComponent] = []
    var gridTemplateColumns: [GridTemplateComponent] = []
    var gridAutoRows: [TrackSizingFunction] = []
    var gridAutoColumns: [TrackSizingFunction] = []
    var gridTemplateAreas: [GridTemplateArea] = []
    var gridTemplateRowNames: [[String]] = []
    var gridTemplateColumnNames: [[String]] = []
    static let defaults = Self()
}

/// Named grid lines, intrinsic dimensions, track arrays and unusual CSS values are
/// allocated only on styles that use them. The compact box fields stay intact on upgrade.
private struct FullStyleFields: Sendable, Hashable {
    var size: Size<Dimension>? = nil
    var minSize: Size<Dimension>? = nil
    var maxSize: Size<Dimension>? = nil
    var boxSizing: BoxSizing = .borderBox
    var scrollbarWidth: Float = 0
    var direction: Direction = .ltr
    var textAlign: TextAlign = .auto
    var itemIsTable: Bool = false
    var itemIsReplaced: Bool = false
    var itemIsCompressibleReplaced: Bool = false
    var grid: GridFields = .defaults
    var namedRow: Line<GridPlacement>?
    var namedColumn: Line<GridPlacement>?
    static let defaults = Self()
}

private enum NumericGridPlacement: Sendable, Hashable {
    case auto
    case line(Int16)
    case span(UInt16)

    init?(_ p: GridPlacement) {
        switch p {
        case .auto: self = .auto
        case .line(let n): self = .line(n)
        case .span(let n): self = .span(n)
        case .namedLine, .namedSpan: return nil
        }
    }

    var placement: GridPlacement {
        switch self {
        case .auto: .auto
        case .line(let n): .line(n)
        case .span(let n): .span(n)
        }
    }
}

/// A style requiring margins, absolute positioning, fractional padding or flex values or a
/// numeric grid placement fits in one additional compact copy-on-write value.
private struct ExtendedStyle: Sendable, Hashable {
    var padding = Rect<Float>.zero
    private var margins = Rect<Float>.zero
    private var borders = Rect<Float>.zero
    private var insets = Rect<Float>.zero
    private var gaps = Size<Float>.zero
    private var ratio: Float = 0
    private var grow: Float = 0
    private var shrink: Float = 0
    private var row = Line<NumericGridPlacement>(start: .auto, end: .auto)
    private var column = Line<NumericGridPlacement>(start: .auto, end: .auto)
    var flexBasis: Dimension?
    private var marginUnits: UInt8 = 0
    private var insetUnits: UInt8 = 0b10101010
    private var borderUnits: UInt8 = 0
    private var flags: UInt8 = 0
    var transientGrowthHeight: Bool {
        get { flags & 64 != 0 }
        set { flags = (flags & ~64) | (newValue ? 64 : 0) }
    }
    var position: Position?
    var flexWrap: FlexWrap?
    var justifyItems: JustifyItems?
    var justifySelf: JustifySelf?
    var contain = Contain.none
    var gridAutoFlow = GridAutoFlow.row
    private(set) var overflow: [FullStyleFields] = []
    static let defaults = Self()

    private var full: FullStyleFields {
        get { overflow.first ?? .defaults }
        _modify {
            if overflow.isEmpty { overflow = [.defaults] }
            defer { if overflow[0] == .defaults { overflow = [] } }
            yield &overflow[0]
        }
    }

    @inline(__always)
    private static func packed(_ rect: Rect<LengthPercentageAuto>) -> (Rect<Float>, UInt8) {
        var units: UInt8 = 0
        @inline(__always)
        func pack(_ edge: LengthPercentageAuto, _ shift: UInt8) -> Float {
            switch edge {
            case .length(let value): return value
            case .percent(let value): units |= 1 << shift; return value
            case .auto: units |= 2 << shift; return 0
            }
        }
        let values = Rect(left: pack(rect.left, 0), right: pack(rect.right, 2),
                          top: pack(rect.top, 4), bottom: pack(rect.bottom, 6))
        return (values, units)
    }

    @inline(__always)
    private static func unpack(_ values: Rect<Float>, _ units: UInt8) -> Rect<LengthPercentageAuto> {
        @inline(__always)
        func edge(_ value: Float, _ shift: UInt8) -> LengthPercentageAuto {
            switch (units >> shift) & 3 {
            case 0: .length(value)
            case 1: .percent(value)
            default: .auto
            }
        }
        return Rect(left: edge(values.left, 0), right: edge(values.right, 2),
                    top: edge(values.top, 4), bottom: edge(values.bottom, 6))
    }

    var margin: Rect<LengthPercentageAuto> {
        get { Self.unpack(margins, marginUnits) }
        set { (margins, marginUnits) = Self.packed(newValue) }
    }
    var inset: Rect<LengthPercentageAuto> {
        get { Self.unpack(insets, insetUnits) }
        set { (insets, insetUnits) = Self.packed(newValue) }
    }
    var border: Rect<LengthPercentage> {
        get {
            Rect(left: LengthPercentage(borders.left, tag: borderUnits & 1),
                 right: LengthPercentage(borders.right, tag: (borderUnits >> 1) & 1),
                 top: LengthPercentage(borders.top, tag: (borderUnits >> 2) & 1),
                 bottom: LengthPercentage(borders.bottom, tag: (borderUnits >> 3) & 1))
        }
        set {
            let l = newValue.left.packed, r = newValue.right.packed
            let t = newValue.top.packed, b = newValue.bottom.packed
            borders = Rect(left: l.0, right: r.0, top: t.0, bottom: b.0)
            borderUnits = l.1 | (r.1 << 1) | (t.1 << 2) | (b.1 << 3)
        }
    }
    var gap: Size<LengthPercentage>? {
        get {
            guard flags & 4 != 0 else { return nil }
            return Size(width: LengthPercentage(gaps.width, tag: flags & 1),
                        height: LengthPercentage(gaps.height, tag: (flags >> 1) & 1))
        }
        set {
            flags &= ~7
            guard let newValue else { gaps = .zero; return }
            let w = newValue.width.packed, h = newValue.height.packed
            gaps = Size(width: w.0, height: h.0)
            flags |= 4 | w.1 | (h.1 << 1)
        }
    }
    var aspectRatio: Float? {
        get { flags & 8 == 0 ? nil : ratio }
        set { flags = (flags & ~8) | (newValue == nil ? 0 : 8); ratio = newValue ?? 0 }
    }
    var flexGrow: Float? {
        get { flags & 16 == 0 ? nil : grow }
        set { flags = (flags & ~16) | (newValue == nil ? 0 : 16); grow = newValue ?? 0 }
    }
    var flexShrink: Float? {
        get { flags & 32 == 0 ? nil : shrink }
        set { flags = (flags & ~32) | (newValue == nil ? 0 : 32); shrink = newValue ?? 0 }
    }
    var gridRow: Line<GridPlacement> {
        get {
            if let named = overflow.first?.namedRow { return named }
            return Line(start: row.start.placement, end: row.end.placement)
        }
        set {
            if let start = NumericGridPlacement(newValue.start), let end = NumericGridPlacement(newValue.end) {
                row = Line(start: start, end: end)
                if overflow.first?.namedRow != nil { full.namedRow = nil }
            } else {
                row = Line(start: .auto, end: .auto)
                full.namedRow = newValue
            }
        }
    }
    var gridColumn: Line<GridPlacement> {
        get {
            if let named = overflow.first?.namedColumn { return named }
            return Line(start: column.start.placement, end: column.end.placement)
        }
        set {
            if let start = NumericGridPlacement(newValue.start), let end = NumericGridPlacement(newValue.end) {
                column = Line(start: start, end: end)
                if overflow.first?.namedColumn != nil { full.namedColumn = nil }
            } else {
                column = Line(start: .auto, end: .auto)
                full.namedColumn = newValue
            }
        }
    }
    var size: Size<Dimension>? {
        get { overflow.first?.size }
        set { full.size = newValue }
    }
    var minSize: Size<Dimension>? {
        get { overflow.first?.minSize }
        set { full.minSize = newValue }
    }
    var maxSize: Size<Dimension>? {
        get { overflow.first?.maxSize }
        set { full.maxSize = newValue }
    }
    var boxSizing: BoxSizing {
        get { overflow.first?.boxSizing ?? .borderBox }
        set { full.boxSizing = newValue }
    }
    var scrollbarWidth: Float {
        get { overflow.first?.scrollbarWidth ?? 0 }
        set { full.scrollbarWidth = newValue }
    }
    var direction: Direction {
        get { overflow.first?.direction ?? .ltr }
        set { full.direction = newValue }
    }
    var textAlign: TextAlign {
        get { overflow.first?.textAlign ?? .auto }
        set { full.textAlign = newValue }
    }
    var itemIsTable: Bool {
        get { overflow.first?.itemIsTable ?? false }
        set { full.itemIsTable = newValue }
    }
    var itemIsReplaced: Bool {
        get { overflow.first?.itemIsReplaced ?? false }
        set { full.itemIsReplaced = newValue }
    }
    var itemIsCompressibleReplaced: Bool {
        get { overflow.first?.itemIsCompressibleReplaced ?? false }
        set { full.itemIsCompressibleReplaced = newValue }
    }
    var grid: GridFields {
        get { overflow.first?.grid ?? .defaults }
        _modify { yield &full.grid }
    }
}

/// Exact storage tier, used for retained-layout memory diagnostics.
enum StyleStorageTier: Equatable {
    case inline, boxModel, full
}

/// Flexbox, grid, block and out-of-flow layout style. A typical style
/// occupies 48 bytes on a 64-bit host. Less common properties and values
/// that require additional precision use copy-on-write storage.
public struct TaffyStyle: Sendable, Equatable, Hashable {
    private var tags = StyleTags()
    private var sizeValues = Size<Float>.zero
    private var minValues = Size(width: ExactLayoutHalf(), height: ExactLayoutHalf())
    private var maxValues = Size(width: ExactLayoutHalf(), height: ExactLayoutHalf())
    private var paddingValues = Rect(all: ExactLayoutHalf())
    private var gapWidth = ExactLayoutHalf()
    private var gapHeight = ExactLayoutHalf()
    private var grow = ExactLayoutHalf()
    private var shrink = ExactLayoutHalf.one
    // The empty array uses Swift's shared singleton. A single value uses native copy-on-write,
    // so copying or sending a style never exposes shared mutable fields.
    private var extra: [ExtendedStyle] = []

    @inline(__always)
    public static func == (lhs: TaffyStyle, rhs: TaffyStyle) -> Bool {
        guard lhs.tags == rhs.tags,
              lhs.sizeValues == rhs.sizeValues,
              lhs.minValues == rhs.minValues,
              lhs.maxValues == rhs.maxValues,
              lhs.paddingValues == rhs.paddingValues,
              lhs.gapWidth == rhs.gapWidth,
              lhs.gapHeight == rhs.gapHeight,
              lhs.grow == rhs.grow,
              lhs.shrink == rhs.shrink
        else { return false }
        if lhs.extra.isEmpty && rhs.extra.isEmpty { return true }
        return lhs.extra == rhs.extra
    }

    @inline(__always)
    private mutating func setExtendedValue<T: Equatable>(
        _ value: T,
        default normal: T,
        get: (ExtendedStyle) -> T,
        set: (inout ExtendedStyle, T) -> Void
    ) {
        if value == normal {
            guard !extra.isEmpty, get(extra[0]) != normal else { return }
            set(&extra[0], value)
            if extra[0] == ExtendedStyle.defaults { extra = [] }
        } else {
            if extra.isEmpty { extra = [.defaults] }
            set(&extra[0], value)
        }
    }

    @inline(__always)
    private mutating func setGridValue<T: Equatable>(
        _ value: T,
        default normal: T,
        get: (GridFields) -> T,
        set: (inout GridFields, T) -> Void
    ) {
        setExtendedValue(value, default: normal, get: { get($0.grid) }, set: { set(&$0.grid, $1) })
    }

    @inline(__always)
    private mutating func setDimensionSlot(
        _ newValue: Size<Dimension>,
        shift: Int,
        setInline: (inout TaffyStyle, Size<Float>) -> Bool,
        getExtended: (ExtendedStyle) -> Size<Dimension>?,
        setExtended: (inout ExtendedStyle, Size<Dimension>?) -> Void
    ) {
        if let (w, wt) = newValue.width.packedHot, let (h, ht) = newValue.height.packedHot,
           setInline(&self, Size(width: w, height: h)) {
            tags[StyleField(shift, 4)] = wt | (ht << 2)
            if tags[.extendedDims] != 0 {
                setExtendedValue(nil, default: nil, get: getExtended, set: setExtended)
                let stillExtended = !extra.isEmpty
                    && (extra[0].size != nil || extra[0].minSize != nil || extra[0].maxSize != nil)
                tags[.extendedDims] = stillExtended ? 1 : 0
            }
        } else {
            _ = setInline(&self, .zero)
            tags[StyleField(shift, 4)] = 0b10_10
            setExtendedValue(newValue, default: nil, get: getExtended, set: setExtended)
            tags[.extendedDims] = 1
        }
    }

    // MARK: - Core Layout Properties

    public var display: Display {
        @inline(__always) get { Display(rawValue: tags[.display])! }
        @inline(__always) set { tags[.display] = newValue.rawValue }
    }
    public var position: Position {
        get {
            switch tags[.position] {
            case 0: return .static
            case 1: return .relative
            case 2: return .absolute
            default: return extra.isEmpty ? .static : (extra[0].position ?? .static)
            }
        }
        set {
            switch newValue {
            case .static:
                if tags[.position] == 3 {
                    setExtendedValue(nil, default: nil, get: { $0.position }, set: { $0.position = $1 })
                }
                tags[.position] = 0
            case .relative:
                if tags[.position] == 3 {
                    setExtendedValue(nil, default: nil, get: { $0.position }, set: { $0.position = $1 })
                }
                tags[.position] = 1
            case .absolute:
                if tags[.position] == 3 {
                    setExtendedValue(nil, default: nil, get: { $0.position }, set: { $0.position = $1 })
                }
                tags[.position] = 2
            case .fixed, .sticky:
                setExtendedValue(newValue, default: nil, get: { $0.position }, set: { $0.position = $1 })
                tags[.position] = 3
            }
        }
    }
    public var overflow: Point<Overflow> {
        @inline(__always) get { Point(x: Overflow(rawValue: tags[.overflowX])!, y: Overflow(rawValue: tags[.overflowY])!) }
        @inline(__always) set {
            tags[.overflowX] = newValue.x.rawValue
            tags[.overflowY] = newValue.y.rawValue
        }
    }

    // MARK: - Sizing and spacing

    public var size: Size<Dimension> {
        get {
            if tags[.extendedDims] != 0, let extended = extra[0].size { return extended }
            return tags.dimensions(sizeValues, at: 0)
        }
        set {
            setDimensionSlot(
                newValue, shift: 0,
                setInline: { style, pair in
                    style.sizeValues = pair
                    return true
                },
                getExtended: { $0.size },
                setExtended: { $0.size = $1 }
            )
        }
    }
    public var minSize: Size<Dimension> {
        get {
            if tags[.extendedDims] != 0, let extended = extra[0].minSize { return extended }
            return tags.dimensions(minValues.floats, at: 4)
        }
        set {
            setDimensionSlot(
                newValue, shift: 4,
                setInline: { style, pair in
                    guard let packed = Size<ExactLayoutHalf>(pair) else { return false }
                    style.minValues = packed
                    return true
                },
                getExtended: { $0.minSize },
                setExtended: { $0.minSize = $1 }
            )
        }
    }
    public var maxSize: Size<Dimension> {
        get {
            if tags[.extendedDims] != 0, let extended = extra[0].maxSize { return extended }
            return tags.dimensions(maxValues.floats, at: 8)
        }
        set {
            setDimensionSlot(
                newValue, shift: 8,
                setInline: { style, pair in
                    guard let packed = Size<ExactLayoutHalf>(pair) else { return false }
                    style.maxValues = packed
                    return true
                },
                getExtended: { $0.maxSize },
                setExtended: { $0.maxSize = $1 }
            )
        }
    }
    public var padding: Rect<LengthPercentage> {
        get {
            let values = inlinePaddingValues
            return Rect(left: LengthPercentage(values.left, tag: tags[StyleField(12, 1)]),
                        right: LengthPercentage(values.right, tag: tags[StyleField(13, 1)]),
                        top: LengthPercentage(values.top, tag: tags[StyleField(14, 1)]),
                        bottom: LengthPercentage(values.bottom, tag: tags[StyleField(15, 1)]))
        }
        set {
            let l = newValue.left.packed, r = newValue.right.packed
            let t = newValue.top.packed, b = newValue.bottom.packed
            tags[StyleField(12, 4)] = l.1 | (r.1 << 1) | (t.1 << 2) | (b.1 << 3)
            if let left = ExactLayoutHalf(l.0), let right = ExactLayoutHalf(r.0),
               let top = ExactLayoutHalf(t.0), let bottom = ExactLayoutHalf(b.0) {
                paddingValues = Rect(left: left, right: right, top: top, bottom: bottom)
                if tags[.extendedPadding] != 0 {
                    setExtendedValue(.zero, default: .zero, get: { $0.padding }, set: { $0.padding = $1 })
                    tags[.extendedPadding] = 0
                }
            } else {
                paddingValues = Rect(all: ExactLayoutHalf())
                let values = Rect(left: l.0, right: r.0, top: t.0, bottom: b.0)
                setExtendedValue(values, default: .zero, get: { $0.padding }, set: { $0.padding = $1 })
                tags[.extendedPadding] = 1
            }
        }
    }
    public var gap: Size<LengthPercentage> {
        get {
            if tags[.extendedGap] != 0 { return extra[0].gap! }
            return Size(width: LengthPercentage(gapWidth.value, tag: tags[.gapWidth]),
                        height: LengthPercentage(gapHeight.value, tag: tags[.gapHeight]))
        }
        set {
            let (width, widthTag) = newValue.width.packed
            let (height, heightTag) = newValue.height.packed
            if let w = ExactLayoutHalf(width), let h = ExactLayoutHalf(height) {
                gapWidth = w
                gapHeight = h
                tags[.gapWidth] = widthTag
                tags[.gapHeight] = heightTag
                if tags[.extendedGap] != 0 {
                    setExtendedValue(nil, default: nil, get: { $0.gap }, set: { $0.gap = $1 })
                    tags[.extendedGap] = 0
                }
            } else {
                gapWidth = ExactLayoutHalf()
                gapHeight = ExactLayoutHalf()
                tags[.gapWidth] = 0
                tags[.gapHeight] = 0
                setExtendedValue(newValue, default: nil, get: { $0.gap }, set: { $0.gap = $1 })
                tags[.extendedGap] = 1
            }
        }
    }

    // MARK: - Flexbox and alignment

    public var flexDirection: FlexDirection {
        @inline(__always) get { FlexDirection(rawValue: tags[.direction])! }
        @inline(__always) set { tags[.direction] = newValue.rawValue }
    }
    @inline(__always)
    private static func encodeWrap(_ wrap: FlexWrap) -> UInt8? {
        switch wrap {
        case .noWrap: return 0
        case .wrap: return 1
        case .wrapReverse: return 2
        }
    }

    public var flexWrap: FlexWrap {
        @inline(__always) get {
            switch tags[.wrap] {
            case 0: return .noWrap
            case 1: return .wrap
            case 2: return .wrapReverse
            default: return extra.isEmpty ? .wrap : (extra[0].flexWrap ?? .wrap)
            }
        }
        set {
            if let code = Self.encodeWrap(newValue) {
                if tags[.wrap] == 0b11 {
                    setExtendedValue(nil, default: nil, get: { $0.flexWrap }, set: { $0.flexWrap = $1 })
                }
                tags[.wrap] = code
            } else {
                setExtendedValue(newValue, default: nil, get: { $0.flexWrap }, set: { $0.flexWrap = $1 })
                tags[.wrap] = 0b11
            }
        }
    }
    /// Stack content- and length-sized children on whole points in a non-wrapping flex column.
    public var wholeRows: Bool {
        @inline(__always) get { tags[.wholeRows] != 0 }
        @inline(__always) set { tags[.wholeRows] = newValue ? 1 : 0 }
    }
    /// An animation supplies this child's exact measured slot for one
    /// layout pass. Its parent still rounds every ordinary sibling.
    package var transientGrowthHeight: Bool {
        get { !extra.isEmpty && extra[0].transientGrowthHeight }
        set { setExtendedValue(newValue, default: false, get: { $0.transientGrowthHeight }, set: { $0.transientGrowthHeight = $1 }) }
    }
    public var isWholeRowsColumn: Bool {
        wholeRows && display == .flex && flexDirection == .column && tags[.wrap] == 0
    }
    public var flexGrow: Float {
        get { tags[.extendedGrow] == 0 ? grow.value : extra[0].flexGrow! }
        set {
            if let packed = ExactLayoutHalf(newValue) {
                grow = packed
                if tags[.extendedGrow] != 0 {
                    setExtendedValue(nil, default: nil, get: { $0.flexGrow }, set: { $0.flexGrow = $1 })
                    tags[.extendedGrow] = 0
                }
            } else {
                grow = ExactLayoutHalf()
                setExtendedValue(newValue, default: nil, get: { $0.flexGrow }, set: { $0.flexGrow = $1 })
                tags[.extendedGrow] = 1
            }
        }
    }
    public var flexShrink: Float {
        get { tags[.extendedShrink] == 0 ? shrink.value : extra[0].flexShrink! }
        set {
            if let packed = ExactLayoutHalf(newValue) {
                shrink = packed
                if tags[.extendedShrink] != 0 {
                    setExtendedValue(nil, default: nil, get: { $0.flexShrink }, set: { $0.flexShrink = $1 })
                    tags[.extendedShrink] = 0
                }
            } else {
                shrink = ExactLayoutHalf()
                setExtendedValue(newValue, default: nil, get: { $0.flexShrink }, set: { $0.flexShrink = $1 })
                tags[.extendedShrink] = 1
            }
        }
    }
    public var flexBasis: Dimension {
        get {
            if tags[.extendedBasis] != 0 { return extra[0].flexBasis! }
            if tags[.basisZero] == 0 { return .auto }
            return .length(tags[.basisNegative] == 0 ? 0 : -0.0)
        }
        set {
            switch newValue {
            case .auto:
                tags[.basisZero] = 0
                tags[.basisNegative] = 0
            case .length(let value) where value == 0:
                tags[.basisZero] = 1
                tags[.basisNegative] = value.sign == .minus ? 1 : 0
            default:
                tags[.basisZero] = 0
                tags[.basisNegative] = 0
                setExtendedValue(newValue, default: nil, get: { $0.flexBasis }, set: { $0.flexBasis = $1 })
                tags[.extendedBasis] = 1
                return
            }
            if tags[.extendedBasis] != 0 {
                setExtendedValue(nil, default: nil, get: { $0.flexBasis }, set: { $0.flexBasis = $1 })
                tags[.extendedBasis] = 0
            }
        }
    }
    public var alignItems: AlignItems? {
        @inline(__always) get { unpackAlignItems(tags[.alignItems]) }
        @inline(__always) set { tags[.alignItems] = packAlignItems(newValue) }
    }
    public var alignSelf: AlignSelf? {
        @inline(__always) get { unpackAlignItems(tags[.alignSelf]) }
        @inline(__always) set { tags[.alignSelf] = packAlignItems(newValue) }
    }
    public var alignContent: AlignContent? {
        @inline(__always) get { unpackAlignContent(tags[.alignContent]) }
        @inline(__always) set { tags[.alignContent] = packAlignContent(newValue) }
    }
    public var justifyContent: JustifyContent? {
        @inline(__always) get { unpackAlignContent(tags[.justifyContent]) }
        @inline(__always) set { tags[.justifyContent] = packAlignContent(newValue) }
    }

    // MARK: - Extended CSS properties

    public var boxSizing: BoxSizing {
        get { extra.isEmpty ? .borderBox : extra[0].boxSizing }
        set { setExtendedValue(newValue, default: .borderBox, get: { $0.boxSizing }, set: { $0.boxSizing = $1 }) }
    }
    public var scrollbarWidth: Float {
        get { extra.isEmpty ? 0 : extra[0].scrollbarWidth }
        set { setExtendedValue(newValue, default: 0, get: { $0.scrollbarWidth }, set: { $0.scrollbarWidth = $1 }) }
    }
    public var direction: Direction {
        get { extra.isEmpty ? .ltr : extra[0].direction }
        set { setExtendedValue(newValue, default: .ltr, get: { $0.direction }, set: { $0.direction = $1 }) }
    }
    public var textAlign: TextAlign {
        get { extra.isEmpty ? .auto : extra[0].textAlign }
        set { setExtendedValue(newValue, default: .auto, get: { $0.textAlign }, set: { $0.textAlign = $1 }) }
    }
    public var aspectRatio: Float? {
        get { extra.isEmpty ? nil : extra[0].aspectRatio }
        set { setExtendedValue(newValue, default: nil, get: { $0.aspectRatio }, set: { $0.aspectRatio = $1 }) }
    }
    public var margin: Rect<LengthPercentageAuto> {
        get { extra.isEmpty ? Rect(all: .zero) : extra[0].margin }
        set { setExtendedValue(newValue, default: Rect(all: .zero), get: { $0.margin }, set: { $0.margin = $1 }) }
    }
    public var border: Rect<LengthPercentage> {
        get { extra.isEmpty ? Rect(all: .zero) : extra[0].border }
        set { setExtendedValue(newValue, default: Rect(all: .zero), get: { $0.border }, set: { $0.border = $1 }) }
    }
    public var inset: Rect<LengthPercentageAuto> {
        get { extra.isEmpty ? Rect(all: .auto) : extra[0].inset }
        set { setExtendedValue(newValue, default: Rect(all: .auto), get: { $0.inset }, set: { $0.inset = $1 }) }
    }
    public var justifyItems: JustifyItems? {
        get { extra.isEmpty ? nil : extra[0].justifyItems }
        set { setExtendedValue(newValue, default: nil, get: { $0.justifyItems }, set: { $0.justifyItems = $1 }) }
    }
    public var justifySelf: JustifySelf? {
        get { extra.isEmpty ? nil : extra[0].justifySelf }
        set { setExtendedValue(newValue, default: nil, get: { $0.justifySelf }, set: { $0.justifySelf = $1 }) }
    }
    public var gridTemplateRows: [GridTemplateComponent] {
        get { extra.isEmpty ? [] : extra[0].grid.gridTemplateRows }
        set { setGridValue(newValue, default: [], get: { $0.gridTemplateRows }, set: { $0.gridTemplateRows = $1 }) }
    }
    public var gridTemplateColumns: [GridTemplateComponent] {
        get { extra.isEmpty ? [] : extra[0].grid.gridTemplateColumns }
        set { setGridValue(newValue, default: [], get: { $0.gridTemplateColumns }, set: { $0.gridTemplateColumns = $1 }) }
    }
    public var gridAutoRows: [TrackSizingFunction] {
        get { extra.isEmpty ? [] : extra[0].grid.gridAutoRows }
        set { setGridValue(newValue, default: [], get: { $0.gridAutoRows }, set: { $0.gridAutoRows = $1 }) }
    }
    public var gridAutoColumns: [TrackSizingFunction] {
        get { extra.isEmpty ? [] : extra[0].grid.gridAutoColumns }
        set { setGridValue(newValue, default: [], get: { $0.gridAutoColumns }, set: { $0.gridAutoColumns = $1 }) }
    }
    public var gridAutoFlow: GridAutoFlow {
        get { extra.isEmpty ? .row : extra[0].gridAutoFlow }
        set { setExtendedValue(newValue, default: .row, get: { $0.gridAutoFlow }, set: { $0.gridAutoFlow = $1 }) }
    }
    public var gridTemplateAreas: [GridTemplateArea] {
        get { extra.isEmpty ? [] : extra[0].grid.gridTemplateAreas }
        set { setGridValue(newValue, default: [], get: { $0.gridTemplateAreas }, set: { $0.gridTemplateAreas = $1 }) }
    }
    public var gridTemplateRowNames: [[String]] {
        get { extra.isEmpty ? [] : extra[0].grid.gridTemplateRowNames }
        set { setGridValue(newValue, default: [], get: { $0.gridTemplateRowNames }, set: { $0.gridTemplateRowNames = $1 }) }
    }
    public var gridTemplateColumnNames: [[String]] {
        get { extra.isEmpty ? [] : extra[0].grid.gridTemplateColumnNames }
        set { setGridValue(newValue, default: [], get: { $0.gridTemplateColumnNames }, set: { $0.gridTemplateColumnNames = $1 }) }
    }
    public var gridRow: Line<GridPlacement> {
        get { extra.isEmpty ? Line(start: .auto, end: .auto) : extra[0].gridRow }
        set { setExtendedValue(newValue, default: Line(start: .auto, end: .auto), get: { $0.gridRow }, set: { $0.gridRow = $1 }) }
    }
    public var gridColumn: Line<GridPlacement> {
        get { extra.isEmpty ? Line(start: .auto, end: .auto) : extra[0].gridColumn }
        set { setExtendedValue(newValue, default: Line(start: .auto, end: .auto), get: { $0.gridColumn }, set: { $0.gridColumn = $1 }) }
    }
    public var itemIsTable: Bool {
        get { extra.isEmpty ? false : extra[0].itemIsTable }
        set { setExtendedValue(newValue, default: false, get: { $0.itemIsTable }, set: { $0.itemIsTable = $1 }) }
    }
    public var itemIsReplaced: Bool {
        get { extra.isEmpty ? false : extra[0].itemIsReplaced }
        set { setExtendedValue(newValue, default: false, get: { $0.itemIsReplaced }, set: { $0.itemIsReplaced = $1 }) }
    }
    /// Matches Taffy's `Style::item_is_compressible_replaced`.
    public var itemIsCompressibleReplaced: Bool {
        get { extra.isEmpty ? false : extra[0].itemIsCompressibleReplaced }
        set { setExtendedValue(newValue, default: false, get: { $0.itemIsCompressibleReplaced }, set: { $0.itemIsCompressibleReplaced = $1 }) }
    }
    /// Box generation mode matching `CoreStyle::box_generation_mode`.
    public var boxGenerationMode: BoxGenerationMode {
        display == .none ? .none : .normal
    }
    /// Whether this style is `display: block` (`CoreStyle::is_block`).
    public var isBlock: Bool {
        display == .block
    }
    /// Whether this item is replaced (`CoreStyle::is_replaced`).
    public var isReplaced: Bool {
        itemIsReplaced
    }
    /// Whether this item is a compressible replaced item (`CoreStyle::is_compressible_replaced`).
    /// Reading matches upstream `rune-taffy`: true when either `itemIsReplaced` or
    /// `itemIsCompressibleReplaced` is set. Setting updates `itemIsCompressibleReplaced`.
    public var isCompressibleReplaced: Bool {
        get { itemIsReplaced || itemIsCompressibleReplaced }
        set { itemIsCompressibleReplaced = newValue }
    }
    /// Whether this item is a CSS table (`BlockItemStyle::is_table` / `OofItemStyle::is_table`).
    public var isTable: Bool {
        itemIsTable
    }
    public var contain: Contain {
        get { extra.isEmpty ? .none : extra[0].contain }
        set { setExtendedValue(newValue, default: .none, get: { $0.contain }, set: { $0.contain = $1 }) }
    }

    public static let `default` = TaffyStyle()

    /// Base element style used by Rune (`Display.flex`, `Position.relative`, `flexShrink: 0`).
    public static func runeBase(_ direction: FlexDirection = .row) -> TaffyStyle {
        var style = Self()
        style.position = .relative
        style.flexDirection = direction
        style.shrink = ExactLayoutHalf()
        return style
    }

    public init() {}

    public init(
        display: Display = .flex,
        position: Position = .static,
        boxSizing: BoxSizing = .borderBox,
        overflow: Point<Overflow> = Point(x: .visible, y: .visible),
        scrollbarWidth: Float = 0,
        direction: Direction = .ltr,
        textAlign: TextAlign = .auto,
        size: Size<Dimension> = Size(width: .auto, height: .auto),
        minSize: Size<Dimension> = Size(width: .auto, height: .auto),
        maxSize: Size<Dimension> = Size(width: .auto, height: .auto),
        aspectRatio: Float? = nil,
        margin: Rect<LengthPercentageAuto> = Rect(all: .zero),
        padding: Rect<LengthPercentage> = Rect(all: .zero),
        border: Rect<LengthPercentage> = Rect(all: .zero),
        inset: Rect<LengthPercentageAuto> = Rect(all: .auto),
        gap: Size<LengthPercentage> = Size(width: .zero, height: .zero),
        flexDirection: FlexDirection = .row,
        flexWrap: FlexWrap = .noWrap,
        wholeRows: Bool = false,
        flexGrow: Float = 0,
        flexShrink: Float = 1,
        flexBasis: Dimension = .auto,
        alignItems: AlignItems? = nil,
        alignSelf: AlignSelf? = nil,
        justifyItems: JustifyItems? = nil,
        justifySelf: JustifySelf? = nil,
        alignContent: AlignContent? = nil,
        justifyContent: JustifyContent? = nil,
        gridTemplateRows: [GridTemplateComponent] = [],
        gridTemplateColumns: [GridTemplateComponent] = [],
        gridAutoRows: [TrackSizingFunction] = [],
        gridAutoColumns: [TrackSizingFunction] = [],
        gridAutoFlow: GridAutoFlow = .row,
        gridTemplateAreas: [GridTemplateArea] = [],
        gridTemplateRowNames: [[String]] = [],
        gridTemplateColumnNames: [[String]] = [],
        gridRow: Line<GridPlacement> = Line(start: .auto, end: .auto),
        gridColumn: Line<GridPlacement> = Line(start: .auto, end: .auto),
        itemIsTable: Bool = false,
        itemIsReplaced: Bool = false,
        itemIsCompressibleReplaced: Bool = false,
        contain: Contain = .none
    ) {
        self.display = display
        self.position = position
        self.boxSizing = boxSizing
        self.overflow = overflow
        self.scrollbarWidth = scrollbarWidth
        self.direction = direction
        self.textAlign = textAlign
        self.size = size
        self.minSize = minSize
        self.maxSize = maxSize
        self.aspectRatio = aspectRatio
        self.margin = margin
        self.padding = padding
        self.border = border
        self.inset = inset
        self.gap = gap
        self.flexDirection = flexDirection
        self.flexWrap = flexWrap
        self.wholeRows = wholeRows
        self.flexGrow = flexGrow
        self.flexShrink = flexShrink
        self.flexBasis = flexBasis
        self.alignItems = alignItems
        self.alignSelf = alignSelf
        self.justifyItems = justifyItems
        self.justifySelf = justifySelf
        self.alignContent = alignContent
        self.justifyContent = justifyContent
        self.gridTemplateRows = gridTemplateRows
        self.gridTemplateColumns = gridTemplateColumns
        self.gridAutoRows = gridAutoRows
        self.gridAutoColumns = gridAutoColumns
        self.gridAutoFlow = gridAutoFlow
        self.gridTemplateAreas = gridTemplateAreas
        self.gridTemplateRowNames = gridTemplateRowNames
        self.gridTemplateColumnNames = gridTemplateColumnNames
        self.gridRow = gridRow
        self.gridColumn = gridColumn
        self.itemIsTable = itemIsTable
        self.itemIsReplaced = itemIsReplaced
        self.itemIsCompressibleReplaced = itemIsCompressibleReplaced
        self.contain = contain
    }

    var storageTier: StyleStorageTier {
        guard let model = extra.first else { return .inline }
        return model.overflow.isEmpty ? .boxModel : .full
    }

    static var boxModelBytes: Int { MemoryLayout<ExtendedStyle>.stride }

    /// Shared copy-on-write storage is counted once across a retained tree.
    func heapBytes(seen: inout Set<UnsafeRawPointer>) -> Int {
        guard !extra.isEmpty else { return 0 }
        func mark<T>(_ array: [T]) -> Bool {
            guard !array.isEmpty else { return false }
            return array.withUnsafeBufferPointer { seen.insert(UnsafeRawPointer($0.baseAddress!)).inserted }
        }
        func charge<T>(_ array: [T]) -> Int {
            mark(array) ? array.capacity * MemoryLayout<T>.stride : 0
        }
        guard mark(extra) else { return 0 }
        var bytes = MemoryLayout<ExtendedStyle>.stride
        guard mark(extra[0].overflow) else { return bytes }
        bytes += MemoryLayout<FullStyleFields>.stride
        let fields = extra[0].grid
        bytes += charge(fields.gridTemplateRows) + charge(fields.gridTemplateColumns)
        bytes += charge(fields.gridAutoRows) + charge(fields.gridAutoColumns)
        bytes += charge(fields.gridTemplateAreas)
        bytes += charge(fields.gridTemplateRowNames) + charge(fields.gridTemplateColumnNames)
        for names in fields.gridTemplateRowNames { bytes += charge(names) }
        for names in fields.gridTemplateColumnNames { bytes += charge(names) }
        return bytes
    }

    public func heapBytes() -> Int {
        guard !extra.isEmpty else { return 0 }
        let bytes = MemoryLayout<ExtendedStyle>.stride
        guard let full = extra[0].overflow.first else { return bytes }
        let fields = full.grid
        return bytes + MemoryLayout<FullStyleFields>.stride + fields.gridTemplateRows.capacity * MemoryLayout<GridTemplateComponent>.stride
            + fields.gridTemplateColumns.capacity * MemoryLayout<GridTemplateComponent>.stride
            + fields.gridAutoRows.capacity * MemoryLayout<TrackSizingFunction>.stride
            + fields.gridAutoColumns.capacity * MemoryLayout<TrackSizingFunction>.stride
            + fields.gridTemplateAreas.capacity * MemoryLayout<GridTemplateArea>.stride
            + fields.gridTemplateRowNames.capacity * MemoryLayout<[String]>.stride
            + fields.gridTemplateColumnNames.capacity * MemoryLayout<[String]>.stride
            + fields.gridTemplateRowNames.reduce(0) { $0 + $1.capacity * MemoryLayout<String>.stride }
            + fields.gridTemplateColumnNames.reduce(0) { $0 + $1.capacity * MemoryLayout<String>.stride }
    }

    // MARK: - Mutating Setters (matching rune_taffy::style::setters)

    @inlinable
    public mutating func setWidth(_ d: Dimension) {
        size.width = d
    }

    @inlinable
    public mutating func setHeight(_ d: Dimension) {
        size.height = d
    }

    @inlinable
    public mutating func setSize(_ s: Size<Dimension>) {
        size = s
    }

    @inlinable
    public mutating func setMinWidth(_ d: Dimension) {
        minSize.width = d
    }

    @inlinable
    public mutating func setMinHeight(_ d: Dimension) {
        minSize.height = d
    }

    @inlinable
    public mutating func setMaxWidth(_ d: Dimension) {
        maxSize.width = d
    }

    @inlinable
    public mutating func setMaxHeight(_ d: Dimension) {
        maxSize.height = d
    }

    @inlinable
    public mutating func setPadLeft(_ p: Float) {
        padding.left = .length(p)
    }

    @inlinable
    public mutating func setPadRight(_ p: Float) {
        padding.right = .length(p)
    }

    @inlinable
    public mutating func setPadTop(_ p: Float) {
        padding.top = .length(p)
    }

    @inlinable
    public mutating func setPadBottom(_ p: Float) {
        padding.bottom = .length(p)
    }

    @inlinable
    public mutating func setPaddingAll(_ p: Float) {
        let lp = LengthPercentage.length(p)
        padding = Rect(left: lp, right: lp, top: lp, bottom: lp)
    }

    @inlinable
    public mutating func setGap(_ column: Float, _ row: Float) {
        gap = Size(width: .length(column), height: .length(row))
    }

    @inlinable
    public mutating func setGrow(_ g: Float) {
        flexGrow = g
        flexShrink = 1.0
        flexBasis = .zero
    }

    @inlinable
    public mutating func setFlexGrow(_ g: Float) {
        flexGrow = g
    }

    @inlinable
    public mutating func setFlexShrink(_ sh: Float) {
        flexShrink = sh
    }

    @inlinable
    public mutating func setFlexBasis(_ basis: Dimension) {
        flexBasis = basis
    }

    @inlinable
    public mutating func setFlexDirection(_ dir: FlexDirection) {
        flexDirection = dir
    }

    @inlinable
    public mutating func setFlexWrap(_ wrap: FlexWrap) {
        flexWrap = wrap
    }

    @inlinable
    public mutating func setWholeRows() {
        wholeRows = true
    }

    @inlinable
    public mutating func setOverflow(_ x: Overflow, _ y: Overflow) {
        overflow = Point(x: x, y: y)
    }

    @inlinable
    public mutating func setAlignItems(_ a: AlignItems) {
        alignItems = a
    }

    @inlinable
    public mutating func setAlignSelf(_ a: AlignSelf?) {
        alignSelf = a
    }

    @inlinable
    public mutating func setAlignContent(_ a: AlignContent) {
        alignContent = a
    }

    @inlinable
    public mutating func setJustifyContent(_ j: JustifyContent) {
        justifyContent = j
    }

    @inlinable
    public mutating func setAspectRatio(_ ratio: Float?) {
        aspectRatio = ratio
    }

    @inlinable
    public mutating func setEqualColumns(_ n: Int) {
        if display != .none { display = .grid }
        gridTemplateColumns = Array(repeating: .fr(1.0), count: Swift.max(1, n))
    }

    @inlinable
    public mutating func setEqualRows(_ n: Int) {
        if display != .none { display = .grid }
        gridTemplateRows = Array(repeating: .fr(1.0), count: Swift.max(1, n))
    }

    /// A grid of these columns, each `(min, share)`: `minmax(min, share fr)`, or exactly `min`
    /// with no share. Rows are automatic.
    @inlinable
    public mutating func setGridColumns(_ tracks: [(Float, Float)]) {
        if display != .none { display = .grid }
        gridTemplateColumns = Self.gridTracks(tracks)
    }

    @inlinable
    public mutating func setGridRows(_ tracks: [(Float, Float)]) {
        if display != .none { display = .grid }
        gridTemplateRows = Self.gridTracks(tracks)
    }

    @inlinable
    public mutating func setGridColumnTracks(_ tracks: [TrackSizingFunction]) {
        if display != .none { display = .grid }
        gridTemplateColumns = tracks.map(GridTemplateComponent.single)
    }

    @inlinable
    public mutating func setGridRowTracks(_ tracks: [TrackSizingFunction]) {
        if display != .none { display = .grid }
        gridTemplateRows = tracks.map(GridTemplateComponent.single)
    }

    @inlinable public mutating func setGridAutoFlow(_ flow: GridAutoFlow) { gridAutoFlow = flow }
    @inlinable public mutating func setJustifySelf(_ alignment: JustifySelf?) { justifySelf = alignment }
    @inlinable public mutating func setJustifyItems(_ alignment: JustifyItems) { justifyItems = alignment }

    @usableFromInline
    internal static func gridTracks(_ tracks: [(Float, Float)]) -> [GridTemplateComponent] {
        tracks.map { (minWidth, share) in
            let clampedMin: Float = minWidth.isFinite ? Swift.max(minWidth, 0.0) : 0.0
            if share.isFinite && share > 0.0 {
                return .minmax(.length(clampedMin), .fr(share))
            } else {
                return .length(clampedMin)
            }
        }
    }

    /// Span all explicit columns, keeping the row available for automatic placement.
    public mutating func setGridColumnFull() {
        gridColumn = Line(start: .line(1), end: .line(-1))
    }

    /// In a grid, over columns `col..<(col + cols)` and rows `row..<(row + rows)` (0-based).
    @inlinable
    public mutating func setGridPlace(_ col: Int, _ cols: Int, _ row: Int, _ rows: Int) {
        let at: (Int) -> Int16 = { Int16(Swift.min(Swift.max($0, 0), Int(Int16.max) - 1) + 1) }
        let over: (Int) -> UInt16 = { UInt16(Swift.min(Swift.max($0, 1), Int(UInt16.max))) }
        gridColumn = Line(start: .line(at(col)), end: .span(over(cols)))
        gridRow = Line(start: .line(at(row)), end: .span(over(rows)))
    }

    @usableFromInline
    internal static func autoTracks(_ count: RepetitionCount, minimum: Float) -> [GridTemplateComponent] {
        guard minimum.isFinite, minimum > 0 else { return [.fr(1.0)] }
        return [.repeat(count, [.minmax(.length(minimum), .fr(1.0))])]
    }

    @usableFromInline
    internal mutating func setAutoColumns(_ count: RepetitionCount, minWidth: Float) {
        if display != .none { display = .grid }
        gridTemplateColumns = Self.autoTracks(count, minimum: minWidth)
    }

    @inlinable
    public mutating func setAutoFitRows(_ minHeight: Float) {
        if display != .none { display = .grid }
        gridTemplateRows = Self.autoTracks(.autoFit, minimum: minHeight)
    }

    @inlinable
    public mutating func setAutoFillRows(_ minHeight: Float) {
        if display != .none { display = .grid }
        gridTemplateRows = Self.autoTracks(.autoFill, minimum: minHeight)
    }

    @inlinable
    public mutating func setAutoFitColumns(_ minWidth: Float) {
        setAutoColumns(.autoFit, minWidth: minWidth)
    }

    @inlinable
    public mutating func setAutoFillColumns(_ minWidth: Float) {
        setAutoColumns(.autoFill, minWidth: minWidth)
    }

    @inlinable
    public mutating func setGridCell(_ column: Int) {
        setGridPlace(column, 1, 0, 1)
    }

    @inlinable
    public mutating func setPositionAbsolute() {
        position = .absolute
    }

    @inlinable
    public mutating func setAbsoluteInset(_ inset: Rect<LengthPercentageAuto>) {
        position = .absolute
        self.inset = inset
    }

    /// Border widths in points, `[top, right, bottom, left]`, which the box's padding and
    /// content lay out inside.
    @inlinable
    public mutating func setBorder(_ widths: (Float, Float, Float, Float)) {
        let (top, right, bottom, left) = widths
        border = Rect(
            left: .length(left),
            right: .length(right),
            top: .length(top),
            bottom: .length(bottom)
        )
    }

    /// Border widths in points, `[top, right, bottom, left]`.
    @inlinable
    public mutating func setBorder(_ widths: [Float]) {
        guard widths.count >= 4 else { return }
        setBorder((widths[0], widths[1], widths[2], widths[3]))
    }

    @inlinable
    public mutating func setMarginLeft(_ m: Float) {
        margin.left = .length(m)
    }

    @inlinable
    public mutating func setMarginRight(_ m: Float) {
        margin.right = .length(m)
    }

    @inlinable
    public mutating func setMarginTop(_ m: Float) {
        margin.top = .length(m)
    }

    @inlinable
    public mutating func setMarginBottom(_ m: Float) {
        margin.bottom = .length(m)
    }

    @inlinable
    public mutating func setMarginX(_ m: Float) {
        let v = LengthPercentageAuto.length(m)
        margin.left = v
        margin.right = v
    }

    @inlinable
    public mutating func setMarginY(_ m: Float) {
        let v = LengthPercentageAuto.length(m)
        margin.top = v
        margin.bottom = v
    }

    /// Moves this style's outer box sizing and placement onto a fresh column wrapper style and
    /// resets the inner box to fill it. A zero basis prevents a definite
    /// viewport from sizing itself to its contents. Keep intrinsic height
    /// for auto-height horizontal scrollports and max-height popovers.
    /// The wrapper keeps `overflow` too, matching upstream `CompactStyle::take_box_placement`.
    public mutating func takeBoxPlacement() -> TaffyStyle {
        func definite(_ dimension: Dimension) -> Bool {
            switch dimension {
            case .length(let n), .percent(let n): return n.isFinite
            default: return false
            }
        }
        let zeroBasis = definite(size.height) || (overflow.y == .scroll && definite(flexBasis))
        let usesInlinePlacement = extra.isEmpty && display != .grid
        var outer = TaffyStyle.default
        outer.display = display == .none ? .none : .flex
        outer.flexDirection = .column
        outer.overflow = overflow
        outer.flexShrink = flexShrink
        outer.flexGrow = flexGrow
        outer.flexBasis = flexBasis
        outer.position = position
        outer.inset = inset
        outer.size = size
        outer.minSize = minSize
        outer.maxSize = maxSize
        outer.margin = margin
        outer.alignSelf = alignSelf
        outer.justifySelf = justifySelf
        outer.aspectRatio = aspectRatio
        outer.gridRow = gridRow
        outer.gridColumn = gridColumn

        if display == .none { setHidden(false) }
        else if usesInlinePlacement { display = .flex }
        position = .relative
        inset = Rect(all: .auto)
        size = Size(width: .auto, height: .auto)
        minSize = Size(width: .zero, height: .zero)
        maxSize = Size(width: .auto, height: .auto)
        margin = Rect(all: .zero)
        flexGrow = 1.0
        flexShrink = 1.0
        flexBasis = zeroBasis ? .zero : .auto
        alignSelf = nil
        justifySelf = nil
        aspectRatio = nil
        gridRow = Line(start: .auto, end: .auto)
        gridColumn = Line(start: .auto, end: .auto)
        return outer
    }

    @inlinable public mutating func setContain(_ flags: Contain) { contain = flags }

    public var isHidden: Bool { display == .none }

    /// Display suppression preserves the container's tracks while hidden.
    public mutating func setHidden(_ hidden: Bool) {
        if hidden { display = .none }
        else if display == .none { display = hasGridTracks ? .grid : .flex }
    }

    private var hasGridTracks: Bool {
        !gridTemplateRows.isEmpty || !gridTemplateColumns.isEmpty ||
        !gridAutoRows.isEmpty || !gridAutoColumns.isEmpty || !gridTemplateAreas.isEmpty ||
        !gridTemplateColumnNames.isEmpty || !gridTemplateRowNames.isEmpty
    }

    // MARK: - Box Sizing Helpers

    /// Applied only to the style copy seen by the parent flex column, before box-sizing adjustments.
    internal mutating func roundAbsoluteRowHeights() {
        if tags[.extendedDims] == 0 {
            if tags[StyleField(2, 2)] == 0 { sizeValues.height = (sizeValues.height + 0.5).rounded(.down) }
            if tags[StyleField(6, 2)] == 0 {
                minSize.height = .length((minValues.height.value + 0.5).rounded(.down))
            }
            if tags[StyleField(10, 2)] == 0 {
                maxSize.height = .length((maxValues.height.value + 0.5).rounded(.down))
            }
        } else {
            if case .length(let h) = size.height { size.height = .length((h + 0.5).rounded(.down)) }
            if case .length(let h) = minSize.height { minSize.height = .length((h + 0.5).rounded(.down)) }
            if case .length(let h) = maxSize.height { maxSize.height = .length((h + 0.5).rounded(.down)) }
        }
    }

    /// Amount to add to a content-box dimension to convert to border-box (or 0 if already border-box).
    @inlinable
    internal func contentBoxAdjustment(paddingBorderSum: Size<Float>) -> Size<Float> {
        switch boxSizing {
        case .borderBox: return .zero
        case .contentBox: return paddingBorderSum
        }
    }

    /// Resolve numeric lengths/percentages from their inline tags (or extended storage),
    /// including the border-box adjustment.
    internal func resolveSize(parent: Size<Float?>, adjustment: Size<Float>) -> Size<Float?> {
        if tags[.extendedDims] != 0, let extended = extra[0].size {
            return Size(
                width: extended.width.maybeResolve(parent.width).map { $0 + adjustment.width },
                height: extended.height.maybeResolve(parent.height).map { $0 + adjustment.height }
            )
        }
        return tags.resolve(sizeValues, at: 0, parent: parent, adjustment: adjustment)
    }

    internal func resolveMinSize(parent: Size<Float?>, adjustment: Size<Float>) -> Size<Float?> {
        if tags[.extendedDims] != 0, let extended = extra[0].minSize {
            return Size(
                width: extended.width.maybeResolve(parent.width).map { $0 + adjustment.width },
                height: extended.height.maybeResolve(parent.height).map { $0 + adjustment.height }
            )
        }
        return tags.resolve(minValues.floats, at: 4, parent: parent, adjustment: adjustment)
    }

    internal func resolveMaxSize(parent: Size<Float?>, adjustment: Size<Float>) -> Size<Float?> {
        if tags[.extendedDims] != 0, let extended = extra[0].maxSize {
            return Size(
                width: extended.width.maybeResolve(parent.width).map { $0 + adjustment.width },
                height: extended.height.maybeResolve(parent.height).map { $0 + adjustment.height }
            )
        }
        return tags.resolve(maxValues.floats, at: 8, parent: parent, adjustment: adjustment)
    }

    @inline(__always)
    internal var hasPercentPadding: Bool {
        tags.hasPercentPadding
    }

    @inline(__always)
    internal var inlinePaddingValues: Rect<Float> {
        if tags[.extendedPadding] != 0 { return extra[0].padding }
        return paddingValues.map { $0.value }
    }

    internal func resolvedPadding(parentWidth: Float?) -> Rect<Float> {
        if !tags.hasPercentPadding { return inlinePaddingValues }
        return padding.map { $0.resolveOrZero(parentWidth) }
    }

    internal func resolvedBorder(parentWidth: Float?) -> Rect<Float> {
        guard !extra.isEmpty else { return .zero }
        return extra[0].border.map { $0.resolveOrZero(parentWidth) }
    }

    internal func resolvedMargin(parentWidth: Float?) -> Rect<Float?> {
        guard !extra.isEmpty else { return Rect(all: 0) }
        return extra[0].margin.map { $0.maybeResolve(parentWidth) }
    }

    internal func resolvedMarginOrZero(parentWidth: Float?) -> Rect<Float> {
        guard !extra.isEmpty else { return .zero }
        return extra[0].margin.map { $0.resolveOrZero(parentWidth) }
    }

    @inlinable
    internal var isOutOfFlow: Bool {
        position == .absolute || position == .fixed
    }
}

// MARK: - Compact Layout Style Protocols (matching rune_taffy::style::traits)

/// Core layout style interface matching `taffy::CoreStyle` implemented by `CompactStyle`.
public protocol CoreLayoutStyle: Sendable {
    var boxGenerationMode: BoxGenerationMode { get }
    var isBlock: Bool { get }
    var isCompressibleReplaced: Bool { get }
    var isReplaced: Bool { get }
    var boxSizing: BoxSizing { get }
    var direction: Direction { get }
    var overflow: Point<Overflow> { get }
    var scrollbarWidth: Float { get }
    var position: Position { get }
    var inset: Rect<LengthPercentageAuto> { get }
    var size: Size<Dimension> { get }
    var minSize: Size<Dimension> { get }
    var maxSize: Size<Dimension> { get }
    var aspectRatio: Float? { get }
    var margin: Rect<LengthPercentageAuto> { get }
    var padding: Rect<LengthPercentage> { get }
    var border: Rect<LengthPercentage> { get }
    var contain: Contain { get }
}

/// Flexbox container style interface matching `taffy::FlexboxContainerStyle`.
public protocol FlexboxContainerLayoutStyle: CoreLayoutStyle {
    var flexDirection: FlexDirection { get }
    var flexWrap: FlexWrap { get }
    var gap: Size<LengthPercentage> { get }
    var alignContent: AlignContent? { get }
    var alignItems: AlignItems? { get }
    var justifyContent: JustifyContent? { get }
}

/// Flexbox item style interface matching `taffy::FlexboxItemStyle`.
public protocol FlexboxItemLayoutStyle: CoreLayoutStyle {
    var flexBasis: Dimension { get }
    var flexGrow: Float { get }
    var flexShrink: Float { get }
    var alignSelf: AlignSelf? { get }
}

/// Block container style interface matching `taffy::BlockContainerStyle`.
public protocol BlockContainerLayoutStyle: CoreLayoutStyle {
    var textAlign: TextAlign { get }
    var alignContent: AlignContent? { get }
    var justifyItems: JustifyItems? { get }
}

/// Block item style interface matching `taffy::BlockItemStyle`.
public protocol BlockItemLayoutStyle: CoreLayoutStyle {
    var isTable: Bool { get }
    var alignSelf: AlignSelf? { get }
    var justifySelf: JustifySelf? { get }
}

/// Grid container style interface matching `taffy::GridContainerStyle`.
public protocol GridContainerLayoutStyle: CoreLayoutStyle {
    var gridTemplateRows: [GridTemplateComponent] { get }
    var gridTemplateColumns: [GridTemplateComponent] { get }
    var gridAutoRows: [TrackSizingFunction] { get }
    var gridAutoColumns: [TrackSizingFunction] { get }
    var gridAutoFlow: GridAutoFlow { get }
    var gap: Size<LengthPercentage> { get }
    var alignContent: AlignContent? { get }
    var justifyContent: JustifyContent? { get }
    var alignItems: AlignItems? { get }
    var justifyItems: JustifyItems? { get }
    var gridTemplateAreas: [GridTemplateArea] { get }
    var gridTemplateRowNames: [[String]] { get }
    var gridTemplateColumnNames: [[String]] { get }
}

/// Grid item style interface matching `taffy::GridItemStyle`.
public protocol GridItemLayoutStyle: CoreLayoutStyle {
    var gridRow: Line<GridPlacement> { get }
    var gridColumn: Line<GridPlacement> { get }
    var alignSelf: AlignSelf? { get }
    var justifySelf: JustifySelf? { get }
}

/// Out-of-flow item style interface matching `taffy::OofItemStyle`.
public protocol OutOfFlowItemLayoutStyle: CoreLayoutStyle {
    var alignSelf: AlignSelf? { get }
    var justifySelf: JustifySelf? { get }
    var isTable: Bool { get }
    var gridRow: Line<GridPlacement> { get }
    var gridColumn: Line<GridPlacement> { get }
}

extension TaffyStyle:
    CoreLayoutStyle,
    FlexboxContainerLayoutStyle,
    FlexboxItemLayoutStyle,
    BlockContainerLayoutStyle,
    BlockItemLayoutStyle,
    GridContainerLayoutStyle,
    GridItemLayoutStyle,
    OutOfFlowItemLayoutStyle
{}

public typealias CompactStyle = TaffyStyle
public typealias Style = TaffyStyle
