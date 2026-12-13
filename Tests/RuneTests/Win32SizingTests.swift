import RuneMotion
import Testing
@testable import Rune

@Suite("Win32 sizing and caption hit tests")
struct Win32SizingTests {
    @Test func everySizingEdgeKeepsTheOppositeCornerAndPhysicalClientLimits() throws {
        let edges: [Win32AspectRatio.SizingEdge] = [
            .left, .right, .top, .topLeft, .topRight, .bottom, .bottomLeft, .bottomRight
        ]
        for (index, edge) in edges.enumerated() {
            let code = UInt32(index + 1)
            #expect(Win32AspectRatio.SizingEdge.fromWmsz(code) == edge)
            for width: Int32 in [1, 159, 181, 640, 1279, 2240] {
                for height: Int32 in [1, 252, 444, 1024] {
                    let proposed: [Int32] = [-400, -12, -400 + width + 16, -12 + height + 38]
                    var adjusted = proposed
                    Win32AspectRatio.adjustNativeSizingRect(&adjusted, code, 16, 38, 16, 9, 160, 90, 1280, 720)
                    let w = adjusted[2] - adjusted[0] - 16
                    let h = adjusted[3] - adjusted[1] - 38
                    #expect((160...1280).contains(w) && (90...720).contains(h))
                    #expect(abs(w * 9 - h * 16) <= 12)
                    let fixedX = [.left, .topLeft, .bottomLeft].contains(edge) ? 2 : 0
                    let fixedY = [.top, .topLeft, .topRight].contains(edge) ? 3 : 1
                    #expect(adjusted[fixedX] == proposed[fixedX])
                    #expect(adjusted[fixedY] == proposed[fixedY])
                }
            }
        }
    }

    @Test func invalidAndUnrepresentableSizingRequests() {
        let old: [Int32] = [-10, -20, 800, 600]
        var box = old
        for invalid in [Float.nan, -.infinity, .infinity, 0, -1] {
            Win32AspectRatio.adjustNativeSizingRect(&box, 2, 16, 32, invalid, 9, 1, 1, 0, 0)
            #expect(box == old)
        }
        for code: UInt32 in [0, 9, .max] {
            Win32AspectRatio.adjustNativeSizingRect(&box, code, 16, 32, 16, 9, 1, 1, 0, 0)
            #expect(box == old)
        }
        Win32AspectRatio.adjustNativeSizingRect(nil, 2, 16, 32, 16, 9, 1, 1, 0, 0)
        Win32AspectRatio.adjustNativeSizingRect(&box, 2, 0, 0, 16, 9, 1, 1, 0, 90)
        #expect(box == [-10, -20, 150, 70])
        let limit = Win32AspectRatio.adjustSizingRect(rect: [0, 0, .max, .max], edge: .bottom,
            chrome: (16, 38), ratio: (.greatestFiniteMagnitude, .leastNonzeroMagnitude))
        #expect(limit[2] == .max && limit[3] == .max)
        let incompatible = Win32AspectRatio.adjustSizingRect(rect: old, edge: .bottomRight,
            chrome: (12, 32), ratio: (100, 1), minContent: (200, 200), maxContent: (300, 300))
        #expect(incompatible == [-10, -20, 302, 212])
    }

    @Test func outerPlacementPreservesAtomicMoveAndSizeFlags() {
        let current: [Int32] = [150, 300, 1200, 900]
        let base = Win32Placement.swpNoZOrder | Win32Placement.swpNoActivate | Win32Placement.swpNoOwnerZOrder
        let move = Win32Placement.planOuterFrame(current: current, position: (200, 200), size: (800, 600), scale: 1.5)
        #expect([move.x, move.y, move.cx, move.cy] == [300, 300, 1200, 900])
        #expect(move.flags == base | Win32Placement.swpNoSize)
        let size = Win32Placement.planOuterFrame(current: current, position: (100, 200), size: (1000, 700), scale: 1.5)
        #expect([size.x, size.y, size.cx, size.cy] == [150, 300, 1500, 1050])
        #expect(size.flags == base | Win32Placement.swpNoMove)
        let both = Win32Placement.planOuterFrame(current: current, position: (-50, 120), size: (600, 400), scale: 1.5)
        #expect([both.x, both.y, both.cx, both.cy] == [-75, 180, 900, 600])
        #expect(both.flags == base)
        let same = Win32Placement.planOuterFrame(current: current, position: (100, 200), size: (800, 600), scale: 1.5)
        #expect(same.flags == base | Win32Placement.swpNoMove | Win32Placement.swpNoSize)
        let tiny = Win32Placement.planOuterFrame(current: current, position: (10, 20), size: (0.1, 0.2), scale: 0)
        #expect([tiny.x, tiny.y, tiny.cx, tiny.cy] == [10, 20, 1, 1])
    }

    @Test func explicitOriginUsesTheDestinationWorkAreaAndSaturatesPhysicalDimensions() {
        let current: [Int32] = [100, 100, 400, 300]
        func place(x: Int32, y: Int32, width: Int32, height: Int32, monitor: Int32) -> [Int32] {
            let plan = Win32Placement.planWindowPosWithOrigin(
                current: current, origin: (x, y), outer: (width, height), minOuter: (1, 1),
                center: false, visible: [monitor, 0, 1920, 1040], anchor: .bottomRight)
            return [plan.x, plan.y, plan.cx, plan.cy]
        }
        #expect(place(x: 1600, y: 800, width: 800, height: 600, monitor: 0) == [1120, 440, 800, 600])
        #expect(place(x: -1200, y: 120, width: 600, height: 400, monitor: -1920) == [-1200, 120, 600, 400])
        let large = Win32Placement.outerSizeForContent(size: (.greatestFiniteMagnitude, .greatestFiniteMagnitude),
            scale: 1.5, borders: .init(left: .max, top: 30, right: 8, bottom: 8))
        #expect(large.0 == .max && large.1 == .max)
        let plan = Win32Placement.planWindowPos(current: [0, 0, .max, .max], outer: (.max, .max),
            minOuter: (1, 1), center: false, visible: [0, 0, .max, .max], anchor: .bottom)
        #expect(plan.cx == .max && plan.cy == .max)
    }

    private struct State {
        var note = TextEdit()
        var modal = false
        var zoom: Float = 1
    }

    private func hasCaption(_ hits: [Win32DragHit], _ x: Float, _ y: Float) -> Bool {
        hits.first { x >= $0.rect.x && y >= $0.rect.y && x < $0.rect.z && y < $0.rect.w }?.drag == true
    }

    @Test(arguments: [false, true])
    func captionMaskExcludesClientsTracksZoomAndSuppressesModalAndFullscreen(gpu: Bool) throws {
        let runtime = Runtime(state: State(), viewport: Vec2(1000, 400), pixelScale: 1.5) { s, cx in
            cx.zoom(s.zoom)
            let button: El<State> = el().key("button").size(60, 36).onPress { _, _ in }
            let bar: El<State> = row().key("bar").size(800, 36).windowDrag().children([
                button,
                el().key("nodrag").size(60, 36).noWindowDrag(),
                el().key("badge").size(40, 36).help("Status"),
                textInput(key: "note", \State.note).size(100, 28),
                text("Title").size(60, 36),
                el().key("hover").absolute(x: 500, y: 0).size(60, 36).windowDrag().onHover { _, _, _ in }
            ])
            let top: El<State> = el().key("resize").absolute(x: 0, y: 0).size(800, 6).windowResize(.north)
            let frame: El<State> = col().child(bar).child(top)
            return s.modal ? frame.child(el().key("modal").size(80, 40).modal()) : frame
        }
        func draw(_ t: Double) {
            if gpu { _ = runtime.renderFrame(at: t) } else { _ = runtime.frame(at: t) }
        }
        var sync = Win32DragHitSync()
        draw(0)
        let first = sync.update(runtime)
        let hits = try #require(first)
        for x: Float in [30, 90, 140, 210, 520] {
            #expect(!hasCaption(hits, x, 18))
        }
        #expect(hasCaption(hits, 280, 18))
        #expect(hasCaption(hits, 450, 18))
        #expect(!hasCaption(hits, 450, 2))
        #expect(hasCaption(hits, 450, 6))
        #expect(!hasCaption(hits, 450, 36))
        #expect(sync.update(runtime) == nil)
        runtime.update { s, _ in s.modal = true }
        draw(0.1)
        #expect(sync.update(runtime) == [])
        runtime.update { s, _ in s.modal = false; s.zoom = 1.25 }
        draw(0.2)
        let next = sync.update(runtime)
        let zoomed = try #require(next)
        #expect(!hasCaption(zoomed, 70, 20))
        #expect(hasCaption(zoomed, 450, 40))
        #expect(!hasCaption(zoomed, 650, 40))
        #expect(!hasCaption(zoomed, 450, 50))
        runtime.setFullScreen(true)
        #expect(sync.update(runtime) == [])
        runtime.setFullScreen(false)
        #expect(sync.update(runtime) == zoomed)
    }

    @Test func updateSkipsIdleFramesButIncludesWindowScaleAndVisibleGeometry() {
        var sync = Win32DragHitSync()
        func changed(_ generation: UInt64, _ scale: Float, _ width: Float) -> Bool {
            sync.needsUpdate(commits: 4, dragHitGeneration: generation, zoom: 1, scale: scale,
                             viewport: Vec2(width, 600), suppressed: false)
        }
        #expect(changed(1, 1, 800))
        #expect(!changed(1, 1, 800))
        #expect(changed(1, 1.25, 800))
        #expect(changed(1, 1.25, 799))
        #expect(changed(2, 1.25, 799))
        #expect(!changed(2, 1.25, 799))
    }
}
