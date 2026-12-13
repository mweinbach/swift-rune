import Foundation
import XCTest
@testable import Rune

/// Ports upstream `crates/rune/src/platform/x11/drag_source/tests.rs` (f173f448f).
final class Sync3355DesktopX11XdndTests: XCTestCase {
    typealias M = X11XdndMachine
    typealias Action = X11Xdnd.Action
    typealias Ops = X11Xdnd.Operations

    static func testAtoms() -> X11Xdnd.Atoms {
        X11Xdnd.Atoms(
            aware: 100, selection: 101, enter: 102, position: 103, status: 104, typeList: 105,
            actionList: 106, actionDescription: 107, drop: 108, leave: 109, finished: 110, proxy: 111,
            actionCopy: 200, actionMove: 201, actionLink: 202, actionAsk: 203, actionPrivate: 204,
            targets: 300, timestamp: 301, incr: 302
        )
    }

    static let atomUriList: UInt32 = 400
    static let atomTextUtf8: UInt32 = 401
    static let atomCustom: UInt32 = 402
    static let atomPng: UInt32 = 403

    static func target(_ window: UInt32) -> M.TargetInfo {
        M.TargetInfo(window: window, proxy: window, version: X11Xdnd.xdndVersion)
    }

    static func start(_ id: M.DragId, ops: Ops, withinApp: Bool = false, offers: [M.Offer], maxDirect: Int, timestamp: UInt32 = 1) -> M.Event {
        .start(dragId: id, originWindow: 10, sourceWindow: 20, timestamp: timestamp, offeredOps: ops,
               withinApp: withinApp, offers: offers, maxDirectBytes: maxDirect)
    }

    static func motion(_ x: Int16, _ y: Int16, _ t: UInt32, mods: Mods = .none, target: M.TargetInfo?, own: Bool = false) -> M.Event {
        .pointerMotion(rootX: x, rootY: y, timestamp: t, mods: mods, target: target, isOwnWindow: own)
    }

    static func status(_ target: UInt32, accepted: Bool = true, wantPosition: Bool, rect: X11Xdnd.Rect? = nil, _ action: Action) -> M.Event {
        .xdndStatus(target: target, accepted: accepted, wantPosition: wantPosition, suppressRect: rect, action: action)
    }

    static func ne(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v) { Array($0) } }

    func testXdndEnterPositionStatusDropLeaveFinishedWireEncodingRoundtrips() {
        let atoms = Self.testAtoms()

        // XdndAware version parsing clamps above v5 and rejects v0 / empty.
        XCTAssertNil(X11Xdnd.parseXdndAwareVersion([]))
        XCTAssertNil(X11Xdnd.parseXdndAwareVersion([0]))
        XCTAssertEqual(X11Xdnd.parseXdndAwareVersion([3]), 3)
        XCTAssertEqual(X11Xdnd.parseXdndAwareVersion([5]), 5)
        XCTAssertEqual(X11Xdnd.parseXdndAwareVersion([9]), 5)

        // XdndEnter <= 3 types clears bit 0 and packs atoms into l[2..5].
        let enter3 = X11Xdnd.encodeEnter(sourceWindow: 77, targetVersion: 5, typeAtoms: [Self.atomUriList, Self.atomTextUtf8])
        XCTAssertEqual(enter3[0], 77)
        XCTAssertEqual(X11Xdnd.decodeEnterFlags(enter3[1]).version, 5)
        XCTAssertFalse(X11Xdnd.decodeEnterFlags(enter3[1]).moreThanThree)
        XCTAssertEqual(Array(enter3[2..<5]), [Self.atomUriList, Self.atomTextUtf8, 0])

        // XdndEnter > 3 types sets bit 0 (XdndTypeList) and still fills l[2..5] with the first 3.
        let enter4 = X11Xdnd.encodeEnter(sourceWindow: 77, targetVersion: 4, typeAtoms: [Self.atomUriList, Self.atomTextUtf8, Self.atomCustom, Self.atomPng])
        XCTAssertEqual(X11Xdnd.decodeEnterFlags(enter4[1]).version, 4)
        XCTAssertTrue(X11Xdnd.decodeEnterFlags(enter4[1]).moreThanThree)
        XCTAssertEqual(Array(enter4[2..<5]), [Self.atomUriList, Self.atomTextUtf8, Self.atomCustom])

        // XdndPosition packs root (x, y) into l[2], timestamp l[3], action l[4].
        let pos = X11Xdnd.encodePosition(sourceWindow: 77, rootX: 1920, rootY: 1080, timestamp: 9999, actionAtom: atoms.actionMove)
        XCTAssertEqual(pos[0], 77)
        XCTAssertEqual(pos[1], 0)
        XCTAssertEqual(X11Xdnd.decodePositionCoords(pos[2]).x, 1920)
        XCTAssertEqual(X11Xdnd.decodePositionCoords(pos[2]).y, 1080)
        XCTAssertEqual(pos[3], 9999)
        XCTAssertEqual(pos[4], atoms.actionMove)
        // Negative root coordinates clamp to 0.
        XCTAssertEqual(X11Xdnd.encodePosition(sourceWindow: 1, rootX: -5, rootY: 7, timestamp: 0, actionAtom: 0)[2], 7)

        // XdndStatus decodes accepted, want_position, suppression rectangle, and action atom.
        let rectXY: UInt32 = (100 << 16) | 200
        let rectWH: UInt32 = (320 << 16) | 240
        let st = X11Xdnd.decodeStatus([55, 0b01, rectXY, rectWH, atoms.actionLink], atoms)
        XCTAssertEqual(st.target, 55)
        XCTAssertTrue(st.accepted)
        XCTAssertFalse(st.wantPosition)
        XCTAssertEqual(st.suppressRect, X11Xdnd.Rect(100, 200, 320, 240))
        XCTAssertEqual(st.action, .link)
        XCTAssertTrue(X11Xdnd.pointInRect(100, 200, X11Xdnd.Rect(100, 200, 320, 240)))
        XCTAssertTrue(X11Xdnd.pointInRect(419, 439, X11Xdnd.Rect(100, 200, 320, 240)))
        XCTAssertFalse(X11Xdnd.pointInRect(420, 200, X11Xdnd.Rect(100, 200, 320, 240)))

        // want_position == true suppresses rect caching; rejected status clears action.
        let wantPos = X11Xdnd.decodeStatus([55, 0b11, rectXY, rectWH, atoms.actionCopy], atoms)
        XCTAssertTrue(wantPos.wantPosition)
        XCTAssertNil(wantPos.suppressRect)
        let rejected = X11Xdnd.decodeStatus([55, 0, rectXY, rectWH, atoms.actionCopy], atoms)
        XCTAssertFalse(rejected.accepted)
        XCTAssertEqual(rejected.action, Action.none)

        // XdndLeave and XdndDrop wire layouts.
        XCTAssertEqual(X11Xdnd.encodeLeave(sourceWindow: 77), [77, 0, 0, 0, 0])
        XCTAssertEqual(X11Xdnd.encodeDrop(sourceWindow: 77, timestamp: 4242), [77, 0, 4242, 0, 0])

        // XdndFinished v5 accepted + action, v5 rejected, and v4 compatibility.
        let finOk = X11Xdnd.decodeFinished([55, 1, atoms.actionMove, 0, 0], targetVersion: 5, atoms)
        XCTAssertEqual(finOk, X11Xdnd.FinishedMsg(target: 55, accepted: true, action: .move))
        let finRej = X11Xdnd.decodeFinished([55, 0, atoms.actionCopy, 0, 0], targetVersion: 5, atoms)
        XCTAssertEqual(finRej, X11Xdnd.FinishedMsg(target: 55, accepted: false, action: .none))
        let finV4 = X11Xdnd.decodeFinished([55, 0, 0, 0, 0], targetVersion: 4, atoms)
        XCTAssertEqual(finV4, X11Xdnd.FinishedMsg(target: 55, accepted: true, action: .none))
    }

    func testActionAtomsModifiersActionListAndFinishedOutcomesMapCleanly() {
        let atoms = Self.testAtoms()

        for action in Action.allCases {
            XCTAssertEqual(Action.fromAtom(action.atom(atoms), atoms), action)
        }
        XCTAssertEqual(Action.fromAtom(9999, atoms), Action.none)

        // Modifier resolution across Copy | Move | Link.
        let all = Ops.all
        XCTAssertEqual(Action.resolveForMods(all, Mods()), .copy)
        XCTAssertEqual(Action.resolveForMods(all, Mods(shift: true)), .move)
        XCTAssertEqual(Action.resolveForMods(all, Mods(ctrl: true)), .copy)
        XCTAssertEqual(Action.resolveForMods(all, Mods(alt: true)), .link)
        XCTAssertEqual(Action.resolveForMods(all, Mods(shift: true, ctrl: true)), .link)
        XCTAssertEqual(Action.resolveForMods(.ask, Mods()), .ask)
        XCTAssertEqual(Action.resolveForMods([], Mods()), Action.none)

        // XdndActionList / XdndActionDescription for explicit Copy|Move and Ask-only.
        let cm = Action.actionList([.copy, .move], atoms)
        XCTAssertEqual(cm.atoms, [atoms.actionCopy, atoms.actionMove])
        XCTAssertEqual(cm.description, Array("Copy\0Move\0".utf8))
        let ask = Action.actionList(.ask, atoms)
        XCTAssertEqual(ask.atoms, [atoms.actionCopy, atoms.actionMove, atoms.actionLink])
        XCTAssertEqual(ask.description, Array("Copy\0Move\0Link\0".utf8))

        // Finished outcomes: v5 explicit, v5 rejected, v4 status fallback, XdndActionPrivate fallback.
        XCTAssertEqual(Action.finishedOutcome(accepted: true, finishedAction: .link, statusAction: .copy, offered: all, targetVersion: 5), .linked)
        XCTAssertEqual(Action.finishedOutcome(accepted: false, finishedAction: .move, statusAction: .move, offered: all, targetVersion: 5), .notAccepted)
        XCTAssertEqual(Action.finishedOutcome(accepted: true, finishedAction: .none, statusAction: .move, offered: all, targetVersion: 4), .moved)
        XCTAssertEqual(Action.finishedOutcome(accepted: true, finishedAction: .private, statusAction: .private, offered: [.copy, .move], targetVersion: 5), .copied)
        XCTAssertEqual(Action.finishedOutcome(accepted: true, finishedAction: .private, statusAction: .private, offered: .move, targetVersion: 5), .moved)
        XCTAssertEqual(Action.finishedOutcome(accepted: true, finishedAction: .private, statusAction: .private, offered: .link, targetVersion: 5), .linked)

        // Swift `DragOperation` bridges Copy/Move/Link (generic has no XDND action).
        XCTAssertEqual(Ops(DragOperation([.copy, .move, .link, .generic])), .all)
    }

    func testX11OffersAndUriListEncoding() {
        let encoded = WaylandDragMime.encodeUriList([
            "/home/user/Report Final #1?.pdf",
            "/tmp/50%_off & more.txt",
            "relative/skipped.txt",
        ])
        XCTAssertEqual(
            String(decoding: encoded, as: UTF8.self),
            "file:///home/user/Report%20Final%20%231%3F.pdf\r\nfile:///tmp/50%25_off%20%26%20more.txt\r\n"
        )

        // X11 offer assembly preserves custom MIME precedence and appends UTF8_STRING for text.
        var item = DragItem()
        item.files = [URL(fileURLWithPath: "/tmp/a.txt")]
        item.pngData = Data("PNG".utf8)
        item.text = "hello x11"
        item.customData = [
            (mime: "application/x-rune-custom", data: Data("payload".utf8)),
            (mime: "text/uri-list", data: Data("sftp://host/override.txt\r\n".utf8)),
        ]
        let offers = X11Xdnd.offers(from: item)
        XCTAssertEqual(offers.map(\.mime), [
            "application/x-rune-custom",
            WaylandDragMime.mimeUriList,
            WaylandDragMime.mimePng,
            WaylandDragMime.mimeTextUtf8,
            WaylandDragMime.mimeTextPlain,
            X11Xdnd.targetUTF8String,
        ])
        XCTAssertEqual(offers[1].bytes, Array("sftp://host/override.txt\r\n".utf8))
        XCTAssertEqual(offers[5].bytes, Array("hello x11".utf8))

        // An explicit UTF8_STRING custom entry is not duplicated.
        var explicit = DragItem()
        explicit.text = "t"
        explicit.customData = [(mime: "UTF8_STRING", data: Data("raw".utf8))]
        let explicitOffers = X11Xdnd.offers(from: explicit)
        XCTAssertEqual(explicitOffers.filter { $0.mime == X11Xdnd.targetUTF8String }.count, 1)
        XCTAssertEqual(explicitOffers.first?.bytes, Array("raw".utf8))
    }

    func testXdndV5HappyPathEnterPositionStatusDropSelectionFinished() {
        let atoms = Self.testAtoms()
        var state = M.State.idle
        let uriBytes = Array("file:///tmp/demo.txt\r\n".utf8)
        let customBytes = Array("custom-bytes".utf8)
        let startFx = M.step(&state, atoms: atoms, event: Self.start(
            1, ops: [.copy, .move, .link],
            offers: [M.Offer(atom: Self.atomUriList, bytes: uriBytes), M.Offer(atom: Self.atomCustom, bytes: customBytes)],
            maxDirect: 65_536, timestamp: 1234
        ))
        XCTAssertTrue(startFx.isEmpty)
        XCTAssertEqual(state.activeDragId, 1)

        // Move onto target 500 with Shift held -> Enter + Position(Move).
        let fx = M.step(&state, atoms: atoms, event: Self.motion(150, 250, 2000, mods: Mods(shift: true), target: Self.target(500)))
        XCTAssertEqual(fx, [
            .moveDragIcon(rootX: 150, rootY: 250),
            .sendEnter(target: Self.target(500), sourceWindow: 20, typeAtoms: [Self.atomUriList, Self.atomCustom]),
            .sendPosition(target: Self.target(500), sourceWindow: 20, rootX: 150, rootY: 250, timestamp: 2000, action: .move),
            .flush,
        ])

        // Target accepts with Move and sets a suppression rect.
        let statusFx = M.step(&state, atoms: atoms, event: Self.status(500, wantPosition: false, rect: X11Xdnd.Rect(100, 200, 100, 100), .move))
        XCTAssertTrue(statusFx.isEmpty)

        // Motion inside suppress_rect with same modifier sends only MoveDragIcon.
        let insideFx = M.step(&state, atoms: atoms, event: Self.motion(160, 260, 2010, mods: Mods(shift: true), target: Self.target(500)))
        XCTAssertEqual(insideFx, [.moveDragIcon(rootX: 160, rootY: 260)])

        // Modifier changes to Alt (Link) -> sends XdndPosition(Link) even inside suppress_rect.
        let modFx = M.step(&state, atoms: atoms, event: .modifiersChanged(rootX: 160, rootY: 260, timestamp: 2020, mods: Mods(alt: true)))
        XCTAssertEqual(modFx, [
            .sendPosition(target: Self.target(500), sourceWindow: 20, rootX: 160, rootY: 260, timestamp: 2020, action: .link),
            .flush,
        ])
        _ = M.step(&state, atoms: atoms, event: Self.status(500, wantPosition: true, .link))

        // Button release -> ungrab & hide icon, send XdndDrop, schedule finish timeout.
        let dropFx = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 2050))
        XCTAssertEqual(dropFx, [
            .ungrabAndHideIcon,
            .sendDrop(target: Self.target(500), sourceWindow: 20, timestamp: 2050),
            .scheduleTimeout(seconds: M.dropFinishTimeout),
            .flush,
        ])

        // TARGETS, TIMESTAMP, text/uri-list, unknown atom.
        let targetsFx = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: atoms.selection, targetAtom: atoms.targets, property: 700, time: 2050))
        let expectedAtoms = [atoms.targets, atoms.timestamp, Self.atomUriList, Self.atomCustom].flatMap(Self.ne)
        XCTAssertEqual(targetsFx, [
            .replySelectionDirect(requestor: 500, selection: atoms.selection, targetAtom: atoms.targets, property: 700,
                                  time: 2050, format: 32, dataType: M.x11AtomType, bytes: expectedAtoms),
            .flush,
        ])

        let tsFx = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: atoms.selection, targetAtom: atoms.timestamp, property: 0, time: 2050))
        XCTAssertEqual(tsFx.first, .replySelectionDirect(
            requestor: 500, selection: atoms.selection, targetAtom: atoms.timestamp, property: atoms.timestamp,
            time: 2050, format: 32, dataType: M.x11IntegerType, bytes: Self.ne(1234)))

        let uriFx = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: atoms.selection, targetAtom: Self.atomUriList, property: 701, time: 2050))
        XCTAssertEqual(uriFx.first, .replySelectionDirect(
            requestor: 500, selection: atoms.selection, targetAtom: Self.atomUriList, property: 701,
            time: 2050, format: 8, dataType: Self.atomUriList, bytes: uriBytes))

        let unknownFx = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: atoms.selection, targetAtom: 9999, property: 702, time: 2050))
        XCTAssertEqual(unknownFx.first, .refuseSelection(requestor: 500, selection: atoms.selection, targetAtom: 9999, time: 2050))

        // Foreign selection is refused.
        let foreign = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: 1, targetAtom: Self.atomUriList, property: 703, time: 2050))
        XCTAssertEqual(foreign, [.refuseSelection(requestor: 500, selection: 1, targetAtom: Self.atomUriList, time: 2050), .flush])

        // XdndFinished(accepted, Link) completes with Linked and resets to Idle.
        let finFx = M.step(&state, atoms: atoms, event: .xdndFinished(target: 500, accepted: true, action: .link))
        XCTAssertEqual(finFx, [.complete(dragId: 1, outcome: .linked), .flush])
        XCTAssertTrue(state.isIdle)

        // Idle state refuses selection requests.
        let idleSel = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 500, selection: atoms.selection, targetAtom: Self.atomUriList, property: 704, time: 1))
        XCTAssertEqual(idleSel, [.refuseSelection(requestor: 500, selection: atoms.selection, targetAtom: Self.atomUriList, time: 1), .flush])
    }

    func testPositionCoalescingTargetSwitchingStaleStatusAndWaitingDropBehavePerSpec() {
        let atoms = Self.testAtoms()
        var state = M.State.idle
        _ = M.step(&state, atoms: atoms, event: Self.start(
            2, ops: .copy, offers: [M.Offer(atom: Self.atomTextUtf8, bytes: Array("hi".utf8))], maxDirect: 4096, timestamp: 100))

        _ = M.step(&state, atoms: atoms, event: Self.motion(10, 10, 101, target: Self.target(500)))
        // Two rapid moves while waiting for status coalesce without sending XdndPosition.
        let m1 = M.step(&state, atoms: atoms, event: Self.motion(20, 20, 102, target: Self.target(500)))
        let m2 = M.step(&state, atoms: atoms, event: Self.motion(30, 40, 103, target: Self.target(500)))
        XCTAssertEqual(m1, [.moveDragIcon(rootX: 20, rootY: 20)])
        XCTAssertEqual(m2, [.moveDragIcon(rootX: 30, rootY: 40)])

        // XdndStatus arrives -> flushes ONLY the latest coalesced position.
        let flushPos = M.step(&state, atoms: atoms, event: Self.status(500, wantPosition: true, .copy))
        XCTAssertEqual(flushPos, [
            .sendPosition(target: Self.target(500), sourceWindow: 20, rootX: 30, rootY: 40, timestamp: 103, action: .copy),
            .flush,
        ])

        // Move to target 600 -> Leave(500), Enter(600), Position(600).
        let switchFx = M.step(&state, atoms: atoms, event: Self.motion(500, 500, 104, target: Self.target(600)))
        XCTAssertTrue(switchFx.contains(.sendLeave(target: Self.target(500), sourceWindow: 20)))
        XCTAssertTrue(switchFx.contains { if case .sendEnter(let t, _, _) = $0 { return t.window == 600 } else { return false } })

        // Stale XdndStatus from 500 is ignored.
        XCTAssertTrue(M.step(&state, atoms: atoms, event: Self.status(500, wantPosition: true, .copy)).isEmpty)

        // Release BEFORE 600's first XdndStatus -> WaitingStatusOnDrop.
        let waitFx = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 110))
        XCTAssertEqual(waitFx, [.ungrabAndHideIcon, .scheduleTimeout(seconds: M.statusBeforeDropTimeout), .flush])

        // Late XdndStatus(accepted) from 600 triggers XdndDrop.
        let dropFx = M.step(&state, atoms: atoms, event: Self.status(600, wantPosition: false, .copy))
        XCTAssertEqual(dropFx, [
            .sendDrop(target: Self.target(600), sourceWindow: 20, timestamp: 110),
            .scheduleTimeout(seconds: M.dropFinishTimeout),
            .flush,
        ])
        let finFx = M.step(&state, atoms: atoms, event: .xdndFinished(target: 600, accepted: true, action: .copy))
        XCTAssertTrue(finFx.contains(.complete(dragId: 2, outcome: .copied)))
        XCTAssertTrue(state.isIdle)

        // Late rejected status while waiting -> Leave + NotAccepted.
        _ = M.step(&state, atoms: atoms, event: Self.start(3, ops: .copy, offers: [M.Offer(atom: 1, bytes: [1])], maxDirect: 1))
        _ = M.step(&state, atoms: atoms, event: Self.motion(1, 1, 1, target: Self.target(700)))
        _ = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 2))
        let rej = M.step(&state, atoms: atoms, event: Self.status(700, accepted: false, wantPosition: false, .none))
        XCTAssertEqual(rej, [.sendLeave(target: Self.target(700), sourceWindow: 20), .complete(dragId: 3, outcome: .notAccepted), .flush])
        XCTAssertTrue(state.isIdle)
    }

    func testWithinAppMutingEscapeAskTimeoutAndIncrChunkingWorkCleanly() {
        let atoms = Self.testAtoms()
        let fileA = [M.Offer(atom: Self.atomUriList, bytes: Array("file:///a\r\n".utf8))]

        // 1. !withinApp mutes own Rune windows (no XdndEnter sent, release is rejected).
        var state = M.State.idle
        _ = M.step(&state, atoms: atoms, event: Self.start(3, ops: .copy, offers: fileA, maxDirect: 1024))
        let muted = M.step(&state, atoms: atoms, event: Self.motion(50, 50, 2, target: Self.target(10), own: true))
        XCTAssertFalse(muted.contains { if case .sendEnter = $0 { return true } else { return false } })
        let rel = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 3))
        XCTAssertTrue(rel.contains(.complete(dragId: 3, outcome: .notAccepted)))
        XCTAssertTrue(state.isIdle)

        // 2. withinApp allows own window and resolves XdndActionPrivate to Copied.
        _ = M.step(&state, atoms: atoms, event: Self.start(4, ops: .copy, withinApp: true, offers: fileA, maxDirect: 1024))
        let ownEnter = M.step(&state, atoms: atoms, event: Self.motion(50, 50, 2, target: Self.target(10), own: true))
        XCTAssertTrue(ownEnter.contains { if case .sendEnter(let t, _, _) = $0 { return t.window == 10 } else { return false } })
        _ = M.step(&state, atoms: atoms, event: Self.status(10, wantPosition: false, .private))
        _ = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 3))
        let ownFin = M.step(&state, atoms: atoms, event: .xdndFinished(target: 10, accepted: true, action: .private))
        XCTAssertTrue(ownFin.contains(.complete(dragId: 4, outcome: .copied)))

        // 3. Large payload triggers INCR + chunked PropertyDeleted + 0-byte EOF, capped concurrency.
        let big = [UInt8](repeating: 0xAB, count: 2500)
        _ = M.step(&state, atoms: atoms, event: Self.start(5, ops: .ask, offers: [M.Offer(atom: Self.atomPng, bytes: big)], maxDirect: 1024))
        _ = M.step(&state, atoms: atoms, event: Self.motion(1, 1, 2, target: Self.target(700)))
        _ = M.step(&state, atoms: atoms, event: Self.status(700, wantPosition: false, .ask))
        let askDrop = M.step(&state, atoms: atoms, event: .buttonReleased(timestamp: 3))
        XCTAssertTrue(askDrop.contains(.scheduleTimeout(seconds: M.askFinishTimeout)))

        let incrStart = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 700, selection: atoms.selection, targetAtom: Self.atomPng, property: 800, time: 3))
        XCTAssertEqual(incrStart.first, .startSelectionIncr(
            requestor: 700, selection: atoms.selection, targetAtom: Self.atomPng, property: 800, time: 3, totalLen: 2500))
        var received: [UInt8] = []
        for expectedLen in [1024, 1024, 452, 0] {
            let fx = M.step(&state, atoms: atoms, event: .propertyDeleted(window: 700, property: 800))
            guard case .writeIncrChunk(_, _, _, let bytes)? = fx.first else {
                return XCTFail("expected writeIncrChunk, got \(fx)")
            }
            XCTAssertEqual(bytes.count, expectedLen)
            received += bytes
        }
        XCTAssertEqual(received, big)
        // Transfer finished: further deletes are ignored.
        XCTAssertTrue(M.step(&state, atoms: atoms, event: .propertyDeleted(window: 700, property: 800)).isEmpty)

        for i in 0..<M.maxConcurrentIncr {
            let fx = M.step(&state, atoms: atoms, event: .selectionRequest(
                requestor: 700 + UInt32(i), selection: atoms.selection, targetAtom: Self.atomPng, property: 900 + UInt32(i), time: 4))
            guard case .startSelectionIncr? = fx.first else { return XCTFail("expected startSelectionIncr") }
        }
        let overflow = M.step(&state, atoms: atoms, event: .selectionRequest(
            requestor: 999, selection: atoms.selection, targetAtom: Self.atomPng, property: 999, time: 4))
        guard case .refuseSelection(let requestor, _, _, _)? = overflow.first else { return XCTFail("expected refuse") }
        XCTAssertEqual(requestor, 999)

        // Timeout cancels cleanly.
        let timedOut = M.step(&state, atoms: atoms, event: .timeout)
        XCTAssertTrue(timedOut.contains(.complete(dragId: 5, outcome: .cancelled)))
        XCTAssertTrue(state.isIdle)

        // 4. Escape, SelectionClear, OriginWindowClosed, DisplayLost, Shutdown all cancel cleanly.
        let cases: [(M.DragId, M.Event, Bool)] = [
            (6, .escapePressed, true),
            (7, .selectionClear, true),
            (8, .originWindowClosed(window: 10), true),
            (9, .displayLost, false),
            (10, .shutdown, true),
        ]
        for (id, ev, expectFlush) in cases {
            _ = M.step(&state, atoms: atoms, event: Self.start(id, ops: .copy, offers: [M.Offer(atom: Self.atomTextUtf8, bytes: [0x78])], maxDirect: 1024))
            let fx = M.step(&state, atoms: atoms, event: ev)
            let expected: DragOutcome = ev == .escapePressed ? .escaped : .cancelled
            XCTAssertTrue(fx.contains(.complete(dragId: id, outcome: expected)), "\(ev)")
            XCTAssertEqual(fx.contains(.flush), expectFlush, "\(ev)")
            XCTAssertTrue(state.isIdle)
        }

        // Timeout while dragging and a foreign origin close are ignored.
        _ = M.step(&state, atoms: atoms, event: Self.start(11, ops: .copy, offers: fileA, maxDirect: 1024))
        XCTAssertTrue(M.step(&state, atoms: atoms, event: .timeout).isEmpty)
        XCTAssertTrue(M.step(&state, atoms: atoms, event: .originWindowClosed(window: 99)).isEmpty)
        // Restarting mid-drag cancels the old session first; empty offers cancel immediately.
        let restart = M.step(&state, atoms: atoms, event: Self.start(12, ops: .copy, offers: [], maxDirect: 1024))
        XCTAssertEqual(restart, [.ungrabAndHideIcon, .complete(dragId: 11, outcome: .cancelled), .flush, .complete(dragId: 12, outcome: .cancelled)])
        XCTAssertTrue(state.isIdle)
    }

    func testX11IconPrepScalesHotspotPremultipliesBgraAndSelectsVisual() {
        let bgra = X11XdndIcon.rgbaToPremultipliedBGRA([255, 128, 0, 128, 10, 20, 30, 255])
        XCTAssertEqual(Array(bgra[0..<4]), [0, 64, 128, 128])
        XCTAssertEqual(Array(bgra[4..<8]), [30, 20, 10, 255])

        let pixels = Data(Array(repeating: [UInt8]([255, 0, 0, 255]), count: 800).flatMap { $0 })
        let img = DragImage(width: 40, height: 20, rgba: pixels).size(20, 10).hotspot(5, 4)
        let prepared = X11XdndIcon.prepare(image: img, bounds: .fromXYWH(0, 0, 100, 40), press: Vec2(50, 20), windowScale: 2)
        XCTAssertEqual(prepared?.width, 40)
        XCTAssertEqual(prepared?.height, 20)
        XCTAssertEqual(prepared?.hotspot.x, 10)
        XCTAssertEqual(prepared?.hotspot.y, 8)

        // Pointer placement centers the frame under the press -> hotspot at icon center.
        let centered = X11XdndIcon.prepare(image: DragImage(width: 40, height: 20, rgba: pixels),
                                           bounds: .fromXYWH(0, 0, 100, 40), press: Vec2(50, 20), windowScale: 2)
        XCTAssertEqual(centered?.hotspot.x, 20)
        XCTAssertEqual(centered?.hotspot.y, 10)
        // Empty / oversized images are rejected.
        XCTAssertNil(X11XdndIcon.prepare(image: DragImage(width: 0, height: 0, rgba: Data()), bounds: .fromXYWH(0, 0, 1, 1), press: .zero, windowScale: 1))
        XCTAssertNil(X11XdndIcon.prepare(image: DragImage(width: 4096, height: 1, rgba: Data(count: 4096 * 4)), bounds: .fromXYWH(0, 0, 1, 1), press: .zero, windowScale: 1))

        let visuals = [
            X11XdndIcon.VisualCandidate(visualId: 1, depth: 24, trueColor: true, rgbMasks: (0xFF0000, 0xFF00, 0xFF)),
            X11XdndIcon.VisualCandidate(visualId: 2, depth: 32, trueColor: true, rgbMasks: (0xFF0000, 0xFF00, 0xFF)),
        ]
        XCTAssertEqual(X11XdndIcon.chooseDragVisual(lsbFirst: true, visuals: visuals, rootVisual: 1)?.visualId, 2)
        XCTAssertEqual(X11XdndIcon.chooseDragVisual(lsbFirst: true, visuals: visuals, rootVisual: 1)?.depth, 32)
        XCTAssertEqual(X11XdndIcon.chooseDragVisual(lsbFirst: true, visuals: Array(visuals[..<1]), rootVisual: 1)?.visualId, 1)
        XCTAssertEqual(X11XdndIcon.chooseDragVisual(lsbFirst: true, visuals: Array(visuals[..<1]), rootVisual: 1)?.depth, 24)
        XCTAssertNil(X11XdndIcon.chooseDragVisual(lsbFirst: false, visuals: visuals, rootVisual: 1))

        // Window placement and PutImage banding.
        let origin = X11XdndIcon.windowOrigin(rootX: -32760, rootY: 100, hotspot: (x: 20, y: 10))
        XCTAssertEqual(origin.x, Int16.min)
        XCTAssertEqual(origin.y, 90)
        let moved = X11XdndIcon.movePosition(rootX: 5, rootY: 6, hotspot: (x: 10, y: 1))
        XCTAssertEqual(moved.x, -5)
        XCTAssertEqual(moved.y, 5)
        let bands = X11XdndIcon.putImageBands(width: 40, height: 20, maximumRequestBytes: 24 + 160 * 6)
        XCTAssertEqual(bands.map { $0.rows }, [6, 6, 6, 2])
        XCTAssertEqual(bands.map { $0.rowY }, [0, 6, 12, 18])
        XCTAssertTrue(X11XdndIcon.putImageBands(width: 40, height: 20, maximumRequestBytes: 100).isEmpty)
    }
}
