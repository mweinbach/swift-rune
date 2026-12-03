import Foundation
import XCTest
@testable import Rune

// Upstream: crates/rune/src/runtime/input/app_drag_tests.rs (08fd995bc, a3a375c81).

private struct CardId: Equatable, Sendable {
    var v: UInt32
    init(_ v: UInt32) { self.v = v }
}

private struct FolderId: Equatable, Sendable {
    var v: UInt32
    init(_ v: UInt32) { self.v = v }
}

private struct BoardHover: Equatable {
    var target: String
    var phase: PayloadHoverPhase
    var point: Vec2?
    var card: UInt32?
}

private struct BoardDrop: Equatable {
    var target: String
    var card: UInt32
    var point: Vec2
}

private struct Board {
    var clicks: UInt32 = 0
    var starts: [UInt32] = []
    var ends: [PayloadDragOutcome] = []
    var hovers: [BoardHover] = []
    var drops: [BoardDrop] = []
    var allowInner = false
    var offerPayload = false
    var dragFolder = false
    var hideSource = false
    var hideTarget = false
    var modalOpen = false
}

private func point(_ pt: PointerEvent?) -> Vec2? {
    pt.map { Vec2($0.x, $0.y) }
}

private func boardView(_ s: Board, _ cx: inout Cx<Board>) -> El<Board> {
    var root: El<Board> = col().wFull().hFull()
    if !s.hideSource {
        let src: El<Board> = el()
            .key("source")
            .absolute(x: 10, y: 10)
            .size(80, 40)
            .onClick { (s: inout Board) in s.clicks += 1 }
            .onDragPayload { s in
                guard s.offerPayload else { return nil }
                return s.dragFolder ? .tagged("app/folder", FolderId(9)) : .tagged("app/card", CardId(7))
            }
            .dragPreviewLabel("Card #7")
            .dragGhostOffset(6, 12)
            .dragThreshold(5)
            .onPayloadDragStart { s, p, _ in
                s.starts.append(p.downcastRef(CardId.self)?.v ?? p.downcastRef(FolderId.self)?.v ?? 0)
            }
            .onPayloadDragEnd { s, outcome, _ in s.ends.append(outcome) }
        root = root.child(src)
    }
    if !s.hideTarget {
        let inner: El<Board> = el()
            .key("inner")
            .size(100, 100)
            .acceptsPayload { s, p in s.allowInner && p.is(CardId.self) }
            .onPayloadHover { s, h, _ in
                s.hovers.append(BoardHover(target: "inner", phase: h.phase(), point: point(h.point()), card: h.downcastRef(CardId.self)?.v))
            }
            .onPayloadDropAs(CardId.self) { s, card, pt, _ in
                s.drops.append(BoardDrop(target: "inner", card: card.v, point: Vec2(pt.x, pt.y)))
            }
        let outer: El<Board> = el()
            .key("outer")
            .absolute(x: 150, y: 50)
            .size(200, 200)
            .acceptsPayload { _, p in p.is(CardId.self) }
            .onPayloadHover { s, h, _ in
                s.hovers.append(BoardHover(target: "outer", phase: h.phase(), point: point(h.point()), card: h.downcastRef(CardId.self)?.v))
            }
            .onPayloadDrop { s, p, pt, _ in
                if let card = p.downcastRef(CardId.self) {
                    s.drops.append(BoardDrop(target: "outer", card: card.v, point: Vec2(pt.x, pt.y)))
                }
            }
            .child(inner)
        root = root.child(outer)
    }
    if s.modalOpen {
        let modal: El<Board> = el()
            .key("modal")
            .absolute(x: 100, y: 100)
            .size(120, 120)
            .modal(clickOutside: false) { s in s.modalOpen = false }
            .onPayloadDropAs(CardId.self) { s, card, pt, _ in
                s.drops.append(BoardDrop(target: "modal", card: card.v, point: Vec2(pt.x, pt.y)))
            }
        root = root.child(modal)
    }
    return root
}

private func boardRuntime(allowInner: Bool) -> Runtime<Board> {
    var initial = Board()
    initial.allowInner = allowInner
    initial.offerPayload = true
    let rt = Runtime<Board>(state: initial, viewport: Vec2(400, 300), pixelScale: 1) { s, cx in boardView(s, &cx) }
    _ = rt.frame(at: 0.0)
    return rt
}

private struct SourceWin {
    var started: [UInt32] = []
    var ended: [PayloadDragOutcome] = []
    var localHovers: [PayloadHoverPhase] = []
}

private struct TargetHover: Equatable {
    var phase: PayloadHoverPhase
    var point: Vec2?
    var card: UInt32?
}

private struct TargetDrop: Equatable {
    var card: UInt32
    var point: Vec2
}

private struct TargetWin {
    var hovers: [TargetHover] = []
    var drops: [TargetDrop] = []
}

private func sourceWinView(_: SourceWin, _: inout Cx<SourceWin>) -> El<SourceWin> {
    col().wFull().hFull()
        .child(
            el().key("src").absolute(x: 10, y: 10).size(80, 40)
                .dragPayload(CardId(99))
                .dragPreviewLabel("Cam #99")
                .onPayloadDragStart { s, p, _ in
                    if let c = p.downcastRef(CardId.self) { s.started.append(c.v) }
                }
                .onPayloadDragEnd { s, o, _ in s.ended.append(o) }
        )
        .child(
            el().key("local-zone").absolute(x: 100, y: 10).size(100, 100)
                .onPayloadHover { s, h, _ in s.localHovers.append(h.phase()) }
                .onPayloadDrop { _, _, _, _ in }
        )
}

private func targetWinView(_: TargetWin, _: inout Cx<TargetWin>) -> El<TargetWin> {
    col().wFull().hFull().child(
        el().key("device").absolute(x: 40, y: 30).size(120, 120)
            .acceptsPayload { _, p in p.is(CardId.self) }
            .onPayloadHover { s, h, _ in
                s.hovers.append(TargetHover(phase: h.phase(), point: point(h.point()), card: h.downcastRef(CardId.self)?.v))
            }
            .onPayloadDropAs(CardId.self) { s, card, pt, _ in
                s.drops.append(TargetDrop(card: card.v, point: Vec2(pt.x, pt.y)))
            }
    )
}

private func sourceRuntime() -> Runtime<SourceWin> {
    Runtime<SourceWin>(state: SourceWin(), viewport: Vec2(300, 200), pixelScale: 1) { s, cx in sourceWinView(s, &cx) }
}

private func targetRuntime() -> Runtime<TargetWin> {
    Runtime<TargetWin>(state: TargetWin(), viewport: Vec2(300, 200), pixelScale: 1) { s, cx in targetWinView(s, &cx) }
}

private struct MemoDragState {
    var version: UInt32 = 1
    var droppedVersion: UInt32? = nil
    var droppedCard: UInt32? = nil
}

private func memoDragView(_ s: MemoDragState, _: inout Cx<MemoDragState>) -> El<MemoDragState> {
    let v = s.version
    // App-drag and app-drop specs ride on the memo placeholders, so memo reuse must notice them.
    let src: El<MemoDragState> = memo("memo-src", deps: UInt32(0)) { el().size(80, 40) }
        .key("src")
        .absolute(x: 10, y: 10)
        .dragPayload(CardId(v))
        .dragPreviewLabel("v\(v)")
    let dst: El<MemoDragState> = memo("memo-dst", deps: UInt32(0)) { el().size(120, 120) }
        .key("dst")
        .absolute(x: 120, y: 10)
        .acceptsPayload { _, p in p.is(CardId.self) }
        .onPayloadDropAs(CardId.self) { s, card, _, _ in
            s.droppedVersion = v
            s.droppedCard = card.v
        }
    return col().wFull().hFull().child(src).child(dst)
}

private final class ThreadReport: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func note(_ ok: Bool, _ what: String) {
        lock.lock()
        defer { lock.unlock() }
        if !ok { lines.append(what) }
    }
    var failures: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

final class Sync3355RuntimeDragAppTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AppDragSessionStore.current.resetForTest()
    }

    override func tearDown() {
        AppDragSessionStore.current.resetForTest()
        super.tearDown()
    }

    private static let f = 1.0 / 60.0

    func testDragPayloadDowncastTagAndPreview() {
        let p = DragPayload.tagged("app/card", CardId(42))
        XCTAssertTrue(p.is(CardId.self))
        XCTAssertFalse(p.is(FolderId.self))
        XCTAssertEqual(p.downcastRef(CardId.self), CardId(42))
        XCTAssertNil(p.downcastRef(FolderId.self))
        XCTAssertEqual(p.tag, "app/card")
        let cloned = p
        XCTAssertTrue(p.ptrEq(cloned))
        XCTAssertFalse(p.ptrEq(DragPayload.tagged("app/card", CardId(42))))

        let preview = AppDragPreview().label("Card #42").ghostOffset(8, -4)
        XCTAssertEqual(preview.text(), "Card #42")
        XCTAssertEqual(preview.offset(), Vec2(8, -4))
    }

    func testStateMachineTransitionsIdlePendingDraggingIdle() {
        var phase = AppDragPhase.idle
        let win = AppDragSessionStore.allocWindowId()
        let id1 = AppDragSessionStore.allocDragId()
        let id2 = AppDragSessionStore.allocDragId()
        let payload = DragPayload(CardId(1))

        // Idle -> Pending
        XCTAssertTrue(stepAppDrag(&phase, .arm(path: "root/card", origin: Vec2(10, 10), threshold: 6)).isEmpty)
        XCTAssertTrue(phase.isPending)

        // Move within threshold emits nothing.
        XCTAssertTrue(stepAppDrag(&phase, .move(at: Vec2(13, 12))).isEmpty)

        // Move past threshold requests start.
        let eff = stepAppDrag(&phase, .move(at: Vec2(20, 10)))
        guard eff.count == 1, case .requestStart(let path) = eff[0], path == "root/card" else {
            return XCTFail("expected requestStart(root/card), got \(eff)")
        }

        // Declined returns Pending -> Idle cleanly.
        XCTAssertTrue(stepAppDrag(&phase, .declined).isEmpty)
        XCTAssertTrue(phase.isIdle)

        // Arm -> Started -> Escape -> Idle (escaped).
        _ = stepAppDrag(&phase, .arm(path: "root/card", origin: Vec2(0, 0), threshold: 4))
        let started = stepAppDrag(&phase, .started(id: id1, payload: payload, sourceWindow: win))
        guard started.count == 1, case .notifyStart(let sourcePath, _) = started[0], sourcePath == "root/card" else {
            return XCTFail("expected notifyStart(root/card), got \(started)")
        }
        XCTAssertNotNil(phase.draggingIds)

        let escaped = stepAppDrag(&phase, .escape)
        guard escaped.count == 1, case .finish(let id, _, .escaped) = escaped[0], id == id1 else {
            return XCTFail("expected finish(escaped), got \(escaped)")
        }
        XCTAssertTrue(phase.isIdle)
        // Second Escape is a no-op (no double finish).
        XCTAssertTrue(stepAppDrag(&phase, .escape).isEmpty)

        // Arm -> Started -> RemoteFinished (mismatched id ignored, matching id finishes).
        _ = stepAppDrag(&phase, .arm(path: "root/card", origin: Vec2(0, 0), threshold: 4))
        _ = stepAppDrag(&phase, .started(id: id2, payload: payload, sourceWindow: win))
        XCTAssertTrue(stepAppDrag(&phase, .remoteFinished(id: id1, outcome: .dropped)).isEmpty)
        XCTAssertNotNil(phase.draggingIds)
        let done = stepAppDrag(&phase, .remoteFinished(id: id2, outcome: .dropped))
        guard done.count == 1, case .finish(let doneId, _, .dropped) = done[0], doneId == id2 else {
            return XCTFail("expected finish(dropped), got \(done)")
        }
        XCTAssertTrue(phase.isIdle)
    }

    func testSameWindowDragHoverEnterOverLeaveAndDropDelivery() {
        let f = Self.f
        let rt = boardRuntime(allowInner: true)

        // 1. Press + small move below threshold (5 pt) + release clicks and never drags.
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(32, 25), at: 0.6 * f)
        rt.pointerUp(at: Vec2(32, 25), at: 0.7 * f)
        _ = rt.frame(at: 1 * f)
        XCTAssertEqual(rt.state.clicks, 1)
        XCTAssertTrue(rt.state.starts.isEmpty)
        XCTAssertFalse(rt.isAppDragging())

        // 2. Press + move past threshold starts drag and exposes preview metadata.
        rt.pointerDown(at: Vec2(30, 25), at: 1.5 * f)
        rt.pointerMove(to: Vec2(50, 25), at: 1.6 * f)
        XCTAssertTrue(rt.isAppDragging())
        guard let info = rt.activeAppDrag() else { return XCTFail("active drag info") }
        XCTAssertEqual(info.previewLabel(), "Card #7")
        XCTAssertEqual(info.ghostOffset(), Vec2(6, 12))
        XCTAssertEqual(info.payload().downcastRef(CardId.self), CardId(7))
        _ = rt.frame(at: 2 * f)
        XCTAssertEqual(rt.state.starts, [7])
        XCTAssertEqual(rt.state.clicks, 1, "starting drag suppresses onClick")

        // 3. Enter inner (150..250, 50..150), move inside it (over), then move to outer.
        rt.pointerMove(to: Vec2(170, 80), at: 2.5 * f)
        _ = rt.frame(at: 3 * f)
        XCTAssertEqual(rt.appDragHovered(), "inner")
        rt.pointerMove(to: Vec2(180, 90), at: 3.5 * f)
        _ = rt.frame(at: 4 * f)
        rt.pointerMove(to: Vec2(280, 180), at: 4.5 * f)
        _ = rt.frame(at: 5 * f)
        XCTAssertEqual(rt.appDragHovered(), "outer")

        // 4. Release on outer: leave fires, then onPayloadDrop, then onPayloadDragEnd(.dropped).
        rt.pointerUp(at: Vec2(285, 190), at: 5.5 * f)
        _ = rt.frame(at: 6 * f)
        XCTAssertFalse(rt.isAppDragging())
        XCTAssertNil(rt.appDragHovered())
        XCTAssertEqual(rt.state.hovers, [
            BoardHover(target: "inner", phase: .enter, point: Vec2(20, 30), card: 7),
            BoardHover(target: "inner", phase: .over, point: Vec2(30, 40), card: 7),
            BoardHover(target: "inner", phase: .leave, point: nil, card: 7),
            BoardHover(target: "outer", phase: .enter, point: Vec2(130, 130), card: 7),
            BoardHover(target: "outer", phase: .leave, point: nil, card: 7),
        ])
        XCTAssertEqual(rt.state.drops, [BoardDrop(target: "outer", card: 7, point: Vec2(135, 140))])
        XCTAssertEqual(rt.state.ends, [.dropped])
        XCTAssertEqual(rt.state.clicks, 1)
    }

    func testAcceptsPayloadPredicateBubblesAndTypedRejectCancels() {
        let f = Self.f
        let rt = boardRuntime(allowInner: false)

        // Inner rejects when allowInner == false, so dropping over inner (170, 80) bubbles to outer.
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 0.6 * f)
        _ = rt.frame(at: 1 * f)
        XCTAssertEqual(rt.appDragHovered(), "outer")
        rt.pointerUp(at: Vec2(170, 80), at: 1.5 * f)
        _ = rt.frame(at: 2 * f)
        XCTAssertEqual(rt.state.drops, [BoardDrop(target: "outer", card: 7, point: Vec2(20, 30))])
        XCTAssertEqual(rt.state.ends, [.dropped])

        // Dragging FolderId is rejected by both inner and outer -> no hover, no drop, cancelled.
        rt.update(at: 2.2 * f) { s, _ in
            s.dragFolder = true
            s.allowInner = true
            s.hovers.removeAll()
            s.drops.removeAll()
            s.ends.removeAll()
        }
        _ = rt.frame(at: 2.4 * f)
        rt.pointerDown(at: Vec2(30, 25), at: 2.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 2.6 * f)
        _ = rt.frame(at: 3 * f)
        XCTAssertNil(rt.appDragHovered())
        rt.pointerUp(at: Vec2(170, 80), at: 3.5 * f)
        _ = rt.frame(at: 4 * f)
        XCTAssertTrue(rt.state.hovers.isEmpty)
        XCTAssertTrue(rt.state.drops.isEmpty)
        XCTAssertEqual(rt.state.ends, [.cancelled])
    }

    func testDecliningPayloadBuilderKeepsPressAsClick() {
        let f = Self.f
        let rt = boardRuntime(allowInner: true)
        rt.update(at: 0.2 * f) { s, _ in s.offerPayload = false }
        _ = rt.frame(at: 0.4 * f)
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(60, 25), at: 0.6 * f)
        XCTAssertFalse(rt.isAppDragging())
        rt.pointerUp(at: Vec2(60, 25), at: 0.7 * f)
        _ = rt.frame(at: 1 * f)
        XCTAssertEqual(rt.state.clicks, 1)
        XCTAssertTrue(rt.state.starts.isEmpty)
        XCTAssertTrue(rt.state.ends.isEmpty)
    }

    func testEscapeCancelsActiveDragAndClearsHoverWithoutDropping() {
        let f = Self.f
        let rt = boardRuntime(allowInner: true)

        // Logical Escape cancels the drag.
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 0.6 * f)
        _ = rt.frame(at: 1 * f)
        XCTAssertEqual(rt.appDragHovered(), "inner")
        _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: 1.2 * f)
        XCTAssertFalse(rt.isAppDragging())
        rt.pointerUp(at: Vec2(170, 80), at: 1.5 * f)
        _ = rt.frame(at: 2 * f)
        XCTAssertTrue(rt.state.drops.isEmpty)
        XCTAssertEqual(rt.state.ends, [.escaped])
        XCTAssertEqual(rt.state.hovers.last.map { [$0.target: $0.phase] }, ["inner": .leave])

        // Physical Escape also cancels the drag.
        rt.update(at: 2.2 * f) { s, _ in s.ends.removeAll() }
        _ = rt.frame(at: 2.4 * f)
        rt.pointerDown(at: Vec2(30, 25), at: 2.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 2.6 * f)
        _ = rt.frame(at: 3 * f)
        _ = rt.physicalInput(.key(key: .escape, mods: .none, pressed: true, repeat: false), at: 3.5 * f)
        _ = rt.frame(at: 4 * f)
        XCTAssertFalse(rt.isAppDragging())
        XCTAssertEqual(rt.state.ends, [.escaped])
    }

    func testCancelPointerAndUnmountDeliverLeaveAndEnd() {
        let f = Self.f
        let rt = boardRuntime(allowInner: true)

        // 1. cancelPointer ends the drag cleanly.
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 0.6 * f)
        _ = rt.frame(at: 1 * f)
        rt.cancelPointer(at: 1.5 * f)
        _ = rt.frame(at: 2 * f)
        XCTAssertFalse(rt.isAppDragging())
        XCTAssertEqual(rt.state.ends, [.cancelled])
        XCTAssertEqual(rt.state.hovers.last.map { [$0.target: $0.phase] }, ["inner": .leave])

        // 2. Unmounting source & target mid-drag still fires leave and end via fallback handlers.
        rt.update(at: 2.2 * f) { s, _ in
            s.hovers.removeAll()
            s.ends.removeAll()
        }
        _ = rt.frame(at: 2.4 * f)
        rt.pointerDown(at: Vec2(30, 25), at: 2.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 2.6 * f)
        _ = rt.frame(at: 3 * f)
        rt.update(at: 3.5 * f) { s, _ in
            s.hideSource = true
            s.hideTarget = true
        }
        _ = rt.frame(at: 4 * f)
        rt.pointerUp(at: Vec2(170, 80), at: 4.5 * f)
        _ = rt.frame(at: 5 * f)
        XCTAssertEqual(rt.state.ends, [.cancelled])
        XCTAssertEqual(rt.state.hovers.last.map { [$0.target: $0.phase] }, ["inner": .leave])
    }

    func testModalBlocksBackgroundDropTargets() {
        let f = Self.f
        let rt = boardRuntime(allowInner: true)
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(60, 25), at: 0.6 * f)
        _ = rt.frame(at: 1 * f)
        // Opening a modal cancels an active drag owned by that window cleanly.
        rt.update(at: 1.5 * f) { s, _ in s.modalOpen = true }
        _ = rt.frame(at: 2 * f)
        XCTAssertFalse(rt.isAppDragging())
        _ = rt.frame(at: 3 * f)
        XCTAssertEqual(rt.state.ends, [.cancelled])

        // While a modal is open, a cross-window drag cannot drop on background targets outside the
        // modal, while drop targets inside the modal still receive drops.
        let src = sourceRuntime()
        _ = src.frame(at: 0)
        src.pointerDown(at: Vec2(25, 25), at: 0.5 * f)
        src.pointerMove(to: Vec2(50, 25), at: 0.6 * f)
        _ = src.frame(at: 1 * f)
        // Outer target at (280, 180) is behind the modal (100..220, 100..220) and blocked.
        rt.pointerMove(to: Vec2(280, 180), at: 3.5 * f)
        _ = rt.frame(at: 4 * f)
        XCTAssertNil(rt.appDragHovered())
        // Drop inside the modal (150, 150) succeeds.
        rt.pointerUp(at: Vec2(150, 150), at: 4.5 * f)
        _ = rt.frame(at: 5 * f)
        XCTAssertEqual(rt.state.drops, [BoardDrop(target: "modal", card: 99, point: Vec2(50, 50))])
        _ = src.frame(at: 2 * f)
        XCTAssertEqual(src.state.ended, [.dropped])
    }

    func testCrossWindowDragHoverDropEscapeAndSourceClose() {
        let f = Self.f
        var rtA: Runtime<SourceWin>? = sourceRuntime()
        let rtB = targetRuntime()
        rtA!.setWindowPixels((0, 0))
        rtB.setWindowPixels((400, 0))
        _ = rtA!.frame(at: 0)
        _ = rtB.frame(at: 0)

        // Screen-to-window mapping helper for desktop cross-window forwarding.
        XCTAssertEqual(rtB.windowPointFromScreen(450, 60), Vec2(50, 60))
        XCTAssertNil(rtB.windowPointFromScreen(50, 60))

        // 1. Start drag in window A, hover local zone, leave window A, hover & drop in window B.
        rtA!.pointerDown(at: Vec2(25, 25), at: 0.5 * f)
        rtA!.pointerMove(to: Vec2(120, 30), at: 0.6 * f)
        _ = rtA!.frame(at: 1 * f)
        XCTAssertEqual(rtA!.state.started, [99])
        XCTAssertEqual(rtA!.state.localHovers, [.enter])
        XCTAssertTrue(rtB.isAppDragging())

        // Leaving window A clears the local hover without cancelling the cross-window drag.
        rtA!.pointerLeave(at: 1.5 * f)
        _ = rtA!.frame(at: 2 * f)
        XCTAssertEqual(rtA!.state.localHovers, [.enter, .leave])
        XCTAssertTrue(rtA!.isAppDragging())

        // Move and drop inside window B.
        rtB.pointerMove(to: Vec2(60, 50), at: 1.5 * f)
        _ = rtB.frame(at: 2 * f)
        XCTAssertEqual(rtB.appDragHovered(), "device")
        rtB.pointerMove(to: Vec2(75, 65), at: 2.5 * f)
        _ = rtB.frame(at: 3 * f)
        rtB.pointerUp(at: Vec2(75, 65), at: 3.5 * f)
        _ = rtB.frame(at: 4 * f)

        XCTAssertFalse(rtB.isAppDragging())
        XCTAssertEqual(rtB.state.hovers, [
            TargetHover(phase: .enter, point: Vec2(20, 20), card: 99),
            TargetHover(phase: .over, point: Vec2(35, 35), card: 99),
            TargetHover(phase: .leave, point: nil, card: 99),
        ])
        XCTAssertEqual(rtB.state.drops, [TargetDrop(card: 99, point: Vec2(35, 35))])

        // Window A learns the drag dropped on its next frame.
        XCTAssertTrue(rtA!.hasAppDragPending)
        XCTAssertTrue(rtA!.dragEndsPending)
        _ = rtA!.frame(at: 4 * f)
        XCTAssertEqual(rtA!.state.ended, [.dropped])

        // 2. Escape pressed in window B cancels a drag started in window A.
        rtA!.update(at: 4.2 * f) { s, _ in s.ended.removeAll() }
        rtB.update(at: 4.2 * f) { s, _ in s.hovers.removeAll() }
        rtA!.pointerDown(at: Vec2(25, 25), at: 4.5 * f)
        rtA!.pointerMove(to: Vec2(50, 25), at: 4.6 * f)
        _ = rtA!.frame(at: 5 * f)
        rtB.pointerMove(to: Vec2(60, 50), at: 4.6 * f)
        _ = rtB.frame(at: 5 * f)
        _ = rtB.keyDown(KeyEvent(key: .escape, mods: .none), at: 5.5 * f)
        _ = rtB.frame(at: 6 * f)
        XCTAssertFalse(rtB.isAppDragging())
        XCTAssertEqual(rtB.state.hovers.last?.phase, .leave)
        _ = rtA!.frame(at: 6 * f)
        XCTAssertEqual(rtA!.state.ended, [.escaped])

        // 3. Closing window A while dragging clears the session and window B's hover.
        rtB.update(at: 6.2 * f) { s, _ in s.hovers.removeAll() }
        rtA!.pointerDown(at: Vec2(25, 25), at: 6.5 * f)
        rtA!.pointerMove(to: Vec2(50, 25), at: 6.6 * f)
        _ = rtA!.frame(at: 7 * f)
        rtB.pointerMove(to: Vec2(60, 50), at: 6.6 * f)
        _ = rtB.frame(at: 7 * f)
        XCTAssertEqual(rtB.appDragHovered(), "device")
        weak var weakA = rtA
        rtA = nil
        XCTAssertNil(weakA, "closing a window releases its runtime")
        XCTAssertFalse(rtB.isAppDragging())
        XCTAssertTrue(rtB.hasAppDragPending)
        _ = rtB.frame(at: 8 * f)
        XCTAssertNil(rtB.appDragHovered())
        XCTAssertEqual(rtB.state.hovers.last?.phase, .leave)
    }

    func testCrossWindowHostEntryPointsForwardMoveAndRelease() {
        let f = Self.f
        let rtA = sourceRuntime()
        let rtB = targetRuntime()
        rtA.setWindowPixels((0, 0))
        rtB.setWindowPixels((400, 0))
        _ = rtA.frame(at: 0)
        _ = rtB.frame(at: 0)

        rtA.pointerDown(at: Vec2(25, 25), at: 0.5 * f)
        rtA.pointerMove(to: Vec2(50, 25), at: 0.6 * f)
        _ = rtA.frame(at: 1 * f)
        XCTAssertTrue(rtA.ownsActiveAppDrag)
        XCTAssertFalse(rtB.ownsActiveAppDrag)
        // Inside its own viewport the owner keeps the event.
        XCTAssertNil(rtA.appDragOutsideScreenPoint(Vec2(50, 25)))
        // Past its right edge the owner reports desktop pixels for the host to forward.
        guard let screen = rtA.appDragOutsideScreenPoint(Vec2(460, 60)) else { return XCTFail("outside point") }
        XCTAssertEqual(screen.0, 460)
        XCTAssertEqual(screen.1, 60)
        XCTAssertTrue(rtB.deliverCrossWindowAppDrag(screenX: screen.0, screenY: screen.1, release: false, at: 1.5 * f))
        _ = rtB.frame(at: 2 * f)
        XCTAssertEqual(rtB.appDragHovered(), "device")
        // A point outside window B clears B's hover without taking the event.
        XCTAssertFalse(rtB.deliverCrossWindowAppDrag(screenX: 10, screenY: 10, release: false, at: 2.5 * f))
        _ = rtB.frame(at: 3 * f)
        XCTAssertNil(rtB.appDragHovered())
        XCTAssertTrue(rtB.deliverCrossWindowAppDrag(screenX: 475, screenY: 65, release: true, at: 3.5 * f))
        _ = rtB.frame(at: 4 * f)
        XCTAssertEqual(rtB.state.drops, [TargetDrop(card: 99, point: Vec2(35, 35))])
        XCTAssertFalse(AppDragSessionStore.isActiveOnCurrentThread)
        XCTAssertTrue(AppDragSessionStore.hasPendingEndsOnCurrentThread)
        _ = rtA.frame(at: 4 * f)
        XCTAssertEqual(rtA.state.ended, [.dropped])
        XCTAssertFalse(AppDragSessionStore.hasPendingEndsOnCurrentThread)
    }

    func testMemoReuseUpdatesWhenAppDragAndAppDropHandlersChange() {
        let f = Self.f
        let rt = Runtime<MemoDragState>(state: MemoDragState(), viewport: Vec2(300, 200), pixelScale: 1) { s, cx in memoDragView(s, &cx) }
        _ = rt.frame(at: 0)

        // Bump version without changing the memo deps: the new app-drag and app-drop specs must
        // replace the stale ones.
        rt.update(at: 0.5 * f) { s, _ in s.version = 2 }
        _ = rt.frame(at: 1 * f)

        rt.pointerDown(at: Vec2(25, 25), at: 1.5 * f)
        rt.pointerMove(to: Vec2(160, 40), at: 1.6 * f)
        XCTAssertEqual(rt.activeAppDrag()?.previewLabel(), "v2")
        rt.pointerUp(at: Vec2(160, 40), at: 1.7 * f)
        _ = rt.frame(at: 2 * f)
        XCTAssertEqual(rt.state.droppedVersion, 2)
        XCTAssertEqual(rt.state.droppedCard, 2)
    }

    func testActiveDragIsIsolatedFromRuntimesOnOtherThreads() {
        let f = Self.f
        let rt = boardRuntime(allowInner: false)

        // Start drag on this thread and queue a hover move before frame().
        rt.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
        rt.pointerMove(to: Vec2(170, 80), at: 0.6 * f)
        XCTAssertTrue(rt.isAppDragging())

        // An unrelated Runtime on another thread performing pointerUp and Escape must neither steal
        // this thread's active drag nor have its own onClick suppressed.
        let report = ThreadReport()
        let done = DispatchSemaphore(value: 0)
        let worker = Thread {
            let other = boardRuntime(allowInner: true)
            report.note(!other.isAppDragging(), "other thread sees no active drag")
            other.pointerDown(at: Vec2(30, 25), at: 0.5 * f)
            other.pointerUp(at: Vec2(30, 25), at: 0.6 * f)
            _ = other.frame(at: 1 * f)
            report.note(other.state.clicks == 1, "other thread click fires (clicks=\(other.state.clicks))")
            _ = other.keyDown(KeyEvent(key: .escape, mods: .none), at: 1.5 * f)
            _ = other.frame(at: 2 * f)
            done.signal()
        }
        worker.start()
        done.wait()
        XCTAssertEqual(report.failures, [])

        // This thread's drag and hover delivery stay intact.
        _ = rt.frame(at: 1 * f)
        XCTAssertTrue(rt.isAppDragging())
        XCTAssertEqual(rt.appDragHovered(), "outer")
        rt.pointerUp(at: Vec2(170, 80), at: 1.5 * f)
        _ = rt.frame(at: 2 * f)
        XCTAssertEqual(rt.state.drops, [BoardDrop(target: "outer", card: 7, point: Vec2(20, 30))])
        XCTAssertEqual(rt.state.ends, [.dropped])
    }
}
