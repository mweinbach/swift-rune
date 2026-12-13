import Foundation
import Testing
@testable import Rune

@Suite("Android decoder frames and session controls")
struct AndroidVideoSessionTests {
    @Test func paddedPlanarAndPackedFilesUseOnlyActiveBytes() throws {
        let plane = Data([16, 16, 235, 235, 0, 0, 0, 16, 16, 235, 235])
        let frame = AndroidDecodedFrame(width: 4, height: 2, pixels: .yuv420(
            y: plane, yRowStride: 7, u: Data([128, 128]), uRowStride: 5, uPixelStride: 1,
            v: Data([128, 128]), vRowStride: 5, vPixelStride: 1
        ))
        let row: [UInt8] = [0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255]
        let bytes = try frame.byteFrame()
        #expect(bytes.format == .bgra)
        #expect(bytes.planes == [Data(row + row)])
        let rgba = AndroidDecodedFrame(width: 1, height: 2, pixels: .rgba8(
            data: Data([1, 2, 3, 4, 0xff, 0xff, 5, 6, 7, 8]), rowStride: 6
        ))
        #expect(try rgba.byteFrame().planes == [Data([3, 2, 1, 4, 7, 6, 5, 8])])
    }

    @Test func oddNv12AndNv21PlanesMatchPlanarColor() throws {
        func decode(_ u: Data, _ v: Data, row: Int, stride: Int) throws -> ByteFrame {
            try AndroidDecodedFrame(
                width: 3, height: 3, color: .bt601, fullRange: true, pixels: .yuv420(
                    y: Data([76, 76, 29, 76, 76, 29, 150, 150, 30]), yRowStride: 3,
                    u: u, uRowStride: row, uPixelStride: stride, v: v, vRowStride: row, vPixelStride: stride
                )
            ).byteFrame()
        }
        let planar = try decode(Data([85, 255, 44, 128]), Data([255, 107, 21, 128]), row: 2, stride: 1)
        let nv12 = Data([85, 255, 255, 107, 0, 44, 21, 128, 128])
        let nv21 = Data([255, 85, 107, 255, 0, 21, 44, 128, 128])
        #expect(try decode(nv12, nv12.dropFirst(), row: 5, stride: 2) == planar)
        #expect(try decode(nv21.dropFirst(), nv21, row: 5, stride: 2) == planar)
        let samples = planar.planes[0]
        #expect(samples[0] <= 2 && samples[1] <= 2 && samples[2] >= 253 && samples[3] == 255)
        #expect(samples[8] >= 253 && samples[9] <= 2 && samples[10] <= 2)
        #expect(samples[24] <= 2 && samples[25] >= 253 && samples[26] <= 2)
        #expect(planar.color.matrix == .bt709)
    }

    @Test func planeChecksAreOverflowSafeBeforeAllocation() {
        for (w, h): (UInt32, UInt32) in [(0, 1), (1, 0), (1, .max), (16_385, 1), (8192, 4097)] {
            #expect(throws: AndroidMediaError.self) { try AndroidMedia.validateFrameDimensions(width: w, height: h) }
        }
        #expect(throws: Never.self) { try AndroidMedia.validateFrameDimensions(width: 8192, height: 4096) }
        for (row, pixel) in [(0, 1), (1, 1), (4, 0), (4, 3), (.max, 2), (1, Int.max)] {
            #expect(throws: AndroidMediaError.self) {
                try AndroidMedia.checkPlaneBounds("U", length: 5, columns: 2, rows: 3, rowStride: row, pixelStride: pixel)
            }
        }
        #expect(throws: AndroidMediaError.self) {
            try AndroidDecodedFrame(width: 2, height: 2, pixels: .rgba8(data: Data(count: 15), rowStride: 8)).byteFrame()
        }
    }

    @Test func metadataRetainsTransferAndUprightOrientation() throws {
        for standard: Int32 in [2, 4] {
            let (full, info) = AndroidMedia.colorInfoFromMediaFormat(standard: standard, range: 1, transfer: 3)
            #expect(full && info == .bt601)
        }
        let pq = AndroidMedia.colorInfoFromMediaFormat(standard: 6, range: 2, transfer: 6)
        #expect(!pq.fullRange && pq.color == .init(matrix: .bt2020, transfer: .pq, gamut: .bt2020))
        let hlg = AndroidMedia.colorInfoFromMediaFormat(standard: 6, range: 1, transfer: 7)
        #expect(hlg.color.transfer == .hlg)
        let normal = AndroidMedia.colorInfoFromMediaFormat(standard: 0, range: 0, transfer: 1)
        #expect(normal.color.transfer == .linear && normal.color.matrix == .bt709)
        let status = AndroidSessionStatus(ready: true, durationUs: 5_500_000, width: 320, height: 180,
                                          rotationDegrees: -90, fps: 60, hasAudio: true)
        let meta = try status.metadata(kind: .video)
        #expect(meta.size?.0 == 180 && meta.size?.1 == 320)
        #expect(meta.reportedFrameDuration == 1 / 60.0 && meta.duration == 5.5 && meta.hasSound)
        #expect(try status.metadata(kind: .audio).size == nil)
        #expect(AndroidMedia.orientation(degrees: 450) == .rotate90CW)
        #expect(AndroidMedia.orientation(degrees: 180) == .rotate180)
        #expect(AndroidMedia.orientation(degrees: 54) == .up)
    }

    @Test func clockRateAndPtsBoundaries() {
        #expect(AndroidMedia.microseconds(.nan) == 0)
        #expect(AndroidMedia.microseconds(.greatestFiniteMagnitude) == .max)
        #expect(AndroidMedia.microseconds(0.002) == 2000)
        #expect(AndroidMedia.seconds(-1) == nil)
        for fps: Float in [-10, .nan, 0, 2000] { #expect(AndroidMedia.frameDuration(fps) == nil) }
        #expect(AndroidMedia.frameTiming(ptsUs: 101_500, clockUs: 100_000, rate: 1) == .presentNow)
        #expect(AndroidMedia.frameTiming(ptsUs: 150_000, clockUs: 100_000, rate: 2) == .waitMs(25))
        #expect(AndroidMedia.frameTiming(ptsUs: 150_000, clockUs: 100_000, rate: 0.5) == .waitMs(100))
        #expect(AndroidMedia.frameTiming(ptsUs: 54_999, clockUs: 100_000, rate: 1) == .dropLate)
        #expect(AndroidMedia.frameTiming(ptsUs: .max, clockUs: .min, rate: .nan) == .waitMs(5000))
        #expect(AndroidMedia.gain(muted: true, volume: 0.5) == 0)
        #expect(AndroidMedia.gain(muted: false, volume: .nan) == 0)
        #expect(AndroidMedia.gain(muted: false, volume: 2) == 1)
    }

    @Test func localFilesContentStreamsAndHeaders() throws {
        #expect(try AndroidMedia.validateURL(" content://media/external/12 ") == "content://media/external/12")
        #expect(try AndroidMedia.validateURL("file://localhost/media/test.mp4") == "file:///media/test.mp4")
        #expect(try AndroidMedia.validateURL("https://a/b") == "https://a/b")
        for invalid in ["", "file://remote/a", "http://", "x://local", "relative", "content://", "http://a/b\r\nX"] {
            #expect(throws: AndroidMediaError.self) { try AndroidMedia.validateURL(invalid) }
        }
        for pair in [("  ", "ok"), ("bad:name", "ok"), ("a", "bad\nvalue"), ("x", "\0")] {
            #expect(throws: AndroidMediaError.self) { try AndroidMedia.validateHeaders([pair]) }
        }
        let empty = MediaStream.fromBytes(Data(), mime: "video/mp4", ext: "mp4")
        #expect(throws: AndroidMediaError.self) { try AndroidMedia.resolve(.stream(empty), headers: []) }
        let bytes = MediaStream.fromBytes(Data([1]), mime: "video/mp4", ext: "mp4")
        #expect(try AndroidMedia.resolve(.stream(bytes), headers: []) == .stream(bytes))
    }

    @Test func racedSessionCommandsBecomeIdempotent() {
        var state = AndroidMedia.SessionState.idle
        #expect(state.step(.open) == .startOpen)
        #expect(state.step(.open) == .none)
        #expect(state.step(.prepared) == .none)
        #expect(state.step(.setRate(100)) == .applyRate(64))
        #expect(state.step(.seekStart(-1)) == .beginSeek(0))
        #expect(state.step(.seekComplete) == .finishSeek)
        #expect(state.step(.backgroundStop) == .pauseAudioAndDecode)
        #expect(state.step(.foregroundResume) == .resumeAfterBackground)
        #expect(state.step(.endOfStream) == .pauseAudioAndDecode)
        #expect(state.step(.setRate(0)) == .none)
        #expect(state.step(.seekStart(2)) == .beginSeek(2))
        #expect(state.step(.close) == .stopAndRelease)
        #expect(state.step(.close) == .none)
        #expect(state.step(.setRate(1)) == .none)
        #expect(state.step(.fail) == .none)
        #expect(state == .closed)
    }

    #if !os(WASI)
    private final class Session: AndroidPlayerSession, AndroidPlayerFactory, @unchecked Sendable {
        var current = AndroidSessionStatus()
        var rate: Float = 0
        var volume: Float = 0
        var muted = true
        var stopped = 0
        var opened = 0
        var paused = 0
        var seeks: [Int64] = []
        var exact: [Bool] = []
        var restarts: [Float] = []
        var stills: [Int64] = []
        var next: AndroidDecodedFrame?

        func open(_ spec: AndroidOpenSpec) -> any AndroidPlayerSession {
            opened += 1
            muted = spec.muted
            volume = spec.volume
            return self
        }
        func probeMetadata(_ source: AndroidSourceSpec, headers: [(name: String, value: String)],
                           videoEnabled: Bool) -> AndroidSessionStatus { current }
        func decodeStill(_ source: AndroidSourceSpec, headers: [(name: String, value: String)],
                         atUs: Int64) throws -> AndroidDecodedFrame {
            stills.append(atUs)
            guard let next else { throw AndroidMediaError("no picture") }
            return next
        }
        func status() -> AndroidSessionStatus { current }
        func setRate(_ rate: Float) { self.rate = rate }
        func setVolume(_ volume: Float) { self.volume = volume }
        func setMuted(_ muted: Bool) { self.muted = muted }
        func seek(to positionUs: Int64, exact: Bool) { seeks.append(positionUs); self.exact.append(exact) }
        func restart(rate: Float) { restarts.append(rate); current.ended = false; current.positionUs = 0 }
        func takeFrame() -> AndroidDecodedFrame? { defer { next = nil }; return next }
        func pauseForBackground() { paused += 1 }
        func close() { stopped += 1 }
    }

    private func makePlayer(_ factory: Session) -> AndroidVideoPlayback {
        let registry = AndroidPlayers()
        registry.install(factory)
        registry.install(Session()) // The first installed host retains ownership.
        let bytes = MediaStream.fromBytes(Data([42]), mime: "video/mp4", ext: "mp4")
        return AndroidVideoPlayback(request: MediaRequest(source: .stream(bytes)), registry: registry, playbackEnabled: { true })
    }

    @Test func playerTurnsHandleRotationSeeksLoopingAndFailures() throws {
        let host = Session()
        let playback = makePlayer(host)
        let first = playback.drive()
        #expect(first.active && first.due != nil && host.opened == 1)
        #expect(playback.state.state == .loading)
        host.current = AndroidSessionStatus(ready: true, durationUs: 4_000_000, positionUs: 500_000,
                                            width: 1920, height: 1080, rotationDegrees: 90, fps: 30, hasAudio: true)
        host.next = AndroidDecodedFrame(width: 2, height: 2, rotationDegrees: 90, ptsUs: 500_000,
            pixels: .yuv420(y: Data([16, 235, 16, 235]), yRowStride: 2,
                            u: Data([128]), uRowStride: 1, uPixelStride: 1,
                            v: Data([128]), vRowStride: 1, vPixelStride: 1))
        playback.edit {
            VideoPhases.phaseStep(&$0, .play)
            $0.muted = false
            $0.volume = 0.75
            $0.looping = true
        }
        var pictures = 0
        let turn = playback.drive { frame, rotation, _ in
            #expect(frame.format == .bgra && rotation == .rotate90CW)
            #expect(playback.state.state == .playing) // Re-entry from publication must not block.
            pictures += 1
        }
        #expect(turn.active && turn.due != nil && pictures == 1)
        #expect(playback.state.size?.0 == 1080 && playback.state.size?.1 == 1920)
        #expect(playback.state.presented == 0.5 && playback.time == 0.5)
        #expect(host.rate == 1 && host.volume == 0.75 && !host.muted)
        playback.send(.seek(2))
        #expect(host.seeks == [2_000_000] && host.exact == [true])
        host.current.ended = true
        host.current.positionUs = 4_000_000
        host.current.seeking = true
        #expect(playback.drive().active && host.restarts.isEmpty)
        host.current.seeking = false
        #expect(playback.drive().active)
        #expect(host.restarts == [1])
        host.current.error = "MediaCodec decoder error"
        let failed = playback.drive()
        #expect(!failed.active && failed.due == nil && host.stopped == 1)
        #expect(playback.state.state == .failed("MediaCodec decoder error"))
        playback.release()
        #expect(host.stopped == 1)
    }

    @Test func virtualClockChargesOnlyNewSamplesAndThumbnailUsesReturnedPTS() throws {
        let session = Session()
        session.current = AndroidSessionStatus(ready: true, durationUs: 1_000_000, width: 2, height: 1,
                                               rotationDegrees: 90, fps: 25)
        session.next = AndroidDecodedFrame(width: 2, height: 1, rotationDegrees: 90, ptsUs: 10_000, color: .srgb,
                                           pixels: .rgba8(data: Data([10, 20, 30, 255, 40, 50, 60, 255]), rowStride: 8))
        let source: MediaSource = .stream(.fromBytes([7], mime: "video/mp4", ext: "mp4"))
        let registry = AndroidPlayers()
        registry.install(session)
        let clip = AndroidVideoPlayback(request: .init(source: source, playing: true), registry: registry,
                                        playbackEnabled: { false })
        let surface = NativeSurface(id: 4)
        _ = clip.virtualPull(clock: 0, surface: surface)
        let first = try #require(surface.currentFrame())
        #expect(first.orient == .rotate90CW)
        let repeated = clip.virtualPull(clock: 0.01, surface: surface)
        #expect(repeated.decode == .zero)
        #expect(clip.state.presented == 0.01)
        _ = clip.virtualPull(clock: 0.2, surface: surface)
        #expect(session.stills == [0, 200_000])
        clip.send(.seek(0.21))
        _ = clip.virtualPull(clock: 0.2, surface: surface)
        #expect(session.stills == [0, 200_000, 210_000])
        #expect(session.opened == 0)
        let reader = try AndroidThumbnailDecoder(source: source, headers: [], registry: registry)
        let thumb = try reader.decode(at: 0.3, maxSize: 2, precision: .exact).get()
        #expect(thumb.width == 1 && thumb.height == 2 && thumb.actualTime == 0.01)
        #expect(session.stills.last == 300_000)
    }

    @Test func corruptPictureAndTeardownCannotLeakOrReopen() {
        let factory = Session()
        let playback = makePlayer(factory)
        factory.current = AndroidSessionStatus(ready: true, durationUs: 3_000_000, width: 64, height: 48)
        playback.send(.play)
        playback.pauseForBackground()
        #expect(!playback.state.isPlaying && factory.paused == 1)
        factory.next = AndroidDecodedFrame(width: 2, height: 2, pixels: .rgba8(data: Data(count: 3), rowStride: 8))
        var pushed = false
        let failure = playback.drive { _, _, _ in pushed = true }
        #expect(!failure.active && !pushed && factory.stopped == 1 && playback.state.isFailed)
        playback.release()
        playback.release()
        playback.send(.play)
        #expect(!playback.drive().active && factory.opened == 1 && factory.stopped == 1)
    }
    #endif
}
