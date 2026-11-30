import Foundation
import Testing
@testable import Rune

@Suite("Upstream Sync 2971 Satellites (5907df078, 1a3eb449f, 419e0c3a5)")
struct UpstreamSync2971SatellitesTests {
    private enum SimulatedFailure: Error {
        case boom
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = 0

        @discardableResult
        func increment() -> Int {
            lock.withLock {
                let prev = storage
                storage += 1
                return prev
            }
        }

        var value: Int {
            lock.withLock { storage }
        }
    }

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = false

        func set(_ value: Bool) {
            lock.withLock { storage = value }
        }

        var value: Bool {
            lock.withLock { storage }
        }
    }

    private static func bodyStyle() -> TextStyle {
        var s = TextStyle(size: 14.0)
        s.lineHeight = 20.0
        return s
    }

    // MARK: - 5907df078: `crates/rune-text/src/layout/line_break_tests.rs`

    @Test("lineAnchor prefers earliest InFlow inline box when boxStart <= textStart and ignores out-of-flow boxes")
    func lineAnchorPrefersInFlowBoxAndIgnoresOutOfFlow() {
        let box0Id = InlineLineBreaker.inlineBoxFlag | 0
        let box1Id = InlineLineBreaker.inlineBoxFlag | 1
        let outOfFlowId = InlineLineBreaker.inlineBoxFlag | 2
        let meta: [UInt64: InlineLineBreaker.BoxMeta] = [
            box0Id: .init(index: 0, ordinal: 0),
            box1Id: .init(index: 0, ordinal: 1),
            outOfFlowId: .init(index: 0, ordinal: 0),
        ]
        // Inline-box-only line at byte 0 gets `(0, box0Id)`, distinct from text-only line `(0, nil)`.
        let boxOnlyAnchor = InlineLineBreaker.lineAnchor(
            textRange: 0..<0,
            boxes: [
                .init(id: box1Id, x: 30, width: 30, kind: .inFlow),
                .init(id: box0Id, x: 0, width: 30, kind: .inFlow),
            ],
            boxMeta: meta
        )
        let textOnlyAnchor = InlineLineBreaker.lineAnchor(
            textRange: 0..<6,
            boxes: [],
            boxMeta: meta
        )
        #expect(boxOnlyAnchor == LineBreakAnchor(byteOffset: 0, firstBoxId: box0Id))
        #expect(textOnlyAnchor == LineBreakAnchor(byteOffset: 0, firstBoxId: nil))
        #expect(boxOnlyAnchor != textOnlyAnchor)

        // Out-of-flow box is ignored even at byte 0.
        let outOfFlowAnchor = InlineLineBreaker.lineAnchor(
            textRange: 0..<6,
            boxes: [.init(id: outOfFlowId, x: 0, width: 30, kind: .customOutOfFlow)],
            boxMeta: meta
        )
        #expect(outOfFlowAnchor == LineBreakAnchor(byteOffset: 0, firstBoxId: nil))
    }

    @Test("inline_box_only_line_at_same_byte_offset_does_not_inherit_text_line_cap")
    func inlineBoxOnlyLineAtSameByteOffsetDoesNotInheritTextLineCap() {
        let style = Self.bodyStyle()
        let prefix = "hello "
        let pillText = "@alice_smith_team"
        let content = "\(prefix)\(pillText)"

        let prefixWordW = TextMeasure.measure("hello", style: style, maxWidth: nil).x
        let prefixW = TextMeasure.measure(prefix, style: style, maxWidth: nil).x
        let boxW = ceil(max(22.0, prefixW * 0.65))
        let maxW = ceil(3.0 * boxW + prefixWordW * 0.4)
        #expect(3.0 * boxW + 1.0 < maxW)
        #expect(3.0 * boxW + prefixWordW > maxW + 4.0)
        #expect(2.0 * boxW > prefixW + 8.0)

        let boxes = [
            InlineBoxRun(offset: 0, box: InlineBox.new(width: boxW, height: 16.0)),
            InlineBoxRun(offset: 0, box: InlineBox.new(width: boxW, height: 16.0)),
            InlineBoxRun(offset: 0, box: InlineBox.new(width: boxW, height: 16.0)),
        ]
        let pills = [PillChip(prefix.utf8.count..<content.utf8.count)]

        let res = InlineLineBreaker.layout(
            content: content,
            pills: pills,
            inlineBoxes: boxes,
            style: style,
            scale: 1.0,
            maxWidth: maxW
        )

        #expect(res.lines.count == 3, "expected [3 inline boxes], ['hello '], ['@alice_smith_team'], got \(res.lines.count)")
        #expect(
            res.lines[0].inlineBoxCount(mask: InlineLineBreaker.inlineBoxFlag) == 3,
            "all 3 inline boxes at byte 0 fit on line 0 without inheriting line 1's narrow pill cap"
        )
        #expect(
            res.lines[2].inlineBoxCount(mask: InlineLineBreaker.pillBoxFlag) == 2,
            "pill lead and trail stay together on line 2"
        )
        #expect(res.passes <= 4, "expected <= 4 passes without cascading box splits, got \(res.passes)")
    }

    @Test("multiple_wrapped_inline_box_lines_and_mid_paragraph_offsets_keep_distinct_anchors")
    func multipleWrappedInlineBoxLinesAndMidParagraphOffsetsKeepDistinctAnchors() {
        let style = Self.bodyStyle()

        // 1. Five inline boxes at byte 0 wrapping into [3 boxes, 2 boxes] before "hello @alice_smith_team".
        let prefix = "hello "
        let pillText = "@alice_smith_team"
        let content = "\(prefix)\(pillText)"
        let prefixWordW = TextMeasure.measure("hello", style: style, maxWidth: nil).x
        let prefixW = TextMeasure.measure(prefix, style: style, maxWidth: nil).x
        let boxW = ceil(max(26.0, prefixW * 0.72))
        let maxW = 3.0 * boxW + 2.0
        #expect(2.0 * boxW + prefixWordW > maxW + 2.0, "2 boxes + 'hello' must wrap 'hello' to line 2")
        #expect(2.0 * boxW > prefixW + 8.0, "2 boxes must exceed narrowed text cap")

        let fiveBoxes = (0..<5).map { _ in InlineBoxRun(offset: 0, box: InlineBox.new(width: boxW, height: 16.0)) }
        let pills = [PillChip(prefix.utf8.count..<content.utf8.count)]
        let l5 = InlineLineBreaker.layout(
            content: content,
            pills: pills,
            inlineBoxes: fiveBoxes,
            style: style,
            scale: 1.0,
            maxWidth: maxW
        )
        #expect(l5.lines.count == 4)
        #expect(l5.lines[0].inlineBoxCount(mask: InlineLineBreaker.inlineBoxFlag) == 3, "line 0 holds 3 boxes")
        #expect(l5.lines[1].inlineBoxCount(mask: InlineLineBreaker.inlineBoxFlag) == 2, "line 1 holds both remaining boxes")

        // 2. Mid-paragraph offset `at > 0` with padded `SpanBoxRun` on line 2 at `at`.
        let opener = "introduction "
        let openerWordW = TextMeasure.measure("introduction", style: style, maxWidth: nil).x
        let openerW = TextMeasure.measure(opener, style: style, maxWidth: nil).x
        #expect(openerWordW < maxW && openerW + boxW > maxW + 2.0)
        let midContent = "\(opener)\(prefix)\(pillText)"
        let at = opener.utf8.count
        let midBoxes = (0..<3).map { _ in InlineBoxRun(offset: at, box: InlineBox.new(width: boxW, height: 16.0)) }
        let spanStart = opener.utf8.count + prefix.utf8.count
        let spanBoxes = [SpanBoxRun(spanStart..<midContent.utf8.count, style: SpanBox().pad(6.0, 6.0))]
        let lMid = InlineLineBreaker.layout(
            content: midContent,
            spanBoxes: spanBoxes,
            inlineBoxes: midBoxes,
            style: style,
            scale: 1.0,
            maxWidth: maxW
        )
        let boxLineCounts = lMid.lines
            .map { $0.inlineBoxCount(mask: InlineLineBreaker.inlineBoxFlag) }
            .filter { $0 > 0 }
        #expect(boxLineCounts == [3], "all 3 mid-paragraph inline boxes stay on one line")
    }

    @Test("pill_starting_a_shifted_line_keeps_its_whole_chip_when_earlier_line_wraps")
    func pillStartingAShiftedLineKeepsItsWholeChipWhenEarlierLineWraps() {
        let style = Self.bodyStyle()
        let p0Prefix = "check with "
        let p0 = "@alex_morgan"
        let mid = " and then "
        let p1 = "@taylor_swift_dev"
        let content = "\(p0Prefix)\(p0)\(mid)\(p1)"
        let p0Start = p0Prefix.utf8.count
        let p0End = p0Start + p0.utf8.count
        let p1Start = p0End + mid.utf8.count
        let p1End = content.utf8.count
        let pills = [PillChip(p0Start..<p0End), PillChip(p1Start..<p1End)]

        let res = InlineLineBreaker.layout(
            content: content,
            pills: pills,
            style: style,
            scale: 1.0,
            maxWidth: 120.0
        )
        for p in pills {
            let startLine = res.lines.firstIndex { $0.textRange.contains(p.range.lowerBound) }
            let endLine = res.lines.firstIndex { $0.textRange.contains(p.range.upperBound - 1) }
            #expect(startLine != nil && startLine == endLine, "pill stayed whole on one line")
        }
        #expect(res.passes <= 4, "converged cleanly in \(res.passes) passes")
    }

    // MARK: - 1a3eb449f: SVG parameter entities, attribute expansion & sub-SVG byte bombs

    @Test("svg_refuses_parameter_entity_and_attribute_expansion_and_sub_svg_entity_bombs")
    func svgRefusesParameterEntityAndAttributeExpansionAndSubSvgEntityBombs() throws {
        // Valid neighbor: unused % parameter entity + small/numeric attribute refs succeed.
        let okAttr = """
        <!DOCTYPE svg [
            <!ENTITY % unused "\(String(repeating: "<g>", count: 600))">
            <!ENTITY label "icon">
        ]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8" data-label="&label; &amp; &#160;">
            <rect width="8" height="8" fill="#00ff00"/>
        </svg>
        """
        #expect(!ImageSVGSecurity.svgExceedsDepth(okAttr, maxNested: ImageSVGSecurity.maxSVGDepth, maxBytes: ImageSVGSecurity.maxSVGBytes))
        var subCount = 0
        _ = try ImageSVGSecurity.prepareSVGText(Data(okAttr.utf8), subCount: &subCount)

        // (a1) Parameter-entity nested <g> depth bomb in root and sub-SVG.
        let paramRootDeep = """
        <!DOCTYPE svg [<!ENTITY % deep "\(String(repeating: "<g>", count: 2_000))\(String(repeating: "</g>", count: 2_000))">]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">&deep;</svg>
        """
        #expect(ImageSVGSecurity.svgExceedsDepth(paramRootDeep, maxNested: ImageSVGSecurity.maxSVGDepth, maxBytes: ImageSVGSecurity.maxSVGBytes))
        subCount = 0
        #expect(throws: Error.self) {
            _ = try ImageSVGSecurity.prepareSVGText(Data(paramRootDeep.utf8), subCount: &subCount)
        }

        let paramSubDeep = """
        <!DOCTYPE svg [<!ENTITY % deep "\(String(repeating: "<g>", count: 200))\(String(repeating: "</g>", count: 200))">]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">&deep;</svg>
        """
        let paramSubRoot = """
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">
            <image width="8" height="8" href="data:image/svg+xml;base64,\(Data(paramSubDeep.utf8).base64EncodedString())"/>
        </svg>
        """
        subCount = 0
        #expect(throws: Error.self) {
            _ = try ImageSVGSecurity.prepareSVGText(Data(paramSubRoot.utf8), subCount: &subCount)
        }

        // (a2) Parameter-entity byte-expansion bomb (> maxSVGBytes).
        let chunk = String(repeating: "x", count: 32 * 1024)
        let refs1M = String(repeating: "&a;", count: 32)
        let refs33M = String(repeating: "&b;", count: 33)
        let paramBomb = """
        <!DOCTYPE svg [
            <!ENTITY % a "\(chunk)">
            <!ENTITY % b "\(refs1M)">
        ]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">\(refs33M)</svg>
        """
        #expect(ImageSVGSecurity.svgExceedsDepth(paramBomb, maxNested: ImageSVGSecurity.maxSVGDepth, maxBytes: ImageSVGSecurity.maxSVGBytes))

        // (b) Quoted start-tag attribute `&entity;` expansion bomb (> maxSVGBytes) and >256-byte name.
        let attrBomb = """
        <!DOCTYPE svg [
            <!ENTITY a "\(chunk)">
            <!ENTITY b "\(refs1M)">
        ]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8" data-x="\(refs33M)"/>
        """
        #expect(ImageSVGSecurity.svgExceedsDepth(attrBomb, maxNested: ImageSVGSecurity.maxSVGDepth, maxBytes: ImageSVGSecurity.maxSVGBytes))

        let longName = String(repeating: "e", count: 300)
        let longAttrBomb = """
        <!DOCTYPE svg [<!ENTITY \(longName) "\(chunk)">]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8" data-x="&\(longName);"/>
        """
        #expect(ImageSVGSecurity.svgExceedsDepth(longAttrBomb, maxNested: ImageSVGSecurity.maxSVGDepth, maxBytes: ImageSVGSecurity.maxSVGBytes))

        // (c) Nested `data:image/svg+xml` sub-SVG entity expansion > maxSubSVGBytes (256 KiB).
        let subRefs = String(repeating: "&a;", count: 10) // 320 KiB > 256 KiB
        let subBody = """
        <!DOCTYPE svg [<!ENTITY a "\(chunk)">]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">\(subRefs)</svg>
        """
        let subAttr = """
        <!DOCTYPE svg [<!ENTITY a "\(chunk)">]>
        <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8" data-x="\(subRefs)"/>
        """
        for subSvg in [subBody, subAttr] {
            #expect(subSvg.utf8.count < ImageSVGSecurity.maxSubSVGBytes)
            let root = """
            <svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">
                <image width="8" height="8" href="data:image/svg+xml;base64,\(Data(subSvg.utf8).base64EncodedString())"/>
            </svg>
            """
            subCount = 0
            #expect(throws: Error.self) {
                _ = try ImageSVGSecurity.prepareSVGText(Data(root.utf8), subCount: &subCount)
            }
        }
    }

    // MARK: - 1a3eb449f: LatestSlot stale drop, LatestPool scale-up & WorkerGuard respawn

    @Test("latest_slot_land_with_stale_returns_superseded_answer_and_pool_keeps_queued_work_on_refused_scale_up")
    func latestSlotStaleAndPoolScaleUpAndRespawn() {
        var slot = LatestSlot<Int>(waker: {})
        _ = slot.wait(due: 0) { 1 }
        let first = slot.start()!
        _ = slot.wait(due: 0) { 2 }
        let res1 = slot.landWithStale(first.attempt, .success(1))
        #expect(res1.waker == nil)
        #expect(res1.stale == 1, "superseded answer returned to drop outside lock")

        let second = slot.start()!
        let res2 = slot.landWithStale(second.attempt, .success(2))
        #expect(res2.waker != nil)
        #expect(res2.stale == nil)

        // Superseded answer actually drops outside LatestInner.cond lock.
        final class ProbeDrop: @unchecked Sendable {
            weak var inner: LatestInner<ProbeDrop>?
            let unlockedFlag: AtomicFlag
            let doneSem: DispatchSemaphore

            init(inner: LatestInner<ProbeDrop>, unlockedFlag: AtomicFlag, doneSem: DispatchSemaphore) {
                self.inner = inner
                self.unlockedFlag = unlockedFlag
                self.doneSem = doneSem
            }

            deinit {
                if let inner {
                    let probeSem = DispatchSemaphore(value: 0)
                    Thread {
                        inner.cond.lock()
                        inner.cond.unlock()
                        probeSem.signal()
                    }.start()
                    let gotLock = probeSem.wait(timeout: .now() + 1.0) == .success
                    unlockedFlag.set(gotLock)
                } else {
                    unlockedFlag.set(true)
                }
                doneSem.signal()
            }
        }

        let pool = LatestPool(maxThreads: 2, idleExit: 0.05)
        let inner = LatestInner<ProbeDrop>(waker: {})
        let gateStarted = DispatchSemaphore(value: 0)
        let gateOpen = DispatchSemaphore(value: 0)
        let unlocked = AtomicFlag()
        let droppedSem = DispatchSemaphore(value: 0)

        inner.cond.lock()
        _ = inner.slot.wait(due: 0) { [weak inner] in
            gateStarted.signal()
            gateOpen.wait()
            guard let inner else { return nil }
            return ProbeDrop(inner: inner, unlockedFlag: unlocked, doneSem: droppedSem)
        }
        inner.slot.driven = true
        inner.cond.unlock()
        #expect(pool.submit(inner))
        #expect(gateStarted.wait(timeout: .now() + 2.0) == .success)

        // Supersede the running request before it lands.
        inner.cond.lock()
        _ = inner.slot.cancel()
        inner.cond.unlock()
        gateOpen.signal()
        #expect(droppedSem.wait(timeout: .now() + 2.0) == .success)
        #expect(unlocked.value, "superseded answer must drop outside LatestInner.cond lock")

        // Refused scale-up spawn keeps task queued for the live busy worker.
        final class GatedDrive: LatestDrive, @unchecked Sendable {
            let started: DispatchSemaphore
            let release: DispatchSemaphore
            init(started: DispatchSemaphore, release: DispatchSemaphore) {
                self.started = started
                self.release = release
            }
            func drive() {
                started.signal()
                release.wait()
            }
        }
        final class SignalDrive: LatestDrive, @unchecked Sendable {
            let done: DispatchSemaphore
            init(done: DispatchSemaphore) { self.done = done }
            func drive() { done.signal() }
        }
        final class ThrowingDrive: LatestDrive, @unchecked Sendable {
            func drive() {}
            func driveThrowing() throws { throw SimulatedFailure.boom }
        }

        let scalePool = LatestPool(maxThreads: 2, idleExit: 0.05)
        let busyStart = DispatchSemaphore(value: 0)
        let busyRelease = DispatchSemaphore(value: 0)
        let secondDone = DispatchSemaphore(value: 0)
        #expect(scalePool.submit(GatedDrive(started: busyStart, release: busyRelease)))
        #expect(busyStart.wait(timeout: .now() + 2.0) == .success)
        #expect(scalePool.threads().live == 1)

        scalePool.setRefuseWorkers(true)
        #expect(scalePool.submit(SignalDrive(done: secondDone)), "queued task stays accepted when a live worker exists")
        busyRelease.signal()
        #expect(secondDone.wait(timeout: .now() + 2.0) == .success, "live worker drained queued task after refused scale-up")
        scalePool.setRefuseWorkers(false)

        // Throwing Drive triggers WorkerGuard respawn to drain queued work.
        let respawnPool = LatestPool(maxThreads: 1, idleExit: 0.02)
        let afterThrowDone = DispatchSemaphore(value: 0)
        #expect(respawnPool.submit(ThrowingDrive()))
        #expect(respawnPool.submit(SignalDrive(done: afterThrowDone)))
        #expect(afterThrowDone.wait(timeout: .now() + 2.0) == .success, "WorkerGuard respawned to drain queued task")
    }

    // MARK: - 1a3eb449f: ImageDecoderPool, StreamAnimationWorker, Dmabuf, Thumbnails

    @Test("image_decoder_pool_and_anim_worker_and_dmabuf_and_thumbnails_survive_callback_and_decoder_failures")
    func workerGuardsAndCallbackIsolation() throws {
        // 1. ImageDecoderPool DecodeGuard does not leak slots across throwing jobs.
        for _ in 0..<(IMAGE_DECODERS + 1) {
            let ran = DispatchSemaphore(value: 0)
            ImageDecoderPool.shared.enqueueThrowing {
                ran.signal()
                throw SimulatedFailure.boom
            }
            #expect(ran.wait(timeout: .now() + 2.0) == .success)
        }
        let healthyImgDone = DispatchSemaphore(value: 0)
        ImageDecoderPool.shared.enqueue {
            healthyImgDone.signal()
        }
        #expect(healthyImgDone.wait(timeout: .now() + 2.0) == .success, "ImageDecoderPool remained healthy after throwing jobs")

        // 2. AnimWorkerGuard clears `running` when queue is empty on abnormal exit.
        let animQueue = StreamAnimationWorker.GuardedQueueForTest(running: true)
        let ok = animQueue.runWithGuard {
            throw SimulatedFailure.boom
        }
        #expect(!ok)
        let st = animQueue.state()
        #expect(st.queued == 0 && !st.running)

        // 3. Dmabuf drops previous release callback outside lock and isolates throwing release.
        let dmabuf = try Dmabuf(width: 2, height: 2, plane: DmabufPlane(fd: 0, stride: 8))
        let releaseCalls = AtomicCounter()
        dmabuf.setThrowingOnRelease {
            releaseCalls.increment()
            throw SimulatedFailure.boom
        }
        dmabuf.notifyReleased()
        dmabuf.notifyReleased()
        #expect(releaseCalls.value == 1)

        // 4. Thumbnails RunGuard + throwing opener + mid-batch throwing decode + throwing waker settle cleanly without deadlocking.
        for i in 0..<5 {
            let strip = Thumbnails.request("panic-\(i).mp4")
                .at(0.0)
                .startWithThrowingDecoder(throwingWaker: { throw SimulatedFailure.boom }) { _, _, _, _ in
                    throw SimulatedFailure.boom
                }
            let done = DispatchSemaphore(value: 0)
            Thread {
                strip.wait()
                done.signal()
            }.start()
            #expect(done.wait(timeout: .now() + 2.0) == .success, "Thumbnails.wait() must not deadlock after throwing opener/waker")
            #expect(strip.isDone)
            #expect(strip.completed == 1)
            #expect(strip.frame(0)?.error != nil)
        }

        final class PanicSecondDecoder: ThumbnailDecoderProtocol, @unchecked Sendable {
            func decode(at time: Double, maxSize _: UInt32, precision _: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
                .success(ThumbnailDecodedFrame(width: 1, height: 1, rgba: [9, 8, 7, 255], actualTime: time))
            }
            func decodeThrowing(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) throws -> Result<ThumbnailDecodedFrame, ThumbnailError> {
                if time > 0.0 { throw SimulatedFailure.boom }
                return decode(at: time, maxSize: maxSize, precision: precision)
            }
        }

        let mid = Thumbnails.request("mid-panic.mp4")
            .times([0.0, 1.0])
            .startWithThrowingDecoder(throwingWaker: { throw SimulatedFailure.boom }) { _, _, _, _ in
                .success(PanicSecondDecoder())
            }
        let midDone = DispatchSemaphore(value: 0)
        Thread {
            mid.wait()
            midDone.signal()
        }.start()
        #expect(midDone.wait(timeout: .now() + 2.0) == .success)
        #expect(mid.isDone)
        #expect(mid.frame(0)?.hasSucceeded == true)
        #expect(mid.frame(1)?.error != nil)
    }

    // MARK: - 419e0c3a5: Tooling drag `gestureSteps` & negative/oversized `dur` validation

    @Test("tooling_drag_uses_gesture_steps_and_rejects_negative_and_oversized_durations")
    func toolingDragUsesGestureStepsAndRejectsInvalidDurations() throws {
        for dur in [0.0, 0.01, 0.3, 600.0] {
            let res = try HeadlessRunner.gestureSteps(dur: dur, gesture: "drag")
            #expect(res.dur >= 0.01 && res.steps >= 1 && res.steps <= 72_000)
        }
        #expect(try HeadlessRunner.gestureSteps(dur: 600.0, gesture: "drag").steps == 72_000)

        for bad in [600.001, 601.0, 1e9, Double.infinity, -Double.infinity, Double.nan, -1.0, -5.0] {
            for gesture in ["scroll", "resize", "drag"] {
                do {
                    _ = try HeadlessRunner.gestureSteps(dur: bad, gesture: gesture)
                    Issue.record("expected \(gesture) dur \(bad) to fail")
                } catch let err as ToolingError {
                    let msg = err.errorDescription ?? err.localizedDescription
                    #expect(msg.hasPrefix("\(gesture) \"dur\" must be between 0 and 600 seconds:"))
                }
            }
        }

        // Script parsing rejects both oversized (>600s) and negative (-5s) drag durations.
        for badDur in ["601", "-5"] {
            let json = Data("[{\"type\":\"drag\",\"at\":[10,10],\"dx\":40,\"dur\":\(badDur)}]".utf8)
            do {
                _ = try HeadlessRunner.parseScript(jsonData: json)
                Issue.record("expected drag dur \(badDur) to fail parseScript")
            } catch let err as ToolingError {
                let msg = err.errorDescription ?? err.localizedDescription
                #expect(msg.contains("drag \"dur\" must be between 0 and 600 seconds"))
            }
        }

        // Valid drag script still produces expected move/down/interpolated-moves/up steps.
        let okJson = Data("[{\"type\":\"drag\",\"at\":[10,10],\"dx\":40,\"dur\":0.1}]".utf8)
        let steps = try HeadlessRunner.parseScript(jsonData: okJson)
        #expect(steps.count == 2 + 12 + 1)
    }
}
