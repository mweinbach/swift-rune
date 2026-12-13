/// Specialized pipelines available on the current device, in shader variant
/// slot order. A missing pipeline always falls back to the general shader.
public struct RenderPipelinePins: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public init<T: BinaryInteger>(rawValue: T) { self.rawValue = UInt16(rawValue) }
    public static let rect = Self(rawValue: 1 << 0)
    public static let shadow = Self(rawValue: 1 << 1)
    public static let glyph = Self(rawValue: 1 << 2)
    public static let image = Self(rawValue: 1 << 3)
    public static let imageFast = Self(rawValue: 1 << 4)
    public static let glyphAtlas = Self(rawValue: 1 << 5)
    public static let layer = Self(rawValue: 1 << 6)
    public static let triangle = Self(rawValue: 1 << 7)
    public static let rectOpaque = Self(rawValue: 1 << 8)
    public static let rectFast = Self(rawValue: 1 << 9)
    public var hasDrawPinned: Bool { !subtracting(.layer).isEmpty }
}

public let MAX_RUNS = 64
public let MIN_RUN = 8
public let MIN_VULKAN_RUN = 2

/// A ready glyph shader alone does not imply that small draw calls are cheap.
/// Keep native GL, Metal, DX12 and browser batches within the standard cap.
public enum SpanRunPolicy: Sendable, Equatable {
    case standard, vulkanWide

    public static func forBackend(_ backend: GpuBackend) -> Self {
        backend == .vulkan ? .vulkanWide : .standard
    }
}
public let MIN_TRIANGLE_PINNED_RUN = 16
public let MIN_OPAQUE_RECT_RUN = MIN_RUN
public let MAX_IMAGE_SPAN_RUNS = 256
public let LARGE_IMAGE_MIN_AREA: Float = 4096

public enum RunPipeline: UInt8, Equatable, Sendable {
    case pinnedRect, pinnedShadow, pinnedGlyph, pinnedGlyphAtlas
    case pinnedImage, pinnedImageFast, pinnedTriangle, general, lcd
    case pinnedRectFast, pinnedRectOpaque
}

/// Restricted premultiplied image shader. Signed corners, flipped UVs, soft
/// clipping and alternate transfer functions all require the full shader.
public func isFastImage(_ i: RenderInstance) -> Bool {
    guard i.params.y == KIND_IMAGE, i.params.z.isFinite, i.params.w.isFinite,
          i.params.z >= 0, i.params.w >= 0,
          let flags = UInt32(exactly: (i.params.z + 0.5).rounded(.towardZero)),
          flags & ~IMAGE_FLAG_OPAQUE == IMAGE_FLAG_PREMULTIPLIED,
          (i.params.w + 0.5).rounded(.towardZero) <= 1,
          i.fade.x == 0, i.fade.y == 0, i.fade.z == 0,
          i.rect.z > 0, i.rect.w > 0, i.fill.w.isFinite, i.fill.w >= 0 else { return false }
    for lane in 0..<4 {
        guard i.rect[lane].isFinite, i.clip[lane].isFinite,
              i.radii[lane].isFinite, i.radii[lane] >= 0,
              i.uv[lane] >= 0, i.uv[lane] <= 1_048_576 else { return false }
    }
    if i.fade.w != 0 {
        let w = i.clip.z - i.clip.x, h = i.clip.w - i.clip.y
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return false }
        let rounded = unpackClipRadii(i.fade.w)
        for lane in 0..<4 where !rounded[lane].isFinite || rounded[lane] < 0 { return false }
    }
    return true
}

/// The fast blended shader handles solid and circular-rounded fills,
/// including packed edge strips. Continuous corners, slant, per-side
/// border widths, patterned clips and soft masks need the general shader.
public func isFastRect(_ i: RenderInstance) -> Bool {
    guard i.params.y == KIND_RECT, i.fade == .zero, i.params.x >= 0, i.params.z >= 0,
          i.rect.z >= 0, i.rect.w >= 0, i.uv == .zero || i.uv.z < 0 else { return false }
    for lane in 0..<4 {
        guard i.radii[lane].isFinite, i.radii[lane] >= 0, i.uv[lane].isFinite,
              i.rect[lane].isFinite, i.fill[lane].isFinite, i.border[lane].isFinite,
              i.params[lane].isFinite, i.clip[lane].isFinite else { return false }
    }
    return true
}

/// With integer bounds inside ±2^20 the center and half-size arithmetic
/// stay exact in Float. Every covered sample has alpha one, so the target
/// can be written directly without loading destination color for blending.
private func opaqueFlatRectTail(_ i: RenderInstance) -> Bool {
    guard i.fill.w == 1, i.radii == .zero, i.border == .zero, i.uv == .zero,
          i.params.x == 0, i.params.z == 0, i.rect.z > 0, i.rect.w > 0 else { return false }
    for lane in 0..<4 {
        let rect = i.rect[lane], clip = i.clip[lane]
        guard abs(rect) <= 1_048_576, rect == rect.rounded(.towardZero),
              abs(clip) <= 1_048_576, clip == clip.rounded(.towardZero) else { return false }
    }
    return true
}

public func isOpaqueFlatRect(_ instance: RenderInstance) -> Bool {
    isFastRect(instance) && opaqueFlatRectTail(instance)
}

public enum RunKind: UInt8, Equatable, Sendable {
    case rect, rectLarge, shadow, atlasGlyph, outlineGlyph, lcdGlyph
    case fastImage, fastImageLarge, image, imageLarge, triangle, other, unknown, lcdOutlineGlyph

    case rectFast, rectFastLarge, rectOpaqueFlat, rectOpaqueFlatLarge

    var isGlyph: Bool {
        switch self {
        case .atlasGlyph, .outlineGlyph, .lcdGlyph, .lcdOutlineGlyph: true
        default: false
        }
    }

    /// Missing secondary atlas bindings never fall back to page zero for
    /// glyph draws. Non-glyph runs sharing the binding can still render.
    static func resolveGlyphPage(_ page: Int, available: Int, kinds: [RunKind], span: Range<Int>) -> Int? {
        if page >= 0 && page < available { return page }
        guard available > 0, span.lowerBound >= 0, span.upperBound <= kinds.count,
              !kinds[span].contains(where: { $0.isGlyph }) else { return nil }
        return 0
    }

    public var isRect: Bool {
        switch self {
        case .rect, .rectLarge, .rectFast, .rectFastLarge, .rectOpaqueFlat, .rectOpaqueFlatLarge: true
        default: false
        }
    }

    fileprivate var isLargeRect: Bool {
        self == .rectLarge || self == .rectFastLarge || self == .rectOpaqueFlatLarge
    }

    public static func of(_ instance: RenderInstance) -> RunKind {
        let w = instance.rect.z, h = instance.rect.w
        let large = w.isFinite && h.isFinite && w > 0 && h > 0 && w * h >= LARGE_IMAGE_MIN_AREA
        switch instance.primitiveKind {
        case .rect:
            guard isFastRect(instance) else { return large ? .rectLarge : .rect }
            if opaqueFlatRectTail(instance) { return large ? .rectOpaqueFlatLarge : .rectOpaqueFlat }
            return large ? .rectFastLarge : .rectFast
        case .shadow: return .shadow
        case .glyph:
            if instance.isLCDGlyph {
                let gamma = instance.params.w
                return instance.radii.w > 0 || !gamma.isFinite || gamma < 0 ? .lcdOutlineGlyph : .lcdGlyph
            }
            return instance.radii.w > 0 ? .outlineGlyph : .atlasGlyph
        case .image:
            if isFastImage(instance) { return large ? .fastImageLarge : .fastImage }
            return large ? .imageLarge : .image
        case .triangle: return .triangle
        case nil: return .unknown
        default: return .other
        }
    }

    public func pipeline(pinned: RenderPipelinePins, lcdPass: Bool) -> RunPipeline {
        switch self {
        case .rectOpaqueFlat, .rectOpaqueFlatLarge:
            if pinned.contains(.rectOpaque) { return .pinnedRectOpaque }
            fallthrough
        case .rectFast, .rectFastLarge:
            if pinned.contains(.rectFast) { return .pinnedRectFast }
            fallthrough
        case .rect, .rectLarge: return pinned.contains(.rect) ? .pinnedRect : .general
        case .shadow: return pinned.contains(.shadow) ? .pinnedShadow : .general
        case .atlasGlyph where pinned.contains(.glyphAtlas): return .pinnedGlyphAtlas
        case .lcdGlyph where lcdPass, .lcdOutlineGlyph where lcdPass: return .lcd
        case .lcdGlyph, .lcdOutlineGlyph, .atlasGlyph, .outlineGlyph: return pinned.contains(.glyph) ? .pinnedGlyph : .general
        case .fastImage, .fastImageLarge:
            if pinned.contains(.imageFast) { return .pinnedImageFast }
            fallthrough
        case .image, .imageLarge: return pinned.contains(.image) ? .pinnedImage : .general
        case .triangle: return pinned.contains(.triangle) ? .pinnedTriangle : .general
        case .other: return .general
        case .unknown: return lcdPass ? .lcd : .general
        }
    }

    fileprivate func largeTile(_ pinned: RenderPipelinePins, includingRects: Bool) -> Bool {
        switch self {
        case .fastImageLarge: return pinned.contains(.imageFast) || pinned.contains(.image)
        case .imageLarge: return pinned.contains(.image)
        case .rectOpaqueFlatLarge:
            if includingRects && pinned.contains(.rectOpaque) { return true }
            fallthrough
        case .rectFastLarge:
            if includingRects && pinned.contains(.rectFast) { return true }
            fallthrough
        case .rectLarge: return includingRects && pinned.contains(.rect)
        default: return false
        }
    }
}

public func canUsePinned(plainFrame: Bool, lcdFrame: Bool, windowTarget: Bool, sameFormat: Bool) -> Bool {
    (plainFrame || (lcdFrame && windowTarget)) && sameFormat
}

/// Streaming draw planner. A wide pass can contain thousands of tiny labels,
/// so the budget check stops scanning as soon as the run cap is exceeded.
private struct PipelineRuns {
    let kinds: [RunKind]
    let span: Range<Int>
    let pinned: RenderPipelinePins
    let lcd: Bool
    var policy: SpanRunPolicy = .standard

    var fallback: RunPipeline {
        guard lcd else { return .general }
        guard span.upperBound <= kinds.count else { return .lcd }
        return kinds[span].contains { $0 == .lcdGlyph || $0 == .lcdOutlineGlyph || $0 == .unknown } ? .lcd : .general
    }

    func walk(coalescing: Bool, _ visit: (Range<Int>, RunPipeline) -> Bool) {
        guard span.lowerBound >= 0 else { return }
        let end = min(span.upperBound, kinds.count)
        var cursor = span.lowerBound
        var open: Range<Int>?
        var slot: RunPipeline = .general
        while cursor < span.upperBound {
            let first = cursor
            var next: RunPipeline
            if cursor < end {
                next = kinds[cursor].pipeline(pinned: pinned, lcdPass: lcd)
                cursor += 1
                while cursor < end && kinds[cursor].pipeline(pinned: pinned, lcdPass: lcd) == next {
                    cursor += 1
                }
                if cursor == end && next == (lcd ? .lcd : .general) { cursor = span.upperBound }
            } else {
                next = lcd ? .lcd : .general
                cursor = span.upperBound
            }
            if coalescing && next == .pinnedTriangle && cursor - first < MIN_TRIANGLE_PINNED_RUN { next = .general }
            if coalescing && next == .pinnedRectOpaque && cursor - first < MIN_OPAQUE_RECT_RUN &&
                !kinds[first..<cursor].contains(.rectOpaqueFlatLarge) {
                next = RunKind.rectFast.pipeline(pinned: pinned, lcdPass: lcd)
            }
            if let current = open, slot == next {
                open = current.lowerBound..<cursor
            } else {
                if let current = open, !visit(current, slot) { return }
                slot = next
                open = first..<cursor
            }
        }
        if let current = open { _ = visit(current, slot) }
    }

    var few: Bool {
        let atlas = policy == .vulkanWide && pinned.contains(.glyphAtlas)
        var large = 0
        if policy == .vulkanWide && (atlas || pinned.contains(.imageFast) || pinned.contains(.image)) {
            for kind in kinds[span.clamped(to: kinds.indices)] where kind.largeTile(pinned, includingRects: atlas) {
                large += 1
            }
        }
        let maximum = atlas || large > 0 ? MAX_IMAGE_SPAN_RUNS : MAX_RUNS
        var count = 0
        walk(coalescing: true) { _, _ in
            count += 1
            return count <= maximum
        }
        let budget = large * 10 + span.count / (atlas ? MIN_VULKAN_RUN : MIN_RUN)
        return count <= 1 || count <= min(maximum, budget)
    }

    enum Tier: CaseIterable { case full, longGlyphs, fillHeavy, imagesOnly }

    func hybrid(_ tier: Tier, fallback: RunPipeline, _ visit: (Range<Int>, RunPipeline) -> Bool) {
        let glyphMinimum = policy == .vulkanWide && pinned.contains(.glyphAtlas) ? MIN_VULKAN_RUN : MIN_RUN
        var pending: (span: Range<Int>, slot: RunPipeline, solo: RunPipeline?)?
        var stopped = false
        walk(coalescing: true) { range, slot in
            let promote: Bool
            let slice = kinds[range.clamped(to: kinds.indices)]
            switch slot {
            case .pinnedImage, .pinnedImageFast:
                promote = slice.contains { $0.largeTile(pinned, includingRects: false) }
            case .pinnedRectOpaque: promote = tier != .imagesOnly
            case .pinnedRect, .pinnedRectFast:
                promote = tier != .imagesOnly && slice.contains(where: { $0.isLargeRect })
            case .pinnedShadow: promote = tier != .imagesOnly
            case .pinnedGlyph, .pinnedGlyphAtlas:
                promote = (tier == .full && range.count >= glyphMinimum)
                    || (tier == .longGlyphs && range.count >= MIN_RUN)
            default: promote = false
            }
            let effective = promote ? slot : fallback
            if let open = pending, open.slot == effective {
                pending = (open.span.lowerBound..<range.upperBound, effective, nil)
            } else {
                if let open = pending, !visit(open.span, open.solo ?? open.slot) {
                    stopped = true
                    return false
                }
                pending = (range, effective, !promote && slot != fallback ? slot : nil)
            }
            return true
        }
        if !stopped, let open = pending { _ = visit(open.span, open.solo ?? open.slot) }
    }
}

public func fewPipelineRuns(_ kinds: [RunKind], span: Range<Int>, pinned: RenderPipelinePins,
                            lcdPass: Bool) -> Bool {
    fewPipelineRuns(kinds, span: span, pinned: pinned, lcdPass: lcdPass, policy: .standard)
}

public func fewPipelineRuns(_ kinds: [RunKind], span: Range<Int>, pinned: RenderPipelinePins,
                            lcdPass: Bool, policy: SpanRunPolicy) -> Bool {
    PipelineRuns(kinds: kinds, span: span, pinned: pinned, lcd: lcdPass, policy: policy).few
}

public func pipelineRuns(_ kinds: [RunKind], span: Range<Int>, pinned: RenderPipelinePins,
                         lcdPass: Bool, coalescing: Bool = false) -> [(Range<Int>, RunPipeline)] {
    let planner = PipelineRuns(kinds: kinds, span: span, pinned: pinned, lcd: lcdPass)
    var out: [(Range<Int>, RunPipeline)] = []
    planner.walk(coalescing: coalescing) { out.append(($0, $1)); return true }
    return out
}

/// Emits a bounded number of contiguous runs in painter order. Tiny triangle
/// bursts merge with ordinary draws while long runs retain their own pipeline.
@discardableResult
public func emitSpanDraws(_ kinds: [RunKind], span: Range<Int>, pinned: RenderPipelinePins?,
                          lcdPass: Bool, forceSplit: Bool = false,
                          _ emit: (Range<Int>, RunPipeline) -> Void) -> Bool {
    emitSpanDraws(kinds, span: span, pinned: pinned, lcdPass: lcdPass, forceSplit: forceSplit,
                  policy: .standard, emit)
}

@discardableResult
public func emitSpanDraws(_ kinds: [RunKind], span: Range<Int>, pinned: RenderPipelinePins?,
                          lcdPass: Bool, forceSplit: Bool = false, policy: SpanRunPolicy,
                          _ emit: (Range<Int>, RunPipeline) -> Void) -> Bool {
    guard !span.isEmpty, span.lowerBound >= 0 else { return false }
    let planner = PipelineRuns(kinds: kinds, span: span, pinned: pinned ?? [], lcd: lcdPass, policy: policy)
    guard let pinned, pinned.hasDrawPinned else {
        emit(span, planner.fallback)
        return false
    }
    if forceSplit || planner.few {
        planner.walk(coalescing: !forceSplit) { emit($0, $1); return true }
        return true
    }
    let fallback = planner.fallback
    let maxDraws = policy == .vulkanWide ? MAX_IMAGE_SPAN_RUNS : MAX_RUNS
    for tier in PipelineRuns.Tier.allCases {
        if tier == .longGlyphs && (policy != .vulkanWide || !pinned.contains(.glyphAtlas)) { continue }
        var draws = 0, specialized = 0
        planner.hybrid(tier, fallback: fallback) { _, slot in
            draws += 1
            if slot != fallback { specialized += 1 }
            return draws <= maxDraws
        }
        if draws <= maxDraws {
            guard specialized != 0 else { break }
            planner.hybrid(tier, fallback: fallback) { emit($0, $1); return true }
            return true
        }
    }
    emit(span, fallback)
    return false
}
