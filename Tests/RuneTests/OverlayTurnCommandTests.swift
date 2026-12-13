import Testing
@testable import Rune

@MainActor
@Suite("Commands from a panel's own callbacks")
struct OverlayTurnCommandTests {
    private final class Owner {
        weak var handle: OverlayHandle<[String]>?
    }

    @Test func aPressCanHideUpdateAndReshowItsOwnPanel() throws {
        let owner = Owner()
        var options = OverlayOptions()
        options.input = .all
        let spec = OverlaySpec(name: "picker", size: Vec2(160, 60), options: options,
                               makeState: { [String]() }) { _, _ in
            el().key("switch").sizeFull().hit().onClick { state, _ in
                guard let panel = owner.handle else { return }
                state.append("press")
                panel.hide()
                panel.update { $0.append(panel.isVisible ? "visible" : "hidden") }
                panel.show()
                panel.update { $0.append(panel.isVisible ? "shown" : "not shown") }
                if panel.readStateIfReady({ $0.count }) != nil { state.append("nested read") }
                state.append("return")
            }
        }
        let handle = OverlayHandle(spec: spec)
        owner.handle = handle
        defer { handle.close() }
        handle.show()
        let rt = handle.runtime
        rt.frame(at: 0)
        _ = try #require(rt.element(byKey: "switch"))
        rt.pointerDown(at: Vec2(20, 20), at: 0.05)
        rt.pointerUp(at: Vec2(20, 20), at: 0.1)
        #expect(handle.readStateIfReady { $0 } == ["press", "return", "hidden", "shown"])
        #expect(handle.isVisible)
        #expect(rt.turnDepth == 0)
    }

    @Test func closingFromAnUpdateDropsSubsequentCommands() {
        let spec = OverlaySpec(name: "closing", size: Vec2(160, 60), makeState: { [String]() }) { _, _ in
            el().sizeFull()
        }
        let handle = OverlayHandle(spec: spec)
        let rt = handle.runtime
        handle.show()
        rt.update(at: 0) { state, _ in
            state.append("mutated")
            handle.update { $0.append("before") }
            handle.close()
            handle.update { $0.append("after") }
            handle.show()
        }
        #expect(rt.state == ["mutated", "before"])
        #expect(handle.isClosed)
        #expect(!handle.isVisible)
    }
}
