#if os(Linux)
/// Main-loop state for a global menu and its in-window fallback.
final class LinuxApplicationMenu<State> {
    private let shared: AppShared<State>
    private let applicationTitle: String
    let fitsContentHeight: Bool
    private var snapshot: DesktopMenuSnapshot?
    private let global = LinuxGlobalMenu()
    private(set) var exported = false
    private(set) var activeSection: Int?
    private(set) var activeItem: Int?
    private(set) var activePath: [Int] = []
    weak var runtime: Runtime<State>?

    private var returnFocusKey: String?
    private var returnFocusPath: String?
    private var needsFocusUpdate = false
    private var followsPointer = true

    init(shared: AppShared<State>, title: String, fitsContentHeight: Bool = false) {
        self.shared = shared
        self.applicationTitle = title
        self.fitsContentHeight = fitsContentHeight
    }

    var sections: [DesktopMenuSection] { exported ? [] : (snapshot?.sections ?? []) }
    var revision: UInt64 { snapshot?.revision ?? 0 }

    func attach(to window: OpaquePointer) {
        global.attach(window)
        let current = AppMenuBridge.snapshot(for: shared)
        global.update(current.items, revision: current.revision)
        pollNative()
    }

    func detach() {
        global.detach()
        applyExportState(LinuxMenuExportState())
    }

    func pollNative() {
        let state = global.poll { id, revision in
            _ = AppMenuBridge.fireIfCurrent(id: id, revision: revision, for: shared)
        }
        applyExportState(state)
    }

    func applyExportState(_ state: LinuxMenuExportState) {
        guard exported != state.isExported else { return }
        dismiss()
        exported = state.isExported
        runtime?.setHasNativeMenubar(exported)
    }

    func refresh() {
        let current = AppMenuBridge.snapshot(for: shared)
        guard current.revision != snapshot?.revision else { return }
        let update = DesktopMenuSnapshot(revision: current.revision, items: current.items,
                                         applicationTitle: applicationTitle)
        let oldSection = activeSection.map { sections[$0] }
        let oldItem = activeItem.map { activeEntries[$0].id }
        var oldPath: [String] = []
        if let oldSection {
            var children = oldSection.items
            for row in activePath {
                oldPath.append(children[row].id)
                children = children[row].submenu ?? []
            }
        }
        snapshot = update
        if let oldSection {
            if let section = sections.firstIndex(where: { $0.title == oldSection.title }) {
                select(section: section)
                for key in oldPath {
                    let children = activeEntries
                    guard let index = children.firstIndex(where: { $0.enabled && $0.submenu != nil && $0.id == key }) else { break }
                    activePath.append(index)
                    activeItem = selectableItems.first
                }
                if let oldItem, let index = selectableItems.first(where: { activeEntries[$0].id == oldItem }) {
                    activeItem = index
                }
            } else {
                dismiss()
            }
        }
        global.update(current.items, revision: current.revision)
        pollNative()
        runtime?.markNeedsCommit()
    }

    /// Save the app's keyboard target before a pointer press focuses the menu trigger.
    func rememberFocus() {
        guard activeSection == nil else { return }
        if let key = runtime?.focusedKey, sections.indices.contains(where: { Self.sectionKey($0) == key }) { return }
        returnFocusKey = runtime?.focusedKey
        returnFocusPath = runtime?.focusedPath
    }

    private func entries(at path: [Int]) -> [DesktopMenuEntry] {
        guard let section = activeSection, activePath.starts(with: path) else { return [] }
        var items = sections[section].items
        for index in path {
            guard items.indices.contains(index), items[index].enabled, let submenu = items[index].submenu else { return [] }
            items = submenu
        }
        return items
    }

    private var activeEntries: [DesktopMenuEntry] { entries(at: activePath) }

    private var selectableItems: [Int] {
        let items = activeEntries
        return items.indices.filter { items[$0].enabled && !items[$0].isSeparator }
    }

    private func selectionChanged() {
        needsFocusUpdate = true
        runtime?.markNeedsCommit()
    }

    private func select(section: Int) {
        activeSection = section
        activePath = []
        activeItem = selectableItems.first
        selectionChanged()
    }

    func toggle(section: Int) {
        guard sections.indices.contains(section) else { return }
        if activeSection == section {
            dismiss()
        } else {
            rememberFocus()
            select(section: section)
        }
    }

    func hover(section: Int) {
        guard followsPointer, activeSection != nil, activeSection != section, sections.indices.contains(section) else { return }
        select(section: section)
    }

    func hover(item: Int, path: [Int] = [], revision expected: UInt64? = nil) {
        guard followsPointer, expected == nil || expected == revision else { return }
        let children = entries(at: path)
        guard children.indices.contains(item), children[item].enabled, !children[item].isSeparator else { return }
        let next = path + [item]
        if activePath.starts(with: next) { return }
        if children[item].submenu != nil {
            activePath = next
            activeItem = nil
            selectionChanged()
        } else if activePath != path || activeItem != item {
            activePath = path
            activeItem = item
            selectionChanged()
        }
    }

    // Layout can place a new menu row underneath a stationary pointer. Keep
    // the keyboard selection until the user actually moves the pointer.
    func pointerMoved() {
        followsPointer = true
    }

    private func select(item: Int) {
        guard activeItem != item, selectableItems.contains(item) else { return }
        activeItem = item
        selectionChanged()
    }

    func dismiss() {
        guard activeSection != nil else { return }
        activeSection = nil
        activePath = []
        activeItem = nil
        selectionChanged()
    }

    func applyFocus(at time: Double) {
        guard needsFocusUpdate, let runtime else { return }
        needsFocusUpdate = false
        let section = activeSection
        let row = activeItem.map { Self.rowKey(activeEntries[$0], path: activePath, index: $0) }
        let list = section.map { Self.listKey($0, path: activePath) }
        let target = row ?? section.map(Self.sectionKey) ?? returnFocusKey
        // An app can focus an unnamed control. Its runtime path still identifies
        // that control when the popup closes and its subtree stays mounted.
        if section == nil, target == nil, let path = returnFocusPath,
           let index = runtime.a11yTargetIndex(path), runtime.canFocusIndex(index), runtime.a11yAllowed(index) {
            runtime.setFocus(path: path, keyboard: true, at: time)
            return
        }
        runtime.update(at: time) { _, tx in
            if let target {
                if let section {
                    tx.focusWhenShown(target, ring: true)
                    tx.scrollIntoViewIn(Self.barKey, Self.sectionKey(section))
                    if let row, let list { tx.scrollIntoViewIn(list, row) }
                } else {
                    tx.focus(target)
                }
            } else {
                tx.blur()
            }
        }
    }

    func activate(section: Int, item: Int, revision expected: UInt64, path: [Int] = []) {
        guard expected == revision, section == activeSection else { return }
        let children = entries(at: path)
        guard children.indices.contains(item) else { return }
        let entry = children[item]
        guard entry.enabled, !entry.isSeparator else { return }
        if entry.submenu != nil {
            activePath = path + [item]
            activeItem = selectableItems.first
            selectionChanged()
            return
        }
        dismiss()
        _ = AppMenuBridge.fireIfCurrent(id: entry.id, revision: expected, for: shared)
    }

    func matching(_ event: KeyEvent) -> DesktopMenuEntry? {
        matching(physical: nil, logical: event, mods: event.mods)
    }

    func matching(physical: PhysicalKeyCode?, logical: KeyEvent?, mods: Mods) -> DesktopMenuEntry? {
        if exported { return global.model.matching(physical: physical, logical: logical, mods: mods) }
        return logical.flatMap { snapshot?.matching($0, on: .linux) }
    }

    @discardableResult
    func fire(_ entry: DesktopMenuEntry, revision expected: UInt64) -> Bool {
        let accepted = AppMenuBridge.fireIfCurrent(id: entry.id, revision: expected, for: shared)
        if accepted { dismiss() }
        return accepted
    }

    /// F10 or Alt plus a section's initial opens the menu. Once open, keyboard
    /// navigation stays in the menu until an item fires or the user dismisses it.
    func navigate(_ event: KeyEvent) -> Bool {
        guard !sections.isEmpty else { return false }
        if event.key == .f(10), event.mods == .none {
            followsPointer = false
            if activeSection == nil { toggle(section: 0) } else { dismiss() }
            return true
        }
        if event.mods.alt && !event.mods.ctrl && !event.mods.logo,
           case let .text(letter) = event.key, letter.count == 1,
           let section = sections.firstIndex(where: { $0.accessKey?.lowercased() == letter.lowercased() })
               ?? sections.firstIndex(where: { $0.accessKey == nil && $0.title.lowercased().hasPrefix(letter.lowercased()) }) {
            followsPointer = false
            if activeSection != section { toggle(section: section) }
            return true
        }
        guard let section = activeSection, !event.mods.ctrl, !event.mods.logo, !event.mods.alt else { return false }
        followsPointer = false
        let items = selectableItems
        let children = activeEntries
        if case .text(let letter) = event.key, letter.count == 1,
           let index = items.first(where: { children[$0].accessKey?.lowercased() == letter.lowercased() }) {
            activate(section: section, item: index, revision: revision, path: activePath)
            return true
        }
        switch event.key {
        case .arrowLeft, .arrowRight:
            let opens = event.key == (RuneLabels.shared.isRTL ? Key.arrowLeft : .arrowRight)
            if opens, let activeItem, children[activeItem].submenu != nil {
                activate(section: section, item: activeItem, revision: revision, path: activePath)
                return true
            }
            if !opens, let previous = activePath.popLast() {
                activeItem = previous
                selectionChanged()
                return true
            }
            let step = event.key == .arrowLeft ? -1 : 1
            select(section: (section + step + sections.count) % sections.count)
        case .arrowUp, .arrowDown:
            guard !items.isEmpty else { return true }
            let step = event.key == .arrowUp ? -1 : 1
            let index = activeItem.flatMap { items.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
            select(item: items[(index + step + items.count) % items.count])
        case .home:
            if let first = items.first { select(item: first) }
        case .end:
            if let last = items.last { select(item: last) }
        case .enter, .space:
            if let item = activeItem ?? items.first {
                activate(section: section, item: item, revision: revision, path: activePath)
            }
        case .escape, .tab:
            if event.key == .escape, let previous = activePath.popLast() {
                activeItem = previous
                selectionChanged()
            } else {
                dismiss()
            }
        case .text(let letter) where letter.count == 1:
            let start = activeItem.flatMap { items.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            for i in items.indices {
                let index = items[(start + i) % items.count]
                if children[index].title.lowercased().hasPrefix(letter.lowercased()) {
                    select(item: index)
                    break
                }
            }
        default: return false
        }
        return true
    }
}
#endif
