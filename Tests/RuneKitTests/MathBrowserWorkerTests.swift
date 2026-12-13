import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Browser math service bridge")
struct MathBrowserWorkerTests {
    private func job(_ source: String) -> MathWaitingJob {
        let key = MathKey(src: source, bodyPt: 14, ink: .white, scale: 1)
        return .init(key: key, emPt: 14, ink: .white, scale: 1)
    }

    @Test func transferFramePreservesWideAttemptIdsDelayAndUtf8() {
        let request = MathBrowserWorker.Request(kind: .post, worker: .init(0x8877665544332211),
            attempt: .init(0xFFEEDDCCBBAA9988), due: 43.01, bytes: Array("α".utf8))
        var packet = [UInt8](repeating: 0, count: request.byteCount)
        packet.withUnsafeMutableBytes { request.write($0, now: 1) }
        #expect(packet == [
            3, 0, 0, 0, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 43, 0, 0, 0, 0xCE, 0xB1
        ])
    }

    @Test func acceptedDisplayListProducesARasterAndAStaleAnswerCannotReplaceIt() throws {
        var results: [(String, MathRaster.Rasterized?)] = []
        let driver = MathBrowserWorker(finish: { results.append(($0.src, $1)) })
        let input = job("x^2")
        #expect(!driver.enqueue(input, now: 1))
        driver.enable()
        #expect(driver.enqueue(input, now: 1))
        let start = try #require(driver.next())
        #expect(start.kind == .spawn)
        #expect(start.bytes.starts(with: [0, 97, 115, 109]))
        #expect(driver.next()?.due == 5001)
        driver.receive(.ready, token: start.worker, now: 5)
        let pending = try #require(driver.next())
        #expect(pending.kind == .post && pending.worker == start.worker)
        #expect(pending.bytes == Array(input.key.src.utf8))
        #expect(driver.next()?.due == 255)
        let wire = try #require(KitMath.evalWireForProof("x^2"))
        #expect(!driver.receive(.answer, token: start.worker, bytes: wire, now: 15))
        #expect(results.isEmpty)
        #expect(driver.receive(.answer, token: pending.attempt, bytes: wire, now: 16))
        #expect(!driver.receive(.answer, token: pending.attempt, bytes: [], now: 16))
        try #require(results.count == 1 && results.first?.0 == input.key.src)
        let raster = try #require(results.first?.1)
        #expect(raster.byteLen > 0 && raster.widthPt > 0 && raster.heightPt > 0)
        #expect(driver.next() == nil)
    }

    @Test func workerDeadlinesStartAfterTheFrameAndDoNotSlideWhenRearmed() throws {
        let driver = MathBrowserWorker(loadGuest: { [1] }) { _, _ in }
        driver.enable()
        #expect(driver.enqueue(job("x"), now: 0))
        let worker = try #require(driver.next(now: 7000)?.worker)
        #expect(driver.next(now: 7001)?.due == 12001)
        driver.receive(.due, token: worker, now: 7100)
        #expect(driver.next(now: 7100)?.due == 12001)
        driver.receive(.ready, token: worker, now: 7200)
        let attempt = try #require(driver.next(now: 8650)?.attempt)
        #expect(driver.next(now: 8651)?.due == 8901)
        driver.receive(.due, token: attempt, now: 8900)
        #expect(driver.next(now: 8900)?.due == 8901)
        driver.receive(.due, token: attempt, now: 8901)
        #expect(driver.next(now: 8901)?.kind == .kill)
    }

    @Test func timeoutKillsOnlyTheOldWorkerAndReusesDecodedGuest() throws {
        var failures: [String] = []
        var decodes = 0
        let driver = MathBrowserWorker(loadGuest: { decodes += 1; return [1] }) { key, result in
            if result == nil { failures.append(key.src) }
        }
        driver.enable()
        #expect(driver.enqueue(job("first"), now: 1))
        #expect(driver.enqueue(job("second"), now: 2))
        let first = try #require(driver.next())
        _ = driver.next()
        driver.receive(.ready, token: first.worker, now: 3)
        let answer = try #require(driver.next())
        _ = driver.next()
        driver.receive(.due, token: answer.attempt, now: 254)
        #expect(failures == ["first"])
        #expect(driver.next()?.kind == .kill)
        let replacement = try #require(driver.next())
        _ = driver.next()
        #expect(replacement.kind == .spawn && replacement.worker != first.worker)
        #expect(decodes == 1)
        driver.receive(.crashed, token: first.worker, now: 255)
        #expect(driver.next() == nil)
        driver.receive(.ready, token: replacement.worker, now: 300)
        let second = try #require(driver.next())
        #expect(second.bytes == Array("second".utf8))
        driver.receive(.answer, token: second.attempt,
                       bytes: [UInt8](repeating: 0, count: MathWire.maxWireBytes + 1), now: 301)
        #expect(failures == ["first", "second"])
    }

    @Test func shutdownCancelsEveryOutstandingKeyWithoutInvokingItsCompletion() throws {
        let driver = MathBrowserWorker(loadGuest: { [1] }) { _, _ in
            Issue.record("Shutdown may not publish a result")
        }
        driver.enable()
        for i in 0..<MathWorkerMachine.maxQueued { #expect(driver.enqueue(job(String(i)), now: 0)) }
        #expect(!driver.enqueue(job("extra"), now: 1))
        let worker = try #require(driver.next()?.worker)
        driver.receive(.ready, token: worker, now: 2)
        let keys = driver.reset()
        #expect(keys.count == MathWorkerMachine.maxQueued)
        #expect(Set(keys.map(\.src)) == Set((0..<MathWorkerMachine.maxQueued).map(String.init)))
        #expect(!driver.enabled && driver.next() == nil)
        #expect(!driver.receive(.crashed, token: worker, now: 3))
    }

    @Test func missingGuestCompletesAFailedJobInsteadOfLeavingItPending() {
        var failed = false
        let driver = MathBrowserWorker(loadGuest: { nil }) { _, value in failed = value == nil }
        driver.enable()
        #expect(driver.enqueue(job("x"), now: 0))
        #expect(failed)
        #expect(driver.reset().isEmpty)
    }
}
