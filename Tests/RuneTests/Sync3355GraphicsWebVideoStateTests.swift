import Foundation
import XCTest
@testable import Rune

// Port of `crates/rune-media/src/video/web/tests.rs` (upstream `dad596564`,
// "play video and audio in the browser").

private enum Command: Equatable {
    case create(url: String, kind: MediaKind, muted: Bool, volume: Float)
    case drop
    case setMuted(Bool)
    case setVolume(Float)
    case seek(at: Double, exact: Bool)
    case setRate(Float)
    case restart(Float)
    case primePlay(Float)
    case cancelPrimePlay
    case armRvfc
    case uploadFrame(frameId: UInt64, pts: Double)
}

private struct FakeMediaHost: WebMediaHost {
    var exists = false
    var kind: MediaKind
    var readyState: UInt16 = 0
    var duration: Double = .nan
    var size: (UInt32, UInt32) = (0, 0)
    var currentTimeValue: Double = 0.0
    var endedValue = false
    var seekingValue = false
    var error: (UInt16, String)? = nil
    var rvfcToken: UInt64 = 0
    var rvfcMediaTime: Double? = nil
    var eventToken: UInt64 = 0
    var tracker: WebVideo.FrameUploadTracker
    var failCreate: String? = nil
    var failUpload: String? = nil
    var commands: [Command] = []

    init(kind: MediaKind, rvfcSupported: Bool) {
        self.kind = kind
        self.tracker = WebVideo.FrameUploadTracker(rvfcSupported: rvfcSupported)
    }

    mutating func loadMetadata(_ duration: Double, _ size: (UInt32, UInt32)) {
        readyState = WebVideo.haveMetadata
        self.duration = duration
        self.size = size
    }

    mutating func loadFirstFrame() {
        readyState = WebVideo.haveCurrentData
        eventToken += 1
    }

    mutating func emitRvfc(_ mediaTime: Double) {
        readyState = WebVideo.haveCurrentData
        currentTimeValue = mediaTime
        rvfcToken += 1
        rvfcMediaTime = mediaTime
        seekingValue = false
    }

    mutating func emitSeeked(_ at: Double) {
        readyState = WebVideo.haveCurrentData
        currentTimeValue = at
        endedValue = false
        seekingValue = false
        eventToken += 1
    }

    var uploadCount: Int {
        commands.filter { if case .uploadFrame = $0 { return true } else { return false } }.count
    }

    var hasElement: Bool { exists }

    mutating func createElement(url: String, kind: MediaKind, muted: Bool, volume: Float) -> Result<Void, PhaseErrorMessage> {
        if let failCreate { return .failure(PhaseErrorMessage(failCreate)) }
        exists = true
        self.kind = kind
        commands.append(.create(url: url, kind: kind, muted: muted, volume: volume))
        return .success(())
    }

    mutating func dropElement() {
        if exists {
            exists = false
            commands.append(.drop)
        }
    }

    mutating func item(kind: MediaKind) -> VideoPhases.PhaseItem {
        WebVideo.itemFromDom(error: error.map { (code: $0.0, message: $0.1) }, readyState: readyState,
                             duration: duration, width: size.0, height: size.1, kind: kind)
    }

    func meta(kind: MediaKind) -> VideoPhases.PhaseMeta? {
        WebVideo.parseMetadata(duration: duration, width: size.0, height: size.1, kind: kind)
    }

    mutating func setMuted(_ muted: Bool) { commands.append(.setMuted(muted)) }
    mutating func setVolume(_ volume: Float) { commands.append(.setVolume(volume)) }

    mutating func seek(to at: Double, exact: Bool) {
        endedValue = false
        seekingValue = true
        commands.append(.seek(at: at, exact: exact))
    }

    mutating func setRate(_ rate: Float) { commands.append(.setRate(rate)) }

    mutating func restart(rate: Float) {
        currentTimeValue = 0.0
        endedValue = false
        commands.append(.restart(rate))
    }

    mutating func primePlay(rate: Float) { commands.append(.primePlay(rate)) }
    mutating func cancelPrimePlay() { commands.append(.cancelPrimePlay) }

    var currentTime: Double { currentTimeValue }
    var seeking: Bool { seekingValue }
    var ended: Bool { endedValue }

    mutating func armVideoFrame() { commands.append(.armRvfc) }

    mutating func maybePushFrame(nextId: () -> UInt64) -> Result<Double?, PhaseErrorMessage> {
        let sample = WebVideo.FrameSample(readyState: readyState, width: size.0, height: size.1,
                                          rvfcToken: rvfcToken, rvfcMediaTime: rvfcMediaTime,
                                          eventToken: eventToken, currentTime: currentTimeValue)
        guard let pts = tracker.shouldUpload(sample) else { return .success(nil) }
        if let failUpload { return .failure(PhaseErrorMessage(failUpload)) }
        let frameId = nextId()
        tracker.markUploaded(rvfcToken: rvfcToken, eventToken: eventToken, pts: pts)
        commands.append(.uploadFrame(frameId: frameId, pts: pts))
        return .success(pts)
    }
}

private func meta(_ duration: Double, _ size: (UInt32, UInt32)?) -> VideoPhases.PhaseMeta {
    VideoPhases.PhaseMeta(duration: duration, size: size, frame: VIDEO_DEFAULT_FRAME, sound: true)
}

private func ok(_ r: Result<String, PhaseErrorMessage>) -> String? {
    if case .success(let s) = r { return s }
    return nil
}

private func err(_ r: Result<String, PhaseErrorMessage>) -> String? {
    if case .failure(let e) = r { return e.message }
    return nil
}

final class Sync3355GraphicsWebVideoStateTests: XCTestCase {
    func testValidateSourceAcceptsUrlsAndRelativeAssetsAndRejectsHeadersAndLocalPaths() {
        XCTAssertEqual(ok(WebVideo.validateSource(url: "https://cdn.example.com/clip.mp4", headers: [])),
                       "https://cdn.example.com/clip.mp4")
        XCTAssertEqual(ok(WebVideo.validateSource(url: "blob:https://example.com/abc", headers: [])),
                       "blob:https://example.com/abc")
        XCTAssertEqual(ok(WebVideo.validateSource(path: "sounds/tap.m4a", headers: [])), "sounds/tap.m4a")
        XCTAssertEqual(ok(WebVideo.validateSource(path: "/media/clip.mp4", headers: [])), "/media/clip.mp4")
        // `MediaSource` forms keep relative paths relative (the document base URL resolves them).
        XCTAssertEqual(ok(WebVideo.validateSource(.file(URL(fileURLWithPath: "sounds/tap.m4a")), headers: [])),
                       "sounds/tap.m4a")
        XCTAssertEqual(ok(WebVideo.validateSource(.file(URL(fileURLWithPath: "/media/clip.mp4")), headers: [])),
                       "/media/clip.mp4")
        XCTAssertEqual(ok(WebVideo.validateSource(MediaSource.parse("https://cdn.example.com/clip.mp4"), headers: [])),
                       "https://cdn.example.com/clip.mp4")

        // Custom HTTP headers must fail loudly without leaking secret header values.
        let secret = "Bearer super-secret-token"
        let e = err(WebVideo.validateSource(url: "https://cdn.example.com/clip.mp4",
                                            headers: [(name: "Authorization", value: secret)])) ?? ""
        XCTAssertTrue(e.contains("header"), "error must explain header restriction: \(e)")
        XCTAssertFalse(e.contains(secret), "error must never leak header values: \(e)")

        // file:// URLs and Windows drive paths are rejected.
        let fileErr = err(WebVideo.validateSource(url: "file:///tmp/clip.mp4", headers: [])) ?? ""
        XCTAssertTrue(fileErr.contains("file://"), fileErr)
        XCTAssertNotNil(err(WebVideo.validateSource(MediaSource.parse("file:///tmp/clip.mp4"), headers: [])))
        let driveErr = err(WebVideo.validateSource(path: "C:\\clips\\a.mp4", headers: [])) ?? ""
        XCTAssertTrue(driveErr.contains("local filesystem"), driveErr)
        XCTAssertNotNil(err(WebVideo.validateSource(url: "   ", headers: [])))
        XCTAssertNotNil(err(WebVideo.validateSource(path: "  ", headers: [])))
        XCTAssertEqual(ok(WebVideo.validateSource(url: "é/猫.mp4", headers: [])), "é/猫.mp4")
    }

    func testMapMediaErrorCoversHtml5CodesAndAppendsDetails() {
        XCTAssertTrue(WebVideo.mapMediaError(code: 1, message: "").contains("aborted"))
        XCTAssertTrue(WebVideo.mapMediaError(code: 2, message: "").contains("network"))
        XCTAssertTrue(WebVideo.mapMediaError(code: 3, message: "").contains("decoding"))
        XCTAssertTrue(WebVideo.mapMediaError(code: 4, message: "").contains("CORS"))
        XCTAssertTrue(WebVideo.mapMediaError(code: 99, message: "").contains("failed"))
        XCTAssertEqual(WebVideo.mapMediaError(code: 4, message: "DEMUXER_ERROR_COULD_NOT_OPEN"),
                       "media source or format is not supported (or blocked by CORS): DEMUXER_ERROR_COULD_NOT_OPEN")
    }

    func testParseMetadataHandlesVideoAudioAndInvalidValues() {
        XCTAssertNil(WebVideo.parseMetadata(duration: .nan, width: 640, height: 360, kind: .video))
        XCTAssertNil(WebVideo.parseMetadata(duration: -1.0, width: 640, height: 360, kind: .video))
        XCTAssertNil(WebVideo.parseMetadata(duration: 10.0, width: 0, height: 360, kind: .video))
        XCTAssertNil(WebVideo.parseMetadata(duration: 10.0, width: 640, height: 0, kind: .video))
        XCTAssertEqual(WebVideo.parseMetadata(duration: 12.5, width: 1920, height: 1080, kind: .video), meta(12.5, (1920, 1080)))
        XCTAssertEqual(WebVideo.parseMetadata(duration: 3.25, width: 0, height: 0, kind: .audio), meta(3.25, nil))
        // Live streams report +Infinity duration.
        let live = WebVideo.parseMetadata(duration: .infinity, width: 1280, height: 720, kind: .video)
        XCTAssertEqual(live, meta(.infinity, (1280, 720)))
        // ...and the frame grid saturates instead of trapping (Rust `as i64`).
        XCTAssertEqual(live?.frames, Int64.max)
        XCTAssertEqual(live?.frameIndex(1.0), 30)
    }

    func testItemFromDom() {
        XCTAssertEqual(WebVideo.itemFromDom(error: nil, readyState: 0, duration: .nan, width: 0, height: 0, kind: .video), .loading)
        XCTAssertEqual(WebVideo.itemFromDom(error: nil, readyState: 1, duration: 4, width: 0, height: 0, kind: .video), .loading)
        XCTAssertEqual(WebVideo.itemFromDom(error: nil, readyState: 1, duration: 4, width: 2, height: 2, kind: .video), .ready)
        XCTAssertEqual(WebVideo.itemFromDom(error: nil, readyState: 1, duration: 4, width: 0, height: 0, kind: .audio), .ready)
        XCTAssertEqual(WebVideo.itemFromDom(error: (code: 2, message: ""), readyState: 4, duration: 4, width: 2, height: 2, kind: .video),
                       .failed(.custom("network error while loading media")))
    }

    func testClassifyAndApplyPlayErrors() {
        XCTAssertEqual(WebVideo.classifyPlayError(name: "AbortError", message: "interrupted"), .ignore)
        XCTAssertEqual(WebVideo.classifyPlayError(name: "NotAllowedError", message: "autoplay"), .pause)
        XCTAssertEqual(WebVideo.classifyPlayError(name: "NotSupportedError", message: "bad codec"),
                       .fail("media format is not supported: bad codec"))
        XCTAssertEqual(WebVideo.classifyPlayError(name: "NotSupportedError", message: " "),
                       .fail("media format is not supported by this browser"))
        XCTAssertEqual(WebVideo.classifyPlayError(name: "Whatever", message: ""), .ignore)

        var c = VideoPhases.PhaseControl()
        c.open(.success(meta(5.0, (320, 180))))
        VideoPhases.phaseStep(&c, .play)
        XCTAssertEqual(c.state, .playing)
        // AbortError leaves playback untouched.
        XCTAssertFalse(WebVideo.applyPlayError(&c, .ignore))
        XCTAssertEqual(c.state, .playing)
        // NotAllowedError cleanly pauses so a later user gesture can retry.
        XCTAssertTrue(WebVideo.applyPlayError(&c, .pause))
        XCTAssertEqual(c.state, .ready)
        XCTAssertFalse(WebVideo.applyPlayError(&c, .pause), "already paused")
        // NotSupportedError transitions to Failed.
        XCTAssertTrue(WebVideo.applyPlayError(&c, .fail("unsupported")))
        XCTAssertEqual(c.state, .failed("unsupported"))
        XCTAssertFalse(WebVideo.applyPlayError(&c, .fail("again")))
    }

    func testFrameUploadTrackerSkipsRedundantUploadsWhenPausedOrUnchanged() {
        func sample(_ readyState: UInt16, _ rvfcToken: UInt64, _ rvfcMediaTime: Double?, _ eventToken: UInt64,
                    _ currentTime: Double) -> WebVideo.FrameSample {
            WebVideo.FrameSample(readyState: readyState, width: 640, height: 360, rvfcToken: rvfcToken,
                                 rvfcMediaTime: rvfcMediaTime, eventToken: eventToken, currentTime: currentTime)
        }
        var tracker = WebVideo.FrameUploadTracker(rvfcSupported: true)
        // Before HAVE_CURRENT_DATA: no upload.
        XCTAssertNil(tracker.shouldUpload(sample(WebVideo.haveMetadata, 0, nil, 0, 0.0)))
        // First decoded frame uploads once.
        XCTAssertEqual(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 1, 0.0)), 0.0)
        tracker.markUploaded(rvfcToken: 0, eventToken: 1, pts: 0.0)
        // Repeated pulls with no new rVFC or event token skip GPU upload.
        XCTAssertNil(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 1, 0.0)))
        XCTAssertNil(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 1, 0.0)))
        // New rVFC frame uploads with its mediaTime.
        XCTAssertEqual(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 1, 0.033, 1, 0.04)), 0.033)
        tracker.markUploaded(rvfcToken: 1, eventToken: 1, pts: 0.033)
        // Same rVFC token skips upload.
        XCTAssertNil(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 1, 0.033, 1, 0.04)))
        // Seeked event bumps event_token and uploads.
        XCTAssertEqual(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 1, 0.033, 2, 4.5)), 4.5)
        tracker.markUploaded(rvfcToken: 1, eventToken: 2, pts: 4.5)
        XCTAssertNil(tracker.shouldUpload(sample(WebVideo.haveCurrentData, 1, 0.033, 2, 4.5)))

        // Fallback without rVFC tracks currentTime changes and still skips when paused.
        var fallback = WebVideo.FrameUploadTracker(rvfcSupported: false)
        XCTAssertEqual(fallback.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 0, 0.0)), 0.0)
        fallback.markUploaded(rvfcToken: 0, eventToken: 0, pts: 0.0)
        XCTAssertNil(fallback.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 0, 0.0)))
        XCTAssertEqual(fallback.shouldUpload(sample(WebVideo.haveCurrentData, 0, nil, 0, 0.05)), 0.05)
    }

    func testVideoLifecyclePlayPauseSeekLoopEndAndZeroPausedUploads() {
        let source = MediaSource.parse("https://cdn.example.com/demo.mp4")
        var c = VideoPhases.PhaseControl()
        var host = FakeMediaHost(kind: .video, rvfcSupported: true)
        let t0 = 1000.0
        func turn(_ dt: Double) -> Bool {
            WebVideo.runWebTurn(&c, source: source, headers: [], host: &host, now: t0 + dt, pushVideo: true)
        }

        // 1. First pull creates the detached <video> element and stays loading.
        XCTAssertTrue(turn(0))
        XCTAssertEqual(c.state, .loading)
        guard case .create(_, .video, true, _)? = host.commands.first else {
            return XCTFail("expected a muted video create first, got \(host.commands)")
        }
        XCTAssertEqual(host.uploadCount, 0)

        // 2. Metadata + first frame arrive -> Ready, first frame uploaded once, paused -> inactive.
        host.loadMetadata(10.0, (1280, 720))
        host.loadFirstFrame()
        XCTAssertFalse(turn(0.05), "paused ready clip with landed first frame must be idle")
        XCTAssertEqual(c.state, .ready)
        XCTAssertEqual(c.duration, 10.0)
        XCTAssertEqual(c.size?.0, 1280)
        XCTAssertEqual(c.size?.1, 720)
        XCTAssertEqual(c.presented, 0.0)
        XCTAssertEqual(host.uploadCount, 1)
        XCTAssertNil(WebVideo.nextDue(c, rvfcSupported: true, now: t0), "paused clip sleeps with no deadline")

        // 3. Subsequent pulls while paused perform ZERO uploads.
        XCTAssertFalse(turn(0.1))
        XCTAssertEqual(host.uploadCount, 1)

        // 4. Play at 1.5x with volume 0.5 unmuted -> reconciles commands and arms rVFC.
        c.muted = false
        c.volume = 0.5
        VideoPhases.phaseStep(&c, .rate(1.5))
        VideoPhases.phaseStep(&c, .play)
        host.commands.removeAll()
        XCTAssertTrue(turn(0.12))
        XCTAssertEqual(c.state, .playing)
        XCTAssertTrue(host.commands.contains(.setMuted(false)))
        XCTAssertTrue(host.commands.contains(.setVolume(0.5)))
        XCTAssertTrue(host.commands.contains(.setRate(1.5)))
        XCTAssertTrue(host.commands.contains(.armRvfc))
        XCTAssertEqual(host.uploadCount, 0, "no new rVFC frame yet, so zero GPU upload")
        XCTAssertNotNil(WebVideo.nextDue(c, rvfcSupported: true, now: t0), "rVFC-backed playing clip uses heartbeat deadline")
        XCTAssertNil(WebVideo.nextDue(c, rvfcSupported: false, now: t0), "without rVFC the surface pull paces playback")

        // 5. rVFC delivers a new frame -> uploads once, updates presented time and time.
        host.emitRvfc(1.25)
        host.commands.removeAll()
        XCTAssertTrue(turn(0.15))
        XCTAssertEqual(host.uploadCount, 1)
        XCTAssertEqual(c.presented, 1.25)
        XCTAssertEqual(c.time, 1.25)

        // 6. Pause -> SetRate(0.0), idle, zero uploads.
        VideoPhases.phaseStep(&c, .pause)
        host.commands.removeAll()
        XCTAssertFalse(turn(0.2))
        XCTAssertEqual(c.state, .ready)
        XCTAssertTrue(host.commands.contains(.setRate(0.0)))
        XCTAssertEqual(host.uploadCount, 0)

        // 7. Seek while paused -> Seeking until seeked frame lands.
        VideoPhases.phaseStep(&c, .seekFast(6.0))
        host.commands.removeAll()
        XCTAssertTrue(turn(0.22))
        XCTAssertTrue(c.isSeeking)
        XCTAssertTrue(host.commands.contains(.seek(at: 6.0, exact: false)))
        XCTAssertNotNil(WebVideo.nextDue(c, rvfcSupported: true, now: t0), "a paused seek heartbeats until it lands")
        host.emitSeeked(6.0)
        XCTAssertFalse(turn(0.26))
        XCTAssertFalse(c.isSeeking)
        XCTAssertEqual(c.presented, 6.0)
        XCTAssertEqual(host.uploadCount, 1)

        // 8. Looping end restarts cleanly from 0; non-looping end reaches Ended.
        c.looping = true
        VideoPhases.phaseStep(&c, .play)
        _ = turn(0.3)
        host.currentTimeValue = 10.0
        host.endedValue = true
        host.commands.removeAll()
        let genBefore = c.generation
        XCTAssertTrue(turn(0.35))
        XCTAssertTrue(host.commands.contains(.restart(1.5)))
        XCTAssertEqual(c.state, .playing)
        XCTAssertGreaterThan(c.generation, genBefore)

        // Now finish without looping.
        c.looping = false
        host.emitRvfc(0.1)
        _ = turn(0.4)
        host.currentTimeValue = 10.0
        host.endedValue = true
        XCTAssertFalse(turn(0.45))
        XCTAssertEqual(c.state, .ended)
    }

    func testAudioLifecyclePrimesPlayWhileLoadingAndHandlesErrors() {
        let source = MediaSource.file(URL(fileURLWithPath: "sounds/tap.m4a"))
        var c = VideoPhases.PhaseControl(kind: .audio, muted: false)
        var host = FakeMediaHost(kind: .audio, rvfcSupported: false)
        let t0 = 50.0
        func turn(_ now: Double) -> Bool {
            WebVideo.runWebTurn(&c, source: source, headers: [], host: &host, now: now, pushVideo: false)
        }

        // User presses play inside a click handler before metadata loads -> primes play() immediately.
        VideoPhases.phaseStep(&c, .play)
        XCTAssertTrue(turn(t0))
        XCTAssertEqual(host.commands.first, .create(url: "sounds/tap.m4a", kind: .audio, muted: false, volume: 1.0))
        XCTAssertTrue(host.commands.contains(.primePlay(1.0)))
        XCTAssertEqual(host.uploadCount, 0)

        // Metadata arrives -> Ready + Playing, zero frame uploads.
        host.loadMetadata(2.0, (0, 0))
        host.commands.removeAll()
        XCTAssertTrue(turn(t0 + 0.03))
        XCTAssertEqual(c.state, .playing)
        XCTAssertEqual(c.duration, 2.0)
        XCTAssertNil(c.size)
        XCTAssertEqual(host.uploadCount, 0)

        // A browser seek can land at a keyframe far from the original target.
        VideoPhases.phaseStep(&c, .seekFast(1.8))
        _ = turn(t0)
        XCTAssertTrue(c.isSeeking)
        host.emitSeeked(1.0)
        _ = turn(t0)
        XCTAssertFalse(c.isSeeking)
        XCTAssertEqual(c.time, 1.0)

        // Updating the metadata after opening keeps the reported duration current.
        host.duration = 2.5
        _ = turn(t0)
        XCTAssertEqual(c.duration, 2.5)

        // MediaError drops the element and fails the clip cleanly.
        host.error = (4, "MEDIA_ERR_SRC_NOT_SUPPORTED")
        host.commands.removeAll()
        XCTAssertFalse(turn(t0 + 0.06))
        guard case .failed(let message) = c.state else { return XCTFail("expected failure, got \(c.state)") }
        XCTAssertTrue(message.contains("CORS"), message)
        XCTAssertFalse(host.hasElement)
        XCTAssertTrue(host.commands.contains(.drop))
    }

    func testHeadersAndCreateAndUploadFailuresFailTheClip() {
        var c = VideoPhases.PhaseControl()
        var host = FakeMediaHost(kind: .video, rvfcSupported: true)
        let secret = "Bearer t0ps3cret"
        XCTAssertFalse(WebVideo.runWebTurn(&c, source: .parse("https://x.test/a.mp4"),
                                           headers: [(name: "Authorization", value: secret)],
                                           host: &host, now: 0, pushVideo: true))
        guard case .failed(let m) = c.state else { return XCTFail("headers must fail the player") }
        XCTAssertFalse(m.contains(secret))
        XCTAssertTrue(host.commands.isEmpty, "no element is created for an invalid request")

        var c2 = VideoPhases.PhaseControl()
        var host2 = FakeMediaHost(kind: .video, rvfcSupported: true)
        host2.failCreate = "browser document unavailable"
        XCTAssertFalse(WebVideo.runWebTurn(&c2, source: .parse("https://x.test/a.mp4"), headers: [],
                                           host: &host2, now: 0, pushVideo: true))
        XCTAssertEqual(c2.state, .failed("browser document unavailable"))

        var c3 = VideoPhases.PhaseControl()
        var host3 = FakeMediaHost(kind: .video, rvfcSupported: true)
        let src = MediaSource.parse("https://x.test/a.mp4")
        _ = WebVideo.runWebTurn(&c3, source: src, headers: [], host: &host3, now: 0, pushVideo: true)
        host3.loadMetadata(3, (4, 4))
        host3.loadFirstFrame()
        host3.failUpload = "video size must be 1..16384"
        XCTAssertFalse(WebVideo.runWebTurn(&c3, source: src, headers: [], host: &host3, now: 0.1, pushVideo: true))
        XCTAssertEqual(c3.state, .failed("video size must be 1..16384"))
        XCTAssertTrue(host3.commands.contains(.drop))
        // A failed clip's later turn releases nothing twice.
        host3.commands.removeAll()
        XCTAssertFalse(WebVideo.runWebTurn(&c3, source: src, headers: [], host: &host3, now: 0.2, pushVideo: true))
        XCTAssertTrue(host3.commands.isEmpty)
        XCTAssertNil(WebVideo.nextDue(c3, rvfcSupported: true, now: 0.2))
    }

    func testLoadingClipDueAtLoadPatienceAndTimesOut() {
        var c = VideoPhases.PhaseControl(kind: .audio, muted: false)
        var host = FakeMediaHost(kind: .audio, rvfcSupported: false)
        let src = MediaSource.parse("https://x.test/a.m4a")
        XCTAssertTrue(WebVideo.runWebTurn(&c, source: src, headers: [], host: &host, now: 10, pushVideo: false))
        XCTAssertEqual(WebVideo.nextDue(c, rvfcSupported: false, now: 11), 10 + VideoPhases.loadPatienceSeconds)
        XCTAssertFalse(WebVideo.runWebTurn(&c, source: src, headers: [], host: &host, now: 10 + VideoPhases.loadPatienceSeconds + 0.1,
                                           pushVideo: false))
        XCTAssertEqual(c.state, .failed(VideoPhases.PhaseError.timedOutLoading.message))
        XCTAssertTrue(host.commands.contains(.drop))
    }

    func testWebFollowClearsAudioSeekAndHoldsButWaitsForVideoFrames() {
        var c = VideoPhases.PhaseControl()
        c.open(.success(meta(10, (2, 2))))
        VideoPhases.phaseStep(&c, .playerMade(created: 0))
        VideoPhases.phaseStep(&c, .item(.ready, now: 0))
        VideoPhases.phaseStep(&c, .seek(4.0))
        VideoPhases.phaseStep(&c, .reconcile(now: 0))
        XCTAssertTrue(c.isSeeking)
        // A video seek waits for its frame: WebFollow does not observe the stale position.
        VideoPhases.phaseStep(&c, .webFollow(current: 0.0, ended: false, now: 0.1))
        XCTAssertTrue(c.isSeeking)
        XCTAssertEqual(c.time, 4.0)
        VideoPhases.phaseStep(&c, .framed(shown: 4.0))
        VideoPhases.phaseStep(&c, .webFollow(current: 4.0, ended: false, now: 0.2))
        XCTAssertFalse(c.isSeeking)
        XCTAssertEqual(c.time, 4.0)
    }
}
