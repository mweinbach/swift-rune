import Foundation
import Testing
@testable import Rune

@Suite("Tray menu models and event routing")
struct TrayMenuParityTests {
    typealias Item = TrayItem

    @Test func shortcutWrappersRemainCanonicalAcrossCheckAndEnableMutations() throws {
        let first = try ParsedShortcut.parseOn("ctrl+shift+o", platform: .windows)
        let second = try ParsedShortcut.parseOn("alt+f4", platform: .windows)
        let action = Item.action(id: "a", label: "Action")
        let check = Item.check(id: "a", label: "Action", checked: true, enabled: false)
        #expect(action.keyEquivalent(first).checked(true).enabled(false) == check.keyEquivalent(first))
        #expect(check.keyEquivalent(first).checked(false).enabled(true) ==
                Item.check(id: "a", label: "Action", checked: false).keyEquivalent(first))
        let nested = Item.keyEquivalent(item: action.keyEquivalent(second), shortcut: first)
        #expect(nested.keyEquivalentShortcut == first)
        #expect(nested.keyEquivalent(second) == action.keyEquivalent(second))
        for plain in [Item.separator, Item.submenu("Header", [action])] {
            #expect(plain.keyEquivalent(first) == plain)
            #expect(plain.checked(true) == plain)
            #expect(Item.keyEquivalent(item: plain, shortcut: first).keyEquivalentShortcut == nil)
        }
        #expect(TrayLabelFormatting.win32MenuLabel("A&B\tC\0", shortcut: first) == "A&&B C\tCtrl+Shift+O")
        #expect(TrayLabelFormatting.win32MenuLabel("Help", shortcut: nil) == "Help")
    }

    @Test func printScreenAliasesRoundTripAsStandaloneGlobalBindings() throws {
        for spelling in ["printscreen", "print", "PRINT", "PrtSc", "PrintScreen"] {
            let shortcut = try ParsedShortcut.parseOn(spelling, platform: .linux)
            #expect(shortcut.physicalKey == .printScreen)
            #expect(shortcut.description == "printscreen")
            #expect(shortcut.hasBindingModifier)
            try shortcut.requireModifier(on: .linux)
            #expect(shortcut.menuKeycaps(on: .windows) == ["Print Screen"])
        }
        let shifted = try ParsedShortcut.fromPhysicalKey(.printScreen, mods: Mods(shift: true), platform: .linux)
        #expect(try shifted == ParsedShortcut.parseOn("shift+PrtSc", platform: .linux))
        #expect(shifted.description == "shift+printscreen")
        #expect(shifted.hasBindingModifier)
        try shifted.requireModifier(on: .linux)
        #expect(TrayLabelFormatting.dbusMenuShortcut(shifted) == [["Shift", "Print"]])
    }

    @Test func acceleratorsSerializeAsDBusKeySequences() throws {
        let cases = [
            "mod+q": ["Control", "q"], "mod+comma": ["Control", "comma"],
            "ctrl+alt+shift+super+s": ["Control", "Alt", "Shift", "Super", "s"],
            "alt+f4": ["Alt", "F4"], "shift+enter": ["Shift", "Return"],
            "ctrl+pageup": ["Control", "Prior"], "ctrl+pagedown": ["Control", "Next"],
            "ctrl+backspace": ["Control", "BackSpace"], "ctrl+left": ["Control", "Left"],
            "ctrl+space": ["Control", "space"], "ctrl+quote": ["Control", "apostrophe"],
            "ctrl+backquote": ["Control", "grave"], "printscreen": ["Print"],
        ]
        for (spec, expected) in cases {
            let shortcut = try ParsedShortcut.parseOn(spec, platform: .linux)
            #expect(TrayLabelFormatting.dbusMenuShortcut(shortcut) == [expected])
        }
    }

    @Test func enabledStateAndShortcutsFollowTheWholeSubmenuPath() throws {
        let accelerator = try ParsedShortcut.parseOn("mod+x", platform: .linux)
        let leaf = Item.check(id: "leaf", label: "One_Two", checked: true).keyEquivalent(accelerator)
        let child = Item.submenu("A", [.submenu("B", [.separator, leaf])])
        var tree = DbusMenuModel(items: [child.enabled(false), leaf])
        #expect(tree.revision == 1)
        #expect(tree.ids == [1, 2, 3, 4, 5])
        #expect(tree.children(of: 0) == [1, 5])
        #expect(tree.children(of: 1) == [2])
        #expect(tree.children(of: 2) == [3, 4])
        #expect(tree.children(of: -9).isEmpty)
        for id in Int32(0)...4 { #expect(tree.actionId(for: id) == nil) }
        #expect(tree.actionId(for: 5) == "leaf")
        let root = Dictionary(uniqueKeysWithValues: tree.properties(for: 0))
        #expect(root == ["children-display": .string("submenu")])
        let middle = Dictionary(uniqueKeysWithValues: tree.properties(for: 2))
        #expect(middle["children-display"] == .string("submenu"))
        #expect(middle["enabled"] == .bool(false))
        let props = Dictionary(uniqueKeysWithValues: tree.properties(for: 4))
        #expect(props["label"] == .string("One__Two"))
        #expect(props["enabled"] == .bool(false))
        #expect(props["toggle-state"] == .int(1))
        #expect(props["shortcut"] == .shortcut([["Control", "x"]]))
        #expect(tree.properties(for: 100).isEmpty)
        let updated = tree.update([child, leaf])
        #expect(updated && tree.revision == 2)
        #expect(tree.actionId(for: 4) == "leaf")
        let unchanged = tree.update([child, leaf])
        #expect(!unchanged && tree.revision == 2)
    }

    @Test func persistentIDsCannotAliasMovedActionsNewKindsOrRemovedEntries() {
        let a = Item.action(id: "a", label: "A")
        let b = Item.action(id: "b", label: "B")
        var tree = DbusMenuModel(items: [.submenu("File", [a, b, a]), a, .separator])
        #expect(tree.ids == [1, 2, 3, 4, 5, 6])
        tree.update([a, .separator, .submenu("File", [b, a, .action(id: "a", label: "Renamed")])])
        #expect(tree.ids == [5, 6, 1, 3, 2, 4])
        tree.update([.submenu("Edit", [a, b]), a.checked(true)])
        #expect(tree.ids == [7, 8, 9, 10])
        for id in Int32(1)...6 { #expect(tree.properties(for: id).isEmpty) }
        #expect(tree.actionId(for: 8) == "a")
        #expect(tree.actionId(for: 9) == "b")
        #expect(tree.actionId(for: 10) == "a")
        tree.update([])
        let unchanged = tree.update([])
        #expect(!unchanged && tree.revision == 4 && tree.isEmpty)
    }

    @Test func recursionStopsBeforeTheSeventeenthDescendant() {
        var item = Item.action(id: "hidden", label: "Hidden")
        for _ in 0..<48 { item = .submenu("Branch", [item]) }
        let tree = DbusMenuModel(items: [item])
        #expect(tree.ids.count == 17)
        #expect(tree.children(of: 17).isEmpty)
        #expect(tree.ids.compactMap { tree.actionId(for: $0) }.isEmpty)
    }

    @Test func menuPolicyHonorsEmptyMenusAndDoesNotChangeExplicitTooltip() {
        let spec = TraySpec(id: "rune", title: "Test").iconName("info").acceptFileDrops().menuOnPrimaryClick()
        #expect(spec.acceptFileDrops && !spec.primaryOpensMenu)
        let full = spec.menu([.action(id: "quit", label: "Quit")])
        #expect(full.primaryOpensMenu && !full.menuOnPrimaryClick(false).primaryOpensMenu)
        let tray = Tray(spec: full)
        tray.setAccessibilityLabel("Accessible")
        #expect(tray.spec.resolvedTip == "Accessible")
        tray.setTooltip("Explicit")
        #expect(tray.spec.resolvedTip == "Explicit")
        #expect(tray.hostShown() == nil)
        tray.simulateEvent(.hostChanged(true))
        #expect(tray.hostShown() == true)
        tray.simulateEvent(.hostChanged(false))
        #expect(tray.hostShown() == false)
    }

    @Test func trayCoordinatesRejectOverflowAndEmptyPhysicalAreas() {
        func rect(x: Double = 0, w: Double = 16, primary: Double = 100, scale: Double = 1) -> [Int32]? {
            MacOSTrayLogic.screenRectToPhysical(x: x, y: 50, width: w, height: 12, primaryHeight: primary, scale: scale)
        }
        #expect(rect(x: -3.5, scale: 2) == [-7, 76, 32, 24])
        #expect(rect(x: Double.greatestFiniteMagnitude) == nil)
        #expect(rect(w: .infinity) == nil)
        #expect(rect(w: 0.1) == nil)
        #expect(rect(primary: 0) == nil)
        #expect(rect(scale: .nan) == nil)
    }
}
