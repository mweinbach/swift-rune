import Foundation
import Testing
@testable import Rune

@Suite("Video thumbnail extraction batches")
struct ThumbnailBatchTests {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var visits = [Double]()
        private var active = 0, peak = 0, wakes = 0

        func opened() { lock.withLock { active += 1; peak = max(active, peak) } }
        func closed() { lock.withLock { active -= 1 } }
        func sample(_ time: Double) { lock.withLock { visits.append(time) } }
        func wake() { lock.withLock { wakes += 1 } }
        var count: Int { lock.withLock { wakes } }
        var maximum: Int { lock.withLock { peak } }
        var order: [Double] { lock.withLock { visits } }
    }

    private final class Decoder: ThumbnailDecoderProtocol, Sendable {
        let recorder: Recorder
        let begin: @Sendable (Double) -> Void
        let drop: @Sendable () -> Void
        init(_ recorder: Recorder, begin: @escaping @Sendable (Double) -> Void = { _ in },
             drop: @escaping @Sendable () -> Void = {}) {
            self.recorder = recorder
            self.begin = begin
            self.drop = drop
            recorder.opened()
        }
        deinit { recorder.closed(); drop() }
        func decode(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
            recorder.sample(time)
            begin(time)
            return .success(.init(width: 1, height: 1, rgba: [200, 100, 20, 255], actualTime: time + 0.01))
        }
    }

    @Test func deduplicateSortAndReturnTimesInRequestOrder() throws {
        let recorder = Recorder()
        let provider = MediaStream.fromBytes([1], mime: "video/mp4", ext: "mp4")
        let times = [3.0, -1.0, 1.0, 0.0, 3.0]
        let request = Thumbnails.request(provider).times(times.lazy).at(.infinity)
            .maxSize(.max).header("X-Media", "redacted-value").header("x-media", "secret-value")
        #expect(request.headers.count == 1)
        #expect(!request.debugDescription.contains("secret-value"))
        let batch = request.startWithDecoder { _, headers, maxSize, precision in
            #expect(headers.first?.1 == "secret-value")
            #expect(maxSize == THUMBNAIL_MAX_SIDE && precision == .exact)
            return .success(Decoder(recorder))
        }
        batch.wait()
        #expect(batch.isDone && batch.completed == 6 && batch.count == 6)
        #expect(recorder.order == [0, 1, 3])
        for (index, requested) in times.enumerated() {
            let frame = try #require(batch.frame(index))
            #expect(frame.requestedTime == requested && frame.actualTime == max(requested, 0) + 0.01)
            #expect(frame.isReady && frame.pixels.rgbaBytes() == [200, 100, 20, 255])
        }
        #expect(batch.frame(5)?.error == "invalid timestamp")
        #expect(batch.frame(-1) == nil && batch.frame(6) == nil)
        let empty = ThumbnailRequest.new(URL(fileURLWithPath: "/missing/clip.mp4")).startWithDecoder { _, _, _, _ in
            Issue.record("An empty batch opened a decoder")
            return .failure("unexpected open")
        }
        #expect(empty.isEmpty && empty.isDone)
    }

    @Test func queuedCancellationSettlesClonedFramesEvenWithoutPollingTheBatch() {
        let slot = Thumbnail(requestedTime: 1)
        let recorder = Recorder()
        let state = ThumbnailBatchState(source: .parse("queued.mp4"), headers: [], maxSize: 320, precision: .exact,
                                        frames: [slot], plan: [.init(at: 1, slots: [0])],
                                        waker: Waker { recorder.wake() })
        let batch = Thumbnails(state: state)
        batch.cancel()
        #expect(slot.isSettled && !slot.isReady && slot.error == "cancelled")
        #expect(recorder.count == 1)
        batch.cancel()
        #expect(recorder.count == 1 && batch.isDone && batch.completed == 1)
    }

    #if !os(WASI)
    @Test func progressCatchesUpReplacementWakerAndStaysSilentOnceDone() throws {
        let first = Recorder(), second = Recorder()
        let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let dropped = DispatchSemaphore(value: 0)
        defer { proceed.signal() }
        let batch = Thumbnails.request("batch.mp4").times([0, 1, 2]).waker(Waker { first.wake() })
            .startWithDecoder { _, _, _, _ in
                .success(Decoder(first, begin: { time in
                    if time == 1 { entered.signal(); _ = proceed.wait(timeout: .now() + 10) }
                }, drop: { dropped.signal() }))
            }
        try #require(entered.wait(timeout: .now() + 10) == .success)
        #expect(first.count == 1 && batch.completed == 1)
        #expect(batch.frame(0)?.isReady == true && batch.frame(1)?.isReady == false)
        batch.setWaker(Waker { second.wake() })
        #expect(second.count == 1)
        proceed.signal()
        batch.wait()
        try #require(dropped.wait(timeout: .now() + 10) == .success)
        #expect(first.count == 1 && second.count == 4)
        batch.cancel()
        #expect(second.count == 4 && batch.isDone && batch.completed == 3)
    }

    @Test func releasingABatchCancelsWorkButKeepsLandedThumbnailsReadable() throws {
        let count = Recorder()
        let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { proceed.signal() }
        var batch: Thumbnails? = Thumbnails.request("batch.mp4").times([0, 1, 2])
            .startWithDecoder { _, _, _, _ in
                .success(Decoder(count, begin: { time in
                    if time == 1 { entered.signal(); _ = proceed.wait(timeout: .now() + 10) }
                }, drop: { release.signal() }))
            }
        try #require(entered.wait(timeout: .now() + 10) == .success)
        let first = try #require(batch?.frame(0))
        let last = try #require(batch?.frame(2))
        #expect(first.isReady && !last.isReady)
        batch = nil
        proceed.signal()
        try #require(release.wait(timeout: .now() + 10) == .success)
        #expect(first.isReady && first.actualTime == 0.01)
        #expect(last.isSettled && last.error == "cancelled")
        #expect(count.order == [0, 1])
    }

    @Test func twentyBatchesShareAtMostFourDecoders() {
        let count = Recorder()
        let batches = (0..<20).map { index in
            Thumbnails.request("batch.mp4").at(Double(index)).startWithDecoder { _, _, _, _ in
                .success(Decoder(count, begin: { _ in Thread.sleep(forTimeInterval: 0.005) }))
            }
        }
        for batch in batches {
            batch.wait()
            #expect(batch.isDone && batch.frame(0)?.isReady == true)
        }
        #expect(count.order.count == 20)
        #expect((1...4).contains(count.maximum))
    }
    #endif
}
