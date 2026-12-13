// crates/rune/src/user_presence/tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("User presence")
struct UserPresenceTests {
    private struct Vault {
        var answers: [UserPresenceEvent] = []
        var window: String?
    }

    private static func event(_ result: UserPresenceResult) -> UserPresenceEvent {
        switch result {
        case .success: .success
        case .failure(let error): .failure(error)
        }
    }

    private static func record(_ state: inout Vault, _ result: UserPresenceResult, _ tx: inout Tx) {
        state.answers.append(event(result))
        state.window = tx.windowKey
    }

    private static func request(_ rt: Runtime<Vault>, _ reason: String = "Unlock") {
        rt.update { _, tx in tx.requestUserPresence(.init(reason), record) }
    }

    private func runtime() -> Runtime<Vault> {
        let rt = Runtime(state: Vault(), viewport: Vec2(200, 100)) { _, _ in el().size(120, 60) }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func defaultsAndValidation() throws {
        let empty = UserPresenceOptions()
        #expect(empty.reason.isEmpty && empty.cancel == nil && empty.allowDeviceCredential)
        let credentials = UserPresenceOptions("Unlock").cancel("Use password")
        #expect(credentials.effectiveCancel == nil)
        try credentials.cancel("  ").validate()
        let biometric = credentials.allowDeviceCredential(false).cancel("  Later  ")
        #expect(biometric.effectiveCancel == "Later")
        try biometric.validate()
        try UserPresenceOptions("Sign", allowDeviceCredential: false).validate()
        for invalid in [empty, .init(" \n"), .init("x\0"), credentials.cancel("x\0"), biometric.cancel("\n ")] {
            #expect(throws: UserPresenceError.self) { try invalid.validate() }
        }
    }

    @Test func errorsHaveDistinctDescriptions() {
        let errors: [UserPresenceError] = [.unavailable, .notEnrolled, .lockedOut, .cancelled, .failed("sensor")]
        #expect(Set(errors.map(\.description)).count == 5)
        #expect(errors.last?.localizedDescription == "sensor")
        #expect(errors.allSatisfy { !$0.description.isEmpty })
    }

    @Test func deferredAnswersKeepWindowIdentity() throws {
        let rt = runtime()
        rt.setWindowKey("secondary")
        #expect(throws: UserPresenceError.failed("no user-presence request is open")) {
            try rt.resolveUserPresence(.success(()))
        }
        let outcomes: [UserPresenceEvent] = [
            .success, .failure(.cancelled), .failure(.lockedOut), .failure(.unavailable),
            .failure(.notEnrolled), .failure(.failed("authentication timed out")),
        ]
        for (index, answer) in outcomes.enumerated() {
            Self.request(rt)
            #expect(rt.userPresence?.reason == "Unlock")
            try rt.resolveUserPresence(answer.result)
            #expect(rt.userPresence == nil)
            #expect(rt.state.answers.count == index)
            _ = rt.frame(at: Double(index + 1) / 60)
            #expect(rt.state.window == "secondary")
            #expect(rt.state.answers.last == answer)
        }
        #expect(rt.state.answers == outcomes)
    }

    @Test func treeAndEffectiveCancel() throws {
        let rt = runtime()
        rt.update { _, tx in tx.requestUserPresence(.init("  Unlock  ").cancel("Abort"), Self.record) }
        let first = try #require(rt.treeJSON()["userPresence"] as? [String: Any])
        #expect(first["reason"] as? String == "Unlock")
        #expect(first["allowDeviceCredential"] as? Bool == true)
        #expect(first["cancel"] == nil)
        try rt.resolveUserPresence(.success(()))
        #expect(rt.treeJSON()["userPresence"] == nil)
        rt.update { _, tx in
            tx.requestUserPresence(.init("Sign", cancel: " Abort ", allowDeviceCredential: false), Self.record)
        }
        let next = try #require(rt.userPresenceJSON())
        #expect(next["cancel"] as? String == "Abort")
        #expect(next["allowDeviceCredential"] as? Bool == false)
    }

    @Test func staleFutureZeroAndDuplicateAnswers() throws {
        let rt = runtime()
        Self.request(rt)
        let first = try #require(rt.takeUserPresence())
        #expect(first.id != 0)
        #expect(rt.takeUserPresence() == nil)
        #expect(!rt.answerUserPresence(0, .success(())))
        #expect(!rt.answerUserPresence(first.id + 1, .success(())))
        #expect(rt.answerUserPresence(first.id, .failure(.cancelled)))
        #expect(!rt.answerUserPresence(first.id, .success(())))
        Self.request(rt)
        let next = try #require(rt.takeUserPresence())
        #expect(!rt.answerUserPresence(first.id, .success(())))
        #expect(rt.answerUserPresence(next.id, .success(())))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == [.failure(.cancelled), .success])
        rt.presenceQueue?.next = .max
        Self.request(rt)
        #expect(rt.takeUserPresence()?.id == 1)
    }

    @Test func invalidAndBusyDoNotDisplaceThePendingPrompt() throws {
        let rt = runtime()
        rt.update { _, tx in
            tx.requestUserPresence(.init("First"), Self.record)
            tx.requestUserPresence(.init("Second"), Self.record)
            tx.requestUserPresence(.init(""), Self.record)
        }
        #expect(rt.userPresence?.reason == "First")
        #expect(rt.state.answers.isEmpty)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == [
            .failure(.failed("a user-presence request is already open")),
            .failure(.failed("user presence reason must not be empty")),
        ])
        try rt.resolveUserPresence(.success(()))
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers.last == .success)
    }

    @Test func mergedAndReplayedTransactionsStartEachRequestOnce() throws {
        let rt = runtime()
        var tx = rt.makeTx(at: 0)
        tx.requestUserPresence(.init("Once"), Self.record)
        var merged = rt.makeTx(at: 0)
        merged.merge(tx)
        merged.merge(tx)
        rt.applyTx(merged, at: 0)
        rt.applyTx(tx, at: 0)
        #expect(rt.userPresence?.reason == "Once")
        try rt.resolveUserPresence(.success(()))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == [.success])
    }

    @Test func unsupportedHostOverlayAndEmbeddedView() throws {
        let rt = runtime()
        Self.request(rt)
        #expect(rt.refuseUserPresence())
        #expect(!rt.refuseUserPresence())
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == [.failure(.unavailable)])
        rt.nativeOverlay = true
        Self.request(rt)
        #expect(rt.userPresence == nil)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers == [.failure(.unavailable), .failure(.unavailable)])

        let spec = AppSpec(size: Vec2(80, 60), state: Vault()) { _, _ in el() }
        #if canImport(Metal) && canImport(QuartzCore)
        let host = try LayerHost(spec: spec, scale: 1, config: EmbedHostConfig(initialSize: spec.size))
        #else
        let host = LayerHost(spec: spec, scale: 1, config: EmbedHostConfig(initialSize: spec.size))
        #endif
        Self.request(host.runtime)
        host.frame(at: 0)
        host.frame(at: 0.1)
        #expect(host.runtime.state.answers == [.failure(.unavailable)])
    }

    @Test func teardownDrainsAcceptedResultsAndBoundsReentrantRequests() throws {
        let rt = runtime()
        Self.request(rt)
        try rt.resolveUserPresence(.success(()))
        Self.request(rt)
        let id = try #require(rt.takeUserPresence()?.id)
        rt.cancelUserPresence()
        #expect(rt.state.answers == [.success, .failure(.cancelled)])
        #expect(!rt.answerUserPresence(id, .success(())))
        func again(_ state: inout Vault, _ result: UserPresenceResult, _ tx: inout Tx) {
            Self.record(&state, result, &tx)
            tx.requestUserPresence(.init("Again"), again)
        }
        let loop = runtime()
        loop.update { _, tx in tx.requestUserPresence(.init("First"), again) }
        loop.cancelUserPresence()
        #expect(loop.state.answers == Array(repeating: .failure(.cancelled), count: 64))
        #expect(loop.userPresence == nil)
    }

    @Test func androidPlannerAndErrorCodes() {
        typealias Platform = AndroidUserPresence
        for allow in [true, false] {
            #expect(Platform.plan(apiLevel: 30, allowDeviceCredential: allow)
                    == .biometricPromptAPI30(allowDeviceCredential: allow, useNegativeButton: !allow))
            #expect(Platform.plan(apiLevel: 29, allowDeviceCredential: allow)
                    == .biometricPromptAPI29(allowDeviceCredential: allow, useNegativeButton: !allow))
        }
        #expect(Platform.plan(apiLevel: 28, allowDeviceCredential: false) == .biometricPromptAPI28)
        for level in 26...28 {
            #expect(Platform.plan(apiLevel: level, allowDeviceCredential: true) == .keyguardCredential)
        }
        for level in 25...27 {
            #expect(Platform.plan(apiLevel: level, allowDeviceCredential: false) == .unavailable)
        }
        #expect(Platform.plan(apiLevel: 25, allowDeviceCredential: true) == .unavailable)
        let cases: [([Int], UserPresenceError)] = [
            ([5, 10], .cancelled), ([11, 14], .notEnrolled), ([1, 12, 15], .unavailable), ([7, 9], .lockedOut),
            ([3], .failed("authentication timed out")), ([4], .failed("authentication failed (4)")),
        ]
        for (codes, expected) in cases {
            for code in codes { #expect(Platform.biometricError(code, message: "") == expected) }
        }
        #expect(Platform.biometricError(3, message: " retry ") == .failed("retry"))
        #expect(Platform.biometricError(8, message: "oem") == .failed("oem"))
        let decoded: [UserPresenceEvent] = [
            .success, .failure(.unavailable), .failure(.notEnrolled), .failure(.cancelled),
            .failure(.lockedOut), .failure(.failed("sensor")),
        ]
        for (number, value) in decoded.enumerated() {
            #expect(Self.event(Platform.decode(status: Int32(number), message: "  sensor  ")) == value)
        }
        #expect(Self.event(Platform.decode(status: 99)) == .failure(.failed("unexpected Android user-presence status (99)")))
    }

    @Test func nativeRepliesFenceStaleOrUnshownPrompts() throws {
        let rt = runtime()
        func deliver(_ id: UInt64, _ extra: String = "") -> Bool {
            AndroidUserPresence.deliver(
                to: rt, data: Data(#"{"requestID":"\#(id)","status":0\#(extra)}"#.utf8)
            )
        }
        Self.request(rt)
        #expect(!deliver(1))
        let id = try #require(rt.takeUserPresence()?.id)
        #expect(!AndroidUserPresence.deliver(to: rt, data: Data("{}".utf8)))
        #expect(!deliver(id + 1))
        #expect(deliver(id, #","biometricErrorCode":10"#))
        Self.request(rt)
        let next = try #require(rt.takeUserPresence()?.id)
        #expect(!deliver(id))
        #expect(deliver(next))
        #expect(!deliver(next))
        _ = rt.frame(at: 1)
        #expect(rt.state.answers == [.failure(.cancelled), .success])
    }

    @Test func scriptParsing() throws {
        let data = Data(#"""
        [
          {"t":0.1,"type":"user-presence","status":"ok"},
          {"t":0.2,"type":"user-presence","status":"cancelled"},
          {"t":0.3,"type":"user-presence","status":"unavailable"},
          {"t":0.4,"type":"user-presence","status":"not-enrolled"},
          {"t":0.5,"type":"user-presence","status":"locked-out"},
          {"t":0.6,"type":"user-presence","status":"timeout"},
          {"t":0.7,"type":"user-presence","status":"failed","message":"bad hardware"},
          {"t":0.8,"type":"user-presence-cancel"}
        ]
        """#.utf8)
        let steps = try HeadlessRunner.parseScript(jsonData: data)
        let answers = steps.compactMap { step -> UserPresenceEvent? in
            guard case .userPresence(let answer) = step.action else { return nil }
            return answer
        }
        #expect(answers == [
            .success, .failure(.cancelled), .failure(.unavailable), .failure(.notEnrolled),
            .failure(.lockedOut), .failure(.failed("authentication timed out")),
            .failure(.failed("bad hardware")), .failure(.cancelled),
        ])
        for invalid in [#"{}"#, #"{"status":"yes"}"#, #"{"status":"failed","message":1}"#] {
            let dict = try #require(JSONSerialization.jsonObject(with: Data(invalid.utf8)) as? [String: Any])
            #expect(throws: ToolingError.self) { try UserPresenceEvent.parse(dict) }
        }
    }

    @Test func switchingAndroidPagesRoutesToTheOriginalWindow() throws {
        let app = App(title: "Vault", size: Vec2(240, 140), state: Vault()) { _, _ in el() }
        let stack = AndroidPageStack()
        stack.setInitial([AppWindowSpec.fromApp("primary", app).boxed()])
        stack.stepTopFrame()
        let primary = try #require((stack.topPage as? AndroidTypedPage<Vault>)?.underlyingRuntime)
        primary.update { _, tx in tx.requestUserPresence(.init("  Check  ").cancel("Cancel"), Self.record) }
        let first = try #require(stack.takeUserPresence())
        #expect(first.reason == "Check" && first.cancel == nil && first.allowDeviceCredential)
        #expect(stack.takeUserPresence() == nil)
        let handle = stack.openPage(AppWindowSpec.fromApp("secondary", app))
        stack.stepTopFrame()
        let secondary = try #require((stack.topPage as? AndroidTypedPage<Vault>)?.underlyingRuntime)
        Self.request(secondary)
        #expect(stack.takeUserPresence() == nil)
        #expect(stack.deliverUserPresence(first.id, .success(())))
        let second = try #require(stack.takeUserPresence())
        #expect(second.id != first.id)
        #expect(!stack.deliverUserPresence(first.id, .success(())))
        handle.close()
        stack.stepTopFrame()
        #expect(secondary.state.answers == [.failure(.cancelled)])
        #expect(secondary.state.window == "secondary")
        #expect(!stack.deliverUserPresence(second.id, .success(())))
        #expect(primary.state.answers == [.success])
        #expect(primary.state.window == "primary")
        Self.request(primary)
        let pending = try #require(stack.takeUserPresence())
        stack.shutdown()
        #expect(primary.state.answers == [.success, .failure(.cancelled)])
        #expect(!stack.deliverUserPresence(pending.id, .success(())))
    }

    @Test func androidFrameStartsOnePromptAndDoesNotAcceptAReplyAfterDestruction() throws {
        let app = App(title: "Vault", size: Vec2(240, 140), state: Vault()) { _, _ in el() }
        let host = AndroidHostCoordinator()
        var requests: [AndroidPresenceRequest] = []
        host.startUserPresence = { requests.append($0) }
        host.pages.setInitial([AppWindowSpec.fromApp("main", app).boxed()])
        _ = host.handle(.resumed)
        _ = host.handle(.surfaceCreated(widthPx: 720, heightPx: 420, scale: 3, dark: false))
        _ = host.handle(.frame)
        let rt = try #require((host.pages.topPage as? AndroidTypedPage<Vault>)?.underlyingRuntime)
        rt.update { _, tx in
            tx.requestUserPresence(.init("Sign", cancel: " Stop ", allowDeviceCredential: false), Self.record)
        }
        _ = host.handle(.frame)
        _ = host.handle(.frame)
        let started = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(started.cancel == "Stop" && !started.allowDeviceCredential)
        _ = host.handle(.destroy)
        #expect(rt.state.answers == [.failure(.cancelled)])
        #expect(!host.pages.deliverUserPresence(started.id, .success(())))
    }
}
