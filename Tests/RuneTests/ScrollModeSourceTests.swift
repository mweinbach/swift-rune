import Testing
@testable import Rune

@Suite("Scroll causes and ownership")
@MainActor
struct ScrollModeSourceTests {
    @Test func causesCollapseByPriorityAndTakeDrainsOnce() {
        var mode = ScrollMode.default
        for (event, expected): (ScrollMode.Event, ScrollSource) in [
            (.source(.programmatic), .programmatic), (.source(.none), .programmatic),
            (.source(.edgeReturn), .edgeReturn), (.source(.programmatic), .edgeReturn),
            (.coast(moving: true, source: .momentum), .momentum),
            (.coast(moving: false, source: .edgeReturn), .momentum),
            (.source(.direct), .direct), (.coast(moving: true, source: .momentum), .direct)
        ] {
            ScrollMode.step(&mode, event)
            #expect(mode.hand.source == expected)
        }
        let first = Array(ScrollMode.step(&mode, .take))
        #expect(first == [.tell(byHand: true, source: .direct)])
        #expect(mode.hand.source == .none)
        #expect(Array(ScrollMode.step(&mode, .take)).isEmpty)
        ScrollMode.step(&mode, .source(.programmatic))
        let second = Array(ScrollMode.step(&mode, .take))
        #expect(second == [.tell(byHand: false, source: .programmatic)])
        #expect(Array(ScrollMode.step(&mode, .take)).isEmpty)
    }

    @Test func aProgrammaticAxisDoesNotBorrowItsNeighborsHand() throws {
        let runtime = Runtime(state: (), viewport: Vec2(120, 100), pixelScale: 1) { _, _ in
            col().key("both").size(120, 100).scrollXY().child(el().size(800, 600))
        }
        _ = runtime.frame(at: 0)
        let path = try #require(runtime.scrollMaxExtents.keys.first)
        runtime.applyScrollOffsetRequest(path: path, x: 60, y: 50,
            glide: WheelCurve.fastStartSpring, cut: false, animNow: 0, hand: true)
        let before = try #require(runtime.scrollOffsetAims[path])
        #expect(before.movedByHand(from: .zero, to: Vec2(1, 0)))
        runtime.applyScrollOffsetRequest(path: path, x: 100, y: nil,
            glide: WheelCurve.fastStartSpring, cut: false, animNow: 0)
        let after = try #require(runtime.scrollOffsetAims[path])
        #expect(!after.movedByHand(from: .zero, to: Vec2(1, 0)))
        #expect(after.movedByHand(from: .zero, to: Vec2(0, 1)))
    }
}
