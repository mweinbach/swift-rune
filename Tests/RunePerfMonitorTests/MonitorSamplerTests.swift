import Foundation
import Testing
@testable import RunePerfMonitor

@Suite("Process history and sampling")
struct MonitorSamplerTests {
    @Test func delayedSamplesAreIgnoredAndReclaimsPreserveFullCounterRange() throws {
        var history = ProcessHistory()
        func sample(_ seconds: Double, _ rss: UInt64) -> MemorySample {
            MemorySample(at: seconds, usage: Usage(resident: rss << 20), heapLiveBytes: 1_024)
        }
        history.push(sample(0, 100))
        history.push(sample(2, 102))
        history.push(sample(5, 105))
        history.push(sample(1, 500))
        let slope = try #require(history.rssBytesPerSecond)
        #expect(abs(slope - 1_048_576) < 1)
        #expect(history.samples.count == 3)
        history.recordRestReclaim(at: 6, beforeRss: 120 << 20, afterRss: 100 << 20)
        #expect(history.lastRestReclaim == RestReclaim(at: 6, deltaBytes: 20_971_520))
        history.recordRestReclaim(at: 7, beforeRss: 100 << 20, afterRss: 110 << 20)
        #expect(history.lastRestRssDropBytes == -10_485_760)
        history.recordRestReclaim(at: 8, beforeRss: 0, afterRss: .max)
        #expect(history.lastRestRssDropBytes?.description == "-18446744073709551615")

        #expect(!history.isExportHistoryAllocated && history.exportSampleCount == 0)
        history.setExportRecording(true)
        history.push(sample(5, 107))
        history.push(sample(5, 108))
        #expect(history.samples.count == 3 && history.samples.last?.usage.resident == 108 << 20)
        #expect(history.exportSampleCount == 1 && history.exportSamples.last?.usage.resident == 108 << 20)
        for i in 6...300 { history.push(sample(Double(i), UInt64(i))) }
        #expect(history.exportSampleCount == 240 && history.samples.count == 24)
        #expect(history.exportSamples.map(\.at) == (61...300).map { Double($0) })
        #expect(history.samples.map(\.at) == (277...300).map { Double($0) })
        let frozen = history
        history.push(sample(300, 888))
        #expect(frozen.exportSamples.last?.usage.resident == 300 << 20)
        #expect(history.exportSamples.last?.usage.resident == 888 << 20)
        history.clear()
        #expect(history.isExportHistoryAllocated && history.exportSampleCount == 0 && history.samples.isEmpty)
        #expect(history.rssBytesPerSecond == nil && history.lastRestReclaim == nil)
        history.releaseExportHistory()
        #expect(!history.isExportHistoryAllocated)
    }

    @Test func staleReaderAndWorkerGenerationsNeverOverwriteNewerState() throws {
        var worker = SamplingWorkerState()
        #expect(worker.phase == .stopped && worker.request() == .none)
        worker.subscribe()
        #expect(worker.request() == .spawn(1))
        #expect(worker.phase == .requested)
        let firstRead = worker.beginRead()
        let a = try #require(firstRead)
        worker.unsubscribe()
        let sample = MemorySample(at: 10, usage: Usage(resident: 123_456), heapLiveBytes: 1)
        #expect(!worker.completeRead(a, sample: sample) && worker.phase == .stopped)
        worker.subscribe()
        #expect(worker.request() == .spawn(2))
        worker.workerExited(1)
        #expect(worker.phase == .requested && worker.request() == .none)
        let secondRead = worker.beginRead()
        let b = try #require(secondRead)
        worker.workerExited(1)
        #expect(worker.phase == .reading(queued: false))
        #expect(worker.request() == .none)
        worker.workerExited(1)
        #expect(worker.phase == .reading(queued: true))
        worker.unsubscribe()
        worker.subscribe()
        #expect(worker.generation != b)
        let continueWorker = worker.completeRead(b, sample: sample)
        #expect(continueWorker)
        #expect(worker.latest == nil && worker.phase == .requested)
        let thirdRead = worker.beginRead()
        let c = try #require(thirdRead)
        let didFinish = worker.completeRead(c, sample: sample)
        #expect(didFinish)
        worker.workerExited(1)
        #expect(worker.latest == sample && worker.phase == .idle)
        #expect(worker.request() == .wake)
        worker.workerExited(2)
        #expect(worker.phase == .stopped)
        #expect(worker.request() == .spawn(3))
        worker.workerExited(3)
        #expect(worker.phase == .stopped)
    }

    #if !os(WASI)
    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let end = monitorNow() + 2
        while !condition() && monitorNow() < end { Thread.sleep(forTimeInterval: 0.005) }
        return condition()
    }

    @Test func demandDrivenSamplerClearsLatestOnLastLeaseDrop() throws {
        let sampler = ProcessSampler()
        #expect(sampler.latest == nil && sampler.activeLeases == 0)
        do {
            let first = sampler.subscribe()
            let second = sampler.subscribe()
            try withExtendedLifetime((first, second)) {
                #expect(sampler.activeLeases == 2 && sampler.latest == nil)
                first.request()
                try #require(waitUntil { sampler.latest != nil })
                #expect(sampler.latest?.at.isFinite == true)
            }
        }
        #expect(sampler.latest == nil && sampler.activeLeases == 0)
    }

    @Test func staleInflightCompletionIsDiscardedAndRequestsCoalesce() throws {
        let reading = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let sampler = ProcessSampler {
            reading.signal()
            _ = release.wait(timeout: .now() + 2)
            return MemorySample(at: monitorNow(), usage: Usage())
        }
        do {
            let lease = sampler.subscribe()
            lease.request()
            try #require(reading.wait(timeout: .now() + 2) == .success)
            withExtendedLifetime(lease) {}
        }
        #expect(sampler.activeLeases == 0)
        let current = sampler.subscribe()
        try withExtendedLifetime(current) {
            for _ in 0..<50 { current.request() }
            release.signal()
            try #require(reading.wait(timeout: .now() + 2) == .success)
            #expect(sampler.latest == nil)
            release.signal()
            try #require(waitUntil { sampler.latest != nil })
            #expect(reading.wait(timeout: .now() + 0.02) == .timedOut)
        }
    }
    #endif
}
