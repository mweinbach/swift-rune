import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

/// Separates help text from each of its `El.helpKeys` keycaps (`crates/rune/src/el/help.rs`).
internal let runeHelpKeySeparator: Character = "\u{1f}"

/// Separates help rows in `El.helpRow` (`crates/rune/src/el/help.rs`).
internal let runeHelpRowSeparator: Character = "\u{1e}"

/// Converts internal help markers into human/a11y plain text:
/// keycaps separated by a space, rows separated by a newline.
public func runeHelpWords(_ help: String) -> String {
    guard help.contains(runeHelpKeySeparator) || help.contains(runeHelpRowSeparator) else {
        return help
    }
    return help
        .replacingOccurrences(of: String(runeHelpKeySeparator), with: " ")
        .replacingOccurrences(of: String(runeHelpRowSeparator), with: "\n")
}

/// Visual and timing configuration for `El.help` tooltips (`rune::HelpLook`).
public struct HelpLook: Sendable, Equatable {
    public struct Ring: Sendable, Equatable {
        public var width: Float
        public var color: Color

        public init(width: Float, color: Color) {
            self.width = width
            self.color = color
        }
    }

    public struct KeyCap: Sendable, Equatable {
        public var fill: Color
        public var ink: Color
        public var font: TextStyle
        public var height: Float
        public var padX: Float
        public var radius: Float
        public var gap: Float
        public var lead: Float
        public var upper: Bool
        var iconResolver: HelpKeyIconResolver?
        public var iconSize: Float?

        public init(
            fill: Color,
            ink: Color,
            font: TextStyle,
            height: Float = 16.0,
            padX: Float = 4.0,
            radius: Float = 3.0,
            gap: Float = 2.0,
            lead: Float = 6.0,
            upper: Bool = false
        ) {
            self.fill = fill
            self.ink = ink
            self.font = font
            self.height = height
            self.padX = padX
            self.radius = radius
            self.gap = gap
            self.lead = lead
            self.upper = upper
        }
    }

    public var fill: Color
    public var ink: Color
    public var ringSpec: Ring?
    public var radius: Float
    public var paddingX: Float
    public var paddingY: Float
    public var font: TextStyle
    public var maxW: Float?
    fileprivate var placementGapBelow: Float

    /// Expected gap for a plain text row at the configured size. Placement
    /// uses the measured first baseline instead, including keycap padding.
    public var gapBelow: Float {
        get { placementGapBelow + estimatedLineDrop }
        set { placementGapBelow = newValue - estimatedLineDrop }
    }

    private var estimatedLineDrop: Float {
        guard let line else { return 0 }
        func baseline(_ style: TextStyle) -> Float {
            (style.lineHeight ?? style.size * 1.4) * 0.5 + style.size * 0.35
        }
        return max(0, (baseline(line) - (paddingY + baseline(font))).rounded())
    }
    public var gapOver: Float
    public var margin: Float
    public var delaySeconds: Double?
    public var skipSeconds: Double
    /// The keyboard focusing a help element shows its tooltip at once (`HelpLook::on_focus`, #1300).
    public var onFocus: Bool
    public var fadeEnter: Double
    public var fadeExit: Double
    public var fadeScale: Float
    public var shadowLayers: [Shadow]
    public var key: KeyCap
    public var rowGap: Float
    /// Default preferred tooltip side when an element sets no `El.helpSide` (`HelpLook::side`, #1911).
    public var defaultSide: Side?
    /// Pointer arrow triangle size in logical points (`HelpLook::arrow`, #1911).
    public var arrowSize: Float
    public var line: TextStyle? = nil

    public static let maxShadows = 4

    public static func system(dark: Bool) -> HelpLook {
        @inline(__always) func grey(_ v: Float) -> Color {
            Color(r: v, g: v, b: v, a: 1.0)
        }
        let fill: Color
        let ink: Color
        let edge: Color
        if dark {
            fill = grey(0.17)
            ink = grey(0.93)
            edge = Color.white.alpha(0.14)
        } else {
            fill = grey(0.98)
            ink = grey(0.11)
            edge = Color.black.alpha(0.16)
        }
        return HelpLook(
            fill: fill,
            ink: ink,
            ringSpec: Ring(width: 1.0, color: edge),
            radius: 5.0,
            paddingX: 7.0,
            paddingY: 4.0,
            font: TextStyle(size: 12.0, weight: 400.0, lineHeight: 16.0),
            maxW: 300.0,
            placementGapBelow: 6.0,
            gapOver: 4.0,
            margin: 4.0,
            delaySeconds: nil,
            skipSeconds: 0.0,
            onFocus: false,
            fadeEnter: 0.0,
            fadeExit: 0.0,
            fadeScale: 1.0,
            shadowLayers: [],
            key: KeyCap(
                fill: ink.alpha(0.08),
                ink: ink.alpha(0.7),
                font: TextStyle(size: 11.0, weight: 500.0, lineHeight: 11.0),
                height: 16.0,
                padX: 4.0,
                radius: 3.0,
                gap: 2.0,
                lead: 6.0,
                upper: false
            ),
            rowGap: 4.0,
            defaultSide: nil,
            arrowSize: 0.0
        )
    }

    /// Sets the default preferred side when an element does not call `El.helpSide` (`HelpLook::side`).
    public func side(_ side: Side?) -> HelpLook {
        var copy = self
        copy.defaultSide = side
        return copy
    }

    /// Sets the tooltip pointer triangle size in logical points (`HelpLook::arrow`).
    public func arrow(_ size: Float) -> HelpLook {
        var copy = self
        copy.arrowSize = size.isFinite ? max(0.0, size) : 0.0
        return copy
    }

    public func rowGap(_ gap: Float) -> HelpLook {
        var copy = self
        copy.rowGap = gap.isFinite ? max(0.0, gap) : 0.0
        return copy
    }

    public func sitOnLine(_ strut: TextStyle) -> Self {
        var copy = self
        copy.line = strut
        return copy
    }

    public func keycapIcon(_ resolve: @escaping @Sendable (String) -> SVGIcon?) -> Self {
        var copy = self
        copy.key.iconResolver = HelpKeyIconResolver(resolve)
        return copy
    }

    public func keycapIconSize(_ size: Float) -> Self {
        var copy = self
        copy.key.iconSize = size.isFinite ? max(0, size) : 0
        return copy
    }

    public func keycaps(fill: Color, ink: Color, font: TextStyle, upper: Bool) -> HelpLook {
        var copy = self
        copy.key.fill = fill
        copy.key.ink = ink
        copy.key.font = font
        copy.key.upper = upper
        return copy
    }

    public func keycapShape(height: Float, padX: Float, radius: Float, gap: Float, lead: Float) -> HelpLook {
        var copy = self
        copy.key.height = max(0.0, height)
        copy.key.padX = max(0.0, padX)
        copy.key.radius = max(0.0, radius)
        copy.key.gap = max(0.0, gap)
        copy.key.lead = max(0.0, lead)
        return copy
    }

    public func fill(_ color: Color) -> HelpLook {
        var copy = self
        copy.fill = color
        return copy
    }

    public func ink(_ color: Color) -> HelpLook {
        var copy = self
        copy.ink = color
        return copy
    }

    public func ring(_ width: Float, _ color: Color) -> HelpLook {
        var copy = self
        copy.ringSpec = (width > 0.0 && width.isFinite) ? Ring(width: width, color: color) : nil
        return copy
    }

    public func radius(_ r: Float) -> HelpLook {
        var copy = self
        copy.radius = max(0.0, r)
        return copy
    }

    public func padding(_ x: Float, _ y: Float) -> HelpLook {
        var copy = self
        copy.paddingX = max(0.0, x)
        copy.paddingY = max(0.0, y)
        return copy
    }

    public func font(_ style: TextStyle) -> HelpLook {
        var copy = self
        copy.font = style
        return copy
    }

    public func maxWidth(_ w: Float?) -> HelpLook {
        var copy = self
        copy.maxW = w.flatMap { $0 > 0.0 ? $0 : nil }
        return copy
    }

    public func gap(_ g: Float) -> HelpLook {
        var copy = self
        copy.placementGapBelow = g
        copy.gapOver = g
        return copy
    }

    public func margin(_ m: Float) -> HelpLook {
        var copy = self
        copy.margin = max(0.0, m)
        return copy
    }

    public func delay(_ secs: Double) -> HelpLook {
        var copy = self
        copy.delaySeconds = max(0.0, secs)
        return copy
    }

    public func skipDelay(_ secs: Double) -> HelpLook {
        var copy = self
        copy.skipSeconds = max(0.0, secs)
        return copy
    }

    /// The keyboard moving focus onto a help element (a Tab, an arrow) shows its tooltip at once,
    /// with no delay, as a web tooltip opens on `focus`; a press that focuses it doesn't. The
    /// pointer resting on another help element shows that one instead. Off by default
    /// (`HelpLook::on_focus`, #1300).
    public func onFocus(_ on: Bool) -> HelpLook {
        var copy = self
        copy.onFocus = on
        return copy
    }

    public func fade(enter: Double, exit: Double, scale: Float = 1.0) -> HelpLook {
        var copy = self
        copy.fadeEnter = max(0.0, enter)
        copy.fadeExit = max(0.0, exit)
        copy.fadeScale = scale.isFinite ? max(0.0, min(1.0, scale)) : 1.0
        return copy
    }

    public func shadows(_ layers: [Shadow]) -> HelpLook {
        var copy = self
        copy.shadowLayers = Array(layers.filter { !$0.inset }.prefix(Self.maxShadows))
        return copy
    }
}

// MARK: - Tooltip State Machine & Hit Geometry

internal struct HelpHitRecord: Sendable {
    var path: String
    var key: String?
    /// Visible clipped rect in window points: `[x0, y0, x1, y1]`.
    var rect: SIMD4<Float>
    /// Number of interactive hits already recorded before this help element painted.
    var seq: Int
    var text: String
    var side: Side?
    var linkIndex: Int?
}

internal struct HelpInteractiveHitRecord: Sendable {
    var path: String
    /// Bounds in window points: `[x0, y0, x1, y1]`.
    var rect: SIMD4<Float>
}

internal struct HelpTarget: Equatable, Sendable {
    var path: String
    var link: Int?
}

internal enum HelpTipState: Equatable, Sendable {
    case idle
    case warm(until: Double)
    case waiting(target: HelpTarget, since: Double, open: Double, at: Vec2)
    case open(target: HelpTarget, since: Double)
    case suppressed(target: HelpTarget)

    var target: HelpTarget? {
        switch self {
        case .waiting(let target, _, _, _), .open(let target, _), .suppressed(let target):
            return target
        case .idle, .warm:
            return nil
        }
    }
}

internal enum HelpOver: Equatable, Sendable {
    case away
    case nothing
    case help(HelpTarget)
    case covered(HelpTarget)
    /// The help element the keyboard focused, with the pointer on no other (`HelpLook.onFocus`, #1300).
    case focused(HelpTarget)
    /// A help element held open (`El.helpOpen`), whatever the pointer does (#1300).
    case forced(HelpTarget)
}

internal enum HelpStepEvent: Equatable, Sendable {
    case frame(over: HelpOver, now: Double)
    case pointerMoved(now: Double)
    case dismiss
}

internal enum HelpEffect: Equatable, Sendable {
    case wakeAt(Double)
    case fadeOut
}

internal struct HelpDrawnTip: Sendable {
    var text: String
    /// Anchor box in window points `[x0, y0, x1, y1]`.
    var anchor: SIMD4<Float>
    var side: Side?
    var alpha: Float
    var scale: Float
    var keycaps: [HelpKey] = []
}

internal struct HelpRuntimeState: Sendable {
    var hits: [HelpHitRecord] = []
    /// The first visible help element this frame that `El.helpOpen` holds open (`HitState::help_held`, #1300).
    var heldNodeId: NodeId? = nil
    var interactiveHits: [HelpInteractiveHitRecord] = []
    var tipState: HelpTipState = .idle
    var currentTip: (text: String, rect: SIMD4<Float>)? = nil
    var drawn: HelpDrawnTip? = nil
    var drawnOccluders: [Occluder] = []
    var leaving: (tip: HelpDrawnTip, closedAt: Double)? = nil
    var native: Bool = false
    var regions: [(rect: SIMD4<Float>, text: String)] = []
}

/// Sensor jitter is measured relative to where the wait started, so a
/// sequence of small moves eventually counts as actual motion.
internal func movedPastHelpRest(_ start: Vec2, _ point: Vec2) -> Bool {
    let dx = point.x - start.x, dy = point.y - start.y
    return dx * dx + dy * dy > 4
}

internal func stepHelpTip(
    _ tip: inout HelpTipState,
    event: HelpStepEvent,
    openDelay: Double,
    skipDelay: Double,
    point: Vec2 = .zero
) -> [HelpEffect] {
    func suppress(_ t: inout HelpTipState) -> [HelpEffect] {
        switch t {
        case .open(let target, _):
            t = .suppressed(target: target)
            return [.fadeOut]
        case .waiting(let target, _, _, _), .suppressed(let target):
            t = .suppressed(target: target)
            return []
        case .idle, .warm:
            return []
        }
    }

    func leave(_ t: inout HelpTipState, at: HelpTarget?, now: Double) -> [HelpEffect] {
        let wasOpen: Bool
        let currentlyWarm: Bool
        switch t {
        case .open:
            wasOpen = true
            currentlyWarm = skipDelay > 0.0
        case .warm(let until):
            wasOpen = false
            currentlyWarm = now <= until
        default:
            wasOpen = false
            currentlyWarm = false
        }
        var effects: [HelpEffect] = wasOpen ? [.fadeOut] : []
        if let target = at {
            if currentlyWarm {
                t = .open(target: target, since: now)
            } else {
                if now + 1e-6 < now + openDelay { effects.append(.wakeAt(now + openDelay)) }
                t = .waiting(target: target, since: now, open: openDelay, at: point)
            }
        } else if wasOpen && skipDelay > 0.0 {
            t = .warm(until: now + skipDelay)
        } else if !currentlyWarm {
            t = .idle
        }
        return effects
    }

    func openNow(_ t: inout HelpTipState, at: HelpTarget, now: Double) -> [HelpEffect] {
        let effects: [HelpEffect]
        if case .open = t {
            effects = [.fadeOut]
        } else {
            effects = []
        }
        t = .open(target: at, since: now)
        return effects
    }

    switch event {
    case .dismiss:
        return suppress(&tip)
    case .pointerMoved(let now):
        // Explicit reset for callers that already crossed their own slop.
        if case .waiting(let target, _, _, _) = tip {
            tip = .waiting(target: target, since: now, open: openDelay, at: point)
            return now + 1e-6 < now + openDelay ? [.wakeAt(now + openDelay)] : []
        }
        return []
    case .frame(let over, let now):
        let effects: [HelpEffect]
        switch over {
        case .away where { if case .suppressed = tip { return true }; return false }():
            effects = []
        case .forced(let at) where { if case .open(let target, _) = tip { return target == at }; return false }():
            effects = []
        case .forced(let at):
            effects = openNow(&tip, at: at, now: now)
        case .focused(let at) where tip.target == at:
            effects = []
        case .focused(let at):
            effects = openNow(&tip, at: at, now: now)
        case .covered(let at) where tip.target == at:
            effects = suppress(&tip)
        case .help(let at) where tip.target == at:
            if case .waiting(_, let since, let oldDelay, let start) = tip,
               movedPastHelpRest(start, point) || oldDelay.bitPattern != openDelay.bitPattern {
                let moved = movedPastHelpRest(start, point)
                let began = moved ? now : since
                tip = .waiting(target: at, since: began, open: openDelay, at: moved ? point : start)
                effects = now + 1e-6 < began + openDelay ? [.wakeAt(began + openDelay)] : []
            } else {
                effects = []
            }
        case .help(let at):
            effects = leave(&tip, at: at, now: now)
        case .away, .nothing, .covered:
            effects = leave(&tip, at: nil, now: now)
        }

        switch tip {
        case .warm(let until) where now > until:
            tip = .idle
        case .waiting(let target, let since, let delay, _) where now + 1e-6 >= since + delay:
            tip = .open(target: target, since: now)
        default:
            break
        }
        return effects
    }
}

@inline(__always)
internal func helpRectContains(_ rect: SIMD4<Float>, point: Vec2) -> Bool {
    point.x >= rect.x && point.x < rect.z && point.y >= rect.y && point.y < rect.w
}

@inline(__always)
internal func helpRectOverlaps(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
    a.x < b.z && b.x < a.z && a.y < b.w && b.y < a.w
}

/// Returns `a` minus `b` (both `[x0, y0, x1, y1]`) as up to four non-empty rectangles:
/// bands above and below `b`, then strips left and right of `b`.
internal func helpRectSubtract(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> [SIMD4<Float>] {
    guard helpRectOverlaps(a, b) else { return [a] }
    let y0 = max(b.y, a.y)
    let y1 = min(b.w, a.w)
    let candidates = [
        SIMD4<Float>(a.x, a.y, a.z, y0),
        SIMD4<Float>(a.x, y1, a.z, a.w),
        SIMD4<Float>(a.x, y0, max(b.x, a.x), y1),
        SIMD4<Float>(min(b.z, a.z), y0, a.z, y1),
    ]
    return candidates.filter { $0.z > $0.x && $0.w > $0.y }
}

private enum HelpTipCap {
    case text(ShapedText)
    case icon(SVGIcon, size: Float)
}

private struct HelpTipRow {
    var hasWords: Bool
    var shaped: ShapedText?
    var tw: Float
    var th: Float
    var ch: Float
    var caps: [(HelpTipCap, Float)]
    var keysW: Float
}

/// Measures, positions, and draws `tip` in `look`, returning `[x, y, w, h]` in window points.
internal func drawHelpTooltip<State>(
    _ tip: HelpDrawnTip,
    look: HelpLook,
    runtime: Runtime<State>,
    primitives: inout [Primitive],
    recordGlyphPage: (Int, UInt16) -> Void
) -> SIMD4<Float> {
    let viewport = runtime.viewport
    let pixelScale = runtime.pixelScale
    let srgbBlend = runtime.srgbBlend
    let textSystem = runtime.textSystem
    let e = tip.anchor
    let s = max(1.0, pixelScale)
    let keyLook = look.key
    let padX = look.paddingX
    let padY = look.paddingY
    let vw = viewport.x
    let vh = viewport.y
    let margin = look.margin
    let wrap = max(1.0, look.maxW ?? (vw - 2.0 * margin - 2.0 * padX))

    var rows: [HelpTipRow] = []
    var keyIndex = 0
    let rawRows = tip.text.split(separator: runeHelpRowSeparator, omittingEmptySubsequences: false)
    for rawRow in rawRows {
        let parts = rawRow.split(separator: runeHelpKeySeparator, omittingEmptySubsequences: false)
        let words = parts.first.map(String.init) ?? ""
        var caps: [(HelpTipCap, Float)] = []
        if parts.count > 1 {
            for part in parts.dropFirst() {
                let rawKey = String(part)
                let chip = tip.keycaps.indices.contains(keyIndex) ? tip.keycaps[keyIndex] : nil
                keyIndex += 1
                if let icon = chip?.icon ?? keyLook.iconResolver?.resolve(rawKey) {
                    let size = chip?.iconSize ?? keyLook.iconSize ?? min(keyLook.font.size, keyLook.height)
                    let side = size.isFinite ? max(0, size) : 0
                    caps.append((.icon(icon, size: side), max(keyLook.height, ceil(side))))
                    continue
                }
                let label = keyLook.upper ? rawKey.uppercased() : rawKey
                let shapedKey = textSystem.shape(
                    text: label,
                    spans: nil,
                    style: keyLook.font,
                    maxWidth: nil,
                    pixelScale: s,
                    emitGlyphs: runtime.snapshotRecorder == nil
                )
                let cw = max(keyLook.height, ceil(shapedKey.size.x) + 2.0 * keyLook.padX)
                caps.append((.text(shapedKey), cw))
            }
        }
        let keysW: Float
        if caps.isEmpty {
            keysW = 0.0
        } else {
            let capSum = caps.reduce(Float(0)) { $0 + $1.1 }
            let capGaps = keyLook.gap * Float(caps.count - 1)
            let lead = words.isEmpty ? 0.0 : keyLook.lead
            keysW = capSum + capGaps + lead
        }

        let hasWords = !words.isEmpty
        var shapedWords: ShapedText? = nil
        var tw: Float = 0.0
        var th: Float = 0.0
        if hasWords {
            let maxTextW = max(1.0, wrap - keysW)
            let shaped = textSystem.shape(
                text: words,
                spans: nil,
                style: look.font,
                maxWidth: maxTextW,
                pixelScale: s,
                emitGlyphs: runtime.snapshotRecorder == nil
            )
            shapedWords = shaped
            tw = ceil(shaped.size.x)
            th = ceil(shaped.size.y)
        }
        let ch = caps.isEmpty ? th : max(th, keyLook.height)
        rows.append(HelpTipRow(
            hasWords: hasWords,
            shaped: shapedWords,
            tw: tw,
            th: th,
            ch: ch,
            caps: caps,
            keysW: keysW
        ))
    }

    let rowGaps = look.rowGap * Float(max(0, rows.count - 1))
    let w = (rows.map { $0.tw + $0.keysW }.max() ?? 0.0) + 2.0 * padX
    let h = rows.reduce(Float(0)) { $0 + $1.ch } + rowGaps + 2.0 * padY
    let below = look.placementGapBelow + look.arrowSize
    let over = look.gapOver + look.arrowSize
    // Match the baseline of the surrounding line, including any extra
    // vertical centering that the first row's keycaps introduced.
    var drop: Float = 0
    if let strut = look.line, let first = rows.first, let words = first.shaped?.lineBaselinesPx.first {
        let strutLayout = textSystem.shape(text: " ", spans: nil, style: strut, maxWidth: nil,
                                           pixelScale: s, emitGlyphs: false)
        if let line = strutLayout.lineBaselinesPx.first {
            let base = padY * s + ((first.ch - first.th) * 0.5 * s).rounded() + words
            drop = max(0, (line - base) / s)
        }
    }

    var placed: Side
    var x: Float
    var y: Float
    switch tip.side {
    case .left, .right:
        let left = e.x - over - w
        let right = e.z + over
        let fitsLeft = left >= margin
        let fitsRight = right + w <= vw - margin
        let onLeft = (tip.side == .left) ? (fitsLeft || !fitsRight) : (fitsLeft && !fitsRight)
        x = onLeft ? left : right
        placed = onLeft ? .left : .right
        y = (e.y + e.w - h) * 0.5
    case .top, .bottom, nil:
        y = e.w + below + drop
        placed = .bottom
        if tip.side == .top {
            if e.y - over - h >= margin || y + h > vh - margin {
                y = e.y - over - h
                placed = .top
            }
        } else if y + h > vh - margin && e.y - below - h >= margin {
            y = e.y - below - h
            placed = .top
        }
        x = (e.x + e.z - w) * 0.5
    }

    x = min(max(vw - w - margin, margin), max(margin, x))
    y = min(max(vh - h - margin, margin), max(margin, y))

    let full = SIMD4<Float>((x * s).rounded(), (y * s).rounded(), (w * s).rounded(), (h * s).rounded())
    let k = tip.scale
    let alpha = tip.alpha
    let pivot: SIMD2<Float>
    if x >= e.z {
        let py = min(full.y + full.w, max(full.y, ((e.y + e.w) * 0.5 * s)))
        pivot = SIMD2<Float>(full.x, py)
    } else if x + w <= e.x {
        let py = min(full.y + full.w, max(full.y, ((e.y + e.w) * 0.5 * s)))
        pivot = SIMD2<Float>(full.x + full.z, py)
    } else {
        let px = min(full.x + full.z, max(full.x, ((e.x + e.z) * 0.5 * s)))
        let py = y >= e.w ? full.y : (full.y + full.w)
        pivot = SIMD2<Float>(px, py)
    }

    @inline(__always)
    func scalePoint(_ p: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(pivot.x + (p.x - pivot.x) * k, pivot.y + (p.y - pivot.y) * k)
    }

    @inline(__always)
    func scaleRect(_ r: SIMD4<Float>) -> SIMD4<Float> {
        let o = scalePoint(SIMD2<Float>(r.x, r.y))
        return SIMD4<Float>(o.x, o.y, r.z * k, r.w * k)
    }

    let fullClip = SIMD4<Float>(0, 0, vw * s, vh * s)
    let cardRectPx = scaleRect(full)
    let cardRadiiPx = SIMD4<Float>(repeating: look.radius * s * k)
    let effectiveAlpha = (look.fill.a * alpha).clamped(to: 0...1)
    if effectiveAlpha > 0.0005, cardRectPx.z > 0, cardRectPx.w > 0 {
        let box = MotionRect.fromXYWH(cardRectPx.x / s, cardRectPx.y / s, cardRectPx.z / s, cardRectPx.w / s)
        let radius = min(abs(look.radius * k), min(box.width, box.height) * 0.5)
        runtime.helpState.drawnOccluders.append(Occluder(
            box: box, radii: Array(repeating: radius, count: 4), alpha: effectiveAlpha, color: look.fill
        ))
    }

    if let recorder = runtime.snapshotRecorder {
        let shape = RoundedBox(rect: cardRectPx / s, radii: cardRadiiPx / s)
        if !look.shadowLayers.isEmpty { recorder.warn("shadow", nil) }
        recorder.fill(owner: nil, key: nil, role: "tooltip", shape: shape, color: look.fill.scaleAlpha(alpha))
        if let ring = look.ringSpec, ring.width > 0, ring.color.a * alpha > 0.0005 {
            recorder.append(.border(PaintBorder(elementIndex: nil, shape: shape, widths: SIMD4(repeating: ring.width),
                                                color: ring.color.scaleAlpha(alpha), dash: nil)))
        }
        if !tip.text.isEmpty { recorder.warn("tooltip", nil) }
        return SIMD4(x, y, w, h)
    }

    for sh in look.shadowLayers where !sh.inset && sh.color.a > 0.001 {
        let sc = sh.color.scaleAlpha(alpha).simd4(srgb: srgbBlend)
        primitives.append(.dropShadow(
            rect: cardRectPx,
            radii: cardRadiiPx,
            color: sc,
            blur: sh.blur * s,
            spread: sh.spread * s,
            offset: SIMD2<Float>(sh.x * s, sh.y * s),
            cutoutInner: look.fill.a < 0.999 && sh.blur == 0 && sh.spread > 0,
            clip: fullClip
        ))
    }

    let ringW = look.ringSpec.map { max(1.0, $0.width * s) } ?? 0.0
    let ringCol = (look.ringSpec?.color ?? .transparent).scaleAlpha(alpha).simd4(srgb: srgbBlend)
    let fillCol = look.fill.scaleAlpha(alpha).simd4(srgb: srgbBlend)
    primitives.append(.roundedRect(
        rect: cardRectPx,
        radii: cardRadiiPx,
        fill: fillCol,
        borderColor: ringCol,
        borderWidth: ringW,
        clip: fullClip
    ))

    if look.arrowSize > 0 {
        // Clamp the base to the straight section of the facing edge. The
        // shared card edge stays hard so the arrow has no translucent seam.
        let corner = min(look.radius * s, full.z * 0.5, full.w * 0.5)
        let vertical = placed == .top || placed == .bottom
        let lo = (vertical ? full.x : full.y) + corner
        let hi = (vertical ? full.x + full.z : full.y + full.w) - corner
        let half = min(look.arrowSize * s, (hi - lo) * 0.5)
        if half > 0 {
            let middle = (vertical ? e.x + e.z : e.y + e.w) * 0.5 * s
            let c = max(lo + half, min(middle, hi - half))
            let base: Float
            switch placed {
            case .left: base = full.x + full.z
            case .right: base = full.x
            case .top: base = full.y + full.w
            case .bottom: base = full.y
            }
            let apex = base + ((placed == .left || placed == .top) ? half : -half)
            func vertex(_ along: Float, _ outward: Float) -> SIMD2<Float> {
                scalePoint(vertical ? SIMD2(along, outward) : SIMD2(outward, along))
            }
            primitives.append(.triangle(v0: vertex(c - half, base), v1: vertex(c + half, base),
                                        v2: vertex(c, apex), aaMask: 6, color: fillCol, clip: fullClip))
        }
    }

    func emitShapedGlyphs(_ shaped: ShapedText, originPx: SIMD2<Float>, inkColor: Color) {
        let scaledOrigin = scalePoint(originPx)
        for g in shaped.glyphs {
            let gc = (g.color ?? inkColor).scaleAlpha(alpha).simd4(srgb: srgbBlend)
            let rect = SIMD4<Float>(scaledOrigin.x + g.rect.x * s * k, scaledOrigin.y + g.rect.y * s * k,
                                    g.rect.z * s * k, g.rect.w * s * k)
            let (primitive, page) = runtime.referenceTextPrimitive(g, rect: rect, ink: gc, clip: fullClip)
            if primitive.kind == .glyph { recordGlyphPage(primitives.count, page) }
            primitives.append(primitive)
        }
    }

    func emitKeyIcon(_ icon: SVGIcon, side: Float, inside cap: SIMD4<Float>) {
        let exact = side * s
        guard exact > 0.0001 && exact <= Float(GaneshIcon.maxIconPx) else { return }
        let origin = scalePoint(SIMD2(cap.x + ((cap.z - exact) * 0.5).rounded(),
                                      cap.y + ((cap.w - exact) * 0.5).rounded()))
        let ink = keyLook.ink.scaleAlpha(alpha).simd4(srgb: srgbBlend)
        if textSystem.iconKind(icon) == .color {
            let px = max(1, Int(exact.rounded()))
            guard let image = textSystem.colorIcon(icon, pixelSize: px, currentColor: keyLook.ink),
                  let mip = image.mips.first else { return }
            let atlas = RGBA8Atlas(width: Int(mip.width), height: Int(mip.height), texels: [UInt8](mip.rgba))
            let region = runtime.imagePacker.insert(atlas)
            let rect = SIMD4(origin.x, origin.y, exact * k, exact * k)
            primitives.append(.image(rect: rect, uv: region.edges, tint: SIMD4(1, 1, 1, ink.w),
                                     clip: fullClip, page: region.page))
        } else {
            let canvas = max(1, Int(ceil(exact - 1.0 / 64.0)))
            guard let glyph = textSystem.iconQuadSized(icon, pixelSize: canvas, drawnSize: exact) else { return }
            let drawn = Float(canvas) * k
            let rect = SIMD4(origin.x, origin.y, drawn, drawn)
            recordGlyphPage(primitives.count, glyph.atlasPage)
            primitives.append(.glyph(rect: rect, uv: glyph.uv, color: ink, clip: fullClip,
                                     nativeSize: k == 1, page: Int(glyph.atlasPage)))
        }
    }

    var topPx = full.y + padY * s
    let rtl = RuneLabels.shared.isRTL
    for row in rows {
        var atPx = full.x + padX * s
        let wordsAt = rtl ? full.x + full.z - (padX + row.tw) * s : atPx
        if row.hasWords, let shaped = row.shaped {
            let shift: Float = shaped.primaryIsRTL ? (max(1, wrap - row.keysW) - shaped.size.x) * s : 0
            let wordOrigin = SIMD2<Float>(wordsAt - shift, topPx + ((row.ch - row.th) * 0.5 * s).rounded())
            emitShapedGlyphs(shaped, originPx: wordOrigin, inkColor: look.ink)
            if !rtl { atPx += (row.tw + keyLook.lead) * s }
        }
        if rtl { atPx = wordsAt - row.keysW * s }
        let capFill = keyLook.fill.scaleAlpha(alpha).simd4(srgb: srgbBlend)
        let capRadii = SIMD4<Float>(repeating: keyLook.radius * s * k)
        for (cap, cw) in row.caps {
            let capPx = SIMD4<Float>(
                atPx.rounded(),
                (topPx + ((row.ch - keyLook.height) * 0.5 * s).rounded()).rounded(),
                (cw * s).rounded(),
                (keyLook.height * s).rounded()
            )
            primitives.append(.roundedRect(
                rect: scaleRect(capPx),
                radii: capRadii,
                fill: capFill,
                clip: fullClip
            ))
            switch cap {
            case .text(let shaped):
                let lw = shaped.size.x * s
                let lh = shaped.size.y * s
                let keyOrigin = SIMD2<Float>(
                    capPx.x + ((capPx.z - lw) * 0.5).rounded(),
                    capPx.y + ((capPx.w - lh) * 0.5).rounded()
                )
                emitShapedGlyphs(shaped, originPx: keyOrigin, inkColor: keyLook.ink)
            case .icon(let icon, let size):
                emitKeyIcon(icon, side: size, inside: capPx)
            }
            atPx += (cw + keyLook.gap) * s
        }
        topPx += (row.ch + look.rowGap) * s
    }

    return SIMD4<Float>(x, y, w, h)
}
