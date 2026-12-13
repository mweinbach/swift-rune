import RuneMotion
import Testing
@testable import Rune

@Suite("Wayland private payload drag")
struct WaylandAppDragTests {
    private typealias Machine = WaylandAppDragMachine
    private typealias Effect = Machine.Effect
    private let origin = Machine.Surface(id: 14, token: 76)
    private let target = Machine.Surface(id: 12, token: 91)
    private let id = AppDragId(raw: 0x1234)
    private let next = AppDragId(raw: 0x1235)
    private let point = Vec2(5, 26)
    private var mime: String { Machine.privateMime(pid: 35, nonce: 0xc0ffee, id: id) }

    private func source(_ version: UInt32 = 3) -> Machine.Source {
        .init(id: id, mime: mime, seat: 3, origin: origin, version: version)
    }

    private func offer(_ version: UInt32 = 3) -> Machine.Offer {
        .init(seat: 3, id: 42, version: version, serial: 188, selected: .move, target: target, point: point)
    }

    private func entered() -> Machine {
        var machine = Machine()
        _ = machine.step(.start(source(), serial: 13))
        _ = machine.step(.enter(offer()))
        return machine
    }

    @Test func exactPrivateMimeOnlyAndEachSourceHasItsOwnIdentity() {
        #expect(mime == "application/x-rune-app-drag-23-c0ffee-1234")
        #expect(mime != Machine.privateMime(pid: 36, nonce: 0xc0ffee, id: id))
        #expect(mime != Machine.privateMime(pid: 35, nonce: 0xc0ffef, id: id))
        #expect(mime != Machine.privateMime(pid: 35, nonce: 0xc0ffee, id: next))
        var machine = Machine()
        #expect(!machine.matches([mime]))
        let begin = machine.step(.start(source(), serial: 13))
        #expect(begin == [.start(source(), serial: 13, actions: 3), .flush])
        #expect(machine.matches(["text/plain", mime]))
        #expect(!machine.matches([Machine.prefix, mime + "0"]))
        let again = machine.step(.start(source(), serial: 999))
        #expect(again.isEmpty)
        let entered = machine.step(.enter(offer()))
        #expect(entered == [
            .accept(42, serial: 188, mime: mime), .setActions(42, allowed: 3, preferred: 2),
            .enqueue(target, .hover(id, point)), .flush,
        ])
        #expect(machine.owns(seat: 3))
        #expect(machine.owns(offer: 42))
        var replacement = source()
        replacement.id = next
        replacement.mime = "new"
        let replaced = machine.step(.start(replacement, serial: 177))
        #expect(replaced == [.enqueue(target, .leave(id)), .destroyOffer(42), .destroySource(id),
                             .start(replacement, serial: 177, actions: 3), .flush])
        #expect(!machine.matches([mime]))
        #expect(machine.activeMime == "new")
    }

    @Test func motionUsesLastSurfacePositionAndFinishesExactlyOnce() {
        var machine = entered()
        let otherSeat = machine.step(.motion(seat: 9, point: .zero))
        #expect(otherSeat.isEmpty)
        let moved = machine.step(.motion(seat: 3, point: Vec2(43.5, 84.25)))
        #expect(moved == [.enqueue(target, .hover(id, Vec2(43.5, 84.25)))])
        _ = machine.step(.action(offer: 99, selected: .none))
        let wrongSeat = machine.step(.drop(seat: 10))
        #expect(wrongSeat.isEmpty)
        let drop = machine.step(.drop(seat: 3))
        #expect(drop == [.enqueue(target, .drop(id, Vec2(43.5, 84.25))),
                         .finishOffer(42), .destroyOffer(42), .flush])
        #expect(!machine.isActive)
        #expect(machine.origin(for: id) == origin)
        let stale = machine.step(.sourceFinished(next))
        #expect(stale.isEmpty)
        let finished = machine.step(.sourceFinished(id))
        #expect(finished == [.destroySource(id), .flush])
        let duplicate = machine.step(.sourceCancelled(id))
        #expect(duplicate.isEmpty)
        #expect(machine.state == .idle)
    }

    @Test func unselectedOrAskAndLegacyOffersNeverFinishTheDataOffer() {
        for action in [Machine.Action.none, .ask] {
            var machine = entered()
            _ = machine.step(.action(offer: 42, selected: action))
            let drop = machine.step(.drop(seat: 3))
            #expect(drop == [.enqueue(target, .drop(id, point)), .destroyOffer(42), .flush])
        }
        var old = Machine()
        let begin = old.step(.start(source(2), serial: 13))
        #expect(begin == [.start(source(2), serial: 13, actions: nil), .flush])
        let accept = old.step(.enter(offer(2)))
        #expect(accept == [.accept(42, serial: 188, mime: mime), .enqueue(target, .hover(id, point)), .flush])
        let drop = old.step(.drop(seat: 3))
        #expect(drop == [.enqueue(target, .drop(id, point)), .destroyOffer(42), .destroySource(id), .flush])
        #expect(old.state == .idle)
    }

    @Test func cancellationDistinguishesOutsideHoverAndRemoval() {
        var hovering = entered()
        let first = hovering.step(.sourceCancelled(id))
        #expect(first == [.enqueue(target, .leave(id)), .destroyOffer(42), .destroySource(id),
                          .enqueue(origin, .end(id, outside: false)), .flush])
        var external = entered()
        let left = external.step(.replaced(seat: 3))
        #expect(left == [.enqueue(target, .leave(id)), .destroyOffer(42), .flush])
        let second = external.step(.sourceCancelled(id))
        #expect(second == [.destroySource(id), .enqueue(origin, .end(id, outside: true)), .flush])
        var foreign = entered()
        let finished = foreign.step(.sourceFinished(id))
        #expect(finished.contains(.enqueue(origin, .end(id, outside: true))))
        var detached = entered()
        let rejected = detached.step(.unregister(target))
        #expect(rejected == [.accept(42, serial: 188, mime: nil), .setActions(42, allowed: 0, preferred: 0), .flush])
        #expect(detached.isActive)
        let dropped = detached.step(.drop(seat: 3))
        #expect(dropped == [.destroyOffer(42), .flush])
        let outside = detached.step(.sourceCancelled(id))
        #expect(outside.contains(.enqueue(origin, .end(id, outside: true))))
    }

    @Test func unregisteredTargetsDoNotDestroyAnOfferMidDrag() {
        var machine = Machine()
        var unclaimed = offer()
        unclaimed.target = nil
        let rejected: [Effect] = [.accept(42, serial: 188, mime: nil), .setActions(42, allowed: 0, preferred: 0)]
        let stale = machine.step(.enter(unclaimed))
        #expect(stale == rejected + [.destroyOffer(42), .flush])
        _ = machine.step(.start(source(), serial: 13))
        let refused = machine.step(.enter(unclaimed))
        #expect(refused == rejected + [.flush])
        let moved = machine.step(.motion(seat: 3, point: Vec2(0, 1)))
        #expect(moved.isEmpty)
        let left = machine.step(.leave(seat: 3))
        #expect(left == [.destroyOffer(42), .flush])
        let local = machine.step(.cancelLocal(active: id))
        #expect(local.isEmpty)
        let gone = machine.step(.cancelLocal(active: nil))
        #expect(gone == [.destroySource(id), .flush])
    }

    @Test func lostSeatLostDisplayAndShutdownHaveDifferentCleanupRules() {
        var machine = entered()
        let ignored = machine.step(.seatRemoved(8))
        #expect(ignored.isEmpty)
        let seat = machine.step(.seatRemoved(3))
        #expect(seat == [.enqueue(target, .leave(id)), .destroyOffer(42), .destroySource(id),
                         .enqueue(origin, .end(id, outside: false)), .flush])
        machine = entered()
        let lost = machine.step(.displayLost)
        #expect(lost == [.enqueue(origin, .end(id, outside: false))])
        #expect(machine.state == .idle)
        machine = entered()
        let stop = machine.step(.shutdown)
        #expect(stop == [.destroyOffer(42), .destroySource(id), .flush])
        machine = entered()
        let close = machine.step(.unregister(origin))
        #expect(close == [.enqueue(target, .leave(id)), .destroyOffer(42), .destroySource(id), .flush])
    }

    @Test func surfaceTokensAndPressSerialAttemptsCannotBeReused() {
        var wire = WaylandAppDragWire()
        wire.register(origin)
        wire.register(target)
        let first = wire.attempt(id, from: origin)
        let duplicate = wire.attempt(id, from: origin)
        #expect(first && !duplicate)
        _ = wire.drive(.cancelLocal(active: nil))
        let retry = wire.attempt(id, from: origin)
        #expect(retry)
        _ = wire.drive(.start(source(), serial: 13))
        _ = wire.drive(.enter(offer()))
        _ = wire.drive(.motion(seat: 3, point: .zero))
        _ = wire.drive(.motion(seat: 3, point: Vec2(17, 25)))
        wire.register(target)
        let hover = wire.take(target)
        #expect(hover == [.hover(id, Vec2(17, 25))])
        _ = wire.drive(.drop(seat: 3))
        _ = wire.drive(.unregister(target))
        let abandoned = wire.take(origin)
        #expect(abandoned == [.end(id, outside: false)])
        let reused = Machine.Surface(id: target.id, token: target.token + 1)
        wire.register(reused)
        let stale = wire.push(.leave(id), to: target)
        #expect(!stale)
        wire.push(.hover(id, point), to: reused)
        wire.push(.hover(next, .zero), to: reused)
        wire.push(.leave(next), to: reused)
        _ = wire.drive(.unregister(target))
        let events = wire.take(reused)
        #expect(events == [.hover(id, point), .hover(next, .zero), .leave(next)])
    }

    private struct Local {
        var drops: [Int] = []
        var ends: [PayloadDragOutcome] = []
    }

    private func window() -> Runtime<Local> {
        let rt = Runtime(state: Local(), viewport: Vec2(220, 180), pixelScale: 1) { _, _ in
            let row: El<Local> = el().key("row").size(60, 30).dragPayload(88)
                .onPayloadDragEnd { state, result, _ in state.ends.append(result) }
            let target: El<Local> = el().key("target").absolute(x: 90, y: 0).size(120, 160)
                .onPayloadDropAs(Int.self) { state, value, _, _ in state.drops.append(value) }
            return el().sizeFull().children([row, target])
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test(arguments: [true, false])
    func runtimeReceivesOnlyTheCurrentPayloadAndCancelsAHiddenDestination(visible: Bool) throws {
        let a = window()
        let b = window()
        a.pointerDown(at: Vec2(10, 10), at: 0.01)
        a.pointerMove(to: Vec2(50, 25), at: 0.02)
        _ = a.frame(at: 0.03)
        let drag = try #require(a.appDragState.store.peek()?.id)
        let stale = AppDragId(raw: drag.raw + 1)
        let position = Vec2(130, 35)
        let ignored = b.takeWaylandAppDrag([.hover(stale, position)], visible: true, at: 0.04)
        #expect(!ignored)
        _ = a.takeWaylandAppDrag([.leave(drag)], visible: true, at: 0.04)
        _ = b.takeWaylandAppDrag([.hover(drag, position)], visible: true, at: 0.05)
        _ = b.frame(at: 0.06)
        #expect(b.appDragHovered() == "target")
        _ = b.takeWaylandAppDrag([.drop(drag, position)], visible: visible, at: 0.07)
        _ = b.frame(at: 0.08)
        _ = a.frame(at: 0.09)
        #expect(!a.pointerCaptured)
        #expect(a.state.ends == [visible ? .dropped : .cancelled])
        #expect(b.state.drops == (visible ? [88] : []))
        #expect(!a.isAppDragging())
    }

    @Test func compositorCancellationHasNoInventedDesktopPosition() throws {
        let window = window()
        window.pointerDown(at: Vec2(10, 10), at: 0.01)
        window.pointerMove(to: Vec2(50, 25), at: 0.02)
        _ = window.frame(at: 0.03)
        let drag = try #require(window.appDragState.store.peek()?.id)
        let changed = window.takeWaylandAppDrag([.end(drag, outside: true)], visible: true, at: 0.04)
        _ = window.frame(at: 0.05)
        #expect(changed)
        #expect(window.state.ends == [.releasedOutside(screen: nil)])
    }

    @Test func emptyOffersCannotReuseTheLastNativeDropClaim() {
        let rt = window()
        rt.fileDragSession.lastDropClaimed = true
        let operation = rt.nativeDrop(.drop, at: point, files: [], text: "", at: 0.01)
        #expect(operation == nil)
        #expect(!rt.fileDragSession.lastDropClaimed)
    }
}
