import Foundation
import Rune

/// Only one floating surface may own the search field or an option list.
enum KnobMenu: Equatable, Sendable {
    case closed
    case groups(cursor: Int, returnTo: String)
    case choice(group: String, knob: String, cursor: Int)

    var cursor: Int {
        switch self {
        case .closed: 0
        case .groups(let cursor, _), .choice(_, _, let cursor): cursor
        }
    }
}

enum KnobMenuHit: Equatable, Sendable {
    case group(Int)
    case knob(Int, Int)

    var groupIndex: Int {
        switch self {
        case .group(let index), .knob(let index, _): index
        }
    }
}

struct KnobMenuOutcome {
    var handled = false
    var scrollTo: String?
}

extension KnobTree {
    /// Lowercase ASCII terms borrow the query's storage. Normalize only
    /// mixed-case and non-ASCII terms once per search.
    static func queryWords(_ query: String) -> [Substring] {
        query.split(whereSeparator: \.isWhitespace).map { term in
            if term.utf8.allSatisfy({ $0 < 128 && !(65...90).contains($0) }) { return term }
            return term.lowercased()[...]
        }
    }

    static func containsIgnoringCase(_ candidate: String, _ lower: Substring) -> Bool {
        if lower.isEmpty { return true }
        if candidate.utf8.allSatisfy({ $0 < 128 }) && lower.utf8.allSatisfy({ $0 < 128 }) {
            let found = candidate.utf8.withContiguousStorageIfAvailable { bytes in
                lower.utf8.withContiguousStorageIfAvailable { term -> Bool in
                    guard bytes.count >= term.count else { return false }
                    for start in 0...(bytes.count - term.count) {
                        var n = 0
                        while n < term.count {
                            let b = bytes[start + n]
                            if ((65...90).contains(b) ? b + 32 : b) != term[n] { break }
                            n += 1
                        }
                        if n == term.count { return true }
                    }
                    return false
                }
            }
            if let result = found ?? nil { return result }
        }
        return candidate.lowercased().contains(lower)
    }

    static func matches(_ group: KnobGroup, _ term: Substring) -> Bool {
        containsIgnoringCase(group.under, term) || containsIgnoringCase(group.name, term)
    }

    static func matches(_ knob: Knob, _ term: Substring) -> Bool {
        containsIgnoringCase(knob.title, term) || containsIgnoringCase(knob.name, term)
            || containsIgnoringCase(knob.describe, term)
    }

    /// Group matches precede knob matches in document order. When a whole
    /// group matches, show its individual knobs only if they also match.
    static func groupHits(_ groups: [KnobGroup], query: String) -> [KnobMenuHit] {
        let terms = queryWords(query)
        if terms.isEmpty { return groups.indices.map(KnobMenuHit.group) }
        var headings = [KnobMenuHit](), rows = [KnobMenuHit]()
        for (gi, group) in groups.enumerated() {
            let whole = terms.allSatisfy { matches(group, $0) }
            if whole { headings.append(.group(gi)) }
            for (ki, knob) in group.knobs.enumerated() {
                if terms.allSatisfy({ (!whole && matches(group, $0)) || matches(knob, $0) }) {
                    rows.append(.knob(gi, ki))
                }
            }
        }
        headings.append(contentsOf: rows)
        return headings
    }
}

extension Knobs {
    public var menuOpen: Bool { menu != .closed }
    public var groupsOpen: Bool {
        if case .groups = menu { return true }
        return false
    }

    var isComposing: Bool { edit.isComposing || (groupsOpen && groupEdit.isComposing) }

    public func choiceOpen(group: String, knob: String) -> Bool {
        guard case let .choice(g, k, _) = menu else { return false }
        return group == g && knob == k
    }

    /// Only editable while the picker is mounted. A delayed focus-out from
    /// a dismissed picker must never replace the side filter's text.
    var groupEdit: TextEdit {
        get { menuEdit ?? TextEdit() }
        set { if groupsOpen { menuEdit = newValue } }
    }

    private func returnKey(_ focused: String?) -> String {
        if let focused, !focused.isEmpty, !focused.hasPrefix("#"), focused != "knobs-group-input" {
            return focused
        }
        if case let .groups(_, previous) = menu { return previous }
        return "knobs-floating-panel"
    }

    public mutating func closeMenu() {
        menu = .closed
        menuEdit = nil
        hoverGroup = nil
        hotOpt = nil
    }

    mutating func toggleGroups(_ groups: [KnobGroup], returnTo focused: String?) {
        if groupsOpen { closeMenu() }
        else { openGroups(groups, returnTo: focused) }
    }

    /// Open the group list at the current selection.
    public mutating func openGroups(_ groups: [KnobGroup], returnTo focused: String? = nil) {
        guard groups.count > 1 else { closeMenu(); return }
        let selected = current(in: groups)?.name
        let cursor = groups.firstIndex { $0.name == selected } ?? 0
        let key = returnKey(focused)
        picking = false
        hoverGroup = nil
        hotOpt = nil
        menu = .groups(cursor: cursor, returnTo: key)
        menuEdit = TextEdit()
        menuEdit?.focused = true
    }

    /// Open the searchable picker and highlight the first page, group or
    /// individual knob matching all terms.
    public mutating func filterGroups(_ groups: [KnobGroup], query: String) {
        guard groups.count > 1 else { closeMenu(); return }
        let key = returnKey(nil)
        menu = .groups(cursor: 0, returnTo: key)
        picking = false
        hotOpt = nil
        menuEdit = TextEdit(query)
        menuEdit?.focused = true
        groupQueryEdited(groups)
    }

    mutating func groupQueryEdited(_ groups: [KnobGroup]) {
        guard case .groups(_, let key) = menu else { return }
        menu = .groups(cursor: 0, returnTo: key)
        let q = groupEdit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        hoverGroup = q.isEmpty ? nil : KnobTree.groupHits(groups, query: q).first.map { groups[$0.groupIndex].name }
    }

    /// Locate a choice by its stable name or by its display title.
    @discardableResult
    public mutating func openChoice(_ groups: [KnobGroup], knob name: String) -> Bool {
        for group in groups {
            guard let knob = group.knobs.first(where: {
                $0.kind == .select && !$0.labels.isEmpty && ($0.name == name || $0.title == name)
            }) else { continue }
            if !group.under.isEmpty { setFolded(group.under, false) }
            if tab != nil { tab = group.page }
            pick(group.name)
            toggleChoice(group: group.name, knob: knob)
            return true
        }
        return false
    }

    mutating func toggleChoice(group name: String, knob: Knob) {
        if knob.kind == .bool {
            closeMenu()
            checkpoint()
            setBool(knob, !getBool(knob))
            return
        }
        guard !choiceOpen(group: name, knob: knob.name), !knob.labels.isEmpty else {
            closeMenu()
            return
        }
        let value = get(knob).rounded()
        let at = value.isFinite ? Int(min(max(value, 0), Float(knob.labels.count - 1))) : 0
        hoverGroup = nil
        picking = false
        group = name
        hover(knob.name, option: at)
        menu = .choice(group: name, knob: knob.name, cursor: at)
        menuEdit = nil
    }

    mutating func menuHover(_ at: Int) {
        switch menu {
        case .groups(_, let key): menu = .groups(cursor: at, returnTo: key)
        case .choice(let name, let knob, _): menu = .choice(group: name, knob: knob, cursor: at)
        case .closed: break
        }
    }

    func choiceLocation(_ groups: [KnobGroup]) -> (group: Int, knob: Int)? {
        guard case let .choice(name, knob, _) = menu, current(in: groups)?.name == name,
              let gi = groups.firstIndex(where: { $0.name == name }),
              let ki = groups[gi].knobs.firstIndex(where: { $0.name == knob && $0.kind == .select && !$0.labels.isEmpty })
        else { return nil }
        return (gi, ki)
    }

    mutating func pruneMenu(_ groups: [KnobGroup], allowGroups: Bool, plan: KnobTreePlan? = nil) {
        switch menu {
        case .closed:
            break
        case .groups:
            if !allowGroups || groups.count < 2 { closeMenu() }
        case .choice:
            guard let (gi, ki) = choiceLocation(groups) else { closeMenu(); return }
            if let plan, !KnobTree.rows(in: plan).contains(.knob(groupIndex: gi, knobIndex: ki)) { closeMenu() }
        }
    }

    @discardableResult
    mutating func pickHit(_ groups: [KnobGroup], hit: KnobMenuHit) -> String? {
        defer { closeMenu() }
        guard groups.indices.contains(hit.groupIndex) else { return nil }
        let group = groups[hit.groupIndex]
        pick(group.name)
        if case .knob(let gi, let ki) = hit, group.knobs.indices.contains(ki) {
            touch(group: group.name, groupIndex: gi, knobIndex: ki)
            return "knobs-knob-\(ki)"
        }
        return nil
    }

    mutating func menuKey(_ groups: [KnobGroup], event: KeyEvent) -> KnobMenuOutcome {
        let ignored = KnobMenuOutcome(), handled = KnobMenuOutcome(handled: true)
        guard !event.mods.cmd, !event.mods.ctrl, !event.mods.alt else { return ignored }
        switch menu {
        case .closed: return ignored
        case .groups(let cursor, _):
            guard !groupEdit.isComposing else { return ignored }
            guard groups.count > 1 else { closeMenu(); return ignored }
            switch event.key {
            case .escape:
                closeMenu()
                return handled
            case .enter, .arrowDown, .arrowUp:
                let hits = KnobTree.groupHits(groups, query: groupEdit.text)
                if hits.isEmpty {
                    if event.key == .enter { closeMenu() }
                    return handled
                }
                let current = min(max(0, cursor), hits.count - 1)
                if event.key == .enter {
                    return KnobMenuOutcome(handled: true, scrollTo: pickHit(groups, hit: hits[current]))
                }
                let next = (current + (event.key == .arrowDown ? 1 : -1) + hits.count) % hits.count
                menuHover(next)
                hoverGroup = groups[hits[next].groupIndex].name
                return KnobMenuOutcome(handled: true, scrollTo: "knobs-group-hit-\(next)")
            default: return ignored
            }
        case let .choice(_, name, cursor):
            guard let (gi, ki) = choiceLocation(groups) else { closeMenu(); return ignored }
            let knob = groups[gi].knobs[ki], n = knob.labels.count
            let current = min(max(0, cursor), n - 1)
            switch event.key {
            case .escape: closeMenu()
            case .arrowUp, .arrowDown:
                let next = (current + (event.key == .arrowDown ? 1 : -1) + n) % n
                menuHover(next)
                hover(name, option: next)
                return KnobMenuOutcome(handled: true, scrollTo: "knobs-opt-\(next)")
            case .enter, .text(" "):
                change(knob, Float(current))
                closeMenu()
            case .text(let digit):
                guard let index = Self.optionNumber(digit) else { return ignored }
                if index < n {
                    change(knob, Float(index))
                    closeMenu()
                }
            default: return ignored
            }
            return handled
        }
    }

    mutating func handleMenuKey(_ groups: [KnobGroup], event: KeyEvent, tx: inout Tx) -> Bool {
        if !isComposing, groups.count > 1, let back = RuneKnobs.groupStepChord(event, tx: tx),
           stepGroup(groups, back: back) {
            tx.instant()
            return true
        }
        let result = menuKey(groups, event: event)
        if result.handled {
            tx.instant()
            if let target = result.scrollTo { tx.scrollIntoView(target) }
        }
        return result.handled
    }
}
