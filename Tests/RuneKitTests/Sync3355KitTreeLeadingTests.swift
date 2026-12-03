import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/tree/leading_tests.rs` (`TreeItem::leading`, `Tree::checkboxes`,
/// upstream db1c0bc2b).
@Suite("Sync3355 Kit Tree leading + checkboxes")
struct Sync3355KitTreeLeadingTests {
    // MARK: helpers

    private static func row<S>(_ rt: Runtime<S>, _ id: String) -> ElementInfo {
        rt.elements().first { $0.role == .treeItem && $0.key == id }!
    }

    private static func rowChild<S>(_ rt: Runtime<S>, _ id: String, _ suffix: String) -> ElementInfo? {
        // Swift element paths spell keyed segments `@key` (`/@leading/@checkbox`).
        let keyed = suffix.split(separator: "/").map { "/@\($0)" }.joined()
        let target = row(rt, id).path + keyed
        return rt.elements().first { $0.path == target }
    }

    private static func click<S>(_ rt: Runtime<S>, _ r: [Float], at t: Double) {
        let p = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
        rt.pointerDown(at: p, at: t)
        rt.pointerUp(at: p, at: t)
        rt.frame(at: t)
    }

    private static func key<S>(_ rt: Runtime<S>, _ k: Key, at t: Double) {
        _ = rt.keyDown(KeyEvent(key: k, mods: .none), at: t)
        rt.frame(at: t)
    }

    // MARK: TreeItem.leading

    struct LeadingApp {
        var files: TreeModel<FileNode<Int>>
        var chevronOnly: Bool
        var leadingClicks: [String] = []
        var selected: [String] = []
        var toggled: [String] = []
    }

    private static func sampleTree() -> TreeModel<FileNode<Int>> {
        var m = FileTreeBuilder(compactFolders: false, key: "lead-tree")
            .build([("src/a.rs", 0), ("src/b.rs", 0), ("README.md", 0)])
        m.setExpanded("src", true)
        return m
    }

    private static func leadingRuntime(chevronOnly: Bool) -> Runtime<LeadingApp> {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(
            state: LeadingApp(files: sampleTree(), chevronOnly: chevronOnly),
            viewport: Vec2(320, 200),
            systemDark: true
        ) { s, cx in
            let style = TreeStyle.fromKit(k).chevronOnlyFolders(s.chevronOnly)
            return col().size(320, 200).child(
                Tree(\LeadingApp.files, label: { $0.name })
                    .name("Files")
                    .style(style)
                    .row { node, r in
                        let id = node.path
                        let lead: El<LeadingApp>
                        if node.path == "README.md" {
                            // A plain leading element keeps its own role and name in the treeitem.
                            lead = el()
                                .key("lead-box")
                                .role(.checkbox)
                                .label("Pin README")
                                .size(16, 16)
                                .focusable(true)
                                .onClick { s, _ in s.leadingClicks.append(id) }
                        } else {
                            lead = Checkbox<LeadingApp>(checked: false)
                                .label("Include \(node.name)")
                                .hideLabel()
                                .onToggle { s in s.leadingClicks.append(id) }
                                .build(k)
                        }
                        return TreeRowItem.file(node, row: r).leading(lead)
                    }
                    .onSelect { s, id, _ in s.selected.append(id) }
                    .onToggle { s, id, _, _ in s.toggled.append(id) }
                    .build(s, cx: cx, kit: k)
                    .h(200)
            )
        }
        rt.frame(at: 0)
        return rt
    }

    @Test("leading sits between chevron and icon, centred, aligned by depth")
    func leadingPlacement() throws {
        for chevronOnly in [false, true] {
            let rt = Self.leadingRuntime(chevronOnly: chevronOnly)
            let style = TreeStyle.fromKit(Kit.neutral(dark: true))
            let srcRow = Self.row(rt, "src")
            let srcChev = try #require(Self.rowChild(rt, "src", "/chevron"))
            let srcLead = try #require(Self.rowChild(rt, "src", "/leading"))
            let srcLabel = try #require(Self.rowChild(rt, "src", "/label"))
            let readmeLead = try #require(Self.rowChild(rt, "README.md", "/leading"))
            let readmeIcon = try #require(Self.rowChild(rt, "README.md", "/icon"))
            let childLead = try #require(Self.rowChild(rt, "src/a.rs", "/leading"))
            let childIcon = try #require(Self.rowChild(rt, "src/a.rs", "/icon"))

            #expect(srcChev.rect[0] + srcChev.rect[2] <= srcLead.rect[0] + 0.5)
            #expect(srcLead.rect[0] + srcLead.rect[2] <= srcLabel.rect[0] + 0.5)
            #expect(readmeLead.rect[0] + readmeLead.rect[2] <= readmeIcon.rect[0] + 0.5)
            #expect(childLead.rect[0] + childLead.rect[2] <= childIcon.rect[0] + 0.5)

            let rowCy = srcRow.rect[1] + srcRow.rect[3] * 0.5
            let leadCy = srcLead.rect[1] + srcLead.rect[3] * 0.5
            #expect(abs(rowCy - leadCy) < 0.75)
            #expect(abs(srcLead.rect[0] - readmeLead.rect[0]) < 0.5, "chevronOnly=\(chevronOnly)")
            #expect(abs((childLead.rect[0] - srcLead.rect[0]) - style.indent) < 0.5, "chevronOnly=\(chevronOnly)")
        }
    }

    @Test("pressing the leading element never selects or toggles the row")
    func leadingIsolatesClicks() throws {
        let rt = Self.leadingRuntime(chevronOnly: false)
        let lead = try #require(Self.rowChild(rt, "src", "/leading")).rect
        Self.click(rt, lead, at: 0.01)
        #expect(rt.state.leadingClicks == ["src"])
        #expect(rt.state.selected.isEmpty)
        #expect(rt.state.toggled.isEmpty)
        #expect(rt.state.files.isExpanded("src"))

        let label = try #require(Self.rowChild(rt, "README.md", "/label")).rect
        Self.click(rt, label, at: 0.5)
        #expect(rt.state.selected == ["README.md"])
        #expect(rt.state.leadingClicks == ["src"])
    }

    @Test("a plain leading element keeps its own role and name; the leading wrapper is presentational")
    func plainLeadingPreservesA11y() throws {
        let rt = Self.leadingRuntime(chevronOnly: false)
        #expect(Self.row(rt, "README.md").role == .treeItem)
        let wrapper = try #require(Self.rowChild(rt, "README.md", "/leading"))
        #expect(wrapper.role == .presentation, "leading wrapper must be omitted from the a11y tree")
        let box = try #require(Self.rowChild(rt, "README.md", "/leading/lead-box"))
        #expect(box.role == .checkbox)
        #expect(box.label == "Pin README")
        #expect(!box.a11yHidden)
    }

    // MARK: Tree.checkboxes

    struct CheckApp {
        var files: TreeModel<FileNode<Int>>
        var checked: Set<String>
        var opened: [String] = []
        var selected: [String] = []
        var toggled: [String] = []
        var setCalls: [String] = []

        static let leaves = ["src/a.rs", "src/b.rs", "tests/t.rs", "docs/guide.md"]

        func checkState(_ id: String) -> Bool? {
            let under = Self.leaves.filter { $0.hasPrefix(id + "/") }
            if under.isEmpty { return checked.contains(id) }
            let on = under.filter { checked.contains($0) }.count
            if on == 0 { return false }
            if on == under.count { return true }
            return nil
        }

        mutating func setChecked(_ id: String, _ on: Bool) {
            setCalls.append("\(id)=\(on)")
            let under = Self.leaves.filter { $0.hasPrefix(id + "/") }
            for leaf in under.isEmpty ? [id] : under {
                if on { checked.insert(leaf) } else { checked.remove(leaf) }
            }
        }
    }

    private static func checkRuntime(rtl: Bool = false) -> Runtime<CheckApp> {
        let k = Kit.neutral(dark: true)
        var files = FileTreeBuilder(compactFolders: false, key: "chk-tree")
            .build(CheckApp.leaves.map { ($0, 0) })
        files.setExpanded("src", true)
        let rt = Runtime(
            state: CheckApp(files: files, checked: ["src/a.rs", "tests/t.rs"]),
            viewport: Vec2(320, 260),
            systemDark: true
        ) { s, cx in
            let root: El<CheckApp> = col().size(320, 260).child(
                Tree(\CheckApp.files, label: { $0.name })
                    .name("Files")
                    .rightToLeft(rtl)
                    .row { node, r in TreeRowItem.file(node, row: r) }
                    .checkboxes(
                        get: { s, id in s.checkState(id) },
                        set: { s, id, on, _ in s.setChecked(id, on) }
                    )
                    .onSelect { s, id, _ in s.selected.append(id) }
                    .onOpen { s, id, _ in s.opened.append(id) }
                    .onToggle { s, id, _, _ in s.toggled.append(id) }
                    .build(s, cx: cx, kit: k)
                    .h(220)
            )
            return rtl ? root.dir(.rtl) : root
        }
        rt.frame(at: 0)
        return rt
    }

    @Test("checkboxes report checked / unchecked / mixed on each treeitem")
    func checkboxesA11yStates() {
        let rt = Self.checkRuntime()
        #expect(Self.row(rt, "src").checked == .mixed)
        #expect(Self.row(rt, "src").expanded == true)
        #expect(Self.row(rt, "tests").checked == .trueState)
        #expect(Self.row(rt, "docs").checked == .falseState)
        #expect(Self.row(rt, "src/a.rs").checked == .trueState)
        #expect(Self.row(rt, "src/b.rs").checked == .falseState)
        // The visual checkbox is hidden from assistive tech: the treeitem carries the state.
        let cb = Self.rowChild(rt, "src", "/leading/checkbox")
        #expect(cb?.a11yHidden == true)
    }

    @Test("clicking a checkbox toggles it without selecting, opening or collapsing the row")
    func checkboxClickIsolated() throws {
        let rt = Self.checkRuntime()
        let cb = try #require(Self.rowChild(rt, "src/b.rs", "/leading/checkbox")).rect
        Self.click(rt, cb, at: 0.01)
        #expect(rt.state.setCalls == ["src/b.rs=true"])
        #expect(rt.state.checkState("src") == true)
        #expect(Self.row(rt, "src").checked == .trueState)
        #expect(rt.state.selected.isEmpty)
        #expect(rt.state.toggled.isEmpty)

        let srcCb = try #require(Self.rowChild(rt, "src", "/leading/checkbox")).rect
        Self.click(rt, srcCb, at: 0.5)
        #expect(rt.state.setCalls.last == "src=false")
        #expect(rt.state.files.isExpanded("src"))
        #expect(rt.state.toggled.isEmpty)
    }

    @Test("leading and checkboxes work in RTL")
    func leadingAndCheckboxesRTL() throws {
        let rt = Self.checkRuntime(rtl: true)
        let chev = try #require(Self.rowChild(rt, "src", "/chevron")).rect
        let lead = try #require(Self.rowChild(rt, "src", "/leading")).rect
        let label = try #require(Self.rowChild(rt, "src", "/label")).rect
        #expect(chev[0] >= lead[0] + lead[2] - 0.5, "RTL chevron right of leading: chev=\(chev) lead=\(lead)")
        #expect(lead[0] >= label[0] + label[2] - 0.5, "RTL leading right of label: lead=\(lead) label=\(label)")

        let cb = try #require(Self.rowChild(rt, "src", "/leading/checkbox")).rect
        Self.click(rt, cb, at: 0.01)
        #expect(rt.state.checkState("src") == true)
        #expect(rt.state.selected.isEmpty)
        #expect(rt.state.toggled.isEmpty)
    }

    @Test("Space toggles the cursor row's checkbox and Return still opens")
    func spaceTogglesReturnOpens() {
        let rt = Self.checkRuntime()
        Self.key(rt, .tab, at: 0)
        Self.key(rt, .end, at: 0.01)
        let cursor = rt.state.files.cursorID
        #expect(cursor != nil)
        guard let cursor else { return }
        let before = rt.state.checkState(cursor)
        Self.key(rt, .text(" "), at: 0.02)
        #expect(rt.state.checkState(cursor) == (before != true))
        // Key repeat never re-toggles.
        _ = rt.keyDown(KeyEvent(key: .text(" ")), isRepeat: true, at: 0.03)
        #expect(rt.state.setCalls.count == 1)
        if !rt.state.files.isBranch(cursor) {
            Self.key(rt, .enter, at: 0.04)
            #expect(rt.state.opened == [cursor])
            #expect(rt.state.setCalls.count == 1)
        }
    }
}
