// crates/rune/src/tooling/virtual_desktop/fit_anchor_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Content-height window anchors", .serialized)
struct VirtualDesktopFitAnchorTests {
    private struct State {
        var rows = 1
        var clicks = 0
        var nested: Bool
        var material: Bool
        var tab = 0
    }

    private func launcher(
        nested: Bool, anchor: ResizeAnchor, scale: Float = 1, material: Bool = false
    ) -> DesktopWindow<State> {
        let app = App(title: "Launcher", size: Vec2(400, 300), state: State(nested: nested, material: material)) { s, _ in
            var list: El<State> = col().key("list").wFull()
            for i in (0..<s.rows).reversed() {
                list = list.child(el().key("row\(i)").wFull().h(40).bg(.white))
            }
            let indicator: El<State> = el().key("tab-ind").size(30, 10).bg(.white).matched("tab-pill")
            var a: El<State> = el().key("tab-a").size(40, 20)
            var b: El<State> = el().key("tab-b").size(40, 20)
            if s.tab == 0 { a = a.child(indicator) } else { b = b.child(indicator) }
            let query: El<State> = col().key("query").label("Query").wFull().h(50).bg(.black)
                .onPress { $0.clicks += 1 }.child(row().wFull().h(20).child(a).child(b))
            guard s.nested else {
                let root: El<State> = col().key("root").wFull().child(list).child(query)
                return s.material ? root.systemMaterial(.popover) : root
            }
            let body: El<State> = col().key("body").wFull().child(list).child(query)
            var frost: El<State> = col().key("frost").wFull().child(body)
            if s.material { frost = frost.systemMaterial(.popover) }
            let panel: El<State> = col().key("panel").wFull().child(frost)
            return col().key("root").wFull().child(panel)
        }.windowOptions(WindowOptions(position: (200, 700))).fitContentHeight().resizeAnchor(anchor)
        let window = DesktopWindow(key: "launcher", spec: .fromApp("launcher", app), scale: scale)
        window.start(desktop: .single(scale: Double(scale)))
        window.advance(dt: 0)
        return window
    }

    private func field(_ window: DesktopWindow<State>, _ key: String) throws -> [Float] {
        try #require(window.runtime.elements().first { $0.key == key }?.rect)
    }

    @Test(arguments: [false, true], [false, true])
    func bottomPinsRowsIncludingExitsAndTheFieldThroughBothCurves(nested: Bool, customCurve: Bool) throws {
        for scale: Float in [1, 2] {
            let window = launcher(nested: nested, anchor: .bottom, scale: scale, material: nested)
            try #require(Array(window.frame.suffix(2)) == [400, 90])
            let bottom = window.frame[1] + 90
            let fieldY = bottom - 50
            let eps = 1 / scale + 0.01
            for count in [5, 2] {
                window.runtime.update { s, tx in
                    s.rows = count
                    tx.animated()
                    if customCurve { tx.motionCurve(Curve.easeInOut(0.2)) }
                }
                var moving = false
                for step in 0..<90 {
                    window.advance(dt: 1.0 / 60)
                    let f = window.frame
                    let message = "rows=\(count), step=\(step), scale=\(scale), frame=\(f)"
                    if f[3] > (count == 5 ? 91 : 131) && f[3] < 249 { moving = true }
                    try #require(abs(f[1] + f[3] - bottom) <= eps, "\(message)")
                    let query = try field(window, "query")
                    let top = f[1] + query[1]
                    try #require(abs(top - fieldY) <= eps, "\(message), query=\(query)")
                    try #require(abs(top + query[3] - bottom) <= eps, "\(message)")
                    try #require(window.runtime.elementAt(200, f[3] - 15)?.key == "query", "\(message)")
                    let rows = window.runtime.elements().filter { $0.key?.hasPrefix("row") == true }
                    try #require(rows.count >= count, "\(message)")
                    for row in rows {
                        let i = try #require(Int((row.key ?? "").dropFirst(3)))
                        let y = f[1] + row.rect[1]
                        try #require(y + row.rect[3] <= top + eps, "\(message), row\(i)=\(row.rect)")
                        try #require(abs(y - (fieldY - Float(i + 1) * 40)) <= eps,
                                     "\(message), row\(i)=\(row.rect), exiting=\(row.exiting)")
                    }
                    if !customCurve {
                        let root = try field(window, "root")
                        try #require(abs(root[1]) <= eps, "\(message), root=\(root)")
                        if nested && count == 5 {
                            let materials = window.runtime.systemMaterials()
                            try #require(materials.count == 1)
                            let material = materials[0].rect
                            let screenBottom = f[1] + (material.y + material.height) / scale
                            try #require(abs(screenBottom - bottom) <= eps, "\(message), material=\(material)")
                        }
                    }
                }
                #expect(moving)
                #expect(window.frame[3] == Float(count * 40 + 50))
            }
        }
    }

    @Test func requestInTheSameTransactionPinsImmediately() throws {
        let window = launcher(nested: true, anchor: .topLeft)
        let bottom = window.frame[1] + window.frame[3]
        window.runtime.update { state, tx in
            tx.setResizeAnchor(.bottom)
            state.rows = 5
            tx.animated()
        }
        for _ in 0..<60 {
            window.advance(dt: 1.0 / 60)
            let f = window.frame
            try #require(abs(f[1] + f[3] - bottom) <= 1.01)
            let query = try field(window, "query")
            try #require(abs(f[1] + query[1] - (bottom - 50)) <= 1.01)
        }
    }

    @Test func matchedFlightWithinTheFieldSurvivesGrowth() throws {
        let window = launcher(nested: true, anchor: .bottom)
        let bottom = window.frame[1] + window.frame[3]
        window.runtime.update { state, tx in state.tab = 1; tx.animated() }
        window.advance(dt: 1.0 / 60)
        window.advance(dt: 1.0 / 60)
        let before = try field(window, "tab-ind")
        try #require(before[0] > 0.5 && before[0] < 39.5)
        let y = window.frame[1] + before[1]
        window.runtime.update { state, tx in state.rows = 5; tx.animated() }
        window.advance(dt: 1.0 / 60)
        let after = try field(window, "tab-ind")
        #expect(after[0] >= before[0] - 0.5 && after[0] < 39.5)
        #expect(abs(window.frame[1] + after[1] - y) <= 1.01)
        #expect(abs(window.frame[1] + window.frame[3] - bottom) <= 1.01)
    }

    @Test func topLeftKeepsTheRootAtTheWindowOrigin() throws {
        let window = launcher(nested: false, anchor: .topLeft)
        let y = window.frame[1]
        window.runtime.update { state, tx in state.rows = 5; tx.animated() }
        for _ in 0..<30 {
            window.advance(dt: 1.0 / 60)
            let root = try field(window, "root")
            try #require(abs(root[1]) < 0.001)
            try #require(abs(window.frame[1] - y) < 0.001)
        }
    }

    @Test func centerKeepsTheMiddleRowAtTheWindowCenter() throws {
        let app = App<Int>(title: "Center", size: Vec2(400, 300), state: 1) { rows, _ in
            let pad = Float(rows - 1) * 40
            return col().key("root").wFull()
                .child(el().key("top-pad").wFull().h(pad))
                .child(el().key("mid").wFull().h(60).bg(.white))
                .child(el().key("bottom-pad").wFull().h(pad))
        }.windowOptions(WindowOptions(position: (200, 400))).fitContentHeight().resizeAnchor(.center)
        let window = DesktopWindow(key: "centered", spec: .fromApp("centered", app), scale: 1)
        window.start(desktop: .single(scale: 1))
        window.advance(dt: 0)
        let center = window.frame[1] + window.frame[3] * 0.5
        window.runtime.update { rows, tx in rows = 3; tx.animated() }
        for _ in 0..<60 {
            window.advance(dt: 1.0 / 60)
            let mid = try #require(window.runtime.elements().first { $0.key == "mid" }?.rect)
            try #require(abs(window.frame[1] + mid[1] + mid[3] * 0.5 - center) <= 1.01)
        }
    }
}
