import Foundation
import Testing
@testable import Rune
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

@Suite("Wave 1B core and macOS accessibility parity (eff95e80..596e51e7)", .serialized)
@MainActor
struct Sync2921RuntimeA11yA11yTests {
    private func parse(_ json: String) -> [String: Any] {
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

    private func jsonStates(_ v: [String: Any]?) -> [String] { (v?["states"] as? [String]) ?? [] }
    private func jsonActions(_ v: [String: Any]?) -> [String] { (v?["actions"] as? [String]) ?? [] }

    // MARK: - 1. WAI-ARIA Setters, ariaDisabled, Incremental Diffs & JSON Dump

    @Test("ariaDisabled keeps focusability and .focus while blocking activation actions")
    func ariaDisabledFocusabilityAndGuards() throws {
        struct Pending {
            var pending = true
            var presses = 0
        }
        let rt = Runtime(state: Pending(), viewport: Vec2(320, 320), systemDark: true) { s, _ in
            col().wFull().gap(8).children([
                row().key("pending-a").role(.button).size(120, 32)
                    .focusable(true).ariaDisabled(s.pending)
                    .expanded(false)
                    .onClick { st, _ in st.presses += 1 }
                    .child(text("Saving A")),
                row().key("pending-b").role(.button).size(120, 32)
                    .ariaDisabled(s.pending).focusable(true)
                    .child(text("Saving B")),
                row().key("hard").role(.button).size(120, 32)
                    .focusable(true).disabled(true).ariaDisabled(true)
                    .child(text("Hard")),
                row().key("unfocusable-aria").role(.button).size(120, 32)
                    .ariaDisabled(true)
                    .child(text("Static")),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        for key in ["pending-a", "pending-b"] {
            let n = try #require(findNode(snap, key))
            #expect(n.isDisabled)
            #expect(n.isAriaDisabled)
            #expect(n.isFocusable)
            #expect(n.actions.contains(.focus))
            #expect(!n.actions.contains(.press))
            #expect(!n.actions.contains(.expand))
            let j = findJSON(json, key)
            #expect(jsonStates(j).contains("disabled"))
            #expect(jsonActions(j).contains("focus"))
            #expect(!jsonActions(j).contains("press"))
        }

        for key in ["hard", "unfocusable-aria"] {
            let n = try #require(findNode(snap, key))
            #expect(n.isDisabled)
            #expect(!n.actions.contains(.focus))
            #expect(!n.actions.contains(.press))
        }

        // Action::Focus succeeds on ariaDisabled, while Click/Expand are rejected.
        #expect(rt.accessibilityAction("pending-a", .focus, at: 0.1))
        rt.frame(at: 0.1)
        #expect(rt.focusedKey == "pending-a")
        #expect(!rt.accessibilityAction("pending-a", .press, at: 0.2))
        #expect(!rt.accessibilityAction("pending-a", .expand, at: 0.2))
        #expect(rt.state.presses == 0)

        // Clearing ariaDisabled emits an incremental update and restores actions.
        let state = AccessibilityTreeState()
        #expect(state.diff(root: rt.accessibilitySnapshot(), windowTitle: "W") != nil)
        #expect(state.diff(root: rt.accessibilitySnapshot(), windowTitle: "W") == nil)
        rt.update(at: 0.3) { s, _ in s.pending = false }
        rt.frame(at: 0.3)
        let upd = state.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        #expect(upd != nil)
        let restored = try #require(findNode(rt.accessibilitySnapshot(), "pending-a"))
        #expect(!restored.isDisabled && !restored.isAriaDisabled)
        #expect(restored.actions.contains(.press) && restored.actions.contains(.expand))
    }

    @Test("WAI-ARIA setters (required, multiselectable, hasPopup, orientation, autoComplete, current, controls, owns, inputMode, autofill) project, dump, and diff")
    func waiAriaSettersProjectDumpAndDiff() throws {
        struct Scene {
            var edit = TextEdit("Ap")
            var current: Current? = .page
            var autoComplete: AutoComplete? = .list
            var required = true
            var multi = true
        }
        let rt = Runtime(state: Scene(), viewport: Vec2(400, 400), systemDark: true) { s, _ in
            var link: El<Scene> = el().key("home").role(.link).label("Home").focusable(true).size(100, 24)
            if let cur = s.current { link = link.current(cur) }
            var combo: El<Scene> = textInput(key: "fruit", \Scene.edit)
                .singleLine().role(.combobox).label("Fruit").size(200, 24)
                .hasPopup(.listbox)
                .controls("popup-list")
                .owns("popup-list")
                .required(s.required)
                .inputMode(.search)
                .autofill(.name)
            if let ac = s.autoComplete { combo = combo.autoComplete(ac) }
            return col().wFull().gap(6).children([
                link,
                combo,
                el().key("tabs").role(.tabList).label("Tabs").orientation(.horizontal).size(200, 24),
                col().key("popup-list").role(.listbox).label("Fruits").multiselectable(s.multi).size(200, 60).children([
                    el().key("apple").role(.option).label("Apple").size(200, 20),
                ]),
                el().key("step").role(.listItem).label("Step 2").current(.step).size(100, 20),
                el().key("loc").role(.link).label("Docs").current(.location).size(100, 20),
                el().key("date").role(.button).label("27").current(.date).size(60, 20),
                el().key("time").role(.button).label("09:00").current(.time).size(60, 20),
                el().key("true-cur").role(.button).label("Active").current(.true).size(60, 20),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        let fruit = try #require(findNode(snap, "fruit"))
        #expect(fruit.role == .combobox)
        #expect(fruit.roleNameOverride == "editable-combo-box")
        #expect(fruit.hasPopup == .listbox)
        #expect(fruit.autoComplete == .list)
        #expect(fruit.isRequired)
        #expect(fruit.controls == ["popup-list"])
        #expect(fruit.owns == ["popup-list"])
        #expect(fruit.inputMode == .search)
        #expect(fruit.autofill == .name)

        let jFruit = try #require(findJSON(json, "fruit"))
        #expect(jFruit["role"] as? String == "editable-combo-box")
        #expect(jFruit["hasPopup"] as? String == "listbox")
        #expect(jFruit["autoComplete"] as? String == "list")
        #expect(jsonStates(jFruit).contains("required"))
        #expect(jFruit["controls"] as? [String] == ["popup-list"])
        #expect(jFruit["owns"] as? [String] == ["popup-list"])

        let list = try #require(findNode(snap, "popup-list"))
        #expect(list.isMultiselectable)
        #expect(jsonStates(findJSON(json, "popup-list")).contains("multiselectable"))

        let tabs = try #require(findNode(snap, "tabs"))
        #expect(tabs.orientation == .horizontal)
        #expect(findJSON(json, "tabs")?["orientation"] as? String == "horizontal")

        for (key, expected) in [("home", "page"), ("step", "step"), ("loc", "location"), ("date", "date"), ("time", "time"), ("true-cur", "true")] {
            #expect(findJSON(json, key)?["current"] as? String == expected)
        }

        // Incremental diffs detect changes to current, autoComplete, required, and multiselectable.
        let treeState = AccessibilityTreeState()
        #expect(treeState.diff(root: snap, windowTitle: "W") != nil)
        #expect(treeState.diff(root: snap, windowTitle: "W") == nil)

        rt.update(at: 0.1) { s, _ in
            s.current = .location
            s.autoComplete = .both
            s.required = false
            s.multi = false
        }
        rt.frame(at: 0.1)
        let upd = treeState.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        #expect(upd != nil && !(upd?.updatedNodes.isEmpty ?? true))
        let json2 = parse(rt.accessibilityJSON())
        #expect(findJSON(json2, "home")?["current"] as? String == "location")
        #expect(findJSON(json2, "fruit")?["autoComplete"] as? String == "both")
        #expect(!jsonStates(findJSON(json2, "fruit")).contains("required"))
        #expect(!jsonStates(findJSON(json2, "popup-list")).contains("multiselectable"))
    }

    // MARK: - 2. roleDescription WAI-ARIA 1.2 Gating

    @Test("roleDescription applies only to valid semantic roles and explicit groups, and diffs incrementally")
    func roleDescriptionGatingAndIncrementalUpdates() throws {
        struct Scene {
            var rd: String? = "card"
            var edit = TextEdit()
        }
        let rt = Runtime(state: Scene(), viewport: Vec2(400, 500), systemDark: true) { s, _ in
            var card: El<Scene> = el().key("card").role(.article).label("Row one").focusable(true).size(200, 24)
            if let rd = s.rd { card = card.roleDescription(rd) }
            return col().wFull().gap(4).children([
                card,
                row().key("implicit-btn").label("Jump").roleDescription("separator chip").size(100, 24)
                    .onClick { _, _ in }.child(text("Jump")),
                col().key("explicit-group").role("group").label("Slide 1").roleDescription("slide").size(200, 24),
                col().key("unlabelled-group").explicitGroupRole().roleDescriptionStatic("unlabelled slide").size(200, 24),
                textInput(key: "cmd", \Scene.edit).singleLine().label("Command").roleDescription("command bar").size(180, 24),
                // Ignored cases:
                el().key("plain-keyed").roleDescription("ignored").size(10, 10),
                el().key("plain-labelled").label("Box").roleDescription("ignored").size(10, 10),
                col().key("plain-scroll").scrollY().roleDescription("ignored").size(100, 40).child(el().size(100, 80)),
                el().key("role-pres").role(.presentation).roleDescription("ignored").size(10, 10),
                el().key("role-unknown").role("made-up").roleDescription("ignored").size(10, 10),
                el().key("role-empty").role("").roleDescription("ignored").size(10, 10),
                el().key("blank-rd").role(.article).roleDescription("   ").size(10, 10),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        for (key, expected) in [
            ("card", "card"),
            ("implicit-btn", "separator chip"),
            ("explicit-group", "slide"),
            ("unlabelled-group", "unlabelled slide"),
            ("cmd", "command bar"),
        ] {
            #expect(findNode(snap, key)?.roleDescription == expected, "node \(key)")
            #expect(findJSON(json, key)?["roleDescription"] as? String == expected, "json \(key)")
        }

        for key in ["plain-keyed", "plain-labelled", "plain-scroll", "role-unknown", "role-empty", "blank-rd"] {
            #expect(findNode(snap, key)?.roleDescription == nil, "\(key) must omit roleDescription")
            #expect(findJSON(json, key)?["roleDescription"] == nil, "\(key) JSON must omit roleDescription")
        }
        #expect(findNode(snap, "role-pres") == nil)

        // Incremental update on roleDescription change: "card" -> "tile" -> nil.
        let state = AccessibilityTreeState()
        #expect(state.diff(root: snap, windowTitle: "W") != nil)
        for next in ["tile", nil] as [String?] {
            rt.update(at: 0.1) { s, _ in s.rd = next }
            rt.frame(at: 0.1)
            let upd = state.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
            #expect(upd != nil)
            #expect(findNode(rt.accessibilitySnapshot(), "card")?.roleDescription == next)
        }
    }

    // MARK: - 3. LiveRegion.off & Role Defaults

    @Test("LiveRegion.off overrides status, alert, and log role defaults and suppresses announcements")
    func liveRegionOffOverridesRoleDefaults() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), systemDark: true) { _, _ in
            col().wFull().children([
                text("Ready").key("status-default").role(.status),
                text("Boom").key("alert-default").role(.alert),
                col().key("log-default").role("log").label("Activity"),
                text("Muted status").key("status-off").role(.status).liveRegion(.off),
                text("Muted alert").key("alert-off").role(.alert).liveRegion(.off),
                col().key("log-off").role("log").label("Silent log").liveRegion(.off),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        #expect(findNode(snap, "status-default")?.effectiveLiveRegion == .polite)
        #expect(findNode(snap, "alert-default")?.effectiveLiveRegion == .assertive)
        #expect(findNode(snap, "log-default")?.effectiveLiveRegion == .polite)
        #expect(findJSON(json, "log-default")?["role"] as? String == "log")

        for key in ["status-off", "alert-off", "log-off"] {
            let n = try #require(findNode(snap, key))
            #expect(n.liveRegion == nil)
            #expect(n.liveRegionOff)
            #expect(n.effectiveLiveRegion == .off)
            #expect(!jsonStates(findJSON(json, key)).contains("live-polite"))
            #expect(!jsonStates(findJSON(json, key)).contains("live-assertive"))
            #expect(AccessibilityTreeBuilder.liveAnnouncement(previous: nil, current: n) == nil)
        }
    }

    // MARK: - 4. Tooltip Fallback Naming (help) & Description Deduplication

    @Test("Unlabelled controls fall back to non-truncation help as accessible name without repeating description")
    func tooltipFallbackNamingAndDescriptionDedup() throws {
        struct S { var query = TextEdit() }
        let rt = Runtime(state: S(), viewport: Vec2(400, 320), systemDark: true) { _, _ in
            col().wFull().gap(4).children([
                row().key("rotate").role(.button).help("Rotate").onClick { _, _ in },
                row().key("rotate-desc").role(.button).help("Rotate").description("Turns 90 degrees").onClick { _, _ in },
                row().key("turn").role(.button).label("Turn").help("Rotate").onClick { _, _ in },
                row().key("shortcut").role(.button).help("Search").helpKeys([.cmd(), .text("K")]).onClick { _, _ in },
                row().key("trash").role(.button).help("Moves it to the Trash").onClick { _, _ in }.child(text("Delete")),
                row().key("save").role(.button).help("Save the file").onClick { _, _ in }.child(text("Save")),
                row().key("blank-help").role(.button).help("   ").onClick { _, _ in },
                row().key("cut-help").role(.button).helpWhenTruncated("Full text").onClick { _, _ in },
                text("Hello").key("plain-text").help("Greeting detail"),
                textInput(key: "search", \S.query).singleLine().placeholder("Find...").help("Search workspace"),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        #expect(findNode(snap, "rotate")?.label == "Rotate")
        #expect(findNode(snap, "rotate")?.help == nil)
        #expect(findJSON(json, "rotate")?["name"] as? String == "Rotate")
        #expect(findJSON(json, "rotate")?["description"] == nil)

        #expect(findNode(snap, "rotate-desc")?.label == "Rotate")
        #expect(findNode(snap, "rotate-desc")?.help == "Turns 90 degrees")

        #expect(findNode(snap, "turn")?.label == "Turn")
        #expect(findNode(snap, "turn")?.help == "Rotate")

        #expect(findNode(snap, "shortcut")?.label == "Search ⌘ K")
        #expect(findNode(snap, "shortcut")?.help == nil)

        // Child text wins over help; help stays description unless it starts with the name.
        #expect(findNode(snap, "trash")?.label == nil)
        #expect(findNode(snap, "trash")?.help == "Moves it to the Trash")
        #expect(findJSON(json, "trash")?["name"] as? String == "Delete")
        #expect(findJSON(json, "trash")?["description"] as? String == "Moves it to the Trash")

        #expect(findNode(snap, "save")?.label == nil)
        #expect(findNode(snap, "save")?.help == nil)

        #expect(findNode(snap, "blank-help")?.label == nil && findNode(snap, "blank-help")?.help == nil)
        #expect(findNode(snap, "cut-help")?.label == nil && findNode(snap, "cut-help")?.help == nil)

        #expect(findNode(snap, "plain-text")?.value == "Hello")
        #expect(findNode(snap, "plain-text")?.help == "Greeting detail")

        #expect(findNode(snap, "search")?.label == "Search workspace")
        #expect(findNode(snap, "search")?.placeholder == "Find...")
        #expect(findNode(snap, "search")?.help == nil)
    }

    // MARK: - 5. liveRangeValue, onSetValue, Pre-Commit Coalescing, Safe Ranges & ReadOnly Ancestors

    @Test("liveRangeValue reflects Live<Float> changes without a view commit")
    func liveRangeValueUpdatesWithoutCommit() throws {
        let level = Live<Float>(0.25)
        let rt = Runtime(state: 0, viewport: Vec2(240, 80), systemDark: true) { _, _ in
            el().key("meter").role(.progress).label("Upload")
                .rangeValue(0.25, min: 0.0, max: 1.0)
                .liveRangeValue(level)
                .size(180, 16)
        }
        rt.frame(at: 0)
        let commitsBefore = rt.commitCount
        #expect(abs((findNode(rt.accessibilitySnapshot(), "meter")?.range?.value ?? -1) - 0.25) < 0.001)

        level.set(0.75)
        #expect(rt.commitCount == commitsBefore)
        #expect(abs((findNode(rt.accessibilitySnapshot(), "meter")?.range?.value ?? -1) - 0.75) < 0.001)
    }

    @Test("onSetValue takes clamped numeric targets directly, spinbutton handles text+number, and pre-commit step requests do not stack")
    func directOnSetValueSpinbuttonAndStepCoalescing() throws {
        struct S {
            var directValue: Double = 20
            var seenDirect: [Double] = []
            var stepValue: Double = 20
            var seenSteps: [Int] = []
            var spinEdit = TextEdit("4")
            var spinNum: Double = 4
            var roEdit = TextEdit("Fixed")
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200), systemDark: true) { s, _ in
            col().wFull().children([
                // Direct onSetValue without rangeStep
                el().key("direct").role(.slider).label("Gain")
                    .rangeValue(s.directValue, min: 0, max: 100)
                    .size(160, 20)
                    .onSetValue { st, v, _ in
                        st.seenDirect.append(v)
                        st.directValue = v
                    },
                // Step-only slider
                el().key("stepped").role(.slider).label("Volume")
                    .rangeValue(s.stepValue, min: 0, max: 100).rangeStep(10)
                    .size(160, 20)
                    .onStep { st, d, _ in
                        st.seenSteps.append(d)
                        st.stepValue += Double(d) * 10
                    },
                // Spinbutton accepting both text and number
                textInput(key: "spin", \S.spinEdit).singleLine().role(.spinbutton).label("Count")
                    .rangeValue(s.spinNum, min: 0, max: 10)
                    .onSetValue { st, v, _ in st.spinNum = v; st.spinEdit = TextEdit("\(Int(v))") },
                // Ancestor readOnly propagates to descendant text input
                col().readOnly(true).child(
                    textInput(key: "ro", \S.roEdit).singleLine().label("Locked")
                ),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        #expect(findNode(snap, "direct")?.actions.contains(.setValue) == true)
        #expect(findNode(snap, "spin")?.role == .spinbutton)
        let roNode = try #require(findNode(snap, "ro"))
        #expect(roNode.isReadOnly)
        #expect(!roNode.actions.contains(.setValue))
        #expect(roNode.actions.contains(.focus))

        // Direct onSetValue accepts off-grid finite values and clamps to bounds.
        #expect(rt.accessibilityAction("direct", .setValue, value: .number(33.75), at: 0.1))
        #expect(rt.accessibilityAction("direct", .setValue, value: .number(150.0), at: 0.1))
        #expect(!rt.accessibilityAction("direct", .setValue, value: .number(.nan), at: 0.1))
        #expect(rt.state.seenDirect == [33.75, 100.0])

        // Repeated pre-commit SetValue on step-only slider does not stack steps.
        #expect(rt.accessibilityAction("stepped", .setValue, value: .number(50), at: 0.2))
        #expect(!rt.accessibilityAction("stepped", .setValue, value: .number(50), at: 0.2))
        #expect(rt.state.seenSteps == [3])
        #expect(rt.state.stepValue == 50)

        // AccessibilityLink numeric SetValue coalescing replaces older target on the same node.
        let link = AccessibilityLink()
        link.enqueueNumericSetValue(nodeID: "direct", value: 10)
        link.enqueueNumericSetValue(nodeID: "direct", value: 42)
        var drained: [(String, AccessibilityAction, String?)] = []
        _ = link.service(rootNode: nil, windowTitle: "W") { id, action, val in
            drained.append((id, action, val))
            return true
        }
        #expect(drained.count == 1)
        #expect(drained.first?.0 == "direct" && drained.first?.1 == .setValue && drained.first?.2 == "42.0")

        // Spinbutton supports both .number and .text SetValue.
        #expect(rt.accessibilityAction("spin", .setValue, value: .number(8), at: 0.3))
        #expect(rt.state.spinNum == 8)
        #expect(rt.accessibilityAction("spin", .setValue, value: .text("9"), at: 0.35))
        #expect(rt.state.spinEdit.text == "9")

        // Inherited readOnly rejects text SetValue while allowing selection.
        #expect(!rt.accessibilityAction("ro", .setValue, value: .text("Changed"), at: 0.4))
        #expect(rt.state.roEdit.text == "Fixed")
        #expect(rt.accessibilitySelectText("ro", range: 0..<3, at: 0.45))
        #expect(rt.state.roEdit.anchor == 0 && rt.state.roEdit.cursor == 3)
    }

    @Test("Unusable ranges advertise no SetValue while Increment/Decrement still step")
    func unusableRangesRejectSetValueButAllowStep() {
        struct S { var steps: [Int] = [] }
        let cases: [A11yRange] = [
            A11yRange(value: 5, min: .nan, max: 10, step: 1),
            A11yRange(value: 5, min: 0, max: .infinity, step: 1),
            A11yRange(value: 5, min: 10, max: 0, step: 1),
            A11yRange(value: .nan, min: 0, max: 10, step: 1),
            A11yRange(value: 5, min: 0, max: 10, step: 0),
            A11yRange(value: 5, min: 0, max: 10, step: -2),
        ]
        for range in cases {
            #expect(range.usableStep() == nil)
            let rt = Runtime(state: S(), viewport: Vec2(200, 60), systemDark: true) { _, _ in
                el().key("s").role(.slider).label("Amt")
                    .rangeValue(range.value, min: range.min, max: range.max)
                    .rangeStep(range.step ?? 0)
                    .onStep { st, d, _ in st.steps.append(d) }
            }
            rt.frame(at: 0)
            #expect(findNode(rt.accessibilitySnapshot(), "s")?.actions.contains(.setValue) == false)
            #expect(!rt.accessibilityAction("s", .setValue, value: .number(7), at: 0.1))
            #expect(rt.accessibilityAction("s", .increment, at: 0.2))
            #expect(rt.state.steps == [1])
        }
    }

    // MARK: - 6. Custom Accessibility Actions & Ancestor Delegation

    @Test("Custom accessibility actions compute deterministic IDs, deduplicate, dump JSON, and obey disabled/modal/inert guards")
    func customActionsPublishDispatchAndGuard() throws {
        struct S {
            var showPin = true
            var renamed = false
            var modalOpen = false
            var log: [String] = []
            var delegated = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 260), systemDark: true) { s, _ in
            var rowEl: El<S> = el().key("row-1").role(.article).label("Row one").focusable(true).size(200, 32)
                .a11yAction("", label: "Ignored") { st, _ in st.log.append("bad") }
                .a11yAction("blank", label: "   ") { st, _ in st.log.append("blank") }
            if s.showPin {
                rowEl = rowEl.a11yAction("pin", label: "Pin") { st, _ in st.log.append("pin") }
            }
            rowEl = rowEl
                .a11yAction("open", label: "Old Open") { st, _ in st.log.append("old") }
                .a11yAction("open", label: s.renamed ? "Open details" : "Open") { st, _ in st.log.append("open") }

            var root: El<S> = col().key("list").role(.listbox).label("List").wFull()
                .onA11yAction { st, _, _, _ in st.delegated += 1; return true }
                .children([
                    rowEl,
                    el().key("dis").role(.option).label("Dis").disabled(true)
                        .a11yAction("open", label: "Open") { st, _ in st.log.append("dis") },
                    el().key("aria-dis").role(.option).label("AriaDis").ariaDisabled(true)
                        .a11yAction("open", label: "Open") { st, _ in st.log.append("aria-dis") },
                    col().inert().child(
                        el().key("inert-item").role(.option).label("Inert")
                            .a11yAction("open", label: "Open") { st, _ in st.log.append("inert") }
                    ),
                ])
            if s.modalOpen {
                root = root.child(col().key("dlg").role(.dialog).label("Modal").modal().size(120, 60))
            }
            return root
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let rowNode = try #require(findNode(snap, "row-1"))
        #expect(!rowNode.actions.contains(.press), "custom actions do not make a non-pressable row pressable")
        #expect(rowNode.extraActions.contains("custom-action"))
        #expect(rowNode.customActions.count == 2)
        #expect(rowNode.customActions[0].description == "Pin")
        #expect(rowNode.customActions[1].description == "Open")
        let pinID = rowNode.customActions[0].id
        let openID = rowNode.customActions[1].id
        #expect(pinID != openID)

        let json = parse(rt.accessibilityJSON())
        let jRow = try #require(findJSON(json, "row-1"))
        #expect(jsonActions(jRow).contains("custom-action"))
        let jCustom = try #require(jRow["customActions"] as? [[String: Any]])
        #expect(jCustom.count == 2)
        #expect(jCustom[1]["id"] as? Int32 == openID || (jCustom[1]["id"] as? Int) == Int(openID))
        #expect(jCustom[1]["description"] as? String == "Open")

        // Duplicate "open" replaced handler in place.
        #expect(rt.accessibilityCustomAction("row-1", actionID: openID, at: 0.1))
        #expect(rt.state.log == ["open"])
        #expect(rt.state.delegated == 0, "custom actions never delegate")

        // Unknown ID rejected; disabled/ariaDisabled/inert rejected.
        #expect(!rt.accessibilityCustomAction("row-1", actionID: openID &+ 9999, at: 0.1))
        #expect(!rt.accessibilityCustomAction("dis", name: "open", at: 0.1))
        #expect(!rt.accessibilityCustomAction("aria-dis", name: "open", at: 0.1))
        #expect(!rt.accessibilityCustomAction("inert-item", name: "open", at: 0.1))

        // Removing sibling keeps "open"'s ID stable and triggers incremental diff.
        let state = AccessibilityTreeState()
        #expect(state.diff(root: snap, windowTitle: "W") != nil)
        rt.update(at: 0.2) { s, _ in s.showPin = false; s.renamed = true }
        rt.frame(at: 0.2)
        let snap2 = rt.accessibilitySnapshot()
        #expect(state.diff(root: snap2, windowTitle: "W") != nil)
        let row2 = try #require(findNode(snap2, "row-1"))
        #expect(row2.customActions.count == 1)
        #expect(row2.customActions[0].id == openID)
        #expect(row2.customActions[0].description == "Open details")
        #expect(!rt.accessibilityCustomAction("row-1", actionID: pinID, at: 0.2))

        // Modal occlusion blocks custom action.
        rt.update(at: 0.3) { s, _ in s.modalOpen = true }
        rt.frame(at: 0.3)
        #expect(!rt.accessibilityCustomAction("row-1", actionID: openID, at: 0.3))
        #expect(rt.state.delegated == 0)
    }

    @Test("Ancestor onA11yAction delegates composite item press innermost-first while letting own handlers win")
    func ancestorA11yActionDelegation() throws {
        struct S {
            var events: [String] = []
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 240), systemDark: true) { _, _ in
            col().key("outer").role(.region).label("Outer")
                .onA11yAction { st, target, action, _ in
                    st.events.append("outer:\(target):\(action.rawValue)")
                    return true
                }
                .child(
                    col().key("inner").role(.listbox).label("Inner")
                        .onA11yAction { st, target, action, _ in
                            st.events.append("inner:\(target):\(action.rawValue)")
                            return target == "handled-inner"
                        }
                        .children([
                            el().key("handled-inner").role(.option).label("A").size(100, 24),
                            el().key("bubble-outer").role(.option).label("B").size(100, 24),
                            el().key("own-click").role(.option).label("C").size(100, 24)
                                .onClick { st, _ in st.events.append("own") },
                            el().key("disabled-opt").role(.option).label("D").disabled(true).size(100, 24),
                        ])
                )
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        #expect(findNode(snap, "handled-inner")?.actions.contains(.press) == true)
        #expect(findNode(snap, "disabled-opt")?.actions.contains(.press) == false)

        #expect(rt.accessibilityAction("handled-inner", .press, at: 0.1))
        #expect(rt.accessibilityAction("bubble-outer", .press, at: 0.2))
        #expect(rt.accessibilityAction("own-click", .press, at: 0.3))
        #expect(!rt.accessibilityAction("disabled-opt", .press, at: 0.4))
        #expect(rt.state.events == [
            "inner:handled-inner:press",
            "inner:bubble-outer:press",
            "outer:bubble-outer:press",
            "own",
        ])
    }

    // MARK: - 7. Ordered Lists, Grids, Raw Roles, and Virtual Sets

    @Test("Ordered lists emit numeric listStyle and ignore list-marker in names; grids emit row/col counts and indices")
    func orderedListsGridsAndRawRoles() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 300), systemDark: true) { _, _ in
            col().wFull().children([
                col().key("ol").role(.list).listStart(3).children([
                    row().key("li-1").role(.listItem).focusable(true).children([
                        text("3.").role("list-marker"),
                        text("Third item"),
                    ]),
                    row().key("li-doc").role(.listItem).children([
                        text("4.").role("list-marker"),
                        text("Fourth item"),
                    ]),
                ]),
                col().key("grid").role(.grid).label("Sheet").rowCount(10).columnCount(4).children([
                    row().key("r1").role(.row).rowIndex(2).children([
                        text("Cell").key("c1").role(.gridCell).rowIndex(2).columnIndex(1),
                    ]),
                ]),
                col().key("feed").role("feed").label("News"),
                el().key("sb").role("scrollbar").label("Scroll").orientation(.vertical).size(12, 80),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let json = parse(rt.accessibilityJSON())

        let ol = try #require(findNode(snap, "ol"))
        #expect(ol.listStart == 3)

        let li = try #require(findNode(snap, "li-1"))
        #expect(li.listStyle == .numeric)
        #expect(findJSON(json, "li-1")?["listStyle"] as? String == "numeric")
        #expect(findJSON(json, "li-1")?["name"] as? String == "Third item")
        // Unfocused, unselected document list items read through their children (#2980).
        #expect(findJSON(json, "li-doc")?["name"] == nil)

        let grid = try #require(findNode(snap, "grid"))
        #expect(grid.rowCount == 10 && grid.columnCount == 4)
        let jGrid = try #require(findJSON(json, "grid"))
        #expect(jGrid["rowCount"] as? Int == 10 && jGrid["columnCount"] as? Int == 4)

        let cell = try #require(findNode(snap, "c1"))
        #expect(cell.rowIndex == 1 && cell.columnIndex == 0)
        let jCell = try #require(findJSON(json, "c1"))
        #expect(jCell["rowIndex"] as? Int == 2 && jCell["columnIndex"] as? Int == 1)

        #expect(findJSON(json, "feed")?["role"] as? String == "feed")
        #expect(findJSON(json, "sb")?["role"] as? String == "scroll-bar")
    }

    // MARK: - 8. Secure Containers & Secure Combobox Redaction

    @Test("Secure containers hide descendants and secure combobox strips completion, popup, and selection")
    func secureContainerAndComboboxRedaction() throws {
        struct S {
            var secret: TextEdit = {
                var e = TextEdit("hunter2")
                e.isSecure = true
                return e
            }()
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 240), systemDark: true) { _, _ in
            col().wFull().children([
                col().key("vault").secure(true).label("Vault").children([
                    text("TOP-SECRET-KEY").key("inner-secret"),
                ]),
                textInput(key: "sec-combo", \S.secret).singleLine()
                    .role(.combobox).label("Passphrase")
                    .autoComplete(.list)
                    .hasPopup(.listbox)
                    .controls("list")
                    .activeDescendant("opt1"),
                col().key("list").role(.listbox).child(
                    el().key("opt1").role(.option).label("Guess")
                ),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let jsonStr = rt.accessibilityJSON()
        #expect(!jsonStr.contains("TOP-SECRET-KEY"))
        #expect(!jsonStr.contains("hunter2"))

        let vault = try #require(findNode(snap, "vault"))
        #expect(vault.isSecure)
        #expect(vault.children.isEmpty)
        #expect(findNode(snap, "inner-secret") == nil)

        let combo = try #require(findNode(snap, "sec-combo"))
        #expect(combo.role == .passwordInput)
        #expect(combo.roleNameOverride == nil)
        #expect(combo.value == nil)
        #expect(combo.characterCount == nil)
        #expect(combo.textSelection == nil)
        #expect(combo.autoComplete == nil)
        #expect(combo.hasPopup == nil)
        #expect(combo.activeDescendant == nil)
        #expect(combo.controls.isEmpty)
    }

    // MARK: - 9. Modal Live-Region Muting

    @Test("Closing a modal mutes unchanged live regions across layout shifts and announces changed ones")
    func modalLiveRegionMuting() throws {
        struct S {
            var open = false
            var status = "Synced"
            var pad: Float = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 240), systemDark: true) { s, _ in
            var root: El<S> = col().size(320, 240).p(s.pad).children([
                text(s.status).key("status").role(.status),
            ])
            if s.open {
                root = root.child(
                    col().key("sheet").role(.dialog).label("Options").modal().size(180, 100)
                )
            }
            return root
        }
        rt.frame(at: 0)
        let treeState = AccessibilityTreeState()
        let snap0 = rt.accessibilitySnapshot()
        let statusPath = try #require(findNode(snap0, "status")?.runtimePath)
        _ = treeState.diff(root: snap0, windowTitle: "W")
        #expect(!treeState.isLiveMuted(runtimePath: statusPath))

        // Open modal: status hidden behind modal.
        rt.update(at: 0.1) { s, _ in s.open = true }
        rt.frame(at: 0.1)
        let snapOpen = rt.accessibilitySnapshot()
        #expect(findNode(snapOpen, "status") == nil)
        #expect(snapOpen.modalHiddenLiveRegions[.runtime(statusPath)] != nil)
        _ = treeState.diff(root: snapOpen, windowTitle: "W")

        // Close modal without changing status -> muted.
        rt.update(at: 0.2) { s, _ in s.open = false }
        rt.frame(at: 0.2)
        let snapClose = rt.accessibilitySnapshot()
        _ = treeState.diff(root: snapClose, windowTitle: "W")
        #expect(treeState.isLiveMuted(runtimePath: statusPath))

        // Layout shift while muted keeps it muted.
        rt.update(at: 0.3) { s, _ in s.pad = 16 }
        rt.frame(at: 0.3)
        _ = treeState.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        #expect(treeState.isLiveMuted(runtimePath: statusPath))

        // Text change unmutes.
        rt.update(at: 0.4) { s, _ in s.status = "Saving..." }
        rt.frame(at: 0.4)
        _ = treeState.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        #expect(!treeState.isLiveMuted(runtimePath: statusPath))

        // Open modal, change status while open, close -> NOT muted.
        rt.update(at: 0.5) { s, _ in s.open = true }
        rt.frame(at: 0.5)
        _ = treeState.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        rt.update(at: 0.6) { s, _ in s.status = "Done"; s.open = false }
        rt.frame(at: 0.6)
        _ = treeState.diff(root: rt.accessibilitySnapshot(), windowTitle: "W")
        #expect(!treeState.isLiveMuted(runtimePath: statusPath))
    }

    // MARK: - 10. Anchored Popup Modals

    @Test("Anchored popup modal keeps its anchor trigger readable while omitting isModal")
    func anchoredPopupModalKeepsTriggerReadable() throws {
        struct S { var clicked = 0 }
        let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { _, _ in
            col().wFull().children([
                row().key("bg-btn").role(.button).label("Background").size(100, 24).onClick { st, _ in st.clicked += 1 },
                row().key("trigger").role(.button).label("Fruit").size(100, 24).onClick { st, _ in st.clicked += 10 }
                    .child(text("Fruit")),
                col().key("popup").role(.listbox).label("Fruits").modal().anchored("trigger", side: .bottom).size(120, 80).children([
                    el().key("opt").role(.option).label("Apple").size(120, 24),
                ]),
            ])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let popup = try #require(findNode(snap, "popup"))
        #expect(!popup.isModal, "anchored listbox popup omits isModal")
        #expect(findNode(snap, "trigger") != nil, "anchor trigger stays readable")
        #expect(findNode(snap, "bg-btn") == nil, "unrelated background stays hidden")
        #expect(!rt.accessibilityAction("trigger", .press, at: 0.1), "anchor trigger stays inert to actions while popup modal is active")
        #expect(rt.state.clicked == 0)
    }

    // MARK: - 11. JSON Dump Canonical Actions & Two-Way Scroll

    @Test("AccessibilityDump canonicalActions includes scroll-right and custom-action and scrollXY emits all five scroll actions")
    func dumpCanonicalActionsAndTwoWayScroll() throws {
        #expect(AccessibilityDump.canonicalActions.contains("scroll-right"))
        #expect(AccessibilityDump.canonicalActions.contains("custom-action"))
        #expect(AccessibilityDump.canonicalActions.count == 17)

        let rt = Runtime(state: 0, viewport: Vec2(300, 200), systemDark: true) { _, _ in
            col().key("scroller").size(120, 80).scrollXY().child(
                el().size(400, 300).child(text("Inside").key("inside"))
            )
        }
        rt.frame(at: 0)
        let json = parse(rt.accessibilityJSON())
        let scroller = try #require(findJSON(json, "scroller"))
        let acts = jsonActions(scroller)
        for expected in ["scroll-up", "scroll-down", "scroll-left", "scroll-right", "set-scroll-offset"] {
            #expect(acts.contains(expected), "scroller actions \(acts) missing \(expected)")
        }
    }

    // MARK: - 12. Spoken Text, Replaced Inline Images, Resolved Link Hrefs & Bare Inline Icons

    @Test("Spoken text strips uncopied bytes, expands InlineImage.label, resolves link hrefs, and emits named bare inline icons")
    func spokenTextLinkHrefsAndInlineIcons() throws {
        // Uncopied padding & bidi isolates
        let s = "run \u{202f}\u{202f}\u{2066}ls\u{2069}\u{202f}\u{202f} now"
        let open = "run ".utf8.count
        let pad = "\u{202f}\u{202f}\u{2066}".utf8.count
        let close = s.utf8.count - " now".utf8.count
        let uncopiedEl: El<Int> = text(s).uncopied(open..<(open + pad)).uncopied((close - pad)..<close)
        #expect(A11ySpokenText.spokenText(for: uncopiedEl) == "run ls now")

        // Replaced InlineImage.label
        let img = InlineImage(pixels: Pixels(), width: 14, ascent: 9, descent: 2, label: "e to the x")
        let formulaEl: El<Int> = text("so $e^x$ grows").inlineImage(3..<8, img)
        #expect(A11ySpokenText.spokenText(for: formulaEl) == "so e to the x grows")
        #expect(A11ySpokenText.extractSlice(
            content: "so $e^x$ grows", range: 0..<14, pills: formulaEl.pillChips, mode: .copy
        ) == "so $e^x$ grows")

        // Link href resolution
        #expect(A11ySpokenText.resolvedLinkHref(id: "https://example.com/a", policy: .absolute) == "https://example.com/a")
        #expect(A11ySpokenText.resolvedLinkHref(id: "javascript:alert(1)", policy: .relative) == nil)
        #expect(A11ySpokenText.resolvedLinkHref(id: "file:///etc/passwd", policy: .relative) == nil)
        #expect(A11ySpokenText.resolvedLinkHref(id: "#guide-title", policy: .relative) == "#guide-title")
        #expect(A11ySpokenText.resolvedLinkHref(id: "opaque-id", policy: .absolute) == nil)
        #expect(A11ySpokenText.resolvedLinkHref(id: "https://example.com", href: "javascript:bad", policy: .absolute) == nil)
        #expect(A11ySpokenText.resolvedLinkHref(id: "https://example.com", redacted: true, policy: .absolute) == nil)

        // Named bare inline icon emits `.image` child (byte offset 7 = start of "ok")
        let svg = SVGIcon(viewBox: 16, paths: ["M0 0 L16 16"], body: "<circle cx='8' cy='8' r='6'/>")
        let rt = Runtime(state: 0, viewport: Vec2(300, 100), systemDark: true) { _, _ in
            text("Status ok").key("line").inlineIcon(at: 7, InlineIcon(icon: svg), label: "Verified", help: "Signed commit")
        }
        rt.frame(at: 0)
        let lineNode = try #require(findNode(rt.accessibilitySnapshot(), "line"))
        let iconChild = try #require(lineNode.children.first { $0.role == .image })
        #expect(iconChild.label == "Verified")
        #expect(iconChild.help == "Signed commit")
    }

    // MARK: - 13. Reduce Transparency, SystemTextScale & macOS VoiceOver Parity

    @Test("Reduce Transparency and SystemTextScale parse presets, sanitize bounds, and apply capture presets")
    func reduceTransparencyAndTextScale() {
        #expect(SystemPreferences.reducedTransparencyPreset(["RUNE_REDUCE_TRANSPARENCY": "1"]) == true)
        #expect(SystemPreferences.reducedTransparencyPreset(["RUNE_REDUCE_TRANSPARENCY": "0"]) == false)
        #expect(SystemPreferences.reducedTransparencyPreset([:]) == false)
        #expect(SystemPreferences.windowsEnableTransparencyIsReduced(0) == true)
        #expect(SystemPreferences.windowsEnableTransparencyIsReduced(1) == false)

        #expect(SystemTextScale.sanitize(.nan) == nil)
        #expect(SystemTextScale.sanitize(0.0) == nil)
        #expect(SystemTextScale.sanitize(0.2) == SystemTextScale.minScale)
        #expect(SystemTextScale.sanitize(5.0) == SystemTextScale.maxScale)
        #expect(abs((SystemTextScale.fromWindowsPercent(150) ?? 0) - 1.5) < 0.001)
        #expect(abs((SystemTextScale.fromIOSBodyPoints(21.25) ?? 0) - 1.25) < 0.001)
        #expect((SystemTextScale.fromIOSCategory("UIContentSizeCategoryAccessibilityExtraLarge") ?? 0) > 2.0)
        #expect((SystemTextScale.fromIOSCategory("UICTContentSizeCategoryAccessibilityXL") ?? 0) > 2.0)
        #expect(SystemTextScale.parseEnv("1.4") == 1.4)
        #expect(SystemTextScale.parseEnv("bad") == nil)

        let rt = Runtime(state: 0, viewport: Vec2(200, 100), systemDark: true) { _, _ in el() }
        rt.applyCapturePresets([
            "RUNE_REDUCE_TRANSPARENCY": "1",
            "RUNE_TEXT_SCALE": "1.5",
        ])
        #expect(rt.systemReducedTransparency())
        #expect(abs(rt.systemTextScale() - 1.5) < 0.001)
    }

    #if os(macOS) && canImport(AppKit)
    final class CustomActionBox: @unchecked Sendable {
        var calls: [(String, Int32)] = []
    }

    @Test("macOS AppKit maps ScrollView->AXScrollArea, scrollbar->AXScrollBar, ARIA attributes, custom actions, and native child NSViews")
    func macOSVoiceOverParityAndNativeChildExposure() throws {
        // Role mappings
        #expect(AppKitAccessibilityMapper.nsRole(for: .scrollView) == .scrollArea)
        #expect(AppKitAccessibilityMapper.nsRole(for: .group, roleNameOverride: "scroll-bar") == .scrollBar)
        #expect(AppKitAccessibilityMapper.nsRole(for: .group, roleNameOverride: "scrollbar") == .scrollBar)

        // RuneNSAccessibilityElement Wave 1B attributes + custom action dispatch
        let box = CustomActionBox()
        let openAction = AccessibilityCustomAction(id: AccessibilityCustomAction.hashID("open"), name: "open", description: "Open")
        let node = AccessibilityNode(
            id: "nav-item",
            role: .link,
            roleDescription: "nav chip",
            label: "Home",
            frame: .fromXYWH(10, 10, 120, 28),
            hasPopup: .menu,
            orientation: .horizontal,
            autoComplete: .list,
            current: .page,
            isDisabled: false,
            isAriaDisabled: true,
            isRequired: true,
            actions: [.focus],
            customActions: [openAction]
        )
        let el = AppKitAccessibilityMapper.buildElement(
            from: node,
            onCustomAction: { target, actionID in box.calls.append((target, actionID)) }
        )
        #expect(el.accessibilityRoleDescription() == "nav chip")
        #expect(el.isAccessibilityRequired())
        #expect(el.accessibilityOrientation() == .horizontal)
        #expect(!el.isAccessibilityEnabled(), "ariaDisabled reports disabled to VoiceOver")
        #expect(el.accessibilityCustomAttributeValue("AXARIACurrent") as? String == "page")
        #expect(el.accessibilityCustomAttributeValue("AXHasPopup") as? String == "menu")
        #expect(el.accessibilityCustomAttributeValue("AXAutoComplete") as? String == "list")

        let custom = el.accessibilityCustomActions() ?? []
        #expect(custom.count == 1)
        #expect(custom[0].name == "Open")
        let handler = try #require(custom[0].handler)
        #expect(handler())
        #expect(box.calls.count == 1 && box.calls[0].0 == "nav-item" && box.calls[0].1 == openAction.id)

        // Native child NSViews exposed in MacOSAccessibilityHost while skipping hidden views & RuneMaterialHost
        final class FakeRuneMaterialHost: NSView {}
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let nativeBtn = NSButton(frame: NSRect(x: 10, y: 10, width: 80, height: 24))
        nativeBtn.title = "Native"
        let hiddenView = NSButton(frame: NSRect(x: 10, y: 50, width: 80, height: 24))
        hiddenView.isHidden = true
        let backdrop = FakeRuneMaterialHost(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        parent.addSubview(backdrop)
        parent.addSubview(hiddenView)
        parent.addSubview(nativeBtn)

        let host = MacOSAccessibilityHost()
        let root = AccessibilityNode(id: "root", role: .group, frame: .fromXYWH(0, 0, 300, 200), children: [
            AccessibilityNode(id: "rune-btn", role: .button, label: "Rune", frame: .fromXYWH(120, 10, 80, 24), actions: [.press]),
        ])
        host.update(tree: root, parentView: parent) { _, _ in }

        let exposed = host.accessibilityChildren()
        #expect(exposed.count == 2, "anonymous root unwraps to rune-btn plus the single visible native button")
        #expect(exposed.contains(where: { ($0 as? RuneNSAccessibilityElement)?.nodeId == "rune-btn" }))
        #expect(exposed.contains(where: { ($0 as AnyObject) === nativeBtn || ($0 as AnyObject) === nativeBtn.cell }), "visible native child NSView exposed")
        #expect(!exposed.contains(where: { ($0 as AnyObject) === hiddenView || ($0 as AnyObject) === hiddenView.cell }), "hidden native subview skipped")
        #expect(!exposed.contains(where: { ($0 as AnyObject) === backdrop }), "RuneMaterialHost backdrop skipped")
    }

    @Test("MacOSAccessibilityHost suppresses unchanged live-region re-announcements across modal close and updates liveRangeValue without commit")
    func macOSHostModalLiveMutingAndLiveRangeStamp() throws {
        struct S {
            var open = false
            var status = "Synced"
        }
        let gauge = Live<Float>(0.2)
        let rt = Runtime(state: S(), viewport: Vec2(320, 200), systemDark: true) { s, _ in
            var root: El<S> = col().size(320, 200).children([
                text(s.status).key("status").role(.status),
                el().key("gauge").role(.progress).label("Progress")
                    .rangeValue(0.2, min: 0, max: 1).liveRangeValue(gauge).size(100, 12),
            ])
            if s.open {
                root = root.child(col().key("dlg").role(.dialog).label("Dialog").modal().size(150, 80))
            }
            return root
        }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let host = MacOSAccessibilityHost()
        let callbacks = MacOSAccessibilityCallbacks(onSelectText: nil, onSetValue: nil) { _, _ in }
        host.activate()

        rt.frame(at: 0)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)

        // Live range change updates host even without a view commit.
        let commits = rt.commitCount
        gauge.set(0.8)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)
        #expect(rt.commitCount == commits)
        let topElements = host.accessibilityChildren().compactMap { $0 as? RuneNSAccessibilityElement }
        let allElements = topElements + topElements.flatMap { ($0.accessibilityChildren() as? [RuneNSAccessibilityElement]) ?? [] }
        let gaugeEl = try #require(allElements.first { $0.nodeId == "gauge" })
        #expect(abs(((gaugeEl.accessibilityValue() as? NSNumber)?.doubleValue ?? -1) - 0.8) < 0.001)

        // Open and close modal with unchanged status -> no spurious live-region announcement on close.
        rt.update(at: 0.1) { s, _ in s.open = true }
        rt.frame(at: 0.1)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)

        rt.update(at: 0.2) { s, _ in s.open = false }
        rt.frame(at: 0.2)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)
        #expect(host.lastSpoken.isEmpty, "unchanged status must not re-announce when modal closes")

        // Changing status unmutes and announces once.
        rt.update(at: 0.3) { s, _ in s.status = "Saved" }
        rt.frame(at: 0.3)
        host.synchronize(rt, in: view, force: false, callbacks: callbacks)
        #expect(host.lastSpoken.contains(where: { $0.text.contains("Saved") }))
    }
    #endif

    @Test("Ancestor disabled/ariaDisabled blocks descendant activation, a11yTakes(.setValue) respects ancestor readOnly/range usability, and unhandled setValue delegates")
    func ancestorDisabledSetValueTakesAndDelegation() throws {
        struct S {
            var clicks = 0
            var customHits = 0
            var edit = TextEdit("hello")
            var roEdit = TextEdit("locked")
            var delegated: [(String, AccessibilityAction)] = []
        }
        let rt = Runtime(state: S(), viewport: Vec2(360, 260), systemDark: true) { _, _ -> El<S> in
            let hardBox: El<S> = col().key("hard-box").disabled(true).children([
                el().key("hard-btn").role(.button).label("Hard").focusable(true).size(80, 24)
                    .onClick { st, _ in st.clicks += 1 }
                    .a11yAction("act", label: "Act") { st, _ in st.customHits += 1 },
                textInput(key: "hard-in", \S.edit).singleLine().label("Hard input"),
            ])
            let ariaBox: El<S> = col().key("aria-box").ariaDisabled(true).children([
                el().key("aria-btn").role(.button).label("Soft").focusable(true).size(80, 24)
                    .onClick { st, _ in st.clicks += 1 },
            ])
            let roWrap: El<S> = col().key("ro-wrap").readOnly(true).onA11yAction { st, target, action, _ in
                st.delegated.append((target, action))
                return true
            }.child(
                textInput(key: "ro-field", \S.roEdit).singleLine().label("ReadOnly")
            )
            let delList: El<S> = col().key("del-list").role(.listbox).onA11yAction { st, target, action, _ in
                st.delegated.append((target, action))
                return true
            }.children([
                el().key("opt-1").role(.option).label("Item 1").focusable(true).size(100, 24),
                el().key("bad-slider").role(.slider).label("Bad")
                    .rangeValue(5, min: 10, max: 0).rangeStep(1).size(100, 20)
                    .onStep { _, _, _ in },
            ])
            return col().size(360, 260).children([hardBox, ariaBox, roWrap, delList])
        }
        rt.frame(at: 0)

        let snap = rt.accessibilitySnapshot()
        let hardBtn = try #require(findNode(snap, "hard-btn"))
        #expect(hardBtn.isDisabled)
        #expect(!hardBtn.isFocusable)
        #expect(hardBtn.actions.isEmpty)
        #expect(hardBtn.customActions.isEmpty)
        #expect(!rt.accessibilityAction("hard-btn", .press, at: 0.1))
        #expect(!rt.accessibilityAction("hard-btn", .focus, at: 0.1))
        #expect(!rt.accessibilityCustomAction("hard-btn", name: "act", at: 0.1))
        #expect(!rt.accessibilityAction("hard-in", .setValue, value: .text("nope"), at: 0.1))
        #expect(rt.state.clicks == 0 && rt.state.customHits == 0 && rt.state.edit.text == "hello")

        let ariaBtn = try #require(findNode(snap, "aria-btn"))
        #expect(ariaBtn.isDisabled)
        #expect(ariaBtn.isFocusable)
        #expect(ariaBtn.actions.contains(.focus))
        #expect(!ariaBtn.actions.contains(.press))
        #expect(rt.accessibilityAction("aria-btn", .focus, at: 0.15))
        #expect(!rt.accessibilityAction("aria-btn", .press, at: 0.15))
        #expect(rt.state.clicks == 0)

        // AccessibilityTreeBuilder.project(elements:...) agrees on inherited disabled.
        let elSnap = AccessibilityTreeBuilder.project(elements: rt.elements(), focusedPath: nil, viewport: Vec2(360, 260))
        #expect(findNode(elSnap, "hard-btn")?.isDisabled == true)
        #expect(findNode(elSnap, "hard-btn")?.actions.isEmpty == true)
        #expect(findNode(elSnap, "aria-btn")?.isDisabled == true)
        #expect(findNode(elSnap, "aria-btn")?.actions.contains(.press) == false)

        // Read-only input inside ancestor readOnly rejects SetValue and does NOT bubble to delegate.
        let roFlat = try #require(rt.flatNodes.first { $0.key == "ro-field" })
        #expect(!rt.a11yTakes(.setValue, on: roFlat))
        #expect(!rt.accessibilityAction("ro-field", .setValue, value: .text("changed"), at: 0.2))
        #expect(rt.state.roEdit.text == "locked")
        #expect(rt.state.delegated.isEmpty)

        // Unusable range slider reports a11yTakes(.setValue) == false.
        let badFlat = try #require(rt.flatNodes.first { $0.key == "bad-slider" })
        #expect(!rt.a11yTakes(.setValue, on: badFlat))

        // Unhandled SetValue on plain option delegates to ancestor El.onA11yAction.
        #expect(rt.accessibilityAction("opt-1", .setValue, value: .text("x"), at: 0.25))
        #expect(rt.state.delegated.count == 1)
        #expect(rt.state.delegated.first?.0 == "opt-1" && rt.state.delegated.first?.1 == AccessibilityAction.setValue)
    }
}
