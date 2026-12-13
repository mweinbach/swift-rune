#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Testing
@testable import Rune

@Suite("Image head retirement")
struct ImageHeadControlTests {
    private final class View: Sendable {
        let onDrop: @Sendable () -> Void
        init(onDrop: @escaping @Sendable () -> Void = {}) { self.onDrop = onDrop }
        deinit { onDrop() }
    }

    @Test func concurrentReleasePreservesAnAlreadyBorrowedView() {
        let control = ManagedHeadTexture(views: [View(), View()], slot: nil, deviceKey: 42)
        let borrowed = control.views
        weak let first = borrowed.first as? View
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            if index.isMultiple(of: 2) {
                control.release()
            } else {
                let views = control.views
                #expect(views.isEmpty || views.count == 2)
            }
        }
        #expect(control.views.isEmpty && !control.isLive && !control.makeNonVolatile())
        withExtendedLifetime(borrowed) { #expect(first != nil) }
    }

    @Test func lastReleaseMayReenterAnotherHead() {
        let second = ManagedHeadTexture(views: [View()], slot: nil, deviceKey: 3)
        let first = ManagedHeadTexture(views: [View { second.release() }], slot: nil, deviceKey: 7)
        first.release()
        first.release()
        #expect(!first.isLive && !second.isLive)
    }
}
#endif
