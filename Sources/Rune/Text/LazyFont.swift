import Foundation

/// A face that can be fetched when text first needs it. Family rules match
/// authored font stacks. Range-only rules match missing glyphs.
public struct LazyFont: Equatable, Sendable {
    public var family: String?
    public var url: String
    public var weight: ClosedRange<Float>?
    public var italic: Bool?
    public var unicodeRanges: [ClosedRange<UInt32>]

    public init(family: String? = nil, url: String, weight: ClosedRange<Float>? = nil,
                italic: Bool? = nil, unicodeRanges: [ClosedRange<UInt32>] = []) {
        self.family = family
        self.url = url
        self.weight = weight
        self.italic = italic
        self.unicodeRanges = unicodeRanges
    }

    public static func forFamily(_ family: String, url: String) -> Self {
        Self(family: family, url: url)
    }

    public static func forRanges(_ url: String, ranges: [ClosedRange<UInt32>]) -> Self {
        Self(url: url, unicodeRanges: ranges)
    }

    public func withFamily(_ family: String) -> Self {
        var font = self
        font.family = family
        return font
    }

    public func withWeight(_ value: Float) -> Self { withWeightRange(value, value) }

    public func withWeightRange(_ value: ClosedRange<Float>) -> Self {
        var font = self
        font.weight = value
        return font
    }

    /// Accept endpoints in either order. Swift cannot store NaN in a
    /// ClosedRange, so invalid inputs carry a nonfinite range until validation.
    public func withWeightRange(_ start: Float, _ end: Float) -> Self {
        guard start.isFinite, end.isFinite else { return withWeightRange(Float.infinity...Float.infinity) }
        return withWeightRange(min(start, end)...max(start, end))
    }

    public func withItalic(_ italic: Bool) -> Self {
        var font = self
        font.italic = italic
        return font
    }

    public func withUnicodeRanges(_ ranges: [ClosedRange<UInt32>]) -> Self {
        var font = self
        font.unicodeRanges = ranges
        return font
    }

    public func matchesWeight(_ weight: Float) -> Bool {
        guard let range = self.weight else { return true }
        return weight.isFinite && range.contains(weight)
    }

    public func matchesItalic(_ italic: Bool) -> Bool { self.italic == nil || self.italic == italic }

    public func matchesChar(_ scalar: Unicode.Scalar) -> Bool {
        unicodeRanges.isEmpty || unicodeRanges.contains { $0.contains(scalar.value) }
    }

    static func sameFamily(_ a: String, _ b: String) -> Bool {
        func fold(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        return a.utf8.elementsEqual(b.utf8) { fold($0) == fold($1) }
    }

    fileprivate var normalized: Self? {
        var result = self
        result.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.url.isEmpty else { return nil }
        if let family {
            let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
            result.family = trimmed.isEmpty ? nil : trimmed
        }
        if let weight, !weight.lowerBound.isFinite || !weight.upperBound.isFinite { return nil }
        result.unicodeRanges = unicodeRanges.compactMap { range in
            let end = min(range.upperBound, 0x10_FFFF)
            return range.lowerBound <= end ? range.lowerBound...end : nil
        }
        guard result.family != nil || !result.unicodeRanges.isEmpty else { return nil }
        return result
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        let namesMatch: Bool
        switch (lhs.family, rhs.family) {
        case (.some(let a), .some(let b)): namesMatch = a.utf8.elementsEqual(b.utf8)
        case (nil, nil): namesMatch = true
        default: namesMatch = false
        }
        return namesMatch && lhs.url.utf8.elementsEqual(rhs.url.utf8) && lhs.weight == rhs.weight
            && lhs.italic == rhs.italic && lhs.unicodeRanges == rhs.unicodeRanges
    }
}

@discardableResult
public func registerLazyFont(_ family: String, url: String) -> Bool {
    registerLazyFontWith(.forFamily(family, url: url))
}

@discardableResult
public func registerLazyFontFor(_ url: String, ranges: [ClosedRange<UInt32>]) -> Bool {
    registerLazyFontWith(.forRanges(url, ranges: ranges))
}

@discardableResult
public func registerLazyFontWith(_ font: LazyFont) -> Bool {
    OnDemandFonts.shared.register(font)
}

/// A slot represents one fetch even when several family, weight or script
/// rules refer to the same URL. Failed downloads stay latched.
struct OnDemandFontState: Sendable {
    enum Status: Sendable, Equatable { case idle, loading, loaded, failed }

    struct Slot: Sendable {
        var url: String
        var status: Status = .idle
        var families: [String] = []
        var fallback = false
        var additive = false
    }

    struct Rule: Sendable {
        let slot: Int
        let font: LazyFont
    }

    private(set) var slots: [Slot] = []
    private(set) var rules: [Rule] = []
    private(set) var fallbackFamilies: [String] = []
    private var queued: [String] = []

    private func index(of url: String) -> Int? {
        slots.firstIndex { $0.url.utf8.elementsEqual(url.utf8) }
    }

    func status(of url: String) -> Status? { index(of: url).map { slots[$0].status } }
    func isAdditive(_ url: String) -> Bool { index(of: url).map { slots[$0].additive } ?? false }
    var hasIdle: Bool { slots.contains { $0.status == .idle } }

    @discardableResult
    mutating func register(_ source: LazyFont) -> Bool {
        guard let font = source.normalized else { return false }
        let index = index(of: font.url) ?? slots.count
        if index == slots.count { slots.append(Slot(url: font.url)) }
        if !font.unicodeRanges.isEmpty { slots[index].additive = true }
        if font.family == nil {
            slots[index].fallback = true
            if slots[index].status == .loaded { merge(slots[index].families) }
        }
        for rule in rules where rule.slot == index {
            let previous = rule.font
            if font.weight == previous.weight && font.italic == previous.italic
                && font.unicodeRanges == previous.unicodeRanges
                && LazyFont.sameFamily(font.family ?? "", previous.family ?? "") { return false }
        }
        rules.append(Rule(slot: index, font: font))
        return true
    }

    mutating func markLoading(_ index: Int) -> String? {
        guard slots.indices.contains(index), slots[index].status == .idle else { return nil }
        slots[index].status = .loading
        return slots[index].url
    }

    private mutating func merge(_ names: [String]) {
        for name in names where !fallbackFamilies.contains(where: { LazyFont.sameFamily(name, $0) }) {
            fallbackFamilies.append(name)
        }
    }

    @discardableResult
    mutating func markLoaded(_ url: String, families: [String]) -> Bool {
        guard let index = index(of: url) else { return false }
        slots[index].status = .loaded
        slots[index].families = families
        let count = fallbackFamilies.count
        if slots[index].fallback { merge(families) }
        return fallbackFamilies.count > count
    }

    mutating func markFailed(_ url: String) {
        if let index = index(of: url) { slots[index].status = .failed }
    }

    mutating func queue(_ url: String) {
        if !queued.contains(where: { $0.utf8.elementsEqual(url.utf8) }) { queued.append(url) }
    }

    mutating func drain() -> [String] {
        let result = queued
        queued = []
        return result
    }
}
