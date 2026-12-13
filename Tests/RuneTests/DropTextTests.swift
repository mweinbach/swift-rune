import Foundation
import Testing
@testable import Rune

@Suite("External text and file drops")
struct DropTextTests {
    struct Model {
        var takesFiles = false
        var takesText = true
        var onlyPNG = false
        var claimsRejects = false
        var reject = false
        var ask = false
        var hoverOperation: DragOperation??
        var hoverDescription: DropDescription??
        var hover: [Bool] = []
        var within: [Bool] = []
        var rejectedHover: [Bool] = []
        var window: [Bool] = []
        var files: [URL] = []
        var rejected: [URL] = []
        var texts: [String] = []
        var moves: [Vec2] = []
        var withinMoves: [Vec2] = []
        var lastPoint: Vec2?
        var lastPaths: [URL] = []
        var lastOp: DragOperation?
        var lastID: FileDragId?
        var hoverID: FileDragId?
        var overOp: DragOperation?
    }

    private let point = Vec2(30, 15)
    private let path = URL(fileURLWithPath: "/tmp/note.txt")

    private func make(_ initial: Model = Model()) -> Runtime<Model> {
        let rt = Runtime(state: initial, viewport: Vec2(200, 100)) { m, _ -> El<Model> in
            var target: El<Model> = el().key("target").size(120, 40)
                .onDropHover { s, over, tx in
                    s.hover.append(over)
                    if over {
                        s.hoverID = tx.dragId()
                        s.lastPaths = tx.dragPaths()
                        s.lastPoint = tx.dropPoint?.local
                        s.overOp = tx.dropOperation()
                        if let override = s.hoverOperation { tx.setDropOperation(override) }
                        if let desc = s.hoverDescription { tx.setDropDescription(desc) }
                    }
                }
                .onDropMove { (s: inout Model, p: PointerEvent, _: inout Tx) in
                    s.moves.append(Vec2(p.x, p.y))
                }
            if m.takesFiles {
                target = target.onDropFiles { s, paths, tx in
                    s.lastOp = tx.dropOperation()
                    s.lastPoint = tx.dropPoint?.local
                    s.lastPaths = tx.dragPaths()
                    s.lastID = tx.dragId()
                    s.files += paths
                }
            }
            if m.takesText {
                target = target.onDropText { s, text, tx in
                    s.lastOp = tx.dropOperation()
                    s.lastPoint = tx.dropPoint?.local
                    s.lastPaths = tx.dragPaths()
                    s.lastID = tx.dragId()
                    s.texts.append(text)
                }
            }
            if m.onlyPNG { target = target.acceptsExtensions(["png"]) }
            if m.claimsRejects {
                target = target
                    .onDropRejected { s, paths, _ in s.rejected += paths }
                    .onDropRejectedHover { s, over, _ in s.rejectedHover.append(over) }
            }
            if m.reject {
                target = target.dropFeedback { _ in .none() }
            } else if m.ask {
                target = target.dropFeedback { _ in .ask().accepts([.copy, .move, .ask]) }
            }
            return el().key("root").size(200, 100)
                .onDropHoverWithin { s, over, _ in s.within.append(over) }
                .onDropMoveWithin { s, p, _ in s.withinMoves.append(Vec2(p.x, p.y)) }
                .child(target)
        }
        rt.onFileDrag = { s, over, _ in s.window.append(over) }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func projectionLossKeepsTheHostOperationUntilTheNextSession(held: Bool) throws {
        let rt = make(Model(ask: true))
        let ops: DragOperations = [.copy, .move, .ask]
        if held { rt.markNeedsCommit() }
        #expect(rt.dragText(at: point, allowed: ops, operation: .move, at: 0.01))
        #expect(rt.dragFilesTo(nil, at: 0.02))
        #expect(rt.dragFilesTo(point, mods: .none, allowed: ops, at: 0.03))
        if held { #expect(rt.fileStepsHeld) }
        _ = rt.frame(at: 0.04)
        let id = try #require(rt.fileDragId)
        #expect(rt.state.hover == [true, false, true])
        #expect(rt.state.overOp == .move)
        #expect(rt.fileDragSession.meta.selected == .move)
        #expect(rt.dragFilesTo(nil, mods: .none, allowed: ops, at: 0.05))
        _ = rt.frame(at: 0.06)
        #expect(rt.draggedFilesPoint == nil && rt.dropHovered == nil)
        #expect(rt.draggingText && rt.fileDragId == id)
        #expect(rt.dragFilesTo(point, at: 0.07))
        _ = rt.frame(at: 0.08)
        #expect(rt.fileDragId == id && rt.state.overOp == .move)
        rt.dragFilesLeave(at: 0.09)
        rt.dragText(at: point, allowed: ops, at: 0.1)
        _ = rt.frame(at: 0.11)
        #expect(rt.fileDragId != id)
        #expect(rt.fileDragSession.meta.selected == nil)
    }

    @Test func aDeferredMoveCannotStartOrResurrectASession() {
        let rt = make(Model())
        rt.markNeedsCommit()
        #expect(!rt.dragFilesTo(point, at: 0.01))
        #expect(!rt.dragFilesTo(nil, mods: .none, allowed: [.copy], at: 0.02))
        #expect(!rt.fileStepsHeld)
        #expect(rt.dragText(at: point, at: 0.03))
        rt.dragFilesLeave(at: 0.04)
        #expect(!rt.dragFilesTo(point, mods: .none, allowed: [.copy], at: 0.05))
        #expect(!rt.dragFilesTo(nil, at: 0.06))
        _ = rt.frame(at: 0.07)
        #expect(rt.fileDragId == nil && !rt.fileStepsHeld)
        #expect(rt.state.hover == [true, false])
    }

    @Test func hoverMoveWithinExitReenterAndDrop() throws {
        let rt = make(Model(takesFiles: true))
        #expect(rt.dragText(at: point, at: 0.01))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.hover == [true])
        #expect(rt.state.within == [true])
        #expect(rt.dropHovered == "target")
        #expect(rt.state.lastPaths.isEmpty)
        #expect(rt.state.lastPoint == point)
        #expect(rt.dropFeedback?.operation == .copy)
        let id = try #require(rt.state.hoverID)
        #expect(rt.draggingText && rt.draggingFiles())
        #expect(rt.dragFilesTo(Vec2(45, 20), at: 0.03))
        _ = rt.frame(at: 0.04)
        #expect(rt.state.moves.last == Vec2(45, 20))
        #expect(rt.state.withinMoves.last == Vec2(45, 20))
        #expect(rt.dragFilesTo(Vec2(160, 80), at: 0.05))
        _ = rt.frame(at: 0.06)
        #expect(rt.state.hover == [true, false])
        #expect(rt.state.within == [true, false])
        #expect(rt.dropFeedback?.operation == nil)
        #expect(rt.dragFilesTo(Vec2(50, 25), at: 0.07))
        _ = rt.frame(at: 0.08)
        #expect(rt.dropText("selected browser text", at: Vec2(50, 25), at: 0.09))
        _ = rt.frame(at: 0.10)
        #expect(rt.takeLastDropClaimed())
        #expect(!rt.takeLastDropClaimed())
        #expect(rt.state.hover == [true, false, true, false])
        #expect(rt.state.within == rt.state.hover)
        #expect(rt.state.texts == ["selected browser text"])
        #expect(rt.state.files.isEmpty && rt.state.window.isEmpty)
        #expect(rt.state.lastPoint == Vec2(50, 25))
        #expect(rt.state.lastOp == .copy)
        #expect(rt.state.lastID == id)
        #expect(rt.dropFeedback == nil)
    }

    @Test func dualDragPrefersTheFileRepresentation() {
        let both = make(Model(takesFiles: true))
        both.dragFilesAndText([path], at: point)
        #expect(both.state.lastPaths == [path])
        both.dropFilesAndText([path], text: "fallback", at: point)
        #expect(both.state.files == [path])
        #expect(both.state.texts.isEmpty)
        #expect(both.state.window == [true, false])
        #expect(both.state.lastID == both.state.hoverID)
        let text = make()
        text.dragFilesAndText([path], at: point)
        text.dropFilesAndText([path], text: "fallback", at: point)
        #expect(text.state.files.isEmpty)
        #expect(text.state.texts == ["fallback"])
        #expect(text.state.lastPaths.isEmpty)
        #expect(text.state.window == [true, false])
        let filtered = make(Model(takesFiles: true, onlyPNG: true))
        filtered.dropFilesAndText([path], text: "plain", at: point)
        #expect(filtered.state.texts == ["plain"])
        let rejected = make(Model(takesFiles: true, onlyPNG: true, claimsRejects: true))
        rejected.dragFilesAndText([path], at: point)
        rejected.dropFilesAndText([path], text: "ignored", at: point)
        #expect(rejected.state.rejectedHover == [true, false])
        #expect(rejected.state.rejected == [path])
        #expect(rejected.state.texts.isEmpty)
    }

    @Test func fileFilteringAndWindowHooksIgnorePureText() {
        let rt = make(Model(takesFiles: true, takesText: false, onlyPNG: true, claimsRejects: true))
        rt.dragText(at: point)
        _ = rt.frame(at: 0.01)
        #expect(rt.state.hover.isEmpty && rt.state.within.isEmpty && rt.state.rejectedHover.isEmpty)
        #expect(rt.dropFeedback?.operation == nil)
        #expect(!rt.dropText("ignored", at: point))
        #expect(!rt.takeLastDropClaimed())
        rt.update(at: 0.02) { s, _ in s.takesText = true }
        _ = rt.frame(at: 0.03)
        rt.dragText(at: point)
        rt.dropText("hello", at: point)
        #expect(rt.state.hover == [true, false])
        #expect(rt.state.window.isEmpty && rt.state.rejectedHover.isEmpty)
        #expect(rt.state.texts == ["hello"])
        #expect(rt.takeLastDropClaimed())
    }

    @Test func innerTextWinsButOuterFilesHavePriorityAndNilPositionUsesRoot() {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 200)) { _, _ -> El<Model> in
            el().key("outer").size(200, 200)
                .onDropFiles { s, files, _ in s.files += files }
                .onDropText { s, text, _ in s.texts.append("outer " + text) }
                .child(el().key("inner").size(80, 80).absolute(x: 8, y: 6)
                    .onDropText { s, text, tx in
                        s.lastPoint = tx.dropPoint?.local
                        s.texts.append("inner " + text)
                    })
        }
        _ = rt.frame(at: 0)
        #expect(rt.hasDropTargets())
        rt.dragText(at: point)
        #expect(rt.dropHovered == "inner")
        rt.dropText("one", at: point)
        #expect(rt.state.lastPoint == Vec2(22, 9))
        rt.dropText("two", at: Vec2(150, 150))
        rt.dropText("three", at: nil)
        rt.dragFilesAndText([path], at: point)
        #expect(rt.dropHovered == "outer")
        rt.dropFilesAndText([path], text: "unused", at: point)
        #expect(rt.state.files == [path])
        #expect(rt.state.texts == ["inner one", "outer two", "outer three"])
    }

    @Test func feedbackAndDeferredAskCompletionAreBoundToTargetAndDrag() throws {
        let rt = make(Model(reject: true))
        rt.dragText(at: point)
        #expect(rt.dropFeedback?.operation == nil)
        rt.dropText("blocked", at: point)
        #expect(!rt.takeLastDropClaimed() && rt.state.texts.isEmpty)
        rt.update(at: 0.01) { s, _ in s.reject = false; s.ask = true }
        _ = rt.frame(at: 0.02)
        let ops: DragOperations = [.copy, .move, .ask]
        rt.dragText(at: point, allowed: ops, operation: .move)
        #expect(rt.dropFeedback?.acceptedOperations == ops)
        #expect(rt.state.overOp == .move)
        rt.dropText("ask", at: point, allowed: ops, operation: .ask)
        let id = try #require(rt.state.lastID)
        #expect(rt.state.lastOp == .ask && rt.hasPendingDropFinish())
        rt.update(at: 0.03) { _, tx in
            tx.finishDrop(id, operation: .move)
            tx.finishDrop(id, operation: .copy)
        }
        let finishes = rt.takeDropFinishes()
        #expect(finishes.count == 1 && finishes.first?.0 == id && finishes.first?.1 == .move)
        #expect(!rt.hasPendingDropFinish())
        _ = rt.frame(at: 0.04)
        rt.dropText("defer", at: point, allowed: ops, operation: .ask)
        let old = try #require(rt.state.lastID)
        rt.dropText("outside", at: Vec2(180, 90), allowed: ops, operation: .ask)
        let cancelled = rt.takeDropFinishes()
        #expect(cancelled.map(\.0).first == old)
        #expect(cancelled.count == 2 && cancelled.allSatisfy { $0.1 == nil })
        rt.update(at: 0.05) { s, _ in
            s.ask = false
            s.hoverOperation = .some(.move)
            s.hoverDescription = .some(.moveTo("Desktop"))
        }
        _ = rt.frame(at: 0.06)
        rt.dragText(at: point, allowed: ops)
        #expect(rt.dropFeedback?.operation == .move)
        #expect(rt.dropFeedback?.description == .moveTo("Desktop"))
        rt.dropText("moved", at: point, allowed: ops)
        #expect(rt.state.lastOp == .move)
        rt.dragText(at: point, allowed: ops)
        rt.dropText("committed", at: point, allowed: ops, operation: .copy)
        #expect(rt.state.lastOp == .copy)
    }

    @Test func textOnlyTargetsAndHeldMixedStepsUseTheNewTree() {
        let rt = Runtime(state: Model(takesText: false), viewport: Vec2(100, 80)) { m, _ -> El<Model> in
            let root: El<Model> = el().size(100, 80)
            guard m.takesText else { return root }
            return root.onDropText { s, text, _ in s.texts.append(text) }
                .onDropHover { s, over, _ in s.hover.append(over) }
        }
        _ = rt.frame(at: 0)
        #expect(!rt.hasDropTargets())
        rt.update(at: 0.01) { s, _ in s.takesText = true }
        rt.dragText(at: point, at: 0.02)
        rt.dragFilesLeave(at: 0.03)
        rt.dragFileHandles(at: point, at: 0.04)
        rt.dragText(at: point, at: 0.05)
        rt.dropText("delivered", at: point, at: 0.06)
        #expect(rt.fileStepsHeld && rt.state.texts.isEmpty)
        _ = rt.frame(at: 0.07)
        #expect(rt.hasDropTargets() && !rt.fileStepsHeld)
        #expect(rt.state.texts == ["delivered"])
        #expect(rt.state.hover == [true, false, true, false])
    }
}

@Suite("Native drag step dispatch")
struct NativeFileStepTests {
    private let path = URL(fileURLWithPath: "/tmp/note.txt")

    @Test func adjacentFilesAreBatchedOnlyWithinTheirOwnPhase() {
        let second = URL(fileURLWithPath: "/tmp/second.txt")
        var drop = FileDrop()
        drop.file(path, drop: false)
        drop.file(second, drop: false)
        drop.file(path, drop: true)
        drop.file(second, drop: true)
        drop.steps.append(.leave)
        #expect(drop.steps == [.enter([path, second], at: nil), .drop([path, second], at: nil), .leave])
    }

    @Test func dispatchRestoresInputTimeAndConvertsZoomForAllPayloads() {
        struct State {
            var seen: [String] = []
            var times: [Double?] = []
            var hits: [Vec2] = []
        }
        let rt = Runtime(state: State(), viewport: Vec2(200, 200)) { _, cx -> El<State> in
            cx.zoom(2)
            return el().size(100, 100)
                .onDropHover { s, over, tx in
                    s.seen.append(over ? "enter" : "exit")
                    s.times.append(tx.inputTime())
                }
                .onDropMove { s, _, tx in
                    s.seen.append("move")
                    s.times.append(tx.inputTime())
                    if let pt = tx.dropPoint { s.hits.append(pt.local) }
                }
                .onDropFiles { s, files, tx in
                    s.seen += files.map(\.lastPathComponent)
                    s.times.append(tx.inputTime())
                }
                .onDropText { s, text, tx in
                    s.seen.append(text)
                    s.times.append(tx.inputTime())
                }
        }
        _ = rt.frame(at: 0)
        var drop = FileDrop()
        let before = InputTime.arrival()
        let sentText = drop.dispatchSteps(rt, [
            .enterText(at: Vec2(20, 20)), .move(Vec2(40, 60)),
            .dropText("via step", at: Vec2(40, 60), meta: FileDragMeta(selected: .copy))
        ], at: 0.01)
        #expect(sentText)
        #expect(InputTime.arrival() == before)
        #expect(rt.state.seen == ["enter", "move", "exit", "via step"])
        #expect(rt.state.hits == [Vec2(20, 30)])
        _ = rt.frame(at: 0.02)
        let sentBoth = drop.dispatchSteps(rt, [
            .enterFilesAndText([path], at: Vec2(80, 60)),
            .dropFilesAndText([path], text: "ignored", at: Vec2(80, 60))
        ], at: 0.03)
        #expect(sentBoth)
        #expect(rt.state.seen.suffix(4) == ["enter", "move", "exit", "note.txt"])
        #expect(rt.state.hits.last == Vec2(40, 30))
        #expect(rt.state.times.count == 8 && rt.state.times.allSatisfy { $0 != nil })
        let sentEmpty = drop.dispatchSteps(rt, [], at: 0.04)
        #expect(!sentEmpty)
    }
}

#if os(Linux)
import CRuneDesktopServices

extension DropTextTests {
    @Test func gtkAskSurvivesLeaveAndFinishesExactlyOnceForItsOffer() throws {
        let rt = make(Model(ask: true))
        var host = LinuxOverlayDrop.PendingAsk()
        var event = RuneOverlayDropEvent()
        event.text = 1
        event.x = 30
        event.y = 15
        event.allowed = UInt32(DragOperations([.copy, .move, .ask]).rawValue)
        event.selected = UInt32(DragOperation.ask.rawValue)
        func offer(_ at: Double) {
            event.phase = Int32(RuneGtkDropEnter)
            #expect(host.route(event, runtime: rt, now: at) == .ask)
            event.phase = Int32(RuneGtkDropCommit)
            let answer = Array("choice".utf8).withUnsafeBufferPointer { bytes in
                event.bytes = bytes.baseAddress
                event.count = bytes.count
                return host.route(event, runtime: rt, now: at + 0.01)
            }
            #expect(answer == .ask)
            event.bytes = nil
            event.count = 0
            event.phase = Int32(RuneGtkDropLeave)
            _ = host.route(event, runtime: rt, now: at + 0.02)
        }
        offer(0.1)
        let id = try #require(host.waiting)
        #expect(rt.state.lastID == id)
        #expect(host.take(runtime: rt, cancel: false) == nil)
        rt.update(at: 0.13) { _, tx in tx.finishDrop(id, operation: .move) }
        #expect(host.take(runtime: rt, cancel: false) == UInt32(DragOperation.move.rawValue))
        #expect(host.take(runtime: rt, cancel: false) == nil)
        _ = rt.frame(at: 0.14)
        offer(0.2)
        #expect(host.waiting != nil && host.waiting != id)
        rt.update(at: 0.23) { _, tx in tx.finishDrop(id, operation: .copy) }
        #expect(host.take(runtime: rt, cancel: false) == nil)
        #expect(host.take(runtime: rt, cancel: true) == 0)
        #expect(host.waiting == nil && !rt.hasPendingDropFinish())
    }

    @Test func gtkMixedOfferDefersTextUntilDropAndPrefersAcceptedFiles() {
        for files in [false, true] {
            let rt = make(Model(takesFiles: files))
            var event = RuneOverlayDropEvent()
            event.x = 30
            event.y = 15
            event.has_alternate_text = 1
            event.allowed = UInt32(DragOperation.copy.rawValue)
            Array("file:///tmp/note.txt\r\n".utf8).withUnsafeBufferPointer { bytes in
                event.bytes = bytes.baseAddress
                event.count = bytes.count
                event.phase = Int32(RuneGtkDropEnter)
                #expect(LinuxOverlayDrop.route(event, runtime: rt, now: 0.1) == .copy)
                #expect(rt.state.files.isEmpty && rt.state.texts.isEmpty)
                Array("fallback".utf8).withUnsafeBufferPointer { text in
                    event.alternate_text = text.baseAddress
                    event.alternate_count = text.count
                    event.phase = Int32(RuneGtkDropCommit)
                    #expect(LinuxOverlayDrop.route(event, runtime: rt, now: 0.2) == .copy)
                }
            }
            #expect(rt.state.texts == (files ? [] : ["fallback"]))
            #expect(rt.state.files == (files ? [path] : []))
        }
    }

    @Test func gtkOverlayTransfersRespectCoordinatesAndDeferredText() {
        let rt = make(Model(takesFiles: true))
        rt.setPointerMap { _, point in point.x < 0 ? nil : Vec2(point.x / 2, point.y / 2) }
        var time = 0.02
        func send(_ phase: Int, text: Bool = false, _ payload: String? = nil, x: Int32 = 60) -> DragOperation? {
            defer { time += 0.01 }
            var event = RuneOverlayDropEvent()
            event.x = x
            event.y = 30
            event.phase = Int32(phase)
            event.allowed = UInt32(DragOperation.copy.rawValue)
            event.selected = UInt32(DragOperation.copy.rawValue)
            event.text = text ? 1 : 0
            guard let payload else { return LinuxOverlayDrop.route(event, runtime: rt, now: time) }
            return Array(payload.utf8).withUnsafeBufferPointer { bytes in
                event.bytes = bytes.baseAddress
                event.count = bytes.count
                return LinuxOverlayDrop.route(event, runtime: rt, now: time)
            }
        }
        #expect(send(RuneGtkDropEnter, text: true) == .copy)
        #expect(rt.state.texts.isEmpty)
        #expect(rt.state.lastPoint == point)
        #expect(send(RuneGtkDropMove, text: true, x: 80) == .copy)
        #expect(rt.state.moves.last == Vec2(40, 15))
        #expect(send(RuneGtkDropCommit, text: true, "plain π") == .copy)
        #expect(rt.state.texts == ["plain π"])
        #expect(rt.state.files.isEmpty)
        _ = rt.frame(at: time)
        let list = "# desktop\r\nfile:///tmp/Overlay%20file\r\n"
        #expect(send(RuneGtkDropEnter, list) == .copy)
        #expect(send(RuneGtkDropCommit, list) == .copy)
        #expect(rt.state.files == [URL(fileURLWithPath: "/tmp/Overlay file")])
        #expect(rt.state.lastPoint == point)
        #expect(rt.state.lastOp == .copy)
        _ = rt.frame(at: time)
        #expect(send(RuneGtkDropEnter, list) == .copy)
        #expect(send(RuneGtkDropMove, x: -1) == nil)
        #expect(rt.state.hover.last == false)
        #expect(send(RuneGtkDropCommit, text: true) == nil)
        #expect(rt.state.texts == ["plain π"])
    }
}
#endif
