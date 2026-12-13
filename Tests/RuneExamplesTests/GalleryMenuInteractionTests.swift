import Rune
import RuneKitGalleryScene
import Testing

@MainActor
@Suite("Gallery menu interaction", .serialized)
struct GalleryMenuInteractionTests {
    private func runtime(_ story: String, inWindow: Bool) -> Runtime<GalleryState> {
        let rt = RuneKitGalleryScene.buildApp().inWindowPopupMenus(inWindow)
            .headlessRuntime(size: Vec2(720, 480), processEnvironment: [:])
        rt.dispatchFocus(true, at: 0)
        rt.update { state, _ in
            applyStorySetup(&state, storyId: story)
            if story == "rune-menu--field-menu-fallback" {
                state.on.remove("fm-preview")
                state.fieldMenuEdit.focused = true
                state.fieldMenuEdit.setSelection(anchor: 0, focus: 11)
            }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func fieldMenuCutsAndPastesTheSelection(inWindow: Bool) throws {
        let rt = runtime("rune-menu--field-menu-fallback", inWindow: inWindow)
        let board = Clipboard(kind: .memory)
        rt.useClipboard(board)
        func choose(_ id: String) throws {
            let now = rt.currentTime + 0.05
            _ = rt.keyDown(KeyEvent(key: .contextMenu), at: now)
            _ = rt.frame(at: now + 0.01)
            if !inWindow && popupMenuSupported() {
                #expect(rt.hasPopup)
                try rt.resolvePopup(id)
                _ = rt.frame(at: now + 0.02)
            } else {
                let open = rt.state.fieldMenu != nil
                #expect(open)
                try rt.tryClick("fm-\(id)")
                let closed = rt.state.fieldMenu == nil
                #expect(closed && rt.state.fieldMenuLast == id)
            }
            let focused = rt.state.fieldMenuEdit.focused
            #expect(focused)
        }

        try choose("cut")
        let copied = board.readRich(sanitizeUntrustedHTML: false).content.text
        let afterCut = rt.state.fieldMenuEdit.text
        #expect(copied == "Select text")
        #expect(afterCut == ", right-click or press Shift+F10")
        try choose("paste")
        let restored = rt.state.fieldMenuEdit.text
        #expect(restored == "Select text, right-click or press Shift+F10")
    }

    @Test(arguments: [false, true])
    func pickerAndShareSubmenuDeliverTheirSelections(inWindow: Bool) throws {
        let rt = runtime("rune-menu--popup-menu-fallback", inWindow: inWindow)
        let native = !inWindow && popupMenuSupported()
        func choose(_ id: String) throws {
            if native {
                #expect(rt.hasPopup)
                try rt.resolvePopup(id)
                _ = rt.frame(at: rt.currentTime + 0.02)
            } else {
                let open = rt.state.popupMenu != nil
                #expect(open)
                try rt.tryClick("popup-menu-fallback-item-\(id)")
            }
            let closed = rt.state.popupMenu == nil
            #expect(closed && !rt.hasPopup)
        }

        try rt.tryClick("pm-picker-btn")
        // The picker waits for its button's layout to settle. The context
        // menu below is anchored to a point and can be shown immediately.
        rt.settleAll()
        _ = rt.frame(at: rt.currentTime + 0.02)
        if !native {
            // The menu's own modal shield blocks input to the picker.
            // It must keep the original request alive across frames.
            let mounted = rt.state.popupMenu != nil
            #expect(mounted && rt.hasPopup)
            _ = rt.frame(at: rt.currentTime + 0.02)
            #expect(rt.hasPopup)
        }
        try choose("dark")
        let theme = rt.state.popupMenuTheme
        #expect(theme == "dark")

        let area = rt.element(byKey: "pm-ctx-area")?.rect
        let rect = try #require(area)
        let point = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        let now = rt.currentTime + 0.05
        rt.secondaryDown(at: point, at: now)
        rt.secondaryUp(at: point, mods: .none, at: now + 0.01)
        _ = rt.frame(at: now + 0.02)
        if !native { try rt.tryClick("popup-menu-fallback-sub-4") }
        try choose("mail")
        let share = rt.state.popupMenuLast
        #expect(share == "mail")
    }
}
