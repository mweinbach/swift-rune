import Foundation

struct ReplayCommand {
    static let help = """
    Compare a deterministic replay plan with recorded fixture revisions.

    Usage
      rune replay <plan.json> [--actual-revisions <file.json>] [--validate-only] [--json]

    The plan declares clock_dt_s, seed, network_responses, ipc_responses and assets.
    Pass --validate-only to check effects without comparing fixture revisions.

    Exit status
      3   Missing external effect declarations
      4   First semantic divergence
      5   No actual revisions to compare
    """

    enum Outcome: Equatable {
        case missing([String])
        case noActual(Int)
        case matched(Int)
        case diverged(Int, SemanticDiff)
    }

    static let required = ["clock_dt_s", "seed", "network_responses", "ipc_responses", "assets"]
    let plan: String
    var actual: String?
    var validateOnly = false
    var json = false

    init(_ raw: [String]) throws {
        var args = Arguments(raw)
        var path: String?
        while let (name, inline) = args.next() {
            switch name {
            case "-h", "--help": throw CLIHelpRequested()
            case "--actual-revisions": actual = try args.value(name, inline)
            case "--validate-only": validateOnly = true
            case "--json": json = true
            default:
                guard !name.hasPrefix("-"), path == nil else { throw CLIError.usage("unexpected argument for `rune replay`: \(name)") }
                path = name
            }
        }
        guard let path else { throw CLIError.usage("`rune replay` requires a fixture <plan.json> path") }
        self.plan = path
    }

    static func evaluate(_ value: Any, override: [Any]? = nil) throws -> Outcome {
        guard let plan = value as? [String: Any] else { throw CLIError("replay plan root must be a JSON object") }
        let effects = plan["effects"] as? [String: Any] ?? [:]
        let missing = required.filter { effects[$0] == nil || effects[$0] is NSNull }
        if !missing.isEmpty { return .missing(missing) }
        guard let steps = plan["steps"] as? [Any] else { throw CLIError("replay plan requires a \"steps\" array") }
        guard let clock = effects["clock_dt_s"] as? [Any] else {
            throw CLIError("effects.clock_dt_s must be an array of finite non-negative seconds")
        }
        guard clock.count == steps.count else {
            throw CLIError("effects.clock_dt_s length (\(clock.count)) must equal steps length (\(steps.count))")
        }
        for (index, sample) in clock.enumerated() {
            guard let dt = CLIJSON.number(sample)?.doubleValue, dt.isFinite, dt >= 0 else {
                throw CLIError("effects.clock_dt_s[\(index)] must be finite and non-negative")
            }
        }
        let actual: [Any]
        if let override { actual = override }
        else if let array = plan["actualRevisions"] as? [Any] { actual = array }
        else if plan["actualRevisions"] == nil || plan["actualRevisions"] is NSNull { return .noActual(steps.count) }
        else { throw CLIError("actualRevisions must be a JSON array of semantic snapshots") }

        guard !steps.isEmpty else { throw CLIError("replay plan has zero steps; cannot claim semantic replay match") }
        guard let expected = plan["expectedRevisions"] as? [Any] else {
            throw CLIError("replay plan requires an \"expectedRevisions\" array to compare against")
        }
        guard expected.count == steps.count else {
            throw CLIError("expectedRevisions length (\(expected.count)) must equal steps length (\(steps.count))")
        }
        for index in 0..<min(expected.count, actual.count) {
            if let diff = try SemanticDiff.compare(expected[index], actual[index]) {
                return .diverged(index, diff)
            }
        }
        guard actual.count == expected.count else {
            throw CLIError("expectedRevisions length (\(expected.count)) differs from actualRevisions length (\(actual.count))")
        }
        return .matched(expected.count)
    }

    func run() throws -> String {
        let raw = try CLIJSON.read(plan)
        var revisions: [Any]?
        if let actual {
            let object = try CLIJSON.read(actual)
            if let array = object as? [Any] { revisions = array }
            else if let map = object as? [String: Any] {
                guard let array = (map["revisions"] ?? map["actualRevisions"]) as? [Any] else {
                    throw CLIError("\(actual): expected a JSON array or an object with a \"revisions\" array")
                }
                revisions = array
            } else { throw CLIError("\(actual): expected a JSON array of semantic snapshots") }
        }
        func fail(_ status: Int32, _ message: String, _ payload: [String: Any]) throws -> Never {
            if json { throw CLIError("", code: status, output: try CLIJSON.encode(payload)) }
            throw CLIError(message, code: status)
        }
        switch try Self.evaluate(raw, override: revisions) {
        case .missing(let names):
            let message = "deterministic replay unavailable: missing declared external effects [\(names.joined(separator: ", "))]. Arbitrary live apps cannot be replayed without supplying explicit clock_dt_s, seed, network_responses, ipc_responses, and assets."
            try fail(3, message, ["status": "missing_external_effects", "missing": names, "message": message])
        case .noActual(let count):
            if validateOnly {
                if json {
                    return try CLIJSON.encode(["status": "plan_valid_not_executed", "steps": count, "revisionsChecked": 0])
                }
                return "VALID PLAN (\(count) steps; --validate-only: no semantic revisions were executed or compared)."
            }
            let message = "no actual revisions supplied for comparison (\(count) declared steps). Pass --actual-revisions <file.json> (or embed actualRevisions from rune::rewind::replay::run_fixture_replay), or pass --validate-only to check effect declarations alone."
            try fail(5, message, ["status": "no_actual_revisions", "steps": count, "message": message])
        case .matched(let count):
            if json { return try CLIJSON.encode(["status": "matched", "revisionsChecked": count]) }
            return "MATCHED: all \(count) semantic revision(s) matched the declared fixture baseline."
        case .diverged(let index, let diff):
            let message = "DIVERGED at step \(index) (expected rev \(diff.expectedRevision), actual rev \(diff.actualRevision)): \(diff.detail)"
            try fail(4, message, ["status": "diverged", "stepIndex": index, "divergence": diff.json])
        }
    }
}
