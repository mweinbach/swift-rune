import Foundation
import Testing
@testable import Rune

@Suite struct RunecapIngestTests {
    @Test func privacyPolicyEqualityMatchesByteExactIngestion() {
        let first = Runecap.PrivacyPolicy.allowlist(keys: ["A", "e\u{301}"])
        let second = Runecap.PrivacyPolicy.allowlist(keys: ["A", "\u{e9}"])
        #expect(first != second)
        #expect(first.allowsKey("e\u{301}"))
        #expect(!second.allowsKey("e\u{301}"))
        #expect(!first.allowsKey("\u{e9}"))
        #expect(second.allowsKey("\u{e9}"))
        #expect(Runecap.Options(privacy: first) != Runecap.Options(privacy: second))
        #expect(first == .allowlist(keys: ["A", "e\u{301}"]))
        #expect(first != .allowlist(keys: ["e\u{301}", "A"]))
        #expect(Runecap.PrivacyPolicy.strict != .allowlist(keys: []))
    }

    private struct State {
        var secure = false
        var offset: Float = 0
        var dynamicTrace = "SENSITIVE_DYNAMIC_TRACE"
    }

    private func sample(_ rewind: RewindRecorder) -> Runtime<State> {
        let runtime = Runtime<State>(state: State(), viewport: Vec2(320, 220), pixelScale: 2, systemDark: true) { s, _ in
            let root: El<State> = col().key("PRIVATE_ROOT").traceName("public_root").size(320, 220)
            return root
                .child(text("PRIVATE_BODY").label("PRIVATE_LABEL").help("PRIVATE_TOOLTIP")
                    .description("PRIVATE_DESCRIPTION").key("PRIVATE_MESSAGE").traceName("message_body"))
                .child(el().key("PRIVATE_CARD").traceName("moving_card").size(60, 28)
                    .absolute(x: 10, y: s.offset).bg(.white))
                .child(text("PRIVATE_PASSWORD").traceName("PRIVATE_PASSWORD_TRACE")
                    .key("PRIVATE_EDITOR").secure())
                .child(el().key("temporary-key").traceName("temporary_trace").size(45, 25).secure(s.secure))
                .child(el().key("allowed-key").size(24, 20).secure(s.secure).backdropBlur(6))
                .child(el().key("PRIVATE_DYNAMIC").traceName(s.dynamicTrace).size(18, 16))
        }
        runtime.update { _, tx in tx.recordRewind(rewind) }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func advance(_ runtime: Runtime<State>, frame: Int, secure: Bool = false) {
        runtime.update { s, tx in
            s.secure = secure
            s.offset = frame == 2 ? 90 : 20
            tx.settle()
        }
        _ = runtime.frame(at: Double(frame) / 60)
    }

    @Test(arguments: [true, false])
    func synchronousFilterRunsBeforeWorkerEncoding(privacySafe: Bool) async throws {
        let rewind = RewindRecorder().privacySafe(privacySafe)
        let runtime = sample(rewind)
        var recorder = CaptureRecorder()
        recorder.recordSemantic(runtime)
        recorder.recordWindowEvent(.ime, frameIndex: 0, secureFocus: true)
        recorder.recordWindowEvent(.key, frameIndex: 0, secureFocus: true)
        recorder.recordWindowEvent(.pointerButton(pressed: true), frameIndex: 0, secureFocus: true)
        recorder.recordWindowEvent(.pointerMoved, frameIndex: 0, secureFocus: false)
        recorder.recordWindowEvent(.scaleFactorChanged(2), frameIndex: 0, secureFocus: false)
        recorder.noteExternalPayloadOmitted()
        for frame in 1...4 {
            advance(runtime, frame: frame)
            recorder.recordSemantic(runtime)
            recorder.recordFrameIntervalMS(frame == 3 ? 70 : 16.67)
        }
        recorder.recordPerfObservation(frameIndex: 3, kind: "jank", valueMS: 70, detailCode: "layout")
        let options = Runecap.Options(buildID: "test", windowLabel: "PRIVATE_WINDOW",
                                      extraUnsupported: ["host", "host", ""])
        let prepared = Runecap.prepare(from: runtime, recorder: recorder, presentedFrame: 5, options: options)
        #expect(!rewind.isPaused)
        #expect(prepared.truncation.encodedBytes == 0)
        #expect(prepared.privacy.isStrict && prepared.identity.windowLabel == nil)
        #expect(prepared.privacy.omitted.keyEvents == 1 && prepared.privacy.omitted.imeTextEvents == 1)
        #expect(prepared.privacy.omitted.secureEvents == 2 && prepared.privacy.omitted.secureNodes >= 1)
        #expect(prepared.privacy.omitted.externalPayloads == 1)
        #expect(prepared.observedEvents.map(\.kind) == [.pointerMove, .scaleFactorChanged(scaleQ: 2_000)])
        #expect(prepared.unsupportedFeatures.contains { $0.feature == "host" && $0.count == 2 })
        #expect(prepared.unsupportedFeatures.contains { $0.feature == "backdrop_blur" })
        #expect(prepared.timelineFrames.count == 5 && prepared.frameIntervals.count == 4)
        let names = prepared.semantic.nodes.compactMap(\.staticName)
        #expect(names.contains("public_root") && names.contains("message_body"))
        #expect(!names.contains("allowed-key") && !names.contains("SENSITIVE_DYNAMIC_TRACE"))
        let raw = rewind.snapshotClip()
        #expect(!raw.names.contains("PRIVATE_PASSWORD_TRACE"))
        #expect(raw.names.contains("SENSITIVE_DYNAMIC_TRACE") == !privacySafe)
        let worker = Task.detached { try prepared.encoded(maxBytes: options.maxBytes) }
        let result = try Runecap.freeze(from: runtime, recorder: recorder, presentedFrame: 5, options: options)
        let bytes = try await worker.value
        #expect(bytes == result.bytes)
        #expect(try Runecap.decode(bytes) == result.capture)
        let json = String(decoding: bytes.dropFirst(Runecap.headerLength), as: UTF8.self)
        #expect(!json.contains("PRIVATE_") && !json.contains("SENSITIVE_DYNAMIC_TRACE"))
        let semantic = try #require(prepared.semantic.nodes.first { $0.staticName == "moving_card" })
        let timeline = try #require(prepared.timelineElements.first { $0.staticName == "moving_card" })
        let change = try #require(prepared.semanticDeltas.flatMap(\.updated).first { $0.node.staticName == "moving_card" })
        #expect(semantic.id == timeline.id && timeline.id == change.node.id)
        #expect(result.capture.firstBadFrame()?.observedFrame == 2)
    }

    @Test func staleClipsAndRetainedDeltasCannotDiscloseNewSecureNames() throws {
        let rewind = RewindRecorder()
        let runtime = sample(rewind)
        let options = Runecap.Options(privacy: .allowlist(keys: ["allowed-key"]), windowLabel: "main")
        var recorder = CaptureRecorder(policy: options.privacy)
        recorder.recordSemantic(runtime)
        let stale = rewind.snapshotClip()
        let publicCap = Runecap.prepare(from: runtime, recorder: recorder, presentedFrame: 1, options: options)
        #expect(!publicCap.privacy.isStrict && publicCap.identity.windowLabel == "main")
        #expect(publicCap.timelineElements.contains { $0.staticName == "allowed-key" })
        #expect(stale.names.contains("temporary_trace"))
        advance(runtime, frame: 1, secure: true)
        recorder.recordSemantic(runtime)
        let live = rewind.snapshotClip()
        #expect(!live.names.contains("temporary_trace") && !live.names.contains("allowed-key"))
        for clip in [live, stale] {
            let cap = Runecap.prepare(runtime, clip: clip, recorder: recorder, seedIDs: recorder.idTable,
                                      extraDeltas: nil, surfaceCounts: nil, presentedFrame: 2, options: options)
            let json = String(decoding: try cap.encoded().dropFirst(Runecap.headerLength), as: UTF8.self)
            #expect(json.contains("public_root"))
            #expect(!json.contains("temporary_trace") && !json.contains("allowed-key"))
            #expect(cap.privacy.omitted.unmarkedKeys >= 2)
        }
    }

    @Test func evictionsAndDerivedIntervalsUseObservedFrameNumbers() throws {
        let rewind = RewindRecorder(windowSeconds: 25)
        let runtime = sample(rewind)
        let box = RewindElementSnapshot(key: "legacy", rect: .fromXYWH(1, 2, 3, 4), opacity: 1)
        for frame in 1...1_800 {
            rewind.recordFrame(at: Double(frame) / 60, elements: [box])
        }
        let result = try Runecap.freeze(from: runtime, presentedFrame: 1_801)
        let cap = result.capture
        #expect(cap.truncation.reasons.contains(.rewindRingEvicted))
        #expect(cap.truncation.reasons.contains(.intervalsBudget))
        #expect(cap.coverage.observedFrames == 1_801 && cap.coverage.droppedOldestFrames > 0)
        #expect(cap.frameIntervals.count == Runecap.maxIntervals)
        #expect(cap.frameIntervals.last?.frameIndex == 1_800)
        #expect(cap.frameIntervals.first?.frameIndex == 777)
        #expect(try Runecap.decode(result.bytes) == cap)
    }

    @Test func telemetryAndIDTablesStayBounded() throws {
        var recorder = CaptureRecorder().withMaxIntervals(3)
        recorder.recordFrameInterval(at: 100, ms: 11.111)
        recorder.recordFrameIntervalMS(.nan)
        recorder.recordFrameIntervalMS(20)
        recorder.recordFrameIntervalMS(30)
        recorder.recordFrameIntervalMS(40)
        #expect(recorder.frameIntervals.map(\.frameIndex) == [102, 103, 104])
        for i in 0..<600 {
            recorder.recordWindowEvent(.wheel, frameIndex: UInt32(i), secureFocus: true)
            recorder.recordPerfObservation(frameIndex: UInt32(i), kind: "jank", valueMS: -.infinity)
        }
        #expect(recorder.observedEvents.count == Runecap.maxObservedEvents)
        #expect(recorder.perfObservations.count == Runecap.maxPerfObservations)
        #expect(recorder.perfObservations.first?.frameIndex == 344)
        #expect(recorder.perfObservations.last?.valueMS == nil)
        let cap = Runecap.prepare(from: sample(.init()), recorder: recorder, presentedFrame: 600)
        #expect(cap.coverage.droppedEvents == 88 && cap.coverage.droppedPerfObservations == 344)
        #expect(cap.coverage.droppedIntervals == 1)
        #expect(cap.truncation.reasons == [.intervalsBudget, .perfObservationsBudget, .eventsBudget])
        var ids = CaptureIDTable()
        for node in 0...Runecap.maxIDTableEntries { _ = ids.intern(UInt64(node)) }
        #expect(ids.count == Runecap.maxIDTableEntries)
        ids.retainIDs([2])
        #expect(ids.count == 1 && ids.get(1) == 2 && ids.get(0) == nil)
        let new = ids.intern(0)
        #expect(new > UInt32(Runecap.maxIDTableEntries))
        ids.clear()
        #expect(ids.isEmpty)
    }

    @Test func loopFramesRequireSynchronizationAndRecordExactKeyedDeltas() throws {
        for keyed in [true, false] {
            let rewind = RewindRecorder()
            let cycle = Cycle(period: 1, stops: [(0, 0.3), (0.5, 1), (1, 0.3)], fps: 10)
            let runtime = Runtime<Void>(state: (), viewport: Vec2(240, 120)) { _, _ in
                let dot: El<Void> = el().size(12, 12).bg(.white).a11yHidden().looping(.cycle(cycle))
                return el().key("root").size(240, 120).child(keyed ? dot.key("dot") : dot)
            }
            runtime.update { _, tx in tx.recordRewind(rewind) }
            var frame = runtime.renderFrame(at: 0)
            let paints = runtime.paintCount
            let result = runtime.loopStep(frame: &frame, dt: 0.1)
            #expect(try result.get().count == 1)
            #expect(runtime.paintCount == paints && rewind.frameCount == 2)
            let clip = rewind.snapshotClip()
            if keyed {
                // Unit-scale slots can record the same absolute opacity
                // word as an ordinary paint without a complete scene walk.
                let id = try #require(clip.id(forKey: "dot"))
                let alpha = Int32((cycle.sample(at: 0.1) * 1_000).rounded())
                #expect(Array(clip.frameWords(1)) == [id << 5 | 16, UInt32(bitPattern: alpha)])
                #expect(clip.changes(1).map(\.id) == [id])
            } else {
                #expect(clip.frameWords(1).isEmpty)
                #expect(clip.frame(0).map(\.snapshot) == clip.frame(1).map(\.snapshot))
            }
            _ = rewind.freeze()
            rewind.resume()
            let refused = runtime.loopStep(frame: &frame, dt: 0.1)
            #expect(refused == .failure(.init("rewind: needs sync")))
        }
    }
}
