import Foundation

#if os(macOS)
import AppKit
import ObjectiveC.runtime

/// Default macOS menu bar & standard Edit/Window menu installation (`native_menu/default_macos.rs`).
@MainActor
public enum RuneDefaultMacMenus {
    private static let standardTag: Int = 0x5255_4e45
    private static let appItemTag: Int = 0x5255_4e46
    internal static let aboutReplacementTag: Int = 0x5255_4e47
    private static let namedPrefix = "rune.menu."
    private static var pendingAppMenu: NSMenu?
    private static var hiddenStandardAbout: NSMenuItem?
    private static var barWait = MenuBarWait()
    internal static var isWaitingForBar: Bool { barWait.waits }
    private static var needsLaunchSettle = false

    /// App's display name for About / Hide / Quit (`CFBundleDisplayName` -> `CFBundleName` -> `processName`, `#1400`, `#1655`).
    public static func appName() -> String {
        if let info = Bundle.main.infoDictionary {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let val = info[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return val
                }
            }
        }
        return ProcessInfo.processInfo.processName
    }

    /// A regular app's menu can wait for the first frame. The opt-in
    /// is recorded even when false so an untouched default menu still
    /// receives the standard Edit and Window commands.
    static func prepareLaunch(_ app: NSApplication, activation: MacOSLaunchActivation, standard: Bool) {
        guard activation.policy == .regular else { return }
        if MacOSLaunchPolicy.waitsForMenu(activation: activation) {
            beginLaunchBarWait()
            barWait.standard(standard)
        } else {
            _ = ensure(app)
            if standard || isWinitDefault(app) { addStandardMenus(app) }
        }
    }

    /// If a window was already ordered in, AppKit missed the chance to put
    /// it in the Window menu. Preserve startup ordering among sibling windows.
    @discardableResult
    static func submittedFirstFrame(in window: NSWindow?) -> Bool {
        guard isWaitingForBar else { return false }
        let app = NSApplication.shared
        endLaunchBarWait(app)
        if let window, window.isVisible, !window.isExcludedFromWindowsMenu {
            app.changeWindowsItem(window, title: window.title, filename: false)
        }
        return true
    }

    /// A hidden launch or a first frame held for a drawable still owes the
    /// app a menu. Finish after the launch callbacks have run this turn.
    static func finishLaunch() {
        DispatchQueue.main.async {
            endLaunchBarWait()
            settleAfterLaunch()
        }
    }

    /// Discard an unclaimed wait on an early error in an embedded application.
    static func cancelLaunch() {
        _ = barWait.end()
        needsLaunchSettle = false
    }

    /// Defers menu-bar creation during launch until the first frame is submitted (`bar_wait.rs`, `#1717`).
    public static func beginLaunchBarWait() {
        barWait.begin()
    }

    /// Finishes the deferred launch bar wait and installs owed standard menus once (`#1717`).
    public static func endLaunchBarWait(_ app: NSApplication = .shared) {
        guard let owed = barWait.end() else { return }
        _ = ensure(app)
        if let optIn = owed.standard, optIn || isWinitDefault(app) {
            addStandardMenus(app)
        }
        needsLaunchSettle = true
    }

    /// Re-syncs standard menus once AppKit finishes launching (picking up AutoFill / Dictation / Emoji items, `#1671`).
    public static func settleAfterLaunch(_ app: NSApplication = .shared) {
        guard needsLaunchSettle else { return }
        needsLaunchSettle = false
        syncStandard(app)
    }

    /// Preserves any existing menu bar, or installs the default macOS app menu ending in ⌘Q.
    @discardableResult
    public static func ensure(_ app: NSApplication = .shared) -> NSMenu {
        if isWaitingForBar { endLaunchBarWait(app) }
        if let root = app.mainMenu {
            return root
        }
        let root = emptyRoot(app)
        if let appMenu = pendingAppMenu {
            pendingAppMenu = nil
            addAppItems(app: app, to: appMenu)
        }
        syncStandard(app)
        return root
    }

    /// Populates a deferred app menu when an accessory app promotes to regular.
    public static func promote(_ app: NSApplication = .shared) {
        _ = ensure(app)
        if let appMenu = pendingAppMenu {
            pendingAppMenu = nil
            addAppItems(app: app, to: appMenu)
        }
        syncStandard(app)
    }

    /// Creates a menu bar whose first item holds an empty app menu stored in `pendingAppMenu`.
    public static func emptyRoot(_ app: NSApplication = .shared) -> NSMenu {
        let root = NSMenu()
        let top = NSMenuItem()
        let appMenu = NSMenu()
        top.submenu = appMenu
        root.addItem(top)
        app.mainMenu = root
        pendingAppMenu = appMenu
        return root
    }

    /// Installs the standard Edit and Window menus into `app.mainMenu`, preserving existing items,
    /// registering `app.windowsMenu` (`#1400`), adding Zoom & Bring All to Front (`#1420`),
    /// and trailing Edit with Start Dictation / Emoji & Symbols (`#1414`).
    public static func addStandardMenus(_ app: NSApplication = .shared) {
        if barWait.standard(true) { return }
        let root = app.mainMenu ?? emptyRoot(app)
        var editMenu: NSMenu?
        var windowMenu: NSMenu?
        for standard in StandardMenuItem.items {
            let menu = findOrCreateTop(root: root, name: standard.menu).1
            if standard.menu == "Edit" { editMenu = menu }
            if standard.menu == "Window" { windowMenu = menu }
            let action = Selector(standard.action)
            let alreadyExists = menu.items.contains { $0.action == action }
            if alreadyExists { continue }
            if standard.separatorBefore && menu.numberOfItems > 0 {
                menu.addItem(.separator())
            }
            let title = RuneLabels.shared.label(for: standard.label)
            let keyStr = standard.hasKeyEquivalent ? String(standard.key) : ""
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: keyStr)
            if standard.hasKeyEquivalent {
                var flags: NSEvent.ModifierFlags = [.command]
                if standard.shift { flags.insert(.shift) }
                entry.keyEquivalentModifierMask = flags
            }
            entry.tag = standardTag
            menu.addItem(entry)
        }
        if let windowMenu, app.windowsMenu == nil {
            app.windowsMenu = windowMenu
        }
        if let editMenu {
            ensureEditSystemItems(in: editMenu)
        }
        syncStandard(app)
    }

    /// Ensures the Edit menu ends with macOS's standard Start Dictation and Emoji & Symbols items (`#1414`).
    private static func ensureEditSystemItems(in editMenu: NSMenu) {
        let dictationSel = NSSelectorFromString("startDictation:")
        let emojiSel = NSSelectorFromString("orderFrontCharacterPalette:")
        let hasDictation = editMenu.items.contains { $0.action == dictationSel }
        let hasEmoji = editMenu.items.contains { $0.action == emojiSel }
        if !hasDictation && !hasEmoji && editMenu.numberOfItems > 0 {
            editMenu.addItem(.separator())
        }
        if !hasDictation {
            let dictation = NSMenuItem(title: "Start Dictation…", action: dictationSel, keyEquivalent: "")
            dictation.tag = standardTag
            editMenu.addItem(dictation)
        }
        if !hasEmoji {
            let emoji = NSMenuItem(title: "Emoji & Symbols", action: emojiSel, keyEquivalent: " ")
            emoji.keyEquivalentModifierMask = [.command, .control]
            emoji.tag = standardTag
            editMenu.addItem(emoji)
        }
    }

    /// Hides the standard About item when replaced by `MenuItem.about`, or restores it when cleared (`#1904`).
    internal static func syncAboutReplacement(_ app: NSApplication = .shared) {
        guard let appMenu = app.mainMenu?.items.first?.submenu else { return }
        let hasCustomAbout = appMenu.items.contains { $0.tag == aboutReplacementTag }
        if hasCustomAbout {
            if hiddenStandardAbout == nil,
               let stdAbout = appMenu.items.first(where: {
                   $0.tag != aboutReplacementTag && $0.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
               }) {
                stdAbout.isHidden = true
                hiddenStandardAbout = stdAbout
            }
        } else if let stdAbout = hiddenStandardAbout {
            stdAbout.isHidden = false
            hiddenStandardAbout = nil
        }
    }

    /// Recursively sets layout direction on `menu` and its submenus (#836 RTL).
    public static func setLayoutDirection(_ menu: NSMenu) {
        let dir: NSUserInterfaceLayoutDirection = RuneLabels.shared.isRTL ? .rightToLeft : .leftToRight
        menu.userInterfaceLayoutDirection = dir
        for entry in menu.items {
            if let sub = entry.submenu {
                setLayoutDirection(sub)
            }
        }
    }

    /// Retitles standard items, app menu items, and named menus Rune created with `RuneLabels.shared`.
    public static func relabel(_ app: NSApplication = .shared) {
        guard let root = app.mainMenu else { return }
        for (index, top) in root.items.enumerated() {
            guard let sub = top.submenu else { continue }
            if index == 0 {
                relabelAppItems(in: sub)
            }
            if let name = identifierName(top) {
                let title = RuneLabels.shared.label(for: .menu(name))
                top.title = title
                sub.title = title
            }
            for entry in sub.items where entry.tag == standardTag {
                if let action = entry.action, let standard = StandardMenuItem.byAction(NSStringFromSelector(action)) {
                    entry.title = RuneLabels.shared.label(for: standard.label)
                }
            }
        }
    }

    /// Executes `body` while standard equivalents are temporarily cleared so AppKit keeps custom claims.
    public static func adding(_ app: NSApplication = .shared, _ body: () -> Void) {
        setStandardKeys(app) { _ in false }
        body()
        syncStandard(app)
    }

    /// Restores key equivalents on standard items not claimed by custom items anywhere in the bar.
    public static func syncStandard(_ app: NSApplication = .shared) {
        syncAboutReplacement(app)
        var claimed = Set<StandardEquivalent>()
        if let root = app.mainMenu {
            for (idx, top) in root.items.enumerated() {
                if let sub = top.submenu {
                    collectClaims(in: sub, inAppMenu: idx == 0, into: &claimed)
                }
            }
        }
        setStandardKeys(app) { !claimed.contains($0) }
    }

    public static func topName(_ top: NSMenuItem) -> String {
        identifierName(top) ?? top.title
    }

    public static func isWinitDefault(_ app: NSApplication = .shared) -> Bool {
        guard let root = app.mainMenu else { return false }
        let actions: [String?] = root.items.first?.submenu?.items.map { item in
            item.action.map { NSStringFromSelector($0) }
        } ?? []
        return StandardMenuItem.isWinitDefault(topCount: root.numberOfItems, appMenuActions: actions)
    }

    @discardableResult
    public static func addTop(root: NSMenu, name: String) -> (NSMenuItem, NSMenu) {
        let tops = root.items.map { topName($0) }
        let title = RuneLabels.shared.label(for: .menu(name))
        let menu = NSMenu(title: title)
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.identifier = NSUserInterfaceItemIdentifier("\(namedPrefix)\(name)")
        entry.submenu = menu
        let index = StandardMenuItem.topIndex(name: name, tops: tops)
        root.insertItem(entry, at: index)
        return (entry, menu)
    }

    public static func removeTopIfEmpty(root: NSMenu, top: NSMenuItem) {
        let count = top.submenu?.numberOfItems ?? 0
        if count == 0 && root.index(of: top) >= 0 {
            root.removeItem(top)
        }
    }

    @discardableResult
    public static func findOrCreateTop(root: NSMenu, name: String) -> (NSMenuItem?, NSMenu) {
        if let existing = root.items.first(where: { topName($0) == name }), let sub = existing.submenu {
            return (nil, sub)
        }
        let (entry, sub) = addTop(root: root, name: name)
        return (entry, sub)
    }

    private static func identifierName(_ top: NSMenuItem) -> String? {
        guard let raw = top.identifier?.rawValue, raw.hasPrefix(namedPrefix) else { return nil }
        return String(raw.dropFirst(namedPrefix.count))
    }

    private static func addAppItems(app: NSApplication, to menu: NSMenu) {
        let servicesMenu = NSMenu()
        let servicesItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        servicesItem.submenu = servicesMenu

        let aboutItem = NSMenuItem(title: "", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let sep1 = NSMenuItem.separator()
        let hideItem = NSMenuItem(title: "", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: "", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.option, .command]
        let showAllItem = NSMenuItem(title: "", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        let sep2 = NSMenuItem.separator()
        // Added without "q" so promoting an accessory app never disturbs an existing custom ⌘Q item;
        // `syncStandard` assigns "q" when no other item claims ⌘Q (#1904).
        let quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")

        for entry in [aboutItem, sep1, servicesItem, hideItem, hideOthersItem, showAllItem, sep2, quitItem] {
            entry.tag = appItemTag
            menu.addItem(entry)
        }
        app.servicesMenu = servicesMenu
        relabelAppItems(in: menu)
    }

    private static func relabelAppItems(in menu: NSMenu) {
        let name = appName()
        let processSuffix = " \(ProcessInfo.processInfo.processName)"
        for entry in menu.items where entry.tag == appItemTag || entry.title.hasSuffix(processSuffix) {
            let label: RuneLabel?
            if let action = entry.action {
                switch NSStringFromSelector(action) {
                case "orderFrontStandardAboutPanel:": label = .about(name)
                case "hide:": label = .hide(name)
                case "hideOtherApplications:": label = .hideOthers
                case "unhideAllApplications:": label = .showAll
                case "terminate:": label = .quit(name)
                default: label = nil
                }
            } else if entry.tag == appItemTag && !entry.isSeparatorItem && entry.submenu != nil {
                label = .services
            } else {
                label = nil
            }
            if let label {
                entry.title = RuneLabels.shared.label(for: label)
            }
        }
    }

    private static func setStandardKeys(_ app: NSApplication, keep: (StandardEquivalent) -> Bool) {
        guard let root = app.mainMenu else { return }
        for (topIdx, top) in root.items.enumerated() {
            guard let sub = top.submenu else { continue }
            let inAppMenu = (topIdx == 0)
            for entry in sub.items {
                let actionName = entry.action.map { NSStringFromSelector($0) }
                if let yieldable = StandardMenuItem.yieldableEquivalent(
                    inAppMenu: inAppMenu,
                    isStandard: entry.tag == standardTag,
                    hasTarget: entry.target != nil,
                    action: actionName
                ) {
                    if keep(yieldable) {
                        entry.keyEquivalent = yieldable.key
                        var mask: NSEvent.ModifierFlags = []
                        if yieldable.cmd { mask.insert(.command) }
                        if yieldable.shift { mask.insert(.shift) }
                        if yieldable.alt { mask.insert(.option) }
                        if yieldable.ctrl { mask.insert(.control) }
                        entry.keyEquivalentModifierMask = mask
                    } else {
                        entry.keyEquivalent = ""
                    }
                }
            }
        }
    }

    private static func collectClaims(in menu: NSMenu, inAppMenu: Bool = false, into out: inout Set<StandardEquivalent>) {
        for entry in menu.items {
            let actionName = entry.action.map { NSStringFromSelector($0) }
            let isYieldable = StandardMenuItem.yieldableEquivalent(
                inAppMenu: inAppMenu,
                isStandard: entry.tag == standardTag,
                hasTarget: entry.target != nil,
                action: actionName
            ) != nil
            if !isYieldable {
                let flags = entry.keyEquivalentModifierMask
                if let eq = StandardEquivalent(
                    key: entry.keyEquivalent,
                    cmd: flags.contains(.command),
                    shift: flags.contains(.shift),
                    alt: flags.contains(.option),
                    ctrl: flags.contains(.control)
                ) {
                    out.insert(eq)
                }
            }
            if let sub = entry.submenu {
                collectClaims(in: sub, inAppMenu: false, into: &out)
            }
        }
    }
}

/// Bridges standard menu selectors (`copy:`, `performClose:`, etc.) and `keysFirst` custom items
/// into the active `Rune` view (`native_menu/standard_macos.rs`).
@MainActor
public enum RuneStandardMenuRouter {
    public typealias KeyEventDispatcher = @MainActor (KeyEvent) -> Bool
    public typealias NativeEventDispatcher = @MainActor (NSEvent) -> Bool

    private static var reenteringButton = false
    private static var activeNativeKeyDispatcher: (() -> NativeEventDispatcher?)?

    public static func setActiveKeyDispatcher(_ provider: (() -> NativeEventDispatcher?)?) {
        activeNativeKeyDispatcher = provider
    }

    /// Defers a `keysFirst` menu action when triggered by a `.keyDown` event so Rune handles it first.
    /// Returns `true` if deferred/consumed; returns `false` if no active view exists (run immediately).
    public static func deferKey(_ run: @escaping @MainActor () -> Void) -> Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else {
            return false
        }
        return deferEvent(event, run)
    }

    static func deferEvent(_ event: NSEvent, _ run: @escaping @MainActor () -> Void) -> Bool {
        guard let window = NSApp.keyWindow, !(window is NSPanel),
              event.windowNumber == 0 || event.windowNumber == window.windowNumber,
              let view = window.firstResponder as? any MacWindowInputView,
              let dispatch = activeNativeKeyDispatcher?() else { return false }
        if let client = view as? any NSTextInputClient, client.hasMarkedText() {
            view.inputContext?.discardMarkedText()
            client.unmarkText()
        }
        let handled = KeyFallback.$native.withValue(.menu) { dispatch(event) }
        if !handled {
            run()
        }
        return true
    }

    /// Routes a standard menu selector (Edit / Window) to the view first, then falls back to window button.
    public static func performStandardAction(
        selector: String,
        window: NSWindow?,
        dispatchKeyEvent: KeyEventDispatcher,
        dispatchNativeEvent: NativeEventDispatcher
    ) {
        guard !reenteringButton, let standard = StandardMenuItem.byAction(selector) else { return }

        let currentSnapshot: StandardKeyDown?
        let currentEvent = NSApp.currentEvent
        if let ev = currentEvent, ev.type == .keyDown {
            let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            currentSnapshot = StandardKeyDown(
                chars: ev.charactersIgnoringModifiers ?? "",
                cmd: flags.contains(.command),
                shift: flags.contains(.shift),
                alt: flags.contains(.option),
                ctrl: flags.contains(.control)
            )
        } else {
            currentSnapshot = nil
        }

        let hasButton: Bool
        switch standard.role {
        case .close:
            hasButton = window?.styleMask.contains(.closable) ?? false
        case .minimize:
            hasButton = window?.styleMask.contains(.miniaturizable) ?? false
        default:
            hasButton = false
        }

        let route = standard.route(hasButton: hasButton, current: currentSnapshot)
        let repeating = currentEvent?.type == .keyDown && currentEvent?.isARepeat == true
        let pending: KeyFallback? = route.thenButton && !repeating
            ? (standard.role == .close ? .close : .minimize) : nil
        let handled = KeyFallback.$native.withValue(pending) {
            if route.current, let ev = currentEvent { return dispatchNativeEvent(ev) }
            let mods = Mods(shift: standard.shift, ctrl: false, alt: false, cmd: true, logo: false)
            return dispatchKeyEvent(KeyEvent(key: .command(standard.key), mods: mods))
        }

        if !handled && pending != nil, let window {
            reenteringButton = true
            defer { reenteringButton = false }
            switch standard.role {
            case .close:
                window.performClose(nil)
            case .minimize:
                window.performMiniaturize(nil)
            default:
                break
            }
        }
    }
}

/// Target object attached to custom `NSMenuItem`s built by `RuneNativeMenuHost`.
@MainActor
public final class RuneNativeMenuTarget: NSObject {
    public let itemId: String
    public let isEnabledFlag: Bool
    public let keysFirst: Bool
    private let handler: @MainActor (String) -> Void

    public init(itemId: String, enabled: Bool, keysFirst: Bool, handler: @escaping @MainActor (String) -> Void) {
        self.itemId = itemId
        self.isEnabledFlag = enabled
        self.keysFirst = keysFirst
        self.handler = handler
        super.init()
    }

    @objc public func runeMenuAction(_ sender: NSMenuItem) {
        // AppKit's NSMenuItem target is non-retaining; keep self alive until the callback returns
        // even if the callback clears or replaces the menu snapshot (`native_menu/macos.rs`).
        withExtendedLifetime(self) {
            guard isEnabledFlag else { return }
            let id = itemId
            let cb = handler
            if keysFirst && RuneStandardMenuRouter.deferKey({ cb(id) }) {
                return
            }
            cb(id)
        }
    }

    internal func forwardRepeat(_ event: NSEvent) -> Bool {
        guard keysFirst, isEnabledFlag else { return false }
        let id = itemId, callback = handler
        return RuneStandardMenuRouter.deferEvent(event) { callback(id) }
    }

    @objc public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        isEnabledFlag
    }
}

/// Installs and replaces custom macOS menu snapshots and Dock menus (`native_menu/macos.rs`).
@MainActor
public final class RuneNativeMenuHost {
    public static let shared = RuneNativeMenuHost()

    private var entries: [(menu: NSMenu, item: NSMenuItem)] = []
    private var tops: [(root: NSMenu, top: NSMenuItem)] = []
    private var targets: [RuneNativeMenuTarget] = []
    private var repeats: MenuRepeatMonitor?
    private weak var owner: AnyObject?
    private var dockMenu: NSMenu?
    private var jumpMenu: NSMenu?
    private var jumpTargets: [RuneNativeMenuTarget] = []
    private var dockHookedClassName: String?

    public init() {}

    private static func clearItemTargets(_ item: NSMenuItem) {
        item.target = nil
        item.action = nil
        if let sub = item.submenu {
            for child in sub.items { clearItemTargets(child) }
        }
    }

    private static func clearMenuTargets(_ menu: NSMenu) {
        for item in menu.items {
            clearItemTargets(item)
        }
    }

    internal func clear(ifOwnedBy runtime: AnyObject) {
        if owner === runtime { clear() }
    }

    public func clear() {
        repeats = nil
        owner = nil
        for pair in entries {
            Self.clearItemTargets(pair.item)
            pair.menu.removeItem(pair.item)
        }
        entries.removeAll()
        for topPair in tops {
            RuneDefaultMacMenus.removeTopIfEmpty(root: topPair.root, top: topPair.top)
        }
        tops.removeAll()
        if let oldDock = dockMenu {
            Self.clearMenuTargets(oldDock)
        }
        targets.removeAll()
        dockMenu = nil
        RuneDefaultMacMenus.syncStandard()
    }

    private func buildItem<State>(
        _ desc: NativeMenuItem<State>,
        onSelect: @escaping @MainActor (String) -> Void,
        newTargets: inout [RuneNativeMenuTarget]
    ) -> NSMenuItem {
        if desc.isSeparator {
            return NSMenuItem.separator()
        }
        if let children = desc.submenuItems {
            let item = NSMenuItem(title: desc.title, action: nil, keyEquivalent: "")
            item.isEnabled = desc.enabled
            item.isAlternate = desc.isAlternate
            let sub = NSMenu(title: desc.title)
            sub.autoenablesItems = false
            for child in NativeMenuValidator.orderEntries(children) {
                sub.addItem(buildItem(child, onSelect: onSelect, newTargets: &newTargets))
            }
            item.submenu = sub
            return item
        }
        let target = RuneNativeMenuTarget(
            itemId: desc.id,
            enabled: desc.enabled,
            keysFirst: desc.keysFirst,
            handler: onSelect
        )
        let item = NSMenuItem(
            title: desc.title,
            action: #selector(RuneNativeMenuTarget.runeMenuAction(_:)),
            keyEquivalent: ""
        )
        item.target = target
        item.isEnabled = desc.enabled
        item.state = desc.checked ? .on : .off
        item.isAlternate = desc.isAlternate
        if desc.replacesAbout {
            item.tag = RuneDefaultMacMenus.aboutReplacementTag
        }
        if let eqRaw = desc.keyEquivalent, let eq = MenuKeyEquivalent(parsing: eqRaw) {
            item.keyEquivalent = eq.key
            item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: eq.modifierMask)
        } else if let eqRaw = desc.keyEquivalent, !eqRaw.isEmpty {
            item.keyEquivalent = eqRaw
        }
        newTargets.append(target)
        return item
    }

    public func apply<State>(
        items: [NativeMenuItem<State>],
        owner: AnyObject? = nil,
        onSelect: @escaping @MainActor (String) -> Void
    ) throws {
        try NativeMenuValidator.validate(items)
        let app = NSApplication.shared
        if items.contains(where: { $0.location == .dock }) {
            try installDockHook(app)
        }

        // Prepare items, nested submenus, and targets before clearing the previous snapshot.
        var newTargets: [RuneNativeMenuTarget] = []
        var prepared: [(NativeMenuItem<State>, NSMenuItem)] = []
        prepared.reserveCapacity(items.count)
        for desc in items {
            let item = buildItem(desc, onSelect: onSelect, newTargets: &newTargets)
            prepared.append((desc, item))
        }

        clear()
        if items.contains(where: { $0.location != .dock }) {
            _ = RuneDefaultMacMenus.ensure(app)
        }
        RuneDefaultMacMenus.adding(app) {
            var lastAppItem: NSMenuItem?
            var hasCustomAbout = false
            var placed: [(String, NSMenuItem)] = []
            var chained: [(String, NSMenuItem)] = []

            for (desc, item) in prepared {
                let menu: NSMenu
                switch desc.location {
                case .dock:
                    let d = dockMenu ?? NSMenu()
                    dockMenu = d
                    menu = d
                case .app:
                    let root = RuneDefaultMacMenus.ensure(app)
                    if root.numberOfItems == 0 {
                        let (topEntry, sub) = RuneDefaultMacMenus.addTop(root: root, name: "Application")
                        tops.append((root, topEntry))
                        menu = sub
                    } else if let firstSub = root.items.first?.submenu {
                        menu = firstSub
                    } else {
                        let (topEntry, sub) = RuneDefaultMacMenus.addTop(root: root, name: "Application")
                        tops.append((root, topEntry))
                        menu = sub
                    }
                case .named(let name):
                    let root = RuneDefaultMacMenus.ensure(app)
                    if root.numberOfItems == 0 {
                        let (topEntry, _) = RuneDefaultMacMenus.addTop(root: root, name: "Application")
                        tops.append((root, topEntry))
                    }
                    let (newTop, sub) = RuneDefaultMacMenus.findOrCreateTop(root: root, name: name)
                    if let newTop {
                        tops.append((root, newTop))
                    }
                    menu = sub
                }

                if desc.replacesAbout {
                    menu.insertItem(item, at: 0)
                    hasCustomAbout = true
                } else if let anchor = desc.afterId, let idx = anchorIndex(in: menu, anchor: anchor, placed: placed, chained: chained) {
                    menu.insertItem(item, at: idx + 1)
                    chained.removeAll { $0.0 == anchor }
                    chained.append((anchor, item))
                } else if desc.location == .app {
                    let insertIndex: Int
                    if let prev = lastAppItem, menu.index(of: prev) >= 0 {
                        insertIndex = menu.index(of: prev) + 1
                    } else {
                        let firstIsAbout = hasCustomAbout
                            || menu.items.first?.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
                        insertIndex = firstIsAbout ? 1 : 0
                    }
                    menu.insertItem(item, at: insertIndex)
                    lastAppItem = item
                } else {
                    menu.addItem(item)
                }

                if !desc.isSeparator {
                    placed.append((desc.id, item))
                }
                entries.append((menu, item))
            }
        }
        targets = newTargets
        self.owner = owner
        let roots = prepared.compactMap { description, item in description.location == .dock ? nil : item }
        repeats = MenuRepeatMonitor(roots: roots)
        if let dockMenu { RuneDefaultMacMenus.setLayoutDirection(dockMenu) }

        if let root = app.mainMenu {
            for top in root.items {
                if let sub = top.submenu {
                    RuneDefaultMacMenus.setLayoutDirection(sub)
                }
            }
        }
    }

    public func setJumpMenu(_ list: JumpList, onArgument: @escaping @MainActor (String) -> Void) {
        let app = NSApplication.shared
        guard (try? installDockHook(app)) != nil else { return }
        let menu = NSMenu()
        var newTargets: [RuneNativeMenuTarget] = []

        func appendItem(_ title: String, argument: String?) {
            if let argument {
                let target = RuneNativeMenuTarget(itemId: argument, enabled: true, keysFirst: false, handler: onArgument)
                let item = NSMenuItem(title: title, action: #selector(RuneNativeMenuTarget.runeMenuAction(_:)), keyEquivalent: "")
                item.target = target
                newTargets.append(target)
                menu.addItem(item)
            } else {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        for task in list.tasks {
            appendItem(task.title, argument: task.argument)
        }
        for category in list.categories {
            if menu.numberOfItems > 0 {
                menu.addItem(.separator())
            }
            appendItem(category.name, argument: nil)
            for item in category.items {
                appendItem(item.title, argument: item.argument)
            }
        }

        let previousJumpMenu = jumpMenu
        jumpMenu = menu
        // AppKit's item targets are non-retaining and the Dock may still hold the replaced menu:
        // detach its items before releasing the previous targets (`native_menu/macos.rs`, `0d6f2445a`).
        if let previousJumpMenu {
            Self.clearMenuTargets(previousJumpMenu)
        }
        jumpTargets = newTargets
    }

    public func currentDockMenu() -> NSMenu? {
        dockMenu ?? jumpMenu
    }

    private func anchorIndex(
        in menu: NSMenu,
        anchor: String,
        placed: [(String, NSMenuItem)],
        chained: [(String, NSMenuItem)]
    ) -> Int? {
        for (a, item) in chained where a == anchor {
            let idx = menu.index(of: item)
            if idx >= 0 { return idx }
        }
        for (id, item) in placed where id == anchor {
            let idx = menu.index(of: item)
            if idx >= 0 { return idx }
        }
        return menu.items.firstIndex { item in
            guard let act = item.action else { return false }
            return NSStringFromSelector(act) == anchor
        }
    }

    private func installDockHook(_ app: NSApplication) throws {
        guard let delegate = app.delegate else {
            throw MenuError.backend("missing application delegate")
        }
        let cls: AnyClass = type(of: delegate)
        let clsName = NSStringFromClass(cls)
        if dockHookedClassName == clsName { return }
        let selector = #selector(NSApplicationDelegate.applicationDockMenu(_:))
        if (delegate as AnyObject).responds(to: selector) {
            throw MenuError.backend("application delegate already supplies a Dock menu")
        }
        let imp: @convention(block) (AnyObject, NSApplication) -> NSMenu? = { _, _ in
            nonisolated(unsafe) var menu: NSMenu?
            MainActor.assumeIsolated {
                menu = RuneNativeMenuHost.shared.currentDockMenu()
            }
            return menu
        }
        let blockImp = imp_implementationWithBlock(imp)
        guard class_addMethod(cls, selector, blockImp, "@@:@") else {
            throw MenuError.backend("could not install Dock menu hook")
        }
        dockHookedClassName = clsName
        app.delegate = delegate
    }
}
#endif
