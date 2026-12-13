import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Native drag handoff from a typed payload")
struct AppDragHandoffTests {
    private final class Calls {
        var providers = 0
    }

    private struct Doc {
        var calls = Calls()
        var payload = true
        var export = true
        var mounted = true
        var explicit = false
        var cancel = false
        var os: [DragOutcome] = []
        var ends: [PayloadDragOutcome] = []
        var log: [String] = []
        var drops: [Int] = []
        var clicks = 0
    }

    private func window(_ state: Doc = Doc(), native: Bool = true) -> Runtime<Doc> {
        let rt = Runtime(state: state, viewport: Vec2(200, 200), pixelScale: 1) { value, _ in
            var tree: El<Doc> = el().sizeFull()
            if value.mounted {
                let row: El<Doc> = el().key("doc").absolute(x: 10, y: 10).size(80, 40).bg(.white)
                    .onClick { (doc: inout Doc) in doc.clicks += 1 }
                    .onDragPayload { $0.payload ? DragPayload(7) : nil }
                    .onPayloadDragStart { doc, _, _ in doc.log.append("app start") }
                    .onPayloadDragEnd { doc, outcome, _ in
                        doc.ends.append(outcome)
                        doc.log.append("app end")
                    }
                    .dragOut { doc in
                        doc.calls.providers += 1
                        guard doc.export else { return nil }
                        return DragItem().promiseBytes("document.txt") { Data([7]) }
                    }
                    .onDragStart { doc, _ in doc.log.append("os start") }
                    .onDragOutEnd { doc, result, _ in
                        doc.os.append(result)
                        doc.log.append("os end")
                    }
                tree = tree.child(row)
            }
            let folder: El<Doc> = el().key("folder").absolute(x: 100, y: 10).size(80, 50)
                .onPayloadHover { doc, event, tx in
                    if event.entered() { doc.log.append("enter") }
                    if event.left() { doc.log.append("leave") }
                    if event.entered() && doc.explicit {
                        tx.handoffDragOut(DragItem().text("explicit"))
                        if doc.cancel { tx.cancelPointer() }
                    }
                }
                .onPayloadDropAs(Int.self) { doc, value, _, _ in doc.drops.append(value) }
            return tree.child(folder)
        }
        rt.setOsDrag(native)
        _ = rt.frame(at: 0)
        return rt
    }

    private func start(_ rt: Runtime<Doc>, to target: Vec2 = Vec2(120, 30)) {
        rt.pointerDown(at: Vec2(25, 25), at: 0.01)
        rt.pointerMove(to: target, at: 0.02)
        _ = rt.frame(at: 0.03)
    }

    @Test func localDropNeverEvaluatesTheExternalProvider() {
        let rt = window()
        start(rt)
        #expect(rt.activeAppDrag()?.canDragOut() == true)
        #expect(rt.appDragHovered() == "folder")
        rt.pointerUp(at: Vec2(120, 30), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.takeDragOutStart() == nil)
        #expect(rt.state.calls.providers == 0)
        #expect(rt.state.drops == [7])
        #expect(rt.state.ends == [.dropped])
        #expect(rt.state.log == ["app start", "enter", "leave", "app end"])
    }

    @Test(arguments: [false, true])
    func startsOnceAndKeepsTheSnapshotCropAndGrabAfterSourceRemoval(unmount: Bool) throws {
        let rt = window()
        start(rt)
        #expect(rt.appDragPreviewRect() != nil)
        if unmount {
            rt.update(at: 0.04) { doc, _ in doc.mounted = false }
            _ = rt.frame(at: 0.05)
            #expect(rt.find("doc") == nil)
        }
        rt.pointerMove(to: Vec2(240, 50), at: 0.06)
        #expect(!rt.isAppDragging())
        #expect(!rt.pointerCaptured)
        let request = try #require(rt.takeDragOutStart())
        #expect(rt.takeDragOutStart() == nil)
        #expect(request.item.promises.count == 1)
        #expect(request.press == Vec2(240, 50))
        #expect(request.rect == .fromXYWH(10, 10, 80, 40))
        #expect(request.bounds == .fromXYWH(225, 35, 80, 40))
        _ = rt.frame(at: 0.07)
        #expect(rt.appDragPreviewRect() == nil)
        #expect(rt.state.ends == [.handedOff])
        #expect(rt.state.ends.first?.handedOff() == true)
        #expect(rt.state.log == ["app start", "enter", "leave", "app end", "os start"])
        rt.queueDragEnd(.copied)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.os == [.copied])
        #expect(rt.state.log.last == "os end")
    }

    @Test(arguments: [false, true])
    func decliningPayloadOffersTheExternalProvider(afterFrame: Bool) throws {
        let rt = window(Doc(payload: false))
        rt.takesDragOutAfterFrame = afterFrame
        rt.pointerDown(at: Vec2(25, 25), at: 0.01)
        rt.pointerMove(to: Vec2(50, 25), at: 0.02)
        #expect(!rt.isAppDragging())
        // Rust takes the request in the move event. Swift desktop hosts
        // explicitly opt in to taking it after the first frame.
        if afterFrame { _ = rt.frame(at: 0.03) }
        #expect(rt.state.log.isEmpty)
        let request = try #require(afterFrame ? rt.takeDragOutStart() : rt.takeDragOut())
        #expect(request.item.promises.count == 1)
        #expect(rt.state.calls.providers == 1)
        #expect(rt.takeDragOut() == nil)
        if !afterFrame {
            #expect(rt.state.log.isEmpty)
            _ = rt.frame(at: 0.03)
        }
        #expect(rt.state.ends.isEmpty)
        #expect(rt.state.log == ["os start"])
        rt.dragEndSink().push(path: request.path, .moved)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.os == [.moved])
        #expect(rt.state.log == ["os start", "os end"])
    }

    @Test func decliningBothOffersPreservesTheOrdinaryPress() {
        let inert = window(Doc(payload: false, export: false))
        inert.pointerDown(at: Vec2(25, 25), at: 0.01)
        inert.pointerMove(to: Vec2(50, 25), at: 0.02)
        #expect(inert.takeDragOutStart() == nil)
        #expect(inert.pointerCaptured)
        inert.pointerUp(at: Vec2(30, 25), at: 0.05)
        _ = inert.frame(at: 0.06)
        #expect(inert.state.clicks == 1)
        #expect(inert.state.log.isEmpty)
    }

    @Test func aDeclineIsRetriedOnlyAfterReentry() {
        let rt = window(Doc(export: false))
        start(rt, to: Vec2(50, 25))
        rt.pointerMove(to: Vec2(230, 25), at: 0.04)
        rt.pointerMove(to: Vec2(250, 25), at: 0.05)
        #expect(rt.isAppDragging())
        #expect(rt.state.calls.providers == 1)
        #expect(rt.takeDragOutStart() == nil)
        rt.pointerMove(to: Vec2(60, 25), at: 0.06)
        rt.update(at: 0.07) { doc, _ in doc.export = true }
        rt.pointerMove(to: Vec2(260, 30), at: 0.08)
        #expect(rt.state.calls.providers == 2)
        #expect(!rt.isAppDragging())
        #expect(rt.takeDragOutStart() != nil)
        rt.finishDragOut(.notAccepted, at: 0.09)
        #expect(rt.state.os == [.notAccepted])
        #expect(rt.state.ends == [.handedOff])
    }

    @Test(arguments: [false, true])
    func releaseOutsideReportsPhysicalDesktopCoordinatesWhenKnown(native: Bool) {
        let rt = window(Doc(export: false), native: native)
        if native { rt.setWindowPixels((100, -100)) }
        start(rt)
        #expect(rt.activeAppDrag()?.canDragOut() == native)
        rt.pointerMove(to: Vec2(260, 40), at: 0.04)
        rt.pointerUp(at: Vec2(260, 40), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.calls.providers == (native ? 1 : 0))
        let point: (Int32, Int32)? = native ? (360, -60) : nil
        #expect(rt.state.ends == [.releasedOutside(screen: point)])
        #expect(rt.state.ends.first?.screenPoint()?.0 == point?.0)
        #expect(rt.state.ends.first?.screenPoint()?.1 == point?.1)
    }

    @Test(arguments: [false, true])
    func explicitHoverHandoffHonorsCancellation(cancel: Bool) {
        let rt = window(Doc(explicit: true, cancel: cancel))
        start(rt)
        #expect(!rt.isAppDragging())
        #expect(rt.appDragPreviewRect() == nil)
        #expect(rt.state.calls.providers == 0)
        if cancel {
            #expect(rt.takeDragOutStart() == nil)
            #expect(rt.state.ends == [.cancelled])
        } else {
            #expect(rt.takeDragOutStart()?.item.text == "explicit")
            rt.queueDragEnd(.copied)
            _ = rt.frame(at: 0.04)
            #expect(rt.state.ends == [.handedOff])
            #expect(rt.state.log == ["app start", "enter", "leave", "app end", "os start", "os end"])
        }
    }

    @Test func updateHandoffRequiresALiveSourceAndNonemptyItem() {
        let rt = window()
        rt.update(at: 0.001) { _, tx in tx.handoffDragOut(DragItem().text("idle")) }
        #expect(rt.takeDragOutStart() == nil)
        start(rt)
        rt.update(at: 0.04) { _, tx in tx.handoffDragOut(DragItem()) }
        #expect(rt.isAppDragging())
        rt.update(at: 0.05) { _, tx in tx.handoffDragOut(DragItem().text("update")) }
        #expect(!rt.isAppDragging())
        #expect(rt.takeDragOutStart()?.item.text == "update")
        _ = rt.frame(at: 0.06)
        #expect(rt.state.ends == [.handedOff])
    }
}
