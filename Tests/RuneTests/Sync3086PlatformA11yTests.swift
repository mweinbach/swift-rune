import Foundation
import Testing
@testable import Rune
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

@Suite("Upstream sync 45e237552..1f3a96306 platform & a11y parity", .serialized)
@MainActor
struct Sync3086PlatformA11yTests {
    private func parseJSON(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    private func findJSON(_ v: [String: Any], _ key: String) -> [String: Any]? {
        if v["key"] as? String == key { return v }
        for c in (v["children"] as? [[String: Any]]) ?? [] {
            if let hit = findJSON(c, key) { return hit }
        }
        return nil
    }

    private func findNode(_ node: AccessibilityNode, _ id: String) -> AccessibilityNode? {
        if node.id == id { return node }
        for c in node.children {
            if let hit = findNode(c, id) { return hit }
        }
        return nil
    }

    private func jsonStates(_ v: [String: Any]?) -> [String] {
        (v?["states"] as? [String]) ?? []
    }

    // MARK: - 1. Accessibility (6ddc08e2e, a60a7bf0b, 31a9c8eab, fbbf715b5, 16b4a4114)

    @Test("6ddc08e2e: list items are named from content only when focused or selected")
    func listItemsAreNamedFromContentOnlyWhenFocusedOrSelected() {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(300, 220), systemDark: true) { _, _ in
            col().role(.list).children([
                row().key("doc").role(.listItem).children([
                    text("•"),
                    text("A point in a paper"),
                ]),
                row().key("nav").role(.listItem).focusable(true).children([
                    text("Charlie"),
                ]),
                row().key("sel").role(.listItem).focusSelected(true).children([
                    text("Selected row"),
                ]),
                row().key("named").role(.listItem).label("Given").children([
                    text("words"),
                ]),
            ])
        }
        for _ in 0..<2 { rt.frame(at: 0.0) }

        let root = rt.accessibilitySnapshot()
        let json = parseJSON(rt.accessibilityJSON())

        let docJSON = findJSON(json, "doc")
        let docNameIsNull = docJSON?["name"] == nil || docJSON?["name"] is NSNull
        #expect(docNameIsNull)
        let docChildren = (docJSON?["children"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(docChildren == ["•", "A point in a paper"])

        let docNode = findNode(root, "doc")
        #expect(docNode?.label == nil)

        #expect(findJSON(json, "nav")?["name"] as? String == "Charlie")
        #expect(findNode(root, "nav")?.label == "Charlie")

        #expect(findJSON(json, "sel")?["name"] as? String == "Selected row")
        #expect(findNode(root, "sel")?.label == "Selected row")

        #expect(findJSON(json, "named")?["name"] as? String == "Given")
        #expect(findNode(root, "named")?.label == "Given")
    }

    @Test("16b4a4114: El.checked on option and tab maps to selected instead of toggled")
    func optionAndTabCheckedMapToSelectedInsteadOfToggled() {
        struct Scene {
            var filesChecked: Bool
            var searchChecked: Bool
            var active: Int
        }

        let rt = Runtime(
            state: Scene(filesChecked: true, searchChecked: false, active: 1),
            viewport: Vec2(360, 420),
            systemDark: true
        ) { s, _ in
            col().wFull().gap(4).children([
                col().key("list").role(.listbox).label("Filters").multiselectable(true).focusGroup().children([
                    row().key("opt-files").role(.option).label("Files")
                        .checked(s.filesChecked)
                        .focusable(true)
                        .focusSelected(s.active == 0)
                        .size(160, 24),
                    row().key("opt-search").role(.option).label("Search")
                        .checked(s.searchChecked)
                        .focusable(true)
                        .focusSelected(s.active == 1)
                        .size(160, 24),
                    row().key("opt-plain").role(.option).label("Plain")
                        .focusable(true)
                        .focusSelected(s.active == 2)
                        .size(160, 24),
                ]),
                row().key("opt-standalone-on").role(.option).checked(true).focusable(true).size(160, 24).children([
                    text("Standalone On"),
                ]),
                row().key("opt-standalone-off").role(.option).label("Standalone Off").checked(false).focusable(true)
                    .size(160, 24),
                row().key("opt-standalone-unset").role(.option).label("Standalone Unset").focusable(true)
                    .size(160, 24),
                row().key("tabs").role(.tabList).label("Sections").focusGroup().children([
                    row().key("tab-checked").role(.tab).label("Code")
                        .checked(true).focusable(true).focusSelected(false).size(80, 24),
                    row().key("tab-unchecked").role(.tab).label("Issues")
                        .checked(false).focusable(true).focusSelected(true).size(80, 24),
                ]),
            ])
        }
        rt.frame(at: 0.0)

        let root = rt.accessibilitySnapshot()
        let json = parseJSON(rt.accessibilityJSON())

        let files = findNode(root, "opt-files")
        #expect(files?.role == ElementRole.option)
        #expect(files?.label == "Files")
        #expect(files?.value == nil)
        #expect(files?.toggled == nil)
        #expect(files?.selectedState == true)
        #expect(files?.isSelected == true)
        #expect(jsonStates(findJSON(json, "opt-files")).contains("selected"))
        #expect(!jsonStates(findJSON(json, "opt-files")).contains("checked"))

        let search = findNode(root, "opt-search")
        #expect(search?.role == ElementRole.option)
        #expect(search?.toggled == nil)
        #expect(search?.selectedState == false)
        #expect(search?.isSelected == false)
        #expect(!jsonStates(findJSON(json, "opt-search")).contains("selected"))

        let plain = findNode(root, "opt-plain")
        #expect(plain?.toggled == nil)
        #expect(plain?.selectedState == false)

        let standaloneOn = findNode(root, "opt-standalone-on")
        #expect(standaloneOn?.label == "Standalone On")
        #expect(standaloneOn?.toggled == nil)
        #expect(standaloneOn?.selectedState == true)

        let standaloneOff = findNode(root, "opt-standalone-off")
        #expect(standaloneOff?.toggled == nil)
        #expect(standaloneOff?.selectedState == false)

        let standaloneUnset = findNode(root, "opt-standalone-unset")
        #expect(standaloneUnset?.toggled == nil)
        #expect(standaloneUnset?.selectedState == nil)

        let tabChecked = findNode(root, "tab-checked")
        #expect(tabChecked?.role == ElementRole.tab)
        #expect(tabChecked?.toggled == nil)
        #expect(tabChecked?.selectedState == true)

        let tabUnchecked = findNode(root, "tab-unchecked")
        #expect(tabUnchecked?.role == ElementRole.tab)
        #expect(tabUnchecked?.toggled == nil)
        #expect(tabUnchecked?.selectedState == false)

        // Dynamic toggle flips selectedState cleanly via AccessibilityTreeState incremental diff.
        let treeState = AccessibilityTreeState()
        #expect(treeState.diff(root: root, windowTitle: "W") != nil)
        rt.update(at: 0.016) { s, _ in
            s.filesChecked = false
            s.searchChecked = true
        }
        rt.frame(at: 0.016)
        let updatedRoot = rt.accessibilitySnapshot()
        let diff = treeState.diff(root: updatedRoot, windowTitle: "W")
        #expect(diff != nil)
        #expect(findNode(updatedRoot, "opt-files")?.selectedState == false)
        #expect(findNode(updatedRoot, "opt-search")?.selectedState == true)
    }

    @Test("16b4a4114: toggleable roles keep checked/toggled and treeitem keeps both")
    func toggleableRolesKeepToggledAndTreeItemKeepsBoth() {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(360, 420), systemDark: true) { _, _ in
            col().wFull().gap(4).children([
                row().key("chk-on").role(.checkbox).label("Agree").checked(true).focusable(true).size(120, 24),
                row().key("chk-mixed").role(.checkbox).label("All").checkedMixed().focusable(true).size(120, 24),
                row().key("sw-off").role(.switchControl).label("Dark").checked(false).focusable(true).size(120, 24),
                row().key("btn-on").role(.button).label("Bold").checked(true).focusable(true).size(120, 24),
                row().key("radio-on").role(.radio).label("One").checked(true).focusable(true).size(120, 24),
                row().key("radio-focus").role(.radio).label("Two").focusable(true).focusSelected(true).size(120, 24),
                row().key("mi-chk").role(.menuItemCheckbox).label("Wrap").checked(true).focusable(true).size(120, 24),
                row().key("mi-rad").role(.menuItemRadio).label("UTF-8").checked(false).focusable(true).size(120, 24),
                col().role(.tree).label("Files").focusGroup().children([
                    row().key("tree-chk").role(.treeItem).label("src")
                        .checked(true).focusable(true).focusSelected(true).size(120, 24),
                ]),
            ])
        }
        rt.frame(at: 0.0)
        let root = rt.accessibilitySnapshot()

        let expected: [(String, ElementRole, A11yChecked)] = [
            ("chk-on", .checkbox, .trueState),
            ("chk-mixed", .checkbox, .mixed),
            ("sw-off", .switchControl, .falseState),
            ("btn-on", .button, .trueState),
            ("radio-on", .radio, .trueState),
            ("radio-focus", .radio, .trueState),
            ("mi-chk", .menuItemCheckbox, .trueState),
            ("mi-rad", .menuItemRadio, .falseState),
        ]
        for (key, role, checked) in expected {
            let node = findNode(root, key)
            #expect(node?.role == role, "role mismatch for \(key)")
            #expect(node?.toggled == checked, "toggled mismatch for \(key)")
            #expect(node?.selectedState == nil, "\(key) must not set selectedState")
        }

        let treeItem = findNode(root, "tree-chk")
        #expect(treeItem?.role == .treeItem)
        #expect(treeItem?.toggled == .trueState)
        #expect(treeItem?.selectedState == true)
    }

    @Test("a60a7bf0b + 31a9c8eab: merged table cells expose rowSpan/columnSpan across dump, diff, macOS, AT-SPI and UIA")
    func mergedTableCellSpansAcrossBackends() {
        struct TableScene {
            var spanRows: Int
            var spanCols: Int
        }

        let rt = Runtime(
            state: TableScene(spanRows: 2, spanCols: 3),
            viewport: Vec2(400, 240),
            systemDark: true
        ) { s, _ in
            col().key("tbl").role(.table).rowCount(3).columnCount(4).children([
                row().key("r0").role(.row).rowIndex(1).children([
                    row().key("hdr").role(.columnHeader).label("Quarter")
                        .rowIndex(1).columnIndex(1).a11yColumnSpan(s.spanCols).size(200, 28),
                ]),
                row().key("r1").role(.row).rowIndex(2).children([
                    row().key("merged").role(.cell).label("Totals")
                        .columnIndex(2).a11yRowSpan(s.spanRows).a11yColumnSpan(s.spanCols).size(180, 48),
                    row().key("plain").role(.cell).label("Unit")
                        .rowIndex(2).columnIndex(1).size(80, 24),
                    row().key("clamped").role(.cell).label("Clamped")
                        .rowIndex(2).columnIndex(4).a11yRowSpan(0).a11yColumnSpan(0).size(80, 24),
                ]),
            ])
        }
        rt.frame(at: 0.0)

        let root = rt.accessibilitySnapshot()
        let json = parseJSON(rt.accessibilityJSON())

        let merged = findNode(root, "merged")
        #expect(merged?.rowSpan == 2)
        #expect(merged?.columnSpan == 3)
        let mergedJSON = findJSON(json, "merged")
        let mergedRowSpan = mergedJSON?["rowSpan"] as? Int
        let mergedColSpan = mergedJSON?["columnSpan"] as? Int
        #expect(mergedRowSpan == 2)
        #expect(mergedColSpan == 3)

        // Unset cell reports nil and omits span keys from JSON dump.
        let plain = findNode(root, "plain")
        #expect(plain?.rowSpan == nil)
        #expect(plain?.columnSpan == nil)
        let plainJSON = findJSON(json, "plain")
        #expect(plainJSON?["rowSpan"] == nil)
        #expect(plainJSON?["columnSpan"] == nil)

        // Zero span clamps to 1 (matching upstream El::row_span(rows.max(1))).
        let clamped = findNode(root, "clamped")
        #expect(clamped?.rowSpan == 1)
        #expect(clamped?.columnSpan == 1)

        // Incremental AccessibilityTreeState diff notices span changes.
        let treeState = AccessibilityTreeState()
        #expect(treeState.diff(root: root, windowTitle: "T") != nil)
        rt.update(at: 0.016) { s, _ in s.spanRows = 3 }
        rt.frame(at: 0.016)
        let updatedRoot = rt.accessibilitySnapshot()
        #expect(treeState.diff(root: updatedRoot, windowTitle: "T") != nil)
        #expect(findNode(updatedRoot, "merged")?.rowSpan == 3)

        // Cross-platform AT-SPI TableCell helpers (31a9c8eab).
        #expect(AccessibilityTableCell.atspiSupportsTableCell(role: .cell, rowIndex: 0, columnIndex: 0))
        #expect(AccessibilityTableCell.atspiSupportsTableCell(role: .gridCell, rowIndex: 1, columnIndex: 2))
        #expect(AccessibilityTableCell.atspiSupportsTableCell(role: .columnHeader, rowIndex: 0, columnIndex: 1))
        #expect(AccessibilityTableCell.atspiSupportsTableCell(role: .rowHeader, rowIndex: 2, columnIndex: 0))
        #expect(!AccessibilityTableCell.atspiSupportsTableCell(role: .cell, rowIndex: nil, columnIndex: 0))
        #expect(!AccessibilityTableCell.atspiSupportsTableCell(role: .row, rowIndex: 0, columnIndex: 0))
        #expect(!AccessibilityTableCell.atspiSupportsTableCell(role: .button, rowIndex: 0, columnIndex: 0))

        let pos = AccessibilityTableCell.atspiPosition(rowIndex: 1, columnIndex: 2)
        #expect(pos.row == 1 && pos.column == 2)
        let defaultSpan = AccessibilityTableCell.atspiSpan(rowSpan: nil, columnSpan: 0)
        #expect(defaultSpan.rowSpan == 1 && defaultSpan.columnSpan == 1)
        let customSpan = AccessibilityTableCell.atspiSpan(rowSpan: 2, columnSpan: 4)
        #expect(customSpan.rowSpan == 2 && customSpan.columnSpan == 4)
        let rcSpan = AccessibilityTableCell.atspiRowColumnSpan(
            rowIndex: 2,
            columnIndex: 1,
            rowSpan: 2,
            columnSpan: 4
        )
        #expect(rcSpan.row == 2 && rcSpan.column == 1 && rcSpan.rowSpan == 2 && rcSpan.columnSpan == 4)

        // Containing table lookup walks cell -> row -> table.
        let rolesOk: [ElementRole] = [.table, .row, .cell]
        let parents: [Int?] = [nil, 0, 1]
        #expect(AccessibilityTableCell.containingTableIndex(from: 2, parent: { parents[$0] }, role: { rolesOk[$0] }) == 0)
        let rolesNoTable: [ElementRole] = [.group, .row, .cell]
        #expect(AccessibilityTableCell.containingTableIndex(from: 2, parent: { parents[$0] }, role: { rolesNoTable[$0] }) == nil)

        // UIA Grid / GridItem eligibility helpers (a60a7bf0b).
        #expect(AccessibilityTableCell.uiaSupportsGrid(role: .table, rowCount: 3, columnCount: 4))
        #expect(AccessibilityTableCell.uiaSupportsGrid(role: .grid, rowCount: 2, columnCount: 2))
        #expect(AccessibilityTableCell.uiaSupportsGrid(role: .treeGrid, rowCount: 1, columnCount: 1))
        #expect(!AccessibilityTableCell.uiaSupportsGrid(role: .table, rowCount: 3, columnCount: nil))
        #expect(!AccessibilityTableCell.uiaSupportsGrid(role: .list, rowCount: 3, columnCount: 4))
        #expect(AccessibilityTableCell.uiaSupportsGridItem(
            role: .cell, rowIndex: nil, parentRole: .row, parentRowIndex: 1, columnIndex: 0, hasContainingGrid: true
        ))
        #expect(!AccessibilityTableCell.uiaSupportsGridItem(
            role: .cell, rowIndex: nil, parentRole: .row, parentRowIndex: nil, columnIndex: 0, hasContainingGrid: true
        ))
        #expect(!AccessibilityTableCell.uiaSupportsGridItem(
            role: .cell, rowIndex: 0, parentRole: .row, parentRowIndex: 0, columnIndex: 0, hasContainingGrid: false
        ))

        // macOS NSRange conversion (a60a7bf0b).
        let rowRange = AccessibilityTableCell.macIndexRange(
            role: .cell, rowIndex: nil, parentRole: .row, parentRowIndex: 1,
            columnIndex: 2, rowSpan: 3, columnSpan: 4, row: true
        )
        #expect(rowRange?.location == 1 && rowRange?.length == 3)
        let colRange = AccessibilityTableCell.macIndexRange(
            role: .cell, rowIndex: nil, parentRole: .row, parentRowIndex: 1,
            columnIndex: 2, rowSpan: 3, columnSpan: nil, row: false
        )
        #expect(colRange?.location == 2 && colRange?.length == 1)
        #expect(AccessibilityTableCell.macIndexRange(
            role: .cell, rowIndex: nil, parentRole: nil, parentRowIndex: nil,
            columnIndex: 2, rowSpan: 2, columnSpan: 2, row: true
        ) == nil)

        #if os(macOS) && canImport(AppKit)
        // Exercise live NSAccessibilityElement AXRowIndexRange & AXColumnIndexRange (inheriting rowIndex from parent row).
        let parentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        let host = MacOSAccessibilityHost()
        host.update(tree: updatedRoot, parentView: parentView) { _, _ in }

        func findNS(_ items: [Any], key: String) -> RuneNSAccessibilityElement? {
            for item in items {
                if let r = item as? RuneNSAccessibilityElement {
                    if r.nodeId == key { return r }
                    if let hit = findNS(r.accessibilityChildren() ?? [], key: key) { return hit }
                }
            }
            return nil
        }
        let nsMerged = findNS(host.accessibilityChildren(), key: "merged")
        #expect(nsMerged != nil)
        #expect(nsMerged?.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityRowIndexRange)) == true)
        #expect(nsMerged?.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityColumnIndexRange)) == true)
        #expect(nsMerged?.accessibilityRowIndexRange() == NSRange(location: 1, length: 3))
        #expect(nsMerged?.accessibilityColumnIndexRange() == NSRange(location: 1, length: 3))
        #endif
    }

    @Test("fbbf715b5: headings report their AT-SPI level attribute (0-based AccessibilityNode.level -> 1..9, defaulting to 2)")
    func headingsReportAtSpiLevelAttribute() {
        // Mirrors upstream vendor/accesskit_atspi_common/src/node.rs (AccessibilityNode.level is 0-based).
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .heading, level: 0) == "1")
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .heading, level: 5) == "6")
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .heading, level: nil) == "2")
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .heading, level: -1) == "1")
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .heading, level: 12) == "9")
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .treeItem, level: 1) == nil)
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .text, level: 0) == nil)
        #expect(AccessibilityHeading.atspiLevelAttribute(role: .button, level: 2) == nil)
    }

    // MARK: - 2. Android Surface Transparency (aa6d3c496 + 128c3c35f)

    @Test("aa6d3c496: Android surface alpha selection honors WindowOptions.transparent with opaque fallback")
    func androidSurfaceAlphaSelectionAndConfig() {
        let opaque = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: .preMultiplied,
            backend: .vulkan,
            transparent: false
        )
        #expect(opaque == AndroidSurfaceAlpha(mode: .auto, transparent: false))

        let vkPre = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: .preMultiplied,
            backend: .vulkan,
            transparent: true
        )
        #expect(vkPre == AndroidSurfaceAlpha(mode: .preMultiplied, transparent: true))

        let gles = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: nil,
            backend: .gles,
            transparent: true
        )
        #expect(gles == AndroidSurfaceAlpha(mode: .auto, transparent: true))

        let fallback = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: nil,
            backend: .vulkan,
            transparent: true
        )
        #expect(fallback == AndroidSurfaceAlpha(mode: .auto, transparent: false))

        var config = AndroidSurfaceConfiguration(width: 800, height: 600)
        var configuredMode: AndroidSurfaceCompositeAlphaMode?
        let result = AndroidSurfaceGuard.applyAlphaConfig(&config, alpha: vkPre) { candidate in
            configuredMode = candidate.alphaMode
            return .success(())
        }
        if case .failure(let err) = result {
            Issue.record("unexpected alpha config failure: \(err)")
        }
        #expect(configuredMode == .preMultiplied)
        #expect(config.alphaMode == .preMultiplied)
    }

    @Test("aa6d3c496: AndroidPageStack and AndroidHostCoordinator synchronize setSurfaceTranslucent")
    func androidPageStackAndCoordinatorTransparentSync() {
        struct S {}
        var opts = WindowOptions()
        opts.transparent = true
        let glassApp = App(title: "Glass", state: S()) { _, _ in el().size(100, 100) }.windowOptions(opts)
        let glassSpec = AppWindowSpec(app: glassApp, key: "glass")

        let stack = AndroidPageStack()
        _ = stack.openPage(glassSpec)
        #expect(stack.topTransparent == true)
        #expect(stack.topPage?.runtimeClearColor?.a == 0)

        let coordinator = AndroidHostCoordinator(pages: stack)
        let pending = coordinator.takeSurfaceTranslucentSync()
        #expect(pending == true)
        #expect(coordinator.surfaceTranslucent == true)

        // Reset to observe syncSurfaceTranslucent recording transitions.
        let coordinator2 = AndroidHostCoordinator(pages: stack)
        #expect(coordinator2.syncSurfaceTranslucent() == true)
        #expect(coordinator2.surfaceTranslucent == true)
        #expect(coordinator2.surfaceTranslucentUpdates == [true])

        // Push an opaque page -> transitions back to opaque.
        let solidApp = App(title: "Solid", state: S()) { _, _ in el().size(100, 100) }
        let solidSpec = AppWindowSpec(app: solidApp, key: "solid")
        _ = stack.openPage(solidSpec)
        #expect(stack.topTransparent == false)
        #expect(stack.topPage?.runtimeClearColor?.a == 1)

        #expect(coordinator2.syncSurfaceTranslucent() == false)
        #expect(coordinator2.surfaceTranslucent == false)
        #expect(coordinator2.surfaceTranslucentUpdates == [true, false])
    }

    // MARK: - 3. Web Canvas Transparency (d321d0d07)

    @Test("d321d0d07: WebMath.selectSurfaceAlpha chooses premultiplied/opaque across WebGPU & WebGL2")
    func webMathSelectSurfaceAlpha() {
        #expect(
            WebMath.selectSurfaceAlpha(
                defaultMode: .opaque,
                supported: [.opaque, .preMultiplied],
                backend: .webGPU,
                transparent: false
            ) == WebSurfaceAlpha(mode: .opaque, transparent: false)
        )
        #expect(
            WebMath.selectSurfaceAlpha(
                defaultMode: .opaque,
                supported: [.opaque],
                backend: .webGL2,
                transparent: false
            ) == WebSurfaceAlpha(mode: .opaque, transparent: false)
        )
        #expect(
            WebMath.selectSurfaceAlpha(
                defaultMode: .opaque,
                supported: [.opaque, .preMultiplied],
                backend: .webGPU,
                transparent: true
            ) == WebSurfaceAlpha(mode: .preMultiplied, transparent: true)
        )
        #expect(
            WebMath.selectSurfaceAlpha(
                defaultMode: .opaque,
                supported: [.opaque],
                backend: .webGPU,
                transparent: true
            ) == WebSurfaceAlpha(mode: .preMultiplied, transparent: true)
        )
        // WebGL2 keeps defaultMode (.opaque) for wgpu-hal GLES validation while enabling runtime transparency.
        #expect(
            WebMath.selectSurfaceAlpha(
                defaultMode: .opaque,
                supported: [.opaque],
                backend: .webGL2,
                transparent: true
            ) == WebSurfaceAlpha(mode: .opaque, transparent: true)
        )
    }

    @Test("d321d0d07: WebCPUCanvas transparent disables LCD AA and unpremultiplies BGRA words")
    func webCPUCanvasTransparentLCDAndSwizzle() {
        #expect(WebCPUCanvas.swizzlePremultipliedBGRAWord(0x0012_3456) == 0)

        let opaqueBGRA: UInt32 = 0xFF00_0000 | (0xAA << 16) | (0xBB << 8) | 0xCC
        let opaqueRGBA = WebCPUCanvas.swizzlePremultipliedBGRAWord(opaqueBGRA)
        #expect((opaqueRGBA & 0xFF) == 0xAA)
        #expect(((opaqueRGBA >> 8) & 0xFF) == 0xBB)
        #expect(((opaqueRGBA >> 16) & 0xFF) == 0xCC)
        #expect(((opaqueRGBA >> 24) & 0xFF) == 0xFF)

        let halfBGRA: UInt32 = (128 << 24) | (64 << 16) | (32 << 8) | 16
        let halfRGBA = WebCPUCanvas.swizzlePremultipliedBGRAWord(halfBGRA)
        #expect((halfRGBA & 0xFF) == 128)
        #expect(((halfRGBA >> 8) & 0xFF) == 64)
        #expect(((halfRGBA >> 16) & 0xFF) == 32)
        #expect(((halfRGBA >> 24) & 0xFF) == 128)

        let overBGRA: UInt32 = (100 << 24) | (200 << 16) | (100 << 8) | 50
        let overRGBA = WebCPUCanvas.swizzlePremultipliedBGRAWord(overBGRA)
        #expect((overRGBA & 0xFF) == 255)
        #expect(((overRGBA >> 8) & 0xFF) == 255)
        #expect(((overRGBA >> 24) & 0xFF) == 100)

        struct S {}
        var opts = WindowOptions()
        opts.transparent = true
        let app = App(title: "Glass", state: S()) { _, _ in el().size(100, 100) }.windowOptions(opts)
        let host = WebAppHost(app: app)
        #expect(host.config.transparent == true)
        #expect(host.runtime.clearColor.a == 0)

        let opaqueHost = WebAppHost(app: App(title: "Solid", state: S()) { _, _ in el().size(100, 100) })
        #expect(opaqueHost.config.transparent == false)
        #expect(opaqueHost.runtime.clearColor.a == 1)
    }

    // MARK: - 4. Wayland Foreign, Lazy Primary Selection, Compose Thread Counter, Shared Blur, Idle Inhibit

    @Test("71add23e5 + 7ab486a43: WaylandForeign state machine, portal parent_window, and per-display exporter cache")
    func waylandForeignStateMachinePortalFormatAndDisplayCache() {
        var s = WaylandForeign.State.initial
        #expect(s.handle == nil)
        #expect(Array(WaylandForeign.step(state: &s, event: .focused(canExport: true))) == [.export])
        #expect(Array(WaylandForeign.step(state: &s, event: .focused(canExport: true))).isEmpty)
        #expect(s.handle == nil)
        #expect(Array(WaylandForeign.step(state: &s, event: .handle("h1"))).isEmpty)
        #expect(s.handle == "h1")
        #expect(Array(WaylandForeign.step(state: &s, event: .focused(canExport: true))).isEmpty)
        #expect(s.handle == "h1")

        #expect(Array(WaylandForeign.step(state: &s, event: .hidden)) == [.destroy])
        #expect(s.handle == nil)
        #expect(Array(WaylandForeign.step(state: &s, event: .handle("late"))).isEmpty)
        #expect(s.handle == nil)
        #expect(Array(WaylandForeign.step(state: &s, event: .focused(canExport: true))) == [.export])

        #expect(Array(WaylandForeign.step(state: &s, event: .hidden)) == [.destroy])
        #expect(s == .idle)
        #expect(Array(WaylandForeign.step(state: &s, event: .hidden)).isEmpty)

        var u = WaylandForeign.State.initial
        #expect(Array(WaylandForeign.step(state: &u, event: .focused(canExport: false))).isEmpty)
        #expect(u == .unavailable)
        #expect(Array(WaylandForeign.step(state: &u, event: .focused(canExport: true))).isEmpty)
        #expect(Array(WaylandForeign.step(state: &u, event: .handle("x"))).isEmpty)
        #expect(u.handle == nil)
        #expect(Array(WaylandForeign.step(state: &u, event: .hidden)).isEmpty)
        #expect(u == .idle)

        var emptyHandle = WaylandForeign.State.exporting
        _ = WaylandForeign.step(state: &emptyHandle, event: .handle(""))
        #expect(emptyHandle.handle == nil)

        #expect(WaylandForeign.portalParentWindow(xid: 0, waylandHandle: nil) == "")
        #expect(WaylandForeign.portalParentWindow(xid: 0x3a0000f, waylandHandle: nil) == "x11:3a0000f")
        #expect(WaylandForeign.portalParentWindow(xid: 0, waylandHandle: "7f2d3a1e-9b") == "wayland:7f2d3a1e-9b")
        #expect(WaylandForeign.portalParentWindow(xid: 0, waylandHandle: "") == "")
        #expect(WaylandForeign.portalParentWindow(xid: 0x3a0000f, waylandHandle: "7f2d3a1e-9b") == "x11:3a0000f")

        struct FakeForeignDriver: WaylandForeignExporterDriver {
            var opens: [UInt] = []
            var closes: [UInt] = []
            var nextId: UInt64 = 1
            var exported: [(UInt, UInt, UInt64)] = []
            var destroyed: [UInt64] = []
            var queuedHandles: [UInt64: String] = [:]
            var availableDisplays: Set<UInt> = [100]

            mutating func openDisplay(_ displayKey: UInt) -> Bool {
                opens.append(displayKey)
                return availableDisplays.contains(displayKey)
            }
            mutating func exportToplevel(displayKey: UInt, surfaceKey: UInt) -> UInt64? {
                let id = nextId
                nextId += 1
                exported.append((displayKey, surfaceKey, id))
                return id
            }
            mutating func destroyExported(displayKey: UInt, exportedId: UInt64, flush: Bool) {
                destroyed.append(exportedId)
                queuedHandles.removeValue(forKey: exportedId)
            }
            mutating func takeHandle(displayKey: UInt, exportedId: UInt64) -> String? {
                queuedHandles.removeValue(forKey: exportedId)
            }
            mutating func closeDisplay(_ displayKey: UInt) {
                closes.append(displayKey)
            }
        }

        var cache = WaylandForeignDisplayCache(driver: FakeForeignDriver())
        cache.windowFocus(displayKey: 100, surfaceKey: 1, focused: true)
        cache.windowFocus(displayKey: 100, surfaceKey: 2, focused: true)
        #expect(cache.driver.opens == [100])
        #expect(cache.driver.exported.count == 2)

        let id1 = cache.driver.exported[0].2
        let id2 = cache.driver.exported[1].2
        cache.driver.queuedHandles[id1] = "handle-w1"
        cache.driver.queuedHandles[id2] = "handle-w2"
        #expect(cache.parentHandle() == "handle-w2")

        cache.windowFocus(displayKey: 100, surfaceKey: 1, focused: true)
        #expect(cache.parentHandle() == "handle-w1")

        cache.windowHidden(surfaceKey: 1)
        #expect(cache.driver.destroyed == [id1])
        #expect(cache.parentHandle() == nil)

        cache.shutdown()
        #expect(cache.driver.destroyed == [id1, id2])
        #expect(cache.driver.closes == [100])
        #expect(cache.cachedDisplayCount == 0)
    }

    @Test("7ab486a43: WaylandQueueDrain and X11WindowIds deduped helpers")
    func waylandQueueDrainAndX11WindowIds() {
        let responses: [WaylandQueueDrain.DispatchResult] = [.events(2), .badMessage, .events(1), .events(0)]
        var idx = 0
        let ok = WaylandQueueDrain.drainQueueDetailed {
            defer { idx += 1 }
            return responses[idx]
        }
        #expect(ok == WaylandQueueDrain.DrainResult(any: true, fatal: false))

        let errResponses: [WaylandQueueDrain.DispatchResult] = [.events(1), .backendError]
        var eIdx = 0
        let failed = WaylandQueueDrain.drainQueue {
            defer { eIdx += 1 }
            return errResponses[eIdx]
        }
        #expect(failed == false)

        #expect(WaylandTeardown.subsystemShutdownOrder.contains(.foreign))

        #expect(
            X11WindowIds.resolve(window: .xlib(window: 0x1234), display: .xlib(screen: 0))
                == X11WindowIds.Resolved(windowId: 0x1234, screen: 0)
        )
        #expect(
            X11WindowIds.resolve(window: .xcb(window: 42), display: .xcb(screen: 1))
                == X11WindowIds.Resolved(windowId: 42, screen: 1)
        )
        #expect(X11WindowIds.resolve(window: .xcb(window: 0), display: .xcb(screen: 0)) == nil)
        #expect(X11WindowIds.resolve(window: .wayland, display: .wayland) == nil)
    }

    @Test("e3e98b7d7: WaylandPrimarySelection lazy claim, single WantText, parked self-read, and retire cleanup")
    func waylandPrimarySelectionLazyMachine() {
        var s = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &s, event: .seatAdded(seat: 1))

        #expect(WaylandPrimarySelection.step(state: &s, event: .requestClaim(serial: nil)).isEmpty)
        #expect(WaylandPrimarySelection.step(state: &s, event: .requestClaim(serial: (99, 5))).isEmpty)
        #expect(!s.needsWakeOnRead)

        #expect(
            WaylandPrimarySelection.step(state: &s, event: .requestClaim(serial: (1, 9)))
                == [.setSelection(seat: 1, sourceId: 1, serial: 9)]
        )
        #expect(s.needsWakeOnRead)

        #expect(
            WaylandPrimarySelection.step(
                state: &s,
                event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: 10)
            ) == [.wantText(sourceId: 1)]
        )
        #expect(
            WaylandPrimarySelection.step(
                state: &s,
                event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: 11)
            ).isEmpty
        )
        let bytes = Array("long selection".utf8)
        #expect(
            WaylandPrimarySelection.step(state: &s, event: .provide(sourceId: 1, text: "long selection"))
                == [.spawnWriter(fdId: 10, bytes: bytes), .spawnWriter(fdId: 11, bytes: bytes)]
        )
        #expect(
            WaylandPrimarySelection.step(
                state: &s,
                event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: 12)
            ) == [.spawnWriter(fdId: 12, bytes: bytes)]
        )
        #expect(WaylandPrimarySelection.step(state: &s, event: .provide(sourceId: 7, text: "stale")).isEmpty)

        var s2 = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &s2, event: .seatAdded(seat: 1))
        _ = WaylandPrimarySelection.step(state: &s2, event: .requestClaim(serial: (1, 9)))
        #expect(
            WaylandPrimarySelection.step(state: &s2, event: .requestRead(target: "box", preferredSeat: 1))
                == [.wantText(sourceId: 1)]
        )
        #expect(s2.hasParkedRead)
        #expect(
            WaylandPrimarySelection.step(state: &s2, event: .provide(sourceId: 1, text: "mine"))
                == [.deliverText(attempt: nil, target: "box", text: "mine")]
        )
        #expect(!s2.hasParkedRead)

        var s3 = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &s3, event: .seatAdded(seat: 1))
        _ = WaylandPrimarySelection.step(state: &s3, event: .requestClaim(serial: (1, 5)))
        for (fdId, maybeText): (UInt64, String?) in [
            (1, ""),
            (2, String(repeating: "a", count: WaylandPrimarySelection.maxPrimaryBytes + 1)),
            (3, nil),
        ] {
            #expect(
                WaylandPrimarySelection.step(
                    state: &s3,
                    event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: fdId)
                ) == [.wantText(sourceId: 1)]
            )
            #expect(
                WaylandPrimarySelection.step(state: &s3, event: .provide(sourceId: 1, text: maybeText))
                    == [.closeFd(fdId: fdId)]
            )
        }

        var s4 = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &s4, event: .seatAdded(seat: 1))
        _ = WaylandPrimarySelection.step(state: &s4, event: .requestClaim(serial: (1, 9)))
        #expect(
            WaylandPrimarySelection.step(
                state: &s4,
                event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: 20)
            ) == [.wantText(sourceId: 1)]
        )
        #expect(
            WaylandPrimarySelection.step(state: &s4, event: .requestClaim(serial: (1, 10)))
                == [.closeFd(fdId: 20), .setSelection(seat: 1, sourceId: 2, serial: 10)]
        )
        #expect(
            WaylandPrimarySelection.step(
                state: &s4,
                event: .sourceSend(sourceId: 1, mimeType: "text/plain;charset=utf-8", fdId: 21)
            ) == [.closeFd(fdId: 21)]
        )
        #expect(
            WaylandPrimarySelection.step(
                state: &s4,
                event: .sourceSend(sourceId: 2, mimeType: "text/plain;charset=utf-8", fdId: 22)
            ) == [.wantText(sourceId: 2)]
        )
        #expect(
            WaylandPrimarySelection.step(state: &s4, event: .sourceCancelled(sourceId: 2))
                == [.closeFd(fdId: 22), .destroySource(sourceId: 2), .selectionLost]
        )

        var wire = WaylandPrimarySelection.LazyWireController(availability: .available)
        _ = wire.step(.seatAdded(seat: 1))
        let claim = wire.tryClaim(serial: (1, 77))
        #expect(claim.dispatch == .claimed(1))
        _ = wire.step(.sourceSend(sourceId: 1, mimeType: "UTF8_STRING", fdId: 99))
        #expect(wire.takeWanted() == 1)
        #expect(wire.takeWanted() == nil)
        let provideEffects = wire.provide(sourceId: 1, text: "lazy-wire")
        #expect(provideEffects == [.spawnWriter(fdId: 99, bytes: Array("lazy-wire".utf8))])
    }

    @Test("ae6332a67: LayerShellComposeThreadPool counts only calling thread and its own warm workers")
    func layerShellComposeTableCompilationsScopedPerThread() {
        let current = LayerShellComposeThreadPool.current()
        current.clearCache()
        let beforeWarm = current.tableCompilations
        current.warm(locale: "C")
        _ = current.waitTable(forLocale: "C")
        let afterWarm = current.tableCompilations
        #expect(afterWarm == beforeWarm + 1)

        let group = DispatchGroup()
        final class BoolBox: @unchecked Sendable { var value = false }
        let warmOk = BoolBox()
        group.enter()
        Thread.detachNewThread {
            let other = LayerShellComposeThreadPool.current()
            other.clearCache()
            let start = other.tableCompilations
            other.warm(locale: "C")
            _ = other.waitTable(forLocale: "C")
            warmOk.value = (other.tableCompilations == start + 1)
            group.leave()
        }
        group.wait()
        #expect(warmOk.value)
        #expect(current.tableCompilations == afterWarm)

        let syncOk = BoolBox()
        group.enter()
        Thread.detachNewThread {
            let other = LayerShellComposeThreadPool.current()
            other.clearCache()
            let start = other.tableCompilations
            _ = other.waitTable(forLocale: "C")
            syncOk.value = (other.tableCompilations == start + 1)
            group.leave()
        }
        group.wait()
        #expect(syncOk.value)
        #expect(current.tableCompilations == afterWarm)
    }

    @Test("9fd4eb80a: Wayland blur shares LayerShellSharedGlobals and drains updates while hidden")
    func waylandBlurSharedGlobalsAndDrainWhileHidden() {
        struct RecordingBlurSeam: WaylandBlurSeam {
            var nextRegion = 1
            var log: [String] = []
            mutating func createRegion() -> Int? { defer { nextRegion += 1 }; return nextRegion }
            mutating func regionAdd(_ region: Int, rect: WaylandBlurRegionMath.RegionRect) { log.append("add") }
            mutating func regionDestroy(_ region: Int) { log.append("rdestroy") }
            mutating func extGetBackgroundEffect() -> Bool { log.append("ext-get"); return true }
            mutating func extSetBlurRegion(_ region: Int?) { log.append("ext-set") }
            mutating func extDestroyEffect() { log.append("ext-destroy") }
            mutating func kdeCreate() -> Bool { log.append("kde-create"); return true }
            mutating func kdeSetRegion(_ region: Int?) { log.append("kde-set") }
            mutating func kdeCommit() { log.append("kde-commit") }
            mutating func kdeUnset() { log.append("kde-unset") }
            mutating func kdeRelease() { log.append("kde-release") }
        }

        let pool = LayerShellDisplayPool<LayerShellSharedGlobals>()
        let advertised: [LayerShellSharedGlobals.AdvertisedGlobal] = [
            .init(name: 10, interface: "ext_background_effect_manager_v1", version: 1),
            .init(name: 11, interface: "zwlr_layer_shell_v1", version: 4),
        ]
        guard let g1 = LayerShellSharedGlobals.acquireDisplay(
            displayKey: 0xDEAD_BEEF,
            pool: pool,
            advertisedGlobals: advertised
        ) else {
            Issue.record("expected SharedGlobals")
            return
        }
        let g2 = LayerShellSharedGlobals.acquireDisplay(displayKey: 0xDEAD_BEEF, pool: pool)
        #expect(g1 === g2)

        var surfaceA = WaylandBackdropPolicy.SharedSurfaceBlur(
            globals: g1,
            initialExtCapabilities: WaylandBackdropPolicy.extCapabilityBlur
        )
        var surfaceB = WaylandBackdropPolicy.SharedSurfaceBlur(globals: g1)
        #expect(g1.totalBlurBinds == 1)
        #expect(surfaceA.needsWakeOnRead == true)
        #expect(surfaceB.needsWakeOnRead == true)

        var seam = RecordingBlurSeam()
        let syncResult = surfaceA.sync(
            requested: .blur,
            transparent: true,
            alphaMode: .preMultiplied,
            cpuPainter: false,
            regionSpec: .init(logicalSize: (400, 300)),
            seam: &seam
        )
        #expect(syncResult.active == .blur)
        #expect(g1.totalBlurFlushes == 1)

        g1.onExtBlurCapabilities(0)
        #expect(surfaceB.hasPendingEvents == true)
        #expect(surfaceB.drainWhileHidden() == true)
        #expect(surfaceB.hasPendingEvents == false)

        g1.markBlurDead()
        #expect(g1.isDead == true)
        #expect(surfaceA.needsWakeOnRead == false)
        #expect(g1.dispatchBlur().protocol == .none)

        surfaceA.markClosed(seam: &seam)
        #expect(surfaceA.isClosed == true)
    }

    @Test("1f3a96306: WaylandIdleInhibit state machine (including exhaustive 5-step walk) and surface controller")
    func waylandIdleInhibitMachineAndSurface() {
        var s = WaylandIdleInhibit.State.initial
        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: false, managerAvailable: true))).isEmpty)
        #expect(s == .idle)
        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: false))).isEmpty)
        #expect(s == .idle)

        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: true))) == [.create])
        #expect(s.isInhibiting)

        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: false))).isEmpty)
        #expect(s.isInhibiting)

        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: false, managerAvailable: false))) == [.destroy])
        #expect(s == .idle)

        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: false))).isEmpty)
        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: true))) == [.create])
        #expect(s.isInhibiting)

        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .end)) == [.destroy])
        #expect(s.isEnded)
        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .end)).isEmpty)
        #expect(Array(WaylandIdleInhibit.step(state: &s, event: .set(inhibit: true, managerAvailable: true))).isEmpty)

        let events: [WaylandIdleInhibit.Event] = [
            .set(inhibit: true, managerAvailable: true),
            .set(inhibit: true, managerAvailable: false),
            .set(inhibit: false, managerAvailable: true),
            .set(inhibit: false, managerAvailable: false),
            .end,
        ]
        func walk(_ state: WaylandIdleInhibit.State, live: Int, creates: Int, destroys: Int, depth: Int) {
            #expect(live <= 1)
            #expect(state.isInhibiting == (live == 1))
            #expect(creates == destroys + live)
            if state.isEnded { #expect(live == 0) }
            if depth == 0 {
                var endState = state
                var endLive = live
                var endDestroys = destroys
                for effect in WaylandIdleInhibit.step(state: &endState, event: .end) {
                    switch effect {
                    case .create:
                        Issue.record("End must never create")
                    case .destroy:
                        #expect(endLive == 1)
                        endLive -= 1
                        endDestroys += 1
                    }
                }
                #expect(endLive == 0)
                #expect(creates == endDestroys)
                return
            }
            for ev in events {
                var next = state
                var nextLive = live
                var nextCreates = creates
                var nextDestroys = destroys
                for effect in WaylandIdleInhibit.step(state: &next, event: ev) {
                    switch effect {
                    case .create:
                        #expect(!state.isEnded)
                        #expect(nextLive == 0)
                        nextLive += 1
                        nextCreates += 1
                    case .destroy:
                        #expect(nextLive == 1)
                        nextLive -= 1
                        nextDestroys += 1
                    }
                }
                walk(next, live: nextLive, creates: nextCreates, destroys: nextDestroys, depth: depth - 1)
            }
        }
        walk(.initial, live: 0, creates: 0, destroys: 0, depth: 5)

        struct FakeIdleWire: WaylandIdleInhibitWire {
            let globals: LayerShellSharedGlobals
            var nextId = 1
            var created: [Int] = []
            var destroyed: [Int] = []
            var flushes = 0

            mutating func hasIdleInhibitManager() -> Bool {
                globals.hasIdleInhibitManager()
            }
            mutating func createInhibitor() -> Int? {
                guard globals.bindIdleInhibitManager() != nil else { return nil }
                let id = nextId
                nextId += 1
                created.append(id)
                return id
            }
            mutating func destroyInhibitor(_ inhibitor: Int) {
                destroyed.append(inhibitor)
            }
            mutating func flush() {
                flushes += 1
            }
        }

        let globals = LayerShellSharedGlobals(
            displayKey: 1,
            advertisedGlobals: [.init(name: 5, interface: "zwp_idle_inhibit_manager_v1", version: 1)]
        )
        var wire = FakeIdleWire(globals: globals)
        var surface = WaylandIdleInhibitSurface(inhibitIdle: false, wire: &wire)
        #expect(surface.supportsIdleInhibit(wire: &wire) == true)
        #expect(globals.totalIdleInhibitBinds == 0)
        #expect(!surface.hasLiveInhibitor)

        let ready = LayerShellLifecycleState.ready(width: 200, height: 100, scale: 1)
        #expect(surface.setInhibitIdle(true, lifecycle: ready, wire: &wire) == true)
        #expect(globals.totalIdleInhibitBinds == 1)
        #expect(surface.hasLiveInhibitor)
        #expect(wire.created == [1])
        #expect(wire.flushes == 1)

        #expect(surface.setInhibitIdle(true, lifecycle: ready, wire: &wire) == true)
        #expect(wire.created == [1])
        #expect(wire.flushes == 1)

        #expect(surface.setInhibitIdle(true, lifecycle: .closing, wire: &wire) == true)
        #expect(!surface.hasLiveInhibitor)
        #expect(wire.destroyed == [1])
        #expect(wire.flushes == 2)
    }

    // MARK: - 5. macOS Launch Policy & Platform Caret Blink Timing (5bcecda42, 7c3ebc0fd)

    @Test("5bcecda42: MacOSLaunchPolicy bundle detection (case-insensitive, non-ASCII, symlinks) & parallel gate")
    func macOSLaunchPolicyAndDeferredAppIconGate() throws {
        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/Applications/MyApp.app/Contents/MacOS/my-app")
                == "/Applications/MyApp.app"
        )
        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/Applications/MyApp.App/Contents/MacOS/my-app")
                == "/Applications/MyApp.App"
        )
        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/Applications/MyApp.APP/Contents/MacOS/my-app")
                == "/Applications/MyApp.APP"
        )

        for path in [
            "target/debug/my-app",
            "/tmp/project/target/debug/my-app",
            "/tmp/project/target/release/my-app",
            "/usr/local/bin/my-app",
            "/.app/Contents/MacOS/my-app",
            "/Applications/MyApp.app/Contents/MacOS",
            "/Applications/MyApp.app/Contents/MacOS/nested/my-app",
            "/Applications/MyApp.app/Contents/Resources/my-app",
            "/Applications/MyApp.app/MacOS/my-app",
            "/Applications/MyApp.bundle/Contents/MacOS/my-app",
        ] {
            #expect(MacOSLaunchPolicy.bundlePath(forExecutable: path) == nil, "expected nil for \(path)")
        }

        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/Applications/日本語アプリ.app/Contents/MacOS/アプリ")
                == "/Applications/日本語アプリ.app"
        )
        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/opt/café.app/Contents/MacOS/café-bin")
                == "/opt/café.app"
        )
        #expect(
            MacOSLaunchPolicy.bundlePath(forExecutable: "/tmp/Stage.app/Contents/MacOS/my-app-symlink")
                == "/tmp/Stage.app"
        )
        #expect(MacOSLaunchPolicy.bundlePath(forExecutable: "/tmp/bin/my-app-symlink") == nil)

        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("rune-launch-policy-test-\(UUID().uuidString)")
        let bundle = base.appendingPathComponent("Demo.app")
        let macos = bundle.appendingPathComponent("Contents/MacOS")
        let bareDir = base.appendingPathComponent("target/debug")
        let bare = bareDir.appendingPathComponent("demo")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        try fm.createDirectory(at: bareDir, withIntermediateDirectories: true)
        try Data().write(to: bare)
        let bundledExe = macos.appendingPathComponent("demo")
        try fm.createSymbolicLink(at: bundledExe, withDestinationURL: bare)

        #expect(MacOSLaunchPolicy.bundleURL(forExecutable: bundledExe)?.path == bundle.path)
        #expect(MacOSLaunchPolicy.bundleURL(forExecutable: bare) == nil)

        // `657ec3e90`: plain launch is the default for bundles too; `RUNE_LAUNCH_PARALLEL` opts back in.
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: false, plainEnv: false) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: true, plainEnv: false) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: false, parallelEnv: true) == true)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: false, plainEnv: true) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, hasAppIcon: true, plainEnv: true) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: false, plainEnv: false) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: true, plainEnv: false) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: false, plainEnv: true) == false)
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, hasAppIcon: true, plainEnv: true) == false)

        final class Counter: @unchecked Sendable { var runs = 0 }
        let gate = MacOSDeferredAppIconGate()
        let c = Counter()
        gate.recordIconRequest(isCustom: true, apply: { c.runs += 1 }, dispatchOnMain: { $0() })
        #expect(gate.hasCustomIcon == true)
        #expect(gate.isLaunched == false)
        #expect(c.runs == 0)

        #expect(gate.settle(isLaunching: true, dispatchOnMain: { $0() }) == false)
        #expect(c.runs == 0)

        #expect(gate.settle(isLaunching: false, dispatchOnMain: { $0() }) == true)
        #expect(gate.isLaunched == true)
        #expect(c.runs == 1)
        #expect(gate.finishLaunch(dispatchOnMain: { $0() }) == false)
        #expect(c.runs == 1)

        gate.recordIconRequest(isCustom: false, apply: { c.runs += 1 }, dispatchOnMain: { $0() })
        #expect(gate.hasCustomIcon == false)
        #expect(c.runs == 2)
    }

    @Test("7c3ebc0fd: CaretBlink decoders for Windows, macOS, Linux, kdeglobals, and PortalCaretBlink precedence")
    func caretBlinkDecodersAndPortalPrecedence() {
        #expect(CaretBlink.windows(UInt32.max) == nil)
        #expect(CaretBlink.windows(0) == CaretBlinkTiming(on: 0.53, off: 0.53))
        #expect(CaretBlink.windows(530) == CaretBlinkTiming(on: 0.53, off: 0.53))
        #expect(
            CaretBlink.windows(10)
                == CaretBlinkTiming(
                    on: CaretBlinkTiming.minBlinkMs / 1000.0,
                    off: CaretBlinkTiming.minBlinkMs / 1000.0
                )
        )
        #expect(
            CaretBlink.windows(120_000)
                == CaretBlinkTiming(
                    on: CaretBlinkTiming.maxBlinkMs / 1000.0,
                    off: CaretBlinkTiming.maxBlinkMs / 1000.0
                )
        )

        #expect(CaretBlink.macOS(onMs: nil, offMs: nil) == CaretBlinkTiming(on: 0.56, off: 0.56))
        #expect(CaretBlink.macOS(onMs: 700.0, offMs: nil) == CaretBlinkTiming(on: 0.7, off: 0.56))
        #expect(CaretBlink.macOS(onMs: nil, offMs: 400.0) == CaretBlinkTiming(on: 0.56, off: 0.4))
        #expect(CaretBlink.macOS(onMs: 800.0, offMs: 300.0) == CaretBlinkTiming(on: 0.8, off: 0.3))
        #expect(CaretBlink.macOS(onMs: 560.0, offMs: 0.0) == nil)
        #expect(CaretBlink.macOS(onMs: 0.0, offMs: 560.0) == nil)
        #expect(CaretBlink.macOS(onMs: -10.0, offMs: 560.0) == nil)
        #expect(CaretBlink.macOS(onMs: .nan, offMs: 560.0) == nil)
        #expect(CaretBlink.macOS(onMs: .infinity, offMs: 560.0) == nil)

        #expect(CaretBlink.linux(enabled: nil, cycleMs: nil) == .default)
        #expect(CaretBlink.linux(enabled: true, cycleMs: nil) == .default)
        #expect(CaretBlink.linux(enabled: true, cycleMs: 1200) == CaretBlinkTiming(on: 0.6, off: 0.6))
        #expect(CaretBlink.linux(enabled: nil, cycleMs: 1000) == CaretBlinkTiming(on: 0.5, off: 0.5))
        #expect(CaretBlink.linux(enabled: false, cycleMs: 1200) == nil)
        #expect(CaretBlink.linux(enabled: false, cycleMs: nil) == nil)
        #expect(CaretBlink.linux(enabled: true, cycleMs: 0) == nil)
        #expect(CaretBlink.linux(enabled: true, cycleMs: 20) == CaretBlinkTiming(on: 0.05, off: 0.05))

        #expect(CaretBlink.parseKdeGlobalsCursorBlinkMs("[KDE]\nCursorBlinkRate=1200\n") == 1200)
        #expect(CaretBlink.parseKdeGlobalsCursorBlinkMs("\u{feff}[KDE]\nCursorBlinkRate = 0\n") == 0)
        #expect(CaretBlink.parseKdeGlobalsCursorBlinkMs("[KDE]\nCursorBlinkRate=-1\n") == 0)
        #expect(CaretBlink.parseKdeGlobalsCursorBlinkMs("[General]\nCursorBlinkRate=1200\n") == nil)
        #expect(CaretBlink.parseKdeGlobalsCursorBlinkMs("[KDE]\nCursorBlinkRate=bogus\n") == nil)

        let slot = PortalCaretBlink()
        #expect(slot.resolved() == nil)
        #expect(!slot.hasPortalOn && !slot.hasPortalTime)

        #expect(slot.recordFallbackTime(1200) == true)
        #expect(slot.resolved() == .some(CaretBlinkTiming(on: 0.6, off: 0.6)))

        #expect(slot.recordPortalOn(false) == true)
        #expect(slot.hasPortalOn == true)
        #expect(slot.resolved() == .some(nil))
        #expect(slot.recordFallbackOn(true) == false)
        #expect(slot.resolved() == .some(nil))

        #expect(slot.recordPortalOn(true) == true)
        #expect(slot.recordPortalTime(1060) == true)
        #expect(slot.hasPortalTime == true)
        #expect(slot.resolved() == .some(CaretBlinkTiming(on: 0.53, off: 0.53)))
        #expect(slot.recordFallbackTime(800) == false)
        #expect(slot.resolved() == .some(CaretBlinkTiming(on: 0.53, off: 0.53)))

        if let live = systemCaretBlink() {
            #expect(live.on.isFinite && live.on >= 0.05)
            #expect(live.off.isFinite && live.off >= 0.05)
        }
    }
}
