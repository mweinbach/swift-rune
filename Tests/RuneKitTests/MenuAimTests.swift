import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Menu sibling hover intent")
struct MenuAimTests {
    private enum Position: CaseIterable { case usual, rtl, rightEdge, explicitLeft }
    private struct State {
        var open = true
        var exporting = false
        var sharing = false
    }

    private final class Driver {
        let rt: Runtime<State>
        private(set) var time = 0.0

        init(_ placement: Position = .usual) {
            rt = Runtime(state: State(), viewport: Vec2(800, 480)) { state, cx in
                let kit = Kit.neutral(dark: true)
                var layer: [El<State>] = []
                let exports: [MenuBarEntry<State>] = ["PDF", "PNG", "SVG", "WebP", "EPS", "TIFF"].map {
                    .item(MenuItem($0).key("sub-" + $0.lowercased()))
                }
                var export = MenuItem<State>("Export").key("export").submenu(exports, open: state.exporting)
                    .onSubmenu { $0.exporting = $1 }
                if placement == .explicitLeft { export = export.submenuPlacement(.leftStart) }
                let share = MenuItem<State>("Share").key("share")
                    .submenu([.item(MenuItem("Mail")), .item(MenuItem("Link"))], open: state.sharing)
                    .onSubmenu { $0.sharing = $1 }
                var menu = Menu<State>("file").trigger(Button<State>("File").build(kit))
                    .item(MenuItem("Row 0").key("r0")).item(export)
                    .item(MenuItem("Locked").key("locked").disabled())
                    .item(MenuItem("Row 1").key("r1"))
                    .item(MenuItem("Row 2").key("r2"))
                    .item(MenuItem("Row 3").key("r3")).item(share)
                    .open(state.open).onClose { $0.open = false }
                if placement == .rightEdge { menu = menu.placement(.bottomEnd) }
                let trigger = menu.build(kit: kit, layer: &layer, cx: cx)
                var bar: El<State> = row().wFull()
                if placement == .rightEdge { bar = bar.child(el().grow(1)) }
                if placement == .explicitLeft { bar = bar.child(el().w(300)) }
                let content = root(col().sizeFull().p(16).child(bar.child(trigger)), layer)
                return placement == .rtl ? content.dir(.rtl) : content
            }
            _ = rt.frame(at: time)
            rt.settleAll()
            _ = rt.frame(at: time)
        }

        func dwell(_ seconds: Double) {
            time += seconds
            _ = rt.frame(at: time)
        }
        func move(_ point: Vec2, dwell seconds: Double = 0.04) {
            rt.pointerMove(to: point, at: time)
            dwell(seconds)
        }
        func rect(_ key: String) throws -> [Float] {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }?.rect)
        }
        func point(_ key: String, x: Float = 0.5, y: Float = 0.5) throws -> Vec2 {
            let r = try rect(key)
            return Vec2(r[0] + x * r[2], r[1] + y * r[3])
        }
        @discardableResult func start(_ x: Float = 0.2) throws -> Vec2 {
            let initial = try point("export", x: x)
            move(initial, dwell: 0.15)
            #expect(!rt.state.exporting)
            for _ in 0..<8 { dwell(1 / 60.0) }
            try #require(rt.state.exporting)
            return initial
        }
        func path(from a: Vec2, to b: Vec2, steps: Int) {
            for i in 1...steps {
                let t = Float(i) / Float(steps)
                let p = Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                move(p)
                #expect(rt.state.exporting, "Step \(i) at \(p)")
            }
        }
    }

    @Test func diagonalPointerTravelRespectsBothSidesAndTheActualFlippedPlacement() throws {
        for placement in Position.allCases {
            let driver = Driver(placement)
            let right = placement == .usual
            let begin = try driver.start(right ? 0.2 : 0.8)
            let row = try driver.rect("export")
            let child = try driver.rect("export-sub-menu")
            if right {
                #expect(child[0] >= row[0] + row[2] - 1)
            } else {
                #expect(child[0] + child[2] <= row[0] + 1)
            }
            let end = try driver.point("export-sub-menu", x: right ? 0.3 : 0.7, y: 0.78)
            driver.path(from: begin, to: end, steps: 10)
            driver.dwell(0.25)
            #expect(driver.rt.state.exporting)
        }
    }

    @Test func hoveringElsewhereSwitchesPromptlyWhileARestingDiagonalEventuallyExpires() throws {
        let driver = Driver()
        try driver.start(0.5)
        driver.move(try driver.point("r1"), dwell: 0.15)
        #expect(!driver.rt.state.exporting)
        try driver.start(0.5)
        driver.move(try driver.point("sub-pdf"))
        #expect(driver.rt.state.exporting)
        driver.move(try driver.point("share"), dwell: 0.15)
        #expect(!driver.rt.state.exporting && driver.rt.state.sharing)

        let diagonal = Driver()
        let from = try diagonal.start()
        diagonal.path(from: from, to: try diagonal.point("r1", x: 0.65), steps: 4)
        diagonal.dwell(0.18)
        #expect(!diagonal.rt.state.exporting)
    }

    @Test func graceIsWindowLocalAndContinuousCreepMustYieldToAnotherRow() throws {
        let a = Driver(), b = Driver()
        try a.start(0.15)
        try b.start(0.5)
        var point = try a.point("r1", x: 0.55)
        a.move(point)
        for step in 1...32 {
            point.x += 1
            a.move(point)
            if step <= 6 { #expect(a.rt.state.exporting) }
            if step == 3 {
                b.move(try b.point("r1"), dwell: 0.15)
                #expect(!b.rt.state.exporting)
            }
        }
        #expect(!a.rt.state.exporting)
    }

    @Test func finiteGeometryMirrorsAndJitterCannotResetTheMaximumStall() {
        let right: SIMD4<Float> = SIMD4(200, 10, 160, 180)
        let left: SIMD4<Float> = SIMD4(0, 10, 160, 180)
        #expect(MenuAimStore.intent(from: Vec2(90, 50), to: Vec2(140, 80), child: right, opensRight: true) == .toward)
        #expect(MenuAimStore.intent(from: Vec2(270, 50), to: Vec2(220, 80), child: left, opensRight: false) == .toward)
        #expect(MenuAimStore.intent(from: Vec2(90, 50), to: Vec2(90, 120), child: right, opensRight: true) == .away)
        #expect(MenuAimStore.intent(from: Vec2(90, 50), to: Vec2(.nan, 120), child: right, opensRight: true) == .away)
        #expect(MenuAimStore.intent(from: Vec2(90, 50), to: Vec2(140, 80), child: .zero, opensRight: true) == .away)
        let aim = MenuAimStore()
        aim.layout("menu", [0, 0, 180, 180])
        aim.layout("child", [200, 10, 160, 180])
        aim.sync("menu", child: "child")
        aim.move("menu", parent: nil, point: Vec2(100, 40), at: 0)
        for i in 1...31 {
            let at = Double(i) * 0.04
            let forward = !i.isMultiple(of: 2)
            aim.move("menu", parent: nil, point: Vec2(forward ? 110 : 100, 40), at: at)
            let left = aim.remaining("menu", for: "child", at: at)
            #expect((left != nil) == (forward && at < 1.04))
        }
        aim.move("child", parent: "menu", point: Vec2(202, 40), at: 1.3)
        aim.move("menu", parent: nil, point: Vec2(100, 40), at: 1.4)
        aim.move("menu", parent: nil, point: Vec2(110, 40), at: 1.5)
        #expect(aim.remaining("menu", for: "child", at: 1.59) != nil)
        aim.sync("menu", child: "new")
        #expect(aim.remaining("menu", for: "child", at: 1.59) == nil)
    }
}
