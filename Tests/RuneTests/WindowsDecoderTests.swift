import Foundation
#if canImport(CRuneMedia)
import CRuneMedia
#endif
import Testing
@testable import Rune

@Suite("Windows decoder queue, generation and presentation")
struct WindowsDecoderTests {
    typealias W = WindowsVideoState

    #if canImport(CRuneMedia)
    @Test func onlyStreamingSoftwareVideoRebuildsOnSeek() {
        var state = RuneMFReaderState()
        #expect(rune_mf_reader_rebuild_on_seek(&state, 1) == 0)
        rune_mf_reader_read(&state)
        #expect(rune_mf_reader_rebuild_on_seek(&state, 1) == 1)
        #expect(state.streaming == 0)
        rune_mf_reader_read(&state)
        #expect(rune_mf_reader_rebuild_on_seek(&state, 0) == 0)
        rune_mf_reader_hardware(&state)
        #expect(rune_mf_reader_rebuild_on_seek(&state, 1) == 0)
        #expect(state.streaming == 1 && state.hardware == 1)
    }
    #endif

    @Test func oldLateAndFlushedPicturesAreReturnedToTheDecoder() {
        var inbox = W.Inbox<Int, UInt>()
        for (number, pts) in [0.0, 1, 2, 3, 4, 5].enumerated() {
            let empty = inbox.push(.init(generation: number < 2 ? 1 : 2, pts: pts, payload: number))
            #expect(empty == (number == 0))
        }
        #expect(inbox.take(generation: 2, pick: .hold) == nil)
        #expect(inbox.unread.map(\.payload) == [0, 1])
        #expect(inbox.take(generation: 2, pick: .first)?.payload == 2)
        #expect(inbox.take(generation: 2, pick: .due(4.8))?.payload == 4)
        #expect(inbox.unread.map(\.payload) == [0, 1, 3])
        #expect(inbox.frames.map(\.payload) == [5])
        inbox.pushPresented(.init(generation: 2, pts: 6, payload: 6), now: 7)
        #expect(inbox.presented(generation: 2) == 6)
        #expect(inbox.presented(generation: 3) == nil)
        #expect(inbox.touchedAt == 7)
        #expect(inbox.unread.map(\.payload) == [0, 1, 3, 5])
        inbox.flush()
        #expect(inbox.unread.map(\.payload) == [0, 1, 3, 5, 6])
        #expect(inbox.frames.isEmpty)
        #expect(inbox.presented(generation: 2) == nil)
        #expect(inbox.eos == .open)
    }

    @Test func seekBurstsCanReleaseUndrawnSlotsWithoutACompletedPresentation() {
        var inbox = W.Inbox<UInt64, Int>()
        var values = [UInt64](repeating: 0, count: 6)
        var submitted: UInt64 = 0
        for generation: UInt32 in 1...24 {
            inbox.flush()
            for discarded in inbox.unread {
                if let slot = values.firstIndex(of: discarded.payload) { values[slot] = 0 }
            }
            inbox.unread.removeAll(keepingCapacity: true)
            for _ in 0..<2 {
                guard let slot = values.firstIndex(of: 0) else {
                    Issue.record("The decoder exhausted its texture slots without a draw")
                    return
                }
                submitted += 1
                values[slot] = submitted
                inbox.push(.init(generation: generation, pts: Double(submitted), payload: submitted))
            }
            #expect(inbox.take(generation: generation + 1, pick: .first) == nil)
        }
        #expect(submitted == 48)
    }

    @Test func seekingLeavesTheInboxUnlockedAndOnlyTheNewestRequestWins() {
        let pipe = W.Pipe<Int, Int>()
        pipe.withInbox { $0.seek = .init(to: 1, generation: 1) }
        var requests: [UInt32] = []
        pipe.landSeeks { ask in
            requests.append(ask.generation)
            if ask.generation == 1 {
                pipe.withInbox {
                    $0.seek = .init(to: 2, generation: 2)
                    $0.seek = .init(to: 3, generation: 3, exact: false)
                }
            } else {
                #expect(!ask.exact)
            }
        }
        #expect(requests == [1, 3])
        pipe.withInbox { $0.seek = .init(to: 4, generation: 4) }
        #expect(throws: CocoaError(.fileReadUnknown)) {
            try pipe.landSeeks { _ in throw CocoaError(.fileReadUnknown) }
        }
        #expect(pipe.withInbox { $0.seek } == nil)
        #if !os(WASI)
        #expect(!pipe.wait(patience: 0.001) { $0.frames.isEmpty })
        Thread.detachNewThread {
            _ = pipe.withInbox { $0.push(.init(generation: 4, pts: 4, payload: 4)) }
            pipe.poke()
        }
        #expect(pipe.wait(patience: 1) { $0.frames.isEmpty })
        #endif
    }

    @Test func presentationFollowsClockNudgesAndCapsStarvation() throws {
        let initial = W.Anchor(at: 42, pos: 2, rate: 1)
        let corrected = W.Anchor(at: 42, pos: 2.01, rate: 1)
        let old = try #require(W.layerDue(initial: initial, current: initial, pts: 2.5))
        let new = try #require(W.layerDue(initial: initial, current: corrected, pts: 2.5))
        #expect(abs(old - new - 0.01) < 0.000001)
        #expect(W.layerDue(initial: initial, current: nil, pts: 2.5) == nil)
        #expect(W.layerDue(initial: initial, current: .init(at: 42, pos: 2, rate: 2), pts: 2.5) == nil)
        #expect(W.superseded(pos: 0.2, pts: 0.1, frame: 1 / 60, sinceLastPresentSeconds: 0.1))
        #expect(!W.superseded(pos: 0.4, pts: 0.1, frame: 1 / 60, sinceLastPresentSeconds: 0.25))
        #expect(!W.superseded(pos: 0.4, pts: 0.1, frame: 1 / 60, sinceLastPresentSeconds: nil))
    }

    @Test func decoderArbitratesPicturesAndSoundWithoutStarvingEither() {
        #expect(W.nextRead(sound: false, picture: false, landed: false, burst: 0) == nil)
        #expect(W.nextRead(sound: true, picture: false, landed: true, burst: 12) == .sound)
        #expect(W.nextRead(sound: true, picture: true, landed: false, burst: 0) == .picture)
        for burst: UInt32 in 0...10 {
            #expect(W.nextRead(sound: true, picture: true, landed: true, burst: burst) ==
                    (burst < W.soundBurst ? .sound : .picture))
        }
        #expect(W.mutedAudioTarget(clockPos: 4, front: 9, frame: 0.25, layered: false, hasVideo: true) == 3.9)
        #expect(W.mutedAudioTarget(clockPos: 9, front: 4, frame: 0.25, layered: true, hasVideo: true) == 3.9)
        #expect(W.mutedAudioTarget(clockPos: 9, front: nil, frame: 0.25, layered: false, hasVideo: true) == nil)
        #expect(W.nextLoopEpoch(epoch: 0, duration: 10, audioEnd: 12.5) == 12.5)
        #expect(W.drainEnd(epoch: 0, duration: 0, videoEnd: 9.9, audioEnd: 12.5) == 12.5)
        #expect(W.drainEnd(epoch: 2, duration: 10, videoEnd: 10, audioEnd: 9) == 12)
    }

    #if os(Windows) && canImport(CRuneMedia)
    @Test(.timeLimit(.minutes(1)))
    func concurrentSoftwareReadersCanSeekRepeatedly() async throws {
        let source = try DesktopMediaSource(request: .init(source: .file(mediaFixtureURL("rgbw.mp4"))))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    let reader = try DesktopMediaDecoder(source: source, kind: .video, headless: true)
                    reader.setThumbnailPrecision(.exact)
                    for second in [0.7, 0.1, 0.6, 0.3, 0.92, 0.02, 0.5] {
                        #expect(try reader.frame(at: second) != nil)
                    }
                }
            }
            try await group.waitForAll()
        }
    }
    #endif
}
