import Foundation
import RunePerf

#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - 1. Font Epoch & Family Slot Registry (rune::text::measure + families)

/// Cache epoch for the current font families. Ending a scoped override restores the enclosing epoch.
public func fontEpoch() -> UInt64 {
    if let lent = ThreadTextMeasurer.current.lent, FontFamiliesRegistry.threadOverride == nil {
        return lent.currentFontEpoch
    }
    return FontFamiliesRegistry.currentEpoch()
}

/// Temporarily overrides the font families used by this thread, including changes made inside the closure.
public func withFontFamilies(sans: String, mono: String, _ body: () throws -> Void) rethrows {
    try FontFamiliesRegistry.withFamilies(sans: sans, mono: mono, body)
}

/// Temporarily overrides the font bytes and families used by this thread (`rune_text::measure::with_fonts`, upstream #1793).
public func withFonts<R>(_ fonts: [Data], sans: String, mono: String, _ body: () throws -> R) rethrows -> R {
    try FontFamiliesRegistry.withFonts(fonts, sans: sans, mono: mono, body)
}

/// Normalizes an optional emoji family name: trims whitespace and turns empty strings into `nil` (`families::normalize_emoji_family`).
public func normalizeEmojiFamily(_ family: String?) -> String? {
    guard let trimmed = family?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

/// Registers runtime font bytes process-wide (`rune_text::add_font`, upstream #1930) and advances the font epoch.
@discardableResult
public func addFont(_ bytes: Data) -> Int {
    FontFamiliesRegistry.addFont(bytes)
}

public enum FontFamiliesRegistry {
    internal struct State {
        var sans: String
        var mono: String
        var emojiFamily: String? = nil
        var fonts: [Data] = []
        var aliases: FamilyAliases = FamilyAliases()
        var fontSet: SharedFontSet?
        var scripts: ScriptFallbackMap = [:]
        var familyFeatures: FamilyFeatureMap = [:]
        var familyFeatureStamp: UInt64 = 0
        var epoch: UInt64
        var scope: UInt64 = 0

        func matches(sans: String, mono: String) -> Bool {
            TextUTF8Key.equalBytes(self.sans, sans) && TextUTF8Key.equalBytes(self.mono, mono)
        }
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var defaults = State(sans: "", mono: "", emojiFamily: nil, fonts: [], epoch: 1, scope: 0)
        var nextEpoch: UInt64 = 1
        var nextScope: UInt64 = 1
        var settingsEpoch: UInt64 = 1

        func allocateEpoch() -> UInt64 {
            nextEpoch &+= 1
            return nextEpoch
        }

        func allocateScope() -> UInt64 {
            nextScope &+= 1
            return nextScope
        }
    }

    private static let storage = Storage()
    private static let overrideKey = "rune.fontFamilies.override"
    private static let threadFontsKey = "rune.fontFamilies.threadFonts"

    internal static var threadOverride: State? {
        get { RuneExecutionContext.locals[overrideKey] as? State }
        set {
            if let newValue {
                RuneExecutionContext.locals[overrideKey] = newValue
            } else {
                RuneExecutionContext.locals.removeObject(forKey: overrideKey)
            }
        }
    }

    internal static var threadFonts: State? {
        get { RuneExecutionContext.locals[threadFontsKey] as? State }
        set {
            if let newValue {
                RuneExecutionContext.locals[threadFontsKey] = newValue
            } else {
                RuneExecutionContext.locals.removeObject(forKey: threadFontsKey)
            }
        }
    }

    private static let windowKey = "rune.fontFamilies.windows"
    internal static var windowChoice: State? {
        RuneExecutionContext.locals[windowKey] as? State
    }

    internal static var settingsEpoch: UInt64 {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.settingsEpoch
    }

    /// Advance a local epoch while preserving scoped aliases and immutable
    /// file-set identity. No global registration or decoding is involved.
    internal static func advance(_ state: inout State) {
        state.epoch = storage.lock.withLock { storage.allocateEpoch() }
    }

    internal static func makeState(sans: String, mono: String, emojiFamily: String? = nil, fonts: [Data] = [], aliases: FamilyAliases? = nil, scope: UInt64 = 0) -> State {
        let fonts = fonts.compactMap { decodeIfWOFF2($0) }
        var resolvedAliases = aliases ?? FamilyAliases()
        if aliases == nil && !fonts.isEmpty {
            for blob in fonts {
                resolvedAliases.recordFontData(blob)
            }
        }
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return State(sans: sans, mono: mono, emojiFamily: normalizeEmojiFamily(emojiFamily), fonts: fonts, aliases: resolvedAliases, epoch: storage.allocateEpoch(), scope: scope)
    }

    internal static func chooseWindowFamilies(sans: String, mono: String) {
        if let choice = windowChoice, choice.matches(sans: sans, mono: mono) { return }
        let prevEmoji = windowChoice?.emojiFamily
        RuneExecutionContext.locals[windowKey] = makeState(sans: sans, mono: mono, emojiFamily: prevEmoji)
    }

    internal static func chooseWindowEmojiFamily(_ family: String?) {
        let normalized = normalizeEmojiFamily(family)
        let current = windowChoice ?? snapshot()
        if current.emojiFamily == normalized, windowChoice != nil { return }
        RuneExecutionContext.locals[windowKey] = makeState(sans: current.sans, mono: current.mono, emojiFamily: normalized)
    }

    internal static func snapshot() -> State {
        if let threadOverride { return threadOverride }
        if let threadFonts { return threadFonts }
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.defaults
    }

    /// Monotonic, non-colliding epoch for the active family/emoji/font scope (`measure::font_epoch`).
    ///
    /// Every global mutation (`setFamilies`, `setEmojiFamily`, `addFont`, `bumpEpoch`) and every
    /// thread-scoped override (`withFamilies`, `withFonts`) allocates a fresh strictly-increasing
    /// epoch from `storage.allocateEpoch()`, guaranteeing zero collisions across threads or scopes
    /// while staying equal to `TextSystem.currentFontEpoch`.
    public static func currentEpoch() -> UInt64 {
        snapshot().epoch
    }

    /// Invalidates font-dependent caches when process-wide settings or registered faces change.
    @discardableResult
    public static func bumpEpoch() -> UInt64 {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        storage.settingsEpoch = storage.allocateEpoch()
        storage.defaults.epoch = storage.settingsEpoch
        if var state = threadOverride {
            state.epoch = storage.allocateEpoch()
            threadOverride = state
            return state.epoch
        }
        if var state = threadFonts {
            state.epoch = storage.allocateEpoch()
            threadFonts = state
            return state.epoch
        }
        return storage.defaults.epoch
    }

    public static func currentFamilies() -> (sans: String, mono: String) {
        let state = snapshot()
        return (state.sans, state.mono)
    }

    public static func currentEmojiFamily() -> String? {
        snapshot().emojiFamily
    }

    /// Registers runtime font bytes process-wide (`rune_text::add_font`, upstream #1930) and returns total registered count.
    @discardableResult
    public static func addFont(_ bytes: Data) -> Int {
        _ = addFontChecked(bytes)
        return FullFaceRegistry.shared.count
    }

    /// Resolves a localized or alternate family name against scoped `withFonts` aliases first,
    /// then process-wide `FamilyAliasesRegistry` (canonical names always take precedence).
    public static func resolveFamilyName(_ name: String) -> String {
        let scoped = snapshot().aliases
        if !scoped.isEmpty {
            var merged = FamilyAliasesRegistry.snapshot()
            merged.merge(scoped)
            return merged.resolveName(name)
        }
        return FamilyAliasesRegistry.resolveName(name)
    }

    /// Resolves a list of candidate family names through active OpenType name-table aliases.
    public static func resolveFamilyCandidates(_ candidates: [String]) -> [String] {
        let scoped = snapshot().aliases
        if !scoped.isEmpty {
            var merged = FamilyAliasesRegistry.snapshot()
            merged.merge(scoped)
            return merged.resolveCandidates(candidates)
        }
        return FamilyAliasesRegistry.resolveCandidates(candidates)
    }

    public static func registeredRuntimeFonts() -> [Data] {
        FullFaceRegistry.shared.data
    }

    /// A public text system is also a source for free measurement calls.
    /// A thread that has selected its own faces keeps them, even while a
    /// different thread installs the process default for new callers.
    internal static func noteFonts(_ set: SharedFontSet?, sans: String, mono: String) -> State {
        let previous = threadOverride
        let local = previous ?? threadFonts
        let scripts = ScriptFontsRegistry.snapshot().map
        let features = FamilyFeaturesRegistry.chosen.map
        let next: State = storage.lock.withLock {
            func replace(_ old: State?, scope: UInt64) -> State {
                if let old, old.matches(sans: sans, mono: mono), old.emojiFamily == nil,
                   old.scripts == scripts, old.familyFeatures == features, old.fontSet === set { return old }
                return State(sans: sans, mono: mono, fonts: set?.bytes ?? [],
                             aliases: set?.aliases ?? FamilyAliases(), fontSet: set,
                             scripts: scripts, familyFeatures: features, familyFeatureStamp: familyFeaturesMapHash(features),
                             epoch: storage.allocateEpoch(), scope: scope)
            }
            if previous == nil { storage.defaults = replace(storage.defaults, scope: 0) }
            return replace(local, scope: local?.scope ?? storage.allocateScope())
        }
        if previous != nil { threadOverride = next } else { threadFonts = next }
        return next
    }

    /// Apply per-collection changes to the active guard or, outside a
    /// guard, to both the current thread and the process-wide defaults.
    private static func change(_ update: (inout State) -> Bool) -> Bool {
        let scoped = threadOverride
        var local = scoped ?? threadFonts
        let changed = storage.lock.withLock {
            func apply(_ state: inout State) -> Bool {
                guard update(&state) else { return false }
                state.epoch = storage.allocateEpoch()
                return true
            }
            var process = false
            if scoped == nil { process = apply(&storage.defaults) }
            if local != nil { return apply(&local!) }
            return process
        }
        if let local, changed {
            if scoped != nil { threadOverride = local } else { threadFonts = local }
        }
        return changed
    }

    @discardableResult
    public static func setFamilies(sans: String, mono: String) -> Bool {
        change { state in
            guard !state.matches(sans: sans, mono: mono) else { return false }
            state.sans = sans
            state.mono = mono
            return true
        }
    }

    @discardableResult
    public static func setEmojiFamily(_ family: String?) -> Bool {
        let normalized = normalizeEmojiFamily(family)
        return change { state in
            guard state.emojiFamily != normalized else { return false }
            state.emojiFamily = normalized
            return true
        }
    }

    internal static func noteFamilyFeatures(_ map: FamilyFeatureMap) {
        let stamp = familyFeaturesMapHash(map)
        _ = change { state in
            guard state.familyFeatures != map else { return false }
            state.familyFeatures = map
            state.familyFeatureStamp = stamp
            return true
        }
    }

    internal static func noteScriptFallbacks(_ scripts: ScriptFallbackMap) {
        _ = change { state in
            guard state.scripts != scripts else { return false }
            state.scripts = scripts
            return true
        }
    }

    public static func withFamilies(sans: String, mono: String, _ body: () throws -> Void) rethrows {
        // A family-only override changes names while keeping its enclosing
        // font collection, aliases, and emoji preference.
        var state = snapshot()
        state.sans = sans
        state.mono = mono
        try withOverride(state, body)
    }

    public static func withFonts<R>(_ fonts: [Data], sans: String, mono: String, _ body: () throws -> R) rethrows -> R {
        let set = fonts.isEmpty ? nil : CustomFontCache.shared.load(fonts)
        let state = State(sans: sans, mono: mono, fonts: set?.bytes ?? [],
                          aliases: set?.aliases ?? FamilyAliases(), fontSet: set, epoch: 0)
        return try withOverride(state, body)
    }

    private static func withOverride<R>(_ value: State, _ body: () throws -> R) rethrows -> R {
        let previous = threadOverride
        let previousWindowChoice = windowChoice
        let previousFeatures = FamilyFeaturesRegistry.chosen
        var state = value
        state.familyFeatures = previousFeatures.map
        state.familyFeatureStamp = familyFeaturesMapHash(state.familyFeatures)
        storage.lock.lock()
        state.epoch = storage.allocateEpoch()
        state.scope = storage.allocateScope()
        storage.lock.unlock()
        threadOverride = state
        RuneExecutionContext.locals.removeObject(forKey: windowKey)
        defer {
            threadOverride = previous
            FamilyFeaturesRegistry.restore(previousFeatures)
            if let previousWindowChoice {
                RuneExecutionContext.locals[windowKey] = previousWindowChoice
            } else {
                RuneExecutionContext.locals.removeObject(forKey: windowKey)
            }
        }
        return try body()
    }
}

// MARK: - 2. TextCase & Source-to-Displayed Byte Mapping (rune::text::case)

/// Text case transformation (`rune::TextCase`).
public enum TextCase: String, Sendable, Hashable, Codable {
    case uppercase
    case lowercase
}

// MARK: - 3. Rich Text Spans, Links, and TextHighlights (rune::text::span)

/// Stroke ring around a span, link, or highlight (`(Color, f32)`).
public struct TextRing: Sendable, Hashable {
    public var color: Color
    public var width: Float

    public init(color: Color, width: Float) {
        self.color = color
        self.width = max(0, width)
    }
}

/// Byte-range styled span (`rune::Span`).
public struct RichSpan: Sendable, Hashable {
    public var byteRange: Range<Int>
    public var color: Color?
    public var background: Color?
    public var ring: TextRing?
    public var pad: Float
    public var weight: Float?
    public var size: Float?
    public var italic: Bool?
    public var monospace: Bool?
    public var underline: Bool?
    public var strikethrough: Bool?
    public var overline: Bool?
    /// Underline colour (`Span::underline: Option<Color>`, upstream 89c85b2aa); `nil` draws the
    /// underline in the run's colour. Only drawn while `underline` is on.
    public var underlineColor: Color? = nil
    /// Font family override over this range (`El::span_family`, upstream `2bc25b066`; `.family(_:)`).
    public var fontFamily: SpanFamily? = nil
    /// OpenType features layered over this range (`El::span_features`; `.feature(_:_:)`).
    public var fontFeatures: [FontFeature] = []

    public init(_ byteRange: Range<Int>) {
        self.byteRange = max(0, byteRange.lowerBound)..<max(max(0, byteRange.lowerBound), byteRange.upperBound)
        self.color = nil
        self.background = nil
        self.ring = nil
        self.pad = 0
        self.weight = nil
        self.size = nil
        self.italic = nil
        self.monospace = nil
        self.underline = nil
        self.strikethrough = nil
        self.overline = nil
    }

    public func color(_ c: Color) -> Self { var s = self; s.color = c; return s }
    public func bg(_ c: Color) -> Self { var s = self; s.background = c; return s }
    public func ring(_ c: Color, width: Float = 1.0) -> Self { var s = self; s.ring = TextRing(color: c, width: width); return s }
    public func pad(_ p: Float) -> Self { var s = self; s.pad = max(0, p); return s }
    public func weight(_ w: Float) -> Self { var s = self; s.weight = w; return s }
    public func size(_ pts: Float) -> Self { var s = self; s.size = max(1, pts); return s }
    public func bold() -> Self { weight(700) }
    public func italic(_ on: Bool = true) -> Self { var s = self; s.italic = on; return s }
    public func mono(_ on: Bool = true) -> Self { var s = self; s.monospace = on; return s }
    public func underline(_ on: Bool = true) -> Self { var s = self; s.underline = on; return s }
    /// Underlines the range in `color` (`Span::underline(Some(color))`).
    public func underline(color: Color) -> Self { var s = self; s.underline = true; s.underlineColor = color; return s }
    public func strikethrough(_ on: Bool = true) -> Self { var s = self; s.strikethrough = on; return s }
    public func overline(_ on: Bool = true) -> Self { var s = self; s.overline = on; return s }
}

internal func spansAlreadyFlat(_ spans: [RichSpan]) -> Bool {
    var end = 0
    for span in spans {
        guard !span.byteRange.isEmpty, span.byteRange.lowerBound >= end else { return false }
        end = span.byteRange.upperBound
    }
    return true
}

extension RichSpan {
    /// Later authored declarations override only the attributes they actually set.
    fileprivate mutating func overlay(_ span: RichSpan) {
        if let value = span.color { color = value }
        if let value = span.background { background = value; pad = span.pad }
        if let value = span.ring { ring = value }
        if let value = span.weight { weight = value }
        if let value = span.size { size = value }
        if let value = span.italic { italic = value }
        if let value = span.monospace { monospace = value }
        if let value = span.underline { underline = value }
        if let value = span.strikethrough { strikethrough = value }
        if let value = span.overline { overline = value }
        if let value = span.underlineColor { underlineColor = value }
        if let value = span.fontFamily { fontFamily = value }
        for feature in span.fontFeatures { SpanStyle.pushFeature(&fontFeatures, feature) }
    }
}

/// Flattens overlapping byte ranges in input order. The common sorted, disjoint case shares
/// its array. Otherwise sweep the boundaries with only the currently active declarations.
public func flattenSpans(_ spans: [RichSpan]) -> [RichSpan] {
    if spansAlreadyFlat(spans) { return spans }
    var order: [Int] = []
    var cuts: [Int] = []
    for (i, span) in spans.enumerated() where !span.byteRange.isEmpty {
        order.append(i)
        cuts.append(span.byteRange.lowerBound)
        cuts.append(span.byteRange.upperBound)
    }
    guard let start = cuts.min() else { return [] }
    cuts.sort()
    order.sort {
        let a = spans[$0].byteRange.lowerBound
        let b = spans[$1].byteRange.lowerBound
        return a != b ? a < b : $0 < $1
    }
    var active: [Int] = []
    var result: [RichSpan] = []
    var next = 0
    var lower = start
    for upper in cuts where lower < upper {
        active.removeAll { spans[$0].byteRange.upperBound <= lower }
        while next < order.count, spans[order[next]].byteRange.lowerBound <= lower {
            let index = order[next]
            active.insert(index, at: active.firstIndex(where: { $0 > index }) ?? active.count)
            next += 1
        }
        if !active.isEmpty {
            var span = RichSpan(lower..<upper)
            for index in active { span.overlay(spans[index]) }
            if let previous = result.last, previous.byteRange.upperBound == lower {
                var comparable = previous
                comparable.byteRange = span.byteRange
                if comparable == span {
                    result[result.count - 1].byteRange = previous.byteRange.lowerBound..<upper
                    lower = upper
                    continue
                }
            }
            result.append(span)
        }
        lower = upper
    }
    return result
}

/// Converts authored byte-ranged styles to contiguous text chunks. Each UTF-8 bound
/// snaps down to a scalar boundary, including boundaries inside a single grapheme cluster.
public enum RichSpanFlattener {
    public static func flatten(_ spans: [RichSpan], in text: String, base: TextStyle) -> [TextSpan] {
        flattenSorted(flattenSpans(spans), in: text, base: base)
    }

    public static func flatten(_ spans: CertifiedSpans, in text: String, base: TextStyle) -> [TextSpan] {
        flattenSorted(spans.isSortedDisjoint ? spans.asSlice : flattenSpans(spans.asSlice), in: text, base: base)
    }

    internal static func flattenSorted(_ spans: [RichSpan], in text: String, base: TextStyle) -> [TextSpan] {
        guard !text.isEmpty else { return [] }
        if spans.isEmpty { return [TextSpan(text)] }
        let bytes = text.utf8
        let len = bytes.count
        func snap(_ byte: Int) -> Int {
            var i = max(0, min(len, byte))
            while i > 0 && i < len && bytes[bytes.index(bytes.startIndex, offsetBy: i)] & 0xC0 == 0x80 {
                i -= 1
            }
            return i
        }

        var result: [TextSpan] = []
        result.reserveCapacity(spans.count)
        var cursor = 0
        func append(until end: Int, _ style: RichSpan? = nil) {
            guard cursor < end else { return }
            let from = bytes.index(bytes.startIndex, offsetBy: cursor)
            let to = bytes.index(bytes.startIndex, offsetBy: end)
            let chunk = String(decoding: bytes[from..<to], as: UTF8.self)
            cursor = end
            var span = TextSpan(
                chunk,
                color: style?.color,
                background: style?.background,
                weight: style?.weight,
                italic: style?.italic ?? base.italic,
                monospace: style?.monospace ?? (base.family == .monospace),
                underline: style?.underline ?? false,
                strikethrough: style?.strikethrough ?? false,
                overline: style?.overline ?? false,
                size: style?.size,
                pad: style?.background != nil ? (style?.pad ?? 0) : 0
            )
            span.underlineColor = span.underline ? style?.underlineColor : nil
            span.fontFamily = style?.fontFamily
            span.fontFeatures = style?.fontFeatures ?? []

            if var previous = result.last {
                previous.text = chunk
                if previous == span {
                    result[result.count - 1].text.append(chunk)
                    return
                }
            }
            result.append(span)
        }

        for span in spans {
            let a = snap(span.byteRange.lowerBound)
            let b = snap(span.byteRange.upperBound)
            if a < b {
                append(until: a)
                append(until: b, span)
            }
            if cursor == len { break }
        }
        append(until: len)
        return result
    }
}

/// Visual overrides for a `TextLink` in hover, pressed, or keyboard-focused states (`rune::LinkPaint`).
public struct LinkPaint: Sendable, Hashable {
    public var color: Color?
    public var background: Color?
    public var ring: TextRing?
    public var underline: Bool? {
        didSet { if underline != true { underlineColor = nil } }
    }
    /// Ink for the line alone. An untinted underline follows the active glyph colour.
    public private(set) var underlineColor: Color?

    public init(
        color: Color? = nil,
        background: Color? = nil,
        ring: TextRing? = nil,
        underline: Bool? = nil
    ) {
        self.color = color
        self.background = background
        self.ring = ring.flatMap { $0.width > 0 && $0.width.isFinite ? $0 : nil }
        self.underline = underline
        self.underlineColor = nil
    }

    public func color(_ c: Color) -> Self { var p = self; p.color = c; return p }
    public func bg(_ c: Color) -> Self { var p = self; p.background = c; return p }
    public func ring(_ c: Color, width: Float = 1.0) -> Self {
        var p = self
        p.ring = width > 0 && width.isFinite ? TextRing(color: c, width: width) : nil
        return p
    }

    public func underline(_ on: Bool = true) -> Self {
        var p = self
        p.underline = on
        p.underlineColor = nil
        return p
    }

    public func underline(_ color: Color) -> Self {
        var p = self
        p.underline = true
        p.underlineColor = color
        return p
    }

    /// Whether no hover, pressed, or focused visual overrides are configured.
    public var isEmpty: Bool {
        color == nil && background == nil && ring == nil && underline == nil
    }
}

/// Interactive byte-range link inside rich text (`rune::Link`).
public struct TextLink: Sendable, Hashable {
    public var byteRange: Range<Int>
    public var id: String
    /// Real address behind this link when `id` is an internal key (`Link::href`, upstream #2339).
    public var href: String?
    public var role: ElementRole
    public var label: String?
    public var hover: LinkPaint
    public var pressed: LinkPaint?
    public var focused: LinkPaint?
    public var help: String?

    public init(
        _ byteRange: Range<Int>,
        id: String,
        href: String? = nil,
        role: ElementRole = .link,
        label: String? = nil,
        hover: LinkPaint = LinkPaint(),
        pressed: LinkPaint? = nil,
        focused: LinkPaint? = nil,
        help: String? = nil
    ) {
        self.byteRange = max(0, byteRange.lowerBound)..<max(max(0, byteRange.lowerBound), byteRange.upperBound)
        self.id = id
        self.href = href.flatMap { $0.isEmpty ? nil : $0 }
        self.role = role
        self.label = label
        self.hover = hover
        self.pressed = pressed
        self.focused = focused
        self.help = help.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Sets the real URL behind this link (`Link::href`); empty clears it.
    public func href(_ url: String) -> Self {
        var l = self
        l.href = url.isEmpty ? nil : url
        return l
    }

    /// Resolves the link's external URL (`resolved_link_href`, upstream #2339/#2780):
    /// uses explicit `href` if set, otherwise `id` when `id` carries a real URL scheme.
    public var resolvedHref: String? {
        if let href, !href.isEmpty { return href }
        let lower = id.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
            return id
        }
        return nil
    }

    public func role(_ role: ElementRole) -> Self { var l = self; l.role = role; return l }
    public func label(_ label: String) -> Self { var l = self; l.label = label; return l }
    public func hover(_ paint: LinkPaint) -> Self { var l = self; l.hover = paint; return l }
    public func pressed(_ paint: LinkPaint) -> Self { var l = self; l.pressed = paint; return l }
    public func focused(_ paint: LinkPaint) -> Self { var l = self; l.focused = paint; return l }
    public func help(_ text: String) -> Self {
        var l = self
        l.help = text.isEmpty ? nil : text
        return l
    }

    /// Computes effective interactive `LinkPaint` priority (`pressed > hover > focused ?? hover`, `links.rs:187-197`).
    public func effectivePaint(hovered: Bool, pressed: Bool, focused: Bool) -> LinkPaint {
        if pressed {
            return self.pressed ?? self.hover
        }
        if hovered {
            return self.hover
        }
        if focused {
            return self.focused ?? self.hover
        }
        return LinkPaint()
    }
}

/// Paint-only background highlight over UTF-8 byte ranges (`rune::TextHighlight`).
public struct TextHighlight: Sendable, Hashable {
    /// Direct edits replace the model range. Internal projections retain
    /// the model range separately for geometry callbacks.
    public var byteRange: Range<Int> {
        didSet { authoredRange = byteRange }
    }
    /// Original model coordinates survive isolation, case conversion and display transforms.
    public internal(set) var authoredRange: Range<Int>
    public internal(set) var caretWidth: Float = 0
    public internal(set) var caretInset: Float = 0
    public internal(set) var caretUpstream: Bool = false
    public var bg: Color
    public var fg: Color?
    public var ring: TextRing?
    public var pad: Float
    /// Corner radius in points (`TextHighlight::radius`, default 4.0, upstream #1319).
    public var radius: Float
    /// Vertical padding in points above ascent and below descent (`TextHighlight::vpad`, default 1.0, upstream #1319).
    public var vpad: Float
    public var key: String?

    public init(
        _ byteRange: Range<Int>,
        bg: Color,
        fg: Color? = nil,
        ring: TextRing? = nil,
        pad: Float = 0,
        radius: Float = 4.0,
        vpad: Float = 1.0,
        key: String? = nil
    ) {
        self.byteRange = max(0, byteRange.lowerBound)..<max(max(0, byteRange.lowerBound), byteRange.upperBound)
        self.authoredRange = self.byteRange
        self.bg = bg
        self.fg = fg
        self.ring = ring
        self.pad = max(0, pad)
        self.radius = radius.isFinite ? max(0, radius) : 4.0
        self.vpad = vpad.isFinite ? max(0, vpad) : 1.0
        self.key = key
    }

    public func color(_ c: Color) -> Self {
        var h = self
        h.fg = c
        return h
    }

    public func fg(_ c: Color?) -> Self {
        var h = self
        h.fg = c
        return h
    }

    public func ring(_ color: Color, width: Float = 1.0) -> Self {
        var h = self
        h.ring = TextRing(color: color, width: width)
        return h
    }

    public func pad(_ p: Float) -> Self {
        var h = self
        h.pad = max(0, p)
        return h
    }

    /// Sets corner radius in points (`TextHighlight::radius`, upstream #1319).
    public func radius(_ r: Float) -> Self {
        var h = self
        h.radius = r.isFinite ? max(0, r) : h.radius
        return h
    }

    /// Sets vertical padding in points above ascent and below descent (`TextHighlight::vpad`, upstream #1319).
    public func vpad(_ p: Float) -> Self {
        var h = self
        h.vpad = p.isFinite ? max(0, p) : h.vpad
        return h
    }

    public func key(_ k: String) -> Self {
        var h = self
        h.key = k
        return h
    }
}

/// Computed highlight quad (merging contiguous same-line boxes per `decorations.rs:239-250`).
public struct HighlightQuad: Sendable, Equatable {
    public var rect: SIMD4<Float>
    public var bg: Color
    public var ring: TextRing?
    public var cornerRadius: Float
}

public enum TextHighlightPainter {
    /// Clip each mark to the bytes of its paragraph. Its quads are returned in device
    /// pixels at the field's drawn origin, including its transform and raster scale.
    internal static func fieldQuads(
        marks: [TextHighlight], box: TextLayoutBox, system: TextSystem,
        origin: Vec2, transform: Vec2, pixelScale: Float
    ) -> [HighlightQuad] {
        guard !marks.isEmpty else { return [] }
        let scale = box.pixelScale
        var result: [HighlightQuad] = []
        func project(_ start: Int, at y: Float) {
            for i in start..<result.count {
                var q = result[i]
                q.rect.x = (origin.x + transform.x * q.rect.x / scale) * pixelScale
                q.rect.y = (origin.y + transform.y * (q.rect.y + y) / scale) * pixelScale
                q.rect.z *= transform.x * pixelScale / scale
                q.rect.w *= transform.y * pixelScale / scale
                q.cornerRadius *= transform.x * pixelScale / scale
                q.ring?.width *= transform.x * pixelScale / scale
                result[i] = q
            }
        }
        if let paragraphs = box.paragraphs {
            let rows = paragraphs.paragraphs
            var batches: [Int: HighlightBatch] = [:]
            var breakWidth: Float?
            for mark in marks where !mark.byteRange.isEmpty {
                let range = mark.byteRange
                let first = partitionPoint(rows) { $0.end < range.lowerBound }
                for i in first..<rows.count {
                    let p = rows[i]
                    if p.start >= range.upperBound { break }
                    guard p.shaped else { continue }
                    let end = paragraphTextEnd(paragraphs.content, p.start, p.end)
                    let newline = i + 1 < rows.count && range.contains(end)
                    let bytes = range.clamped(to: p.start..<end)
                    guard !bytes.isEmpty || newline else { continue }
                    if batches[i] == nil {
                        batches[i] = HighlightBatch(shaped: p.layout.shaped, system: system, scale: scale)
                    }
                    var trailing: HighlightBatch.ParagraphBreak?
                    if newline {
                        if breakWidth == nil { breakWidth = paragraphs.newlineWidthPt }
                        trailing = batches[i]?.newline(in: paragraphs, at: i, width: breakWidth!)
                    }
                    var local = mark
                    local.byteRange = (bytes.lowerBound - p.start)..<(bytes.upperBound - p.start)
                    let start = result.count
                    batches[i]?.append(local, length: end - p.start, origin: .zero, newline: trailing, into: &result)
                    project(start, at: p.y)
                }
            }
        } else {
            result = quads(highlights: marks, in: box.authText, shaped: box.shaped, textSystem: system, pixelScale: scale)
            project(0, at: 0)
        }
        return result
    }

    public static func quads(
        highlights: [TextHighlight],
        in text: String,
        shaped: ShapedText,
        textSystem: TextSystem,
        pixelScale: Float,
        origin: Vec2 = .zero
    ) -> [HighlightQuad] {
        guard !highlights.isEmpty, !text.isEmpty else { return [] }
        let len = text.utf8.count
        var out: [HighlightQuad] = []

        var batch = HighlightBatch(shaped: shaped, system: textSystem, scale: pixelScale)
        for h in highlights { batch.append(h, length: len, origin: origin, into: &out) }
        return out
    }
}

// MARK: - 4. Full SVG XML Parser & Multi-Color SVG Icon Rasterizer (rune::text::icon + color_icon)

/// Parses SVG `<g>`, `<path>`, `<rect>`, `<circle>`, `<ellipse>`, `<line>`, `<polyline>`, `<polygon>`,
/// transforms, opacity groups, `currentColor`, hex/rgb colors, and `<linearGradient>` definitions.
public enum SVGIconRenderer {
    public struct PaintStop: Sendable, Equatable {
        public var offset: Float
        public var color: Color
        public var usesCurrentColor = false

        func resolvedColor(_ currentColor: Color) -> Color {
            usesCurrentColor ? currentColor.alpha(currentColor.a * color.a) : color
        }
    }

    public struct LinearGradient: Sendable, Equatable {
        public var id: String
        public var x1: Float
        public var y1: Float
        public var x2: Float
        public var y2: Float
        public var stops: [PaintStop]
        public var usesUserSpace = false
        public var transform: [Float] = [1, 0, 0, 1, 0, 0]
        var radial: SVGGradientSampler.Radial?
        var spread: SVGGradientSampler.Spread = .pad
    }

    public enum FillStyle: Sendable, Equatable {
        case none
        case solid(Color)
        case currentColor
        case gradient(String)
    }

    public struct DrawCommand: Sendable, Equatable {
        public var pathData: String
        public var fill: FillStyle
        public var fillOpacity: Float
        public var evenOdd: Bool
        public var stroke: FillStyle?
        public var strokeWidth: Float
        public var strokeOpacity: Float
        public var lineCap: String
        public var lineJoin: String
        public var opacity: Float
        public var transform: [Float] // [a, b, c, d, tx, ty]
        var dash: SVGStrokeDash.Spec?
        var miterLimit: Float = 4
        var crispEdges = false
    }

    public struct ParsedBody: Sendable, Equatable {
        public var commands: [DrawCommand]
        public var gradients: [String: LinearGradient]
    }

    /// Parses raw SVG body XML into flattened `DrawCommand` list + `LinearGradient` table.
    public static func parseBody(_ body: String) -> ParsedBody {
        parseBody(body, defaultFill: "currentColor")
    }

    static func parseBody(_ body: String, defaultFill: String) -> ParsedBody {
        var gradients: [String: LinearGradient] = [:]
        var activeGradient: LinearGradient? = nil

        struct Scope {
            var tag: String
            var transform: [Float]
            var paints: Bool
            var opacity: Float
            var inheritedAttrs: [String: String]
        }

        let identity: [Float] = [1, 0, 0, 1, 0, 0]
        var scopes = [Scope(tag: "", transform: identity, paints: true, opacity: 1, inheritedAttrs: ["fill": defaultFill])]
        var commands: [DrawCommand] = []

        let inheritedKeys = Set([
            "color", "fill", "stroke", "stroke-width", "stroke-linecap",
            "stroke-linejoin", "fill-rule", "fill-opacity", "stroke-opacity"
        ])

        for rawChunk in body.split(separator: ">") {
            let raw = rawChunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, !raw.hasPrefix("<!"), !raw.hasPrefix("<?") else { continue }

            if raw.hasPrefix("</") {
                let endTag = raw.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if endTag == "lineargradient", let grad = activeGradient {
                    gradients[grad.id] = grad
                    activeGradient = nil
                }
                if scopes.count > 1 && scopes.last?.tag == endTag {
                    scopes.removeLast()
                }
                continue
            }

            let isSelfClosing = raw.hasSuffix("/")
            let bodyTag = raw.dropFirst(raw.hasPrefix("<") ? 1 : 0)
            let tag = bodyTag.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map { String($0).lowercased() } ?? ""
            let attrs = attributes(in: raw)
            let parent = scopes.last!
            let ownTransform = attrs["transform"].map(parseTransform) ?? identity
            let composedTransform = multiply(ownTransform, parent.transform)
            let nonRendering = ["defs", "clippath", "mask", "symbol", "lineargradient"].contains(tag)
            let paints = parent.paints && attrs["display"] != "none" && !nonRendering
            let combinedOpacity = parent.opacity * opacity(attrs["opacity"])

            var mergedAttrs = parent.inheritedAttrs
            for (key, value) in attrs where inheritedKeys.contains(key) && value != "inherit" {
                if key != "color" || value.lowercased() != "currentcolor" { mergedAttrs[key] = value }
            }
            let inheritedColor = mergedAttrs["color"].flatMap(parseColor)
            if !isSelfClosing && (nonRendering || tag == "g" || tag == "a" || tag == "svg") {
                scopes.append(Scope(tag: tag, transform: composedTransform, paints: paints,
                                    opacity: combinedOpacity, inheritedAttrs: mergedAttrs))
            }

            if tag == "lineargradient" {
                let id = attrs["id"] ?? ""
                let x1 = parseLengthOrPercent(attrs["x1"], defaultValue: 0)
                let y1 = parseLengthOrPercent(attrs["y1"], defaultValue: 0)
                let x2 = parseLengthOrPercent(attrs["x2"], defaultValue: 1)
                let y2 = parseLengthOrPercent(attrs["y2"], defaultValue: 0)
                let grad = LinearGradient(id: id, x1: x1, y1: y1, x2: x2, y2: y2, stops: [],
                                          usesUserSpace: attrs["gradientUnits"] == "userSpaceOnUse",
                                          transform: attrs["gradientTransform"].map(parseTransform) ?? identity)
                if isSelfClosing {
                    gradients[id] = grad
                } else {
                    activeGradient = grad
                }
                continue
            }

            if tag == "stop", activeGradient != nil {
                let off = parseLengthOrPercent(attrs["offset"], defaultValue: 0)
                let offset = max(activeGradient?.stops.last?.offset ?? 0, min(1, off))
                let value = attrs["stop-color"] ?? "black"
                let isCurrent = value.lowercased() == "currentcolor"
                let color = (isCurrent ? inheritedColor : parseColor(value)) ?? .black
                activeGradient?.stops.append(PaintStop(offset: offset, color: color.alpha(color.a * opacity(attrs["stop-opacity"])),
                                                       usesCurrentColor: isCurrent && inheritedColor == nil))
                continue
            }

            guard paints, let d = elementPathData(tag: tag, attributes: attrs) else {
                continue
            }

            let fillStyle = parseFillStyle(mergedAttrs["fill"] ?? defaultFill, currentColor: inheritedColor)
            let fillOpacity = opacity(mergedAttrs["fill-opacity"])
            let evenOdd = (mergedAttrs["fill-rule"] == "evenodd")

            let strokeAttr = mergedAttrs["stroke"]
            let strokeStyle = strokeAttr.flatMap { value -> FillStyle? in
                value == "none" ? nil : parseFillStyle(value, currentColor: inheritedColor)
            }
            let strokeWidth = Float((mergedAttrs["stroke-width"] ?? "").replacingOccurrences(of: "px", with: "")) ?? 1.0
            let strokeOpacity = opacity(mergedAttrs["stroke-opacity"])
            let lineCap = mergedAttrs["stroke-linecap"] ?? "butt"
            let lineJoin = mergedAttrs["stroke-linejoin"] ?? "miter"

            commands.append(DrawCommand(
                pathData: d,
                fill: fillStyle,
                fillOpacity: fillOpacity,
                evenOdd: evenOdd,
                stroke: strokeStyle,
                strokeWidth: max(0, strokeWidth),
                strokeOpacity: strokeOpacity,
                lineCap: lineCap,
                lineJoin: lineJoin,
                opacity: combinedOpacity,
                transform: composedTransform
            ))
        }

        return ParsedBody(commands: commands, gradients: gradients)
    }

    public static func extractPathStrings(fromBody body: String) -> [String] {
        parseBody(body).commands.map(\.pathData)
    }

    #if canImport(CoreGraphics)
    /// Renders monochrome SVG XML into the given CoreGraphics alpha context (`GlyphAtlas`).
    public static func drawMonochromeBody(_ body: String, in ctx: CGContext) {
        let parsed = parseBody(body)
        for cmd in parsed.commands {
            ctx.saveGState()
            let t = cmd.transform
            ctx.concatenate(CGAffineTransform(
                a: CGFloat(t[0]), b: CGFloat(t[1]),
                c: CGFloat(t[2]), d: CGFloat(t[3]),
                tx: CGFloat(t[4]), ty: CGFloat(t[5])
            ))
            let cgPath = GlyphAtlas.parseSVGPath(cmd.pathData)
            if cmd.fill != .none {
                ctx.addPath(cgPath)
                ctx.setFillColor(gray: 1.0, alpha: CGFloat(cmd.fillOpacity * cmd.opacity))
                ctx.fillPath(using: cmd.evenOdd ? .evenOdd : .winding)
            }
            if cmd.stroke != nil, cmd.strokeWidth > 0 {
                ctx.addPath(cgPath)
                ctx.setStrokeColor(gray: 1.0, alpha: CGFloat(cmd.strokeOpacity * cmd.opacity))
                ctx.setLineWidth(CGFloat(cmd.strokeWidth))
                ctx.setLineCap(cgLineCap(cmd.lineCap))
                ctx.setLineJoin(cgLineJoin(cmd.lineJoin))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    private static func cgLineCap(_ name: String) -> CGLineCap {
        switch name.lowercased() {
        case "round": return .round
        case "square": return .square
        default: return .butt
        }
    }

    private static func cgLineJoin(_ name: String) -> CGLineJoin {
        switch name.lowercased() {
        case "round": return .round
        case "bevel": return .bevel
        default: return .miter
        }
    }
    #endif

    // MARK: - XML Attribute & Path Extraction Helpers

    static func attribute(in element: String, named key: String) -> String? {
        attributes(in: element)[key]
    }

    private static func attributes(in element: String) -> [String: String] {
        var attributes: [String: String] = [:]
        var tail = element.drop(while: { !$0.isWhitespace })
        while !tail.isEmpty {
            tail = tail.drop(while: \.isWhitespace)
            let name = tail.prefix { !$0.isWhitespace && $0 != "=" && $0 != "/" && $0 != ">" }
            guard !name.isEmpty else { break }
            tail = tail[name.endIndex...].drop(while: \.isWhitespace)
            guard tail.first == "=" else { break }
            tail = tail.dropFirst().drop(while: \.isWhitespace)
            guard let quote = tail.first, quote == "\"" || quote == "'" else { break }
            tail = tail.dropFirst()
            guard let end = tail.firstIndex(of: quote) else { break }
            attributes[String(name)] = String(tail[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            tail = tail[tail.index(after: end)...]
        }
        return attributes
    }

    internal static func elementPathData(tag: String, attributes: [String: String]) -> String? {
        func num(_ name: String) -> Float {
            guard let raw = attributes[name], let value = Float(raw.replacingOccurrences(of: "px", with: "")),
                  value.isFinite else { return 0 }
            return value
        }
        switch tag {
        case "path":
            return attributes["d"]
        case "rect":
            let (x, y, w, h) = (num("x"), num("y"), num("width"), num("height"))
            guard w > 0, h > 0 else { return nil }
            let r = min(num("rx"), min(w * 0.5, h * 0.5))
            if r <= 0 {
                return "M\(x) \(y)h\(w)v\(h)h\(-w)Z"
            }
            return "M\(x + r) \(y)h\(w - 2 * r)a\(r) \(r) 0 0 1 \(r) \(r)v\(h - 2 * r)a\(r) \(r) 0 0 1 \(-r) \(r)h\(-(w - 2 * r))a\(r) \(r) 0 0 1 \(-r) \(-r)v\(-(h - 2 * r))a\(r) \(r) 0 0 1 \(r) \(-r)Z"
        case "circle":
            let (cx, cy, r) = (num("cx"), num("cy"), num("r"))
            guard r > 0 else { return nil }
            return "M\(cx - r) \(cy)a\(r) \(r) 0 1 0 \(2 * r) 0a\(r) \(r) 0 1 0 \(-2 * r) 0Z"
        case "ellipse":
            let (cx, cy, rx, ry) = (num("cx"), num("cy"), num("rx"), num("ry"))
            guard rx > 0, ry > 0 else { return nil }
            return "M\(cx - rx) \(cy)a\(rx) \(ry) 0 1 0 \(2 * rx) 0a\(rx) \(ry) 0 1 0 \(-2 * rx) 0Z"
        case "line":
            return "M\(num("x1")) \(num("y1"))L\(num("x2")) \(num("y2"))"
        case "polyline", "polygon":
            guard let ptsRaw = attributes["points"] else { return nil }
            let nums = parseNumbers(ptsRaw)
            guard nums.count >= 2 else { return nil }
            var out = ""
            var i = 0
            while i + 1 < nums.count {
                out += (i == 0 ? "M" : "L") + "\(nums[i]) \(nums[i + 1])"
                i += 2
            }
            if tag == "polygon" { out.append("Z") }
            return out
        default:
            return nil
        }
    }

    static func parseNumbers(_ raw: String) -> [Float] {
        GaneshIcon.numbers(raw, finiteOnly: true)
    }

    private static func parseLengthOrPercent(_ raw: String?, defaultValue: Float) -> Float {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultValue
        }
        let percent = raw.hasSuffix("%")
        let number = raw.dropLast(percent ? 1 : (raw.hasSuffix("px") ? 2 : 0))
        guard let value = Float(number), value.isFinite else { return defaultValue }
        return percent ? value / 100 : value
    }

    private static func opacity(_ value: String?) -> Float {
        min(1, max(0, parseLengthOrPercent(value, defaultValue: 1)))
    }

    static func parseFillStyle(_ value: String, currentColor: Color? = nil) -> FillStyle {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "none" { return .none }
        if trimmed.lowercased() == "currentcolor" { return currentColor.map(FillStyle.solid) ?? .currentColor }
        if trimmed.hasPrefix("url(#"), trimmed.hasSuffix(")") {
            let id = String(trimmed.dropFirst(5).dropLast())
            return .gradient(id)
        }
        if let col = parseColor(trimmed) {
            return .solid(col)
        }
        return currentColor.map(FillStyle.solid) ?? .currentColor
    }

    static func parseColor(_ raw: String) -> Color? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("#") {
            return Color.hex(s)
        }
        if s.hasPrefix("rgb(") && s.hasSuffix(")") {
            let nums = parseNumbers(String(s.dropFirst(4).dropLast()))
            guard nums.count >= 3 else { return nil }
            return .srgb(nums[0] / 255.0, nums[1] / 255.0, nums[2] / 255.0)
        }
        if s.hasPrefix("rgba(") && s.hasSuffix(")") {
            let nums = parseNumbers(String(s.dropFirst(5).dropLast()))
            guard nums.count >= 4 else { return nil }
            return .srgb(nums[0] / 255.0, nums[1] / 255.0, nums[2] / 255.0, nums[3])
        }
        switch s {
        case "transparent": return .transparent
        case "black": return .black
        case "white": return .white
        case "silver": return .rgba8(192, 192, 192, 255)
        case "gray", "grey": return .rgba8(128, 128, 128, 255)
        case "maroon": return .rgba8(128, 0, 0, 255)
        case "red": return .rgba8(255, 0, 0, 255)
        case "purple": return .rgba8(128, 0, 128, 255)
        case "fuchsia", "magenta": return .rgba8(255, 0, 255, 255)
        case "green": return .rgba8(0, 128, 0, 255)
        case "lime": return .rgba8(0, 255, 0, 255)
        case "olive": return .rgba8(128, 128, 0, 255)
        case "yellow": return .rgba8(255, 255, 0, 255)
        case "navy": return .rgba8(0, 0, 128, 255)
        case "blue": return .rgba8(0, 0, 255, 255)
        case "teal": return .rgba8(0, 128, 128, 255)
        case "aqua", "cyan": return .rgba8(0, 255, 255, 255)
        case "orange": return .rgba8(255, 165, 0, 255)
        default: return nil
        }
    }

    internal static func parseTransform(_ spec: String) -> [Float] {
        var result: [Float] = [1, 0, 0, 1, 0, 0]
        var remaining = spec[...]
        while let openIdx = remaining.firstIndex(of: "("),
              let closeIdx = remaining[openIdx...].firstIndex(of: ")") {
            let op = remaining[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let args = parseNumbers(String(remaining[remaining.index(after: openIdx)..<closeIdx]))
            let nextMatrix: [Float]
            switch op {
            case "translate":
                let tx = args.first ?? 0
                let ty = args.count > 1 ? args[1] : 0
                nextMatrix = [1, 0, 0, 1, tx, ty]
            case "scale":
                let sx = args.first ?? 1
                let sy = args.count > 1 ? args[1] : sx
                nextMatrix = [sx, 0, 0, sy, 0, 0]
            case "rotate":
                let deg = args.first ?? 0
                let rad = deg * .pi / 180.0
                let c = cosf(rad)
                let s = sinf(rad)
                if args.count >= 3 {
                    let cx = args[1]
                    let cy = args[2]
                    let rot: [Float] = [c, s, -s, c, 0, 0]
                    nextMatrix = multiply([1, 0, 0, 1, -cx, -cy], multiply(rot, [1, 0, 0, 1, cx, cy]))
                } else {
                    nextMatrix = [c, s, -s, c, 0, 0]
                }
            case "matrix" where args.count >= 6:
                nextMatrix = Array(args.prefix(6))
            default:
                nextMatrix = [1, 0, 0, 1, 0, 0]
            }
            result = multiply(nextMatrix, result)
            remaining = remaining[remaining.index(after: closeIdx)...]
        }
        return result
    }

    internal static func multiply(_ a: [Float], _ b: [Float]) -> [Float] {
        [
            a[0] * b[0] + a[1] * b[2],
            a[0] * b[1] + a[1] * b[3],
            a[2] * b[0] + a[3] * b[2],
            a[2] * b[1] + a[3] * b[3],
            a[4] * b[0] + a[5] * b[2] + b[4],
            a[4] * b[1] + a[5] * b[3] + b[5],
        ]
    }
}

/// Multi-color SVG `Icon` rasterizer and 2 MiB cache (`rune::text::color_icon`).
public final class ColorIconRasterizer: @unchecked Sendable {
    private static let budgetBytes = 2 * 1024 * 1024
    internal static let maxImages = 512

    private enum PaintKey: Hashable {
        case own
        case current(SIMD3<UInt8>)
        case silhouette(SIMD3<UInt8>)
    }

    private enum Kind: Equatable {
        case mono
        case animatedMono
        case color
        /// Its own colours, and `currentColor` parts that take the element's colour.
        case colorAndCurrent
    }

    private struct CacheKey: Hashable {
        var icon: IconCacheKey
        var px: Int
        var tintKey: PaintKey
        var mirrored: Bool
        var strokeScale: UInt16
    }

    private struct CacheEntry {
        var image: DecodedImage?
        var byteCost: Int
        var used: Bool
    }

    private let lock = NSLock()
    /// What each swapped icon paints with, cached once per distinct icon body.
    private var kinds: [SVGIcon: Kind] = [:]
    private static let maxDynamicKinds = 1024
    private var dynamicKinds: [UInt64: (kind: Kind, used: Bool)] = [:]

    private let lease = MemoryLease.empty(gauge: TextMemory.caches)

    private func syncGaugeLocked() {
        // Decoded pixel storage already carries the ImageMipChain lease.
        let kinds = dynamicKinds.capacity * (MemoryLayout<UInt64>.stride + MemoryLayout<(Kind, Bool)>.stride)
        let entries = cache.capacity * (MemoryLayout<CacheKey>.stride + MemoryLayout<CacheEntry>.stride)
        lease.set(Int64(kinds + entries))
    }

    func releaseImages() {
        lock.withLock {
            cache = [:]
            totalBytes = 0
            syncGaugeLocked()
        }
    }

    var imageCount: Int { lock.withLock { cache.count } }
    var imageBytes: Int { lock.withLock { totalBytes } }
    var dynamicKindCount: Int { lock.withLock { dynamicKinds.count } }

    func hasDynamicKind(_ id: UInt64) -> Bool {
        lock.withLock { dynamicKinds[id] != nil }
    }

    func evictDynamic(_ id: UInt64) {
        lock.withLock {
            defer { syncGaugeLocked() }
            dynamicKinds.removeValue(forKey: id)
            for key in cache.keys where key.icon.dynamicID == id {
                totalBytes -= cache.removeValue(forKey: key)?.byteCost ?? 0
            }
        }
    }

    func trimUnused() {
        lock.withLock {
            if dynamicKinds.capacity > max(16, 2 * dynamicKinds.count) {
                dynamicKinds = Dictionary(uniqueKeysWithValues: dynamicKinds.map { ($0.key, $0.value) })
            }
            if cache.capacity > max(16, 2 * cache.count) {
                cache = Dictionary(uniqueKeysWithValues: cache.map { ($0.key, $0.value) })
            }
            syncGaugeLocked()
        }
    }
    private var cache: [CacheKey: CacheEntry] = [:]
    private var totalBytes: Int = 0

    public init() {}

    public func beginFrame() {
        lock.lock()
        if dynamicKinds.count >= Self.maxDynamicKinds {
            dynamicKinds = dynamicKinds.filter { $0.value.used }
        }
        for key in dynamicKinds.keys { dynamicKinds[key]?.used = false }
        if totalBytes > Self.budgetBytes || cache.count > Self.maxImages {
            cache = cache.filter { $0.value.used }
            totalBytes = cache.values.reduce(0) { $0 + $1.byteCost }
        }
        for key in cache.keys {
            cache[key]?.used = false
        }
        syncGaugeLocked()
        lock.unlock()
    }

    /// Classifies `icon` (after applying any active icon swap) in a single cached lookup.
    /// On first encounter of a monochrome animated icon, compiles and caches its bounded AST.
    /// Multi-colour icons stay static even if they contain SMIL tags (logged once in debug builds).
    internal func iconKind(_ icon: SVGIcon, animated: SVGAnimatedIcons) -> SVGIconKind {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        if resolved.body == nil {
            return .mono
        }
        switch classify(resolved, animated: animated) {
        case .mono: return .mono
        case .animatedMono: return .animatedMono
        case .color, .colorAndCurrent: return .color
        }
    }

    private func classify(_ icon: SVGIcon, animated: SVGAnimatedIcons?) -> Kind {
        guard let body = icon.body else {
            return .mono
        }
        let cached: Kind? = lock.withLock {
            if let id = icon.owned?.id {
                if let hit = dynamicKinds[id] {
                    dynamicKinds[id]?.used = true
                    return hit.kind
                }
                return nil
            }
            return kinds[icon]
        }
        if let cached {
            // A generation may have survived classification cache churn while
            // its animation plan was evicted for memory pressure.
            if cached != .animatedMono || icon.owned == nil || animated?.hasPlan(icon) == true {
                return cached
            }
        }

        let classified: Kind
        if icon.isColorIcon {
            #if DEBUG && !os(WASI)
            if SVGIconAnimParser.mayBeAnimated(body) {
                RuneStandardIO.error("rune: multi-colour icon contains SVG animation elements; colour icon animation is ignored and the icon renders static\n")
            }
            #endif
            classified = body.contains("currentColor") ? .colorAndCurrent : .color
        } else if let animated, SVGIconAnimParser.mayBeAnimated(body) {
            if case .animated(let plan) = SVGIconAnimParser.compile(body, viewBox: icon.viewBox),
               animated.insertPlan(icon, plan) {
                classified = .animatedMono
            } else {
                classified = .mono
            }
        } else {
            classified = .mono
        }

        // Only cache non-color animated candidates when an `SVGAnimatedIcons` registry participated,
        // so standalone `ColorIconRasterizer.rasterize` calls never mask later animated compilation.
        if animated != nil || classified == .color || classified == .colorAndCurrent || !SVGIconAnimParser.mayBeAnimated(body) {
            lock.lock()
            if let id = icon.owned?.id {
                if dynamicKinds.count >= Self.maxDynamicKinds {
                    dynamicKinds = dynamicKinds.filter { $0.value.used }
                }
                if dynamicKinds.count < Self.maxDynamicKinds || dynamicKinds[id] != nil {
                    dynamicKinds[id] = (classified, true)
                    syncGaugeLocked()
                }
                lock.unlock()
                return classified
            }
            let existing = kinds[icon]
            if existing == nil {
                kinds[icon] = classified
            }
            lock.unlock()
            return existing ?? classified
        }
        return classified
    }

    /// Rasterizes a multi-color `SVGIcon` (or silhouette in `oneColor`) into a `DecodedImage` (`RGBA8` premultiplied).
    /// Returns `nil` for monochrome icons (static or animated), which draw from the glyph atlas.
    public func rasterize(
        _ icon: SVGIcon,
        pixelSize: Int,
        currentColor: Color = .white,
        oneColor: Color? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1
    ) -> DecodedImage? {
        rasterize(icon, pixelSize: pixelSize, currentColor: currentColor, oneColor: oneColor,
                  mirrored: mirrored, strokeScale: strokeScale, animated: nil)
    }

    internal func rasterize(
        _ icon: SVGIcon,
        pixelSize: Int,
        currentColor: Color = .white,
        oneColor: Color? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        animated: SVGAnimatedIcons?
    ) -> DecodedImage? {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        guard let body = resolved.body else {
            return nil
        }
        let kind = classify(resolved, animated: animated)
        let tintKey: PaintKey
        switch kind {
        case .mono, .animatedMono:
            return nil
        case .color:
            tintKey = oneColor.map { .silhouette($0.iconRGB) } ?? .own
        case .colorAndCurrent:
            tintKey = oneColor.map { .silhouette($0.iconRGB) } ?? .current(currentColor.iconRGB)
        }
        let px = max(1, pixelSize)
        let (q, factor) = SVGStrokeScale.quantize(strokeScale)
        let key = CacheKey(icon: resolved.cacheKey, px: px, tintKey: tintKey, mirrored: mirrored, strokeScale: q)
        lock.lock()
        if var entry = cache[key] {
            entry.used = true
            cache[key] = entry
            lock.unlock()
            return entry.image
        }
        lock.unlock()

        // Retain failures for repeated draws too. The entry cap bounds zero-byte records.
        func unavailable() -> DecodedImage? {
            lock.withLock {
                if let existing = cache[key] { return existing.image }
                cache[key] = CacheEntry(image: nil, byteCost: 0, used: true)
                syncGaugeLocked()
                return nil
            }
        }
        guard px <= LinearMipGenerator.maxDecodeDimension, px <= GaneshIcon.maxIconPx,
              let viewport = SVGViewBox.resolve(body: body, view: resolved.viewBox) else { return unavailable() }
        // Rasterize only the 8-bit sRGB channels on which the key depends. The element's
        // alpha fades the complete image at paint time, including intrinsic SVG colours.
        let current: Color
        switch tintKey {
        case .own: current = .white
        case .current(let c), .silhouette(let c): current = .rgba8(c.x, c.y, c.z)
        }
        guard var rgba = renderRGBA(
            body: body, viewBox: viewport, px: px, currentColor: current, oneColor: oneColor, strokeScale: factor
        ) else {
            return unavailable()
        }
        if mirrored && px > 1 && rgba.count >= px * px * 4 {
            for row in 0..<px {
                let rowBase = row * px * 4
                for col in 0..<(px / 2) {
                    let a = rowBase + col * 4
                    let b = rowBase + (px - 1 - col) * 4
                    for c in 0..<4 {
                        rgba.swapAt(a + c, b + c)
                    }
                }
            }
        }

        let mips = DecodedImage.generateMipChain(width: UInt32(px), height: UInt32(px), rgba: Data(rgba))
        let decoded = DecodedImage(
            id: "color-icon:\(key.hashValue)",
            width: UInt32(px),
            height: UInt32(px),
            mips: mips
        )
        let byteCost = mips.reduce(0) { $0 + $1.rgba.count }

        lock.lock()
        let previous = cache.updateValue(CacheEntry(image: decoded, byteCost: byteCost, used: true), forKey: key)
        totalBytes += byteCost - (previous?.byteCost ?? 0)
        syncGaugeLocked()
        lock.unlock()
        return decoded
    }

    private func renderRGBA(
        body: String,
        viewBox: SVGViewBox.Rect,
        px: Int,
        currentColor: Color,
        oneColor: Color?,
        strokeScale: Float
    ) -> [UInt8]? {
        #if os(WASI) && RUNE_BROWSER_TEXT && canImport(CRuneDesktopText)
        let plan = ColorIconPlan.compile(body, px: px, view: viewBox.width, current: currentColor, strokeScale: strokeScale)
        guard var rgba = plan?.rasterize() else { return nil }
        #else
        var rgba: [UInt8]
        if px <= ImageSVGSecurity.maxSVGSide {
            // The image decoder resolves local use, inherited gradient stops,
            // CSS and group clips. Resolve currentColor before the SVG cascade.
            let rgb = currentColor.iconRGB
            let paint = "rgb(\(rgb.x),\(rgb.y),\(rgb.z))"
            let input = body.replacingOccurrences(of: "currentColor", with: paint, options: .caseInsensitive)
            let doc = SVGViewBox.svgDocument(body: input, viewBox: viewBox, px: UInt32(px))
            let source = strokeScale == 1 ? doc : SVGStrokeScale.scaleSVGStrokes(doc, scale: strokeScale)
            guard let pixels = try? ImageCache.svgRgba(Data(source.utf8), px: UInt32(px)),
                  pixels.width == px, pixels.height == px else { return nil }
            rgba = pixels.rgba
        } else {
            // Preserve the larger explicit Swift icon size limit.
            let painted = strokeScale == 1 ? body : SVGStrokeScale.scaleSVGStrokes(body, scale: strokeScale)
            let parsed = SVGIconRenderer.parseBody(painted)
            guard !parsed.commands.isEmpty else { return nil }
            let transform = SVGViewBox.transform(viewBox, size: Float(px))
            rgba = SVGIconRenderer.rasterize(parsed, width: px, height: px,
                                            transform: transform, currentColor: currentColor)
        }
        #endif
        if let tint = oneColor {
            let rgb = tint.iconRGB
            for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] > 0 {
                rgba[i] = rgb.x
                rgba[i + 1] = rgb.y
                rgba[i + 2] = rgb.z
            }
        }
        return rgba
    }
}

extension SVGIconRenderer {
    /// Composites SVG paint commands into the straight sRGB pixels consumed by the mip generator.
    internal static func rasterize(_ parsed: ParsedBody, width: Int, height: Int,
                                   transform: GTransform, currentColor: Color) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rasterize(parsed, width: width, height: height, transform: transform, currentColor: currentColor, into: &rgba)
        return rgba
    }

    /// Draw a sequence of paths into an already allocated SVG layer.
    internal static func rasterize(
        _ parsed: ParsedBody, width: Int, height: Int, transform: GTransform, currentColor: Color,
        into rgba: inout [UInt8]
    ) {
        guard !parsed.commands.isEmpty else { return }
        var mask = [UInt8](repeating: 0, count: width * height)
        for command in parsed.commands {
            let t = command.transform
            let ctm = GTransform.then(GTransform(xx: t[0], xy: t[1], yx: t[2], yy: t[3], tx: t[4], ty: t[5]), transform)
            let resolution = GPathStroker.computeResolutionScale(ctm)
            let elements = GSVGPathParser.parse(command.pathData)
            guard let path = GaneshArea.buildGPath(.path(elements), tolerance: 0.25 / resolution) else { continue }

            func draw(_ style: FillStyle, opacity: Float, pathToDraw: GPath, pen: GStroke?, rule: GAAARule) {
                guard opacity > 0, let paint = pixelPaint(style, parsed: parsed, tint: currentColor,
                                                          bounds: path.bounds, transform: ctm) else { return }
                GaneshArea.coverage(of: pathToDraw, transform: ctm, pen: pen, rule: rule,
                                    width: width, height: height, into: &mask)
                for index in mask.indices where mask[index] > 0 {
                    let pixel = index * 4
                    let source = paint.sample(index: index, width: width)
                    let coverage = command.crispEdges ? (mask[index] >= 128 ? 255 : 0) : Float(mask[index])
                    let alpha = min(1, source.w * opacity * coverage / 255)
                    guard alpha > 0 else { continue }
                    let remaining = Float(rgba[pixel + 3]) / 255 * (1 - alpha)
                    let outAlpha = alpha + remaining
                    for channel in 0..<3 {
                        let value = (source[channel] * 255 * alpha + Float(rgba[pixel + channel]) * remaining) / outAlpha
                        rgba[pixel + channel] = UInt8(clamping: Int(value.rounded()))
                    }
                    rgba[pixel + 3] = UInt8(clamping: Int((outAlpha * 255).rounded()))
                }
            }

            draw(command.fill, opacity: command.opacity * command.fillOpacity, pathToDraw: path, pen: nil,
                 rule: command.evenOdd ? .evenOdd : .nonZero)
            if let stroke = command.stroke, command.strokeWidth > 0 {
                let cap: GLineCap = switch command.lineCap {
                case "round": .round
                case "square": .square
                default: .butt
                }
                let join: GLineJoin = switch command.lineJoin {
                case "round": .round
                case "bevel": .bevel
                default: .miter
                }
                let pen = GStroke(width: command.strokeWidth, miterLimit: command.miterLimit, lineCap: cap, lineJoin: join)
                var strokePath = path
                if let dash = command.dash {
                    switch SVGStrokeDash.dashPath(elements, spec: dash, cap: cap, resScale: max(0.5, resolution)) {
                    case .solid: break
                    case .empty: continue
                    case .dashed(let parts):
                        guard let segments = GaneshArea.buildGPath(.path(parts), tolerance: 0.25 / resolution) else { continue }
                        strokePath = segments
                    }
                }
                draw(stroke, opacity: command.opacity * command.strokeOpacity, pathToDraw: strokePath,
                     pen: pen, rule: .nonZero)
            }
        }
    }

    private enum PixelPaint {
        case solid(SIMD4<Float>)
        case gradient(SVGGradientSampler)

        func sample(index: Int, width: Int) -> SIMD4<Float> {
            switch self {
            case .solid(let rgba): return rgba
            case .gradient(let sampler): return sampler.sample(index: index, width: width)
            }
        }
    }

    private static func pixelPaint(_ style: FillStyle, parsed: ParsedBody, tint: Color,
                                   bounds: GRect, transform: GTransform) -> PixelPaint? {
        func components(_ color: Color) -> SIMD4<Float> {
            let c = color.srgbComponents
            return SIMD4(c.r, c.g, c.b, c.a)
        }

        switch style {
        case .none: return nil
        case .solid(let color): return .solid(components(color))
        case .currentColor: return .solid(components(tint))
        case .gradient(let id):
            guard let gradient = parsed.gradients[id], !gradient.stops.isEmpty else { return nil }
            let stops = gradient.stops.map { ($0.offset, components($0.resolvedColor(tint))) }
            return .gradient(.init(gradient, stops: stops, bounds: bounds, transform: transform))
        }
    }
}

private extension Color {
    var srgbComponents: (r: Float, g: Float, b: Float, a: Float) {
        func encode(_ v: Float) -> Float {
            guard !v.isNaN else { return 0 }
            let c = max(0, min(1, v))
            if c <= 0.0031308 { return c * 12.92 }
            return 1.055 * powf(c, 1.0 / 2.4) - 0.055
        }
        return (encode(r), encode(g), encode(b), max(0, min(1, a)))
    }
}

extension Color {
    var iconRGB: SIMD3<UInt8> {
        let s = srgbComponents
        return SIMD3(UInt8((s.r * 255).rounded()), UInt8((s.g * 255).rounded()), UInt8((s.b * 255).rounded()))
    }
}
