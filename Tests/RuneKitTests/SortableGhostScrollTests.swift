#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable drag previews and scroll sync")
struct SortableGhostScrollTests {
    enum Overlay { case inline, split, cached, layered }
    enum Host { case embedded, external, unscrolled }
    enum Preview { case original, compact, lazy }

    final class Counts {
        var builds = 0
        var lazy = 0
        weak var measure: SortableMeasure?
    }

    struct Model {
        var sortable = SortableState().autoScroll(.disabled())
        var order = (0..<16).map { "r\($0)" }
        var moves: [SortableMove] = []
        var presentation = SortableDragPresentation.ghost(opacity: 0.85)
        var host = Host.embedded
        var overlay = Overlay.inline
        var preview = Preview.original
        var virtual = false
        var lockX = false
        var clamp = false
        var gap: Float = 4
        var height: Float = 36
        var origin: Vec2?
        var width: Float = 180
        let counts = Counts()

        func item(_ id: String) -> SortableItem<Self> {
            let base = SortableItem<Self>(id, id, el().wFull().h(height).child(text(id)))
            switch preview {
            case .original: return base
            case .compact: return base.ghost(el().key("chip").size(120, 28))
            case .lazy:
                let counts = counts
                return base.ghostWith {
                    counts.lazy += 1
                    return el().key("lazy").size(95, 22)
                }
            }
        }

        func view() -> El<Self> {
            counts.builds += 1
            counts.measure = SortableMeasure.forList("wheel")
            let kit = Kit.neutral(dark: true)
            var list = SortableList<Self>("wheel")
                .state(sortable, \.sortable).gap(gap).dragPresentation(presentation)
                .ghostLockX(lockX).ghostClampToViewport(clamp)
                .onMoveTx { state, move, tx in
                    applySingleMove(&state.order, from: move.fromIndex, to: move.toIndex)
                    state.moves.append(move)
                    tx.instant()
                }
            if virtual {
                list = list.virtualRows(order.count, height, id: { $0.order[$1] }, build: { $0.item($0.order[$1]) })
                    .virtualRowsVersion(moves.count).virtualOverscan(0, 0)
            } else { list = list.items(order.map(item)) }
            switch host {
            case .embedded: list = list.scrollable(true)
            case .external: list = list.scrollViewportKey("ext-vp")
            case .unscrolled: list = list.scrollable(false)
            }
            var layer: [El<Self>] = []
            var body: El<Self>
            switch overlay {
            case .inline: body = list.build(kit)
            case .split:
                let split = list.buildWithGhost(kit)
                body = split.list
                if let ghost = split.ghost { layer.append(ghost) }
            case .cached:
                body = list.inlineGhost(false).build(kit)
                if let ghost = SortableList<Self>("wheel").state(sortable, \.sortable).buildGhost(kit) {
                    layer.append(ghost)
                }
            case .layered: body = list.buildLayered(kit, layer: &layer)
            }
            if host == .external {
                let viewport = col().key("ext-vp").sizeFull().scroll(ScrollSpec()).child(body)
                body = watchScrollViewport(viewport, listKey: "wheel")
            }
            if let origin {
                body = el().pin(top: origin.y, bottom: 10, left: origin.x).w(width).child(body)
            }
            var output: El<Self> = col().sizeFull().child(body)
            if overlay == .split {
                let pane: El<Self> = el().key("above").absolute(x: 10, y: 8).size(260, 220)
                output = output.child(watchGhostHost(pane, listKey: "wheel").children(layer))
            } else { output = output.children(layer) }
            return output
        }
    }

    final class Driver {
        let rt: Runtime<Model>
        var time = 0.0
        var state: Model { rt.state }

        init(_ model: Model, viewport: Vec2 = Vec2(240, 160)) {
            rt = Runtime(state: model, viewport: viewport) { model, _ in model.view() }
            rt.frame(at: time)
            frames()
        }

        func frames(_ count: Int = 3) {
            for _ in 0..<count { time += 1 / 60; rt.frame(at: time) }
        }

        func rect(_ key: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> [Float] {
            try #require(rt.element(byKey: key)?.rect, sourceLocation: sourceLocation)
        }

        func slot(_ index: Int) throws -> [Float] { try rect(itemKey("wheel", "r\(index)")) }
        var preview: ElementInfo? { rt.element(byKey: dragGhostKey("wheel")) }
        func ghost() throws -> [Float] { try rect(dragGhostKey("wheel")) }

        func begin(_ index: Int = 0, to point: Vec2 = Vec2(20, 78)) throws {
            let source = try slot(index)
            let start = Vec2(source[0] + 20, source[1] + source[3] * 0.5)
            rt.pointerMove(to: start, at: time)
            rt.pointerDown(at: start, at: time)
            move(point)
        }
        func move(_ at: Vec2) { rt.pointerMove(to: at, at: time); frames() }
        func release(_ at: Vec2 = Vec2(20, 78)) { rt.pointerUp(at: at, at: time); frames() }
        func wheel(_ event: WheelEvent) { rt.wheel(event, at: Vec2(20, 78), now: time); frames(1) }
    }

    @Test func stationaryPointerRetargetsAfterWheelNotchAndTrackpad() throws {
        for (presentation, notch, trackpad) in [
            (SortableDragPresentation.lift, false, false), (.lift, true, false),
            (.ghost(), false, true), (.indicator, true, false)
        ] {
            let d = Driver(Model(presentation: presentation))
            try d.begin()
            #expect(d.state.sortable.target?.index == 1)
            if trackpad {
                d.wheel(WheelEvent(dy: -100).phase(.began).precise(true))
                d.wheel(WheelEvent(dy: -100).phase(.moved).precise(true))
                d.wheel(WheelEvent(dy: 0).phase(.ended).precise(true))
            } else { d.wheel(WheelEvent(dy: -200).notch(notch)) }
            d.frames(45)
            #expect(d.state.sortable.target == SortableTarget(group: nil, index: 6, gap: 7, onHeader: false))
            if presentation == .lift {
                let path = try #require(d.rt.element(byKey: itemKey("wheel", "r0"))?.path)
                let lifted = try #require(d.rt.elements().first { $0.path.hasPrefix(path + "/") && $0.key == "inner" })
                #expect(abs(lifted.rect[1] - 60) < 1.5)
            }
            d.release()
            #expect(d.state.moves.map(\.toIndex) == [6])
            #expect(d.state.order[6] == "r0")
        }
    }

    @Test func stationaryGhostStaysGluedOnScrolledFrameInAppOwnedViewport() throws {
        let d = Driver(Model(host: .external))
        try d.begin()
        let before = try d.ghost()
        #expect(d.state.sortable.target?.index == 1)
        d.wheel(WheelEvent(dy: -200))
        let sameFrame = try d.ghost()
        #expect(abs(sameFrame[1] - before[1]) < 1)
        d.frames(12)
        let settled = try d.ghost()
        #expect(abs(settled[1] - before[1]) < 1)
        #expect(d.state.sortable.target?.index == 6)
        d.release()
        #expect(d.state.moves.map(\.toIndex) == [6])
    }

    @Test func scrolledBeyondOverscanRecomputesGapAndKeepsSourcePreview() throws {
        for presentation in [SortableDragPresentation.ghost(), .lift] {
            let d = Driver(Model(order: (0..<120).map { "r\($0)" }, presentation: presentation,
                                 preview: .compact, virtual: true, height: 32))
            try d.begin()
            #expect(d.state.sortable.target?.index == 1)
            d.wheel(WheelEvent(dy: -1080))
            d.frames(10)
            #expect(d.rt.element(byKey: itemKey("wheel", "r0")) == nil)
            #expect(d.state.sortable.target == SortableTarget(group: nil, index: 31, gap: 32, onHeader: false))
            let rect = try d.ghost()
            if presentation == .lift {
                #expect(rect[3] == 32)
            } else {
                #expect(rect[2] == 120)
                #expect(rect[3] == 28)
                #expect(d.rt.element(byKey: "chip") != nil)
            }
            d.release()
            #expect(d.state.moves.map(\.toIndex) == [31])
            #expect(d.state.order[31] == "r0")
            #expect(d.preview == nil)
        }
    }

    @Test func idleWheelDoesNotRebuildTheViewOrRequestDragRefresh() throws {
        let d = Driver(Model(presentation: .lift))
        let counts = d.state.counts
        let measure = try #require(counts.measure)
        for _ in 0..<2 {
            let before = counts.builds
            d.wheel(WheelEvent(dy: -120))
            d.frames(18)
            #expect(counts.builds == before)
            #expect(!measure.isPointerDragging)
            #expect(!measure.scrollResyncPending)
            #expect(d.rt.wakeDeadline() == nil)
            d.wheel(WheelEvent(dy: 120))
            d.frames(18)
            try d.begin()
            #expect(measure.isPointerDragging)
            d.release()
            d.frames(18)
            #expect(!measure.isPointerDragging)
            #expect(!measure.scrollResyncPending)
        }
    }

    @Test func compactAndLazyGhostUseTheirOwnMeasuredSize() throws {
        for virtual in [false, true] {
            for style in [Preview.original, .compact, .lazy] {
                let d = Driver(Model(preview: style, virtual: virtual, height: 60))
                #expect(d.state.counts.lazy == 0)
                try d.begin()
                let r = try d.ghost()
                switch style {
                case .original: #expect(r[2] == 240 && r[3] == 60)
                case .compact: #expect(r[2] == 120 && r[3] == 28)
                case .lazy:
                    #expect(d.state.counts.lazy > 0)
                    #expect(r[2] == 95 && r[3] == 22)
                }
                d.release()
                #expect(d.preview == nil)
            }
        }
    }

    @Test func detachedPreviewsUseHostCoordinatesOutsideClips() throws {
        for virtual in [false, true] {
            for overlay in [Overlay.split, .cached, .layered] {
                let d = Driver(Model(host: .external, overlay: overlay, preview: .compact, virtual: virtual))
                #expect(d.preview == nil)
                try d.begin()
                let p = try #require(d.preview)
                #expect(!p.path.contains("ext-vp"))
                #expect(p.rect[2] == 120 && p.rect[3] == 28)
                #expect(abs(p.rect[0]) < 1 && abs(p.rect[1] - 60) < 1)
                #expect(abs(p.layerOpacity - 0.85) < 0.001)
                d.wheel(WheelEvent(dy: -200))
                d.frames(5)
                let after = try d.ghost()
                #expect(abs(after[1] - 60) < 1)
                d.release()
                #expect(d.preview == nil)
                #expect(d.state.moves.map(\.toIndex) == [6])
            }
        }
    }

    @Test func lockAndClampTrackViewportMovesAndResizeWithoutPointerMovement() throws {
        let d = Driver(Model(lockX: true, clamp: true, height: 32, origin: Vec2(40, 30)),
                       viewport: Vec2(400, 180))
        let end = Vec2(320, 260)
        try d.begin(to: end)
        let initial = try d.ghost()
        #expect(abs(initial[0] - 40) < 0.5)
        #expect(abs(initial[1] - 138) < 0.5)
        d.rt.setViewport(Vec2(400, 130))
        d.frames(5)
        let shrunk = try d.ghost()
        #expect(abs(shrunk[1] - 88) < 0.5)
        d.rt.update(at: d.time) { state, tx in
            state.origin = Vec2(90, 60)
            state.width = 120
            tx.instant()
        }
        d.rt.setViewport(Vec2(400, 160))
        d.frames(5)
        let moved = try d.ghost()
        #expect(abs(moved[0] - 90) < 0.5)
        #expect(abs(moved[1] - 118) < 0.5)
        let top = Vec2(2, 5)
        d.move(top)
        let upper = try d.ghost()
        #expect(abs(upper[0] - 90) < 0.5 && abs(upper[1] - 60) < 0.5)
        d.release(top)
    }

    @Test func clampingUsesListWhenUnscrolledAndMeasuresCustomPreview() throws {
        let d = Driver(Model(order: ["r0", "r1", "r2"], host: .unscrolled, preview: .lazy, clamp: true,
                             height: 32, origin: Vec2(40, 30)), viewport: Vec2(400, 300))
        try d.begin(to: Vec2(350, 299))
        let list = try d.rect("wheel"), preview = try d.ghost()
        #expect(abs(preview[0] + preview[2] - list[0] - list[2]) < 0.5)
        #expect(abs(preview[1] + preview[3] - list[1] - list[3]) < 0.5)
        #expect(preview[2] == 95 && preview[3] == 22)
        d.release(Vec2(350, 299))
    }
}
#endif
