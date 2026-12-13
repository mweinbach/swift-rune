import Foundation
import XCTest
@testable import Rune

/// Ports upstream `drag_source/setup_tests.rs` (0f36ed7d3) plus pure `wire.rs` / `x11_ops.rs`
/// seams (f173f448f) against recording fakes.
final class Sync3355DesktopX11XdndSetupTests: XCTestCase {
    typealias M = X11XdndMachine
    typealias Setup = X11XdndSetup

    enum Op: Equatable {
        case create(UInt32, Setup.SourceWindowSpec)
        case writeProps(UInt32)
        case acquireTimestamp(UInt32)
        case claimSelection(UInt32, UInt32)
        case map(UInt32)
        case ungrabOrigin
        case grabPointer(UInt32, Setup.PointerGrabOutcome)
        case grabKeyboard(UInt32, Bool)
        case queryPointer
        case ungrabInput
        case destroy(UInt32)
    }

    struct FakeWindow {
        var spec: Setup.SourceWindowSpec
        var mapped = false
        var destroyed = false

        /// Override-redirect windows become viewable synchronously on `MapWindow`.
        var isViewable: Bool { !destroyed && mapped && spec.overrideRedirect }
    }

    struct FakeX11Server: X11XdndGrabSessionOps {
        var nextXid: UInt32 = 500
        var windows: [UInt32: FakeWindow] = [:]
        var originPointerGrabbed = true
        var pointerGrabWindow: UInt32?
        var keyboardGrabWindow: UInt32?
        var selectionOwner: UInt32?
        var failClaimSelection = false
        var failMap = false
        var forcedGrabOutcome: Setup.PointerGrabOutcome?
        var pointerQuery: Setup.PointerQuery? = Setup.PointerQuery(rootX: 130, rootY: 80, mods: Mods(), button1Down: true)
        var ops: [Op] = []

        mutating func createSourceWindow(_ spec: Setup.SourceWindowSpec) -> UInt32? {
            let xid = nextXid
            nextXid += 1
            windows[xid] = FakeWindow(spec: spec)
            ops.append(.create(xid, spec))
            return xid
        }

        mutating func writeXdndProperties(sourceWindow: UInt32) { ops.append(.writeProps(sourceWindow)) }

        mutating func acquireTimestamp(sourceWindow: UInt32) -> UInt32 {
            ops.append(.acquireTimestamp(sourceWindow))
            return 42_000
        }

        mutating func claimSelection(sourceWindow: UInt32, timestamp: UInt32) -> Bool {
            ops.append(.claimSelection(sourceWindow, timestamp))
            if failClaimSelection { return false }
            selectionOwner = sourceWindow
            return true
        }

        mutating func mapSourceWindow(_ sourceWindow: UInt32) -> Bool {
            ops.append(.map(sourceWindow))
            if failMap { return false }
            guard windows[sourceWindow] != nil else { return false }
            windows[sourceWindow]?.mapped = true
            return true
        }

        mutating func ungrabOriginPointer() {
            originPointerGrabbed = false
            ops.append(.ungrabOrigin)
        }

        mutating func grabPointer(grabWindow: UInt32) -> Setup.PointerGrabOutcome {
            let outcome: Setup.PointerGrabOutcome
            if let forced = forcedGrabOutcome {
                outcome = forced
            } else if !(windows[grabWindow]?.isViewable ?? false) {
                outcome = .notViewable
            } else if originPointerGrabbed {
                outcome = .alreadyGrabbed
            } else {
                pointerGrabWindow = grabWindow
                outcome = .success
            }
            ops.append(.grabPointer(grabWindow, outcome))
            return outcome
        }

        mutating func grabKeyboard(grabWindow: UInt32) {
            let viewable = windows[grabWindow]?.isViewable ?? false
            if viewable { keyboardGrabWindow = grabWindow }
            ops.append(.grabKeyboard(grabWindow, viewable))
        }

        mutating func queryRootPointer() -> Setup.PointerQuery? {
            ops.append(.queryPointer)
            return pointerQuery
        }

        mutating func ungrabInput() {
            pointerGrabWindow = nil
            keyboardGrabWindow = nil
            ops.append(.ungrabInput)
        }

        mutating func destroySourceWindow(_ sourceWindow: UInt32) {
            windows[sourceWindow]?.mapped = false
            windows[sourceWindow]?.destroyed = true
            if selectionOwner == sourceWindow { selectionOwner = nil }
            ops.append(.destroy(sourceWindow))
        }
    }

    func testAcquireDragSessionMapsOverrideRedirectInputOnlySourceBeforeGrabs() throws {
        var server = FakeX11Server()
        let acquired = try XCTUnwrap(Setup.acquireDragSession(&server), "mapped source window allows grab")
        let win = acquired.sourceWindow

        XCTAssertEqual(acquired, Setup.AcquiredDragWindow(sourceWindow: win, timestamp: 42_000, initialPointer: (130, 80, Mods())))
        let spec = try XCTUnwrap(server.windows[win]).spec
        XCTAssertTrue(spec.inputOnly)
        XCTAssertTrue(spec.overrideRedirect)
        XCTAssertTrue(spec.x < 0 && spec.y < 0)
        XCTAssertEqual(spec.width, 1)
        XCTAssertEqual(spec.height, 1)
        XCTAssertTrue(server.windows[win]?.isViewable ?? false)
        XCTAssertEqual(server.pointerGrabWindow, win)
        XCTAssertEqual(server.keyboardGrabWindow, win)
        XCTAssertEqual(server.selectionOwner, win)
        XCTAssertEqual(server.ops, [
            .create(win, Setup.sourceWindowSpec),
            .writeProps(win),
            .acquireTimestamp(win),
            .claimSelection(win, 42_000),
            .map(win),
            .ungrabOrigin,
            .grabPointer(win, .success),
            .grabKeyboard(win, true),
            .queryPointer,
        ])
    }

    func testAcquireDragSessionCleansUpWhenMapOrGrabOrSelectionFails() {
        func touches(_ ops: [Op], _ pred: (Op) -> Bool) -> Bool { ops.contains(where: pred) }

        // Selection claim fails -> destroys source window without mapping or ungrabbing origin.
        var server = FakeX11Server()
        server.failClaimSelection = true
        XCTAssertNil(Setup.acquireDragSession(&server))
        XCTAssertTrue(server.originPointerGrabbed)
        XCTAssertFalse(touches(server.ops) {
            switch $0 { case .map, .ungrabOrigin, .grabPointer: return true; default: return false }
        })
        XCTAssertTrue(server.windows[500]?.destroyed ?? false)

        // Map fails -> destroys source window without ungrabbing origin or attempting GrabPointer.
        server = FakeX11Server()
        server.failMap = true
        XCTAssertNil(Setup.acquireDragSession(&server))
        XCTAssertTrue(server.originPointerGrabbed)
        XCTAssertFalse(touches(server.ops) {
            switch $0 { case .ungrabOrigin, .grabPointer: return true; default: return false }
        })
        XCTAssertTrue(server.windows[500]?.destroyed ?? false)

        // GrabPointer NotViewable / AlreadyGrabbed / Other -> destroys window and skips keyboard grab.
        for outcome: Setup.PointerGrabOutcome in [.notViewable, .alreadyGrabbed, .other] {
            var s = FakeX11Server()
            s.forcedGrabOutcome = outcome
            XCTAssertNil(Setup.acquireDragSession(&s))
            XCTAssertNil(s.pointerGrabWindow)
            XCTAssertNil(s.keyboardGrabWindow)
            XCTAssertTrue(s.windows[500]?.destroyed ?? false)
            XCTAssertFalse(touches(s.ops) { if case .grabKeyboard = $0 { return true } else { return false } })
        }

        // GrabStatus decoding.
        XCTAssertEqual(Setup.PointerGrabOutcome(grabStatus: 0), .success)
        XCTAssertEqual(Setup.PointerGrabOutcome(grabStatus: 1), .alreadyGrabbed)
        XCTAssertEqual(Setup.PointerGrabOutcome(grabStatus: 3), .notViewable)
        XCTAssertEqual(Setup.PointerGrabOutcome(grabStatus: 2), .other)
        XCTAssertEqual(Setup.PointerGrabOutcome(grabStatus: nil), .other)
    }

    func testAcquireDragSessionUngrabsAndDestroysOnEarlyButtonReleaseOrQueryError() {
        for query in [Setup.PointerQuery(rootX: 130, rootY: 80, mods: Mods(), button1Down: false), nil] {
            var server = FakeX11Server()
            server.pointerQuery = query
            XCTAssertNil(Setup.acquireDragSession(&server))
            XCTAssertNil(server.pointerGrabWindow)
            XCTAssertNil(server.keyboardGrabWindow)
            XCTAssertTrue(server.windows[500]?.destroyed ?? false)
            XCTAssertEqual(server.ops.last, .destroy(500))
            XCTAssertTrue(server.ops.contains(.ungrabInput))
        }
    }

    func testDropAndCancelUngrabBeforeFinishingWhileKeepingSourceWindowAliveForTransfer() throws {
        let atoms = Sync3355DesktopX11XdndTests.testAtoms()
        let target = M.TargetInfo(window: 900, proxy: 900, version: X11Xdnd.xdndVersion)
        var server = FakeX11Server()
        let acquired = try XCTUnwrap(Setup.acquireDragSession(&server), "session starts")

        func start(_ id: M.DragId) -> M.Event {
            .start(dragId: id, originWindow: 100, sourceWindow: acquired.sourceWindow, timestamp: acquired.timestamp,
                   offeredOps: .copy, withinApp: false, offers: [M.Offer(atom: 401, bytes: Array("hello".utf8))], maxDirectBytes: 4096)
        }

        var state = M.State.idle
        _ = M.step(&state, atoms: atoms, event: start(1))
        let enterFx = M.step(&state, atoms: atoms, event: .pointerMotion(
            rootX: 130, rootY: 80, timestamp: 42_010, mods: Mods(), target: target, isOwnWindow: false))
        XCTAssertTrue(enterFx.contains {
            if case .sendEnter(_, let source, _) = $0 { return source == acquired.sourceWindow } else { return false }
        })
        _ = M.step(&state, atoms: atoms, event: .xdndStatus(target: target.window, accepted: true, wantPosition: false, suppressRect: nil, action: .copy))

        // Release over an accepted target: UngrabAndHideIcon before SendDrop, stays in dropped.
        let dropFx = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 42_500))
        let ungrabPos = try XCTUnwrap(dropFx.firstIndex(of: .ungrabAndHideIcon))
        let dropPos = try XCTUnwrap(dropFx.firstIndex { if case .sendDrop = $0 { return true } else { return false } })
        XCTAssertLessThan(ungrabPos, dropPos)
        XCTAssertFalse(state.isIdle)

        let selFx = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: target.window, selection: atoms.selection, targetAtom: 401, property: 777, time: 42_500))
        XCTAssertTrue(selFx.contains {
            if case .replySelectionDirect(_, _, _, _, _, _, _, let bytes) = $0 { return bytes == Array("hello".utf8) } else { return false }
        })

        let finFx = M.step(&state, atoms: atoms, event: .xdndFinished(target: target.window, accepted: true, action: .copy))
        XCTAssertTrue(finFx.contains(.complete(dragId: 1, outcome: .copied)))
        XCTAssertTrue(state.isIdle)

        // A non-XDND window rejects the drop. Only Escape reports an explicit escape.
        _ = M.step(&state, atoms: atoms, event: start(2))
        _ = M.step(&state, atoms: atoms, event: .pointerMotion(
            rootX: 130, rootY: 80, timestamp: 43_000, mods: Mods(), target: nil, isOwnWindow: false))
        let cancelFx = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 43_500))
        XCTAssertTrue(cancelFx.contains(.ungrabAndHideIcon))
        XCTAssertTrue(cancelFx.contains(.complete(dragId: 2, outcome: .notAccepted)))
        XCTAssertTrue(state.isIdle)
    }

    // MARK: - wire.rs seams

    enum WireOp: Equatable {
        case client(dest: UInt32, window: UInt32, type: UInt32, data: [UInt32])
        case prop32(window: UInt32, property: UInt32, type: UInt32, values: [UInt32])
        case prop8(window: UInt32, property: UInt32, type: UInt32, bytes: [UInt8])
        case notify(requestor: UInt32, selection: UInt32, target: UInt32, property: UInt32, time: UInt32)
        case selectPropertyChange(UInt32)
        case ungrabPointer, ungrabKeyboard
        case unmap(UInt32), destroy(UInt32)
        case moveIcon(Int16, Int16), destroyIcon, flush
    }

    struct RecordingWire: X11XdndWireOps {
        var ops: [WireOp] = []
        var failProperty = false
        mutating func sendClientMessage(destination: UInt32, window: UInt32, type: UInt32, data: [UInt32]) {
            ops.append(.client(dest: destination, window: window, type: type, data: data))
        }
        mutating func changeProperty32(window: UInt32, property: UInt32, type: UInt32, values: [UInt32]) -> Bool {
            ops.append(.prop32(window: window, property: property, type: type, values: values))
            return !failProperty
        }
        mutating func changeProperty8(window: UInt32, property: UInt32, type: UInt32, bytes: [UInt8]) -> Bool {
            ops.append(.prop8(window: window, property: property, type: type, bytes: bytes))
            return !failProperty
        }
        mutating func sendSelectionNotify(requestor: UInt32, selection: UInt32, target: UInt32, property: UInt32, time: UInt32) {
            ops.append(.notify(requestor: requestor, selection: selection, target: target, property: property, time: time))
        }
        mutating func selectPropertyChange(window: UInt32) { ops.append(.selectPropertyChange(window)) }
        mutating func ungrabPointer() { ops.append(.ungrabPointer) }
        mutating func ungrabKeyboard() { ops.append(.ungrabKeyboard) }
        mutating func unmapWindow(_ window: UInt32) { ops.append(.unmap(window)) }
        mutating func destroyWindow(_ window: UInt32) { ops.append(.destroy(window)) }
        mutating func moveDragIcon(rootX: Int16, rootY: Int16) { ops.append(.moveIcon(rootX, rootY)) }
        mutating func destroyDragIcon() { ops.append(.destroyIcon) }
        mutating func flush() { ops.append(.flush) }
    }

    struct FakeQueries: X11XdndWireQueries {
        var target: M.TargetInfo?
        var own: Set<UInt32> = []
        var pointer: (rootX: Int16, rootY: Int16, mask: UInt16)? = (5, 6, X11XdndOps.KeyButMask.shift)
        func findTarget(rootX: Int16, rootY: Int16) -> M.TargetInfo? { target }
        func isOwnWindow(_ xid: UInt32) -> Bool { own.contains(xid) }
        func queryPointer() -> (rootX: Int16, rootY: Int16, mask: UInt16)? { pointer }
    }

    func testWireDecodesXEventsAndExecutesEffectsInOrder() {
        let atoms = Sync3355DesktopX11XdndTests.testAtoms()
        let proxied = M.TargetInfo(window: 900, proxy: 901, version: 4)
        var state = M.State.idle
        var wire = RecordingWire()
        var progress = X11XdndWire.Progress()
        func run(_ fx: [M.Effect], now: Double = 100) {
            X11XdndWire.execute(fx, atoms: atoms, sourceWindow: 20, now: now, ops: &wire, progress: &progress)
        }

        run(M.step(&state, atoms: atoms, event: .start(
            dragId: 7, originWindow: 10, sourceWindow: 20, timestamp: 1, offeredOps: [.copy, .move],
            withinApp: false, offers: [M.Offer(atom: 401, bytes: [1, 2, 3])], maxDirectBytes: 1024)))
        XCTAssertTrue(wire.ops.isEmpty)

        // MotionNotify with Shift -> Enter + Position(Move) sent to the proxy, addressed to the window.
        let queries = FakeQueries(target: proxied)
        run(X11XdndWire.handle(.motionNotify(rootX: 40, rootY: 50, time: 9, state: X11XdndOps.KeyButMask.shift),
                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries))
        XCTAssertEqual(wire.ops, [
            .moveIcon(40, 50),
            .client(dest: 901, window: 900, type: atoms.enter, data: [20, 4 << 24, 401, 0, 0]),
            .client(dest: 901, window: 900, type: atoms.position, data: [20, 0, (40 << 16) | 50, 9, atoms.actionMove]),
            .flush,
        ])
        wire.ops = []

        // Non-format-32 / unknown client messages and button 3 releases are ignored.
        XCTAssertTrue(X11XdndWire.handle(.clientMessage(format: 8, type: atoms.status, data: []), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)
        XCTAssertTrue(X11XdndWire.handle(.clientMessage(format: 32, type: 1, data: [900]), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)
        XCTAssertTrue(X11XdndWire.handle(.buttonRelease(detail: 3, time: 1), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)
        XCTAssertTrue(X11XdndWire.handle(.selectionClear(selection: 1), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)

        // XdndStatus accept (Move), then a non-Escape key press queries pointer modifiers (Shift -> no change).
        run(X11XdndWire.handle(.clientMessage(format: 32, type: atoms.status, data: [900, 1, 0, 0, atoms.actionMove]),
                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries))
        XCTAssertTrue(X11XdndWire.handle(.keyPress(detail: 50, time: 10), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)

        // ButtonRelease(1) -> ungrab sequence, drop to proxy, deadline armed.
        run(X11XdndWire.handle(.buttonRelease(detail: 1, time: 11), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries), now: 100)
        XCTAssertEqual(wire.ops, [
            .ungrabPointer, .ungrabKeyboard, .unmap(20), .destroyIcon,
            .client(dest: 901, window: 900, type: atoms.drop, data: [20, 0, 11, 0, 0]),
            .flush,
        ])
        XCTAssertEqual(progress.deadline, 100 + M.dropFinishTimeout)
        wire.ops = []

        // TARGETS reply writes 32-bit atoms then notifies; failed writes notify with property None.
        run(X11XdndWire.handle(.selectionRequest(requestor: 900, selection: atoms.selection, target: atoms.targets, property: 70, time: 12),
                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries))
        XCTAssertEqual(wire.ops, [
            .prop32(window: 900, property: 70, type: M.x11AtomType, values: [atoms.targets, atoms.timestamp, 401]),
            .notify(requestor: 900, selection: atoms.selection, target: atoms.targets, property: 70, time: 12),
            .flush,
        ])
        wire.ops = []
        wire.failProperty = true
        run(X11XdndWire.handle(.selectionRequest(requestor: 900, selection: atoms.selection, target: 401, property: 71, time: 13),
                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries))
        XCTAssertEqual(wire.ops, [
            .prop8(window: 900, property: 71, type: 401, bytes: [1, 2, 3]),
            .notify(requestor: 900, selection: atoms.selection, target: 401, property: 0, time: 13),
            .flush,
        ])
        wire.failProperty = false
        wire.ops = []

        // XdndFinished decodes with the dropped target's version (v4 -> accepted, status action Move).
        run(X11XdndWire.handle(.clientMessage(format: 32, type: atoms.finished, data: [900, 0, 0, 0, 0]),
                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries))
        XCTAssertEqual(progress, X11XdndWire.Progress(deadline: nil, outcome: .moved))
        XCTAssertTrue(state.isIdle)

        // Cleanup order.
        wire.ops = []
        X11XdndWire.cleanup(sourceWindow: 20, ops: &wire)
        XCTAssertEqual(wire.ops, [.ungrabPointer, .ungrabKeyboard, .unmap(20), .destroyIcon, .destroy(20), .flush])
    }

    func testWireEscapeIncrAndPendingCancel() {
        let atoms = Sync3355DesktopX11XdndTests.testAtoms()
        var state = M.State.idle
        var wire = RecordingWire()
        var progress = X11XdndWire.Progress()
        let t = M.TargetInfo(window: 900, proxy: 900, version: 5)
        let queries = FakeQueries(target: t)
        _ = M.step(&state, atoms: atoms, event: .start(
            dragId: 1, originWindow: 10, sourceWindow: 20, timestamp: 1, offeredOps: .copy,
            withinApp: false, offers: [M.Offer(atom: 401, bytes: [UInt8](repeating: 7, count: 1500))], maxDirectBytes: 1024))
        _ = X11XdndWire.handle(.motionNotify(rootX: 1, rootY: 1, time: 1, state: 0), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries)
        _ = M.step(&state, atoms: atoms, event: .xdndStatus(target: 900, accepted: true, wantPosition: true, suppressRect: nil, action: .copy))
        _ = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 2))

        // INCR start selects PropertyChange, writes INCR length, notifies.
        X11XdndWire.execute(X11XdndWire.handle(.selectionRequest(requestor: 900, selection: atoms.selection, target: 401, property: 70, time: 3),
                                               state: &state, atoms: atoms, escapeKeycode: 9, queries: queries),
                            atoms: atoms, sourceWindow: 20, now: 0, ops: &wire, progress: &progress)
        XCTAssertEqual(wire.ops, [
            .selectPropertyChange(900),
            .prop32(window: 900, property: 70, type: atoms.incr, values: [1500]),
            .notify(requestor: 900, selection: atoms.selection, target: 401, property: 70, time: 3),
            .flush,
        ])
        wire.ops = []
        // PropertyNotify(NewValue) is ignored; Delete writes the next chunk.
        XCTAssertTrue(X11XdndWire.handle(.propertyNotify(window: 900, atom: 70, deleted: false), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries).isEmpty)
        X11XdndWire.execute(X11XdndWire.handle(.propertyNotify(window: 900, atom: 70, deleted: true), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries),
                            atoms: atoms, sourceWindow: 20, now: 0, ops: &wire, progress: &progress)
        XCTAssertEqual(wire.ops, [.prop8(window: 900, property: 70, type: 401, bytes: [UInt8](repeating: 7, count: 1024)), .flush])

        // Escape during dragging cancels; key release maps modifiers.
        state = .idle
        _ = M.step(&state, atoms: atoms, event: .start(
            dragId: 2, originWindow: 10, sourceWindow: 20, timestamp: 1, offeredOps: [.copy, .move],
            withinApp: false, offers: [M.Offer(atom: 401, bytes: [1])], maxDirectBytes: 1024))
        _ = X11XdndWire.handle(.motionNotify(rootX: 1, rootY: 1, time: 1, state: 0), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries)
        _ = M.step(&state, atoms: atoms, event: .xdndStatus(target: 900, accepted: true, wantPosition: true, suppressRect: nil, action: .copy))
        let rel = X11XdndWire.handle(.keyRelease(detail: 50, time: 4), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries)
        XCTAssertEqual(rel, [.sendPosition(target: t, sourceWindow: 20, rootX: 5, rootY: 6, timestamp: 4, action: .move), .flush])
        let esc = X11XdndWire.handle(.keyPress(detail: 9, time: 5), state: &state, atoms: atoms, escapeKeycode: 9, queries: queries)
        XCTAssertTrue(esc.contains(.complete(dragId: 2, outcome: .escaped)))
        XCTAssertTrue(state.isIdle)

        XCTAssertEqual(X11XdndWire.pendingCancel(.windowClosed, originWindow: 10), .originWindowClosed(window: 10))
        XCTAssertEqual(X11XdndWire.pendingCancel(.shutdown, originWindow: 10), .shutdown)
        XCTAssertNil(X11XdndWire.pendingCancel(.none, originWindow: 10))
    }

    func testRegistryTracksIdsCompletionsAndCancellation() {
        var reg = X11XdndWire.Registry()
        let a = reg.allocate()
        XCTAssertEqual(a, 1)
        reg.activate(dragId: a, originWindow: 10)
        reg.workerCompleted(a, .copied)
        XCTAssertEqual(reg.pump(), [.init(dragId: 1, outcome: .copied)])
        XCTAssertNil(reg.active)
        XCTAssertTrue(reg.pump().isEmpty)

        // Replacing a live drag cancels its callback and drops its stale completion.
        let b = reg.allocate()
        reg.activate(dragId: b, originWindow: 10)
        reg.workerCompleted(b, .moved)
        XCTAssertEqual(reg.replaceActive(), b)
        XCTAssertTrue(reg.pump().isEmpty)

        // Origin close cancels only the matching worker.
        let c = reg.allocate()
        reg.activate(dragId: c, originWindow: 11)
        XCTAssertNil(reg.cancelForWindow(99))
        XCTAssertEqual(reg.cancelForWindow(11), c)

        // Spawn failure reports cancelled once; shutdown drains every pending callback.
        let d = reg.allocate()
        XCTAssertEqual(reg.spawnFailed(d), d)
        XCTAssertNil(reg.spawnFailed(d))
        let e = reg.allocate()
        let f = reg.allocate()
        reg.activate(dragId: f, originWindow: 12)
        XCTAssertEqual(reg.shutdown(), [e, f])
        XCTAssertNil(reg.active)
    }

    // MARK: - x11_ops.rs pure logic

    struct FakeTree: X11XdndTreeQuery {
        /// (src, dst) -> child for any coordinate.
        var translate: [UInt64: UInt32] = [:]
        var children: [UInt32: [UInt32]] = [:]
        var geometry: [UInt32: X11XdndOps.WindowGeometry] = [:]
        var props: [UInt64: X11XdndOps.Property32] = [:]

        static func key(_ a: UInt32, _ b: UInt32) -> UInt64 { (UInt64(a) << 32) | UInt64(b) }
        func translateCoordinates(src: UInt32, dst: UInt32, x: Int16, y: Int16) -> UInt32? { translate[Self.key(src, dst)] }
        func queryTreeChildren(_ window: UInt32) -> [UInt32]? { children[window] }
        func windowGeometry(_ window: UInt32) -> X11XdndOps.WindowGeometry? { geometry[window] }
        func property32(window: UInt32, property: UInt32, type: UInt32) -> X11XdndOps.Property32? { props[Self.key(window, property)] }
    }

    func testServerOpsTargetLookupModsEscapeAndProperties() {
        let atoms = Sync3355DesktopX11XdndTests.testAtoms()
        let root: UInt32 = 1

        // Frame 10 -> client 11 (XdndAware v5) via tree descent.
        var tree = FakeTree()
        tree.translate[FakeTree.key(root, root)] = 10
        tree.translate[FakeTree.key(root, 10)] = 11
        tree.props[FakeTree.key(11, atoms.aware)] = .init(format: 32, values: [5])
        XCTAssertEqual(X11XdndOps.findXdndTarget(tree, root: root, rootX: 5, rootY: 5, sourceWindow: 20, iconWindow: 21, atoms: atoms),
                       M.TargetInfo(window: 11, proxy: 11, version: 5))

        // Valid XdndProxy (points back to itself and is aware) wins; v9 clamps to 5.
        tree.props[FakeTree.key(10, atoms.proxy)] = .init(format: 32, values: [30])
        tree.props[FakeTree.key(30, atoms.proxy)] = .init(format: 32, values: [30])
        tree.props[FakeTree.key(30, atoms.aware)] = .init(format: 32, values: [9])
        XCTAssertEqual(X11XdndOps.findXdndTarget(tree, root: root, rootX: 5, rootY: 5, sourceWindow: 20, iconWindow: 21, atoms: atoms),
                       M.TargetInfo(window: 10, proxy: 30, version: 5))
        // A proxy that does not point back to itself is ignored.
        tree.props[FakeTree.key(30, atoms.proxy)] = .init(format: 32, values: [31])
        XCTAssertEqual(X11XdndOps.findXdndTarget(tree, root: root, rootX: 5, rootY: 5, sourceWindow: 20, iconWindow: 21, atoms: atoms)?.window, 11)
        // Wrong property format is not aware.
        tree.props[FakeTree.key(11, atoms.aware)] = .init(format: 8, values: [5])
        XCTAssertNil(X11XdndOps.findXdndTarget(tree, root: root, rootX: 5, rootY: 5, sourceWindow: 20, iconWindow: 21, atoms: atoms))

        // Our drag icon topmost: walk root children top-to-bottom for the viewable window under it.
        var under = FakeTree()
        under.translate[FakeTree.key(root, root)] = 21
        under.children[root] = [40, 41, 42, 21]
        under.geometry[42] = .init(viewable: false, x: 0, y: 0, width: 100, height: 100)
        under.geometry[41] = .init(viewable: true, x: 50, y: 50, width: 10, height: 10)
        under.geometry[40] = .init(viewable: true, x: 0, y: 0, width: 100, height: 100, borderWidth: 1)
        under.props[FakeTree.key(40, atoms.aware)] = .init(format: 32, values: [3])
        XCTAssertEqual(X11XdndOps.findXdndTarget(under, root: root, rootX: 101, rootY: 101, sourceWindow: 20, iconWindow: 21, atoms: atoms),
                       M.TargetInfo(window: 40, proxy: 40, version: 3))
        // Nothing under the pointer falls back to root (aware root desktops).
        XCTAssertEqual(X11XdndOps.topmostChildAt(under, root: root, rootX: 500, rootY: 500, skipA: 20, skipB: 21), root)
        // Pointer over bare root.
        var bare = FakeTree()
        bare.translate[FakeTree.key(root, root)] = 0
        XCTAssertEqual(X11XdndOps.topmostChildAt(bare, root: root, rootX: 0, rootY: 0, skipA: 20, skipB: 21), root)

        // Modifier mask + button state.
        let mods = X11XdndOps.modsFromMask(X11XdndOps.KeyButMask.shift | X11XdndOps.KeyButMask.control | X11XdndOps.KeyButMask.mod1 | X11XdndOps.KeyButMask.mod4 | X11XdndOps.KeyButMask.lock)
        XCTAssertEqual(mods, Mods(shift: true, ctrl: true, alt: true, logo: true))

        // Escape keycode discovery.
        XCTAssertEqual(X11XdndOps.findEscapeKeycode(minKeycode: 8, maxKeycode: 10, keysymsPerKeycode: 2, keysyms: [0x61, 0x41, 0xFF1B, 0, 0x62, 0x42]), 9)
        XCTAssertNil(X11XdndOps.findEscapeKeycode(minKeycode: 8, maxKeycode: 10, keysymsPerKeycode: 0, keysyms: [0xFF1B]))
        XCTAssertNil(X11XdndOps.findEscapeKeycode(minKeycode: 10, maxKeycode: 8, keysymsPerKeycode: 1, keysyms: [0xFF1B]))

        // Direct-reply budget clamp.
        XCTAssertEqual(X11XdndOps.maxDirectBytes(maximumRequestBytes: 262_140), 65_535)
        XCTAssertEqual(X11XdndOps.maxDirectBytes(maximumRequestBytes: 1000), 4096)
        XCTAssertEqual(X11XdndOps.maxDirectBytes(maximumRequestBytes: 16 * 1024 * 1024), 262_144)

        // Offer interning drops zero / duplicate atoms; any failed intern aborts.
        let mimes = [
            WaylandDragMime.OfferedMime(mime: "text/uri-list", bytes: [1]),
            WaylandDragMime.OfferedMime(mime: "text/plain", bytes: [2]),
            WaylandDragMime.OfferedMime(mime: "dup", bytes: [3]),
            WaylandDragMime.OfferedMime(mime: "zero", bytes: [4]),
        ]
        let table: [String: UInt32] = ["text/uri-list": 400, "text/plain": 401, "dup": 400, "zero": 0]
        XCTAssertEqual(X11XdndOps.internOffers(mimes) { table[$0] }, [M.Offer(atom: 400, bytes: [1]), M.Offer(atom: 401, bytes: [2])])
        XCTAssertNil(X11XdndOps.internOffers(mimes) { $0 == "dup" ? nil : table[$0] })
        XCTAssertNil(X11XdndOps.internOffers([mimes[3]]) { table[$0] })

        // Source-window XDND properties.
        let writes = X11XdndOps.xdndPropertyWrites(atoms: atoms, offeredOps: [.copy, .link], offers: [M.Offer(atom: 400, bytes: [])])
        XCTAssertEqual(writes, [
            .atoms32(property: atoms.typeList, type: 4, values: [400]),
            .atoms32(property: atoms.actionList, type: 4, values: [atoms.actionCopy, atoms.actionLink]),
            .bytes8(property: atoms.actionDescription, type: 31, bytes: Array("Copy\0Link\0".utf8)),
        ])
        XCTAssertEqual(X11XdndOps.xdndPropertyWrites(atoms: atoms, offeredOps: [], offers: []).count, 1)

        // Atom interning helper follows `names` order and fails closed.
        var next: UInt32 = 100
        let interned = X11Xdnd.Atoms(intern: { _ in defer { next += 1 }; return next })
        XCTAssertEqual(interned?.aware, 100)
        XCTAssertEqual(interned?.incr, 119)
        XCTAssertNil(X11Xdnd.Atoms(intern: { $0 == "INCR" ? nil : 1 }))
        XCTAssertEqual(X11Xdnd.Atoms.names.count, 20)
    }
}
