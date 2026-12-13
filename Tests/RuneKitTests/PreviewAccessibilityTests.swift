import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@MainActor @Suite("Modal image and custom previews")
struct PreviewAccessibilityTests {
    private struct App {
        var zoom = ImageZoom()
        var stage = StageZoom()
        var open = false
        var closes = 0
    }

    private func preview(frame: Bool, webFocus: Bool = false, label: String = " ", bounded: Bool = false) -> Runtime<App> {
        let size = Vec2(900, 640)
        let rt = Runtime(state: App(), viewport: size) { state, cx in
            if webFocus { cx.webFocus() }
            let k = Kit.neutral(dark: false)
            var view: El<App> = col().sizeFull()
                .child(Button<App>(key: "other", "Other").build(k))
                .child(Button<App>(key: "target", "Target").build(k))
            guard state.open else { return view }
            let close: (inout App, inout Tx) -> Void = { state, _ in state.open = false; state.closes += 1 }
            let overlay: El<App>
            if frame {
                overlay = PreviewFrame<App>(el().size(200, 100))
                    .label(label).focusReturn("target").onClose(close).build(k)
            } else {
                overlay = Preview(\App.zoom, natural: Vec2(600, 400), image: el())
                    .label(label).focusReturn("target").onClose(close)
                    .build(state.zoom, kit: k, window: size)
            }
            if bounded { view = view.child(el().absolute(x: 0, y: 0).size(600, 400).child(overlay)) }
            else { view = view.child(overlay) }
            return view
        }
        rt.setFullKeyboardAccess(true)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("other", focusVisible: true) }
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "other")
        rt.update { state, _ in state.open = true }
        _ = rt.frame(at: 0.05)
        return rt
    }

    private func send(_ key: Key, shift: Bool = false, to rt: Runtime<App>) {
        let event = KeyEvent(key: key, mods: Mods(shift: shift))
        _ = rt.keyDown(event, at: rt.currentTime)
        _ = rt.keyUp(event, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + 0.01)
    }

    @Test func modalNamesTabCycleAndDismissal() throws {
        func flatten(_ object: [String: Any]) -> [[String: Any]] {
            [object] + ((object["children"] as? [[String: Any]]) ?? []).flatMap(flatten)
        }
        for frame in [false, true] {
            for web in [false, true] {
                let label = web ? "Architecture diagram" : " "
                let rt = preview(frame: frame, webFocus: web, label: label)
                #expect(rt.focusedKey == ImageZoomKeys.close)
                let json = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))
                let nodes = flatten(try #require(json as? [String: Any]))
                let modal = try #require(nodes.first { $0["key"] as? String == ImageZoomKeys.preview })
                #expect(modal["name"] as? String == (web ? label : "Preview"))
                #expect(modal["role"] as? String == "dialog")
                #expect((modal["states"] as? [String])?.contains("modal") == true)
                #expect(!nodes.contains { $0["key"] as? String == "other" })
                var visited: Set<String> = []
                for shift in [false, true] {
                    for _ in 0..<7 {
                        send(.tab, shift: shift, to: rt)
                        let focus = try #require(rt.focusedKey)
                        #expect(focus != "other" && focus != "target")
                        visited.insert(focus)
                    }
                }
                #expect(visited.contains(ImageZoomKeys.close))
                if !frame {
                    #expect(visited.contains(ImageZoomKeys.zoomOut))
                    #expect(visited.contains(ImageZoomKeys.zoomLevel))
                    #expect(visited.contains(ImageZoomKeys.zoomIn))
                }
                send(.escape, to: rt)
                #expect(!rt.state.open && rt.focusedKey == "target")
                rt.update { app, _ in app.open = true }
                _ = rt.frame(at: rt.currentTime + 0.03)
                #expect(rt.focusedKey == ImageZoomKeys.close)
                send(.text(" "), to: rt)
                #expect(!rt.state.open && rt.focusedKey == "target")
                #expect(rt.state.closes == 2)
            }
        }
    }

    @Test func boundedPreviewDismissesWhenPressFallsOutsideItsHost() {
        for frame in [false, true] {
            let rt = preview(frame: frame, bounded: true)
            let point = Vec2(840, 520)
            rt.pointerDown(at: point, at: 0.1)
            rt.pointerUp(at: point, at: 0.11)
            _ = rt.frame(at: 0.12)
            #expect(!rt.state.open && rt.state.closes == 1)
        }
    }

    @Test func stageAndPreviewRespectThemeAndLocalOverrides() throws {
        var k = Kit.neutral(dark: false)
        k.metrics.imageZoom = ImageZoomMetrics(barRadius: 3, previewBarFill: k.c.success.bg,
            stageBackdropFill: k.c.layer03, stageBarFill: k.c.bgAccent, stageBarBorderWidth: 2,
            stageBarBorderColor: k.c.success.icon)
        let size = Vec2(840, 600)
        let stage = Stage(\App.stage, natural: size, image: el())
        let inherited = stage.build(StageZoom(), kit: k, size: size)
        #expect(inherited.background == k.c.layer03)
        let bar = try #require(inherited.children.last)
        #expect(bar.corners == .all(3) && bar.background == k.c.bgAccent)
        #expect(bar.borderWidth == 2 && bar.borderColor == k.c.success.icon)
        let local = stage.backdropFill(.white).barFill(.black).barBorder(.nan, .black)
            .build(StageZoom(), kit: k, size: size)
        #expect(local.background == .white)
        #expect(local.children.last?.background == .black)
        #expect(local.children.last?.borderWidth == 0)
        func controls(_ node: El<App>) -> El<App>? {
            if node.keyId == ImageZoomKeys.controls { return node }
            for child in node.children { if let hit = controls(child) { return hit } }
            return nil
        }
        let frame = PreviewFrame<App>(el())
        #expect(controls(frame.build(k))?.background == k.c.success.bg)
        #expect(controls(frame.barFill(.black).build(k))?.background == .black)
    }
}
