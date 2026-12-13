import Foundation

/// The visible menu bar at a single revision. Actions stay with the app that owns them.
struct DesktopMenuSnapshot: Sendable {
    let revision: UInt64
    let sections: [DesktopMenuSection]

    init<State>(revision: UInt64, items: [NativeMenuItem<State>], applicationTitle: String) {
        self.revision = revision
        let appTitle = applicationTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Application" : applicationTitle
        var titles = [appTitle]
        var groups: [String: [NativeMenuItem<State>]] = [:]
        for item in items {
            let title: String
            switch item.location {
            case .app: title = appTitle
            case .named(let name): title = name
            case .dock: continue
            }
            if title != appTitle && groups[title] == nil {
                titles.insert(title, at: StandardMenuItem.topIndex(name: title, tops: titles))
            }
            groups[title, default: []].append(item)
        }
        sections = titles.compactMap { title in
            guard let items = groups[title] else { return nil }
            return DesktopMenuSection(title: title, items: items)
        }
    }

    func matching(_ event: KeyEvent, on platform: KeyPlatform = .current) -> DesktopMenuEntry? {
        func find(in list: [DesktopMenuEntry]) -> DesktopMenuEntry? {
            for item in list {
                guard item.enabled, !item.isSeparator else { continue }
                if let sub = item.submenu {
                    if let nested = find(in: sub) { return nested }
                } else if item.accelerator?.matches(event, on: platform) == true {
                    return item
                }
            }
            return nil
        }
        for section in sections {
            if let hit = find(in: section.items) { return hit }
        }
        return nil
    }
}

struct DesktopMenuSection: Sendable {
    let title: String
    let accessKey: Character?
    let items: [DesktopMenuEntry]

    fileprivate init<State>(title: String, items: [NativeMenuItem<State>]) {
        self.title = title
        self.accessKey = items.lazy.compactMap { $0.menuAccessKeyChar }.first
        self.items = NativeMenuValidator.orderEntries(items).map(DesktopMenuEntry.init)
    }
}

struct DesktopMenuEntry: Sendable {
    let id: String
    let title: String
    let accessKey: Character?
    let isSeparator: Bool
    let isAlternate: Bool
    let checked: Bool
    let enabled: Bool
    let keysFirst: Bool
    let accelerator: Chord?
    let submenu: [DesktopMenuEntry]?

    fileprivate init<State>(_ item: NativeMenuItem<State>) {
        id = item.id
        title = item.title
        accessKey = item.accessKeyChar
        isSeparator = item.isSeparator
        isAlternate = item.isAlternate
        checked = item.checked
        enabled = item.enabled
        keysFirst = item.keysFirst
        accelerator = (item.isSeparator || item.submenuItems != nil) ? nil : item.keyEquivalent.flatMap(Chord.init(parsing:))
        submenu = item.submenuItems.map { NativeMenuValidator.orderEntries($0).map(DesktopMenuEntry.init) }
    }
}
