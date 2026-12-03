import Foundation
import RuneMotion
import XCTest
@testable import Rune

// Upstream 08dee131e `runtime/drop_feedback_tests.rs`
// (`file_drag_id_is_monotonic_matches_drop_info_and_is_none_outside_drag`,
// `on_file_drag_never_duplicates_works_without_targets_and_supports_window_spec_closures`) and
// `el/tx/cold_tests.rs` (`drag_context_stays_inline`'s `drag_id` default).
final class Sync3355RuntimeDragDropFileDragIdTests: XCTestCase {
    struct Ev: Equatable, CustomStringConvertible {
        var name: String
        var id: FileDragId?
        init(_ name: String, _ id: FileDragId?) { self.name = name; self.id = id }
        var description: String { "(\(name), \(id.map { String($0.raw()) } ?? "nil"))" }
    }

    struct Seen {
        var events: [Ev] = []
    }

    private func names(_ events: [Ev]) -> [String] { events.map(\.name) }

    private func makeSeenRuntime() -> Runtime<Seen> {
        let rt = Runtime<Seen>(
            state: Seen(),
            viewport: Vec2(200, 200),
            view: { _, _ in
                el()
                    .key("root")
                    .w(200)
                    .h(200)
                    .child(
                        el()
                            .key("zone-a")
                            .absolute(x: 0, y: 0)
                            .w(200)
                            .h(100)
                            .onPointerDown { s, _, tx in s.events.append(Ev("press", tx.dragId())) }
                            .onDropFiles { s, _, tx in s.events.append(Ev("drop-a", tx.dragId())) }
                            .acceptsExtensions(["png"])
                            .onDropHover { s, over, tx in s.events.append(Ev(over ? "hover-a-on" : "hover-a-off", tx.dragId())) }
                            .onDropRejected { s, _, tx in s.events.append(Ev("reject-a", tx.dragId())) }
                    )
                    .child(
                        el()
                            .key("zone-b")
                            .absolute(x: 0, y: 100)
                            .w(200)
                            .h(100)
                            .onDropFiles { s, _, tx in s.events.append(Ev("drop-b", tx.dragId())) }
                            .onDropFileHandles { s, _, tx in s.events.append(Ev("handles-b", tx.dragId())) }
                            .onDropHover { s, over, tx in s.events.append(Ev(over ? "hover-b-on" : "hover-b-off", tx.dragId())) }
                    )
            }
        )
        rt.onFileDrag = { s, active, tx in
            s.events.append(Ev(active ? "win-enter" : "win-leave", tx.dragId()))
        }
        return rt
    }

    func testFileDragIdIsMonotonicAndNoneOutsideDrag() throws {
        XCTAssertNil(Tx().dragId())

        let rt = makeSeenRuntime()
        _ = rt.frame(at: 0.0)

        // A non-drop handler sees nil.
        rt.pointerDown(at: Vec2(20, 20), button: .primary, at: 0.01)
        _ = rt.frame(at: 0.016)
        XCTAssertEqual(rt.state.events, [Ev("press", nil)])
        rt.state.events.removeAll()

        // Drag 1: enter -> move across targets -> leave.
        let all: DragOperations = [.copy, .move, .link]
        let mixed = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.txt")]
        rt.dragFiles(mixed, at: Vec2(40, 40), mods: .none, allowed: all, at: 0.02)
        _ = rt.frame(at: 0.032)
        let ev1 = rt.state.events
        rt.state.events.removeAll()
        let id1 = try XCTUnwrap(ev1.first?.id, "win-enter has drag_id")
        XCTAssertGreaterThanOrEqual(id1.raw(), 1)
        XCTAssertEqual(ev1, [Ev("win-enter", id1), Ev("hover-a-on", id1)], "the window hears the drag before element hovers")
        XCTAssertEqual(rt.fileDragId, id1)

        // Moving onto zone-b keeps the id and does not repeat win-enter.
        XCTAssertTrue(rt.dragFilesTo(Vec2(50, 150), mods: .none, allowed: all, at: 0.04))
        _ = rt.frame(at: 0.048)
        XCTAssertEqual(rt.state.events, [Ev("hover-a-off", nil), Ev("hover-b-on", id1)])
        XCTAssertEqual(rt.fileDragId, id1)
        rt.state.events.removeAll()

        rt.dragFilesLeave(at: 0.05)
        _ = rt.frame(at: 0.064)
        XCTAssertEqual(rt.state.events, [Ev("hover-b-off", nil), Ev("win-leave", nil)])
        XCTAssertNil(rt.fileDragId)
        rt.state.events.removeAll()

        // Drag 2: enter -> drop on zone-a (mixed accepted + rejected).
        rt.dragFiles(mixed, at: Vec2(40, 40), mods: .none, allowed: all, at: 0.07)
        _ = rt.frame(at: 0.08)
        let id2 = try XCTUnwrap(rt.state.events.first?.id, "drag 2 has drag_id")
        XCTAssertEqual(rt.state.events.first?.name, "win-enter")
        XCTAssertTrue(id2 > id1 && id2.raw() > id1.raw(), "drag ids must increase monotonically")
        rt.state.events.removeAll()

        rt.dropFiles(mixed, at: Vec2(40, 40), mods: .none, allowed: all, operation: nil, at: 0.09)
        _ = rt.frame(at: 0.096)
        XCTAssertEqual(rt.state.events, [Ev("hover-a-off", nil), Ev("drop-a", id2), Ev("reject-a", id2), Ev("win-leave", nil)])
        rt.state.events.removeAll()

        // Drag 3: a direct drop without a prior enter still gets a fresh monotonic id and fires
        // no unpaired win-leave.
        rt.dropFiles([URL(fileURLWithPath: "/tmp/c.png")], at: Vec2(40, 40), mods: .none, allowed: .copy, operation: nil, at: 0.1)
        _ = rt.frame(at: 0.112)
        XCTAssertEqual(rt.state.events.count, 1)
        XCTAssertEqual(rt.state.events.first?.name, "drop-a")
        let id3 = try XCTUnwrap(rt.state.events.first?.id, "direct drop gets drag_id")
        XCTAssertTrue(id3 > id2 && id3.raw() > id2.raw())
        rt.state.events.removeAll()

        // A direct handle drop does the same through the cross-target path.
        rt.dropFileHandles([RuneFileHandle.fromBytes(name: "d.png", bytes: Data("d".utf8))], at: Vec2(40, 150), at: 0.12)
        _ = rt.frame(at: 0.128)
        XCTAssertEqual(rt.state.events.count, 1)
        XCTAssertEqual(rt.state.events.first?.name, "handles-b")
        let id4 = try XCTUnwrap(rt.state.events.first?.id)
        XCTAssertGreaterThan(id4, id3)
    }

    struct Transition: Equatable {
        var active: Bool
        var id: FileDragId?
        var paths: Int
        var mods: Mods
        var operations: DragOperations
    }

    struct WindowState {
        var transitions: [Transition] = []
    }

    func testOnFileDragNeverDuplicatesAndWorksWithoutTargets() throws {
        final class Captured: @unchecked Sendable { var values: [Bool] = [] }
        let captured = Captured()
        let rt = Runtime<WindowState>(
            state: WindowState(),
            viewport: Vec2(200, 200),
            view: { _, _ in el().key("empty").w(200).h(200) }
        )
        rt.onFileDrag = { s, active, tx in
            captured.values.append(active)
            s.transitions.append(Transition(
                active: active,
                id: tx.dragId(),
                paths: tx.dragPaths().count,
                mods: tx.dragMods(),
                operations: tx.dragOperations()
            ))
        }
        _ = rt.frame(at: 0.0)

        // The window hook alone counts as a drop target (Wayland lazy binding).
        XCTAssertTrue(rt.hasDropTargets())

        // An extra leave before any drag fires nothing.
        rt.dragFilesLeave(at: 0.01)
        _ = rt.frame(at: 0.016)
        XCTAssertTrue(rt.state.transitions.isEmpty)

        // Enter, duplicate enter while active, move, then leave + duplicate leave.
        var shift = Mods.none
        shift.shift = true
        let all: DragOperations = [.copy, .move, .link]
        let two = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b.txt")]
        rt.dragFiles(two, at: Vec2(10, 10), mods: shift, allowed: all, at: 0.02)
        _ = rt.frame(at: 0.032)
        rt.dragFiles(two, at: Vec2(20, 20), mods: shift, allowed: all, at: 0.04)
        _ = rt.frame(at: 0.048)
        _ = rt.dragFilesTo(Vec2(30, 30), mods: shift, allowed: all, at: 0.05)
        _ = rt.frame(at: 0.064)
        XCTAssertEqual(rt.state.transitions.count, 1, "no duplicate true")
        let firstId = try XCTUnwrap(rt.state.transitions.first?.id, "enter drag_id")
        XCTAssertEqual(rt.state.transitions[0], Transition(active: true, id: firstId, paths: 2, mods: shift, operations: all))

        rt.dragFilesLeave(at: 0.07)
        rt.dragFilesLeave(at: 0.071)
        _ = rt.frame(at: 0.08)
        rt.dragFilesLeave(at: 0.09)
        _ = rt.frame(at: 0.096)
        XCTAssertEqual(rt.state.transitions.count, 2, "no duplicate false")
        XCTAssertEqual(rt.state.transitions[1], Transition(active: false, id: nil, paths: 0, mods: .none, operations: []))

        // Dropping on empty space with no drop targets still balances `true` with `false`.
        rt.dragFiles([URL(fileURLWithPath: "/tmp/c.txt")], at: Vec2(50, 50), at: 0.1)
        _ = rt.frame(at: 0.112)
        rt.dropFiles([URL(fileURLWithPath: "/tmp/c.txt")], at: Vec2(50, 50), at: 0.12)
        _ = rt.frame(at: 0.128)
        XCTAssertEqual(rt.state.transitions.count, 4)
        let secondId = try XCTUnwrap(rt.state.transitions[2].id, "second drag_id")
        XCTAssertGreaterThan(secondId, firstId)
        XCTAssertTrue(rt.state.transitions[2].active && !rt.state.transitions[3].active)
        XCTAssertEqual(rt.state.transitions[2].mods, .none, "a plain drag carries the copy-default meta")
        XCTAssertEqual(rt.state.transitions[2].operations, .copy)
        XCTAssertEqual(captured.values, [true, false, true, false])
    }

    func testFileDragIdOrderingAndRaw() {
        let a = FileDragId(nonZero: 1)!
        let b = FileDragId(nonZero: 2)!
        XCTAssertNil(FileDragId(nonZero: 0))
        XCTAssertLessThan(a, b)
        XCTAssertEqual(b.raw(), 2)
        var session = FileDragSessionState<Int>()
        XCTAssertEqual(session.allocId().raw(), 1)
        XCTAssertEqual(session.allocId().raw(), 2)
    }
}
