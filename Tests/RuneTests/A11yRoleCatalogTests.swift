import Testing
@testable import Rune

@MainActor
@Suite("Canonical Rune accessibility roles")
struct A11yRoleCatalogTests {
    @Test func strictBindingsAndSwiftAliases() throws {
        let roles = AccessibilityRoleSpec.byName
        #expect(roles.count == 87)
        #expect(roles.values.filter(\.warnNameless).count == 19)
        #expect(roles.values.filter(\.takesPointer).count == 16)
        for (name, spec) in roles {
            let copied = String(decoding: Array(name.utf8), as: UTF8.self)
            #expect(AccessibilityRoleRules.internRole(copied) == name)
            #expect(AccessibilityRoleRules.internRole(name.uppercased()) == nil)
            #expect(AccessibilityRoleRules.internRole(name + " ") == nil)
            let node: El<Int> = el().role(name)
            #expect(node.role == spec.role && node.a11yRawRole == name)
            #expect(webPageTextSelects(node) == !spec.takesPointer)
            #expect(AccessibilityRoleRules.defaultLive(role: node.role, rawRole: name) == spec.defaultLive)
        }
        for unknown in ["", "widget", "text\0", "alert-dialog", " Tab", "scroll-view"] {
            #expect(AccessibilityRoleRules.internRole(unknown) == nil)
        }
        let normalized: El<Int> = el().role("  DOCument\n")
        #expect(normalized.role == .document && normalized.a11yRawRole == "document")
        let swiftOnly: El<Int> = el().role("scroll-view")
        #expect(swiftOnly.role == .scrollView)
        let replaced: El<Int> = el().role("group").role("feed").role(.button)
        #expect(!replaced.a11yExplicitGroup && replaced.a11yRawRole == nil)
        #expect(AccessibilityRoleRules.role(for: replaced, focusable: false) == .button)
        #expect(roles["treeitem"]?.controlARIA == "treeitem")
        #expect(roles["treeitem"]?.takesPointer == false)
        #expect(roles["section-header"]?.role == .heading)
    }

    @Test func nativeDocumentAndContainersMatchAllThreeProjections() throws {
        let roles: [ElementRole] = [.window, .canvas, .tabPanel, .rowGroup, .meter, .timer]
        let page: El<Int> = col().key("guide").role("document").size(300, 300).children(
            roles.map { role in el().role(role).label(role.rawValue).key(role.rawValue).size(200, 20) } + [
                text("Read this").role("paragraph").key("prose").size(200, 22),
                el().role("separator").key("keyed").size(1, 20),
                el().role("separator").label("Footnotes").size(200, 1),
                el().role("sidebar-grip").focusable().size(200, 1),
                el().role("separator").size(200, 1)
            ])
        let viewport = Vec2(320, 320)
        let runtime = Runtime(state: 0, viewport: viewport) { _, _ in page }
        _ = runtime.frame(at: 0)
        func layout(_ el: El<Int>) -> LayoutInputNode {
            LayoutInputNode(style: el.layout, children: el.children.map(layout))
        }
        let measured = LayoutEngine.compute(root: layout(page), viewport: viewport)
        let plain = try #require(AccessibilityTreeBuilder.project(element: page, layout: measured, state: 0))
        let recorded = AccessibilityTreeBuilder.project(elements: runtime.elements(), focusedPath: nil, viewport: viewport)
        for root in [plain, runtime.accessibilitySnapshot(), recorded] {
            #expect(root.role == .document)
            #expect(root.children.map(\.role) == roles + [.text, .splitter, .splitter, .splitter])
            #expect(root.children.first { $0.id == "prose" }?.nativeRoleName == "paragraph")
            #expect(root.children.first { $0.id == "keyed" }?.actions.contains(.press) == false)
            #expect(root.children.last?.isFocusable == true)
            #expect(AccessibilityDump.dictionary(from: root)["role"] as? String == "document")
        }
        #expect(AccessibilityRoleRules.orderedSet(role: .rowGroup))
        #expect(AccessibilityRoleRules.orderedSetItem(role: .row, inContainer: .rowGroup))
        #expect(!AccessibilityRoleRules.orderedSetItem(role: .row, inContainer: .grid))
    }

    @Test func rawRoleOverridesReachNativeReadersAndLiveRegions() throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 240)) { _, _ in
            col().key("root").sizeFull().children([
                col().role("log").key("output").label("Output").size(280, 70),
                col().role("feed").key("events").label("Events").size(280, 70),
                el().role("scrollbar").key("scroll").label("Scroll").size(20, 70)
            ])
        }
        _ = rt.frame(at: 0)
        let tree = rt.nativeAccessibilitySnapshot()
        #expect(tree.children.map(\.nativeRoleName) == ["log", "feed", "scroll-bar"])
        let log = try #require(tree.children.first)
        #expect(log.effectiveLiveRegion == .polite)
        #expect(AccessibilityDump.dictionary(from: log)["role"] as? String == "log")
    }

    @Test func documentExportRetainsCanonicalContainers() throws {
        let names = ["menu", "menubar", "tree", "treegrid", "tabpanel", "toolbar", "grid", "gridcell",
                     "rowgroup", "form", "search", "alert", "status", "log", "feed", "tablist"]
        let spec = AppSpec<Int>(title: "Guide", size: Vec2(320, 480), state: 0) { _, _ in
            col().role(.document).children(names.map { name in
                col().role(name).key(name).size(280, 22).child(text("Content"))
            })
        }
        let html = try ToolingHTML.renderHTML(spec: spec, widths: [320], height: 480, document: true).html
        for name in names + ["document"] {
            #expect(html.contains("role=\"\(name)\""), "Missing exported \(name)")
        }
    }
}
