import Foundation
import Testing
@testable import Rune

@Suite struct WaylandShortcutSessionTests {
    private typealias Session = WaylandShortcutSession
    private typealias Item = Session.PortalShortcut
    private typealias Event = Session.Event<Int, Int, Int>
    private typealias Effect = Session.Effect<Int, Int, Int>

    private func item(_ id: UInt32, _ key: String) -> Item {
        Item(id: id, portalId: key, description: key, preferredTrigger: "CTRL+F\(id)")
    }

    private final class Harness {
        var state = Session.State<Int, Int, Int>.initial
        private var seq = Seq()

        @discardableResult
        func run(_ event: Event) -> [Effect] {
            Session.step(seq: &seq, state: &state, event: event).array
        }

        func grant(_ attempt: AttemptToken, session: Int, names: [String]) -> [Effect] {
            run(.bindFinished(attempt: attempt, result: .success(.init(session: session, boundPortalIds: names))))
        }
    }

    @Test func portalNamesUseXkbSymbolsAndCanonicalPhysicalModifiers() throws {
        for (name, token) in [("escape", "Escape"), ("enter", "Return"), ("backspace", "BackSpace"),
                              ("pageup", "Prior"), ("pagedown", "Next"), ("left", "Left"), ("print", "Print"),
                              ("quote", "apostrophe"), ("backquote", "grave"), ("f", "f"), ("F11", "F11")] {
            let parsed = try Shortcut.parseOn("shift+super+alt+ctrl+" + name)
            #expect(parsed.portalTrigger == "CTRL+ALT+SHIFT+LOGO+" + token)
        }
        let key = try Shortcut.parseOn("ctrl+k")
        let details = ShortcutDetails.named("  ", "  ")
        #expect(details.portalId(key) == "ctrl+k")
        #expect(details.portalDescription(key) == "Shortcut ctrl+k")
    }

    @Test func partialConsentUsesExactIdsAndClosesAnEmptyGrant() {
        let a = item(1, "résumé")
        let b = item(2, "re\u{301}sume\u{301}")
        let h = Harness()
        let submitted = h.run(.register(items: [a, b, item(3, a.portalId), item(4, " ")], reply: 99))
        guard case .bind(let attempt, let set)? = submitted.first else { Issue.record("Expected one batch"); return }
        #expect(set.map(\.id) == [1, 2])
        let granted = h.grant(attempt, session: 11, names: [b.portalId])
        guard case .replyRegister(99, let results)? = granted.first, results.count == 4,
              case .failure(.permissionDenied) = results[0], case .success = results[1],
              case .failure(.conflict) = results[2], case .failure(.invalidAccelerator) = results[3] else {
            Issue.record("Expected one consent and three independent errors"); return
        }
        #expect(h.run(.activated(session: 11, portalId: a.portalId, token: "wrong")).isEmpty)
        guard case .activate(2, "token")? = h.run(.activated(session: 11, portalId: b.portalId, token: "token")).first
        else { Issue.record("Could not activate the accepted id"); return }

        let empty = Harness()
        guard case .bind(let next, _)? = empty.run(.register(items: [a], reply: 1)).first,
              case .closeSession(12)? = empty.grant(next, session: 12, names: []).last,
              case .idle(let committed) = empty.state else { Issue.record("Expected empty grant to close"); return }
        #expect(committed.isEmpty)
    }

    @Test func deactivationAndRevocationReleaseOnlyCurrentHolds() {
        let a = item(10, "push-to-talk"), b = item(20, "quick-panel")
        let h = Harness()
        guard case .bind(let attempt, _)? = h.run(.register(items: [a, b], reply: 1)).first
        else { Issue.record("Expected requested shortcuts"); return }
        _ = h.grant(attempt, session: 1, names: [a.portalId, b.portalId])
        h.run(.activated(session: 1, portalId: a.portalId, token: nil))
        #expect(h.run(.deactivated(session: 2, portalId: a.portalId)).isEmpty)
        #expect(h.run(.deactivated(session: 1, portalId: "unknown")).isEmpty)
        guard case .deactivate(10)? = h.run(.deactivated(session: 1, portalId: a.portalId)).first
        else { Issue.record("No real deactivation"); return }
        for _ in 0..<3 { h.run(.activated(session: 1, portalId: b.portalId, token: nil)) }
        #expect(h.run(.sessionClosed(session: 2)).isEmpty)
        let releases = h.run(.sessionClosed(session: 1))
        guard releases.count == 1, case .deactivate(20)? = releases.first
        else { Issue.record("A revoked session must end each active hold exactly once"); return }
        #expect(h.run(.sessionClosed(session: 1)).isEmpty)
        #expect(h.run(.activated(session: 1, portalId: b.portalId, token: nil)).isEmpty)
    }

    @Test func queuedAddsCoalesceAndRemovalWaitsForReplacement() {
        let h = Harness()
        let a = item(1, "a"), b = item(2, "b"), c = item(3, "c")
        guard case .bind(let first, _)? = h.run(.register(items: [a], reply: 1)).first
        else { Issue.record("Missing startup request"); return }
        #expect(h.run(.register(items: [b], reply: 2)).isEmpty)
        #expect(h.run(.register(items: [c], reply: 3)).isEmpty)
        #expect(h.run(.unregister(id: 1, reply: 4)).isEmpty)
        let combined = h.grant(first, session: 21, names: ["a"])
        guard combined.count == 3, case .replyRegister(1, _) = combined[0], case .closeSession(21) = combined[1],
              case .bind(let second, let items) = combined[2]
        else { Issue.record("Expected both queued registrations in a single replacement"); return }
        #expect(items == [a, b, c])
        let update = h.grant(second, session: 22, names: ["a", "b", "c"])
        guard update.count == 4, case .replyRegister(2, _) = update[0], case .replyRegister(3, _) = update[1],
              case .closeSession(22) = update[2], case .bind(let third, let retained) = update[3]
        else { Issue.record("Expected replies before binding the removal"); return }
        #expect(retained == [b, c])
        guard case .replyUnregister(4, .success)? = h.grant(third, session: 23, names: ["b", "c"]).first
        else { Issue.record("Expected removal to finish after consent"); return }
        guard case .closeSession(24)? = h.grant(first, session: 24, names: ["a"]).first,
              case .bound(23, _, _) = h.state else { Issue.record("Stale completion replaced current session"); return }
    }

    @Test func restoreFailureDoesNotLoopAndShutdownFailsPendingWaiters() {
        let h = Harness()
        let a = item(1, "a"), b = item(2, "b")
        guard case .bind(let first, _)? = h.run(.register(items: [a], reply: 1)).first
        else { Issue.record("Missing first request"); return }
        _ = h.grant(first, session: 4, names: ["a"])
        guard case .bind(let second, _)? = h.run(.register(items: [b], reply: 2)).last,
              case .bind(let restore, let prior)? = h.run(.bindFinished(attempt: second, result: .failure(.permissionDenied))).last
        else { Issue.record("Missing restore after denied registration"); return }
        #expect(prior == [a])
        #expect(h.run(.bindFinished(attempt: restore, result: .failure(.permissionDenied))).isEmpty)
        guard case .bind(let third, let items)? = h.run(.register(items: [b], reply: 3)).first
        else { Issue.record("Committed items were lost"); return }
        #expect(items == [a, b])
        h.run(.register(items: [item(3, "c")], reply: 4))
        h.run(.unregister(id: 1, reply: 5))
        let closed = h.run(.shutdown)
        guard closed.count == 4, case .cancelBind(third) = closed[0],
              case .replyRegister(3, let r1) = closed[1], case .failure(.notRunning)? = r1.first,
              case .replyRegister(4, let r2) = closed[2], case .failure(.notRunning)? = r2.first,
              case .replyUnregister(5, .failure(.notRunning)) = closed[3]
        else { Issue.record("Shutdown left an unfinished request"); return }
    }
}

@Suite struct NamedShortcutTests {
    @Test func nativeWaylandNeverFallsBackWhileXWaylandCanUseEitherService() {
        func attempts(_ env: [String: String], native: Bool, grant: Bool = false) -> [Bool] {
            var paths: [Bool] = []
            let _: Result<Void, ShortcutError> = LinuxShortcutEnvironment(env).connect(wayland: native) { portal in
                paths.append(portal)
                return grant ? .success(()) : .failure(.unsupported)
            }
            return paths
        }
        let mixed = ["WAYLAND_DISPLAY": "wayland-0", "DISPLAY": ":88"]
        #expect(attempts(mixed, native: true) == [true])
        #expect(attempts(mixed, native: false) == [true, false])
        #expect(attempts(mixed, native: false, grant: true) == [true])
        let x11 = mixed.merging(["XDG_SESSION_TYPE": " X11 "], uniquingKeysWith: { _, next in next })
        #expect(attempts(x11, native: false) == [false])
        #expect(attempts(x11, native: true) == [true])
        #expect(attempts(["XDG_SESSION_TYPE": " WaYlaNd "], native: false) == [true])
        #expect(attempts(["WAYLAND_DISPLAY": " ", "DISPLAY": " "], native: false).isEmpty)
    }

    private final class Driver: ShortcutBatchBackendDriver, @unchecked Sendable {
        var batches: [[ShortcutRegistration]] = []
        func registerBatch(_ items: [ShortcutRegistration]) -> [Result<Void, ShortcutError>] {
            batches.append(items)
            return items.map { $0.details.id == "denied" ? .failure(.permissionDenied) : .success(()) }
        }
        func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
            .failure(.unsupported)
        }
        func unregister(id: UInt32) -> Result<Void, ShortcutError> { .success(()) }
    }

    @Test func groupedStartupPreservesDeclarationOrderAndDoesNotClaimRejectedChords() throws {
        let driver = Driver()
        let app = App<[String]>(title: "Named shortcuts", size: Vec2(60, 80), state: []) { _, _ in el() }
            .globalShortcutNamed("ctrl+alt+F17", id: " denied ", description: " First ") { _, _ in }
            .globalShortcutNamed("ctrl+alt+F17", id: "conflict", description: "Second") { _, _ in }
            .globalShortcutHoldNamed("ctrl+alt+F18", id: " hold ", description: " Talk ") { state, event, _ in
                state.append(event.phase == .pressed ? "begin" : "end")
            }
        let shared = app.sharedHandle.shared
        let runtime = app.makeRuntime()
        let service = ShortcutGuard.attachWith(shared: shared, wake: Waker {}, headless: false, wayland: true,
                                               connect: { _, _ in .success(driver) })
        defer { service.close() }
        #expect(driver.batches.count == 1)
        let batch = try #require(driver.batches.first)
        #expect(batch.map(\.details) == [.named("denied", "First"), .namedHold("hold", "Talk")])
        #expect(shared.shortcuts.handlers.count == 1)
        #expect(app.handle().takeShortcutErrors() == [.permissionDenied, .alreadyInUse(owner: "Named shortcuts")])
        let key = try Shortcut.parseOn("ctrl+alt+F18")
        for phase: ShortcutPhase in [.pressed, .pressed, .released] {
            try shared.shortcuts.firePhase(key, phase).get()
        }
        service.withReceiving { _ = shared.applyStateUpdates(to: runtime, at: 0) }
        #expect(runtime.state == ["begin", "end"])
        try app.handle().unregisterShortcut(batch[1].id).get()
        #expect(shared.shortcuts.handlers.count == 0)
    }
}
