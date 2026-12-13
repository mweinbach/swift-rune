import Testing
@testable import Rune

@Suite("Horizontal scroll content bounds")
@MainActor
struct HorizontalOverflowTests {
    @Test func ordinaryDescendantsDoNotStretchFixedChildren() {
        for direction in [Direction.ltr, .rtl] {
            let runtime = Runtime(state: (), viewport: Vec2(160, 80), pixelScale: 2) { _, _ in
                col().sizeFull().child(
                    col().key("view").dir(direction).scrollXY().size(160, 80).child(
                        col().size(174, 80).child(col().size(350, 40))
                    )
                )
            }
            _ = runtime.frame(at: 0)
            #expect(runtime.scrollMax64(forKey: "view").x == 14)
        }
    }

    @Test func nowrapLineContributesThroughVerticalClipOnly() {
        for clip in [ClipAxes.x, .y, .both] {
            let runtime = Runtime(state: (), viewport: Vec2(160, 80), pixelScale: 1.5) { _, _ in
                let label: El<Void> = text(String(repeating: "1234", count: 19))
                    .font(TextStyle(size: 14, family: .monospace, wrap: .wrap, wrapAnywhere: true))
                    .w(140).lineLayouts([LineLayout(nowrap: true)])
                var child: El<Void> = col().size(160, 80).px(10).child(label)
                switch clip {
                case .x: child = child.clipX()
                case .y: child = child.clipY()
                case .both: child = child.clip()
                }
                return col().sizeFull().child(col().key("view").scrollXY().size(160, 80).child(child))
            }
            _ = runtime.frame(at: 0)
            let limit = runtime.scrollMax64(forKey: "view").x
            if clip == .y { #expect(limit > 200) } else { #expect(limit == 0) }
        }
    }

    @Test func nestedScrollerAloneOwnsWrappedLineOutsets() {
        let runtime = Runtime(state: (), viewport: Vec2(180, 100), pixelScale: 1) { _, _ in
            col().key("outer").size(180, 100).scrollXY().child(
                col().key("inner").size(160, 80).scrollXY().child(
                    text(String(repeating: "1234", count: 19)).w(160)
                        .font(TextStyle(size: 14, family: .monospace, wrap: .wrap, wrapAnywhere: true))
                        .lineLayouts([LineLayout(nowrap: true)])
                )
            )
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.scrollMax64(forKey: "outer").x == 0)
        #expect(runtime.scrollMax64(forKey: "inner").x > 200)
    }
}
