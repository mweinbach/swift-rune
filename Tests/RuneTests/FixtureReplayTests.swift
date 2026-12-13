import Foundation
import Testing
@testable import Rune

@Suite struct FixtureReplayTests {
    private struct Counter: ReplayFixture {
        struct State { var count = 0; var banner = false; var y: Float }
        let id = "counter-fixture"
        var buildID: String? = "build-a"
        var viewport: Vec2 { Vec2(240, 160) }
        var bugAtStep: Int?
        var undeclared = false

        func initialState(effects: inout EffectProvider) throws(UndeclaredEffect) -> State {
            _ = try effects.assetDigest("icon.svg")
            return State(y: Float(effects.nextUInt64() % 4))
        }

        static func view(_ state: State, _ cx: inout Cx<State>) -> El<State> {
            var root: El<State> = col().traceName("fixture_root").size(240, 160)
                .child(el().traceName("counter_box").absolute(x: 8, y: state.y + Float(state.count) * 10).size(60, 20))
            if state.banner { root = root.child(el().traceName("status_banner").size(100, 18)) }
            return root
        }

        func applyStep(index: Int, step: ReplayStep, state: inout State, tx: inout Tx,
                       effects: inout EffectProvider) throws(UndeclaredEffect) {
            if undeclared && index == 1 { _ = try effects.network("GET /undeclared") }
            switch step.tag {
            case "inc":
                state.count += 1
                if bugAtStep == index { state.y += 42 }
                tx.instant()
            case "load_banner":
                state.banner = try effects.network("GET /status").status == 200
                tx.instant()
            case "ipc_ping":
                _ = try effects.ipc("ping")
            default: break
            }
        }
    }

    private var effects: ExternalEffects {
        .init(clockDTSeconds: Array(repeating: 1 / 60, count: 4), seed: 0xC0FF_EE01,
              networkResponses: [.init(key: "GET /status", status: 200, body: [111, 107])],
              ipcResponses: [.init(key: "ping", status: 200)],
              assets: [.init(id: "icon.svg", blake3Hex: String(repeating: "a", count: 64))])
    }

    private var steps: [ReplayStep] {
        [.tagged("inc", params: .object(["limit": .unsigned(.max), "flags": .array([.null, .bool(false)])])),
         .tagged("load_banner"), .tagged("inc"), .tagged("ipc_ping")]
    }

    @Test func parameterObjectsRoundTripByteDistinctKeysInStableOrder() throws {
        let a = "\u{e9}", b = "e\u{301}"
        let params = ReplayValue.object([a: .string("one"), b: .string("two"), "a": .integer(3)])
        #expect(params[a] == .string("one"))
        #expect(params[b] == .string("two"))
        #expect(ReplayValue.string(a) != .string(b))
        #expect(ReplayStep.tagged(a) != .tagged(b))
        let swiftFields: [String: ReplayValue] = [a: .bool(true)]
        #expect(ReplayValue.object(swiftFields)[b] == nil)
        let plan = ReplayPlan(fixtureID: "keys", effects: .pureWithClock(seed: 1, clockDTSeconds: [0.1]),
                              steps: [.tagged("fields", params: params)], expectedRevisions: [])
        let encoded = plan.jsonBytes()
        let decoded = try ReplayPlan.decodeJSON(encoded)
        #expect(decoded == plan)
        #expect(decoded.jsonBytes() == encoded)
        guard case .object(let fields) = decoded.steps.first?.params else {
            Issue.record("Expected an object containing three distinct fields")
            return
        }
        #expect(fields.count == 3)
        #expect(fields.map { Array($0.key.utf8) } == ["a", b, a].map { Array($0.utf8) })
        #expect(fields[a] == .string("one"))
        #expect(fields[b] == .string("two"))
    }

    @Test func baselineRoundTripMatchAndFirstDivergentRevision() throws {
        let plan = try recordFixtureBaseline(Counter(), effects: effects, steps: steps)
        let json = plan.jsonBytes()
        #expect(try ReplayPlan.decodeJSON(json) == plan)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json)) as? [String: Any])
        #expect(object["fixtureId"] as? String == "counter-fixture")
        #expect((object["expectedRevisions"] as? [Any])?.count == 4)
        let result = runFixtureReplay(Counter(), plan: plan)
        guard case .matched(let stepCount, let checked, let final, let note) = result else {
            Issue.record("Expected a semantic match, got \(result)")
            return
        }
        #expect(stepCount == 4 && checked == 4 && final == plan.expectedRevisions.last?.revision)
        #expect(note == nil)
        let changed = runFixtureReplay(Counter(buildID: "build-b", bugAtStep: 2), plan: plan)
        guard case .diverged(let index, _, _, let diff, let build) = changed else {
            Issue.record("Expected the changed fixture to diverge")
            return
        }
        #expect(index == 2)
        #expect(diff.staticName == "counter_box")
        #expect(diff.changedFields == ["rect"])
        #expect(build?.contains("build-b") == true)
    }

    @Test func missingAndUndeclaredEffectsStopReplay() throws {
        let plan = try recordFixtureBaseline(Counter(), effects: effects, steps: steps)
        var missing = plan
        missing.effects.seed = nil
        missing.effects.networkResponses = nil
        #expect(runFixtureReplay(Counter(), plan: missing) == .missingExternalEffects([.seed, .networkResponses]))
        var noAssets = plan
        noAssets.effects.assets = []
        let access = UndeclaredEffect(category: "asset", key: "icon.svg")
        #expect(runFixtureReplay(Counter(), plan: noAssets) == .undeclaredEffectAccessed(stepIndex: nil, effect: access))
        let undeclared = runFixtureReplay(Counter(undeclared: true), plan: plan)
        #expect(undeclared == .undeclaredEffectAccessed(stepIndex: 1, effect: .init(category: "network", key: "GET /undeclared")))
        var invalid = plan
        invalid.effects.clockDTSeconds = [1, -1, 2, 3]
        guard case .invalidPlan = runFixtureReplay(Counter(), plan: invalid) else {
            Issue.record("A negative clock delta must be invalid")
            return
        }
    }

    @Test func splitMixAndReplyConsumptionAreDeterministic() throws {
        var input = ExternalEffects.pureWithClock(seed: 0, clockDTSeconds: [0.1])
        input.networkResponses = [.init(key: "a", status: 200), .init(key: "a", status: 418)]
        var provider = try input.provider()
        let random = provider.nextUInt64()
        #expect(random == 0xE220_A839_7B1D_CDAF)
        #expect(try provider.network("a").status == 200)
        #expect(try provider.network("a").status == 418)
        #expect(throws: UndeclaredEffect(category: "network", key: "a")) { try provider.network("a") }
        #expect(throws: UndeclaredEffect(category: "ipc", key: "a")) { try provider.ipc("a") }
    }
}
