#if os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("File drag modifier changes on Linux")
struct WaylandDragModifierTests {
    private struct Move: Equatable {
        let id: FileDragId?
        let point: Vec2
        let operation: DragOperation?
        let allowed: DragOperations
        let mods: Mods
    }

    @Test func stationaryDragKeepsItsPointIdentityAndSourceSelection() throws {
        let point = Vec2(40, 40)
        let shift = Mods(shift: true)
        let allowed: DragOperations = [.copy, .move]
        let rt = Runtime<[Move]>(state: [], viewport: Vec2(100, 100)) { _, _ in
            el().sizeFull().onDropFiles { _, _, _ in }
                .dropFeedback { _ in DropFeedback.none().withAccepted(allowed) }
                .onDropMove { state, event, tx in
                    state.append(Move(id: tx.dragId(), point: Vec2(event.x, event.y),
                                      operation: tx.dropOperation(), allowed: tx.dragOperations(), mods: tx.dragMods()))
                }
        }
        _ = rt.frame(at: 0)
        #expect(!rt.dispatchLinuxModifiers(shift, refreshDrag: true, at: 0.01))
        let meta = FileDragMeta(mods: .none, allowed: allowed, selected: .move)
        rt.dragPayload(.paths([URL(fileURLWithPath: "/tmp/file")]), at: point, meta: meta, at: 0.02)
        _ = rt.frame(at: 0.03)
        let id = try #require(rt.state.first?.id)
        #expect(rt.state == [Move(id: id, point: point, operation: .move, allowed: allowed, mods: .none)])
        #expect(!rt.dispatchLinuxModifiers(shift, refreshDrag: false, at: 0.04))
        #expect(rt.dispatchLinuxModifiers(shift, refreshDrag: true, at: 0.05))
        #expect(!rt.dispatchLinuxModifiers(shift, refreshDrag: true, at: 0.06))
        _ = rt.frame(at: 0.07)
        #expect(rt.state.count == 2)
        #expect(rt.state.last == Move(id: id, point: point, operation: .move, allowed: allowed, mods: shift))
        rt.dragFilesLeave(at: 0.08)
        #expect(!rt.dispatchLinuxModifiers(.none, refreshDrag: true, at: 0.09))
    }
}
#endif
