/// Selection policy for calendar cells. A range is committed by two picks.
public enum DateSelectionMode: Sendable, Hashable {
    case single, range
    public static let `default` = Self.single
}

/// Position occupied by a day in the displayed selection or preview.
public enum RangeRole: Sendable, Hashable {
    case none, start, middle, end, single
    public static let `default` = Self.none

    public var isInRange: Bool { self != .none }
    public var isEndpoint: Bool { isStart || isEnd }
    public var isStart: Bool { self == .start || self == .single }
    public var isEnd: Bool { self == .end || self == .single }

    func description(preview: Bool) -> String? {
        switch self {
        case .none: nil
        case .start: preview ? "Range start preview" : "Range start"
        case .middle: preview ? "In range preview" : "In selected range"
        case .end: preview ? "Range end preview" : "Range end"
        case .single: preview ? "Range start" : "Range start and end"
        }
    }
}

/// Inclusive civil dates. The two endpoints may be picked in either order.
public struct DateRange: Sendable, Comparable, Hashable, CustomStringConvertible {
    public var start: DateValue
    public var end: DateValue

    public init(_ a: DateValue, _ b: DateValue) {
        start = min(a, b)
        end = max(a, b)
    }

    public init(start: DateValue, end: DateValue) {
        self.init(start, end)
    }

    public init(_ range: ClosedRange<DateValue>) {
        self.init(range.lowerBound, range.upperBound)
    }

    public static func new(_ a: DateValue, _ b: DateValue) -> Self { Self(a, b) }
    public static func single(_ date: DateValue) -> Self { Self(date, date) }
    public var normalized: Self { Self(start, end) }
    public var isSingle: Bool { start == end }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.start, lhs.end) < (rhs.start, rhs.end)
    }

    public func contains(_ date: DateValue) -> Bool { intoInclusive().contains(date) }

    public func role(_ date: DateValue) -> RangeRole {
        let range = normalized
        guard date >= range.start && date <= range.end else { return .none }
        if isSingle { return .single }
        if date == range.start { return .start }
        if date == range.end { return .end }
        return .middle
    }

    public func intoInclusive() -> ClosedRange<DateValue> {
        let range = normalized
        return range.start...range.end
    }

    public var description: String {
        let range = normalized
        return "\(range.start)..=\(range.end)"
    }

    func announcement(_ labels: DateLabels) -> String {
        let prefix = "Selected range \(labels.dayLabel(start))"
        return isSingle ? prefix : "\(prefix) to \(labels.dayLabel(end))"
    }
}

/// Keeps a committed value while a new range is being previewed. Escape can
/// discard the preview without losing the last selection.
public struct CalendarRangeState: Sendable, Hashable {
    public private(set) var selected: DateRange?
    public private(set) var anchor: DateValue?
    public private(set) var hovered: DateValue?
    public private(set) var previewFocus: DateValue?

    public init(_ selected: DateRange? = nil) {
        self.selected = selected?.normalized
    }

    public init(selected: DateRange?) { self.init(selected) }
    public var isSelecting: Bool { anchor != nil }
    public var previewRange: DateRange? {
        anchor.map { DateRange($0, hovered ?? previewFocus ?? $0) }
    }
    public var activeRange: DateRange? { previewRange ?? selected }

    public func dayRole(_ date: DateValue) -> (role: RangeRole, preview: Bool) {
        if let previewRange {
            let role = previewRange.role(date)
            return (role, role.isInRange)
        }
        return (selected?.role(date) ?? .none, false)
    }

    public func isSelected(_ date: DateValue) -> Bool {
        if let anchor { return date == anchor }
        return selected?.contains(date) ?? false
    }

    public mutating func setSelected(_ range: DateRange?) {
        selected = range?.normalized
        clearAnchor()
    }

    public mutating func startAnchor(_ date: DateValue) {
        anchor = date
        previewFocus = date
        hovered = nil
    }

    @discardableResult
    public mutating func commitWith(_ date: DateValue) -> DateRange {
        let range = DateRange(anchor ?? date, date)
        setSelected(range)
        return range
    }

    @discardableResult
    public mutating func pick(_ date: DateValue) -> DateRange? {
        if isSelecting { return commitWith(date) }
        startAnchor(date)
        return nil
    }

    @discardableResult
    public mutating func cancelAnchor() -> Bool {
        guard isSelecting else { return false }
        clearAnchor()
        return true
    }

    public mutating func clearAnchor() {
        anchor = nil
        previewFocus = nil
    }

    public mutating func setHovered(_ date: DateValue?) {
        hovered = date
    }

    public mutating func clearHovered(_ date: DateValue) {
        if hovered == date { hovered = nil }
    }

    public mutating func setPreviewFocus(_ date: DateValue?) {
        guard isSelecting else { return }
        previewFocus = date
        hovered = nil
    }

    public mutating func clearPreview() {
        hovered = nil
        previewFocus = nil
    }

    func status(_ labels: DateLabels) -> String? {
        if let anchor { return "Range start \(labels.dayLabel(anchor)), select end date" }
        return selected?.announcement(labels)
    }
}
