import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Linked images and text selection menus")
struct LinkedImageMenuTests {
    private func ids(_ menu: PopupMenu) -> [String] {
        menu.entries.map { entry in
            switch entry {
            case .item(let item): return item.id
            case .separator: return "-"
            case .submenu: return "submenu"
            }
        }
    }

    @Test func nearestValidLinkUsesItsCustomPressAndCopiedAddress() throws {
        let rt = Runtime(state: 0, viewport: Vec2(150, 145)) { _, _ -> El<Int> in
            col().sizeFull().href("https://example.org/post").onPress { count, _ in count += 1 }
                .child(col().sizeFull().href("javascript:invalid")
                    .child(el().key("image").size(120, 100).imageMenu(.init(address: "https://example.org/photo"))))
        }
        _ = rt.renderFrame(at: 0)
        for (step, picked) in ["open-link", "copy-link", "copy-image-address"].enumerated() {
            let time = 0.1 * Double(step + 1)
            rt.pointerDown(at: Vec2(30, 20), button: .secondary, at: time)
            _ = rt.renderFrame(at: time + 0.01)
            let popup = try #require(rt.takePopup()).get()
            #expect(ids(popup.menu) == ["open-link", "copy-link", "-", "copy-image-address"])
            try rt.resolvePopup(picked)
            _ = rt.renderFrame(at: time + 0.02)
            #expect(rt.state == 1)
            if picked != "open-link" {
                #expect(rt.takeCopyRequest() == (step == 1 ? "https://example.org/post" : "https://example.org/photo"))
            }
            rt.pointerUp(at: Vec2(30, 20), button: .secondary, at: time + 0.03)
        }
    }

    @Test func selectableImageHasCopyButExplicitSecondaryPressWins() throws {
        let rt = Runtime(state: false, viewport: Vec2(200, 100)) { ownPress, _ -> El<Bool> in
            let item: El<Bool> = text("Caption").selectable().key("image")
                .imageMenu(.init(address: "https://example.org/photo"))
            return ownPress ? item.onSecondaryPress { _, _, _ in } : item
        }
        _ = rt.renderFrame(at: 0)
        let index = try #require(rt.flatNodes.first { $0.key == "image" }?.index)
        #expect(rt.openImageMenu(on: index, at: .zero, at: 0.01))
        let popup = try #require(rt.takePopup()).get()
        #expect(ids(popup.menu) == ["copy-image-address", "-", "copy"])
        #expect(popup.menu.findItem(id: "copy")?.enabled == false)
        try rt.resolvePopup(nil)
        rt.update { ownPress, tx in ownPress = true; tx.instant() }
        _ = rt.renderFrame(at: 0.1)
        #expect(!rt.openImageMenu(on: index, at: .zero, at: 0.12))
        #expect(rt.takePopup() == nil)
    }
}
