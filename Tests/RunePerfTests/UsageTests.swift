import Foundation
import Testing
@testable import RunePerf

@Suite("Process usage and thread traffic")
struct UsageTests {
    @Test func memoryOnlySamplingOmitsDescriptorsAndCPU() {
        let usage = Procwatch.memoryUsage()
        #expect(usage.cpuTime == nil && usage.fds == nil)
        #if os(Linux) || os(Windows) || os(macOS)
        #expect((usage.resident ?? 0) > 0)
        #endif
        #if os(Linux) || os(Windows)
        #expect((usage.residentPeak ?? 0) >= (usage.resident ?? 0))
        #expect(usage.footprint == nil && usage.footprintPeak == nil)
        #if os(Linux)
        #expect(usage.privateCommit == nil)
        #expect(usage.anonymousResident != nil)
        #else
        #expect((usage.privateCommit ?? 0) > 0)
        if let anonymous = usage.anonymousResident {
            #expect(anonymous > 0 && anonymous <= (usage.resident ?? 0))
        }
        #endif
        #elseif os(macOS)
        #expect((usage.footprint ?? 0) > 0)
        #expect((usage.footprintPeak ?? 0) > 0)
        #elseif os(Android)
        assertAndroidMemory(usage)
        #else
        #expect(usage == Usage())
        #endif
    }

    @Test func optionalPlatformCountersAreSampledIndependently() {
        let usage = Procwatch.usage()
        #if os(Linux) || os(Windows) || os(macOS)
        #expect((usage.resident ?? 0) > 0)
        #expect(usage.cpuTime != nil)
        #elseif os(Android)
        #expect(usage.cpuTime != nil)
        #endif
        #if os(Linux)
        #expect(usage.residentPeak != nil && usage.anonymousResident != nil)
        #expect(usage.fds == nil && usage.privateCommit == nil)
        #elseif os(Windows)
        #expect(usage.residentPeak != nil && usage.privateCommit != nil)
        #elseif os(macOS)
        #expect(usage.footprint != nil && usage.footprintPeak != nil)
        #expect(usage.fds != nil && usage.anonymousResident == nil)
        #elseif os(Android)
        assertAndroidMemory(usage)
        #else
        #expect(usage == Usage())
        #endif
        #if os(Windows) || os(Linux) || os(Android)
        #expect(usage.footprint == nil && usage.footprintPeak == nil)
        #expect(RunePerf.sampleUsage().footprintBytes == nil)
        #endif
    }

    #if os(Android)
    private func assertAndroidMemory(_ usage: Usage) {
        if let rss = usage.resident {
            #expect(rss > 0)
            if let peak = usage.residentPeak { #expect(peak >= rss) }
            if let anon = usage.anonymousResident { #expect(anon <= rss) }
        }
        #expect(usage.fds == nil && usage.privateCommit == nil)
    }
    #endif

    @Test func androidProcfsAndCpuCanFailIndependently() {
        let status = Array("Name:\tapp\nUid:\t10721\nTHP_enabled:\t0\nVmHWM:\t 184320 kB\nVmRSS:\t 143360 kB\nRssFile:\t61440 kB\n".utf8)
        func read() -> Usage {
            var done = false
            return Usage.parseLinuxStatus { buffer in
                if done { return 0 }
                done = true
                buffer.copyBytes(from: status)
                return status.count
            }
        }
        let memory = Usage(resident: 143360 * 1024, residentPeak: 184320 * 1024)
        #expect(read() == memory)
        #expect(Usage.procUsage(memory: read, cpu: { nil }) == memory)
        #expect(Usage.procUsage(memory: { Usage() }, cpu: { .milliseconds(22) }) == Usage(cpuTime: .milliseconds(22)))
        var complete = memory
        complete.cpuTime = .seconds(1)
        #expect(Usage.procUsage(memory: read, cpu: { .seconds(1) }) == complete)
    }

    @Test func procStatusRejectsMalformedTruncatedAndOversizedLines() {
        func parse(_ bytes: [UInt8], failAfter: Bool = false) -> Usage {
            var offset = 0
            return Usage.parseLinuxStatus { buffer in
                let n = min(7, bytes.count - offset)
                if n == 0 { return failAfter ? -1 : 0 }
                buffer.copyBytes(from: bytes[offset..<(offset + n)])
                offset += n
                return n
            }
        }
        var bytes = Array("Name:\tbad".utf8)
        bytes += [255, 254]
        bytes += Array("\nFDSize:\t256\nThreads:\t12\nRssAnon:\t   0 kB\nOversized:".utf8)
        bytes += [UInt8](repeating: 120, count: 600)
        bytes += Array("\nVmHWM:\t 2048 kB\nVmRSS:\t 1024 kB\r\n".utf8)
        #expect(parse(bytes) == Usage(resident: 1 << 20, residentPeak: 2 << 20, anonymousResident: 0))
        #expect(parse(bytes, failAfter: true) == Usage())
        let mixed = Array("VmRSS: 100 MB\nVmHWM: 18014398509481984 kB\nRssAnon: 64 kB\n".utf8)
        #expect(parse(mixed) == Usage(anonymousResident: 64 * 1024))
        let malformed = Array("VmRSS: 1kB\nVmHWM: 50 kB extra\nRssAnon:\t\n".utf8)
        #expect(parse(malformed) == Usage())
        let truncated = Array("VmHWM: 512 kB\nVmRSS: 128 kB".utf8)
        #expect(parse(truncated) == Usage(residentPeak: 512 * 1024))
    }

    @Test func tickTimebaseAndTimevalConversionsHandleCarriesAndBounds() {
        #expect(Usage.duration(ticks: 0, 0, numerator: 1, denominator: 1) == .zero)
        #expect(Usage.duration(ticks: 18_000_000, 6_000_000, numerator: 125, denominator: 3) == .seconds(1))
        #expect(Usage.duration(ticks: 1, 0, numerator: 125, denominator: 3) == .nanoseconds(41))
        let full = Usage.duration(ticks: .max, .max, numerator: 125, denominator: 3)
        #expect(full == .seconds(1_537_228_672_809 as Int64) + .nanoseconds(129_301_250))
        #expect(Usage.duration(ticks: 1, 2, numerator: 0, denominator: 1) == nil)
        #expect(Usage.duration(ticks: 1, 2, numerator: 1, denominator: 0) == nil)
        #expect(Usage.duration(ticks: .max, .max, numerator: .max, denominator: 1) == nil)
        let win = Usage.duration(ticks: UInt64.max, UInt64.max, numerator: 100, denominator: 1)
        #expect(win == .seconds(3_689_348_814_741 as Int64) + .nanoseconds(910_323_000))
        let linux = Usage.duration(userSeconds: .max, userMicros: 999_999, systemSeconds: .max, systemMicros: 999_999)
        #expect(linux == .seconds(UInt64.max) + .nanoseconds(999_998_000))
        #expect(Usage.duration(userSeconds: 0, userMicros: 999_999, systemSeconds: 0, systemMicros: 999_999)
                == .seconds(1) + .nanoseconds(999_998_000))
        #expect(Usage.duration(userSeconds: 0, userMicros: -1, systemSeconds: 0, systemMicros: 0) == nil)
    }

    @Test func windowsMemoryReadsOnlyFieldsReportedBySuccessfulCalls() {
        let word = MemoryLayout<UInt>.stride
        let ex = 8 + 9 * word
        let ex2 = ex + word + 8
        var attempts: [Int] = []
        func fill(_ buffer: UnsafeMutableRawBufferPointer) {
            attempts.append(buffer.count)
            #expect(Int(buffer.load(as: UInt32.self)) == buffer.count)
            buffer.storeBytes(of: UInt(60), toByteOffset: 8, as: UInt.self)
            buffer.storeBytes(of: UInt(52), toByteOffset: 8 + word, as: UInt.self)
            buffer.storeBytes(of: UInt(72), toByteOffset: ex - word, as: UInt.self)
            if buffer.count == ex2 { buffer.storeBytes(of: UInt(43), toByteOffset: ex, as: UInt.self) }
        }
        let all = Usage.readWindowsMemory { fill($0); return true }
        #expect(all == Usage(resident: 52, residentPeak: 60, privateCommit: 72, anonymousResident: 43))
        #expect(attempts == [ex2])
        attempts = []
        let fallback = Usage.readWindowsMemory { fill($0); return $0.count == ex }
        #expect(attempts == [ex2, ex])
        #expect(fallback == Usage(resident: 52, residentPeak: 60, privateCommit: 72))
        let truncated = Usage.readWindowsMemory { buffer in
            fill(buffer)
            buffer.storeBytes(of: UInt32(ex - word), as: UInt32.self)
            return true
        }
        #expect(truncated == Usage(resident: 52, residentPeak: 60))
        #expect(Usage.readWindowsMemory { fill($0); return false } == Usage())
    }

    @Test func threadTrafficIsReadOnlyAndPreservesWatermark() {
        let tracker = ProcessCountingAllocator()
        #expect(tracker.threadTraffic() == nil && tracker.liveBytes() == nil)
        tracker.recordAlloc(size: 100)
        #expect(tracker.takeAllocatedBytes() == nil)
        tracker.recordRealloc(oldSize: 100, newSize: 200)
        tracker.recordDealloc(size: 200)
        let expected = ThreadTraffic(requests: 2, bytes: 300)
        #expect(tracker.threadTraffic() == expected && tracker.liveBytes() == 0)
        #expect(tracker.takeAllocatedBytes() == 200)
        #expect(tracker.threadTraffic() == expected)
    }
}
