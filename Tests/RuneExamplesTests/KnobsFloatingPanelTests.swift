import Rune
import RuneKnobs
import Testing
@testable import RuneKnobsDemo

@MainActor
@Suite("Knobs demo playground", .serialized)
struct KnobsFloatingPanelTests {
    private func runtime() -> Runtime<KnobsDemoState> {
        RuneKnobsDemoApp.makeApp().headlessRuntime(size: Vec2(1240, 820), processEnvironment: [:])
    }

    private func open(_ variant: String? = nil) throws -> Runtime<KnobsDemoState> {
        let rt = runtime()
        try rt.openPlayground(at: "floating-panel", variant: variant)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.25)
        return rt
    }

    private func panel(_ rt: Runtime<KnobsDemoState>) throws -> Knobs {
        let floating = rt.playgroundState(as: FloatingDemo.self)
        return try #require(floating).knobs
    }

    @Test func toggleBindingIsVisibleAndWorksOnThisPlatform() {
        let rt = runtime()
        _ = rt.frame(at: 0)
        let label = "\(RuneKnobs.keybind().label()) opens the knobs"
        let cardText = rt.elements().compactMap(\.text)
        #expect(cardText.contains(label))
        let mac = KeyPlatform.current == .mac
        let chord = KeyEvent(key: .command("k"), mods: Mods(shift: !mac, ctrl: true, alt: true, logo: mac))
        let handled = rt.keyDown(chord, at: 0.1)
        _ = rt.frame(at: 0.12)
        #expect(handled && rt.state.knobs.open)
        let closed = rt.keyDown(KeyEvent(key: .escape), at: 0.2)
        #expect(closed && !rt.state.knobs.open)
    }

    @Test(arguments: ["Tables", "Group picker", "Search knobs", "Choice dropdown"])
    func variantsExposeARealPanelAndMenu(_ variant: String) throws {
        let rt = try open(variant)
        let knobs = try panel(rt)
        #expect(knobs.open && knobs.group == "Tables")
        #expect(knobs.get(tableSurface) == 1)
        #expect(!rt.state.knobs.open)
        let keys = Set(rt.elements().compactMap(\.key))
        for key in ["canvas", "timeline", "header", "composer", "table", "knobs-floating-panel"] {
            #expect(keys.contains(key))
        }
        let texts = rt.elements().compactMap(\.text)
        #expect(texts.contains("16 regions") && texts.contains(RuneKnobs.keybind().label()))
        switch variant {
        case "Group picker":
            #expect(knobs.groupsOpen && keys.contains("knobs-group-input"))
            #expect(keys.contains("knobs-group-hit-15"))
        case "Search knobs":
            #expect(knobs.groupsOpen)
            let hits = rt.elements().filter { $0.key?.hasPrefix("knobs-group-hit-") == true }.compactMap(\.label)
            #expect(hits == ["Tables · Cell padding", "Terminal · Cell padding"])
        case "Choice dropdown":
            #expect(knobs.choiceOpen(group: "Tables", knob: "Table surface"))
            let choices = rt.elements().filter { $0.key?.hasPrefix("knobs-opt-") == true }.compactMap(\.label)
            #expect(choices == ["Flat", "Console v2", "Tonal tray", "Hairline", "Minimal", "Card"])
        default:
            #expect(!knobs.menuOpen)
        }
    }

    @Test(arguments: ["Group picker", "Choice dropdown"])
    func backdropsCoverAnOffsetStageAndDismissOnPress(_ variant: String) throws {
        let rt = try open(variant)
        rt.settleAll()
        let layer = rt.element(byKey: "knobs-layer")?.rect
        let bounds = try #require(layer)
        #expect(bounds[0] > 0)
        let menu = variant == "Group picker" ? "group" : "choice"
        let backdrop = rt.element(byKey: "knobs-\(menu)-backdrop")?.visible
        #expect(backdrop == bounds)
        let point = Vec2(bounds[0] + bounds[2] - 14, bounds[1] + bounds[3] - 20)
        let now = rt.currentTime + 0.01
        rt.pointerDown(at: point, at: now)
        let dismissed = try panel(rt)
        #expect(dismissed.open && !dismissed.menuOpen)
        rt.pointerUp(at: point, at: now + 0.01)
    }

    @Test(arguments: ["g", "d"])
    func keyboardTriggersOpenMenusAndChoiceChangesThePreview(_ key: String) throws {
        let rt = try open()
        let handled = rt.keyDown(KeyEvent(key: .text(key)), at: 0.4)
        _ = rt.frame(at: 0.45)
        let knobs = try panel(rt)
        #expect(handled && knobs.menuOpen)
        if key == "g" {
            #expect(knobs.groupsOpen)
        } else {
            #expect(knobs.choiceOpen(group: "Tables", knob: "Table surface"))
            try rt.tryClick("knobs-opt-4")
            let changed = try panel(rt)
            #expect(!changed.menuOpen && changed.get(tableSurface) == 4)
            let table = rt.element(byKey: "table")?.path
            let prefix = try #require(table) + "/"
            let cells = rt.elements().filter { !$0.exiting && $0.path.hasPrefix(prefix) }.compactMap(\.text)
            #expect(cells.contains("Minimal") && !cells.contains("Console v2"))
            #expect(rt.state.knobs.get(tableSurface) == 1)
        }
    }
}
