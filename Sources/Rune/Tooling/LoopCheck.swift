// crates/rune/src/tooling/loop_check.rs
import Foundation

/// One tally per headless run. A refusal is useful diagnostic information:
/// count it separately from a step that was compared and drew differently.
final class LoopCheckTally {
    typealias Difference = LoopStepCheck.Difference

    private struct Request: Hashable {
        let input: Bool
        let why: String
    }

    private let path: String?
    private var log: FileHandle?
    private var requests: [Request: Int] = [:]
    private(set) var checked = 0
    private(set) var differing = 0
    private(set) var most: UInt = 0
    private(set) var worst: Float = 0

    init(path: String?) { self.path = path }

    func ask<State>(_ runtime: Runtime<State>, previous: RenderFrame?, dt: Double) -> String {
        guard var frame = previous ?? runtime.loopCheck?.referenceFrame else {
            runtime.loopCheck?.begin()
            return "no loop"
        }
        switch runtime.loopStep(frame: &frame, dt: dt) {
        case .failure(let refusal): return refusal.reason
        case .success: return "stepped"
        }
    }

    func add(at time: Double, input: Bool, why: String, compared: Difference?) {
        #if !os(WASI)
        if requests.isEmpty, let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if !FileManager.default.fileExists(atPath: path) { try? Data().write(to: url) }
            if let file = try? FileHandle(forWritingTo: url), (try? file.truncate(atOffset: 0)) != nil {
                log = file
            }
        }
        #endif
        requests[Request(input: input, why: why), default: 0] += 1
        if let compared {
            checked += 1
            if compared.count > 0 { differing += 1 }
            most = max(most, compared.count)
            worst = max(worst, compared.worst)
        }
        if let log {
            let line = Self.row(at: time, input: input, why: why, compared: compared)
            try? log.write(contentsOf: Data(line.utf8))
        }
    }

    /// Match serde_json's key order, nulls for refusals and "inf" for a
    /// command-count or packed soft-edge mismatch.
    static func row(at time: Double, input: Bool, why: String, compared: Difference?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let reason = (try? encoder.encode(why)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        let count = compared.map { String($0.count) } ?? "null"
        let delta = compared.map { $0.worst.isFinite ? String(Double($0.worst)) : "\"inf\"" } ?? "null"
        let t = time.isFinite ? String(time) : "null"
        return "{\"differ\":\(count),\"input\":\(input),\"t\":\(t),\"why\":\(reason),\"worst\":\(delta)}\n"
    }

    func report(to output: FileHandle) throws {
        guard !requests.isEmpty else { return }
        try? log?.close()
        log = nil
        let labels = requests.keys.sorted { a, b in
            a.input == b.input ? a.why < b.why : !a.input
        }.map { key in
            "\(key.input ? "after an event, " : "")\(key.why): \(requests[key] ?? 0)"
        }
        let magnitude = worst == 0 ? "0" : String(worst)
        let summary = "rune: loop check: \(checked) steps checked against ordinary frames, \(differing) differ " +
            "(at most \(most) instances, largest difference \(magnitude)); asked: \(labels.joined(separator: ", "))\n"
        output.write(Data(summary.utf8))
        let reason: String
        if checked == 0 {
            reason = "no step was checked (every frame was refused: see why above)"
        } else if differing > 0 {
            reason = "\(differing) steps differ from the ordinary frame"
        } else {
            output.write(Data("rune: loop check passed\n".utf8))
            return
        }
        output.write(Data("rune: loop check FAILED: \(reason)\n".utf8))
        throw ToolingCheckFailed("loop check failed: \(reason)")
    }
}
