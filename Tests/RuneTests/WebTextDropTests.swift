import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Web text drop routing")
struct WebTextDropTests {
    struct Model {
        var hovered: [Bool] = []
        var texts: [String] = []
        var paths: [URL] = []
        var point: Vec2?
        var operation: DragOperation?
        var installed = true
        var moveOverride = false
        var zoom: Float = 1
    }

    private func make(_ model: Model = Model()) throws -> WebAppHost<Model> {
        let spec = AppSpec(title: "Text drop", size: Vec2(200, 100), state: model) { m, cx -> El<Model> in
            cx.zoom(m.zoom)
            let root: El<Model> = el().size(200, 100)
            guard m.installed else { return root }
            return root.child(el().key("target").size(120, 60)
                .onDropHover { s, active, _ in s.hovered.append(active) }
                .onDropMove { s, _, tx in
                    if s.moveOverride { tx.setDropOperation(.move) }
                }
                .onDropText { s, text, tx in
                    s.texts.append(text)
                    s.paths = tx.dragPaths()
                    s.point = tx.dropPoint?.local
                    s.operation = tx.dropOperation()
                })
        }
        let host = WebAppHost(spec: spec)
        _ = try host.renderFrame(at: 0)
        return host
    }

    @Test func sessionSynchronouslyAnswersHoverAndClaimWithoutFileNames() throws {
        let host = try make(Model(moveOverride: true))
        let session = WebBrowserSession(host)
        let over = Data(#"{"kind":"text_drag_over","x":32,"y":24,"allowed":"copyMove"}"#.utf8)
        #expect(session.send(over, at: 0.01))
        #expect(session.dropState() == WebDrop.stateCode(effect: "move", claimed: false))
        #expect(host.runtime.draggingText)
        #expect(host.runtime.state.hovered == [true])
        let drop = Data(#"{"kind":"text_drop","x":32,"y":24,"text":"one 🧭 two","allowed":"copyMove"}"#.utf8)
        #expect(session.send(drop, at: 0.02))
        #expect(session.dropState() == WebDrop.stateCode(effect: "none", claimed: true))
        #expect(host.runtime.state.texts == ["one 🧭 two"])
        #expect(host.runtime.state.paths.isEmpty)
        #expect(host.runtime.state.operation == .move)
        #expect(host.runtime.state.point == Vec2(32, 24))
        #expect(host.runtime.state.hovered == [true, false])
        #expect(!host.runtime.webFileDragActive)
    }

    @Test func leaveEmptyTextAndRepresentationChangesClearHover() throws {
        let host = try make()
        let over = WebDropEvent(kind: .textOver, point: Vec2(50, 25))
        #expect(host.handleFileDrop(over, at: 0.01))
        #expect(host.dropState == 1)
        #expect(host.handleFileDrop(WebDropEvent(kind: .over, point: Vec2(50, 25)), at: 0.02))
        #expect(!host.runtime.draggingText)
        #expect(host.dropState == 0)
        #expect(host.handleFileDrop(over, at: 0.03))
        #expect(!host.handleFileDrop(WebDropEvent(kind: .textDrop, text: ""), at: 0.04))
        #expect(host.runtime.state.texts.isEmpty)
        #expect(host.dropState == 0)
        #expect(!host.runtime.webFileDragActive)
        #expect(host.handleFileDrop(over, at: 0.05))
        #expect(host.handleFileDrop(WebDropEvent(kind: .leave), at: 0.06))
        #expect(!host.handleFileDrop(WebDropEvent(kind: .leave), at: 0.07))
        #expect(host.runtime.state.hovered == [true, false, true, false, true, false])
    }

    @Test func claimedAnswerUsesFreshTreeAndZoomedCoordinates() throws {
        let host = try make(Model(installed: false, zoom: 2))
        host.runtime.update(at: 0.01) { s, _ in s.installed = true }
        let drop = WebDropEvent(kind: .textDrop, point: Vec2(80, 40), text: "mounted")
        #expect(host.handleFileDrop(drop, at: 0.02))
        #expect(host.dropState == 8)
        #expect(host.runtime.state.texts == ["mounted"])
        #expect(host.runtime.state.point == Vec2(40, 20))
        host.runtime.update(at: 0.03) { s, _ in s.installed = false }
        #expect(host.handleFileDrop(drop, at: 0.04))
        #expect(host.dropState == 0)
        #expect(host.runtime.state.texts == ["mounted"])
    }
}
