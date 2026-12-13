import Testing
@testable import Rune

@Suite("Driving lazy loading from Rune transactions")
struct LazyViewTests {
    private struct Feature {
        let slot: LazySlot<String, String>
        var started: [LazyCompleter<String, String>] = []
        static let key = WakeKey(17)
    }

    private func makeRuntime(_ options: LazyOptions = .init(deadline: .seconds(2))) -> Runtime<Feature> {
        let rt = Runtime(state: Feature(slot: .init(options)), viewport: Vec2(320, 120), pixelScale: 1) { state, _ in
            let body: El<Feature> = LazyView(state.slot)
                .idle { text("idle").key("status") }
                .loading { text("loading").key("status") }
                .failed { error in
                    col()
                        .child(text(error.description).key("status"))
                        .child(el().key("retry").size(80, 28)
                            .onPress { (state: inout Feature, tx: inout Tx) in
                                retrySlot(state.slot, key: Feature.key, tx: &tx) { _, reply in
                                    state.started.append(reply)
                                }
                            })
                }
                .ready { text($0).key("status") }
                .finish()
            return col().sizeFull().child(body)
        }
        rt.poll = { state, _, tx in
            driveSlot(state.slot, key: Feature.key, tx: &tx) { _, reply in state.started.append(reply) }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func start(_ rt: Runtime<Feature>) {
        rt.update { state, tx in
            let changed = startSlot(state.slot, key: Feature.key, tx: &tx) { _, reply in
                state.started.append(reply)
            }
            #expect(changed)
        }
        _ = rt.frame(at: 0.1)
    }

    @Test func idleLoadingReadyRequiresOneCommitPerStateChange() throws {
        let rt = makeRuntime()
        #expect(rt.element(byKey: "status")?.text == "idle")
        #expect(rt.wakeDeadline() == nil)
        start(rt)
        #expect(rt.element(byKey: "status")?.text == "loading")
        #expect(rt.wakeDeadline() == 2 && rt.state.started.count == 1)
        let commits = rt.commitCount
        for tick in 2...10 { _ = rt.frame(at: Double(tick) / 10) }
        #expect(rt.commitCount == commits && !rt.hasPendingCommit)
        let reply = try #require(rt.state.started.first)
        #expect(reply.resolve("loaded"))
        _ = rt.frame(at: 1.1)
        #expect(rt.element(byKey: "status")?.text == "loaded")
        #expect(rt.commitCount == commits + 1 && rt.wakeDeadline() == nil)
    }

    @Test func staleReplyAfterDeadlineAndManualRetryIsIgnored() throws {
        let rt = makeRuntime()
        start(rt)
        let stale = try #require(rt.state.started.first)
        _ = rt.frame(at: 2.01)
        #expect(rt.element(byKey: "status")?.text == "lazy load timed out")
        #expect(rt.wakeDeadline() == nil)
        rt.click("retry")
        _ = rt.frame(at: 2.2)
        #expect(rt.state.started.count == 2)
        #expect(!stale.resolve("stale") && rt.wakeDeadline() != nil)
        let reply = try #require(rt.state.started.last)
        #expect(reply.resolve("success"))
        _ = rt.frame(at: 2.3)
        #expect(rt.element(byKey: "status")?.text == "success")
        #expect(rt.wakeDeadline() == nil)
    }

    @Test func retryBackoffOnlyReplacesTimerUntilReady() throws {
        let rt = makeRuntime(.init(deadline: .seconds(1), maxRetries: 1, initialBackoff: .milliseconds(500)))
        start(rt)
        let commits = rt.commitCount
        #expect(rt.wakeDeadline() == 1)
        _ = rt.frame(at: 1)
        #expect(rt.state.slot.isWaitingRetry && rt.wakeDeadline() == 1.5)
        #expect(rt.commitCount == commits && rt.state.started.count == 1)
        _ = rt.frame(at: 1.5)
        #expect(rt.wakeDeadline() == 2.5)
        #expect(rt.commitCount == commits && rt.state.started.count == 2)
        let reply = try #require(rt.state.started.last)
        #expect(reply.resolve("second"))
        _ = rt.frame(at: 1.6)
        #expect(rt.element(byKey: "status")?.text == "second")
        #expect(rt.commitCount == commits + 1 && rt.wakeDeadline() == nil)
        rt.update { state, tx in
            reloadSlot(state.slot, key: Feature.key, tx: &tx) { _, reply in state.started.append(reply) }
        }
        _ = rt.frame(at: 1.7)
        #expect(rt.state.started.count == 3 && rt.wakeDeadline() != nil)
        rt.update { state, tx in _ = resetSlot(state.slot, key: Feature.key, tx: &tx) }
        _ = rt.frame(at: 1.8)
        #expect(rt.wakeDeadline() == nil && rt.state.slot.isIdle)
    }

    @Test func branchSelectionEvaluatesExactlyOnce() throws {
        let slot = LazySlot<String, String>()
        var calls = [String]()
        func record(_ value: String) -> El<Void> {
            calls.append(value)
            return text(value)
        }
        _ = lazyEl(slot, placeholder: { record("waiting") },
                   failed: { record($0.description) }, ready: record)
        let attempt = try #require(slot.load(at: 0).startedAttempt)
        _ = LazyView(slot).loading { record("working") }
            .placeholder { record("unreachable") }.finish()
        _ = slot.fail(attempt, "offline", at: 1)
        _ = lazyStateEl(slot.state, idle: { record("idle") }, loading: { record("loading") },
                        failed: { record($0.description) }, ready: record)
        let next = try #require(slot.retry(at: 2).startedAttempt)
        _ = slot.resolve(next, "done")
        _ = LazyView(slot).failed { record($0.description) }.ready(record).ready(record).finish()
        #expect(calls == ["waiting", "working", "offline", "done"])
    }
}
