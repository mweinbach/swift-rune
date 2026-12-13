import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Reusable drop and payload handlers")
struct ErasedDropHandlersTests {
    private struct Board {
        var id = 43
        var events: [String] = []
        var received: Int?
    }

    @Test func sharedQueriesReadTheAppOrComponentAndWritesReachTheMatchingSlot() {
        let payload = DragPayloadHandler.new { (board: Board) in DragPayload(board.id) }
        let copy = payload
        let extra = DragPayloadHandler.fromErased { state in state.cast(Int.self).map { DragPayload($0) } }
        let fallback = DragPayloadHandler.any { DragPayload(18) }
        let available = AcceptsPayloadHandler.new { (expected: Int, payload) in
            payload.downcastRef(Int.self) == expected
        }
        let preview = DragPreviewHandler.new { (board: Board) in el().key("row").size(Float(board.id), 15) }
        let ref = StateRef(Board(), extra: 61)
        #expect(copy.ptrEq(payload))
        #expect(!extra.ptrEq(payload))
        #expect(payload.call(ref)?.downcastRef(Int.self) == 43)
        #expect(extra.call(ref)?.downcastRef(Int.self) == 61)
        #expect(extra.call(StateRef("none")) == nil)
        #expect(fallback.call(ref)?.downcastRef(Int.self) == 18)
        #expect(available.call(ref, DragPayload(61)))
        #expect(!available.call(ref, DragPayload("61")))
        #expect(preview.call(ref).keyId == "row")
        let action = PayloadDragEndHandler.fromErased { access, result, _ in
            _ = access.cast(Board.self) { $0.received = result == .dropped ? 8 : 0 }
            _ = access.cast(Int.self) { $0 += 1 }
            #expect(access.cast(String.self) { $0.count } == nil)
        }
        var board = Board()
        var count = 1
        var tx = Tx()
        StateAccess.two(&board, &count) { access in action.call(&access, .dropped, &tx) }
        #expect(board.received == 8)
        #expect(count == 2)
    }

    @Test func payloadLifecycleAndInertPreviewUseTheSameBuilderSlots() {
        let payload = DragPayloadHandler.new { (board: Board) in DragPayload(board.id) }
        let preview = DragPreviewHandler.fromErased { access in
            el().key("private").size(Float(access.downcast(Board.self).id), 16).bg(.black)
        }
        let start = PayloadDragStartHandler.new { (board: inout Board, _, _) in board.events.append("start") }
        let end = PayloadDragEndHandler.new { (board: inout Board, result, _) in
            board.events.append(result == .dropped ? "drop" : "rejected")
        }
        let accepted = AcceptsPayloadHandler.any { $0.is(Int.self) }
        let hover = PayloadHoverHandler.fromErased { access, event, _ in
            access.downcast(Board.self) {
                if event.entered() { $0.events.append("enter") }
                if event.left() { $0.events.append("leave") }
            }
        }
        let drop = PayloadDropHandler.new { (board: inout Board, item, _, _) in
            board.received = item.downcastRef(Int.self)
        }
        let rt = Runtime(state: Board(), viewport: Vec2(220, 120), pixelScale: 1) { _, _ in
            let source: El<Board> = el().key("item").size(70, 40)
                .onDragPayloadHandler(.any { nil }).draggableHandler(payload)
                .onPayloadDragStartHandler(start).onPayloadDragEndHandler(end)
                .dragPreviewHandler(preview)
            let target: El<Board> = el().key("folder").absolute(x: 90, y: 0).size(100, 80)
                .acceptsPayloadHandler(accepted).onPayloadHoverHandler(hover).onPayloadDropHandler(drop)
            return el().sizeFull().children([source, target])
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0.01)
        rt.pointerMove(to: Vec2(130, 35), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.appDragPreviewRect()?.suffix(2) == [43, 16])
        #expect(rt.find("private") == nil)
        rt.pointerUp(at: Vec2(130, 35), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.received == 43)
        #expect(rt.state.events == ["start", "enter", "leave", "drop"])
    }

    @Test func filePathAndHandleCallbacksComposeWithIndependentRejectedHandlers() {
        let file = URL(fileURLWithPath: "/tmp/report.txt")
        let good = DropFileHandlesHandler.new { (board: inout Board, files, _) in
            board.events.append("handles")
            #expect(files.count == 1)
        }
        let bad = DropFileHandlesHandler.fromErased { access, _, _ in
            access.downcast(Board.self) { $0.events.append("reject handles") }
        }
        let approved = AcceptsDragHandler.new { (board: Board, paths) in
            board.id == 43 && paths.first?.pathExtension == "txt"
        }
        let rejected = DropFilesHandler.new { (board: inout Board, _, _) in board.events.append("reject paths") }
        let element: El<Board> = el()
            .onDropFilesHandler(.new { (board: inout Board, _, _) in board.events.append("paths") })
            .onDropRejectedHandler(rejected).onDropFileHandlesHandler(good)
            .onDropRejectedFileHandlesHandler(bad).acceptsDragHandler(approved)
        var board = Board()
        var tx = Tx()
        #expect(element.handlers.drop?.acceptsDrag?(board, DropInfo(paths: [file])) == true)
        #expect(element.handlers.drop?.acceptsDrag?(board, DropInfo()) == false)
        element.handlers.drop?.onDropFiles?(&board, [file], &tx)
        element.handlers.drop?.onDropRejected?(&board, [file], &tx)
        #expect(board.events.sorted() == ["handles", "paths", "reject handles", "reject paths"])
    }
}
