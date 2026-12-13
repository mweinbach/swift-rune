import Foundation
import Testing
@testable import RunePerf

@Suite("AllocSiteSampler Upstream Parity Tests", .serialized)
struct AllocSiteSamplerTests {
    private static let outer: UInt = 0x1000_0000
    private static let nested: UInt = 0x2000_0000

    private enum CaptureError: Error {
        case failed
    }

    /// A host whose regions come from the heap and which asks the sampler for more from every
    /// call, as a stack walk or a thread's start can. Each call is logged with whether the lock
    /// was held (`crates/procwatch/src/alloc/sites_tests.rs::Fake`).
    private final class FakeHost: AllocSiteHost {
        let sampler: AllocSiteSampler
        var calls: [(name: String, locked: Bool)] = []
        var regions: [(ptr: UnsafeMutableRawPointer, size: Int)] = []
        var released: [(ptr: UnsafeMutableRawPointer, size: Int)] = []
        var failLive = false
        var throwInCapture = false

        init(sampler: AllocSiteSampler) {
            self.sampler = sampler
        }

        deinit {
            for entry in regions {
                entry.ptr.deallocate()
            }
        }

        private func recordCall(_ name: String) {
            calls.append((name: name, locked: sampler.isLocked))
            // Outside the mark this would spin on a lock the thread may hold, so check before asking.
            #expect(AllocSiteSampler.isThreadInside, "\(name) ran with the thread unmarked")
            try? sampler.allocated(host: self, pointer: AllocSiteSamplerTests.nested, size: AllocSiteSampler.interval)
            sampler.freed(pointer: AllocSiteSamplerTests.outer)
        }

        func capture(into frames: inout [UInt]) throws -> Int {
            recordCall("capture")
            if throwInCapture {
                throw CaptureError.failed
            }
            frames[0] = 0x10
            frames[1] = 0x20
            frames[2] = 0x30
            return 3
        }

        func zeroed(size: Int) -> UnsafeMutableRawPointer? {
            recordCall("zeroed")
            if failLive && size == AllocSiteSampler.liveCapacity * MemoryLayout<AllocSiteSampler.LiveEntry>.stride {
                return nil
            }
            let ptr = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
            ptr.initializeMemory(as: UInt8.self, repeating: 0, count: size)
            regions.append((ptr: ptr, size: size))
            return ptr
        }

        func release(region: UnsafeMutableRawPointer, size: Int) {
            recordCall("release")
            regions.removeAll { $0.ptr == region }
            released.append((ptr: region, size: size))
            region.deallocate()
        }

        func startDumper() {
            recordCall("start_dumper")
        }
    }

    @Test func samplerGuardUnlocksOnThrowAndReportsOnlyLiveSites() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        let tracker = AllocTracker()
        tracker.contribute("example") { "bytes 42\n" }
        let heap = ProcessHeapStats(liveBytes: 80, peakBytes: 100)
        func report() -> String {
            sampler.report(heap: heap, tracker: tracker, modules: [
                .init(base: 0xa0, size: 255, path: "example program.exe")
            ]) { "ntheap f busy 80 blocks 1\n" }
        }
        let prefix = "interval 32768\ndropped 0\nheap 80 100\nmodule a0 ff example program.exe\n"
        #expect(report() == prefix)
        #expect(throws: CaptureError.self) {
            try sampler.withSamplerLock {
                #expect(sampler.isLocked)
                throw CaptureError.failed
            }
        }
        #expect(!sampler.isLocked)
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)
        let sections = "section nt-heaps\nntheap f busy 80 blocks 1\nsection example\nbytes 42\n"
        #expect(report() == prefix + "site 32768 1 32768 10 20 30\n" + sections)
        sampler.freed(pointer: Self.outer)
        #expect(sampler.collectLiveSites().isEmpty)
        #expect(report() == prefix + sections)
        withExtendedLifetime(host) {}
    }

    @Test func aRequestMadeWhileSamplingPassesThroughWithoutTakingTheLock() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)

        #expect(host.calls.map(\.name) == ["capture", "zeroed", "zeroed", "start_dumper"])
        #expect(host.calls.map(\.locked) == [false, true, true, false])

        let live = sampler.liveSamples()
        #expect(live.count == 1)
        #expect(live[0].pointer == Self.outer)
        #expect(live[0].weight == AllocSiteSampler.interval)
        #expect(live[0].siteLiveBytes == Int64(AllocSiteSampler.interval))
        #expect(!AllocSiteSampler.isThreadInside)
        #expect(!sampler.isLocked)
    }

    @Test func theDumperStartsOnceAfterUnlocking() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        for i: UInt in 0..<3 {
            try sampler.allocated(host: host, pointer: Self.outer + i * 64, size: AllocSiteSampler.interval)
        }
        let dumperCalls = host.calls.filter { $0.name == "start_dumper" }
        #expect(dumperCalls.count == 1)
        #expect(dumperCalls[0].locked == false)
        #expect(host.calls.filter { $0.name == "zeroed" }.count == 2)
        #expect(sampler.isReady)
        #expect(sampler.liveSamples().count == 3)
    }

    @Test func aFailedLiveTableGivesBackTheSiteTable() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        host.failLive = true
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)

        #expect(host.regions.isEmpty)
        #expect(host.released.map(\.size) == [AllocSiteSampler.sitesCapacity * MemoryLayout<AllocSiteSampler.SiteEntry>.stride])
        #expect(host.calls.map(\.name) == ["capture", "zeroed", "zeroed", "release"])
        #expect(host.calls.map(\.locked) == [false, true, true, true])
        #expect(!sampler.isReady)
        #expect(sampler.liveSamples().isEmpty)

        host.failLive = false
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)
        #expect(host.calls.filter { $0.name == "start_dumper" }.count == 1)
        let live = sampler.liveSamples()
        #expect(live.count == 1)
        #expect(live[0].pointer == Self.outer)
        #expect(live[0].weight == AllocSiteSampler.interval)
        #expect(live[0].siteLiveBytes == Int64(AllocSiteSampler.interval))
    }

    @Test func theMarkClearsWhenSamplingUnwinds() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        host.throwInCapture = true
        #expect(throws: CaptureError.self) {
            try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)
        }
        #expect(!AllocSiteSampler.isThreadInside)
        #expect(!sampler.isLocked)

        host.throwInCapture = false
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)
        let live = sampler.liveSamples()
        #expect(live.count == 1)
        #expect(live[0].pointer == Self.outer)
        #expect(live[0].weight == AllocSiteSampler.interval)
        #expect(live[0].siteLiveBytes == Int64(AllocSiteSampler.interval))
    }

    @Test func theGuardClearsItsMarkOnUnwindAndANestedOneLeavesIt() {
        func enterAndThrow() throws {
            guard let guardToken = AllocSiteInsideGuard.enter() else {
                Issue.record("expected outer guard")
                return
            }
            #expect(AllocSiteSampler.isThreadInside)
            if true {
                throw CaptureError.failed
            }
            _ = consume guardToken
        }
        #expect(throws: CaptureError.self) {
            try enterAndThrow()
        }
        #expect(!AllocSiteSampler.isThreadInside)

        do {
            guard let outer = AllocSiteInsideGuard.enter() else {
                Issue.record("expected outer guard")
                return
            }
            #expect(AllocSiteSampler.isThreadInside)
            do {
                let nested = AllocSiteInsideGuard.enter()
                let nestedWasNil: Bool
                switch nested {
                case .none: nestedWasNil = true
                case .some: nestedWasNil = false
                }
                #expect(nestedWasNil)
                _ = consume nested
            }
            #expect(AllocSiteSampler.isThreadInside)
            _ = consume outer
        }
        #expect(!AllocSiteSampler.isThreadInside)
    }

    @Test func aFreedSampleLeavesItsSiteAndOthersStay() throws {
        let sampler = AllocSiteSampler()
        let host = FakeHost(sampler: sampler)
        try sampler.allocated(host: host, pointer: Self.outer, size: AllocSiteSampler.interval)
        try sampler.allocated(host: host, pointer: Self.outer + 64, size: 2 * AllocSiteSampler.interval)
        sampler.freed(pointer: Self.outer)
        sampler.freed(pointer: 0x3000_0000)

        let live = sampler.liveSamples()
        #expect(live.count == 1)
        #expect(live[0].pointer == Self.outer + 64)
        #expect(live[0].weight == 2 * AllocSiteSampler.interval)
        #expect(live[0].siteLiveBytes == Int64(2 * AllocSiteSampler.interval))
    }

    @Test func smallRequestsSampleOncePerInterval() {
        // Up to a sample first, so the countdown starts full whatever this thread allocated before.
        while AllocSiteSampler.due(1) == nil {}
        let picked = (0..<8).map { _ in AllocSiteSampler.due(AllocSiteSampler.interval / 4) }
        #expect(picked == [
            nil, nil, nil, AllocSiteSampler.interval,
            nil, nil, nil, AllocSiteSampler.interval,
        ])
        #expect(AllocSiteSampler.due(AllocSiteSampler.interval + 1) == AllocSiteSampler.interval + 1)
    }

    @Test func hashesStayInsideTheirTablesAtThisWidth() {
        #expect(AllocSiteSampler.sitesCapacity.nonzeroBitCount == 1)
        #expect(AllocSiteSampler.liveCapacity.nonzeroBitCount == 1)
        #expect(AllocSiteSampler.filterBits.nonzeroBitCount == 1)
        #expect(AllocSiteSampler.golden % 2 == 1)

        let ptrs: [UInt] = [0, 1, 16, 0xdead_bee0, Self.outer, UInt.max >> 1, UInt.max - 15, UInt.max]
        for ptr in ptrs {
            let (word, bit) = AllocSiteSampler.filterBit(ptr)
            #expect(word >= 0 && word < AllocSiteSampler.filterBits / 64)
            #expect(bit.nonzeroBitCount == 1)
            let slot = AllocSiteSampler.liveSlot(ptr)
            #expect(slot >= 0 && slot < AllocSiteSampler.liveCapacity)

            if UInt.bitWidth == 64 {
                let h = ((ptr >> 4) &* 0x9E37_79B9_7F4A_7C15) >> (64 - 22)
                #expect(word == Int(h / 64))
                #expect(bit == (UInt64(1) << UInt64(h % 64)))
                #expect(slot == Int(((ptr >> 4) &* 0x9E37_79B9_7F4A_7C15) & UInt(AllocSiteSampler.liveCapacity - 1)))
            }
        }

        #expect(AllocSiteSampler.siteHash([]) == (UInt64(0xcbf2_9ce4_8422_2325) | 1))
        #expect(AllocSiteSampler.siteHash([0x10, 0x20]) % 2 == 1)
        #expect(AllocSiteSampler.siteHash([0x10, 0x20]) != AllocSiteSampler.siteHash([0x20, 0x10]))
        #expect(MemoryLayout<AllocSiteSampler.LiveEntry>.stride == 3 * MemoryLayout<UInt>.stride)
    }

    // MARK: - Contributed Sections Runner (crates/procwatch/src/alloc/sites_tests.rs, 86d58e50b)

    @Test("a_panicking_section_leaves_the_ones_after_it_and_the_table_intact")
    func aThrowingSectionLeavesTheOnesAfterItAndTheTableIntact() {
        enum SectionError: Error { case boom }
        let tracker = AllocTracker()
        tracker.contribute("before") { "one\n" }
        tracker.contribute("bad") { throw SectionError.boom }
        tracker.contribute("after") { "three\n" }

        var out = ""
        tracker.formatContributedSections(into: &out)
        #expect(out == "section before\none\nsection bad\n(panicked)\nsection after\nthree\n")
        // The error doesn't cost the table its sections: the next dump has them all again.
        #expect(tracker.contributedSectionNames == ["before", "bad", "after"])
    }

    @Test("a_section_that_contributes_another_does_not_deadlock_and_runs_it_on_the_next_dump")
    func aSectionThatContributesAnotherDoesNotDeadlockAndRunsItOnTheNextDump() {
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func testAndSet() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                let prev = fired
                fired = true
                return prev
            }
        }
        let tracker = AllocTracker()
        let once = OnceFlag()
        tracker.contribute("first") {
            if !once.testAndSet() {
                tracker.contribute("added") { "added\n" }
            }
            return "first\n"
        }
        tracker.contribute("second") { "second\n" }

        var out1 = ""
        tracker.formatContributedSections(into: &out1)
        #expect(out1 == "section first\nfirst\nsection second\nsecond\n")

        var out2 = ""
        tracker.formatContributedSections(into: &out2)
        #expect(out2 == "section first\nfirst\nsection second\nsecond\nsection added\nadded\n")
        #expect(tracker.contributedSectionNames == ["first", "second", "added"])
    }

    @Test("a_section_that_contributes_every_time_finishes_its_dump")
    func aSectionThatContributesEveryTimeFinishesItsDump() {
        let tracker = AllocTracker()
        tracker.contribute("always") {
            tracker.contribute("again") { "again\n" }
            return "always\n"
        }

        var out1 = ""
        tracker.formatContributedSections(into: &out1)
        #expect(out1 == "section always\nalways\n")

        var out2 = ""
        tracker.formatContributedSections(into: &out2)
        #expect(out2 == "section always\nalways\nsection again\nagain\n")
    }
}
