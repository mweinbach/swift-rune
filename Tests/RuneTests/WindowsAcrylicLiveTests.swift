#if os(Windows)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Windows Acrylic COM brushes")
struct WindowsAcrylicLiveTests {
    private final class Gathered: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [Result<Int, WindowsMaterialError>] = []

        func append(_ value: Result<Int, WindowsMaterialError>) {
            lock.lock()
            defer { lock.unlock() }
            results.append(value)
        }

        func snapshot() -> [Result<Int, WindowsMaterialError>] {
            lock.lock()
            defer { lock.unlock() }
            return results
        }
    }

    @Test func hostProbeAndFactoriesDoNotRequireAnHWND() throws {
        let availability = NativeAcrylicFactory.availability
        guard case .available = availability else {
            WindowsMaterialControllerTests.verifyUnavailableHost(availability)
            return
        }
        let six = ALL_WINDOWS_ACRYLIC_VARIANTS.map { AcrylicRecipe.forMaterial($0.0, dark: $0.1) }
        let custom: [AcrylicRecipe] = [
            .resolve(material: .glass, dark: true, params: .init(tintOpacity: 0.1, luminosityOpacity: 0.6, saturation: 0)),
            .resolve(material: .glass, dark: true, params: .init(tintOpacity: 0.08, luminosityOpacity: 0.65, saturation: 1.8)),
            .resolve(material: .popover, dark: false, params: .init(
                tint: Color(r: 0.12, g: 0.30, b: 0.72, a: 1), tintOpacity: 0.25,
                luminosityOpacity: 0.7, saturation: 2.5)),
            .resolve(material: .sidebar, dark: true, params: .init(tint: .black, tintOpacity: 0.43,
                                                                  luminosityOpacity: 0.8, saturation: 1))
        ]
        var native = NativeAcrylicFactory()
        for recipes in [six, six, custom] {
            let count = try compileAcrylicRecipes(seam: &native, recipes: recipes).get()
            #expect(count == recipes.count)
        }

        // Each new thread must own a usable dispatcher at the same time.
        let ready = DispatchGroup()
        let finished = DispatchGroup()
        let start = DispatchSemaphore(value: 0)
        let outcomes = Gathered()
        for _ in 0..<2 {
            ready.enter()
            finished.enter()
            Thread.detachNewThread {
                defer { finished.leave() }
                var worker = NativeAcrylicFactory()
                ready.leave()
                start.wait()
                outcomes.append(compileAcrylicRecipes(seam: &worker, recipes: six))
            }
        }
        let started = ready.wait(timeout: .now() + 10)
        start.signal()
        start.signal()
        try #require(started == .success)
        try #require(finished.wait(timeout: .now() + 30) == .success)
        #expect(outcomes.snapshot() == [.success(6), .success(6)])
    }
}
#endif
