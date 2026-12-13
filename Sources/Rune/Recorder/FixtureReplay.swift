import RuneMotion

/// Opt-in fixture replay. Fixtures obtain time, randomness, synthetic replies
/// and asset checksums exclusively from the supplied provider.
public protocol ReplayFixture {
    associatedtype State
    var id: String { get }
    var buildID: String? { get }
    var viewport: Vec2 { get }
    var environment: Env { get }
    func initialState(effects: inout EffectProvider) throws(UndeclaredEffect) -> State
    static func view(_ state: State, _ cx: inout Cx<State>) -> El<State>
    func applyStep(index: Int, step: ReplayStep, state: inout State, tx: inout Tx,
                   effects: inout EffectProvider) throws(UndeclaredEffect)
}

extension ReplayFixture {
    public var buildID: String? { nil }
    public var environment: Env { Env() }
}

/// Record one sanitized semantic revision per declared step.
public func recordFixtureBaseline<F: ReplayFixture>(
    _ fixture: F, effects: ExternalEffects, steps: [ReplayStep], policy: Runecap.PrivacyPolicy = .strict
) throws(ReplayOutcome) -> ReplayPlan {
    var expected: [Runecap.SemanticSnapshot] = []
    _ = try executeFixture(fixture, effects: effects, steps: steps, expectedCount: nil, policy: policy) { _, snapshot in
        expected.append(snapshot)
        return nil
    }
    return ReplayPlan(fixtureID: fixture.id, expectedBuildID: fixture.buildID, effects: effects,
                      steps: steps, expectedRevisions: expected)
}

/// Stop on the first divergent revision or undeclared external access.
public func runFixtureReplay<F: ReplayFixture>(
    _ fixture: F, plan: ReplayPlan, policy: Runecap.PrivacyPolicy = .strict
) -> ReplayOutcome {
    guard plan.schemaVersion == ReplayPlan.version else {
        return .invalidPlan(reason: "Unsupported replay schema version \(plan.schemaVersion)")
    }
    guard plan.fixtureID.utf8.elementsEqual(fixture.id.utf8) else {
        return .invalidPlan(reason: "Plan targets fixture \(String(reflecting: plan.fixtureID)), got \(String(reflecting: fixture.id))")
    }
    let note: String?
    if let expected = plan.expectedBuildID, let actual = fixture.buildID, !expected.utf8.elementsEqual(actual.utf8) {
        note = "build_id differs between plan \(String(reflecting: expected)) and fixture \(String(reflecting: actual))"
    } else { note = nil }
    do {
        let final = try executeFixture(fixture, effects: plan.effects, steps: plan.steps,
                                       expectedCount: plan.expectedRevisions.count, policy: policy) { index, actual in
            let expected = plan.expectedRevisions[index]
            guard let diff = expected.firstDivergence(from: actual) else { return nil }
            return .diverged(stepIndex: index, actualRevision: actual.revision, expectedRevision: expected.revision,
                             firstDiff: diff, buildNote: note)
        }
        return .matched(stepsExecuted: plan.steps.count, revisionsChecked: plan.expectedRevisions.count,
                        finalRevision: final, buildNote: note)
    } catch {
        return error
    }
}

private func executeFixture<F: ReplayFixture>(
    _ fixture: F, effects: ExternalEffects, steps: [ReplayStep], expectedCount: Int?,
    policy: Runecap.PrivacyPolicy, observe: (Int, Runecap.SemanticSnapshot) -> ReplayOutcome?
) throws(ReplayOutcome) -> UInt64 {
    var provider = try effects.provider()
    let clock = effects.clockDTSeconds ?? []
    guard clock.count == steps.count else {
        throw .invalidPlan(reason: "clock_dt_s length (\(clock.count)) must equal steps length (\(steps.count))")
    }
    guard steps.count <= ReplayPlan.maxSteps else {
        throw .invalidPlan(reason: "steps length (\(steps.count)) exceeds limit (\(ReplayPlan.maxSteps))")
    }
    var end: Double = 0
    for (index, dt) in clock.enumerated() {
        end += dt
        guard dt.isFinite, dt >= 0, end.isFinite else {
            throw .invalidPlan(reason: "clock_dt_s[\(index)] must be finite and non-negative")
        }
    }
    if let expectedCount, expectedCount != steps.count {
        throw .invalidPlan(reason: "expectedRevisions length (\(expectedCount)) must equal steps length (\(steps.count))")
    }
    let initial: F.State
    do {
        initial = try fixture.initialState(effects: &provider)
    } catch {
        throw .undeclaredEffectAccessed(stepIndex: nil, effect: error)
    }

    let env = fixture.environment
    let runtime = Runtime(state: initial, viewport: fixture.viewport, pixelScale: env.scale,
                          systemDark: env.systemDark, view: F.view)
    _ = runtime.frame(at: 0)
    var ids = CaptureIDTable()
    for (index, step) in steps.enumerated() {
        provider.nowSeconds += clock[index]
        var failure: UndeclaredEffect?
        runtime.update { state, tx in
            do throws(UndeclaredEffect) {
                try fixture.applyStep(index: index, step: step, state: &state, tx: &tx, effects: &provider)
            } catch {
                failure = error
            }
        }
        if let failure { throw .undeclaredEffectAccessed(stepIndex: index, effect: failure) }
        _ = runtime.frame(at: provider.nowSeconds)
        let next = Runecap.snapshotSemantic(runtime, ids: &ids, policy: policy)
        if let outcome = observe(index, next.snapshot) { throw outcome }
    }
    return runtime.commitCount
}
