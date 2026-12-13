import Testing
@testable import Rune

@MainActor
@Suite("Portals")
struct PortalTests {
    @Test func perCommitWarningsOutliveTheConsoleBudget() {
        var diagnostics = PortalDiagnostics()
        for number in 0..<64 {
            let key = "missing:trigger:\(number)"
            let first = diagnostics.record(key, "fallback \(number)")
            let duplicate = diagnostics.record(key, "fallback \(number)")
            #expect(first && !duplicate)
        }
        #expect(diagnostics.current.count == 64)
        let overflow = diagnostics.record("dup:more", "more")
        #expect(!overflow)
        #expect(diagnostics.current.count == 64)
        diagnostics.current.removeAll()
        let novel = diagnostics.record("dup:more", "more")
        let repeated = diagnostics.record("missing:trigger:1", "fallback 1")
        #expect(!novel && !repeated)
        #expect(diagnostics.current == ["more", "fallback 1"])
    }

    private enum Host {
        case missing, mounted, empty, duplicate, cyclic
    }

    @Test func targetChangesPreserveLogicalIdentityAndFocus() throws {
        let rt = Runtime(state: Host.missing, viewport: Vec2(400, 300), pixelScale: 1) { mode, _ in
            var pop: El<Host> = col().key("pop").size(120, 60)
                .child(el().key("ok").size(60, 20).focusable())
            if mode == .cyclic { pop = pop.overlayTarget("layer") }
            let target: OverlayTarget = mode == .empty ? "" : "layer"
            var root: El<Host> = col().key("root").sizeFull()
                .child(el().key("trigger").size(70, 30).portal(target, pop))
            if mode == .mounted || mode == .duplicate {
                root = root.child(el().key("host").size(200, 100).overlayTarget("layer"))
            }
            if mode == .duplicate {
                root = root.child(el().key("last").size(200, 100).overlayTarget("layer"))
            }
            return root
        }
        _ = rt.frame(at: 0)
        let pop = try #require(rt.flatNodes.first { $0.key == "pop" })
        #expect(pop.el.portalMeta?.fallback == true)
        #expect(rt.portalWarnings().count == 1)
        #expect(rt.portalWarnings().first?.contains("layer") == true)
        rt.update { _, tx in tx.focus("ok", ring: true) }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "ok")
        for (n, mode) in [Host.mounted, .empty, .duplicate, .cyclic].enumerated() {
            rt.update { state, _ in state = mode }
            _ = rt.frame(at: 0.2 + Double(n))
            let root = try #require(rt.flatNodes.first { $0.key == "pop" })
            #expect(root.path == pop.path)
            #expect(rt.focusedKey == "ok")
            #expect(rt.portalWarnings().count == (mode == .mounted ? 0 : 1))
            #expect(rt.portalRoots.count == 1)
            let parent = try #require(root.parentIndex)
            let owner = try #require(rt.portalOwnerIndex(root.index))
            #expect(rt.flatNodes[owner].key == "trigger")
            #expect(rt.flatNodes[owner].el.ownsPortal)
            #expect(rt.flatNodes[parent].key == (mode == .mounted ? "host" : mode == .duplicate ? "last" : "root"))
            #expect(root.el.portalMeta?.fallback == (mode == .empty || mode == .cyclic))
        }
    }

    @Test func nestedPortalsAndSelectionOfLogicalOwner() throws {
        let rt = Runtime(state: false, viewport: Vec2(480, 300), pixelScale: 1) { inert, _ in
            let inside: El<Bool> = el().key("popup").size(80, 25).focusable()
            let outer: El<Bool> = col().key("outer").size(200, 150)
                .child(el().key("inner").size(60, 35).portal("nested", inside))
                .child(el().key("nested-host").size(120, 80).overlayTarget("nested"))
            return col().sizeFull()
                .child(el().key("owner").size(50, 25).inert(inert).portal("overlay", outer))
                .child(el().key("overlay-host").size(320, 240).overlayTarget("overlay"))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.portalRoots.count == 2)
        let popup = try #require(rt.flatNodes.first { $0.key == "popup" })
        let parent = try #require(popup.parentIndex)
        let logical = try #require(rt.portalOwnerIndex(popup.index))
        #expect(rt.flatNodes[parent].key == "nested-host")
        #expect(rt.flatNodes[logical].key == "inner")
        #expect(!popup.effectiveInert)
        #expect(rt.portalWarnings().isEmpty)
        rt.update { state, _ in state = true }
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.flatNodes.first { $0.key == "popup" }?.effectiveInert == true)
    }

    @Test func previewAndElementKeysFollowOwnerWithoutHostingAncestors() {
        let rt = Runtime(state: [String](), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            let pop: El<[String]> = el().key("pop").size(70, 30).focusable()
                .onKeyPreview { state, _, _ in state.append("pop preview"); return false }
                .onKey { state, _, _ in state.append("pop key"); return false }
            return col().sizeFull()
                .child(el().key("owner").size(60, 30)
                    .onKeyPreview { state, _, _ in state.append("owner preview"); return false }
                    .onKey { state, _, _ in state.append("owner key"); return true }
                    .portal("layer", pop))
                .child(el().size(120, 80).overlayTarget("layer")
                    .onKeyPreview { state, _, _ in state.append("host preview"); return false }
                    .onKey { state, _, _ in state.append("host key"); return true })
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("pop") }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "pop")
        #expect(rt.keyDown(KeyEvent(key: .enter), at: 0.2))
        #expect(rt.state == ["owner preview", "pop preview", "pop key", "owner key"])
    }

    @Test(arguments: [false, true])
    func targetBandOverridesLogicalInheritance(_ targeted: Bool) throws {
        let rt = Runtime(state: "", viewport: Vec2(300, 250), pixelScale: 1) { _, _ in
            var target: El<String> = el().key("host").size(100, 50).overlayTarget("layer")
            if targeted { target = target.escapeBand(.modal) }
            return col().sizeFull()
                .child(el().size(40, 40).escapeBand(.tooltip)
                    .portal("layer", el().key("pop").size(30, 20).onEscape { state, _ in state = "portal" }))
                .child(target)
                .child(el().size(50, 50).escapeBand(.popover).onEscape { state, _ in state = "peer" })
        }
        _ = rt.frame(at: 0)
        let root = try #require(rt.portalRoots.first)
        #expect(rt.effectiveEscapeBand(root) == (targeted ? .modal : .tooltip))
        #expect(rt.keyDown(KeyEvent(key: .escape), isRepeat: true, at: 0.01))
        #expect(rt.state.isEmpty)
        #expect(rt.keyDown(KeyEvent(key: .escape), at: 0.02))
        #expect(rt.state == (targeted ? "peer" : "portal"))
    }

    private struct Dialogs {
        var outer = true
        var inner = true
        var outerPresses = 0
        var innerPresses = 0
    }

    @Test(arguments: [false, true])
    func earlyHostStillPaintsAndHitsAboveOwningDialog(_ native: Bool) throws {
        let rt = Runtime(state: Dialogs(), viewport: Vec2(400, 300), pixelScale: 1) { state, _ in
            var root: El<Dialogs> = el().key("root").sizeFull()
                .child(el().key("early").absolute(x: 0, y: 0).size(400, 300).overlayTarget("layer"))
            if state.outer {
                var trigger: El<Dialogs> = el().key("trig").size(80, 28).focusable()
                if state.inner {
                    let button: El<Dialogs> = el().key("inside").size(120, 40).focusable()
                        .onClick { s, _ in s.innerPresses += 1 }
                    trigger = trigger.portal("layer", col().key("inner")
                        .absolute(x: 80, y: 80).size(160, 100).bg(.white)
                        .modal(clickOutside: true) { $0.inner = false }
                        .child(button))
                }
                let outside: El<Dialogs> = el().key("outside").size(120, 40)
                    .absolute(x: 40, y: 40).focusable().onClick { s, _ in s.outerPresses += 1 }
                root = root.child(el().key("outer")
                    .absolute(x: 40, y: 40).size(280, 200).bg(.white)
                    .modal(clickOutside: true) { $0.outer = false }
                    .child(trigger).child(outside))
            }
            return root
        }
        func frame(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        frame(0)
        let inner = try #require(rt.flatNodes.first { $0.key == "inner" })
        let outer = try #require(rt.flatNodes.first { $0.key == "outer" })
        let innerOrder = try #require(rt.paintOrderPaths.firstIndex(of: inner.path))
        let outerOrder = try #require(rt.paintOrderPaths.firstIndex(of: outer.path))
        #expect(innerOrder > outerOrder)
        #expect(rt.activeModalPath == inner.path)
        #expect(!inner.effectiveInert && outer.effectiveInert)
        let point = Vec2(125, 95)
        rt.pointerDown(at: point, at: 0.1)
        rt.pointerUp(at: point, at: 0.11)
        frame(0.12)
        #expect(rt.state.innerPresses == 1)
        #expect(rt.state.outerPresses == 0)
        #expect(rt.keyDown(KeyEvent(key: .escape), at: 0.2))
        frame(0.21)
        #expect(!rt.state.inner && rt.state.outer)
        #expect(rt.activeModalPath == outer.path)
        #expect(rt.keyDown(KeyEvent(key: .escape), at: 0.3))
        frame(0.31)
        #expect(!rt.state.outer)
    }

    @Test(arguments: [false, true])
    func paintedOnTopBeatsEscapeBandForModalStack(_ scoped: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            var top: El<Void> = el().key("top").absolute(x: 20, y: 20).size(150, 100).bg(.white)
                .paintOrder(5).escapeBand(.modal).modal(clickOutside: true) { _ in }
            var back: El<Void> = el().key("back").absolute(x: 20, y: 20).size(150, 100).bg(.white)
                .escapeBand(.tooltip).modal(clickOutside: true) { _ in }
            if scoped { top = top.modalScope("pane"); back = back.modalScope("pane") }
            return el().key("pane").sizeFull().child(top).child(back)
        }
        _ = rt.frame(at: 0)
        let top = try #require(rt.flatNodes.first { $0.key == "top" })
        let back = try #require(rt.flatNodes.first { $0.key == "back" })
        #expect(!top.effectiveInert && back.effectiveInert)
        #expect((scoped ? rt.modalScopeState.layers.first?.modalPath : rt.activeModalPath) == top.path)
    }

    @Test func transparentWrapperDoesNotStealOutsidePress() {
        let rt = Runtime(state: true, viewport: Vec2(400, 300), pixelScale: 1) { open, _ in
            var root: El<Bool> = el().sizeFull()
            if open {
                let wrapper: El<Bool> = el().key("wrap").absolute(x: 0, y: 0).size(400, 300)
                    .child(el().absolute(x: 100, y: 80).size(80, 40).bg(.white).hit())
                root = root.child(el().absolute(x: 20, y: 20).size(160, 100).bg(.white)
                    .modal(clickOutside: true) { $0 = false }
                    .child(el().size(60, 24).portal("layer", wrapper)))
            }
            return root.child(el().absolute(x: 0, y: 0).size(400, 300).overlayTarget("layer"))
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(350, 250), at: 0.1)
        rt.pointerUp(at: Vec2(350, 250), at: 0.11)
        #expect(!rt.state)
    }

    @Test func recycledRowsPublishOnlyMountedPortals() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { tick, _ in
            let pane: El<Int> = region("pane") {
                let list: El<Int> = col().key("list").wFull().growth(.default).virtualOverscan(0, 0)
                    .virtualRows(100, 30, key: { _, i in "row-\(i)" }, build: { _, i in
                        let row: El<Int> = el().size(180, 30)
                        if i == 0 || i == 25 {
                            return row.portal("layer", el().key("pop-\(i)").size(80, 24).bg(.white))
                        }
                        return row
                    })
                return col().key("vp").size(200, 90).scrollY().child(list)
            }
            return el().sizeFull().label("tick-\(tick)").child(pane)
                .child(el().key("host").absolute(x: 0, y: 0).size(180, 100).overlayTarget("layer"))
        }
        func settle(_ time: Double) { for _ in 0..<4 { _ = rt.frame(at: time) } }
        func check(_ key: String) throws {
            let p = try #require(rt.flatNodes.first { $0.key == key })
            let host = try #require(p.parentIndex)
            #expect(rt.flatNodes[host].key == "host")
            #expect(rt.portalRoots.count == 1)
            #expect(rt.portalOwnerIndex(p.index) != nil)
        }
        settle(0)
        try check("pop-0")
        let initial = rt.flatNodes.first { $0.key == "pop-0" }?.nodeId
        rt.update { tick, _ in tick += 1 }
        settle(0.1)
        try check("pop-0")
        #expect(rt.flatNodes.first { $0.key == "pop-0" }?.nodeId == initial)
        for (n, row) in [25, 50, 25, 0].enumerated() {
            _ = rt.updateIf { _, tx in tx.scrollToInstant("vp", x: 0, y: Float(row) * 30); return false }
            settle(Double(n) + 0.2)
            if row == 50 {
                #expect(rt.portalRoots.isEmpty)
                #expect(!rt.portals.virtualRows)
            } else {
                try check("pop-\(row)")
                #expect(rt.flatNodes.first { $0.key == (row == 0 ? "pop-25" : "pop-0") } == nil)
            }
        }
    }

    private struct ThemeState {
        let outer = Provided("outer")
        var inner = Provided("inner-v1")
        var tick = 0
    }

    @Test func shadowedContextFlowsIntoMemoizedAndVirtualPortalContent() throws {
        let rt = Runtime(state: ThemeState(), viewport: Vec2(400, 300), pixelScale: 1) { state, cx in
            let trigger: El<ThemeState> = cx.provide(state.outer) { cx in
                cx.provide(state.inner) { _ in
                    memo("pop", deps: 1) {
                        let name = provided(String.self)?.value ?? "none"
                        let list: El<ThemeState> = col().key("vlist").wFull().growth(.default)
                            .virtualRows(3, 24, key: { _, i in "row-\(i)" }, build: { _, i in
                                text(provided(String.self)?.value ?? "none").key("vtext-\(i)").h(24)
                            })
                        let pane: El<ThemeState> = col().key("overlay").size(200, 160)
                            .child(text(name).key("pop-text").h(24))
                            .child(col().key("vp").size(180, 90).scrollY().child(list))
                        return el().key("trigger").size(80, 28).portal("layer", pane)
                    }
                }
            }
            return el().sizeFull().child(trigger)
                .child(el().absolute(x: 0, y: 0).size(300, 240).overlayTarget("layer"))
        }
        for tick in 0..<3 {
            if tick != 0 {
                rt.update { state, _ in
                    state.tick += 1
                    if state.tick == 2 { state.inner = Provided("inner-v2") }
                }
            }
            for _ in 0..<4 { _ = rt.frame(at: Double(tick) * 0.1) }
            let expected = tick == 2 ? "inner-v2" : "inner-v1"
            #expect(rt.element(byKey: "pop-text")?.text == expected)
            let vPath = try #require(rt.element(byKey: "vlist")?.path)
            #expect(rt.virtualLists[vPath] != nil)
            let row = try #require(rt.flatNodes.first { $0.key == "row-0" })
            #expect(row.el.plainText == expected)
        }
    }

    @Test func removingAnEarlierPopupPreservesKeyedPathsAndFocus() throws {
        let rt = Runtime(state: true, viewport: Vec2(480, 300), pixelScale: 1) { earlier, _ in
            var first: El<Bool> = el().key("first").size(60, 30).focusable()
            if earlier {
                first = first.portal("overlay", el().key("menu").size(80, 25)
                    .child(el().key("other-item").size(60, 20).focusable()))
            }
            var second: El<Bool> = el().key("second").size(60, 30).focusable()
            if earlier { second = second.portal("overlay", el().key("preview").size(12, 12)) }
            second = second.portal("overlay", el().key("menu").size(80, 25)
                .child(el().key("item").size(60, 20).focusable()))
            return col().sizeFull().child(first).child(second)
                .child(el().key("host").size(300, 150).overlayTarget("overlay"))
        }
        _ = rt.frame(at: 0)
        let menus = rt.flatNodes.filter { $0.key == "menu" }
        #expect(menus.count == 2)
        #expect(Set(menus.map(\.path)).count == 2)
        rt.update { _, tx in tx.focus("item", ring: true) }
        _ = rt.frame(at: 0.1)
        let item = try #require(rt.flatNodes.first { $0.key == "item" })
        #expect(rt.focusedKey == "item")
        rt.update { state, tx in state = false; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(rt.flatNodes.first { $0.key == "item" }?.path == item.path)
        #expect(rt.focusedKey == "item")
        #expect(rt.portalRoots.count == 1)
    }

    @Test func portalPathsAreInjectiveForReservedAndEscapedKeys() throws {
        let names = ["a/b", "a%2Fb", "#!a%2Fb", "#p", "#p0", "#p42", "#panel", "é/𐌈",
                     "x/#p/@a", "~utf8~61", "a/\u{301}b", "#!\u{301}a"]
        let rt = Runtime(state: names, viewport: Vec2(480, 300), pixelScale: 1) { keys, _ in
            var owner: El<[String]> = el().key("trigger").size(80, 20)
            for key in keys {
                owner = owner.child(el().key(key).size(5, 5))
                    .portal("layer", el().key(key).size(12, 12))
            }
            return col().sizeFull().child(owner).child(el().size(100, 100).overlayTarget("layer"))
        }
        _ = rt.frame(at: 0)
        let keyed = rt.flatNodes.filter { names.contains($0.key ?? "") }
        #expect(keyed.count == names.count * 2)
        #expect(Set(keyed.map(\.path)).count == keyed.count)
        #expect(rt.portalRoots.count == names.count)
        let paths = HeadlessTreePath.paths(rt.elements())
        for key in names {
            let segment = pathSegment(key)
            #expect(paths.contains("#0/trigger/\(segment)"))
            #expect(paths.contains("#0/trigger/#p/\(segment)"))
        }
        for node in keyed where node.el.portalMeta != nil {
            #expect(node.path.contains("/#p/"))
            #expect(node.path.split(separator: "/").last?.first == "@")
        }
    }

    @Test func tracePathsFollowOwnersBeforeAndAfterHosts() {
        for ancestor in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(480, 300), pixelScale: 1) { _, _ in
                let owner: El<Int> = el().key("trigger").size(80, 20)
                    .portal("layer", el().key("popup").size(12, 12))
                let host: El<Int> = col().size(240, 150).overlayTarget("layer")
                if ancestor { return host.child(owner) }
                return col().sizeFull().child(host).child(owner)
            }
            _ = rt.frame(at: 0)
            let paths = HeadlessTreePath.paths(rt.elements())
            #expect(paths.contains("#0/trigger/#p/popup"))
        }
    }

    @Test func noRelocationScanAfterLastPopupClosed() {
        let rt = Runtime(state: true, viewport: Vec2(400, 300), pixelScale: 1) { open, _ in
            var trigger: El<Bool> = el().key("trigger").size(40, 25)
            if open { trigger = trigger.portal("layer", el().key("one").size(50, 40)) }
            return col().sizeFull().child(trigger)
                .child(el().size(200, 120).overlayTarget("layer"))
        }
        _ = rt.frame(at: 0)
        let scans = rt.portalScans
        #expect(scans > 0)
        rt.update { open, _ in open = false }
        _ = rt.frame(at: 0.1)
        rt.update { open, _ in open = false }
        _ = rt.frame(at: 0.2)
        #expect(rt.portalScans == scans)
        #expect(rt.portalRoots.isEmpty)
        #expect(rt.portalWarnings().isEmpty)
    }
}
