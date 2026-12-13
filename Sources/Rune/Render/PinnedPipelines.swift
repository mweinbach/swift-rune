import RuneRef

/// The shader table is indexed by specialization, independently of the
/// primitive-kind numbers in the frame ABI. Triangle is kind 6 in slot 7.
enum PinnedPipelineSlot: Int, CaseIterable, Sendable {
    case rect, shadow, glyph, image, imageFast, glyphAtlas, layer, triangle, rectOpaque, rectFast

    var kind: RenderPrimitiveKind {
        switch self {
        case .rect, .rectOpaque, .rectFast: .rect
        case .shadow: .shadow
        case .glyph, .glyphAtlas: .glyph
        case .image, .imageFast: .image
        case .layer: .layer
        case .triangle: .triangle
        }
    }

    var mask: RenderPipelinePins { RenderPipelinePins(rawValue: 1 << rawValue) }

    static let windows: [Self] = [.rect, .shadow, .glyph, .triangle, .glyphAtlas, .image, .layer]

    static func scatter<T>(_ built: [T?], slots: [Self]) -> [T?] {
        var result = [T?](repeating: nil, count: allCases.count)
        for (slot, value) in zip(slots, built) { result[slot.rawValue] = value }
        return result
    }

    /// Cancel between driver calls, including after the last compile. A
    /// failed slot is independent of any programs that compiled successfully.
    static func compile<T>(_ slots: [Self], cancelled: () -> Bool,
                           build: (Self) -> T?) -> [T?]? {
        var result: [T?] = []
        result.reserveCapacity(slots.count)
        for slot in slots {
            if cancelled() { return nil }
            result.append(build(slot))
        }
        return cancelled() ? nil : result
    }
}

public func shouldBuildVulkanPinned(backend: GpuBackend, deviceType: GpuDeviceType) -> Bool {
    backend == .vulkan && deviceType != .cpu
}

extension RenderPipelinePins {
    public static let draw: Self = [.rect, .shadow, .glyph, .image, .imageFast, .glyphAtlas, .triangle, .rectOpaque, .rectFast]
}

extension RunPipeline {
    var pin: PinnedPipelineSlot? {
        switch self {
        case .pinnedRect: .rect
        case .pinnedRectOpaque: .rectOpaque
        case .pinnedRectFast: .rectFast
        case .pinnedShadow: .shadow
        case .pinnedGlyph: .glyph
        case .pinnedGlyphAtlas: .glyphAtlas
        case .pinnedImage: .image
        case .pinnedImageFast: .imageFast
        case .pinnedTriangle: .triangle
        case .lcd, .general: nil
        }
    }
}

struct PinnedFrameRuns {
    private(set) var words: [SIMD4<UInt32>] = []
    private var previous: RenderPipelinePins?
    private var lcdPass = false
    private var forced = false

    mutating func reset() { self = Self() }

    /// Binding evidence also records changes in run kind, including the
    /// rectangle-area threshold, atlas vs outline glyphs and image flags.
    mutating func prepare(kinds: [RunKind], rebatched: Bool, available: RenderPipelinePins,
                          lcd: Bool, forceSplit: Bool = false) {
        guard rebatched || previous != available || lcdPass != lcd || forced != forceSplit else { return }
        words.removeAll(keepingCapacity: true)
        previous = available
        lcdPass = lcd
        forced = forceSplit
        guard available.hasDrawPinned else { return }
        emitSpanDraws(kinds, span: kinds.indices, pinned: available, lcdPass: lcd, forceSplit: forceSplit) { span, slot in
            guard let pin = slot.pin else { return }
            words.append(SIMD4(UInt32(span.lowerBound), UInt32(span.upperBound), UInt32(pin.rawValue), 0))
        }
    }
}


/// Primitive codes supported by the baseline and expanded Windows
/// specialization tables. Slot numbers are separate from these ABI values.
public let PINNED_KINDS = [RenderPrimitiveKind.rect, .shadow, .glyph].map { UInt32($0.rawValue) }
public let PINNED_SLOTS = PinnedPipelineSlot.allCases.count
public let PINNED_SLOT_RECT = PinnedPipelineSlot.rect.rawValue
public let PINNED_SLOT_SHADOW = PinnedPipelineSlot.shadow.rawValue
public let PINNED_SLOT_GLYPH = PinnedPipelineSlot.glyph.rawValue
public let PINNED_SLOT_IMAGE = PinnedPipelineSlot.image.rawValue
public let PINNED_SLOT_IMAGE_FAST = PinnedPipelineSlot.imageFast.rawValue
public let PINNED_SLOT_GLYPH_ATLAS = PinnedPipelineSlot.glyphAtlas.rawValue
public let PINNED_SLOT_LAYER = PinnedPipelineSlot.layer.rawValue
public let PINNED_SLOT_TRIANGLE = PinnedPipelineSlot.triangle.rawValue
public let PINNED_SLOT_RECT_OPAQUE = PinnedPipelineSlot.rectOpaque.rawValue
public let PINNED_SLOT_RECT_FAST = PinnedPipelineSlot.rectFast.rawValue

/// Primitive numbers and pipeline indices differ for triangle, image,
/// layer and glyph atlas. Retain the DX12 compiler order independently.
public struct DxbcPinnedSpec: Equatable, Sendable {
    public let slot: Int
    public let kind: UInt32
    public let classic: Bool
    public let tag: String

    public init(slot: Int, kind: UInt32, classic: Bool, tag: String) {
        self.slot = slot
        self.kind = kind
        self.classic = classic
        self.tag = tag
    }
}

public let DXBC_PINNED = PinnedPipelineSlot.windows.map { slot in
    let kind = UInt32(slot.kind.rawValue)
    return DxbcPinnedSpec(slot: slot.rawValue, kind: kind,
                          classic: slot == .glyphAtlas || slot == .image || slot == .layer,
                          tag: slot == .glyphAtlas ? "k2-atlas" : "k\(kind)")
}
public let DXBC_PINNED_KINDS = DXBC_PINNED.map(\.kind)

public func pinnedWgsl(_ kind: UInt32) -> String? {
    RenderShaderVariants.pinned(kind)
}

public func pinnedClassicWgsl(_ kind: UInt32) -> String? {
    RenderShaderVariants.pinned(kind, outlines: false)
}

public func pinnedSpecWgslBlake3(_ spec: DxbcPinnedSpec) -> String? {
    if !spec.classic { return pinnedWgslBlake3(spec.kind) }
    return pinnedClassicWgsl(spec.kind).map { Blake3.hashHex(Array($0.utf8)) }
}
