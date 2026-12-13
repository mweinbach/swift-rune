import Testing
#if canImport(Dispatch)
import Dispatch
#endif
@testable import Rune

struct WindowPointerPositionTests {
    @Test func rejectsInvalidCoordinatesBeforeAccessingAnyHost() {
        let handle = WindowHandle(key: "headless")
        for value in [Double.nan, -.infinity, .infinity] {
            #expect(throws: PointerPositionError.nonFinite) { try handle.setPointerPosition((0, value)) }
            #expect(throws: PointerPositionError.nonFinite) { try handle.setPointerPosition((value, 0)) }
        }
        #expect(throws: WindowHandleError.closed) { try handle.setPointerPosition((0, 0)) }
        handle.bindPointerPositioner { _, _ in Issue.record("An older request was queued") }
        handle.unbindExtended()
    }

    @Test func synchronousCoordinatesAndFailureFollowCurrentHost() throws {
        let handle = WindowHandle(key: "details")
        handle.bindPointerPositioner { [weak handle] x, y in
            #expect(x == -10.125)
            #expect(y == 17.25)
            // A callback may tear down the owner. The route lock must be released.
            handle?.unbindExtended()
            throw PointerPositionError.pointerNotOverWindow
        }
        #expect(throws: PointerPositionError.pointerNotOverWindow) {
            try handle.setPointerPosition((-10.125, 17.25))
        }
        #expect(throws: WindowHandleError.closed) { try handle.setPointerPosition((1, 1)) }
        handle.bindPointerPositioner { x, y in
            #expect(x == 3 && y == 4)
        }
        try handle.setPointerPosition((3, 4))
        #expect(handle.markClosed())
        handle.bindPointerPositioner { _, _ in Issue.record("A closed window reacquired a route") }
        #expect(throws: WindowHandleError.closed) { try handle.setPointerPosition((3, 4)) }
    }

    #if (os(Windows) || os(Linux)) && canImport(Dispatch)
    @Test func eventThreadTeardownCompletesPendingPositionRequests() {
        let submitted = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        // Teardown removes the native pointer before draining. No native call
        // may receive this sentinel.
        let access = DesktopWindowAccess(window: OpaquePointer(bitPattern: 1)!) {
            submitted.signal()
        }
        DispatchQueue.global().async {
            #expect(throws: WindowHandleError.closed) {
                try access.setPointerPosition(x: 12, y: 34)
            }
            finished.signal()
        }
        #expect(submitted.wait(timeout: .now() + 5) == .success)
        access.drain(closing: true)
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(throws: WindowHandleError.closed) {
            try access.setPointerPosition(x: 1, y: 2)
        }
    }
    #endif
}
