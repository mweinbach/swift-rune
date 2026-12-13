import Testing
@testable import Rune

@Suite("Metal built-in library generations")
struct GpuBuiltinLibraryTests {
    @Test func onlyTheFirstSuccessfulLoadIsKept() {
        var state = GpuBuiltinLibraryState<Int>()
        #expect(state.generation == 0)
        let first = state.finish(generation: 0, loaded: 17)
        #expect(first.library == 17 && first.retired == nil)
        let late = state.finish(generation: 0, loaded: 21)
        #expect(late.library == 17 && late.retired == 21)
        let failure = state.finish(generation: 0, loaded: nil)
        #expect(failure.library == 17 && failure.retired == nil)
        #expect(state.release() == 17)
        #expect(state.library == nil && state.generation == 1)
        let stale = state.finish(generation: 0, loaded: 29)
        #expect(stale.library == nil && stale.retired == 29)
        #expect(state.finish(generation: 1, loaded: 36).library == 36)
        let overtake = state.finish(generation: 0, loaded: 31)
        #expect(overtake.library == 36 && overtake.retired == 31)
        #expect(state.release(disable: true) == 36)
        #expect(state.finish(generation: 1, loaded: 41).retired == 41)
        #expect(state.finish(generation: 2, loaded: 43).retired == 43)
        #expect(state.library == nil)
    }

    @Test func failedLoadLatchesUntilManifestReplacement() {
        let cell = GpuBuiltinLibrary<Int>()
        #expect(cell.resolve { nil } == nil)
        #expect(!cell.release())
        var retried = false
        let result = cell.resolve { retried = true; return 13 }
        #expect(!retried && result == nil)
    }

    @Test func loadingAndRetiringCanReenterWithoutHoldingTheCacheLock() {
        final class Library {
            let onDrop: () -> Void
            init(_ onDrop: @escaping () -> Void = {}) { self.onDrop = onDrop }
            deinit { onDrop() }
        }
        let cell = GpuBuiltinLibrary<Library>()
        var retired = false
        let old = cell.resolve {
            _ = cell.release()
            return Library { retired = true }
        }
        #expect(old == nil && retired)
        var released = false
        _ = cell.resolve {
            Library { released = true; _ = cell.release() }
        }
        #expect(cell.release())
        #expect(released)
    }
}

extension GpuBuiltinLibraryTests {
    private enum BuildFailure: Error { case binary, source }

    @Test func rejectedPipelineCompilesOnceAndQuarantinesOnlyItsOwnBinary() throws {
        let cache = GpuShaderModuleCache<Int, String>()
        var loads: [Bool] = []
        var retired: [String] = []
        func load(_ allow: Bool) -> (library: String, usedPrecompiled: Bool) {
            loads.append(allow)
            return (allow ? "binary" : "msl", allow)
        }
        let result = try cache.makeState(for: 1, load: load, onReject: { retired.append($0) }) {
            library, isBinary in
            if isBinary { throw BuildFailure.binary }
            return library
        }
        #expect(result == "msl")
        #expect(loads == [true, false])
        #expect(retired == ["binary"])
        #expect(try cache.resolve(for: 1, load: load).library == "msl")
        #expect(try cache.resolve(for: 2, load: load).library == "binary")
        cache.drop(where: { $0 == 1 })
        #expect(try cache.resolve(for: 1, load: load).library == "msl")
        #expect(loads == [true, false, true, false])
        cache.drop(where: { _ in true }, forgetRefusals: true)
        #expect(try cache.resolve(for: 1, load: load).library == "binary")
    }

    @Test func bothLinkErrorsSurviveButSourceOnlyFailuresAreNeverRetried() throws {
        let cache = GpuShaderModuleCache<String, Int>()
        var attempts = 0
        do {
            _ = try cache.makeState(for: "test", load: { (1, $0) }) { _, builtin in
                attempts += 1
                throw builtin ? BuildFailure.binary : BuildFailure.source
            }
            Issue.record("Pipeline failure escaped validation")
        } catch let error as GpuBuiltinRetryFailure {
            #expect(error.builtin == "binary" && error.compiled == "source")
        }
        #expect(attempts == 2)
        #expect(throws: BuildFailure.source) {
            _ = try cache.makeState(for: "test", load: { (1, $0) }) { _, _ in
                attempts += 1
                throw BuildFailure.source
            }
        }
        #expect(attempts == 3)
    }

    @Test func invalidatingAnInFlightModuleNeverRepublishesAnOlderGeneration() throws {
        let cache = GpuShaderModuleCache<Int, Int>()
        let late = try cache.resolve(for: 1) { allowed in
            cache.drop(where: { _ in true })
            return (1, allowed)
        }
        #expect(late.library == 1)
        #expect(try cache.resolve(for: 1) { (2, $0) }.library == 2)
        let result = try cache.makeState(for: 1, load: { (3, $0) }, onReject: { _ in
            Issue.record("Discarding an old pipeline cannot disable the new generation")
        }) { value, binary in
            if binary {
                cache.drop(where: { _ in true })
                _ = try cache.resolve(for: 1) { (4, $0) }
                throw BuildFailure.binary
            }
            return value
        }
        #expect(result == 3)
        #expect(try cache.resolve(for: 1) { (5, $0) }.library == 4)
    }

    @Test func rejectionDuringManifestReplacementStillUsesMatchingSource() throws {
        let cache = GpuShaderModuleCache<Int, Int>()
        let value = try cache.makeState(for: 1, load: { ($0 ? 7 : 9, $0) }, onReject: { _ in
            cache.drop(where: { _ in true }, forgetRefusals: true)
        }) { value, binary in
            if binary { throw BuildFailure.binary }
            return value
        }
        #expect(value == 9)
        #expect(try cache.resolve(for: 1) { ($0 ? 11 : 13, $0) }.library == 11)
        let binary = GpuBuiltinLibrary<Int>()
        _ = binary.resolve { 41 }
        _ = binary.release()
        _ = binary.resolve { 43 }
        binary.reject(ifLoaded: { $0 == 41 })
        #expect(binary.resolve { 47 } == 43)
        binary.reject(ifLoaded: { $0 == 43 })
        #expect(binary.resolve { 47 } == nil)
    }
}
