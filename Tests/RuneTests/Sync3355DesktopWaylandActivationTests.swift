import XCTest
@testable import Rune

/// `7515dc393` + `86743540f`: Wayland `xdg_activation_v1` token handoff on `Tx.openURL`
/// (`open_url/wayland_tests.rs`, `platform/wayland/serial_tests.rs`, `platform/wayland/activation_tests.rs`).
final class Sync3355DesktopWaylandActivationTests: XCTestCase {
    typealias Queue<L> = WaylandExternalLinkQueue<L>

    func testTokenDoneDestroysProxyAndLaunchesWithToken() {
        var q = Queue<String>()
        let t0 = 100.0
        XCTAssertEqual(q.step(.enqueue(link: "https://example.com/1", canRequestToken: true, now: t0)),
                       [.requestToken(attempt: AttemptToken(1))])
        XCTAssertTrue(q.hasPending)
        XCTAssertEqual(q.deadline, t0 + WaylandExternalLinks.tokenTimeout)

        // Ticks before the deadline keep waiting.
        XCTAssertTrue(q.step(.tick(now: t0 + WaylandExternalLinks.tokenTimeout - 0.001)).isEmpty)
        XCTAssertEqual(q.count, 1)

        XCTAssertEqual(q.step(.tokenDone(attempt: AttemptToken(1), token: "kwin-token-42")), [
            .destroyToken(attempt: AttemptToken(1)),
            .launch(link: "https://example.com/1", token: "kwin-token-42"),
        ])
        XCTAssertFalse(q.hasPending)
        XCTAssertNil(q.deadline)
        // Duplicate or stale done never double-launches.
        XCTAssertTrue(q.step(.tokenDone(attempt: AttemptToken(1), token: "duplicate")).isEmpty)
    }

    func testTimeoutEmptyTokenStartFailureAndUnavailableProtocolFallBackWithoutDroppingLinks() {
        var q = Queue<String>()
        let t0 = 5.0
        // 1. Unavailable protocol launches immediately without a token.
        XCTAssertEqual(q.step(.enqueue(link: "https://example.com/no-proto", canRequestToken: false, now: t0)),
                       [.launch(link: "https://example.com/no-proto", token: nil)])
        XCTAssertFalse(q.hasPending)

        // 2. Unanswered token times out at the deadline, destroys the proxy, and still launches.
        _ = q.step(.enqueue(link: "https://example.com/timeout", canRequestToken: true, now: t0))
        XCTAssertEqual(q.step(.tick(now: t0 + WaylandExternalLinks.tokenTimeout)), [
            .destroyToken(attempt: AttemptToken(1)),
            .launch(link: "https://example.com/timeout", token: nil),
        ])
        XCTAssertFalse(q.hasPending)
        XCTAssertTrue(q.step(.tokenDone(attempt: AttemptToken(1), token: "too-late")).isEmpty)

        // 3. Empty token destroys the proxy and launches without a token.
        _ = q.step(.enqueue(link: "https://example.com/empty", canRequestToken: true, now: t0))
        XCTAssertEqual(q.step(.tokenDone(attempt: AttemptToken(2), token: "")), [
            .destroyToken(attempt: AttemptToken(2)),
            .launch(link: "https://example.com/empty", token: nil),
        ])

        // 4. Fatal wire start failure destroys the proxy and launches immediately without a token.
        _ = q.step(.enqueue(link: "https://example.com/fail", canRequestToken: true, now: t0))
        XCTAssertEqual(q.step(.tokenStartFailed(attempt: AttemptToken(3))), [
            .destroyToken(attempt: AttemptToken(3)),
            .launch(link: "https://example.com/fail", token: nil),
        ])
        XCTAssertFalse(q.hasPending)
    }

    func testFlushAllDestroysEveryPendingTokenAndLaunchesFifo() {
        var q = Queue<String>()
        let t0 = 1.0, t1 = 1.05
        _ = q.step(.enqueue(link: "https://example.com/a", canRequestToken: true, now: t0))
        _ = q.step(.enqueue(link: "https://example.com/b", canRequestToken: true, now: t1))
        XCTAssertEqual(q.count, 2)
        XCTAssertEqual(q.deadline, t0 + WaylandExternalLinks.tokenTimeout)
        XCTAssertEqual(q.pendingAttempts, [AttemptToken(1), AttemptToken(2)])

        XCTAssertEqual(q.step(.flushAll), [
            .destroyToken(attempt: AttemptToken(1)),
            .launch(link: "https://example.com/a", token: nil),
            .destroyToken(attempt: AttemptToken(2)),
            .launch(link: "https://example.com/b", token: nil),
        ])
        XCTAssertFalse(q.hasPending)
        XCTAssertNil(q.deadline)
        XCTAssertTrue(q.step(.tokenDone(attempt: AttemptToken(1), token: "late")).isEmpty)
    }

    func testInFlightCapPreventsUnboundedTokensWhileStillLaunchingOverflowLinks() {
        var q = Queue<Int>()
        for i in 0..<WaylandExternalLinks.maxInFlight {
            XCTAssertEqual(q.step(.enqueue(link: i, canRequestToken: true, now: 0)),
                           [.requestToken(attempt: AttemptToken(UInt64(i + 1)))])
        }
        XCTAssertEqual(q.count, WaylandExternalLinks.maxInFlight)
        let overflow = WaylandExternalLinks.maxInFlight
        XCTAssertEqual(q.step(.enqueue(link: overflow, canRequestToken: true, now: 0)),
                       [.launch(link: overflow, token: nil)])
        XCTAssertEqual(q.count, WaylandExternalLinks.maxInFlight)
    }

    func testXdgOpenCommandSetsTokenOnlyOnChildEnvAndNeverMutatesProcessEnv() {
        let before = ProcessInfo.processInfo.environment["XDG_ACTIVATION_TOKEN"]
        let withToken = WaylandExternalLinks.xdgOpenCommand(url: "https://example.com/docs", activationToken: "tok-123")
        XCTAssertEqual(withToken.program, "xdg-open")
        XCTAssertEqual(withToken.arguments, ["https://example.com/docs"])
        XCTAssertEqual(withToken.setEnvironment, ["XDG_ACTIVATION_TOKEN": "tok-123"])
        XCTAssertEqual(withToken.removedEnvironment, ["DESKTOP_STARTUP_ID"])
        let child = withToken.environment(inheriting: ["DESKTOP_STARTUP_ID": "stale", "PATH": "/bin"])
        XCTAssertEqual(child, ["XDG_ACTIVATION_TOKEN": "tok-123", "PATH": "/bin"])

        for empty in [nil, ""] as [String?] {
            let without = WaylandExternalLinks.xdgOpenCommand(url: "https://example.com/docs", activationToken: empty)
            XCTAssertTrue(without.setEnvironment.isEmpty)
            XCTAssertEqual(without.removedEnvironment, ["XDG_ACTIVATION_TOKEN"])
            XCTAssertEqual(without.environment(inheriting: ["XDG_ACTIVATION_TOKEN": "inherited"]), [:])
        }
        XCTAssertEqual(ProcessInfo.processInfo.environment["XDG_ACTIVATION_TOKEN"], before)
    }

    // MARK: - begin_token_request with optional serial

    private enum Op: Equatable { case getToken, setSerial(UInt32), setSurface, setAppId(String), commit, flushStart, destroy, drain, flush }

    private struct RecordingWire: WaylandActivationWire {
        var ops: [Op] = []
        var flushResult: WaylandActivation.StartFlush = .sent
        mutating func getActivationToken() { ops.append(.getToken) }
        mutating func setSerial(_ serial: UInt32) { ops.append(.setSerial(serial)) }
        mutating func setSurface() { ops.append(.setSurface) }
        mutating func setAppId(_ appId: String) { ops.append(.setAppId(appId)) }
        mutating func commit() { ops.append(.commit) }
        mutating func flushStart() -> WaylandActivation.StartFlush { ops.append(.flushStart); return flushResult }
        mutating func destroyToken() { ops.append(.destroy) }
        mutating func drainPending() { ops.append(.drain) }
        mutating func flush() { ops.append(.flush) }
    }

    func testBeginTokenRequestOmitsSerialAndEmptyAppId() {
        var ok = RecordingWire()
        XCTAssertTrue(WaylandActivation.beginTokenRequest(wire: &ok, serial: 55, appId: "org.example.app"))
        XCTAssertEqual(ok.ops, [.getToken, .setSerial(55), .setSurface, .setAppId("org.example.app"), .commit, .flushStart])

        // External link with input serial omits set_app_id so the token is not bound to Rune's app id.
        var noId = RecordingWire()
        XCTAssertTrue(WaylandActivation.beginTokenRequest(wire: &noId, serial: 56, appId: ""))
        XCTAssertEqual(noId.ops, [.getToken, .setSerial(56), .setSurface, .commit, .flushStart])

        // Absent/stale input serial omits set_serial while still sending set_surface + commit.
        var surfaceOnly = RecordingWire()
        XCTAssertTrue(WaylandActivation.beginTokenRequest(wire: &surfaceOnly, serial: nil, appId: nil))
        XCTAssertEqual(surfaceOnly.ops, [.getToken, .setSurface, .commit, .flushStart])

        var fatal = RecordingWire(flushResult: .fatal)
        XCTAssertFalse(WaylandActivation.beginTokenRequest(wire: &fatal, serial: 57, appId: nil))
        XCTAssertEqual(fatal.ops, [.getToken, .setSerial(57), .setSurface, .commit, .flushStart, .drain, .destroy, .drain, .flush])
    }

    // MARK: - Stale activation serials (`serial_tests.rs`)

    func testStaleActivationSerialsClearOnSeatRemovalCapabilityLossLeaveFocusLossAndSurfaceDestroy() {
        typealias Ctx = WaylandActivation.InputContext
        var s = WaylandSerial.State()
        func step(_ e: WaylandSerial.Event) { _ = WaylandSerial.step(state: &s, event: e) }
        step(.capabilities(seat: 1, pointer: true, touch: true, keyboard: true))
        step(.capabilities(seat: 2, pointer: true, touch: false, keyboard: true))

        // 1. Pointer leave clears that surface's pointer serial.
        step(.pointerEnter(seat: 1, surface: 10))
        step(.pointerButton(seat: 1, serial: 400, pressed: true))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 1, serial: 400, sourceSurface: 10))
        step(.pointerLeave(seat: 1, surface: 10))
        XCTAssertNil(s.latestActivationInput())

        // 2. Keyboard leave clears that surface's keyboard serial.
        step(.keyboardEnter(seat: 1, surface: 10))
        step(.keyboardKey(seat: 1, serial: 401, pressed: true))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 1, serial: 401, sourceSurface: 10))
        step(.keyboardLeave(seat: 1, surface: 10))
        XCTAssertNil(s.latestActivationInput())

        // 3. Window focus loss clears keyboard serials even without a re-emitted wl_keyboard.enter.
        step(.keyboardKey(seat: 1, serial: 402, pressed: true))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 1, serial: 402, sourceSurface: nil))
        step(.windowFocusLost(surface: 10))
        XCTAssertNil(s.latestActivationInput())

        // 4. Losing a seat capability clears the serial of that device kind.
        step(.touchDown(seat: 1, surface: 10, id: 0, serial: 403))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 1, serial: 403, sourceSurface: 10))
        step(.capabilities(seat: 1, pointer: true, touch: false, keyboard: true))
        XCTAssertNil(s.latestActivationInput())

        // 5. Seat removal falls back to any remaining live seat (or nil).
        step(.pointerEnter(seat: 2, surface: 20))
        step(.pointerButton(seat: 2, serial: 404, pressed: true))
        step(.pointerEnter(seat: 1, surface: 10))
        step(.pointerButton(seat: 1, serial: 405, pressed: true))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 1, serial: 405, sourceSurface: 10))
        step(.seatRemoved(seat: 1))
        XCTAssertEqual(s.latestActivationInput(), Ctx(seat: 2, serial: 404, sourceSurface: 20))
        step(.seatRemoved(seat: 2))
        XCTAssertNil(s.latestActivationInput())

        // 6. Surface destruction discards any remaining serial referencing the dead surface.
        step(.capabilities(seat: 3, pointer: true, touch: false, keyboard: false))
        step(.pointerEnter(seat: 3, surface: 30))
        step(.pointerButton(seat: 3, serial: 406, pressed: true))
        XCTAssertEqual(s.latestForSurface(30)?.serial, 406)
        step(.surfaceDestroyed(surface: 30))
        XCTAssertNil(s.latestActivationInput())
        XCTAssertNil(s.latestForSurface(30))
    }
}
