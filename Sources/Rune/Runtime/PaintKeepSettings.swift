// crates/rune/src/runtime/paint/keep.rs
import Foundation
import RuneMotion

/// Read once so the hot path never looks at the process environment per node.
struct PaintKeepSettings: Sendable {
    static let process = PaintKeepSettings(ProcessInfo.processInfo.environment)

    let enabled: Bool
    let logLevel: Int
    let strict: Bool

    init(_ environment: [String: String]) {
        enabled = environment["RUNE_PAINT_KEEP"] != "0"
        switch environment["RUNE_PAINT_KEEP_LOG"] {
        case nil, "0": logLevel = 0
        case "2": logLevel = 2
        default: logLevel = 1
        }
        strict = environment["RUNE_PAINT_KEEP_STRICT"] == "1"
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("rune: paint keep: \(message)\n".utf8))
    }
}

extension Runtime {
    @inline(__always)
    var allowsRetainedDraws: Bool {
        PaintKeepSettings.process.enabled && snapshotRecorder == nil &&
            activeTextFlights.isEmpty && activeFlightIds.isEmpty && !cxSettings.viewDefaults.forceFocusRings
    }

    /// Swift keeps individual command ranges. A node can emit more than one
    /// kind of draw, so count draws and mounted nodes independently.
    func logPaintKeep(enabled: Bool) {
        let level = PaintKeepSettings.process.logLevel
        guard level != 0 else { return }
        var rebuilt = 0
        var repainted = 0
        for node in flatNodes {
            switch node.damage {
            case .reused: continue
            case .rebuilt:
                rebuilt += 1
                if level == 2 { PaintKeepSettings.log("  rebuilt \(node.path)") }
            case .repainted:
                repainted += 1
                if level == 2 { PaintKeepSettings.log("  repainted \(node.path)") }
            }
        }
        let tested = paintKeepLastKept + paintKeepLastMisses
        PaintKeepSettings.log("\(paintKeepLastKept) of \(tested) draws reused (on: \(enabled), \(flatNodes.count) nodes, \(rebuilt) rebuilt, \(repainted) repainted)")
    }

    #if DEBUG
    internal func paintKeepMismatch(_ id: NodeId, _ kind: String) {
        paintKeepMismatches += 1
        let path = mountedNode(id)?.path ?? String(describing: id)
        let problem = "\(path) would have copied different \(kind) commands"
        PaintKeepSettings.log("\(problem) (set RUNE_PAINT_KEEP_STRICT=1 to panic)")
        precondition(!paintKeepStrict, problem)
    }
    #endif
}
