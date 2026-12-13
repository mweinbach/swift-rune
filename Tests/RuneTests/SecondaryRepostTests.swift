import Testing
@testable import Rune

@MainActor
@Suite("Modal secondary repost and capture")
struct SecondaryRepostTests {
    private enum Kind: CaseIterable { case menu, menuChild, dialog, tx, locked, trap }
    private enum Action: CaseIterable { case close, refuse, replace, inert }
    private struct Model {
        var open = true
        var newLayer = false
        var closes = 0
        var hits: [String] = []
        var repost: Bool?
        var edit = TextEdit("one")
        var other = TextEdit("two")
    }

    @Test func platformPolicy() {
        for platform in SecondaryPlatform.allCases {
            for menu in [true, false] {
                for requested in [true, false, nil] {
                    #expect(OutsideSecondary.policy(platform, menu: menu, dismissible: false, repost: requested) == .swallow)
                    let expectRepost = requested ?? (menu && platform == .windows)
                    let decision = OutsideSecondary.policy(platform, menu: menu, dismissible: true, repost: requested)
                    #expect(decision == (expectRepost ? .dismissRepost : .dismissSwallow))
                }
            }
        }
    }

    private func runtime(_ kind: Kind, _ repost: Bool?, action: Action = .close) -> Runtime<Model> {
        Runtime(state: Model(repost: repost), viewport: Vec2(400, 200), pixelScale: 1) { state, _ in
            let a: El<Model> = el().key("a").absolute(x: 0, y: 0).size(120, 60)
                .onSecondaryPress { state, _, _ in state.hits.append("a") }
            let b: El<Model> = el().key("b").absolute(x: 0, y: 80).size(120, 60)
                .onSecondaryPress { state, _, _ in state.hits.append("b") }
            var root: El<Model> = col().key("root").sizeFull().child(action == .inert ? a.inert() : a).child(b)
            if state.open {
                var modal: El<Model> = col().key("modal").absolute(x: 200, y: 0).size(140, 120)
                if kind == .trap {
                    modal = modal.role(.menu).modalTrap()
                } else {
                    modal = modal.modalTx(clickOutside: kind != .locked) { state, tx in
                        state.closes += 1
                        if action != .refuse { state.open = false }
                        if action == .replace { state.newLayer = true }
                        if kind == .tx { tx.instant() }
                    }
                    if kind == .menuChild {
                        modal = modal.child(el().key("inside").role(.menu).size(140, 120))
                    } else {
                        modal = modal.role(kind == .dialog ? .dialog : .menu)
                    }
                }
                if let requested = state.repost { modal = modal.modalSecondaryRepost(requested) }
                root = root.child(modal)
            }
            if state.newLayer {
                root = root.child(el().key("replacement").absolute(x: 170, y: 10).size(40, 40).modalTrap())
            }
            return root
        }
    }

    @Test func allPlatformsDismissOnDownAndRepostOnRelease() {
        let p = Vec2(20, 20)
        for platform in SecondaryPlatform.allCases {
            for kind in Kind.allCases {
                let allowed = kind != .trap && kind != .locked
                for repost in [nil, true, false] {
                    for crossFrame in [false, true] {
                        let rt = runtime(kind, repost)
                        let context = "\(platform), \(kind), repost \(String(describing: repost)), frame \(crossFrame)"
                        _ = rt.frame(at: 0)
                        rt.secondaryDown(at: p, platform: platform, at: 0.01)
                        #expect(rt.secondaryClaim() == "app", Comment(rawValue: context))
                        if crossFrame { _ = rt.frame(at: 0.02) }
                        #expect(rt.state.open == !allowed, Comment(rawValue: context))
                        #expect(rt.state.hits.isEmpty)
                        rt.secondaryUp(at: p, at: 0.03)
                        _ = rt.frame(at: 0.04)
                        let hit = allowed && (repost ?? (platform == .windows && kind != .dialog))
                        #expect(rt.state.closes == (allowed ? 1 : 0), Comment(rawValue: context))
                        #expect(rt.state.hits == (hit ? ["a"] : []), Comment(rawValue: context))
                    }
                }
            }
        }
    }

    @Test func replacementRefusalAndDraggingOffDiscardThePress() {
        for action in Action.allCases {
            for crossFrame in [true, false] {
                let rt = runtime(.menu, true, action: action)
                _ = rt.frame(at: 0)
                rt.secondaryDown(at: Vec2(20, 20), platform: .linux, at: 0.01)
                if crossFrame { _ = rt.frame(at: 0.02) }
                rt.secondaryUp(at: Vec2(20, action == .close ? 100 : 20), at: 0.03)
                _ = rt.frame(at: 0.04)
                #expect(rt.state.closes == 1)
                #expect(rt.state.hits.isEmpty)
            }
        }
    }

    @Test func explicitOverrideOnStableMemoHostWins() {
        for initial in [true, false] {
            for inside in [true, false] {
                let rt = Runtime(state: Model(repost: initial), viewport: Vec2(400, 200)) { state, _ in
                    var root: El<Model> = col().sizeFull()
                        .child(el().key("a").absolute(x: 0, y: 0).size(120, 60)
                            .onSecondaryPress { model, _, _ in model.hits.append("a") })
                    if state.open {
                        var modal: El<Model> = memo("menu", deps: 0) {
                            let node: El<Model> = col().key("modal").role(.menu)
                                .absolute(x: 200, y: 0).size(140, 120).child(el().key("item").size(120, 32))
                            return inside ? node.modal(clickOutside: true) { $0.open = false } : node
                        }
                        if !inside { modal = modal.modal(clickOutside: true) { $0.open = false } }
                        root = root.child(modal.modalSecondaryRepost(state.repost ?? false))
                    }
                    return root
                }
                _ = rt.frame(at: 0)
                rt.update { state, _ in state.repost = !initial }
                _ = rt.frame(at: 0.01)
                rt.secondaryDown(at: Vec2(20, 20), platform: .windows, at: 0.02)
                rt.secondaryUp(at: Vec2(20, 20), at: 0.03)
                #expect(!rt.state.open)
                #expect(rt.state.hits == (initial ? [] : ["a"]))
            }
        }
    }

    @Test func immediatePointerAPIRetainsSwiftTiming() {
        for repost in [true, false] {
            let rt = runtime(.dialog, repost)
            _ = rt.frame(at: 0)
            rt.pointerDown(at: Vec2(20, 20), button: .secondary, at: 0.02)
            #expect(rt.state.closes == 1)
            #expect(rt.state.hits == (repost ? ["a"] : []))
            rt.pointerUp(at: Vec2(20, 20), button: .secondary, at: 0.03)
            #expect(rt.state.hits.count == (repost ? 1 : 0))
        }
    }

    @Test func fieldPaddingRequiresExactlyOneEnabledInput() {
        for plural in [true, false] {
            let rt = Runtime(state: Model(), viewport: Vec2(300, 100)) { _, _ in
                var wrapper: El<Model> = col().role(.textInput).size(260, 90)
                    .child(textInput(key: "field", \Model.edit).size(100, 32))
                if plural { wrapper = wrapper.child(textInput(key: "other", \Model.other).size(100, 32)) }
                return wrapper
            }
            _ = rt.frame(at: 0)
            rt.secondaryDown(at: Vec2(210, 65), platform: .web, at: 0.1)
            #expect(rt.secondaryClaim() == (plural ? "" : "field"))
            rt.secondaryAbandon()
            #expect(rt.secondaryClaim().isEmpty)
        }
    }

    @Test func pointThenKeyWaitsOnlyForTheKey() throws {
        let rt = Runtime(state: [String](), viewport: Vec2(180, 80)) { _, _ in
            col().sizeFull().child(el().key("menu").size(80, 40))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            let menu = PopupMenu().item("show", "Show")
            tx.popupMenu(menu, at: Vec2(10, 12)) { (s: inout [String], choice, _) in
                s.append(choice ?? "dismiss")
            }
            tx.popupMenu(menu, at: "menu") { (s: inout [String], choice, _) in
                s.append(choice ?? "dismiss")
            }
        }
        #expect(!rt.popupWaitsForLayout)
        _ = try #require(rt.takePopup()).get()
        try rt.resolvePopup(nil)
        #expect(rt.popupWaitsForLayout)
        #expect(rt.takePopup() == nil)
        _ = rt.frame(at: 0.1)
        #expect(!rt.popupWaitsForLayout)
        _ = try #require(rt.takePopup()).get()
        try rt.resolvePopup("show")
        #expect(rt.state == ["dismiss", "show"])
    }

    @Test func imageUsesItsOwnOptInMenuAheadOfContainer() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 100)) { _, _ in
            col().sizeFull().onSecondaryPress { s, _, _ in s += 1 }
                .child(el().key("image").size(60, 40).imageMenu(ImageMenu(address: "https://example.org/logo.png")))
        }
        _ = rt.frame(at: 0)
        rt.secondaryDown(at: Vec2(10, 10), platform: .web, at: 0.01)
        #expect(rt.secondaryClaim() == "app")
        rt.secondaryUp(at: Vec2(10, 10), at: 0.02)
        #expect(rt.state == 0)
        let result = try #require(rt.takePopup())
        guard case .success(let popup) = result else { Issue.record("Expected image menu"); return }
        let ids = popup.menu.entries.compactMap { row -> String? in
            if case .item(let item) = row { item.id } else { nil }
        }
        #expect(ids == ["copy-image-address"])
    }

    @Test func staleModalAndParentReferencesTerminateInputWalks() throws {
        let rt = runtime(.menu, true)
        _ = rt.frame(at: 0)
        let i = try #require(rt.flatNodes.firstIndex { $0.key == "modal" })
        rt.flatNodes.removeSubrange(i...)
        #expect(rt.blockingModal(at: Vec2(10, 10)) == nil)
        #expect(!rt.isNodeDisabled(i))
        #expect(rt.findFocusGroupAncestor(of: i) == nil)
        #expect(rt.a11yActionAncestor(of: i) == nil)

        let a = try #require(rt.flatNodes.firstIndex { $0.key == "a" })
        let b = try #require(rt.flatNodes.firstIndex { $0.key == "b" })
        rt.flatNodes[b].parentIndex = a
        for invalid in [Int.max, b] {
            rt.flatNodes[a].parentIndex = invalid
            #expect(!rt.isNodeDisabled(b))
            #expect(!rt.isNodeHardDisabled(b))
            #expect(!rt.isNodeReadOnly(b))
            #expect(!rt.a11yAllowed(b))
            #expect(rt.findFocusGroupAncestor(of: b) == nil)
            #expect(rt.highlightRowIndex(for: b) == nil)
        }
    }
}
