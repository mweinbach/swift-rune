import Testing
import Rune
import RuneKit
import RuneKitGalleryScene

@Suite("Interactive Kit Gallery stories")
struct GalleryWidgetParityTests {
    private func render(_ id: String) -> Runtime<GalleryState> {
        var state = GalleryState()
        applyStorySetup(&state, storyId: id)
        let rt = Runtime(state: state, viewport: Vec2(720, 720), view: galleryView)
        rt.frame(at: 0)
        rt.settleAll()
        rt.frame(at: 0.01)
        return rt
    }

    @Test func controlsUseActualForcedStatesAndStableKeys() throws {
        for icon in [false, true] {
            let rt = render(icon ? "ui-icon-button--all-states" : "ui-button--all-states")
            var variants = ["neutral", "contrast", "submit", "ghost", "danger"]
            if !icon { variants.append(contentsOf: ["warning", "ghost-muted", "ghost-faint", "loading"]) }
            for variant in variants {
                for state in ["default", "hover", "pressed", "focus", "disabled"] {
                    let key = "\(variant)-\(state)"
                    let button = try #require(rt.element(byKey: key))
                    #expect(button.role == .button)
                    if icon { #expect(button.label == "Add") }
                }
            }
            let rest = try #require(rt.element(byKey: "neutral-default"))
            let hover = try #require(rt.element(byKey: "neutral-hover"))
            let pressed = try #require(rt.element(byKey: "neutral-pressed"))
            #expect(rest.fill != hover.fill)
            #expect(hover.fill != pressed.fill)
        }
    }

    @Test func anchoredCommandPopupSelectsAndReturnsFocusToComposer() throws {
        let rt = render("rune-popup-list--composer")
        let editor = try #require(rt.element(byKey: "composer-input"))
        let option = try #require(rt.element(byKey: "popup-list-option-compact"))
        #expect(option.rect[1] > editor.rect[1])
        #expect(editor.label == "Command")
        let p = try rt.findClickPoint("popup-list-option-compact")
        rt.pointerMove(to: p, at: 0.02)
        rt.pointerDown(at: p, at: 0.02)
        rt.pointerUp(at: p, at: 0.03)
        rt.frame(at: 0.04)
        rt.frame(at: 0.05)
        #expect(rt.state.open == nil)
        #expect(rt.state.edits[7].text == "/compact ")
        #expect(rt.focusedKey == "composer-input")
    }
}
