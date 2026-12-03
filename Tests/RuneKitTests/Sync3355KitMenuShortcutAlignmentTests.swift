import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/overlays/menu/tests.rs` (upstream `2be4ff582`): menu shortcuts align
/// across checkable, plain, and submenu rows by reserving trailing 16 pt accessory columns.
@MainActor
@Suite("Sync 3355 Kit Menu Shortcut Alignment (upstream 2be4ff582)")
struct Sync3355KitMenuShortcutAlignmentTests {
    private static let testIcon = SVGIcon(viewBox: 16, body: #"<path d="M2 8H14" stroke="currentColor"/>"#)

    private func settled(
        size: (Float, Float),
        _ view: @escaping (Kit, inout [El<Int>]) -> El<Int>
    ) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(size.0, size.1), pixelScale: 1.0, systemDark: true) { _, _ in
            let k = Kit.neutral(dark: true)
            var layer: [El<Int>] = []
            let body = view(k, &layer)
            return root(body, layer)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        _ = rt.frame(at: 0.0)
        return rt
    }

    private func findKey(_ rt: Runtime<Int>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing element key `\(key)`")
    }

    private func findUnder(_ rt: Runtime<Int>, _ rowKey: String, _ childKey: String) throws -> ElementInfo? {
        let prefix = "\(try findKey(rt, rowKey).path)/"
        return rt.elements().first { !$0.exiting && $0.key == childKey && $0.path.hasPrefix(prefix) }
    }

    private func shortcutRight(_ rt: Runtime<Int>, _ rowKey: String) throws -> Float {
        let r = try #require(try findUnder(rt, rowKey, "shortcut"), "missing shortcut in `\(rowKey)`").rect
        return r[0] + r[2]
    }

    private func shortcutLeft(_ rt: Runtime<Int>, _ rowKey: String) throws -> Float {
        try #require(try findUnder(rt, rowKey, "shortcut"), "missing shortcut in `\(rowKey)`").rect[0]
    }

    @Test("mixed_checkable_plain_and_submenu_shortcuts_align_to_one_trailing_edge")
    func mixedCheckablePlainAndSubmenuShortcutsAlign() throws {
        let rt = settled(size: (640, 480)) { k, layer in
            let sub: [MenuBarEntry<Int>] = [.item(MenuItem("HTTP/2"))]
            let body = Menu<Int>("view")
                .trigger(text("View"))
                .item(MenuItem("Select All").key("select-all").shortcut("Ctrl+A"))
                .item(MenuItem("Show Hidden Files").key("hidden").shortcut("Ctrl+H").checked(true))
                .item(MenuItem("Word Wrap").key("wrap").shortcut("Alt+Z").checked(false))
                .item(MenuItem("Find").key("find").icon(Self.testIcon).shortcut("Ctrl+F"))
                .item(MenuItem("Format").key("format").description("Reformat file").shortcut("Ctrl+Shift+I"))
                .item(MenuItem("HTTP version").key("http").shortcut("HTTP/2").submenu(sub, open: false))
                .item(MenuItem("Refresh").key("refresh"))
                .open(true)
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(16.0).child(body)
        }
        let row = try findKey(rt, "select-all").rect
        // Compact row: pr(6) + trailing slot(16) + row gap(8) = 30 pt from row right edge.
        let expectedRight = row[0] + row[2] - 30.0
        for key in ["select-all", "hidden", "wrap", "find", "format", "http"] {
            let right = try shortcutRight(rt, key)
            #expect(abs(right - expectedRight) < 0.01, "shortcut in `\(key)` ended at x=\(right), expected \(expectedRight)")
        }

        // Check indicator, submenu chevron slot, and plain trailing slots share the same x column.
        let indX = try #require(try findUnder(rt, "hidden", "indicator")).rect[0]
        let wrapIndX = try #require(try findUnder(rt, "wrap", "indicator")).rect[0]
        let plainSlotX = try #require(try findUnder(rt, "select-all", "trailing-slot")).rect[0]
        let refreshSlotX = try #require(try findUnder(rt, "refresh", "trailing-slot")).rect[0]
        let chevronX = try #require(try findUnder(rt, "http", "chevron")).rect[0]
        #expect(abs(wrapIndX - indX) < 0.01)
        #expect(abs(plainSlotX - indX) < 0.01)
        #expect(abs(refreshSlotX - indX) < 0.01)
        #expect(abs(chevronX - indX) < 0.01)
    }

    @Test("standard_appearance_and_context_menu_align_shortcuts_across_mixed_items")
    func standardAppearanceAndContextMenuAlign() throws {
        let rt = settled(size: (720, 480)) { k, layer in
            let stdMenu = Menu<Int>("std")
                .standard()
                .trigger(text("Standard"))
                .item(MenuItem("Select All").key("std-plain").shortcut("Ctrl+A"))
                .item(MenuItem("Show Hidden").key("std-checked").shortcut("Ctrl+H").checked(true))
                .item(MenuItem("Export").key("std-sub").shortcut("Ctrl+E").submenu([.item(MenuItem("PDF"))], open: false))
                .open(true)
                .build(kit: k, layer: &layer)
            let press = PointerPress(window: Vec2(320, 20), local: Vec2(320, 20), elementSize: Vec2(200, 40))
            let ctxMenu = contextMenu("ctx", trigger: el().size(200.0, 40.0), at: press)
                .item(MenuItem("Select All").key("ctx-plain").shortcut("Ctrl+A"))
                .item(MenuItem("Show Hidden").key("ctx-checked").shortcut("Ctrl+H").checked(true))
                .item(MenuItem("Export").key("ctx-sub").shortcut("Ctrl+E").submenu([.item(MenuItem("PDF"))], open: false))
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(16.0).child(stdMenu).child(ctxMenu)
        }
        let stdRow = try findKey(rt, "std-plain").rect
        // Standard row: px(8) + trailing slot(16) + row gap(8) = 32 pt from row right edge.
        let stdExpected = stdRow[0] + stdRow[2] - 32.0
        for key in ["std-plain", "std-checked", "std-sub"] {
            let right = try shortcutRight(rt, key)
            #expect(abs(right - stdExpected) < 0.01, "standard shortcut in `\(key)` ended at x=\(right), expected \(stdExpected)")
        }

        let ctxRow = try findKey(rt, "ctx-plain").rect
        let ctxExpected = ctxRow[0] + ctxRow[2] - 30.0
        for key in ["ctx-plain", "ctx-checked", "ctx-sub"] {
            let right = try shortcutRight(rt, key)
            #expect(abs(right - ctxExpected) < 0.01, "context menu shortcut in `\(key)` ended at x=\(right), expected \(ctxExpected)")
        }
    }

    @Test("plain_menu_without_checks_or_submenus_reserves_no_trailing_slot")
    func plainMenuReservesNoTrailingSlot() throws {
        let rt = settled(size: (480, 320)) { k, layer in
            let body = Menu<Int>("edit")
                .trigger(text("Edit"))
                .item(MenuItem("Cut").key("cut").shortcut("Ctrl+X"))
                .item(MenuItem("Copy").key("copy").shortcut("Ctrl+C"))
                .item(MenuItem("Paste").key("paste").shortcut("Ctrl+V"))
                .open(true)
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(16.0).child(body)
        }
        let row = try findKey(rt, "cut").rect
        let expectedRight = row[0] + row[2] - 6.0
        for key in ["cut", "copy", "paste"] {
            #expect(try findUnder(rt, key, "trailing-slot") == nil, "plain menu must not add trailing-slot to `\(key)`")
            let right = try shortcutRight(rt, key)
            #expect(abs(right - expectedRight) < 0.01, "plain shortcut in `\(key)` ended at x=\(right), expected \(expectedRight)")
        }
    }

    @Test("nested_submenu_computes_its_own_trailing_slots_independently")
    func nestedSubmenuComputesOwnTrailingSlots() throws {
        let rt = settled(size: (800, 480)) { k, layer in
            let plainSub: [MenuBarEntry<Int>] = [
                .item(MenuItem("PDF").key("sub-pdf").shortcut("Ctrl+1")),
                .item(MenuItem("PNG").key("sub-png").shortcut("Ctrl+2")),
            ]
            let mixedSub: [MenuBarEntry<Int>] = [
                .item(MenuItem("HTTP/1.1").key("sub-h1").shortcut("1").checked(true)),
                .item(MenuItem("HTTP/2").key("sub-h2").shortcut("2")),
            ]
            let body = Menu<Int>("file")
                .trigger(text("File"))
                .item(MenuItem("Save").key("save").shortcut("Ctrl+S"))
                .item(MenuItem("Export").key("export").shortcut("Ctrl+E").submenu(plainSub, open: true))
                .item(MenuItem("Protocol").key("proto").submenu(mixedSub, open: true))
                .open(true)
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(16.0).child(body)
        }
        // Parent menu reserves 1 trailing slot for its submenu chevrons.
        let saveRow = try findKey(rt, "save").rect
        let parentExpected = saveRow[0] + saveRow[2] - 30.0
        #expect(abs(try shortcutRight(rt, "save") - parentExpected) < 0.01)
        #expect(abs(try shortcutRight(rt, "export") - parentExpected) < 0.01)

        // Plain submenu reserves 0 trailing slots.
        let pdfRow = try findKey(rt, "sub-pdf").rect
        let plainSubExpected = pdfRow[0] + pdfRow[2] - 6.0
        #expect(try findUnder(rt, "sub-pdf", "trailing-slot") == nil)
        #expect(abs(try shortcutRight(rt, "sub-pdf") - plainSubExpected) < 0.01)
        #expect(abs(try shortcutRight(rt, "sub-png") - plainSubExpected) < 0.01)

        // Mixed submenu reserves 1 trailing slot for its checked item.
        let h1Row = try findKey(rt, "sub-h1").rect
        let mixedSubExpected = h1Row[0] + h1Row[2] - 30.0
        #expect(abs(try shortcutRight(rt, "sub-h1") - mixedSubExpected) < 0.01)
        #expect(abs(try shortcutRight(rt, "sub-h2") - mixedSubExpected) < 0.01)
    }

    @Test("rtl_menu_aligns_shortcuts_at_physical_left_trailing_edge")
    func rtlMenuAlignsShortcutsAtPhysicalLeftEdge() throws {
        let rt = Runtime(state: 0, viewport: Vec2(640, 480), pixelScale: 1.0, systemDark: true) { _, _ in
            let k = Kit.neutral(dark: true)
            var layer: [El<Int>] = []
            let body = Menu<Int>("rtl-view")
                .trigger(text("View"))
                .item(MenuItem("Select All").key("select-all").shortcut("Ctrl+A"))
                .item(MenuItem("Show Hidden").key("hidden").shortcut("Ctrl+H").checked(true))
                .item(MenuItem("Find").key("find").icon(Self.testIcon).shortcut("Ctrl+F"))
                .item(MenuItem("More").key("more").shortcut("Ctrl+M").submenu([.item(MenuItem("Sub"))], open: false))
                .open(true)
                .build(kit: k, layer: &layer)
            return root(col().wFull().hFull().p(16.0).child(body), layer).dir(.rtl)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        _ = rt.frame(at: 0.0)
        let expectedLeft = try shortcutLeft(rt, "hidden")
        for key in ["select-all", "hidden", "find", "more"] {
            let left = try shortcutLeft(rt, key)
            #expect(abs(left - expectedLeft) < 0.01, "RTL shortcut in `\(key)` started at x=\(left), expected \(expectedLeft)")
        }
    }

    @Test("item_with_both_check_and_submenu_reserves_two_trailing_columns")
    func itemWithCheckAndSubmenuReservesTwoColumns() throws {
        let rt = settled(size: (640, 480)) { k, layer in
            let body = Menu<Int>("both")
                .trigger(text("Menu"))
                .item(MenuItem("Both").key("both-item").shortcut("Ctrl+1").checked(true).submenu([.item(MenuItem("Option"))], open: false))
                .item(MenuItem("Checked").key("checked-item").shortcut("Ctrl+2").checked(false))
                .item(MenuItem("Submenu").key("sub-item").shortcut("Ctrl+3").submenu([.item(MenuItem("Option"))], open: false))
                .item(MenuItem("Plain").key("plain-item").shortcut("Ctrl+4"))
                .open(true)
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(16.0).child(body)
        }
        let row = try findKey(rt, "both-item").rect
        // pr(6) + chevron(16) + gap(8) + indicator(16) + gap(8) = 54 pt from row right edge.
        let expectedRight = row[0] + row[2] - 54.0
        for key in ["both-item", "checked-item", "sub-item", "plain-item"] {
            let right = try shortcutRight(rt, key)
            #expect(abs(right - expectedRight) < 0.01, "two-column shortcut in `\(key)` ended at x=\(right), expected \(expectedRight)")
        }
    }

    @Test("narrow_clamped_menu_keeps_shortcuts_aligned_when_labels_truncate")
    func narrowClampedMenuKeepsShortcutsAligned() throws {
        let rt = settled(size: (210, 300)) { k, layer in
            let body = Menu<Int>("narrow")
                .trigger(text("View"))
                .item(
                    MenuItem("A very long plain menu item label that must truncate inside a narrow window")
                        .key("long-plain")
                        .shortcut("Ctrl+A")
                )
                .item(MenuItem("Show Hidden").key("hidden").shortcut("Ctrl+H").checked(true))
                .open(true)
                .build(kit: k, layer: &layer)
            return col().wFull().hFull().p(8.0).child(body)
        }
        let longLabel = try #require(try findUnder(rt, "long-plain", "label"))
        #expect(longLabel.textCut, "long plain label should truncate in a narrow window")
        let plainRight = try shortcutRight(rt, "long-plain")
        let checkedRight = try shortcutRight(rt, "hidden")
        #expect(abs(plainRight - checkedRight) < 0.01, "truncated plain shortcut (\(plainRight)) must align with checked shortcut (\(checkedRight))")
    }
}
