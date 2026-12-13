import Testing
@testable import Rune

@Suite("Text selection beneath menu layers")
struct MenuModalSelectionTests {
    private func make(_ tree: El<Int>) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(400, 300)) { _, _ in tree }
        _ = rt.frame(at: 0)
        return rt
    }

    private func index(_ key: String, _ rt: Runtime<Int>) throws -> Int {
        try #require(rt.flatNodes.first { $0.key == key }?.index)
    }

    @Test func onlyTheFrontDialogsContentsRemainSelectable() throws {
        let rt = make(col().key("root").size(400, 300)
            .child(el().key("background").size(80, 20))
            .child(col().key("rear").role(.dialog).size(200, 120).modal(true)
                .child(el().key("rear-leaf").size(80, 20)))
            .child(col().key("front").role(.dialog).size(200, 120).modal(true)
                .child(el().key("front-leaf").size(80, 20))
                .child(col().key("menu").role(.menu).size(100, 60).modal(true)
                    .child(el().key("item").size(80, 20)))))
        let leaf = try index("front-leaf", rt)
        let item = try index("item", rt)
        let rear = try index("rear-leaf", rt)
        let background = try index("background", rt)
        #expect(rt.blockedOnlyByMenuModal(leaf))
        #expect(rt.selectionAllowed(leaf))
        #expect(!rt.blockedOnlyByMenuModal(item) && rt.selectionAllowed(item))
        #expect(!rt.blockedOnlyByMenuModal(rear) && !rt.selectionAllowed(rear))
        #expect(!rt.blockedOnlyByMenuModal(background) && !rt.selectionAllowed(background))
    }

    @Test(arguments: [ElementRole.dialog, .alertDialog, .listbox, .group])
    func intendedOwnerRoleSurvivesAnEmbeddedMenu(_ role: ElementRole) throws {
        let rt = make(col().key("root").size(400, 300)
            .child(el().key("behind").size(80, 20))
            .child(col().key("owner").role(role).size(200, 120).modal(true)
                .child(el().role(.menu).size(80, 24))))
        let owner = try index("owner", rt)
        let behind = try index("behind", rt)
        #expect(rt.isMenuModal(owner) == (role == .group))
        #expect(rt.selectionAllowed(behind) == (role == .group))
    }

    @Test func independentlyScopedMenusPreserveTheOutsidePane() throws {
        let rt = make(col().key("root").size(400, 300)
            .child(col().key("host").size(180, 150)
                .child(el().key("behind").size(80, 20))
                .child(el().key("inert").size(80, 20).inert())
                .child(col().key("sheet").role(.dialog).size(100, 40).modal(true).modalScope("host")
                    .child(el().key("leaf").size(50, 20)))
                .child(el().role(.menu).key("menu").size(80, 24).modal(true).modalScope("host")))
            .child(el().key("other").size(180, 80)))
        let leaf = try index("leaf", rt)
        let other = try index("other", rt)
        let behind = try index("behind", rt)
        let inert = try index("inert", rt)
        #expect(rt.blockedOnlyByMenuModal(leaf) && rt.selectionAllowed(leaf))
        #expect(!rt.blockedOnlyByMenuModal(other) && rt.selectionAllowed(other))
        #expect(!rt.blockedOnlyByMenuModal(behind) && !rt.selectionAllowed(behind))
        #expect(!rt.selectionAllowed(inert))
        #expect(!rt.isMenuModal(-1) && !rt.blockedOnlyByMenuModal(rt.flatNodes.count))
        #expect(!rt.selectionAllowed(-1) && !rt.selectionAllowed(Int.max))
    }

    @Test func menuSubmodalDoesNotChangeWrapperSemantics() throws {
        let rt = make(col().key("root").modal(true).size(400, 300)
            .child(el().key("layer").role(.menu).size(100, 40).modal(true)))
        let root = try index("root", rt)
        let layer = try index("layer", rt)
        #expect(!rt.isMenuModal(root) && rt.isMenuModal(layer))
    }
}
