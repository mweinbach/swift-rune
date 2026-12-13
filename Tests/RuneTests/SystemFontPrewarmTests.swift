import Foundation
import Testing
@testable import Rune

@Suite("System fallback prewarming and shared file registration")
struct SystemFontPrewarmTests {
    @Test func evictDropsTheValueAndRebuildsLazily() {
        let slot = WarmSlot<Int>()
        var initialized = 0
        var evicted = 0
        func create() -> Int { initialized += 1; return initialized }
        #expect(!slot.evict { evicted += 1 })
        #expect(slot.with(create: create) { $0 } == 1)
        #expect(slot.with(create: create) { $0 } == 1)
        #expect(slot.isInitialized)
        #expect(slot.evict { evicted += 1 })
        #expect(!slot.isInitialized)
        #expect(!slot.evict { evicted += 1 })
        #expect(evicted == 1)
        #expect(slot.with(create: create) { $0 } == 2)
        #expect(initialized == 2)
    }

    @Test func queryIdentityIsScopedByScriptAndLocale() {
        func key(_ sample: Unicode.Scalar, _ locale: String, mono: Bool = false) -> FontFallbackQuery {
            FontFallbackQuery(slot: .cjk, locale: locale, mono: mono, sample: sample).canonical
        }
        #expect(key("設", "zh") == key("漢", "zh-CN"))
        #expect(key("置", "zh-Hans") == key("漢", "zh-Hans-CN"))
        #expect(key("漢", "zh-Hant") == key("漢", "zh-TW"))
        #expect(key("漢", "zh") != key("漢", "zh-HK"))
        #expect(key("漢", "ja") != key("漢", "ko"))
        #expect(key("漢", "zh") != key("漢", "zh", mono: true))
        #expect(key("あ", "ja") != key("ア", "ja"))
        #expect(key("あ", "ja") == key("き", ""))
    }

    @Test func sharedAndPrivateRegistrationsDoNotAliasEachOther() {
        let a = TextSystem(), b = TextSystem()
        let local = TextSystem(config: FontConfig().systemFonts(false))
        #expect(a.loadedSystemFontFiles === b.loadedSystemFontFiles)
        #expect(a.loadedSystemFontFiles !== local.loadedSystemFontFiles)
        #expect(local.loadedSystemFontFiles.count == 0)
        #expect(local.privateSystemFontBytes == 0)
    }

    #if !os(WASI)
    private final class Count: @unchecked Sendable {
        let lock = NSLock()
        private var total = 0
        private var order = [Int]()
        func next() -> Int { lock.withLock { total += 1; return total } }
        func push(_ n: Int) { lock.withLock { order.append(n) } }
        var number: Int { lock.withLock { total } }
        var sequence: [Int] { lock.withLock { order } }
    }

    @Test func aBlockedInitializerDoesNotBlockPrewarmOrEviction() {
        let slot = WarmSlot<Int>()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let calls = Count()
        slot.prewarm(enabled: { false }, create: { calls.next() })
        #expect(!slot.isInitialized)
        slot.prewarm(enabled: { true }, create: {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
            return calls.next()
        }, after: { calls.push(1) }, onEvict: { calls.push(2); done.signal() })
        #expect(entered.wait(timeout: .now() + 5) == .success)
        slot.prewarm(enabled: { true }, create: { calls.next() })
        #expect(!slot.evict { calls.push(0) })
        #expect(calls.number == 0)
        release.signal()
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(!slot.isInitialized)
        #expect(calls.sequence == [1, 2])
        #expect(slot.with(create: { calls.next() }) { $0 } == 2)
    }

    @Test func prewarmFollowupReleasesTheCollectionLock() {
        let slot = WarmSlot<Int>()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        slot.prewarm(enabled: { true }, create: { 42 }, after: {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
        }, onEvict: { done.signal() })
        #expect(entered.wait(timeout: .now() + 5) == .success)
        #expect(slot.with(create: { 0 }) { $0 } == 42)
        #expect(!slot.evict())
        #expect(slot.isInitialized)
        release.signal()
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(!slot.isInitialized)
    }

    @Test func preloadedRegistrationsNeverReopenFiles() throws {
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let collection = LoadedSystemFonts()
        let file = FontFileReference(path: "memory-only.ttf", face: 0)
        let answer = SystemFontAnswer(name: "Inter", file: file, data: inter)
        DispatchQueue.concurrentPerform(iterations: 20) { _ in _ = collection.adopt(answer) }
        #expect(collection.count == 1)
        #expect(collection.familyNames == ["Inter"])
        #expect(collection.load(file, name: "Another") == "Inter")
        #expect(collection.contains(file))
        #expect(collection.heapBytes >= file.path.utf8.count)
        let missing = FontFileReference(path: file.path, face: 16)
        #expect(collection.adopt(.init(name: "Other", file: missing, data: inter)) == nil)
        #expect(collection.count == 1)
        #expect(collection.contains(missing))
        #expect(collection.familyNames == ["Inter"])
    }

    @Test func workerDrainsTheBurstInOrderAndCanRestart() {
        let worker = OnDemandFontWorker<Int>()
        let calls = Count()
        let done = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        for i in 0..<25 {
            worker.enqueue(i) { value in
                if value == 0 { _ = gate.wait(timeout: .now() + 5) }
                calls.push(value)
                done.signal()
            }
        }
        gate.signal()
        for _ in 0..<25 { #expect(done.wait(timeout: .now() + 5) == .success) }
        let limit = Date().addingTimeInterval(5)
        while worker.isRunning, Date() < limit { Thread.sleep(forTimeInterval: 0.001) }
        #expect(!worker.isRunning)
        #expect(worker.completedJobs == 25)
        #expect(calls.sequence == Array(0..<25))
        worker.enqueue(99) { value in calls.push(value); done.signal() }
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(calls.sequence.last == 99)
    }
    #endif
}

#if !os(WASI)
extension SystemFontPrewarmTests {
    @Test(arguments: [false, true])
    func concurrentEnqueueDoesNotAcknowledgeJobsBehindAFailedStart(_ secondStarts: Bool) {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let startup = Count(), replies = Count(), ran = Count()
        let finished = DispatchGroup()
        let worker = OnDemandFontWorker<Int>(name: "retry") { _, entry in
            if startup.next() == 1 {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                return false
            }
            if secondStarts { Thread.detachNewThread { entry() } }
            return secondStarts
        }
        func submit(_ n: Int) {
            finished.enter()
            DispatchQueue.global().async {
                if worker.enqueue(n, run: { ran.push($0) }) { replies.push(n) }
                finished.leave()
            }
        }
        submit(1)
        #expect(entered.wait(timeout: .now() + 5) == .success)
        submit(2)
        release.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        let limit = Date().addingTimeInterval(5)
        while worker.isRunning, Date() < limit { Thread.sleep(forTimeInterval: 0.001) }
        #expect(startup.number == 2)
        #expect(!worker.isRunning)
        #expect(replies.sequence == (secondStarts ? [2] : []))
        #expect(ran.sequence == replies.sequence)
    }

    @Test(arguments: [false, true])
    func interruptedWorkerRearmsOrAbortsEveryQueuedJob(_ restart: Bool) {
        enum Interrupted: Error { case load }
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let startup = Count(), ran = Count(), aborted = Count()
        let worker = OnDemandFontWorker<Int>(name: "interrupt") { _, entry in
            if startup.next() == 2 && !restart { return false }
            Thread.detachNewThread { entry() }
            return true
        }
        let done = DispatchSemaphore(value: 0)
        for n in 1...3 {
            let accepted = worker.enqueue(n, run: { n in
                if n == 1 {
                    entered.signal()
                    _ = release.wait(timeout: .now() + 5)
                    throw Interrupted.load
                }
                ran.push(n)
                done.signal()
            }, onAbort: { n in
                aborted.push(n)
                done.signal()
            })
            #expect(accepted)
            if n == 1 { #expect(entered.wait(timeout: .now() + 5) == .success) }
        }
        release.signal()
        for _ in 1...3 { #expect(done.wait(timeout: .now() + 5) == .success) }
        #expect(startup.number == 2)
        #expect(ran.sequence == (restart ? [2, 3] : []))
        #expect(aborted.sequence == (restart ? [1] : [1, 2, 3]))
    }

    @Test func failedStartupRollsBackNamedAndScriptPendingSlots() {
        let startup = Count()
        let worker = OnDemandFontWorker<FontFallbackQuery>(name: "blocked") { _, _ in
            _ = startup.next()
            return false
        }
        let system = AsyncSystemFonts(jobs: SystemFontJobs(worker: worker))
        system.setWaker({})
        let family = "Test Missing Family " + UUID().uuidString
        let script = FontFallbackQuery(slot: .script("Qaaa"), locale: "pa-Arab-PK", mono: true, sample: "ن")
        for _ in 1...2 {
            #expect(system.needsNames(family))
            #expect(!system.request(.named(family)))
            #expect(!system.request(script))
            #expect(system.pendingFamilies.isEmpty)
            #expect(!system.isReady)
        }
        #expect(startup.number == 4)
    }
}
#endif
