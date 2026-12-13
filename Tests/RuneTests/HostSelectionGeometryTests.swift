import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Virtual selection addresses, hit geometry and scroll ownership")
struct HostSelectionGeometryTests {
    final class Work: @unchecked Sendable {
        var built: [Int] = []
    }

    struct Model {
        var composer = TextEdit("draft reply")
        var rows = (0..<120).map { "Message line \($0) content" }
        var ids = Array(0..<120)
        var zoom: Float = 1
        var nested = false
        var disabled = false
        var select = true
        var work = Work()
    }

    private func make(_ model: Model = .init()) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(360, 260), pixelScale: 1) { s, cx in
            cx.zoom(s.zoom)
            let transcript: El<Model> = col().key("transcript").wFull().growth(.default)
                .selectionGroup().selectionEnabled(!s.disabled).virtualOverscan(0, 0)
                .virtualRows(s.ids.count, 36, key: { state, i in "msg-\(state.ids[i])" }, build: { state, i in
                    state.work.built.append(i)
                    let label: El<Model> = text(state.rows[i]).font(TextStyle(size: 14, lineHeight: 18, wrap: .wrap))
                        .wFull().h(36).selectable(state.select)
                    if state.nested {
                        return col().wFull().h(36).child(label.key("body"))
                    }
                    return label
                })
            let field: El<Model> = textInput(key: "composer", \.composer).wFull().h(40)
            return col().key("root").sizeFull()
                .child(text("heading").key("heading").wFull().h(20))
                .child(col().key("scroll").wFull().h(120).scrollY().child(transcript))
                .child(field)
        }
        for _ in 0..<5 { _ = rt.frame(at: 0) }
        model.work.built.removeAll()
        return rt
    }

    private func ep(_ list: String, _ row: Int, _ byte: Int, child: String = "") -> VirtualSelectionEndpoint {
        .init(list, "msg-\(row)", child, byte)
    }

    @Test func placingPaintingAndHidingPreserveTheComposer() throws {
        let rt = make()
        rt.update { m, tx in
            m.composer.setSelection(anchor: 0, focus: 5)
            tx.focus("composer")
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "transcript")?.path)
        let a = ep(path, 1, 8), b = ep(path, 50, 12)
        rt.state.work.built.removeAll()
        #expect(rt.setVirtualSelection(a, b))
        #expect(rt.state.work.built.isEmpty)
        _ = rt.frame(at: 0.01)
        #expect(!rt.state.work.built.contains(50))
        #expect(rt.focusedKey == "composer")
        #expect(rt.state.composer.anchor == 0 && rt.state.composer.cursor == 5)
        let start = try #require(rt.virtualSelectionEndpointGeometry(a).ready())
        #expect(start.visible && start.direction == .ltr)
        #expect(start.caretRect.z > 0 && start.caretRect.w > 0)
        #expect(start.lineRect.z > 0 && start.lineRect.w > 0)
        #expect(rt.virtualSelectionEndpointGeometry(b).isUnmounted)
        let geometry = rt.virtualSelectionRangeGeometry(b, a)
        #expect(geometry.backward)
        #expect(geometry.startState == .mounted && geometry.endState == .unmounted)
        #expect(geometry.rects.contains { $0.containsStart })
        #expect(!geometry.rects.contains { $0.containsEnd })
        #expect(geometry.rects.allSatisfy { $0.rect.y >= 20 && $0.rect.y + $0.rect.w <= 140.01 })
        #expect(!rt.paintedSelectionRanges().isEmpty)
        #expect(rt.setVirtualSelectionUIHidden("transcript", hidden: true))
        #expect(rt.virtualSelectionUIHidden(path))
        #expect(rt.paintedSelectionRanges().isEmpty)
        #expect(!rt.computeActiveSelectionRangesByPath().isEmpty)
        #expect(rt.touchSelectionSnapshot()?.kind == .fieldRange)
        #expect(rt.setVirtualSelectionUIHidden(path, hidden: false))
        #expect(!rt.setVirtualSelectionUIHidden("heading", hidden: true))
        #expect(rt.clearVirtualSelection())
        #expect(rt.focusedKey == "composer")
        #expect(!rt.state.work.built.contains(50))
    }

    @Test func nestedHitClippingZoomAndSoftWrapSide() throws {
        var model = Model()
        model.nested = true
        model.zoom = 1.5
        model.rows[0] = String(repeating: "wrap ", count: 10)
        let rt = make(model)
        let path = try #require(rt.element(byKey: "transcript")?.path)
        let start = ep(path, 0, 1, child: "body")
        let g = try #require(rt.virtualSelectionEndpointGeometry(start).ready())
        #expect(g.visible && g.caretRect.y >= 29)
        let hit = try #require(rt.virtualSelectionHitTest("transcript", windowX: g.caretRect.x, windowY: g.caretRect.y + g.caretRect.w * 0.5))
        #expect(hit.endpoint == start)
        #expect(rt.virtualSelectionHitTest("transcript", windowX: .nan, windowY: 30) == nil)
        #expect(rt.virtualSelectionHitTest("transcript", windowX: 10, windowY: 12) == nil)
        #expect(rt.virtualSelectionHitTest(path, windowX: 10, windowY: 226) == nil)
        #expect(rt.virtualSelectionEndpointGeometry(ep(path, 0, 3)).isMissing)
        let i = try #require(rt.resolveHostEndpoint(start)?.mounted)
        let flow = try #require(rt.browseFlow(i).shaped)
        #expect(flow.lineCount >= 2)
        let boundary = flow.lineUTF8Range(at: 0).upperBound
        let at = start.withByteOffset(boundary)
        let up = try #require(rt.virtualSelectionEndpointGeometry(at, affinity: .upstream).ready())
        let down = try #require(rt.virtualSelectionEndpointGeometry(at, affinity: .downstream).ready())
        #expect(down.caretRect.y > up.caretRect.y)
        #expect(rt.setVirtualSelection(at, at))
        #expect(rt.virtualSelectionRangeGeometry(at, at).rects.isEmpty)
        #expect(rt.beginSelectionCopy() == nil)
        #expect(rt.virtualSelectionText(at, at) == "")
    }

    @Test func staleKeysOffsetClampAndMiddleRows() throws {
        var m = Model()
        m.rows[0] = "éclair"
        let rt = make(m)
        let list = try #require(rt.element(byKey: "transcript")?.path)
        let a = ep(list, 0, 1), b = ep(list, 50, 200)
        #expect(rt.setVirtualSelection(b, a))
        #expect(rt.virtualSelection()?.focus.byteOffset == 0)
        let before = rt.virtualSelectionRevision()
        rt.update { _, tx in tx.scrollToY("scroll", 900) }
        for _ in 0..<4 { _ = rt.frame(at: 0.1) }
        let middle = rt.virtualSelectionRangeGeometry(b, a)
        #expect(middle.startState == .unmounted && middle.endState == .unmounted)
        #expect(!middle.rects.isEmpty && middle.rects.allSatisfy { !$0.containsStart && !$0.containsEnd })
        rt.update { _, tx in tx.scrollToY("scroll", 1800) }
        for _ in 0..<4 { _ = rt.frame(at: 0.2) }
        #expect(rt.virtualSelection()?.anchor.byteOffset == m.rows[50].utf8.count)
        #expect(rt.virtualSelectionRevision() > before)
        rt.update { state, _ in state.ids[0] = 999 }
        _ = rt.frame(at: 0.3)
        #expect(rt.virtualSelection() == nil)
        #expect(rt.compareVirtualEndpoints(a, b).isMissing)
        #expect(rt.virtualSelectionRangeGeometry(a, b).hasMissing)
        #expect(!rt.setVirtualSelection(a, b))
        #expect(rt.setVirtualSelection(ep(list, 999, 0), b))
        rt.update { state, _ in state.disabled = true }
        _ = rt.frame(at: 0.4)
        #expect(rt.virtualSelection() == nil)
    }

    @Test func rtlAndHostEdgeOwnership() throws {
        var model = Model()
        model.rows[0] = "مرحبا بالعالم"
        let rt = make(model)
        let list = try #require(rt.element(byKey: "transcript")?.path)
        let anchor = ep(list, 0, 2), focus = ep(list, 2, 4)
        let geo = try #require(rt.virtualSelectionEndpointGeometry(anchor).ready())
        #expect(geo.direction == .rtl)
        #expect(rt.setVirtualSelection(anchor, ep(list, 1, 6)))
        let status = rt.virtualSelectionEdgeScrollUpdate("transcript", windowX: 70, windowY: 138)
        #expect(status.active)
        #expect(rt.setVirtualSelection(anchor, focus))
        let selection = rt.virtualSelection()
        for frame in 1...24 { _ = rt.frame(at: Double(frame) / 60) }
        let next = rt.virtualSelectionEdgeScrollStatus()
        #expect(next.revision > status.revision)
        #expect(next.delta.y > 0 && next.delta.x == 0)
        #expect(rt.virtualSelection() == selection)
        let consumed = rt.virtualSelectionEdgeScrollUpdate(list, windowX: 70, windowY: 138)
        #expect(consumed.delta.y > 0)
        #expect(rt.virtualSelectionEdgeScrollStatus().delta == .zero)
        rt.virtualSelectionEdgeScrollStop()
        #expect(!rt.virtualSelectionEdgeScrollStatus().active)
        let stopped = rt.virtualSelectionEdgeScrollStatus().revision
        for frame in 25...30 { _ = rt.frame(at: Double(frame) / 60) }
        #expect(rt.virtualSelectionEdgeScrollStatus().revision == stopped)
        #expect(!rt.virtualSelectionEdgeScrollUpdate(list, windowX: 70, windowY: .infinity).active)
        #expect(!rt.virtualSelectionEdgeScrollUpdate("bogus", windowX: 70, windowY: 138).active)
    }
}
