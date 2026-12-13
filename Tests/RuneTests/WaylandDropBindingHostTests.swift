#if os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("Wayland window file and text destination lifetime")
@MainActor
struct WaylandDropBindingHostTests {
    private enum Content { case empty, text, source, modal }

    private func runtime(_ initial: Content = .empty) -> Runtime<Content> {
        Runtime(state: initial, viewport: Vec2(200, 100)) { value, _ -> El<Content> in
            var root: El<Content> = el().size(200, 100)
            if value == .text || value == .modal {
                root = root.child(el().key("text").size(70, 25).onDropText { _, _, _ in })
            }
            if value == .source || value == .modal {
                var item = DragItem()
                item.files = [URL(fileURLWithPath: "/tmp/source")]
                root = root.child(el().key("source").size(70, 25).dragOut(item))
            }
            if value == .modal {
                root = root.child(el().key("sheet").absolute(x: 5, y: 5).size(60, 40).modal())
            }
            return root
        }
    }

    @Test func bindOnlyForCommittedTargetsAndRetainDuringGraceAndActiveDrags() {
        var calls: [Bool] = []
        let drop = LinuxWaylandFileDrops { window, enabled in
            #expect(window == 19)
            calls.append(enabled)
            return true
        }
        let rt = runtime()
        func sync(_ time: Double) {
            drop.sync(windowID: 19, runtime: rt, at: time, wall: time)
        }
        func replace(_ content: Content, _ time: Double) {
            rt.update(at: time) { state, tx in state = content; tx.instant() }
            _ = rt.frame(at: time)
            sync(time)
        }
        drop.ready(windowID: 19, runtime: rt, at: 0)
        sync(0)
        _ = rt.frame(at: 0)
        sync(0)
        #expect(calls.isEmpty)
        #expect(!drop.mayUseSDL(windowID: 19))
        replace(.text, 0.5)
        sync(0.6)
        #expect(calls == [true])
        replace(.empty, 1)
        #expect(drop.binding.deadline == 1.5)
        #expect(!drop.mayUseSDL(windowID: 19))
        replace(.source, 1.25)
        #expect(drop.binding.deadline == nil)
        sync(1.5)
        #expect(calls == [true])

        replace(.modal, 2)
        #expect(!rt.hasDropTargets())
        #expect(!rt.hasDragOut())
        #expect(drop.binding.deadline == 2.5)
        rt.activeDragOut = (path: "source", key: "source", onEnd: nil)
        sync(2.25)
        #expect(drop.binding.deadline == nil)
        rt.activeDragOut = nil
        sync(3)
        sync(3.499)
        #expect(calls == [true])
        sync(3.5)
        #expect(calls == [true, false])
        replace(.text, 4)
        #expect(calls == [true, false, true])
        drop.close(windowID: 19, runtime: rt, at: 5)
        drop.close(windowID: 19, runtime: rt, at: 6)
        #expect(calls == [true, false, true, false])
    }

    @Test func treeBeforeReadyAndWindowWideCallbackStillBindOnce() {
        let rt = runtime()
        rt.onFileDrop = { _, _, _ in }
        _ = rt.frame(at: 0)
        var calls: [Bool] = []
        let drop = LinuxWaylandFileDrops { _, on in calls.append(on); return true }
        drop.sync(windowID: 4, runtime: rt, at: 0, wall: 0)
        #expect(calls.isEmpty)
        drop.ready(windowID: 4, runtime: rt, at: 1)
        drop.ready(windowID: 4, runtime: rt, at: 2)
        #expect(calls == [true])
        drop.close(windowID: 4, runtime: rt, at: 3)
        #expect(calls == [true, false])
    }

    @Test func failedRegistrationLeavesSDLFallbackWithoutRetryLoop() {
        let rt = runtime(.source)
        _ = rt.frame(at: 0)
        var calls: [Bool] = []
        let drop = LinuxWaylandFileDrops { _, on in calls.append(on); return false }
        drop.ready(windowID: 53, runtime: rt, at: 0)
        drop.sync(windowID: 53, runtime: rt, at: 0, wall: 0)
        #expect(drop.binding == .unavailable)
        #expect(drop.mayUseSDL(windowID: 53))
        rt.update(at: 1) { state, _ in state = .text }
        _ = rt.frame(at: 1)
        drop.sync(windowID: 53, runtime: rt, at: 1, wall: 1)
        drop.close(windowID: 53, runtime: rt, at: 2)
        #expect(calls == [true])
    }
}
#endif
