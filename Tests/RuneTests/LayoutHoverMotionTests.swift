import RuneMotion
import Testing
@testable import Rune

@Suite("Hover during layout motion", .serialized)
struct LayoutHoverMotionTests {
    private struct Rows {
        var growth = false
        var open = false
        var gone = false
        var modal = false
        var tips = false
        var pan: Live<Vec2>?
        var spot: [Bool] = []
        var enters: [Int] = []
        // A positive row number marks arrival. Using 1...12 keeps row zero distinct.
        var changes: [Int] = []
    }

    private static func view(_ state: Rows, _ cx: inout Cx<Rows>) -> El<Rows> {
        var list: El<Rows> = col().key("rows").wFull()
        let cursors: [Cursor] = [.pointer, .move, .grab]
        for i in 0..<12 where !state.gone || i != 5 {
            var r: El<Rows> = row().key("r\(i)").wFull().h(i == 0 && state.open ? 220 : 20)
            if state.pan == nil {
                r = r.hoverGroup().press(.white).pressScale(0.9)
                    .onClick { _ in }
                    .onHover { $0.enters.append(i) }
                    .onHoverChange { state, on, _ in state.changes.append(on ? i + 1 : -(i + 1)) }
                    .child(el().key("a\(i)").size(10, 10).bg(.white).groupOpacity(0, 1))
            } else {
                r = r.hover(.white)
            }
            if state.tips { r = r.help("row \(i)").cursor(cursors[i % 3]) }
            list = list.child(r)
        }
        if state.growth { list = list.growth(.default) }
        var root: El<Rows> = col().size(200, 400)
        if let pan = state.pan {
            root = root.child(el().key("spot").absolute(x: 90, y: 100).size(20, 20).liveOffset(pan)
                .onClick { _ in }.onHoverChange { value, on, _ in value.spot.append(on) }
                .child(list.absolute(x: -90, y: -100).w(200)))
        } else {
            root = root.child(list)
        }
        if state.modal {
            root = root.child(col().key("sheet").absolute(x: 150, y: 350).size(40, 40)
                .modal(clickOutside: true) { $0.modal = false })
        }
        return root
    }

    private final class Run {
        let rt: Runtime<Rows>
        let native: Bool
        let point = Vec2(100, 110)
        var t = 0.0

        init(_ native: Bool, _ initial: Rows = Rows()) {
            rt = Runtime(state: initial, viewport: Vec2(200, 400), view: LayoutHoverMotionTests.view)
            self.native = native
            paint()
            rt.pointerMove(to: point, at: t)
            advance(2)
        }

        func paint() {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }

        func advance(_ count: Int = 1) {
            for _ in 0..<count {
                t += 1.0 / 120
                paint()
            }
        }

        func open() {
            rt.update(at: t) { value, _ in value.open = true }
        }

        func shown() -> [String] {
            rt.elements().compactMap { item in
                guard item.opacity > 0, let key = item.key, key.first == "a" else { return nil }
                return key
            }
        }

        func row(at y: Float) -> Int? {
            for item in rt.elements() {
                guard let key = item.key, key.first == "r", let row = Int(key.dropFirst()) else { continue }
                if item.rect[1] <= y && y < item.rect[1] + item.rect[3] { return row }
            }
            return nil
        }

        @discardableResult func settle() throws -> (Int, [String]) {
            var moved = 0
            var seen: [String] = []
            var y = try #require(rt.element(byKey: "r11")).rect[1]
            for _ in 0..<600 {
                advance()
                for key in shown() where !seen.contains(key) { seen.append(key) }
                let next = try #require(rt.element(byKey: "r11")).rect[1]
                if abs(next - y) < 0.0001 && !rt.isAnimating { break }
                if next != y { moved += 1 }
                y = next
            }
            advance(30)
            return (moved, seen)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func stillPointerHoldsUntilRowsStop(_ native: Bool, _ growth: Bool) throws {
        let r = Run(native, Rows(growth: growth))
        try #require(r.shown() == ["a5"])
        try #require(r.rt.state.enters == [5])
        try #require(r.rt.state.changes == [6])
        r.open()
        let (moved, seen) = try r.settle()
        #expect(moved > 5)
        #expect(seen == ["a5", "a0"])
        #expect(r.rt.state.enters == [5, 0])
        #expect(r.rt.state.changes == [6, -6, 1])
        #expect(r.row(at: 110) == 0)
        #expect(r.shown() == ["a0"])
        #expect(!r.rt.hoverHold.held && !r.rt.hoverHold.released)
    }

    @Test(arguments: [false, true])
    func physicalMovementRetargetsImmediately(_ native: Bool) throws {
        let r = Run(native)
        r.open()
        r.advance(6)
        #expect(r.shown() == ["a5"])
        #expect(r.rt.hoverHold.held)
        let under = try #require(r.row(at: 111))
        try #require(under != 5)
        r.rt.pointerMove(to: Vec2(100, 111), at: r.t)
        r.advance()
        #expect(r.rt.state.enters == [5, under])
        #expect(r.rt.state.changes == [6, -6, under + 1])
        let next = try #require(r.row(at: 111))
        #expect(r.shown().contains("a\(next)"))
    }

    @Test(arguments: [false, true], [false, true])
    func removalOrModalReleasesTheHeldRow(_ native: Bool, _ modal: Bool) throws {
        let r = Run(native)
        r.open()
        r.advance(4)
        r.rt.update(at: r.t) { value, _ in
            value.gone = !modal
            value.modal = modal
        }
        r.advance(2)
        #expect(r.rt.state.changes == [6, -6])
        let (_, seen) = try r.settle()
        #expect(seen.allSatisfy { $0 == "a5" || $0 == "a0" })
        #expect(r.shown() == (modal ? [] : ["a0"]))
        #expect(r.rt.state.enters == (modal ? [5] : [5, 0]))
        #expect(r.rt.state.changes == (modal ? [6, -6] : [6, -6, 1]))
    }
}

extension LayoutHoverMotionTests {
    @Test(arguments: [false, true])
    func pressStartsAndReleasesOnTheRowUnderThePointer(_ native: Bool) throws {
        let r = Run(native)
        r.open()
        r.advance(4)
        let under = try #require(r.row(at: 110))
        let id = try #require(r.rt.flatNodes.first { $0.key == "r\(under)" }).nodeId
        let press = Runtime<Rows>.pressTrackId(id)
        r.rt.pointerDown(at: r.point, at: r.t)
        r.advance()
        #expect(r.rt.liveStore.target(press, Runtime<Rows>.pressProp) == 1)
        #expect(r.rt.scene.store.target(id, Props.PRESS_SCALE) == 0.9)
        r.rt.pointerUp(at: r.point, at: r.t)
        r.advance(2)
        #expect(r.rt.liveStore.target(press, Runtime<Rows>.pressProp) == 0)
        #expect(r.rt.scene.store.target(id, Props.PRESS_SCALE) == 1)
        #expect(!r.rt.hoverHold.held && r.rt.hoverHold.released)
    }

    @Test(arguments: [false, true])
    func everyEnterIsPairedWithOneLeaveDuringCapture(_ native: Bool) throws {
        let r = Run(native)
        func inside() throws -> Set<Int> {
            var active = Set<Int>()
            for event in r.rt.state.changes {
                if event > 0 {
                    let inserted = active.insert(event - 1).inserted
                    try #require(inserted, "duplicate enter in \(r.rt.state.changes)")
                } else {
                    let removed = active.remove(-event - 1)
                    try #require(removed != nil, "unpaired leave in \(r.rt.state.changes)")
                }
            }
            return active
        }
        r.open()
        r.advance(4)
        r.rt.pointerDown(at: r.point, at: r.t)
        #expect(r.rt.hoverHold.released)
        for _ in 0..<40 {
            r.advance()
            let active = try inside()
            try #require(active.count <= 2)
            try #require(r.rt.hoverWithinPaths.count <= 2)
        }
        r.rt.pointerUp(at: r.point, at: r.t)
        try r.settle()
        #expect(try inside() == Set([0]))
        #expect(r.rt.hoverWithinPaths.count == 1)
    }

    @Test(arguments: [false, true])
    func liveOffsetDoesNotSplitTheHeldStates(_ native: Bool) throws {
        let pan = Live(Vec2.zero)
        let r = Run(native, Rows(pan: pan))
        let spot = try #require(r.rt.flatNodes.first { $0.key == "spot" }).path
        func target(_ key: String) throws -> Float {
            let node = try #require(r.rt.flatNodes.first { $0.key == key })
            return r.rt.hoverTarget(node.nodeId)
        }
        #expect(r.rt.hoveredPath == spot)
        #expect(r.rt.state.spot == [true])
        #expect(try target("r5") == 1)
        r.open()
        r.advance(6)
        #expect(r.row(at: 110) != 5)
        #expect(try target("r5") == 1)
        pan.set(Vec2(-80, 0))
        r.advance(2)
        #expect(try target("r5") == 1)
        #expect(r.rt.state.spot == [true])
        #expect(r.rt.hoveredPath == spot)
        try r.settle()
        #expect(r.rt.state.spot == [true, false])
        // The authored hit leaves. Swift also exposes the current
        // hover-only paint target to Cx.hoveredKey readers.
        #expect(r.rt.topHoverHit(at: r.point) == nil)
        #expect(r.rt.hoveredKey == "r0")
        #expect(try target("r5") == 0)
        #expect(try target("r0") == 1)
    }

    @Test(arguments: [false, true])
    func onlyHeldAndFinalRowsSupplyCursorsAndTooltips(_ native: Bool) throws {
        let r = Run(native, Rows(tips: true))
        r.rt.helpDelay = 0
        r.advance(2)
        #expect(r.rt.currentCursor() == .grab)
        #expect(r.rt.helpTooltip()?.text == "row 5")
        r.open()
        var cursors: [Cursor] = []
        var tips: Set<String> = []
        for _ in 0..<120 {
            r.advance()
            let current = r.rt.currentCursor()
            if cursors.last != current { cursors.append(current) }
            if let tip = r.rt.helpTooltip() { tips.insert(tip.text) }
        }
        try r.settle()
        #expect(cursors == [.grab, .pointer])
        #expect(tips.isSubset(of: ["row 5", "row 0"]))
        #expect(r.rt.currentCursor() == .pointer)
        #expect(r.rt.helpTooltip()?.text == "row 0")
    }
}

extension LayoutHoverMotionTests {
    @Test(arguments: [false, true])
    func moveBeforeNextTickSeesNewMotion(_ growth: Bool) throws {
        let r = Run(true)
        let node = try #require(r.rt.flatNodes.first { $0.key == "r3" })
        if growth {
            var row = RuntimeGrowthEntry(track: .settled(20), edge: .feather, spring: Growth.spring,
                                         foldLimit: .infinity)
            row.track.retarget(100)
            r.rt.growthRows[node.path] = row
        } else {
            r.rt.scene.animate(node.nodeId, Props.OFFSET, to: Vec2(0, 40), spring: .snappy)
        }
        r.rt.pointerMove(to: Vec2(100, 111), at: r.t)
        #expect(r.rt.hoverHold.released)
    }

    enum Stretch: CaseIterable { case width, height, both, fixedTrailing }

    private struct Card {
        var expanded = false
        var swap = false
        var events: [String] = []
    }

    @Test(arguments: Stretch.allCases, [false, true])
    func stationaryTileStaysResponsiveDuringContainerResize(_ stretch: Stretch, _ native: Bool) throws {
        let trailing = stretch == .fixedTrailing
        let viewport = trailing ? Vec2(260, 60) : Vec2(400, 400)
        let rt = Runtime(state: Card(), viewport: viewport) { state, _ in
            let key = state.swap ? "t1" : "t0"
            var tile: El<Card> = el().key(key).size(trailing ? 40 : 80, 20).hover(.white)
                .onHoverChange { value, on, _ in value.events.append(on ? key : "-\(key)") }
            if trailing {
                let w: Float = state.expanded ? 240 : 120
                tile = tile.absolute(x: w - 40, y: 0).rideTrailing().onClick { _ in }
                return row().sizeFull().justifyEnd().child(col().key("card").size(w, 40).child(tile))
            }
            var card: El<Card> = col().key("card").w(state.expanded && stretch != .height ? 320 : 200)
                .child(tile)
            if state.expanded && stretch != .width {
                card = card.child(el().key("panel").wFull().h(160))
            }
            return col().sizeFull().child(card)
        }
        var t = 0.0
        func frame() {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
            t += 1.0 / 120
        }
        frame()
        rt.pointerMove(to: Vec2(trailing ? 240 : 40, 10), at: t)
        frame()
        frame()
        try #require(rt.state.events == ["t0"])
        for swap in trailing ? [true] : [false, true] {
            rt.update(at: t) { value, _ in
                value.expanded = !value.expanded
                value.swap = swap
            }
            var resized = 0
            for _ in 0..<120 {
                frame()
                let id = try #require(rt.flatNodes.first { $0.key == "card" }).nodeId
                let key = swap ? "t1" : "t0"
                let tile = try #require(rt.flatNodes.first { $0.key == key }).nodeId
                let rect = try #require(rt.element(byKey: key)).rect
                try #require(abs(rect[0] - (trailing ? 220 : 0)) < 0.001)
                try #require(!rt.hoverHold.held)
                try #require(rt.hoverTarget(tile) == 1)
                if !rt.scene.store.isAnimating(id, Props.FRAME) { break }
                resized += 1
            }
            #expect(resized > 5)
        }
        #expect(rt.state.events == ["t0", "-t0", "t1"])
    }

    @Test(arguments: [false, true], [false, true])
    func movingTileAtTheFarEdgeStillHoldsHover(_ native: Bool, _ trailing: Bool) throws {
        let rt = Runtime(state: Card(), viewport: Vec2(300, 100)) { state, _ in
            let width: Float = state.expanded ? 260 : 120
            func tile(_ key: String, _ x: Float) -> El<Card> {
                let tile: El<Card> = el().key(key).size(40, 20).hover(.white).onClick { _ in }
                    .onHoverChange { value, on, _ in value.events.append(on ? key : "-\(key)") }
                return trailing ? tile.absolute(x: x, y: 0).rideTrailing() : tile
            }
            let card: El<Card> = trailing ? col() : row().justifyEnd()
            return col().sizeFull().child(card.key("card").size(width, 40)
                .child(tile("t0", width - 80)).child(tile("t1", width - 40)))
        }
        func frame(_ i: Int) {
            let t = Double(i) / 120
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        frame(0)
        rt.pointerMove(to: Vec2(100, 10), at: 0)
        frame(1)
        frame(2)
        try #require(rt.state.events == ["t1"])
        rt.update(at: 2.0 / 120) { value, _ in value.expanded = true }
        var crossed = false
        var last = 2
        for i in 3...302 {
            frame(i)
            last = i
            let id = try #require(rt.flatNodes.first { $0.key == "t0" }).nodeId
            let rect = try #require(rt.element(byKey: "t0")).rect
            if trailing { try #require(!rt.scene.store.isAnimating(id, Props.FRAME)) }
            if rect[0] <= 100 && 100 < rect[0] + rect[2] {
                crossed = true
                try #require(rt.hoverHold.held)
                try #require(rt.hoverTarget(id) == 0)
            }
            if !rt.isAnimating { break }
        }
        for i in 1...20 { frame(last + i) }
        #expect(crossed)
        #expect(rt.state.events == ["t1", "-t1"])
    }

    @Test(arguments: [false, true])
    func movingOwnEdgeDefersEntryUntilSettled(_ native: Bool) throws {
        let rt = Runtime(state: Card(), viewport: Vec2(300, 100)) { state, _ in
            col().sizeFull().child(el().key("box").size(state.expanded ? 240 : 100, 40)
                .hover(.white).onHoverChange { value, on, _ in value.events.append(on ? "in" : "out") })
        }
        var t = 0.0
        func frame() {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
            t += 1.0 / 120
        }
        frame()
        rt.pointerMove(to: Vec2(150, 20), at: t)
        frame()
        frame()
        try #require(rt.state.events.isEmpty)
        rt.update(at: t) { value, _ in value.expanded = true }
        var crossed = false
        for _ in 0..<300 {
            frame()
            let id = try #require(rt.flatNodes.first { $0.key == "box" }).nodeId
            let rect = try #require(rt.element(byKey: "box")).rect
            if rt.scene.store.isAnimating(id, Props.FRAME), rect[0] + rect[2] > 150 {
                crossed = true
                try #require(rt.hoverHold.held)
                try #require(rt.hoverTarget(id) == 0)
            }
            if !rt.isAnimating { break }
        }
        for _ in 0..<20 { frame() }
        #expect(crossed)
        #expect(rt.state.events == ["in"])
    }
}
