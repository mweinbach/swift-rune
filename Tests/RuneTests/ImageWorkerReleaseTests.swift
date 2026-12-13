#if !os(WASI) && canImport(Dispatch)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Decoder publication lifetime")
struct ImageWorkerReleaseTests {
    @Test func droppingTheLastHandleDuringWakeReleasesItsPixels() throws {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { completed.signal() })
        let waitForSubscription = ImageDecodeGate()
        let observer = Waker {
            started.signal()
            resume.wait()
        }
        var image: CachedImage? = cache.request(
            id: ImageId(bytes: [UInt8](repeating: 0x55, count: 32)),
            input: .gated(.rgba(1, 1, Data([200, 0, 0, 255])), waitForSubscription)
        )
        weak let pixels = image?.pixels
        image?.pixels.subscribe(observer)
        waitForSubscription.release()
        do {
            defer { resume.signal(); withExtendedLifetime(observer) {} }
            _ = try image?.wait(timeout: 10).get()
            try #require(started.wait(timeout: .now() + 10) == .success)
            #expect(pixels?.rgbaBytes() == [200, 0, 0, 255])
            image = nil
            #expect(pixels == nil)
        }
        #expect(completed.wait(timeout: .now() + 10) == .success)
    }
}
#endif
