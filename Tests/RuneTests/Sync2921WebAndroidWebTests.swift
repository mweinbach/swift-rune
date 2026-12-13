import Foundation
import Testing
@testable import Rune

@Suite("Sync 2921 Web Platform Parity")
@MainActor
struct Sync2921WebAndroidWebTests {

    // MARK: - 1. WebURLSecurity & WebImage

    @Test("WebURLSecurity validates hrefs, image URLs, and CSS font families")
    func urlSecurityAndFontEscaping() {
        #expect(WebURLSecurity.checkHref("https://example.com/a/b?x=1#top") == "https://example.com/a/b?x=1#top")
        #expect(WebURLSecurity.checkHref("http://[::1]:8080/img.png") == "http://[::1]:8080/img.png")
        #expect(WebURLSecurity.checkHref("mailto:hi@example.com") == "mailto:hi@example.com")
        #expect(WebURLSecurity.checkHref("/assets/hero.webp") == "/assets/hero.webp")
        #expect(WebURLSecurity.checkHref("images/icon.svg?v=2") == "images/icon.svg?v=2")

        #expect(WebImage.checkImageURL("https://cdn.example.com/p.png") == "https://cdn.example.com/p.png")
        #expect(WebImage.checkImageURL("/img/logo.png") == "/img/logo.png")
        #expect(WebImage.checkImageURL("mailto:hi@example.com") == nil)
        #expect(WebImage.checkImageURL("//evil.example/x.png") == nil)
        #expect(WebURLSecurity.checkHref("//evil.example/x") == nil)

        #expect(WebURLSecurity.checkHref("javascript:alert(1)") == nil)
        #expect(WebURLSecurity.checkHref("data:image/png;base64,AA==") == nil)
        #expect(WebURLSecurity.checkHref("file:///etc/passwd") == nil)
        #expect(WebURLSecurity.checkHref("https://user@example.com/x") == nil)
        #expect(WebURLSecurity.checkHref("https://example.com/%00bad") == nil)
        #expect(WebURLSecurity.checkHref("https://example.com/%ZZ") == nil)
        #expect(WebURLSecurity.checkHref("https://example.com/<script>") == nil)
        #expect(WebURLSecurity.checkHref("https://example.com/a b") == nil)

        #expect(WebURLSecurity.escapeCSSFontFamily("Inter") == "\"Inter\"")
        #expect(WebURLSecurity.escapeCSSFontFamily("Foo\"Bar\\Baz\nEvil") == "\"Foo\\\"Bar\\\\BazEvil\"")
    }

    @Test("WebImage cssFit, cssPosition, compact JSON, and WebImagesSync change detection")
    func webImageSerializationAndSync() throws {
        #expect(WebImage.cssFit(fit: nil, unscaled: false) == "fill")
        #expect(WebImage.cssFit(fit: .stretch, unscaled: false) == "fill")
        #expect(WebImage.cssFit(fit: .fit, unscaled: false) == "contain")
        #expect(WebImage.cssFit(fit: .fill, unscaled: false) == "cover")
        #expect(WebImage.cssFit(fit: .fit, unscaled: true) == "none")

        #expect(WebImage.cssPosition(anchor: (.center, .center)) == "50% 50%")
        #expect(WebImage.cssPosition(anchor: (.start, .end)) == "0% 100%")
        #expect(WebImage.cssPosition(anchor: (.end, .start)) == "100% 0%")

        let draw = WebImageDraw(
            id: 42,
            url: "/photo.jpg",
            rect: [10.126, 20, 100, 80],
            radii: [8, 8, 8, 8],
            clip: [0, 0, 100, 90],
            roundedClips: [WebImageClip(rect: [0, 0, 120, 120], radii: [12, 12, 12, 12])],
            fit: .fill,
            anchor: (.start, .center),
            unscaled: false,
            nearest: true,
            opacity: 0.75,
            transform: [0, 1, -1, 0, 50, 10]
        )
        let jsonStr = WebImage.toJSON([draw])
        let parsed = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8))
        let arr = try #require(parsed as? [[String: Any]])
        #expect(arr.count == 1)
        let obj = arr[0]
        #expect(obj["id"] as? String == "42")
        #expect(obj["u"] as? String == "/photo.jpg")
        #expect(obj["f"] as? String == "cover")
        #expect(obj["p"] as? String == "0% 50%")
        #expect(obj["n"] as? Bool == true)
        #expect((obj["rad"] as? [Double])?.count == 4)
        #expect((obj["rc"] as? [[Double]])?.first?.count == 8)
        #expect((obj["m"] as? [Double])?.count == 6)

        var sync = WebImagesSync()
        #expect(sync.takeJSONData(for: [draw]) != nil)
        #expect(sync.takeJSONData(for: [draw]) == nil)
        sync.reset()
        #expect(sync.takeJSONData(for: [draw]) != nil)
    }

    @Test("Runtime.webImages extracts border-inset rects, clips, roundedClips, opacity, and rejects unsafe URLs")
    func runtimeWebImagesExtraction() {
        struct State {}
        let rt = Runtime(state: State(), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            el().children([
                el().w(200).h(120)
                    .rounded(16)
                    .clip()
                    .layerOpacity(0.5)
                    .children([
                        el().w(160).h(80)
                            .border(4, Color.white)
                            .rounded(10)
                            .webImageFit("https://example.com/ok.png", .fit),
                        el().w(40).h(40)
                            .webImage("javascript:alert(1)"),
                    ]),
            ])
        }
        _ = rt.frame(at: 0)

        let draws = rt.webImages()
        #expect(draws.count == 1)
        let d = draws[0]
        #expect(d.url == "https://example.com/ok.png")
        #expect(d.fit == .fit)
        #expect(abs(d.rect[2] - 152) < 0.5)
        #expect(abs(d.rect[3] - 72) < 0.5)
        #expect(abs(d.radii[0] - 6) < 0.5)
        #expect(!d.roundedClips.isEmpty)
        #expect(abs(d.opacity - 0.5) < 0.01)

        _ = rt.frame(at: 0.016)
        let draws2 = rt.webImages()
        #expect(draws2.count == 1)
        #expect(draws2[0].id == d.id)
    }

    // MARK: - 2. WebFile, WebFileRegistry & WebFileDialogBridge

    @Test("WebFile enforces maxWebFiles cap, claim guard, and max-byte read limit")
    func webFileRegistryAndCaps() throws {
        let registry = WebFileRegistry()
        let payload = Data("hello-web-file".utf8)
        registry.register(id: 1, name: "note.txt", mimeType: "text/plain", size: UInt64(payload.count), loader: { _ in payload })

        #expect(registry.claim(id: 1) == true)
        #expect(registry.claim(id: 1) == false)

        let descriptors = (1...40).map { i in
            WebFileDescriptor(id: UInt32(i), name: "f\(i).txt", type: "text/plain", size: UInt64(payload.count))
        }
        let files = WebFile.fromEvent(descriptors, registry: registry, requireClaim: false)
        #expect(files.count == WebFile.maxWebFiles)
        #expect(files[0].readBytes(max: 4) == nil)
        #expect(files[0].readBytes(max: 100) == payload)

        let box = LockedBox<Data?>(nil)
        registry.register(
            id: 77,
            name: "out.bin",
            mimeType: "application/octet-stream",
            size: 3,
            loader: { _ in Data([1, 2, 3]) },
            writer: { data in box.set(data) }
        )
        let handle = RuneFileHandle.fromWeb(id: 77, name: "out.bin", registry: registry)
        #expect(try handle.readData() == Data([1, 2, 3]))
        try handle.writeData(Data([9, 8]))
        #expect(box.get() == Data([9, 8]))
    }

    @Test("WebFileDialogBridge emits requests, refuses folders/paths, and resolves responses")
    func webFileDialogBridgeLifecycle() throws {
        let registry = WebFileRegistry()
        registry.register(id: 5, name: "doc.md", mimeType: "text/markdown", size: 2, loader: { _ in Data("ok".utf8) })
        let bridge = WebFileDialogBridge(registry: registry)

        var folderErr: String?
        let folderId = bridge.requestHandles(kind: .folder, multiple: false) { res in
            if case .failure(let e) = res { folderErr = e.message }
        }
        #expect(folderId == nil)
        #expect(folderErr == WebFileDialogBridge.unsupportedMessage)

        if case .failure(let e) = WebFileDialogBridge.refusePathDialog() {
            #expect(e.message == WebFileDialogBridge.unsupportedMessage)
        } else {
            Issue.record("Expected refusePathDialog to fail")
        }

        var picked: [RuneFileHandle]?
        let openId = try #require(bridge.requestHandles(
            kind: .open,
            multiple: true,
            options: FileDialogOptions(fileName: "draft.md")
        ) { res in
            if case .success(let h) = res { picked = h }
        })
        let reqData = try #require(bridge.takeRequestsJSON())
        let reqs = try JSONDecoder().decode([WebFileDialogRequest].self, from: reqData)
        #expect(reqs.count == 1)
        #expect(reqs[0].id == openId)
        #expect(reqs[0].kind == "open")
        #expect(reqs[0].multiple == true)
        #expect(reqs[0].fileName == "draft.md")
        #expect(bridge.takeRequestsJSON() == nil)

        #expect(bridge.handleResponse(WebFileDialogResponse(
            id: openId,
            files: [WebFileDescriptor(id: 5, name: "doc.md", type: "text/markdown", size: 2)]
        )))
        #expect(picked?.count == 1)
        #expect(picked?.first?.name == "doc.md")
        #expect(try picked?.first?.readData() == Data("ok".utf8))

        var cancelledWasNil = false
        let cancelId = try #require(bridge.requestHandles(kind: .save, multiple: false) { res in
            if case .success(nil) = res { cancelledWasNil = true }
        })
        #expect(bridge.handleResponse(WebFileDialogResponse(id: cancelId, cancel: true)))
        #expect(cancelledWasNil)
    }

    // MARK: - 3. WebMath & WebMathMachines

    @Test("WebStart, surface format selection, loss policy, frame gate, and timing math")
    func webMathPoliciesAndGate() {
        #expect(WebStart.resolve(cpuFirst: .auto, embedded: false, document: false) == .cpuFirst)
        #expect(WebStart.resolve(cpuFirst: .off, embedded: false, document: false) == .gpuFirst)
        #expect(WebStart.resolve(cpuFirst: .only, embedded: false, document: false) == .cpuOnly)
        #expect(WebStart.resolve(cpuFirst: .auto, embedded: true, document: false) == .gpuFirst)
        #expect(WebStart.resolve(cpuFirst: .auto, embedded: false, document: true) == .gpuFirst)
        #expect(WebStart.resolve(cpuFirst: .auto, embedded: false, document: false, gpuLossPolicy: .terminal) == .gpuFirst)

        let webgpuSrgb = WebMath.selectSurfaceFormats(
            preferred: .bgra8Unorm, supported: [.bgra8Unorm], backend: .webGPU, srgbBlend: false
        )
        #expect(webgpuSrgb.surface == .bgra8Unorm)
        #expect(webgpuSrgb.viewFormat == .bgra8UnormSrgb)
        #expect(webgpuSrgb.render == .bgra8UnormSrgb)

        let webglNoTwin = WebMath.selectSurfaceFormats(
            preferred: .rgba8Unorm, supported: [.rgba8Unorm], backend: .webGL2, srgbBlend: false
        )
        #expect(webglNoTwin.viewFormat == nil)
        #expect(webglNoTwin.render == .rgba8Unorm)

        #expect(WebMath.surfaceUsage(capsUsages: [], backend: .webGPU).contains(.copyDst))
        #expect(WebMath.backendOrder(hasNavigatorGPU: true, webglEnabled: true) == [.webGPU, .webGL2])
        #expect(WebMath.backendOrder(hasNavigatorGPU: false, webglEnabled: true) == [.webGL2])
        #expect(WebMath.needsDevicePoll(backend: .webGPU) == false)
        #expect(WebMath.needsReadyYield(backend: .webGL2) == true)

        #expect(WebMath.webglPreventDefault(policy: .terminal) == false)
        #expect(WebMath.webglPreventDefault(policy: .recover) == true)
        #expect(WebMath.lossActionForPolicy(
            policy: .terminal, isWebGL: false, gpuFirst: false, embedded: false, document: false
        ) == .terminalLatch)
        #expect(WebMath.lossActionForPolicy(
            policy: .recover, isWebGL: false, gpuFirst: false, embedded: false, document: false
        ) == .fallbackToCPU(recoverable: true))
        #expect(WebMath.lossActionForPolicy(
            policy: .recover, isWebGL: true, gpuFirst: false, embedded: true, document: false
        ) == .pauseForRestore)

        #expect(WebMath.webFrameGate(suspended: false, draw: .handingOver(waitingForGpu: true), quietCandidate: false) == .draw)
        #expect(WebMath.webFrameGate(suspended: false, draw: .gpu, quietCandidate: true) == .quietTimer)
        #expect(WebMath.webFrameGate(suspended: false, mode: .terminalFailed, quietCandidate: false) == .skip)
        #expect(WebMath.webFrameGate(suspended: true, mode: .gpu, quietCandidate: false) == .skip)

        #expect(WebMath.webWakeCovered(hidden: true, suspended: false) == true)
        #expect(WebMath.webHiddenTimerTarget(deadline: 1.0, polledAt: 1.0) > 1.01)
        #expect(abs(WebMath.webTouchEventTime(rtNow: 10.0, eventTimestampMs: 950, perfNowMs: 1000) - 9.95) < 1e-6)
        #expect(WebMath.webTouchHoldPolicy(liveContextMenu: true) == .hostContextMenu)
        #expect(WebMath.webTouchHoldPolicy(liveContextMenu: false) == .confirmingTimer)

        var rr = WebResizeRedraw.idle
        #expect(WebMath.stepResizeRedraw(&rr, event: .resized).array == [.queueMicrotask])
        #expect(WebMath.stepResizeRedraw(&rr, event: .resized).isEmpty)
        #expect(WebMath.stepResizeRedraw(&rr, event: .fired).array == [.draw])
        #expect(rr == .idle)
    }

    @Test("WebSurfaceHealth backoff, 5-failure give-up, and resize reset")
    func surfaceHealthMachine() {
        var seq = Seq()
        var health = WebSurfaceHealth.ready(failures: 0)

        for i in 1...5 {
            let attempt = seq.nextAttempt()
            #expect(health.step(seq: &seq, event: .begin(attempt)).isEmpty)
            let eff = health.step(seq: &seq, event: .outcome(attempt: attempt, error: "err\(i)")).array
            if i < 5 {
                let retryEff = eff.compactMap { e -> (AttemptToken, Double)? in
                    if case .scheduleRetry(let tok, let delay) = e { return (tok, delay) }
                    return nil
                }
                guard let (retryAttempt, delay) = retryEff.first else {
                    Issue.record("Expected scheduleRetry on failure \(i)")
                    return
                }
                #expect(delay > 0)
                #expect(health.step(seq: &seq, event: .retryDue(AttemptToken(9999))).isEmpty)
                #expect(health.step(seq: &seq, event: .retryDue(retryAttempt)).array == [.configure])
            } else {
                #expect(eff == [.reportGaveUp("err5")])
                #expect(health == .gaveUp)
            }
        }
        #expect(health.step(seq: &seq, event: .resized).isEmpty)
        #expect(health == .ready(failures: 0))
    }

    @Test("WebGpuStartup quiet window, urgent NeedsGpu, and WebGPU->WebGL2 fallback")
    func gpuStartupMachine() {
        var seq = Seq()
        var startup = WebGpuStartup.idle

        let startEff = startup.step(
            seq: &seq,
            event: .firstPresented(at: 0, hasNavigatorGPU: true, compilesAsync: false, webglEnabled: true)
        ).array
        guard case .scheduleCheck(let timerToken, let delay) = startEff.first else {
            Issue.record("Expected scheduleCheck")
            return
        }
        #expect(delay == WebGpuStartup.quietSeconds)

        // Urgent NeedsGpu advances to immediate probeWebGPU check
        let urgentEff = startup.step(
            seq: &seq,
            event: .needsGPU(at: 0.05, hasNavigatorGPU: true, webglEnabled: true)
        ).array
        guard case .scheduleCheck(let urgentTok, let urgentDelay) = urgentEff.first else {
            Issue.record("Expected urgent scheduleCheck")
            return
        }
        #expect(urgentDelay == 0)
        // Old quiet timer is now stale
        #expect(startup.step(seq: &seq, event: .checkDue(attempt: timerToken, now: 0.06)).isEmpty)

        // Urgent check fires -> asks WebGPU
        #expect(startup.step(seq: &seq, event: .checkDue(attempt: urgentTok, now: 0.06)).array == [.askWebGPU])

        // WebGPU fails -> schedules immediate WebGL2 fallback
        let fbEff = startup.step(seq: &seq, event: .webGPUFailed(now: 0.1)).array
        guard case .scheduleCheck(let glTok, let glDelay) = fbEff.first else {
            Issue.record("Expected WebGL2 fallback scheduleCheck")
            return
        }
        #expect(glDelay == 0)
        #expect(startup.step(seq: &seq, event: .checkDue(attempt: glTok, now: 0.1)).array == [.askWebGL2])
        #expect(startup == .done)
    }

    @Test func replacementFailuresConsumeTheSameBudgetAsDeviceLoss() {
        let recent = WebGpuLossWindow(losses: 2, lastLossAt: 1)
        #expect(recent.effectiveLosses(at: 300.99) == 2)
        #expect(recent.effectiveLosses(at: 301) == 1)
        #expect(recent.effectiveLosses(at: 601) == 0)
        var recovery = WebGpuRecovery.idle(losses: recent)
        var seq = Seq()
        let retry = recovery.step(seq: &seq, event: .deviceLost(now: 301, reason: "reset")).array
        guard case .scheduleRetry(let token, let delay) = retry.first else {
            Issue.record("Expected a retry after five quiet minutes")
            return
        }
        #expect(delay == 0.2)
        let effects = recovery.step(seq: &seq, event: .retryDue(attempt: token)).array
        guard case .acquire(let attempt) = effects.first else {
            Issue.record("Expected a new adapter request")
            return
        }
        #expect(recovery.step(seq: &seq, event: .acquireSucceeded(attempt: token)).isEmpty)
        #expect(recovery.isAcquiring(attempt))
        let failed = recovery.step(seq: &seq, event: .acquireFailed(attempt: attempt, now: 302, reason: "unavailable"))
        #expect(failed.array == [.giveUp(reason: "unavailable")])
        #expect(recovery.isExhausted)
        #expect(recovery.step(seq: &seq, event: .deviceLost(now: 1200, reason: "late")).isEmpty)
    }

    @Test("WebDrawMode, WebGpuRecovery, WebTerminal, WebHandoverState, and WebGlSyncPoll")
    func drawRecoveryAndHandoverMachines() {
        var mode = WebDrawMode.startCpu(.cpuFirst)
        #expect(mode == .cpu(.pendingGpu))
        #expect(mode.step(.pendingGpuReady(restoring: false)).array == [.startHandover(restored: false)])
        #expect(mode == .handingOver)
        #expect(mode.step(.handoverCompleted).array == [.completeHandover])
        #expect(mode == .gpu)
        #expect(mode.step(.webGpuLostFallback(hasCpuCanvas: true)).array == [
            .enterCpu(reason: .webGpuRecovering, clearLastPresented: true)
        ])
        #expect(mode == .cpu(.webGpuRecovering))
        #expect(mode.step(.terminalLatch).isEmpty)
        #expect(mode == .terminalFailed)

        let swiftShader = WebGpuAdapterInfo(name: "ANGLE (Google, SwiftShader)", isFallbackCpu: false)
        #expect(WebMath.isSoftwareAdapter(swiftShader) == true)
        #expect((try? WebMath.checkAdapter(swiftShader, rejectSoftware: true).get()) == nil)
        #expect((try? WebMath.checkAdapter(swiftShader, rejectSoftware: false).get()) != nil)

        var seq = Seq()
        var recovery = WebGpuRecovery.idle(losses: WebGpuLossWindow())
        for t in [1.0, 2.0, 3.0] {
            let eff = recovery.step(seq: &seq, event: .deviceLost(now: t, reason: "device lost")).array
            if t < 3.0 {
                guard case .scheduleRetry(let tok, let delay) = eff.first else {
                    Issue.record("Expected scheduleRetry")
                    return
                }
                #expect(delay == t * 0.1)
                #expect(recovery.step(seq: &seq, event: .deviceLost(now: t, reason: "duplicate")).isEmpty)
                let acq = recovery.step(seq: &seq, event: .retryDue(attempt: tok)).array
                guard case .acquire(let acqTok) = acq.first else {
                    Issue.record("Expected acquire")
                    return
                }
                #expect(recovery.isAcquiring(acqTok))
                #expect(recovery.step(seq: &seq, event: .acquireSucceeded(attempt: acqTok)).isEmpty)
            } else {
                #expect(eff == [.giveUp(reason: "device lost")])
                #expect(recovery == .exhausted)
            }
        }

        var terminal = WebTerminal.live
        #expect(terminal.step(.enter).array == [.latch])
        #expect(terminal.failed == true)
        #expect(terminal.step(.appWake).array == [.pollHidden])
        #expect(terminal.step(.appWake).isEmpty)

        var hSeq = Seq()
        var handover = WebHandoverState.default
        #expect(handover.step(seq: &hSeq, event: .built(checkingGpu: false)).array == [.requestRedraw])
        #expect(handover.step(seq: &hSeq, event: .prepareFrame(checkingGpu: false)).array == [.precheckFeatures])
        #expect(handover.step(seq: &hSeq, event: .prechecked(checkingGpu: false)).array == [.drawGpuFrame])
        let armEff = handover.step(seq: &hSeq, event: .gpuSubmitted(checkingGpu: false, now: 1.0)).array
        guard case .armFinishWait(let waitTok, _) = armEff.first else {
            Issue.record("Expected armFinishWait")
            return
        }
        #expect(handover.waitingForGpu == true)
        #expect(handover.step(seq: &hSeq, event: .gpuDone(attempt: AttemptToken(9999))).isEmpty)
        #expect(handover.step(seq: &hSeq, event: .gpuDone(attempt: waitTok)).array == [.requestRedraw])
        #expect(handover.step(seq: &hSeq, event: .prechecked(checkingGpu: false)).array == [.drawFlipFrame])
        #expect(handover.step(seq: &hSeq, event: .gpuSubmitted(checkingGpu: false, now: 1.1)).array == [.complete])
        #expect(handover == .done)

        var glSeq = Seq()
        var poll = WebGlSyncPoll.idle
        let pollStart = poll.step(seq: &glSeq, event: .start(deadline: 5.0)).array
        guard case .requestAnimationFrame(let raf1) = pollStart.first else {
            Issue.record("Expected requestAnimationFrame")
            return
        }
        #expect(poll.step(seq: &glSeq, event: .animationFrame(attempt: raf1, now: 1.0)).array == [.pollDevice(attempt: raf1)])
        let pollAgain = poll.step(seq: &glSeq, event: .polled(attempt: raf1, completed: false, deviceError: false, now: 1.02)).array
        guard case .requestAnimationFrame(let raf2) = pollAgain.first else {
            Issue.record("Expected second requestAnimationFrame")
            return
        }
        #expect(poll.step(seq: &glSeq, event: .animationFrame(attempt: raf2, now: 1.04)).array == [.pollDevice(attempt: raf2)])
        #expect(poll.step(seq: &glSeq, event: .polled(attempt: raf2, completed: true, deviceError: false, now: 1.04)).isEmpty)
        #expect(poll == .done)

        #expect(WebMath.parsePrimaryPointer(hover: false, coarse: true) == .touch)
        #expect(WebMath.parsePrimaryPointer(hover: false, coarse: false) == .noHover)
        #expect(WebMath.parsePrimaryPointer(hover: true, coarse: false) == .hover)
        #expect(WebMath.parseTextScale(2.0) == 2.0)
        #expect(WebMath.parseTextScale(10.0) == 4.0)
        #expect(WebMath.parseTextScale(0.1) == 0.5)
        let vv = WebMath.parseVisualViewport([10, 410, 800])
        #expect(vv?.top == 10 && vv?.bottom == 410 && vv?.layoutHeight == 800)
        let contrast = WebMath.parseSystemContrast(Array(repeating: [255, 255, 255], count: 8))
        #expect(contrast != nil)
    }

    // MARK: - 4. WebCPUCanvas Degraded Fallback & Dirty Slices

    @Test("WebCPUCanvas degraded fallback strips GPU-only primitives and computes dirty upload slices")
    func cpuCanvasDegradedAndDirtySlices() throws {
        let canvas = WebCPUCanvas()
        let instances: [RenderInstance] = [
            RenderInstance(
                rect: SIMD4(8, 8, 24, 24),
                radii: .zero,
                fill: SIMD4(1, 0, 0, 1),
                params: SIMD4(0, KIND_RECT, 0, 1),
                clip: NO_CLIP
            ),
            RenderInstance(
                rect: SIMD4(0, 0, 64, 64),
                radii: .zero,
                fill: SIMD4(1, 1, 1, 1),
                params: SIMD4(1, KIND_EFFECT, 0, 1),
                clip: NO_CLIP
            ),
        ]
        let frame = RenderFrame(width: 64, height: 64, srgbBlend: true, instances: instances)

        // Default mode does not degrade (compositor: true makes KIND_EFFECT require GPU)
        try canvas.paint(frame, smoothing: .classic, compositor: true, force: false)
        #expect(canvas.needsGPU == true)
        #expect(canvas.degraded == false)
        #expect(canvas.rects.isEmpty)

        // allowDegraded strips KIND_EFFECT and paints dirty rects
        try canvas.paint(frame, smoothing: .classic, compositor: true, force: true, allowDegraded: true)
        #expect(canvas.needsGPU == true)
        #expect(canvas.degraded == true)
        #expect(!canvas.rects.isEmpty)
        let slices = canvas.dirtyUploadSlices()
        #expect(!slices.isEmpty)
        #expect(slices[0].byteEnd > slices[0].byteStart)

        var mask = WebNeedsGpuLogMask()
        #expect(mask.note(.effect) == true)
        #expect(mask.note(.effect) == false)
        #expect(mask.note(.backdropInLayer) == true)
    }

    // MARK: - 5. WebClipboardSession (WebFile, onInputCopy, async image copy ack, read-only)

    @Test("WebClipboardSession delivers WebFiles, invokes onInputCopy, and tracks async image copy acks")
    func webClipboardFilesCustomCopyAndImageAck() throws {
        struct Form {
            var edit = TextEdit("hello world")
            var readonlyEdit = TextEdit("locked")
        }
        let spec = AppSpec<Form>(title: "Clip2921", size: Vec2(400, 300), state: Form()) { _, _ in
            el().children([
                textInput(key: "editor", \.edit).w(200).h(40)
                    .onInputCopy { _, _, _ in ClipboardContent("CUSTOM-COPY") }
                    .onInputPaste { _, _, _ in true },
                textInput(key: "ro", \.readonlyEdit).w(200).h(40)
                    .readOnly(true),
            ])
        }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0)
        let clipboard = WebClipboardSession(host)

        // Focus editor and select all -> onInputCopy overrides selection payload
        host.runtime.state.edit.selectAll()
        _ = host.runtime.accessibilityAction("editor", .press, at: 0.01)
        host.syncField(activate: true)

        #expect(clipboard.copySelection(forCut: false) == true)
        let reqData = try #require(clipboard.takeRequests())
        let reqJSON = try #require(String(data: reqData, encoding: .utf8))
        #expect(reqJSON.contains("CUSTOM-COPY"))

        // Files-only paste delivers WebFile handles without pasting empty text
        let beforeText = host.runtime.state.edit.text
        var receivedCount = 0
        clipboard.onWebFilesPasted = { files, _ in
            receivedCount = files.count
            return true
        }
        let filePaste = WebClipboardContent(
            ClipboardContent(""),
            files: [WebFileDescriptor(id: 9, name: "a.png", type: "image/png", size: 128)]
        )
        #expect(clipboard.paste(filePaste, at: 0.02) == true)
        #expect(receivedCount == 1)
        #expect(clipboard.takePastedWebFiles().count == 1)
        #expect(host.runtime.state.edit.text == beforeText)

        // Async image copy superseding & ack
        let tinyImg = ClipboardImage(width: 1, height: 1, pngData: Data([0x89, 0x50, 0x4E, 0x47]))
        var firstResult: Result<Void, CopyImageError>?
        var secondResult: Result<Void, CopyImageError>?
        _ = clipboard.enqueueImageCopy(tinyImg) { firstResult = $0 }
        let id2 = clipboard.enqueueImageCopy(tinyImg) { secondResult = $0 }
        if case .failure(.superseded) = firstResult {} else {
            Issue.record("Expected first in-flight image copy to be superseded")
        }
        #expect(clipboard.finishWrite(id2, ok: true) == true)
        if case .success = secondResult {} else {
            Issue.record("Expected second image copy ack to succeed")
        }

        // Read-only field rejects cut & paste
        _ = host.runtime.accessibilityAction("ro", .press, at: 0.03)
        host.syncField(activate: true)
        host.runtime.state.readonlyEdit.selectAll()
        #expect(clipboard.copySelection(forCut: true) == false)
        #expect(clipboard.paste(WebClipboardContent(ClipboardContent("x")), at: 0.04) == false)
    }

    // MARK: - 6. WebPopupSession (PopupMenuStyle, visualViewport clamp, safe href)

    @Test("WebPopupSession serializes PopupMenuStyle, clamps to visualViewport, and filters unsafe href")
    func webPopupStyleClampAndHrefSafety() throws {
        let style = PopupMenuStyle(
            background: Color(r: 0, g: 0, b: 0, a: 1),
            text: Color(r: 1, g: 1, b: 1, a: 1),
            fontFamily: "My\"Font",
            fontSize: 14,
            cornerRadius: 8
        )
        let styleObj = try #require(style.toWebJSONObject())
        #expect(styleObj["background"] as? String == "rgb(0, 0, 0)")
        #expect(styleObj["text"] as? String == "rgb(255, 255, 255)")
        #expect(styleObj["fontFamily"] as? String == "\"My\\\"Font\"")
        #expect(styleObj["cornerRadius"] as? Float == 8)

        let clamped = WebPopupSession<Int>.clampToVisualViewport(
            x: 500, y: 700, viewportWidth: 320, visualTop: 50, visualBottom: 300
        )
        #expect(clamped.x == 312)
        #expect(clamped.y == 292)

        struct S {}
        let spec = AppSpec<S>(title: "Popup", size: Vec2(200, 100), state: S()) { _, _ in
            el().w(200).h(100).href("javascript:alert(1)").label("bad")
        }
        let host = WebAppHost(spec: spec)
        _ = host.renderScene(at: 0)
        host.handlePointerMove(x: 20, y: 20, at: 0.01)
        let popup = WebPopupSession(host, style: style)
        let claimData = try #require(popup.secondaryClaim())
        let claim = try JSONDecoder().decode([String: String].self, from: claimData)
        #expect(claim["href"] == nil)
    }

    // MARK: - 7. WebFieldEvents, WebPlatform & WebBrowserSession

    @Test("WebFieldEvents preserves CRLF, supports secure replace, credential peer autofill, and blur")
    func fieldEventsCrlfSecurePeerAndBlur() throws {
        struct Form {
            var notes = TextEdit("line1\r\nline2")
            var user = TextEdit("")
            var pass = TextEdit("")
        }
        let spec = AppSpec<Form>(title: "Fields", size: Vec2(400, 300), state: Form()) { _, _ in
            el().children([
                textInput(key: "notes", \.notes).w(200).h(60),
                textInput(key: "user", \.user).w(200).h(40).autofill(.username),
                textInput(key: "pass", \.pass).w(200).h(40).secure().autofill(.currentPassword),
            ])
        }
        let host = WebAppHost(spec: spec)
        _ = host.renderScene(at: 0)

        #expect(Runtime<Form>.crlfMatchingWindow(lfExpected: "line1\nline2", in: "line1\r\nline2", at: 0) == "line1\r\nline2")
        #expect(Runtime<Form>.restoreCRLF(fromOriginal: "line1\r\nline2", editedLF: "line1\nlineX") == "line1\r\nlineX")
        #expect(Runtime<Form>.byteOffsetMappingLFtoCRLF(in: "a\r\nb", lfUTF16: 2) == 3)

        // Focus username -> mirror discovers paired password credential peer (`#2572`)
        _ = host.runtime.accessibilityAction("user", .press, at: 0.02)
        _ = host.renderScene(at: 0.02)
        host.syncField(activate: true)
        let passKey = try #require(host.fieldMirror?.peer?.key)
        #expect(passKey.hasSuffix("@pass"))
        #expect(host.fieldMirror?.peer?.secure == true)
        #expect(host.handleCredentialPeerAutofill(key: passKey, text: "s3cr3t", secure: true, at: 0.03) == true)
        #expect(host.runtime.state.pass.text == "s3cr3t")

        // Focus password -> handleSecureFieldReplace replaces entire password (`#1607`)
        _ = host.runtime.accessibilityAction("pass", .press, at: 0.04)
        _ = host.renderScene(at: 0.04)
        #expect(host.handleSecureFieldReplace(key: passKey, text: "new-pw", at: 0.05) == true)
        #expect(host.runtime.state.pass.text == "new-pw")

        // Stale blur key ignored; matching key blurs (`#2313`)
        #expect(host.handleFieldBlur(key: "wrong", at: 0.06) == false)
        #expect(host.runtime.focusedPath == passKey)
        #expect(host.handleFieldBlur(key: passKey, at: 0.07) == true)
        #expect(host.runtime.focusedPath == nil)
    }

    @Test("WebKeyMap media keys, keyBase, WebAppHost init/visibility/pointer-lock/onFrameDrawn")
    func webPlatformEventsAndHostHooks() throws {
        #expect(WebKeyMap.translateMediaKey("MediaPlayPause") == .playPause)
        #expect(WebKeyMap.translateMediaKey("MediaTrackNext") == .next)
        #expect(WebKeyMap.translateMediaKey("Enter") == nil)
        #expect(WebKeyMap.keyBase(key: "a", mods: .none) == "a")
        #expect(WebKeyMap.keyBase(key: "A", mods: Mods(shift: true)) == "a")
        #expect(WebKeyMap.keyBase(key: "a", mods: Mods(ctrl: true)) == "a")
        #expect(WebKeyMap.keyBase(key: "Ö", mods: Mods(shift: true, cmd: true)) == "ö")
        #expect(WebKeyMap.keyBase(key: "a", mods: Mods(alt: true)) == nil)
        #expect(WebKeyMap.keyBase(key: "+", mods: Mods(shift: true, ctrl: true)) == nil)
        #expect(WebKeyMap.keyBase(key: " ", mods: Mods(alt: true)) == " ")

        struct State {
            var lastDelta = Vec2(0, 0)
        }
        let spec = AppSpec<State>(title: "HostHooks", size: Vec2(300, 200), state: State()) { _, _ in
            el().w(100).h(100).pointerLock { state, delta, _ in
                state.lastDelta = delta
            }
        }
        let host = WebAppHost(spec: spec)
        var frameDrawnCount = 0
        host.onFrameDrawn = { _ in frameDrawnCount += 1 }
        _ = host.renderScene(at: 0)

        let initOut = host.applyPlatformInit(WebPlatformSnapshot(
            dark: true,
            reducedMotion: true,
            reducedTransparency: true,
            increasedContrast: true,
            textScale: 1.5,
            languages: ["fr-FR"],
            hover: false,
            coarse: true,
            focused: true,
            visible: true,
            visualViewport: [0, 180, 200]
        ), at: 0)
        #expect(initOut.action == .commitFrame)
        #expect(host.runtime.systemDark == true)
        // The browser preference is visible immediately. The view can
        // override it when the requested commit applies the effective value.
        #expect(host.runtime.systemReducedMotion())
        #expect(host.runtime.systemReducedTransparency() == true)
        #expect(host.visualViewport?.bottom == 180)

        #expect(host.handleVisibility(visible: false, focused: false, at: 0.1) == .hide)
        #expect(host.isWindowVisible == false)
        #expect(host.handleVisibility(visible: true, focused: true, at: 0.2) == .show)
        #expect(host.isWindowVisible == true)

        #expect(host.handlePointerLock(locked: true, at: 0.3) == true)
        #expect(host.handlePointerMotion(dx: 5, dy: -3, at: 0.31) == true)
        #expect(host.runtime.state.lastDelta == Vec2(5, -3))

        _ = try host.renderGPUFrame(at: 0.4)
        #expect(host.runtime.reducedMotion)
        #expect(frameDrawnCount == 1)
    }

    @Test("WebBrowserSession routes init, visibility, clipboardCopyAck, and drains webImages")
    func webBrowserSessionNewEventRoutes() throws {
        struct State {}
        let spec = AppSpec<State>(title: "Session", size: Vec2(400, 300), state: State()) { _, _ in
            el().w(100).h(60).webImage("https://example.com/banner.png")
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try session.frame(at: 0)

        let imgData = try #require(session.takeWebImages())
        #expect(String(data: imgData, encoding: .utf8)?.contains("banner.png") == true)
        #expect(session.takeWebImages() == nil)

        let initJSON = #"{"kind":"init","dark":true,"reducedMotion":true,"textScale":1.25,"visible":true,"focused":true}"#
        #expect(session.send(Data(initJSON.utf8), at: 0.05) == true)
        #expect(host.runtime.systemDark == true)

        let visJSON = #"{"kind":"visibility","visible":false,"focused":false}"#
        _ = session.send(Data(visJSON.utf8), at: 0.06)
        #expect(host.isWindowVisible == false)
    }

    // MARK: - 8. WebAccessibility Scheduler, Patcher, Zoom, Secure Sanitize & HTML5 IDs

    @Test("WebA11yScheduler defers scroll, enforces 750ms cap, and honors consumerDemand & document mode")
    func a11ySchedulerTransitions() {
        var seq = Seq()
        var state = WebA11yScheduleState.clean

        let e1 = WebA11yScheduler.step(
            seq: &seq, state: &state,
            event: .frame(now: 1.0, document: false, dirty: true, scrolling: true, nonVirtualCommit: false)
        ).array
        guard case .scheduleSettle(let settleTok, let delay) = e1.first else {
            Issue.record("Expected scheduleSettle")
            return
        }
        #expect(delay == WebA11yScheduleState.scrollSettleSeconds)

        let e2 = WebA11yScheduler.step(
            seq: &seq, state: &state,
            event: .settleDue(attempt: settleTok, now: 1.80, scrolling: true)
        ).array
        guard case .scheduleIdle(let idleTok, _) = e2.first else {
            Issue.record("Expected forced scheduleIdle after 750ms cap")
            return
        }
        let e3 = WebA11yScheduler.step(
            seq: &seq, state: &state,
            event: .idleDue(attempt: idleTok, now: 1.85, scrolling: true)
        ).array
        #expect(e3 == [.flushNow])
        #expect(state == .cooldown(flushedAt: 1.85))
        #expect(state.isClean)

        _ = WebA11yScheduler.step(
            seq: &seq, state: &state,
            event: .frame(now: 2.0, document: false, dirty: true, scrolling: true, nonVirtualCommit: false)
        )
        let demandEff = WebA11yScheduler.step(seq: &seq, state: &state, event: .consumerDemand).array
        #expect(demandEff == [.cancelTimers, .flushNow])
        #expect(state == .clean)

        let docEff = WebA11yScheduler.step(
            seq: &seq, state: &state,
            event: .frame(now: 3.0, document: true, dirty: true, scrolling: true, nonVirtualCommit: false)
        ).array
        #expect(docEff == [.flushNow])
    }

    @Test("WebA11yPatchState computes keyed diffs for upserts, removals, and root dir/lang")
    func a11yKeyedPatchState() throws {
        var patcher = WebA11yPatchState()
        var a = WebA11yMirrorItem(kind: "button", path: "0/a", rect: [10, 20, 80, 30])
        a.text = "Save"
        var b = WebA11yMirrorItem(kind: "button", path: "0/b", rect: [10, 60, 80, 30])
        b.text = "Cancel"

        let rawP1 = patcher.diff(items: [a, b], rootDir: "rtl", rootLang: .some("ar"))
        let p1 = try #require(rawP1)
        #expect(p1["p"] as? Int == 1)
        #expect(p1["dir"] as? String == "rtl")
        #expect(p1["lang"] as? String == "ar")
        #expect((p1["u"] as? [[String: Any]])?.count == 2)

        #expect(patcher.diff(items: [a, b], rootDir: "rtl", rootLang: .some("ar")) == nil)

        let rawP2 = patcher.diff(items: [a], rootDir: "rtl", rootLang: .some("ar"))
        let p2 = try #require(rawP2)
        let deleted = p2["d"] as? [String]
        #expect(deleted == ["button:0/b"])
    }

    @Test("webAnchorID accepts HTML5 numeric IDs and rejects whitespace")
    func webAnchorAndSafeLinks() {
        #expect(webAnchorID("1") == "1")
        #expect(webAnchorID("9-section") == "9-section")
        #expect(webAnchorID("hero_2") == "hero_2")
        #expect(webAnchorID("9 invalid") == nil)
        #expect(webAnchorID("") == nil)
    }

    @Test("WebAccessibilityProjection sanitizeSecureSubtree redacts secure values and emits root dir/lang")
    func a11yProjectionSecureSanitizeAndZoom() throws {
        struct State {
            var pw = TextEdit("topsecret")
        }
        let rt = Runtime(state: State(), viewport: Vec2(400, 300), pixelScale: 1) { _, cx in
            cx.zoom(1.5)
            return el().children([
                textInput(key: "pw", \.pw).w(200).h(40).secure(),
            ])
        }
        rt.setSystemLanguages(["es-ES"])
        _ = rt.frame(at: 0)

        let proj = WebAccessibilityProjection()
        let packetData = try #require(proj.update(rt))
        let json = try #require(String(data: packetData, encoding: .utf8))
        #expect(!json.contains("topsecret"))
        let parsed = try JSONSerialization.jsonObject(with: packetData)
        let obj = try #require(parsed as? [String: Any])
        #expect(obj["lang"] as? String == "es-ES")
        #expect(obj["dir"] as? String == "ltr")
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ next: T) { lock.withLock { value = next } }
}
