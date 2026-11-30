import XCTest
@testable import Rune

final class Sync2921LinuxWin32WaylandTests: XCTestCase {

    // MARK: - WaylandActivation & Wire Order

    func testWaylandActivationLifecycleAndStaleFencing() {
        var seq = Seq()
        var state = WaylandActivation.State.idle
        let ctx = WaylandActivation.InputContext(seat: 7, serial: 42, sourceSurface: 100)

        let e1 = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .activate(token: nil, input: ctx, canRequestToken: true, now: 10.0)
        ).array
        XCTAssertEqual(e1, [.requestToken(attempt: AttemptToken(1), input: ctx)])
        XCTAssertTrue(state.isPending)
        XCTAssertEqual(state.deadline, 12.0)

        // Superseding activate destroys attempt 1 and requests attempt 2.
        let e2 = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .activate(token: nil, input: ctx, canRequestToken: true, now: 10.5)
        ).array
        XCTAssertEqual(e2, [
            .destroyToken(attempt: AttemptToken(1)),
            .requestToken(attempt: AttemptToken(2), input: ctx),
        ])

        // Stale done for attempt 1 is ignored.
        let stale = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .tokenDone(attempt: AttemptToken(1), token: "old")
        ).array
        XCTAssertTrue(stale.isEmpty)
        XCTAssertTrue(state.isPending)

        // Matching done activates and destroys token.
        let done = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .tokenDone(attempt: AttemptToken(2), token: "fresh-token")
        ).array
        XCTAssertEqual(done, [
            .destroyToken(attempt: AttemptToken(2)),
            .activate(token: "fresh-token"),
        ])
        XCTAssertEqual(state, .idle)

        // Timeout fallback emits destroyToken + requestAttention.
        _ = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .activate(token: nil, input: ctx, canRequestToken: true, now: 20.0)
        )
        XCTAssertTrue(WaylandActivation.step(seq: &seq, state: &state, event: .tick(now: 21.9)).isEmpty)
        let timedOut = WaylandActivation.step(seq: &seq, state: &state, event: .tick(now: 22.0)).array
        XCTAssertEqual(timedOut, [.destroyToken(attempt: AttemptToken(3)), .requestAttention])
        XCTAssertEqual(state, .idle)

        // Explicit empty token falls back to attention.
        let empty = WaylandActivation.step(
            seq: &seq,
            state: &state,
            event: .activate(token: "", input: ctx, canRequestToken: true, now: 25.0)
        ).array
        XCTAssertEqual(empty, [.requestAttention])
    }

    func testWaylandActivationBeginTokenRequestWireOrder() {
        struct MockWire: WaylandActivationWire {
            var log: [String] = []
            var flushResult: WaylandActivation.StartFlush
            mutating func getActivationToken() { log.append("get") }
            mutating func setSerial(_ serial: UInt32) { log.append("serial:\(serial)") }
            mutating func setSurface() { log.append("surface") }
            mutating func setAppId(_ appId: String) { log.append("app:\(appId)") }
            mutating func commit() { log.append("commit") }
            mutating func flushStart() -> WaylandActivation.StartFlush { log.append("flush_start"); return flushResult }
            mutating func destroyToken() { log.append("destroy") }
            mutating func drainPending() { log.append("drain") }
            mutating func flush() { log.append("flush") }
        }

        var okWire = MockWire(flushResult: .sent)
        XCTAssertTrue(WaylandActivation.beginTokenRequest(wire: &okWire, serial: 99, appId: "dev.rune.App"))
        XCTAssertEqual(okWire.log, ["get", "serial:99", "surface", "app:dev.rune.App", "commit", "flush_start"])

        var failWire = MockWire(flushResult: .fatal)
        XCTAssertFalse(WaylandActivation.beginTokenRequest(wire: &failWire, serial: 7, appId: ""))
        XCTAssertEqual(failWire.log, ["get", "serial:7", "surface", "commit", "flush_start", "drain", "destroy", "drain", "flush"])
    }

    // MARK: - WaylandWakeScheduler & WaylandSerial

    func testWaylandWakeSchedulerTransitions() {
        var state = WaylandWakeScheduler.State.inactive
        XCTAssertEqual(
            WaylandWakeScheduler.step(state: &state, event: .aboutToWait(wakeOnRead: true, hasPendingEvents: true)).array,
            [.setWakeOnRead(true), .sendWake]
        )
        XCTAssertEqual(state, .wakeQueued)
        // Duplicate pending while queued does not re-send wake.
        XCTAssertTrue(WaylandWakeScheduler.step(state: &state, event: .aboutToWait(wakeOnRead: true, hasPendingEvents: true)).isEmpty)
        XCTAssertTrue(WaylandWakeScheduler.step(state: &state, event: .wakeReceived).isEmpty)
        XCTAssertEqual(state, .watching)
        XCTAssertEqual(WaylandWakeScheduler.step(state: &state, event: .exiting).array, [.setWakeOnRead(false)])
        XCTAssertEqual(state, .inactive)
    }

    func testWaylandSerialTracksPressAndActivationSeparately() {
        var s = WaylandSerial.State()
        XCTAssertEqual(WaylandSerial.step(state: &s, event: .capabilities(seat: 1, pointer: true, touch: false, keyboard: true)), [
            .getPointer(seat: 1),
            .getKeyboard(seat: 1),
        ])
        _ = WaylandSerial.step(state: &s, event: .pointerEnter(seat: 1, surface: 10))
        _ = WaylandSerial.step(state: &s, event: .pointerButton(seat: 1, serial: 500, pressed: true))
        _ = WaylandSerial.step(state: &s, event: .pointerButton(seat: 1, serial: 501, pressed: false))
        _ = WaylandSerial.step(state: &s, event: .keyboardEnter(seat: 1, surface: 20))
        _ = WaylandSerial.step(state: &s, event: .keyboardKey(seat: 1, serial: 600, pressed: true))

        // Drag start for surface 10 must return the press serial (500), never release (501) or key (600).
        XCTAssertEqual(s.latestForSurface(10), WaylandSerial.CapturedSerial(seat: 1, serial: 500, kind: .pointer))
        // Latest input / activation input returns keyboard serial 600 on surface 20.
        XCTAssertEqual(s.latestInput(), WaylandSerial.CapturedSerial(seat: 1, serial: 600, kind: .keyboard))
        XCTAssertEqual(s.latestActivationInput(), WaylandActivation.InputContext(seat: 1, serial: 600, sourceSurface: 20))

        // Removing pointer capability clears pointer state and emits release.
        XCTAssertEqual(
            WaylandSerial.step(state: &s, event: .capabilities(seat: 1, pointer: false, touch: false, keyboard: true)),
            [.releasePointer(seat: 1)]
        )
        XCTAssertNil(s.latestForSurface(10))
    }

    // MARK: - WaylandBackdropPolicy & Region Math

    func testWaylandBackdropPolicyAndRegionBudget() {
        XCTAssertEqual(
            WaylandBackdropPolicy.chooseProtocol(hasExt: true, extBlurCapable: false, hasKde: true),
            .extBackgroundEffect(blurCapable: false)
        )
        XCTAssertEqual(
            WaylandBackdropPolicy.chooseProtocol(hasExt: false, extBlurCapable: false, hasKde: true),
            .kdeKwinBlur
        )
        XCTAssertTrue(WaylandBackdropPolicy.extCapabilitiesHasBlur(0b101))
        XCTAssertFalse(WaylandBackdropPolicy.extCapabilitiesHasBlur(0b100))

        // Rounded bottom whole-surface region decomposition.
        let spec = WaylandBlurRegionMath.RegionSpec.fromSurface(
            physicalSize: (800, 600),
            windowScale: 2.0,
            bottomCornerRadiusPoints: 12.0
        )
        XCTAssertEqual(spec.logicalWidth, 400)
        XCTAssertEqual(spec.logicalHeight, 300)
        XCTAssertEqual(spec.bottomCornerRadius, 12)
        let rects = WaylandBlurRegionMath.buildBlurRects(spec)
        XCTAssertEqual(rects.first, WaylandBlurRegionMath.RegionRect(x: 0, y: 0, width: 400, height: 288))
        XCTAssertGreaterThan(rects.count, 1)

        // Per-element blur region budget cap (<= 512 rects).
        let manyCards = (0..<40).map { i in
            WaylandMaterialBlur(
                rect: [Float(i * 10), 0, 200, 200],
                radius: 40,
                clip: [0, 0, 2000, 2000],
                opacity: 0.9
            )
        }
        let region = WaylandBlurRegionMath.buildElementsRegion(
            materials: manyCards,
            hasMaterials: true,
            windowScale: 1.0,
            surfaceLogical: (2000, 2000)
        )
        let emitted = WaylandBlurRegionMath.buildBlurRegionRects(region)
        XCTAssertGreaterThan(emitted.count, 0)
        XCTAssertLessThanOrEqual(emitted.count, WaylandBlurRegionMath.maxBlurRegionRects)
    }

    func testSurfaceBlurTrackerExtLifecycleAndKdeDedup() {
        struct FakeSeam: WaylandBlurSeam {
            var ops: [String] = []
            var nextRegion = 1
            mutating func createRegion() -> Int? { defer { nextRegion += 1 }; ops.append("create_region:\(nextRegion)"); return nextRegion }
            mutating func regionAdd(_ region: Int, rect: WaylandBlurRegionMath.RegionRect) { ops.append("add:\(region)") }
            mutating func regionDestroy(_ region: Int) { ops.append("destroy_region:\(region)") }
            mutating func extGetBackgroundEffect() -> Bool { ops.append("ext_get"); return true }
            mutating func extSetBlurRegion(_ region: Int?) { ops.append("ext_set:\(region.map(String.init) ?? "nil")") }
            mutating func extDestroyEffect() { ops.append("ext_destroy") }
            mutating func kdeCreate() -> Bool { ops.append("kde_create"); return true }
            mutating func kdeSetRegion(_ region: Int?) { ops.append("kde_set:\(region.map(String.init) ?? "nil")") }
            mutating func kdeCommit() { ops.append("kde_commit") }
            mutating func kdeUnset() { ops.append("kde_unset") }
            mutating func kdeRelease() { ops.append("kde_release") }
        }

        var tracker = WaylandBackdropPolicy.SurfaceBlurTracker()
        var seam = FakeSeam()
        let extInputs = WaylandBackdropPolicy.Inputs(
            requested: .none,
            isWayland: true,
            transparent: true,
            alphaMode: .preMultiplied,
            cpuPainter: false,
            protocol: .extBackgroundEffect(blurCapable: true)
        )
        let whole = WaylandBlurRegionMath.RegionSpec(logicalSize: (400, 300), bottomCornerRadius: 0)

        // Before first frame presented, syncBackdrop ignores material regions.
        let pre = tracker.syncBackdrop(
            inputs: extInputs,
            wholeSurfaceSpec: whole,
            materialRegion: .elements([]),
            envMode: .auto,
            isOverlay: false,
            forceReapply: false,
            seam: &seam
        )
        XCTAssertFalse(pre.needsCommit)
        XCTAssertTrue(seam.ops.isEmpty)

        // On first frame, empty Elements keeps ActiveExt alive with explicit empty wl_region.
        let presented = tracker.syncFrameMaterials(
            inputs: extInputs,
            wholeSurfaceSpec: whole,
            materialRegion: .elements([]),
            envMode: .auto,
            isOverlay: false,
            seam: &seam
        )
        XCTAssertTrue(presented.needsCommit)
        XCTAssertTrue(presented.materialBlurEnabled)
        XCTAssertEqual(seam.ops, ["create_region:1", "ext_get", "ext_set:1", "destroy_region:1"])

        // Closing destroys effect once and ignores later syncs.
        XCTAssertTrue(tracker.close(seam: &seam))
        XCTAssertFalse(tracker.close(seam: &seam))
        XCTAssertEqual(tracker.state, .closed)

        // KDE square-to-square resize deduplicates with zero wire traffic.
        var kdeTracker = WaylandBackdropPolicy.SurfaceBlurTracker()
        var kdeSeam = FakeSeam()
        let kdeInputs = WaylandBackdropPolicy.Inputs(
            requested: .blur,
            isWayland: true,
            transparent: true,
            alphaMode: .preMultiplied,
            cpuPainter: false,
            protocol: .kdeKwinBlur
        )
        let k1 = kdeTracker.sync(inputs: kdeInputs, regionSpec: whole, isOverlay: false, forceReapply: false, seam: &kdeSeam)
        XCTAssertEqual(k1.active, .blur)
        XCTAssertTrue(k1.needsCommit)
        let opsAfterCreate = kdeSeam.ops.count
        let k2 = kdeTracker.sync(
            inputs: kdeInputs,
            regionSpec: WaylandBlurRegionMath.RegionSpec(logicalSize: (500, 400), bottomCornerRadius: 0),
            isOverlay: false,
            forceReapply: false,
            seam: &kdeSeam
        )
        XCTAssertEqual(k2.active, .blur)
        XCTAssertFalse(k2.needsCommit)
        XCTAssertEqual(kdeSeam.ops.count, opsAfterCreate)
    }

    // MARK: - Wayland Pipe Read/Write, Drag Source, Drop, Primary Selection, Presentation, Output

    func testWaylandPipeReadAndWriteBounded() {
        struct FakeReadDriver: WaylandPipeReadDriver {
            var t: Double = 0
            var chunks: [[UInt8]]
            mutating func now() -> Double { t }
            func cancelled() -> Bool { false }
            mutating func poll(timeoutMs: Int32) -> WaylandPipeRead.Poll { .readable }
            mutating func read(into buffer: inout [UInt8], maxCount: Int) -> WaylandPipeRead.Read {
                if chunks.isEmpty { return .eof }
                let next = chunks.removeFirst()
                let n = min(next.count, maxCount)
                for i in 0..<n { buffer[i] = next[i] }
                if n < next.count { chunks.insert(Array(next[n...]), at: 0) }
                return .bytes(n)
            }
        }

        var d1 = FakeReadDriver(chunks: [Array("hello ".utf8), Array("world".utf8)])
        XCTAssertEqual(
            WaylandPipeRead.readBounded(driver: &d1, maxBytes: 32, timeout: 1.0),
            .bytes(Array("hello world".utf8))
        )
        var d2 = FakeReadDriver(chunks: [Array("123456".utf8)])
        XCTAssertEqual(
            WaylandPipeRead.readBounded(driver: &d2, maxBytes: 4, timeout: 1.0),
            .tooLarge
        )

        struct FakeWriteDriver: WaylandPipeWriteDriver {
            var t: Double = 0
            var written: [UInt8] = []
            var brokenAfter: Int? = nil
            mutating func now() -> Double { t }
            func cancelled() -> Bool { false }
            mutating func pollWritable(timeoutMs: Int32) -> WaylandPipeWrite.Poll { .writable }
            mutating func write(_ slice: ArraySlice<UInt8>) -> WaylandPipeWrite.Write {
                if let limit = brokenAfter, written.count >= limit { return .brokenPipe }
                let n = min(slice.count, 3)
                written.append(contentsOf: slice.prefix(n))
                return .bytes(n)
            }
        }

        var w1 = FakeWriteDriver()
        XCTAssertEqual(WaylandPipeWrite.writeBounded(driver: &w1, payload: Array("abcdefg".utf8), maxBytes: 16, timeout: 5.0), .complete)
        XCTAssertEqual(w1.written, Array("abcdefg".utf8))
        var w2 = FakeWriteDriver(brokenAfter: 3)
        XCTAssertEqual(WaylandPipeWrite.writeBounded(driver: &w2, payload: Array("abcdefg".utf8), maxBytes: 16, timeout: 5.0), .peerClosed)
        XCTAssertEqual(WaylandPipeWrite.writeBounded(driver: &w2, payload: [1, 2, 3], maxBytes: 2, timeout: 5.0), .tooLarge)
    }

    func testWaylandDragIconMimeAndSourceMachine() {
        XCTAssertEqual(WaylandDragIcon.attachPlacement(offset: (-5, -8), surfaceVersion: 4), .attachOffset(dx: -5, dy: -8))
        XCTAssertEqual(WaylandDragIcon.attachPlacement(offset: (-5, -8), surfaceVersion: 5), .surfaceOffset(dx: -5, dy: -8))
        XCTAssertEqual(WaylandDragIcon.integerBufferScale(width: 64, height: 64, windowScale: 2.0), 2)
        XCTAssertEqual(WaylandDragIcon.integerBufferScale(width: 63, height: 64, windowScale: 2.0), 1)
        XCTAssertEqual(WaylandDragIcon.integerBufferScale(width: 64, height: 64, windowScale: 1.5), 1)

        // Straight RGBA [200, 100, 50, 128] -> premultiplied ARGB8888.
        let argb = WaylandDragIcon.rgbaToPremultipliedARGB8888([200, 100, 50, 128])
        XCTAssertEqual(argb.count, 4)

        let offers = WaylandDragMime.assembleOffers(
            custom: [("text/plain", Array("custom".utf8))],
            paths: ["/tmp/hello world.txt"],
            png: [0x89, 0x50],
            plainText: "fallback"
        )
        XCTAssertEqual(offers.map(\.mime), ["text/plain", "text/uri-list", "image/png", "text/plain;charset=utf-8"])
        XCTAssertEqual(String(bytes: offers[1].bytes, encoding: .utf8), "file:///tmp/hello%20world.txt\r\n")

        // Hyprland fallback: v3 dnd_finished without prior action resolves Copied if Copy was offered.
        var state = WaylandDragSourceMachine.State.idle
        let startEffects = WaylandDragSourceMachine.step(
            state: &state,
            event: .start(
                dragId: 1, seat: 3, originSurface: 44, serial: 9, version: 3,
                withinApp: false, offers: offers,
                actionsMask: WaylandDragMime.dndActionMask(offersCopy: true, offersMove: true),
                withIcon: true
            )
        )
        XCTAssertEqual(startEffects.count, 2)
        _ = WaylandDragSourceMachine.step(state: &state, event: .dropPerformed(dragId: 1))
        let finishEffects = WaylandDragSourceMachine.step(state: &state, event: .finished(dragId: 1))
        XCTAssertTrue(finishEffects.contains(.complete(dragId: 1, outcome: .copied)))
        XCTAssertEqual(state, .idle)
    }

    func testWaylandFileDropUriBindingAndMachine() {
        let parsed = WaylandUriList.parse(Array("# comment\r\nfile:///tmp/a%20b.txt\r\nfile://localhost/tmp/c.txt\r\nhttp://example.com/x\r\nfile://remote/bad\r\n".utf8))
        XCTAssertEqual(parsed, ["/tmp/a b.txt", "/tmp/c.txt"])

        // Lazy binding with 500ms grace period.
        var bSeq = Seq()
        var bState = WaylandDropBinding.State.initial
        let key1 = WaylandDropBinding.SyncKey(commit: 1)
        let key2 = WaylandDropBinding.SyncKey(commit: 2)
        XCTAssertTrue(WaylandDropBinding.step(seq: &bSeq, state: &bState, event: .treeSynced(key: key1, hasTargets: true, now: 1.0)).isEmpty)
        XCTAssertEqual(WaylandDropBinding.step(seq: &bSeq, state: &bState, event: .windowReady).array, [.bind])
        let tear = WaylandDropBinding.step(seq: &bSeq, state: &bState, event: .treeSynced(key: key2, hasTargets: false, now: 2.0)).array
        XCTAssertEqual(tear, [.leaveRuntimeDrag, .wakeAt(2.5)])
        let attempt = bState.graceAttempt!
        XCTAssertEqual(WaylandDropBinding.step(seq: &bSeq, state: &bState, event: .graceDue(attempt: attempt, now: 2.5)).array, [.unbind])

        // Drop machine: never calls finishOffer on Ask or Move (only Copy).
        var dSeq = Seq()
        var dState = WaylandDropMachine.State.idle
        let offer = WaylandDropMachine.OfferInfo(id: 5, version: 3, hasUriList: true, selectedAction: .ask)
        _ = WaylandDropMachine.step(seq: &dSeq, state: &dState, event: .enter(serial: 1, surface: 10, target: 1, x: 5, y: 6, offer: offer))
        _ = WaylandDropMachine.step(seq: &dSeq, state: &dState, event: .readComplete(attempt: AttemptToken(1), outcome: .bytes(Array("file:///tmp/x\r\n".utf8))))
        let dropOnAsk = WaylandDropMachine.step(seq: &dSeq, state: &dState, event: .drop).array
        XCTAssertFalse(dropOnAsk.contains(.finishOffer(5)))
        XCTAssertTrue(dropOnAsk.contains(.enqueueStep(surface: 10, token: 1, step: .leave)))

        // Move coalescing in WindowMap.
        var map = WaylandDropMachine.WindowMap()
        let tok = map.register(surface: 10)
        XCTAssertTrue(map.push(surface: 10, token: tok, step: .move(x: 1, y: 2)))
        XCTAssertTrue(map.push(surface: 10, token: tok, step: .move(x: 3, y: 4)))
        XCTAssertEqual(map.take(surface: 10), [.move(x: 3, y: 4)])
    }

    func testWaylandPrimarySelectionPresentationAndOutput() {
        XCTAssertEqual(
            WaylandPrimarySelection.selectBestMime(["STRING", "text/plain", "TEXT/PLAIN; charset=\"UTF-8\""])?.0,
            "TEXT/PLAIN; charset=\"UTF-8\""
        )
        XCTAssertEqual(WaylandPrimarySelection.decodeText([0x63, 0x61, 0x66, 0xE9], encoding: .latin1), "café")

        var ps = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &ps, event: .seatAdded(seat: 1))
        XCTAssertFalse(ps.needsWakeOnRead)
        let writeEff = WaylandPrimarySelection.step(state: &ps, event: .requestWrite(text: "hi", serial: (1, 99)))
        XCTAssertTrue(writeEff.contains(.setSelection(seat: 1, sourceId: 1, serial: 99)))
        XCTAssertTrue(ps.needsWakeOnRead)
        // Self-paste fast path.
        let readEff = WaylandPrimarySelection.step(state: &ps, event: .requestRead(target: "field", preferredSeat: 1))
        XCTAssertEqual(readEff, [.deliverText(attempt: nil, target: "field", text: "hi")])

        // Presentation timespec conversion & 60s skew guard.
        let ts = WaylandPresentation.timespecToInstant(
            now: 100.0, clockNowSec: 1000, clockNowNsec: 500_000_000,
            tvSecHi: 0, tvSecLo: 1000, tvNsec: 490_000_000
        )
        XCTAssertNotNil(ts)
        XCTAssertEqual(ts!, 99.99, accuracy: 1e-6)
        XCTAssertNil(WaylandPresentation.timespecToInstant(
            now: 100.0, clockNowSec: 1000, clockNowNsec: 0,
            tvSecHi: 0, tvSecLo: 1100, tvNsec: 0
        ))

        // Output transform 90-degree axis swap + fractional scale.
        let raw = WaylandOutput.RawOutput(
            mode: (3840, 2160),
            transform: .rotate90,
            integerScale: 2,
            logicalPosition: (1440, 0),
            logicalSize: (1440, 2560)
        )
        let resolved = WaylandOutput.resolve(raw: raw, fallback: WaylandOutput.ResolvedOutput(position: (0, 0), size: (1, 1), scale: 1))
        XCTAssertEqual(resolved.position.0, 1440)
        XCTAssertEqual(resolved.size.0, 2160)
        XCTAssertEqual(resolved.size.1, 3840)
        XCTAssertEqual(resolved.scale, 1.5, accuracy: 1e-6)
    }

    // MARK: - Layer-Shell Machines & Keypad Keysyms

    func testLayerShellLifecycleKeyboardRepeatPointerTextInputAndActivation() {
        XCTAssertEqual(LayerShellExclusiveZone.value(for: .fullDisplay), -1)
        XCTAssertEqual(LayerShellExclusiveZone.value(for: .edge(.top, margin: 8)), 0)

        // Readiness close-sync distinguishes outputGone vs compositor close.
        var lc = LayerShellLifecycleState.initial
        _ = LayerShellLifecycleMachine.step(state: &lc, event: .configure(width: 300, height: 100))
        XCTAssertTrue(lc.isReady)
        XCTAssertEqual(LayerShellLifecycleMachine.step(state: &lc, event: .closed).array, [.sendCloseSync])
        XCTAssertTrue(lc.isClosing)
        _ = LayerShellLifecycleMachine.step(state: &lc, event: .outputRemoved)
        XCTAssertEqual(lc.closeKind, .outputGone)

        // Keyboard focus Released -> Requested refocuses without compositor enter.
        var focus = LayerShellKeyboard.FocusState.unfocused
        XCTAssertEqual(LayerShellKeyboard.stepFocus(state: &focus, event: .enterOurs).array, [.focus(true)])
        XCTAssertEqual(LayerShellKeyboard.stepFocus(state: &focus, event: .released).array, [.focus(false)])
        XCTAssertEqual(LayerShellKeyboard.stepFocus(state: &focus, event: .requested).array, [.focus(true)])
        XCTAssertTrue(focus.isFocused)

        // Compose cancelled swallows Escape, passes Backspace.
        XCTAssertNil(LayerShellKeyboard.keyEventWithCompose(compose: .cancelled, named: .escape, utf32: 0, text: "", mods: .none))
        XCTAssertEqual(
            LayerShellKeyboard.keyEventWithCompose(compose: .cancelled, named: .backspace, utf32: 0, text: "", mods: .none)?.key,
            .backspace
        )
        XCTAssertFalse(LayerShellKeyboard.canRequestKeys(policy: .onDemand, layerVersion: 3))
        XCTAssertTrue(LayerShellKeyboard.canRequestKeys(policy: .onDemand, layerVersion: 4))

        // Repeat auto-repeat with AttemptToken fencing.
        var rSeq = Seq()
        var rState = LayerShellRepeat.State.initial
        _ = LayerShellRepeat.step(seq: &rSeq, state: &rState, event: .press(key: 30, repeats: true, now: 1.0))
        let rAttempt = rState.attempt!
        let fired = LayerShellRepeat.step(seq: &rSeq, state: &rState, event: .due(attempt: rAttempt, now: 1.2)).array
        XCTAssertEqual(fired.first, .repeat(key: 30))

        // Pointer Shift-wheel converts vertical scroll to horizontal.
        var pState = LayerShellPointer.State.initial
        _ = LayerShellPointer.step(state: &pState, event: .axisValue120(axis: .vertical, value120: 120))
        let wEff = LayerShellPointer.step(state: &pState, event: .frame(mods: Mods(shift: true), framed: true)).array
        if case .wheel(let w)? = wEff.first {
            XCTAssertEqual(w.dx, -120.0, accuracy: 0.01)
            XCTAssertEqual(w.dy, 0.0, accuracy: 0.01)
        } else {
            XCTFail("Expected wheel effect")
        }

        // TextInput zwp_text_input_v3 batched enable + preedit/commit + silent idle done.
        var ti = LayerShellTextInput.State.initial
        _ = LayerShellTextInput.step(state: &ti, event: .sync(.init(setAllowed: true, cursorArea: [10, 20, 2, 18])))
        let onEnter = LayerShellTextInput.step(state: &ti, event: .enter(ours: true)).array
        XCTAssertEqual(onEnter, [
            .enable,
            .setContentTypeNormal,
            .setCursorRectangle(.init(x: 10, y: 20, width: 2, height: 18)),
            .commit,
            .ime(.enabled),
        ])
        XCTAssertTrue(LayerShellTextInput.step(state: &ti, event: .done).isEmpty)
        _ = LayerShellTextInput.step(state: &ti, event: .preedit(text: "漢", cursorBegin: 0, cursorEnd: 3))
        let onDone = LayerShellTextInput.step(state: &ti, event: .done).array
        XCTAssertEqual(onDone.first, .resetCompose)

        // Compose table LRU cache + C fallback.
        var cache = LayerShellComposeTableCache<String>(cap: 2)
        XCTAssertEqual(cache.resolve("fr_FR.UTF-8") { $0 == "C" ? "c-table" : nil }, "c-table")
        XCTAssertTrue(cache.contains("C"))
        XCTAssertTrue(cache.contains("fr_FR.UTF-8"))

        // Frame callback + output reconcile.
        var fc = LayerShellFrameCallback.State.initial
        XCTAssertEqual(LayerShellFrameCallback.step(state: &fc, event: .request).array, [.request(1)])
        XCTAssertFalse(fc.isReady)
        _ = LayerShellFrameCallback.step(state: &fc, event: .done(1))
        XCTAssertTrue(fc.isReady)

        var outTrack = LayerShellSurfaceOutput(outputId: nil)
        outTrack.enter(5)
        outTrack.leave(5)
        XCTAssertTrue(outTrack.reconcileLiveOutputs { $0 != 5 })

        // Keypad keysyms added in LinuxKeyMap.
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFE20), .tab)
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF9F), .delete)
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF95), .home)
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF9C), .end)
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF96), .arrowLeft)
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF91), .f(1))
        XCTAssertEqual(LinuxKeyMap.namedKeysym(0xFF9E), .insert)
    }
}
