import Foundation
import RuneMotion
import Testing
@testable import Rune

/// Port of upstream `crates/rune/src/a11y/ios_tests.rs` (f64ce275d: VoiceOver / Switch Control /
/// Voice Control). Upstream builds AccessKit `TreeUpdate`s with node-local bounds, transforms and
/// a scaled root; Swift's projected `AccessibilityNode` tree already carries view-space logical
/// frames, so the hand-built trees here use the frames upstream's transforms resolve to.
@Suite("Upstream f64ce275d iOS accessibility (a11y/ios_tests.rs)", .serialized)
@MainActor
struct Sync3355MobileIOSA11yTests {
    @Test func settingsWakeEvenWithNoClientAndDrainOnce() {
        let rt = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ in el().size(200, 100) }
        let contrast = SystemPreferences.increasedContrast()
        let transparency = SystemPreferences.reducedTransparency()
        rt.setSystemIncreasedContrast(!contrast)
        rt.setSystemReducedTransparency(!transparency)
        rt.frame(at: 0)
        let wakes = WakeCounter()
        let adapter = IOSAccessibilityAdapter { wakes.bump() }
        adapter.requestSettingsRefresh()
        adapter.requestSettingsRefresh()
        #expect(wakes.count == 1)
        #expect(rt.systemIncreasedContrast() != contrast)
        #expect(adapter.receive(rt))
        #expect(!adapter.isActive)
        #expect(rt.systemIncreasedContrast() == contrast)
        #expect(rt.systemReducedTransparency() == transparency)
        #expect(!adapter.receive(rt))
    }

    @Test func nativeHierarchySharesTheProjectedTreeAndReleasesItOnDetach() throws {
        let rt = Runtime(state: "Jan", viewport: Vec2(200, 100)) { title, _ in
            col().key("sales").role(.table).rowCount(1).columnCount(2)
                .child(row().role(.row).rowIndex(1)
                    .child(text(title).key("month").role(.columnHeader).columnIndex(1).a11yColumnSpan(2)))
        }
        rt.frame(at: 0)
        let adapter = IOSAccessibilityAdapter()
        adapter.exportsHierarchy = true
        _ = adapter.syncImmediate(rt)
        let root = try #require(adapter.takeHierarchy())
        #expect(root.columnCount == 2)
        #expect(root.children.first?.children.first?.columnSpan == 2)
        #expect(adapter.takeHierarchy() == nil)
        _ = adapter.syncImmediate(rt)
        #expect(adapter.takeHierarchy() == nil)
        rt.update(at: 1) { title, _ in title = "Feb" }
        rt.frame(at: 1)
        _ = adapter.syncOnFrame(rt, now: 1, scrolling: false)
        #expect(adapter.hierarchy != nil)
        adapter.deactivate()
        #expect(adapter.takeHierarchy() == nil)
        #expect(!rt.accessibilityActivity.active)
    }

    private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> MotionRect {
        MotionRect(left: x, top: y, right: x + w, bottom: y + h)
    }

    private func root(_ children: [AccessibilityNode]) -> AccessibilityNode {
        AccessibilityNode(id: "root", role: .group, frame: rect(0, 0, 393, 852), children: children)
    }

    private func node(
        _ id: String, _ role: ElementRole, label: String? = nil, value: String? = nil,
        frame: MotionRect = .zero, actions: [AccessibilityAction] = [], focused: Bool = false,
        children: [AccessibilityNode] = []
    ) -> AccessibilityNode {
        AccessibilityNode(id: id, role: role, label: label, value: value, frame: frame,
                          isFocused: focused, actions: actions, children: children)
    }

    // MARK: role_to_traits_mapping_covers_voiceover_and_control_roles

    @Test("ios_tests.rs role_to_traits_mapping_covers_voiceover_and_control_roles")
    func roleToTraitsMappingCoversVoiceOverAndControlRoles() {
        let cases: [(ElementRole, String?, IOSAccessibilityTraits)] = [
            (.button, nil, .button),
            (.button, "default-button", .button),
            (.checkbox, nil, .button),
            (.switchControl, nil, .button),
            (.radio, nil, .button),
            (.tab, nil, .button),
            (.option, nil, .button),
            (.menuItem, nil, .button),
            (.link, nil, .link),
            (.image, nil, .image),
            (.image, "canvas", .image),
            (.image, "svg-root", .image),
            (.heading, nil, .header),
            (.columnHeader, nil, .header),
            (.rowHeader, nil, .header),
            (.text, nil, .staticText),
            (.searchbox, nil, .searchField),
            (.tabList, nil, .tabBar),
            (.progress, nil, [.staticText, .updatesFrequently]),
            (.progress, "meter", [.staticText, .updatesFrequently]),
            (.terminal, nil, .allowsDirectInteraction),
        ]
        for (role, override, expected) in cases {
            let n = AccessibilityNode(id: "n", role: role, roleNameOverride: override)
            #expect(iosTraits(for: n) == expected, "role \(role) \(override ?? "")")
        }

        var slider = node("s", .slider, actions: [.increment, .decrement])
        #expect(iosTraits(for: slider).contains(.adjustable))
        slider.isDisabled = true
        let disabledSlider = iosTraits(for: slider)
        #expect(disabledSlider.contains(.notEnabled))
        #expect(!disabledSlider.contains(.adjustable))

        let currentLink = AccessibilityNode(id: "l", role: .link, current: .page)
        #expect(iosTraits(for: currentLink).contains(.link))
        #expect(iosTraits(for: currentLink).contains(.selected))

        let busyStatus = AccessibilityNode(id: "b", role: .status, isBusy: true)
        #expect(iosTraits(for: busyStatus).contains(.staticText))
        #expect(iosTraits(for: busyStatus).contains(.updatesFrequently))

        #expect(IOSAccessibilityTraits.none.isEmpty)
        #expect(!IOSAccessibilityTraits.button.isEmpty)

        // Switch speaks "on"/"off" without duplicating SELECTED; CheckBox adds SELECTED.
        let sw = AccessibilityNode(id: "sw", role: .switchControl, toggled: .trueState)
        #expect(!iosTraits(for: sw).contains(.selected))
        let cb = AccessibilityNode(id: "cb", role: .checkbox, toggled: .trueState)
        #expect(iosTraits(for: cb).contains(.selected))

        // Portable bits mirror UIKit's `UIAccessibilityTrait*` raw values.
        #expect(IOSAccessibilityTraits.staticText.rawValue == 0x40)
        #expect(IOSAccessibilityTraits.adjustable.rawValue == 0x1000)
        #expect(IOSAccessibilityTraits.header.rawValue == 0x10000)
        #expect(IOSAccessibilityTraits.tabBar.rawValue == 0x8000)
    }

    // MARK: scroll_direction_mapping_handles_all_uikit_directions_and_axes

    @Test("ios_tests.rs scroll_direction_mapping_handles_all_uikit_directions_and_axes")
    func scrollDirectionMappingHandlesAllUIKitDirectionsAndAxes() {
        typealias D = IOSAccessibilityScrollDirection
        #expect(iosScrollDirectionToAction(D.up, canScrollY: true, canScrollX: false) == .scrollDown)
        #expect(iosScrollDirectionToAction(D.down, canScrollY: true, canScrollX: false) == .scrollUp)
        #expect(iosScrollDirectionToAction(D.left, canScrollY: false, canScrollX: true) == .scrollRight)
        #expect(iosScrollDirectionToAction(D.right, canScrollY: false, canScrollX: true) == .scrollLeft)
        #expect(iosScrollDirectionToAction(D.left, canScrollY: true, canScrollX: false) == nil)
        #expect(iosScrollDirectionToAction(D.up, canScrollY: false, canScrollX: true) == nil)
        #expect(iosScrollDirectionToAction(D.next, canScrollY: true, canScrollX: true) == .scrollDown)
        #expect(iosScrollDirectionToAction(D.next, canScrollY: false, canScrollX: true) == .scrollRight)
        #expect(iosScrollDirectionToAction(D.previous, canScrollY: true, canScrollX: true) == .scrollUp)
        #expect(iosScrollDirectionToAction(D.previous, canScrollY: false, canScrollX: true) == .scrollLeft)
        #expect(iosScrollDirectionToAction(99, canScrollY: true, canScrollX: true) == nil)
    }

    // MARK: frame_conversion_skips_root_scale_applies_scroll_transform_and_clips_offscreen

    @Test("ios_tests.rs frame_conversion_skips_root_scale_applies_scroll_transform_and_clips_offscreen")
    func frameConversionClipsOffscreenAndKeepsFocusedReachable() throws {
        // Upstream scroller (0,100,300,200) scrolled by -50; Swift frames arrive already translated.
        var scroller = node("scroller", .scrollView, frame: rect(0, 100, 300, 200), children: [
            node("visible", .button, label: "Visible", frame: rect(16, 110, 120, 40), actions: [.press]),
            node("partial", .button, label: "Partial", frame: rect(16, 70, 120, 60), actions: [.press]),
            node("offscreen", .button, label: "Offscreen", frame: rect(16, -50, 120, 40), actions: [.press]),
            node("focusedOff", .button, label: "FocusedOff", frame: rect(16, 450, 120, 40),
                 actions: [.press, .focus], focused: true),
        ])
        scroller.clipsChildren = true
        scroller.extraActions = ["scroll-up", "scroll-down"]

        var tree = IOSAccessibilityTreeState()
        let outcome = tree.apply(root: root([scroller]))
        #expect(outcome.changed)
        #expect(tree.elements.compactMap(\.label) == ["Visible", "Partial", "FocusedOff"])

        let vis = try #require(tree.element(forNode: "visible"))
        #expect(vis.frame == IOSAccessibilityFrame(x: 16, y: 110, width: 120, height: 40))
        #expect(vis.scrollContainer == "scroller")
        #expect(vis.scrollAxes == (true, false))

        let part = try #require(tree.element(forNode: "partial"))
        #expect(part.frame == IOSAccessibilityFrame(x: 16, y: 100, width: 120, height: 30))

        // Focused off-screen content is pinned to the clip viewport.
        #expect(tree.element(forNode: "focusedOff")?.frame == IOSAccessibilityFrame(x: 0, y: 100, width: 300, height: 200))

        #expect(vis.frame.toScreenRect(viewOrigin: (10, 59)) == IOSAccessibilityFrame(x: 26, y: 169, width: 120, height: 40))
        // Non-finite input collapses rather than propagating NaN into UIKit.
        #expect(IOSAccessibilityFrame(x: .nan, y: 1, width: .infinity, height: -3) == .zero.toScreenRect(viewOrigin: (0, 1)))
    }

    // MARK: password_input_never_leaks_value_and_voice_control_labels_stay_clean

    @Test("ios_tests.rs password_input_never_leaks_value_and_voice_control_labels_stay_clean")
    func passwordInputNeverLeaksValueAndVoiceControlLabelsStayClean() throws {
        var pw = node("pw", .passwordInput, label: "Password", value: "hunter2", frame: rect(20, 20, 200, 44),
                      actions: [.focus, .press])
        pw.placeholder = "Enter password"
        var search = node("search", .searchbox, label: "Search messages", frame: rect(20, 80, 200, 44), actions: [.focus])
        search.placeholder = "Type a query"
        search.help = "Filters the inbox"
        var heading = node("heading", .heading, label: "Settings", frame: rect(20, 140, 200, 32))
        heading.level = 1

        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: root([pw, search, heading]))

        let pwEl = try #require(tree.element(forNode: "pw"))
        #expect(pwEl.label == "Password")
        #expect(pwEl.value == nil, "password value must never be exposed")
        #expect(pwEl.hint == "Enter password")
        #expect(pwEl.userInputLabels == ["Password"])
        #expect(pwEl.activatable)

        let searchEl = try #require(tree.element(forNode: "search"))
        #expect(searchEl.traits.contains(.searchField))
        #expect(searchEl.hint == "Filters the inbox. Type a query")
        #expect(searchEl.userInputLabels == ["Search messages"])

        let headingEl = try #require(tree.element(forNode: "heading"))
        #expect(headingEl.traits.contains(.header))
        #expect(headingEl.label == "Settings")
        #expect(headingEl.userInputLabels == ["Settings"])

        // A labelled Label keeps label and value apart; a TextInput keeps a value equal to its label.
        _ = tree.apply(root: root([
            node("lbl", .text, label: "Connection", value: "Online", frame: rect(0, 0, 120, 20)),
            node("inp", .textInput, label: "Name", value: "Name", frame: rect(0, 30, 120, 36), actions: [.focus]),
        ]))
        let lbl = try #require(tree.element(forNode: "lbl"))
        #expect(lbl.label == "Connection")
        #expect(lbl.value == "Online")
        let inp = try #require(tree.element(forNode: "inp"))
        #expect(inp.label == "Name")
        #expect(inp.value == "Name")
    }

    // MARK: announcements_repeat_cleanly_and_live_regions_do_not_announce_on_initial_attach

    @Test("ios_tests.rs announcements_repeat_cleanly_and_live_regions_do_not_announce_on_initial_attach")
    func announcementsRepeatCleanlyAndLiveRegionsDoNotAnnounceOnInitialAttach() {
        func status(_ text: String, _ live: LiveRegionPoliteness) -> AccessibilityNode {
            var n = node("status", .status, label: text, frame: rect(0, 0, 100, 20))
            n.liveRegion = live
            return n
        }
        var announcer = AccessibilityAnnouncement()
        announcer.say("Stale", at: 0)

        var tree = IOSAccessibilityTreeState()
        let initial = tree.apply(root: root([status("Ready", .polite)]), announcement: announcer)
        #expect(initial.notifications.isEmpty, "initial attach must not fire stale announcements")

        // 1. `Tx.announce("Saved")`.
        announcer.say("Saved", at: 1)
        let u1 = tree.apply(root: root([status("Ready", .polite)]), announcement: announcer)
        #expect(u1.notifications == [.announcement("Saved")])

        // 2. An identical repeat flips Rune's `\u{200B}` suffix and still announces clean "Saved".
        announcer.say("Saved", at: 2)
        let u2 = tree.apply(root: root([status("Ready", .polite)]), announcement: announcer)
        #expect(u2.notifications == [.announcement("Saved")])

        // 3. Nothing new emits nothing.
        let u3 = tree.apply(root: root([status("Ready", .polite)]), announcement: announcer)
        #expect(u3.notifications.isEmpty)

        // 4. A live region's changed words are announced.
        let u4 = tree.apply(root: root([status("3 errors found", .assertive)]), announcement: announcer)
        #expect(u4.notifications.contains(.announcement("3 errors found")))
    }

    // MARK: modal_open_close_posts_screen_changed_and_focus_move_posts_layout_changed_with_target

    @Test("ios_tests.rs modal_open_close_posts_screen_changed_and_focus_move_posts_layout_changed_with_target")
    func modalOpenClosePostsScreenChangedAndFocusMovePostsLayoutChanged() throws {
        func buttons(focus: String) -> AccessibilityNode {
            root([
                node("one", .button, label: "One", frame: rect(10, 10, 80, 44), actions: [.focus, .press], focused: focus == "one"),
                node("two", .button, label: "Two", frame: rect(10, 60, 80, 44), actions: [.focus, .press], focused: focus == "two"),
            ])
        }
        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: buttons(focus: "one"))
        #expect(!tree.hasModal)

        let moved = tree.apply(root: buttons(focus: "two"))
        #expect(moved.notifications == [.layoutChanged(focus: "two")])

        var dialog = node("dialog", .dialog, children: [
            node("close", .button, label: "Close", frame: rect(50, 100, 100, 44), actions: [.press, .focus], focused: true),
        ])
        dialog.isModal = true
        let opened = tree.apply(root: root([dialog]))
        #expect(tree.hasModal)
        #expect(try #require(tree.element(forNode: "close")).inModal)
        #expect(opened.notifications == [.screenChanged(focus: "close")])

        let closed = tree.apply(root: buttons(focus: "two"))
        #expect(!tree.hasModal)
        #expect(closed.notifications == [.screenChanged(focus: "two")])
    }

    // MARK: scroll_actions_and_focus_requests_route_to_enclosing_scroll_view

    @Test("ios_tests.rs scroll_actions_and_focus_requests_route_to_enclosing_scroll_view")
    func scrollActionsAndFocusRequestsRouteToEnclosingScrollView() {
        var scroller = node("scroller", .scrollView, frame: rect(0, 0, 300, 400), children: [
            node("item", .button, label: "Row 1", frame: rect(0, 0, 300, 44), actions: [.focus, .press, .scrollIntoView]),
        ])
        scroller.extraActions = ["scroll-up", "scroll-down"]
        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: root([scroller]))

        let focus = tree.focusRequests("item")
        #expect(focus.map(\.action) == [.scrollIntoView, .focus])

        for target in ["item", nil] as [String?] {
            let request = tree.scrollRequest(target, rawDirection: IOSAccessibilityScrollDirection.up)
            #expect(request == IOSAccessibilityRequest(target: "scroller", action: .scrollPage(.scrollDown)))
        }
        // The container cannot scroll sideways.
        #expect(tree.scrollRequest("item", rawDirection: IOSAccessibilityScrollDirection.left) == nil)
    }

    // MARK: disabled_controls_and_progress_percentages_convert_accurately

    @Test("ios_tests.rs disabled_controls_and_progress_percentages_convert_accurately")
    func disabledControlsAndProgressPercentagesConvertAccurately() throws {
        var cb = node("cb", .checkbox, label: "Accept terms", frame: rect(0, 0, 200, 44), actions: [.press])
        cb.toggled = .mixed
        var prog = node("prog", .progress, label: "Upload", frame: rect(0, 50, 200, 20))
        prog.range = A11yRange(value: 3, min: 0, max: 4)
        var dis = node("dis", .button, label: "Submit", frame: rect(0, 80, 120, 44), actions: [.press])
        dis.isDisabled = true
        dis.customActions = [AccessibilityCustomAction(id: 7, name: "delete", description: "Delete")]
        var exp = node("exp", .button, label: "Details", frame: rect(0, 130, 120, 44), actions: [.expand])
        exp.isExpanded = false

        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: root([cb, prog, dis, exp]))

        let cbEl = try #require(tree.element(forNode: "cb"))
        #expect(cbEl.value == "mixed")
        #expect(!cbEl.traits.contains(.selected))

        let progEl = try #require(tree.element(forNode: "prog"))
        #expect(progEl.value == "75%")
        #expect(progEl.traits.contains(.updatesFrequently))

        let disEl = try #require(tree.element(forNode: "dis"))
        #expect(disEl.traits.contains(.notEnabled))
        #expect(!disEl.activatable)
        #expect(disEl.customActions.isEmpty)
        #expect(tree.activateRequest("dis") == nil)
        #expect(tree.customActionRequest("dis", actionID: 7) == nil)

        let expEl = try #require(tree.element(forNode: "exp"))
        #expect(expEl.value == "collapsed")
        #expect(expEl.activatable)
        #expect(tree.activateRequest("exp")?.action == .expand)

        #expect(iosFormatNumber(2.5) == "2.5")
        #expect(iosFormatNumber(1.0 / 3.0) == "0.33")
        #expect(iosFormatNumber(42) == "42")
    }

    // MARK: runtime_switch_slider_custom_actions_and_inline_links_work_end_to_end

    @Test("ios_tests.rs runtime_switch_slider_custom_actions_and_inline_links_work_end_to_end")
    func runtimeSwitchSliderCustomActionsAndInlineLinksWorkEndToEnd() throws {
        struct AppState {
            var on = false
            var volume = 50
            var archived = false
            var linkClicked = false
        }
        let rt = Runtime(state: AppState(), viewport: Vec2(393, 852), systemDark: true) { s, _ in
            col().size(393, 852).gap(12).children([
                text(s.on ? "Lights on" : "Lights off"),
                el().key("lights").role(.switchControl).label("Lights").checked(s.on).focusable(true)
                    .size(50, 30).onClick { $0.on.toggle() }
                    .child(el().key("knob").size(20, 20)),
                el().key("volume").role(.slider).label("Volume")
                    .rangeValue(Double(s.volume), min: 0, max: 100).rangeStep(5).focusable(true)
                    .size(200, 32)
                    .onStep { st, d, _ in st.volume = min(max(st.volume + d * 5, 0), 100) },
                el().key("msg").role(.button).label("Message from Alice").focusable(true).size(200, 44)
                    .onClick { _ in }
                    .a11yAction("archive", label: "Archive") { st, _ in st.archived = true },
                text("Visit Docs").key("rich").size(200, 24)
                    .link(TextLink(6..<10, id: "docs"))
                    .onLink { st, _ in st.linkClicked = true },
            ])
        }
        rt.frame(at: 0)

        let wakes = WakeCounter()
        let adapter = IOSAccessibilityAdapter { wakes.bump() }
        let initial = adapter.syncImmediate(rt, at: 0)
        #expect(initial.changed)
        #expect(adapter.isActive)

        #expect(adapter.elements.allSatisfy { $0.identifier != "knob" }, "decorative knob inside switch must be omitted")

        // 1. Switch activation toggles state and updates value "off" -> "on".
        let sw = try #require(adapter.elements.first { $0.identifier == "lights" })
        #expect(sw.label == "Lights")
        #expect(sw.value == "off")
        #expect(sw.traits.contains(.button))
        #expect(sw.activatable)
        adapter.queue(try #require(adapter.activateAction(sw.nodeID)))
        #expect(wakes.count >= 1)
        #expect(adapter.receive(rt, at: 1.0 / 60.0))
        rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.on)

        let afterToggle = adapter.syncOnFrame(rt, now: 1.0 / 60.0, scrolling: false)
        #expect(afterToggle.changed)
        #expect(afterToggle.notifications.contains { if case .layoutChanged = $0 { return true } else { return false } })
        #expect(adapter.elements.first { $0.identifier == "lights" }?.value == "on")

        // 2. Slider increment / decrement.
        let slider = try #require(adapter.elements.first { $0.identifier == "volume" })
        #expect(slider.traits.contains(.adjustable))
        #expect(slider.adjustable)
        #expect(slider.value == "50")
        adapter.queue(try #require(adapter.incrementAction(slider.nodeID)))
        #expect(adapter.receive(rt, at: 2.0 / 60.0))
        rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.volume == 55)
        adapter.queue(try #require(adapter.decrementAction(slider.nodeID)))
        #expect(adapter.receive(rt, at: 3.0 / 60.0))
        rt.frame(at: 3.0 / 60.0)
        #expect(rt.state.volume == 50)

        // 3. Custom action exposed to the Actions rotor and dispatched.
        let card = try #require(adapter.elements.first { $0.identifier == "msg" })
        #expect(card.customActions.count == 1)
        #expect(card.customActions.first?.name == "Archive")
        let actionID = try #require(card.customActions.first?.id)
        adapter.queue(try #require(adapter.customAction(card.nodeID, actionID: actionID)))
        #expect(adapter.receive(rt, at: 4.0 / 60.0))
        rt.frame(at: 4.0 / 60.0)
        #expect(rt.state.archived)

        // 4. Inline link inside rich text is a LINK element and activates.
        let link = try #require(adapter.elements.first { $0.role == .link })
        #expect(link.traits.contains(.link))
        #expect(link.label == "Docs")
        adapter.queue(try #require(adapter.activateAction(link.nodeID)))
        #expect(adapter.receive(rt, at: 5.0 / 60.0))
        rt.frame(at: 5.0 / 60.0)
        #expect(rt.state.linkClicked)
    }

    // MARK: scroll_throttle_paces_updates_during_active_scroll_and_flushes_on_wake

    @Test("ios_tests.rs scroll_throttle_paces_updates_during_active_scroll_and_flushes_on_wake")
    func scrollThrottlePacesUpdatesDuringActiveScrollAndFlushesOnWake() throws {
        let rt = Runtime(state: 20, viewport: Vec2(300, 200), systemDark: true) { rows, _ in
            col().key("scroller").size(300, 200).scrollY().child(
                col().w(300).gap(8).children((0..<rows).map { i in
                    el().key("row-\(i)").role(.button).label("Row \(i)").size(280, 60).focusable(true).onClick { _ in }
                })
            )
        }
        rt.frame(at: 0)

        let adapter = IOSAccessibilityAdapter()
        #expect(adapter.syncImmediate(rt, at: 0).changed)
        #expect(!adapter.hasModal)
        let snapshot = rt.nativeAccessibilitySnapshot()
        func find(_ n: AccessibilityNode) -> AccessibilityNode? {
            n.id == "scroller" ? n : n.children.lazy.compactMap(find).first
        }
        #expect(find(snapshot)?.extraActions.contains("scroll-down") == true,
                "root \(snapshot.id) \(snapshot.role) extras \(snapshot.extraActions)")
        let firstRow = try #require(adapter.elements.first { $0.identifier == "row-0" })
        #expect(firstRow.scrollContainer != nil)
        #expect(!adapter.focusActions(firstRow.nodeID).isEmpty)
        let page = try #require(adapter.scrollAction(firstRow.nodeID, rawDirection: IOSAccessibilityScrollDirection.up))
        #expect(page.action == .scrollPage(.scrollDown))

        // A page scroll moves the viewport: a later row becomes the first visible element.
        adapter.queue(page)
        #expect(adapter.receive(rt, at: 0.5))
        for i in 1...40 { rt.frame(at: 0.5 + Double(i) / 60.0) }
        _ = adapter.syncOnFrame(rt, now: 2.0, scrolling: false)
        #expect(adapter.elements.first?.identifier != "row-0", "page scroll should reveal lower rows")

        // First scrolling frame syncs immediately; one 16 ms later is held and schedules a wake.
        let t0 = 10.0
        let s1 = adapter.syncOnFrame(rt, now: t0, scrolling: true)
        #expect(s1.wakeAfter == nil)
        let s2 = adapter.syncOnFrame(rt, now: t0 + 0.016, scrolling: true)
        let wake = try #require(s2.wakeAfter, "held scroll sync must schedule wake")
        #expect(wake.delay > 0 && wake.delay <= AndroidA11yThrottle.scrollSyncIntervalSeconds)

        // Firing the wake at t0 + 100 ms flushes the held update.
        let s3 = adapter.syncOnWake(rt, attempt: wake.attempt, now: t0 + AndroidA11yThrottle.scrollSyncIntervalSeconds, scrolling: true)
        #expect(s3.wakeAfter == nil)

        adapter.resetThrottle()
        adapter.deactivate()
        #expect(!adapter.isActive)
        #expect(adapter.elements.isEmpty)
        // An inactive adapter does not sync.
        #expect(adapter.syncOnFrame(rt, now: t0 + 1, scrolling: false) == IOSAccessibilitySyncOutcome())
    }

    // MARK: view-level escape / scroll for hosts keeping their own UIKit hierarchy

    @Test("accessibility.rs view_accessibility_escape / view_accessibility_scroll on the runtime")
    func viewLevelEscapeAndScrollAnswerFromTheProjectedTree() throws {
        struct S { var escapes = 0 }
        func make(modal: Bool) -> Runtime<S> {
            let rt = Runtime(state: S(), viewport: Vec2(300, 200), systemDark: true) { _, _ in
                var page: El<S> = col().key("page").size(300, 200).scrollY().child(
                    col().w(300).gap(8).children((0..<20).map { i in
                        el().key("row-\(i)").role(.button).label("Row \(i)").size(280, 60).focusable(true).onClick { _ in }
                    })
                )
                if modal {
                    page = page.child(col().key("dlg").role(.dialog).label("Modal").modal().size(120, 60))
                }
                return page
            }
            rt.frame(at: 0)
            return rt
        }
        // An open modal always consumes the escape gesture, even when nothing took the key.
        #expect(make(modal: true).iosAccessibilityPerformEscape { false })
        let rt = make(modal: false)
        #expect(!rt.iosAccessibilityPerformEscape { false })
        #expect(rt.iosAccessibilityPerformEscape { true })

        // A three-finger swipe up on the view pages the first scroll container down.
        #expect(rt.iosAccessibilityScroll(target: nil, rawDirection: IOSAccessibilityScrollDirection.up, at: 0.2))
        for i in 1...40 { rt.frame(at: 0.2 + Double(i) / 60.0) }
        var tree = IOSAccessibilityTreeState()
        _ = tree.apply(root: rt.nativeAccessibilitySnapshot())
        #expect(tree.elements.first?.identifier != "row-0")
        // Nothing scrolls sideways.
        #expect(!rt.iosAccessibilityScroll(target: "row-3", rawDirection: IOSAccessibilityScrollDirection.left, at: 1))
    }

    // MARK: checked_enum_maps_through_runtime_into_ios_element_values

    @Test("ios_tests.rs checked_enum_maps_through_runtime_into_ios_element_values")
    func checkedEnumMapsThroughRuntimeIntoIOSElementValues() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 300), systemDark: true) { _, _ in
            col().size(300, 300).children([
                el().key("cb").role(.checkbox).label("Remember me").checked(true).size(150, 44).onClick { _ in },
                el().key("tab").role(.tab).label("Overview").checked(true).size(120, 44).onClick { _ in },
            ])
        }
        rt.frame(at: 0)
        let adapter = IOSAccessibilityAdapter()
        _ = adapter.syncImmediate(rt, at: 0)

        let cb = try #require(adapter.elements.first { $0.identifier == "cb" })
        #expect(cb.value == "checked")
        #expect(cb.traits.contains(.selected))

        let tab = try #require(adapter.elements.first { $0.identifier == "tab" })
        #expect(tab.traits.contains(.button))
        #expect(tab.traits.contains(.selected))
    }
}

/// Counts adapter wakes from UIKit callbacks (`counting_waker`).
private final class WakeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
