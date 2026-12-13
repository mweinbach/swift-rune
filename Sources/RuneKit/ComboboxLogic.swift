import Foundation
import Rune

/// One selectable item in a `Combobox` (`rune_kit::combobox::ComboboxOption`).
public struct ComboboxItem: Sendable, Equatable, Hashable {
    public var id: String
    public var label: String
    public var detail: String
    public var disabled: Bool

    public init(id: String, label: String, detail: String = "", disabled: Bool = false) {
        self.id = id
        self.label = label
        self.detail = detail
        self.disabled = disabled
    }

    public init(_ id: String, _ label: String) {
        self.init(id: id, label: label)
    }

    public func detail(_ detail: String) -> Self {
        var option = self
        option.detail = detail
        return option
    }

    public func disabled(_ disabled: Bool = true) -> Self {
        var option = self
        option.disabled = disabled
        return option
    }

    public init(_ opt: ComboboxOption<String>, disabled: Bool = false) {
        self.id = opt.id
        self.label = opt.label
        self.detail = opt.detail ?? ""
        self.disabled = disabled
    }
}

/// Phase of a `ComboboxState` machine (`rune_kit::combobox::ComboboxPhase`).
public enum ComboboxPhase: Sendable, Equatable {
    case closed
    /// `highlight`: the row id chosen by keys or pointer; `nil` selects the query's first enabled row.
    case open(highlight: String?)
}

/// Input event processed by `ComboboxState.step(_:)` (`rune_kit::combobox::ComboboxEvent`).
public enum ComboboxEvent: Sendable, Equatable {
    case toggle(current: String?)
    case close
    case edited
    case highlight(id: String, reveal: Bool)
}

/// Side effect emitted by `ComboboxState.step(_:)` (`rune_kit::combobox::ComboboxEffect`).
public enum ComboboxEffect: Sendable, Equatable {
    case reveal(String)
}

/// Combobox open/highlight/search state machine (`rune_kit::combobox::ComboboxState`).
public struct ComboboxState: Sendable, Equatable {
    public var search: TextEdit
    public private(set) var phase: ComboboxPhase
    public var trackedScrollY: Float = 0.0

    public init(search: TextEdit = TextEdit(), phase: ComboboxPhase = .closed) {
        self.search = search
        self.phase = phase
    }

    public var isOpen: Bool {
        if case .open = phase { return true }
        return false
    }

    public var active: String? {
        if case .open(let highlight) = phase { return highlight }
        return nil
    }

    public mutating func close() {
        _ = step(.close)
    }

    @discardableResult
    public mutating func step(_ event: ComboboxEvent) -> [ComboboxEffect] {
        switch (phase, event) {
        case (.closed, .toggle(let current)):
            search.clear()
            search.preedit = nil
            search.focused = true
            phase = .open(highlight: current)
            trackedScrollY = 0.0
            if let current {
                return [.reveal(current)]
            }
            return []

        case (.open, .toggle), (.open, .close):
            phase = .closed
            search.focused = false
            search.cancelPreedit()
            search.breakHistoryGroup()
            return []

        case (.open, .edited):
            phase = .open(highlight: nil)
            trackedScrollY = 0.0
            return []

        case (.open, .highlight(let id, let reveal)):
            phase = .open(highlight: id)
            return reveal ? [.reveal(id)] : []

        case (.closed, _):
            return []
        }
    }

    /// Returns the index into `options` of the currently highlighted enabled row (or first enabled filtered row).
    public func activeIndex(in options: [ComboboxItem], filtered: [Int]) -> Int? {
        if let activeID = active,
           let match = filtered.first(where: { options.indices.contains($0) && !options[$0].disabled && options[$0].id == activeID }) {
            return match
        }
        return filtered.first(where: { options.indices.contains($0) && !options[$0].disabled })
    }

    /// Case-insensitive subsequence match score; contiguous runs and word boundaries rank highest.
    public static func score(query: String, value: String) -> Int? {
        scoreComboboxMatch(query: query, value: value)
    }

    public static func filtered(_ options: [ComboboxItem], query: String) -> [Int] {
        filterComboboxOptions(options, query: query)
    }
}

public typealias ComboboxFilterFn = ([ComboboxItem], String) -> [Int]

/// External mode delegates filtering to the owner and keeps the supplied
/// ordering. Custom rankings are checked before they become row indices.
public enum ComboboxFilter {
    case builtIn
    case external
    case custom(ComboboxFilterFn)

    public static func predicate(_ include: @escaping (ComboboxItem, String) -> Bool) -> Self {
        .custom { options, query in options.indices.filter { include(options[$0], query) } }
    }

    public var isExternal: Bool {
        if case .external = self { return true }
        return false
    }

    public func apply(_ options: [ComboboxItem], query: String) -> [Int] {
        switch self {
        case .builtIn: return filterComboboxOptions(options, query: query)
        case .external: return Array(options.indices)
        case .custom(let rank):
            var seen = [Bool](repeating: false, count: options.count)
            return rank(options, query).filter { index in
                guard seen.indices.contains(index), !seen[index] else { return false }
                seen[index] = true
                return true
            }
        }
    }
}

public func comboboxOptionKey(_ key: String, _ id: String) -> String { "\(key)-option-\(id)" }
public func comboboxChipKey(_ key: String, _ id: String) -> String { "\(key)-chip-\(id)" }
public func comboboxChipRemoveKey(_ key: String, _ id: String) -> String { "\(key)-chip-remove-\(id)" }

/// An explicit label takes precedence over the option, e.g. when an asynchronous
/// filter has paged an already selected row out of the current result set.
public func resolveComboboxSelectedLabels(
    _ options: [ComboboxItem], selected: [String], explicitLabels: [String]? = nil
) -> [(id: String, label: String)] {
    selected.enumerated().map { index, id in
        if let labels = explicitLabels, labels.indices.contains(index), !labels[index].isEmpty {
            return (id, labels[index])
        }
        return (id, options.first { $0.id == id }?.label ?? id)
    }
}

public func resolveComboboxMultiTriggerValue(
    _ options: [ComboboxItem], selected: [String], explicitLabels: [String]? = nil, explicit: String? = nil
) -> String? {
    if let explicit { return explicit }
    guard !selected.isEmpty else { return nil }
    return resolveComboboxSelectedLabels(options, selected: selected, explicitLabels: explicitLabels)
        .map(\.label).joined(separator: ", ")
}

/// Multi-selection is controlled by the app. Keep its order stable for chips,
/// initial keyboard highlight and last-chip removal.
struct ComboboxSelection {
    var multiple = false
    var closeOnChoose: Bool?
    var ids: [String] = []
    var labels: [String]?

    mutating func setIDs(_ ids: some Sequence<String>) {
        var seen = Set<String>()
        self.ids = ids.filter { seen.insert($0).inserted }
    }

    var config: ComboboxSearchKeyConfig {
        ComboboxSearchKeyConfig(
            closeOnChoose: closeOnChoose ?? !multiple,
            backspaceRemove: multiple ? ids.last : nil
        )
    }
}

/// Scores a lowercase query using consecutive and word-start bonuses.
/// Non-ASCII text is compared one Unicode scalar at a time, including the
/// multiple scalars produced by lowercase expansion of an uppercase letter.
public func scoreComboboxMatch(query: String, value: String) -> Int? {
    var score = 0
    var previous = false
    var boundary = true
    func step(_ matches: Bool, _ isAlphanumeric: Bool) {
        if matches {
            score += 10 + (previous ? 12 : 0) + (boundary ? 8 : 0)
        } else {
            score -= 1
        }
        previous = matches
        boundary = !isAlphanumeric
    }
    if query.utf8.allSatisfy({ $0 < 128 }), value.utf8.allSatisfy({ $0 < 128 }) {
        var needle = query.utf8.makeIterator()
        var expected = needle.next()
        for byte in value.utf8 {
            let lower = (65...90).contains(byte) ? byte + 32 : byte
            let matches = lower == expected
            step(matches, (97...122).contains(lower) || (48...57).contains(lower))
            if matches { expected = needle.next() }
        }
        return expected == nil ? score : nil
    }
    var needle = query.unicodeScalars.makeIterator()
    var expected = needle.next()
    func consume(_ scalar: Unicode.Scalar) {
        let matches = scalar == expected
        step(matches, scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
        if matches { expected = needle.next() }
    }
    if value.unicodeScalars.contains("Σ") {
        for scalar in KitListNav.lowercase(value).unicodeScalars { consume(scalar) }
    } else {
        for scalar in value.unicodeScalars {
            for lower in scalar.properties.lowercaseMapping.unicodeScalars { consume(lower) }
        }
    }
    return expected == nil ? score : nil
}

public func filterComboboxOptions(_ options: [ComboboxItem], query: String) -> [Int] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return Array(options.indices) }
    let query = trimmed.utf8.allSatisfy { $0 < 128 && !(65...90).contains($0) }
        ? trimmed : KitListNav.lowercase(trimmed)
    var matches: [(index: Int, score: Int)] = []
    for (index, item) in options.enumerated() {
        let label = scoreComboboxMatch(query: query, value: item.label)
        let detail = item.detail.isEmpty ? nil : scoreComboboxMatch(query: query, value: item.detail)
        if let score = label ?? detail { matches.append((index, max(score, detail ?? score))) }
    }
    matches.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
    return matches.map(\.index)
}

public enum ComboboxKeyOutcome: Sendable, Equatable {
    case ignored, handled, choose(String)
}

public struct ComboboxSearchKeyConfig: Sendable, Equatable {
    public var closeOnChoose: Bool
    public var backspaceRemove: String?

    public init(closeOnChoose: Bool = true, backspaceRemove: String? = nil) {
        self.closeOnChoose = closeOnChoose
        self.backspaceRemove = backspaceRemove
    }
}

public enum ComboboxSearchKeyOutcome: Sendable, Equatable {
    case ignored, handled, choose(String), removeLast(String)
}

@discardableResult
public func toggleCombobox(_ state: inout ComboboxState, current: String?, key: String, tx: inout Tx) -> Bool {
    let cleared = !state.isOpen && !state.search.text.isEmpty
    for case .reveal(let id) in state.step(.toggle(current: current)) {
        tx.scrollIntoView(comboboxOptionKey(key, id))
    }
    return cleared && state.isOpen
}

public func onComboboxSearchChange(
    _ state: inout ComboboxState, options: [ComboboxItem], filter: ComboboxFilter, key: String, tx: inout Tx
) {
    state.step(.edited)
    if filter.isExternal { return }
    let choices = filter.apply(options, query: state.search.text)
    if let first = choices.first(where: { !options[$0].disabled }) {
        tx.scrollIntoView(comboboxOptionKey(key, options[first].id))
    }
}

public func handleComboboxSearchKey(
    _ state: inout ComboboxState, options: [ComboboxItem], filter: ComboboxFilter, key: String,
    page: Int, event: KeyEvent, tx: inout Tx
) -> ComboboxKeyOutcome {
    switch handleComboboxSearchKeyWith(
        &state, options: options, filter: filter, key: key, page: page, event: event,
        tx: &tx, config: ComboboxSearchKeyConfig()
    ) {
    case .ignored: return .ignored
    case .handled, .removeLast: return .handled
    case .choose(let id): return .choose(id)
    }
}

public func handleComboboxSearchKeyWith(
    _ state: inout ComboboxState, options: [ComboboxItem], filter: ComboboxFilter, key: String,
    page: Int, event: KeyEvent, tx: inout Tx, config: ComboboxSearchKeyConfig
) -> ComboboxSearchKeyOutcome {
    applyComboboxSearchKey(
        &state, options: options, filter: filter, page: page, event: event, tx: &tx, config: config
    ) {
        _, id, _, tx in tx.scrollIntoView(comboboxOptionKey(key, id))
    }
}

/// Styled, virtualized menus reveal by measured row offset. Headless menus
/// use authored option keys. Filtering and keyboard behavior remain identical.
func applyComboboxSearchKey(
    _ state: inout ComboboxState, options: [ComboboxItem], filter: ComboboxFilter,
    page: Int, event: KeyEvent, tx: inout Tx,
    config: ComboboxSearchKeyConfig,
    reveal: (inout ComboboxState, String, [Int], inout Tx) -> Void
) -> ComboboxSearchKeyOutcome {
    guard state.search.preedit == nil else { return .ignored }
    if let id = config.backspaceRemove, event.key == .backspace, event.mods == Mods(), state.search.text.isEmpty {
        return tx.keyRepeat() ? .handled : .removeLast(id)
    }
    let policy = NavPolicy.searchList(searchEmpty: state.search.text.isEmpty)
    guard let action = policy.decode(event, page: page) else { return .ignored }
    if action == .escape {
        if !tx.keyRepeat() { state.close() }
        return .handled
    }
    let choices = filter.apply(options, query: state.search.text)
    let enabled = choices.filter { !options[$0].disabled }
    let active = state.activeIndex(in: options, filtered: enabled)
    switch action {
    case .activate:
        if tx.keyRepeat() { return .handled }
        if config.closeOnChoose { state.close() }
        return active.map { .choose(options[$0].id) } ?? .handled
    case .move(let step, _):
        let index = active.flatMap { enabled.firstIndex(of: $0) }
        if let next = step.target(at: index, len: enabled.count, wrap: true) {
            let id = options[enabled[next]].id
            for case .reveal(let target) in state.step(.highlight(id: id, reveal: true)) {
                reveal(&state, target, choices, &tx)
            }
        }
    case .escape, .selectAll: break
    }
    return .handled
}

public func onComboboxOptionHover(
    _ state: inout ComboboxState, options: [ComboboxItem], choices: [Int], visibleIndex: Int
) {
    guard choices.indices.contains(visibleIndex), options.indices.contains(choices[visibleIndex]) else { return }
    state.step(.highlight(id: options[choices[visibleIndex]].id, reveal: false))
}

public func comboboxSearchLabel(_ name: String, custom: String? = nil) -> String {
    custom.flatMap(kitNonblank) ?? RuneLabels.shared.label(for: .search(name.isEmpty ? nil : name))
}

public func resolveComboboxTriggerLabel(
    _ options: [ComboboxItem], current: String?, explicit: String?
) -> String? {
    explicit ?? current.flatMap { id in options.first { $0.id == id }?.label }
}

public struct ComboboxOptionState: Sendable, Hashable {
    public let index: Int
    public let optionIndex: Int
    public let option: ComboboxItem
    public let active: Bool
    public let selected: Bool
}
