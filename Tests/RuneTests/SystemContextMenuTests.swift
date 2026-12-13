import Foundation
import Testing
@testable import Rune

@Suite("Native context menu targets")
struct SystemContextMenuTests {
    private struct State {
        var title = "Open"
        var picked = [String]()
        var removed = false
        var disabled = false
        var mode = 0
    }

    private static func view(_ state: State, _ cx: inout Cx<State>) -> El<State> {
        cx.zoom(2)
        let root: El<State> = col().key("outer").size(160, 110)
            .systemContextMenu({ _ in PopupMenu().item("outer", "Parent") },
                               onAction: { s, id, _ in s.picked.append(id) })
        if state.removed { return root }
        let child: El<State> = el().size(40, 20).key("hit").hit()
        let build = SystemContextMenuBuildHandler { (model: State) in
            let entry = PopupMenu().item("open", model.title)
            switch model.mode {
            case 1: return PopupMenu().submenu("Empty", PopupMenu(entries: [.separator]))
            case 2: return entry.submenu("Duplicate", entry)
            default: return PopupMenu().submenu("File", entry)
            }
        }
        let action = SystemContextMenuActionHandler { (model: inout State, id: String, tx: inout Tx) in
            model.picked.append(model.title + "-" + id)
            tx.liveOnly()
        }
        return root.child(col().key("owner").size(96, 36).rounded(12)
            .disabled(state.disabled).systemContextMenuHandler(build, onAction: action).child(child))
    }

    @Test(arguments: [false, true])
    func mapsWindowPointsAndRevalidatesOnSelection(_ native: Bool) throws {
        let rt = Runtime(state: State(), viewport: Vec2(320, 220), view: Self.view)
        func draw(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        draw(0)
        let owner = try #require(rt.systemContextMenuAt(18, 12))
        #expect(owner.key == "owner")
        #expect(owner.rect == [0, 0, 96, 36])
        #expect(owner.cornerRadius == 12)
        let window = try #require(rt.systemContextMenuAtWindow(36, 24))
        #expect(window.path == owner.path)
        #expect(window.rect == [0, 0, 192, 72])
        #expect(window.cornerRadius == 24)
        #expect(rt.systemContextMenuAt(.nan, 0) == nil && rt.systemContextMenuAt(.infinity, 10) == nil)
        #expect(rt.systemContextMenuAt(160, 0) == nil)
        rt.setPointerMap { _, point in point.x >= 80 ? Vec2(point.x - 80, point.y) : nil }
        #expect(rt.systemContextMenuAtWindow(20, 12) == nil)
        #expect(rt.systemContextMenuAtWindow(98, 12)?.path == owner.path)
        rt.update(at: 0.1) { s, _ in s.title = "Updated" }
        draw(0.1)
        #expect(!rt.invokeSystemContextMenuAction(owner.path, actionID: ""))
        let before = rt.viewCommitCount
        #expect(rt.invokeSystemContextMenuAction(owner.path, actionID: "open"))
        draw(0.2)
        #expect(rt.state.picked == ["Updated-open"])
        #expect(rt.viewCommitCount == before)
        rt.update(at: 0.3) { s, _ in s.disabled = true }
        draw(0.3)
        #expect(rt.systemContextMenuAt(18, 12)?.key == "outer")
        #expect(!rt.invokeSystemContextMenuAction(owner.path, actionID: "open"))
        rt.update(at: 0.4) { s, tx in s.removed = true; tx.instant() }
        draw(0.4)
        #expect(!rt.invokeSystemContextMenuAction(owner.path, actionID: "open"))
    }

    @Test(arguments: [1, 2])
    func refusesEmptyAndInvalidChildMenusWithoutFallingBackToParent(_ mode: Int) {
        let rt = Runtime(state: State(mode: mode), viewport: Vec2(320, 220), view: Self.view)
        _ = rt.frame(at: 0)
        #expect(rt.systemContextMenuAt(18, 12) == nil)
        #expect(rt.systemContextMenuAt(140, 90)?.key == "outer")
    }
}

@Suite("Drop queries and queued IME state")
struct InputEvaluationTests {
    private final class Queries {
        var count = 0
    }

    @Test func queryingFeedbackDoesNotSynthesizeAnotherHover() {
        let counter = Queries()
        let rt = Runtime(state: true, viewport: Vec2(200, 80)) { _, _ -> El<Bool> in
            el().key("drop").sizeFull().onDropFiles { _, _, _ in }
                .dropFeedback { allow, _ in
                    counter.count += 1
                    return allow ? DropFeedback(operation: .copy) : .none()
                }
        }
        _ = rt.frame(at: 0)
        #expect(rt.evaluateDropOperation() == nil)
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/query.txt"))
        _ = rt.receiveFileDrop(.entered([file], at: Vec2(90, 40)), at: 0.01)
        let count = counter.count
        #expect(rt.evaluateDropOperation() == .copy)
        #expect(counter.count == count)
        rt.update(at: 0.02) { value, _ in value = false }
        _ = rt.frame(at: 0.02)
        #expect(rt.evaluateDropOperation() == nil)
        #expect(counter.count > count)
        rt.dragFilesLeave(at: 0.03)
        #expect(rt.evaluateDropOperation() == nil)
    }

    @Test func pendingPastePreservesCompositionOrderingAndEmptyStartDistinction() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 80)) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        rt.inputMachines.hostIme.emptyPreedit = true
        #expect(rt.hasActiveOrQueuedImeComposition() && !rt.hasVisibleOrQueuedImeComposition())
        _ = try #require(rt.queuePasteRequest(nil))
        _ = rt.ime(.preedit(ImePreedit(text: "你")), at: 0.01)
        _ = rt.ime(.select(0..<1), at: 0.02)
        #expect(rt.hasVisibleOrQueuedImeComposition())
        _ = rt.ime(.commit("你"), at: 0.03)
        #expect(!rt.hasActiveOrQueuedImeComposition() && !rt.hasVisibleOrQueuedImeComposition())
        _ = rt.dispatchImeEvent(.preedit("x", cursorUTF8: nil, clauses: []), recordReleaseGuard: false, at: 0.04)
        #expect(rt.hasActiveOrQueuedImeComposition() && rt.hasVisibleOrQueuedImeComposition())
        _ = rt.finishComposition(resetIME: true, at: 0.05)
        #expect(!rt.hasActiveOrQueuedImeComposition())
    }
}
