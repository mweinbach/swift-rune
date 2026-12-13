import Foundation
import Rune

/// Offline .runecap viewer. The demo exercises a geometry jump, a changing
/// toast, a frame-interval spike and a freeze-time semantic revision.
@main
enum RuneCaptureViewer {
    static func demo() throws -> [UInt8] {
        var cap = Runecap()
        let count = 90, jump = 38, spike = 64
        cap.identity = .current()
        cap.identity.viewportPt = SIMD2(720, 440)
        cap.identity.deviceScale = 2
        cap.identity.darkSystem = true
        cap.identity.commitRevision = 12
        cap.identity.presentedFrame = UInt64(count)
        cap.identity.windowLabel = "demo"
        cap.identity.buildID = "offline-demo"
        cap.privacy.omitted.keyEvents = 3
        cap.privacy.omitted.unmarkedKeys = 2
        cap.coverage.observedFrames = UInt64(count)
        cap.coverage.observedWindowSecs = 0.75
        cap.coverage.observedElements = 3
        cap.coverage.observedSemanticNodes = 2
        cap.coverage.observedSemanticDeltas = 1
        cap.coverage.observedIntervals = UInt64(count)
        cap.coverage.observedPerfObservations = 1
        let root = Runecap.SemanticNode(id: 1, role: "box", staticName: "workspace_root",
                                         rectQ: SIMD4(0, 0, 72_000, 44_000), flags: .init(.clips))
        let card = Runecap.SemanticNode(id: 2, parent: 1, role: "button", staticName: "floating_card",
                                        rectQ: SIMD4(44_000, 16_000, 14_000, 7_200),
                                        flags: .init([.focusable, .focused, .moving]))
        cap.timelineElements = [
            .init(id: 1, staticName: root.staticName, initialQ: root.geometry),
            .init(id: 2, staticName: card.staticName, initialQ: .init(4_000, 16_000, 14_000, 7_200, 1_000)),
            .init(id: 3, staticName: "toast_banner")
        ]
        for k in 0..<count {
            let x = 40 + Float(k) * 4.5
            let y = k == jump ? 204 : 160 + sin(Float(k) * 0.14) * 18
            let geometry = Runecap.Quantized(Int32((x * 100).rounded()), Int32((y * 100).rounded()), 0, 0, 0)
            var deltas: [Runecap.TimelineDelta] = [.init(id: 2, mask: 3, values: geometry, jump: k == jump)]
            if k == 20 {
                deltas.append(.init(id: 3, mask: 31, values: .init(46_000, 4_200, 18_000, 5_600, 1_000)))
            } else if k == 55 {
                deltas.append(.init(id: 3, mask: 16, values: .init(opacity: 450)))
            } else if k == 72 {
                deltas.append(.init(id: 3, mask: 0))
            }
            cap.timelineFrames.append(.init(relMS: -Double(count - 1 - k) * 8.33, deltas: deltas))
            cap.frameIntervals.append(.init(frameIndex: UInt64(k), dtMS: k == spike ? 41.8 : 8.33))
        }
        cap.semantic = .init(revision: 12, nodes: [root, card])
        cap.semanticDeltas = [.init(baseRevision: 11, revision: 12, updated: [
            .init(node: card, changedFields: ["rect", "flags"])
        ], removed: [3])]
        cap.perfObservations = [.init(frameIndex: UInt32(spike), kind: "slow_commit", valueMS: 41.8,
                                      detailCode: "layout_spike")]
        return try cap.encode()
    }

    static func loadDemo(into viewer: inout CaptureViewer) {
        do { viewer.dispatch(.loadBytes(try demo(), sourceLabel: "demo.runecap")) }
        catch { viewer.dispatch(.loadError(String(describing: error), sourceLabel: "demo.runecap")) }
    }

    static func initialState(_ arguments: [String]) -> CaptureViewer {
        var viewer = CaptureViewer()
        let extras = ToolingProcessArgs.extraArgs(argv: arguments)
        let boundary = arguments.firstIndex(of: "--") ?? arguments.endIndex
        if arguments[..<boundary].contains("--demo") {
            loadDemo(into: &viewer)
            return viewer
        }
        #if !os(WASI)
        if boundary < arguments.endIndex, arguments.index(after: boundary) != arguments.endIndex {
            viewer.open(URL(fileURLWithPath: arguments[arguments.index(after: boundary)]))
        } else if let path = extras.first(where: { !$0.hasPrefix("-") }) {
            viewer.open(URL(fileURLWithPath: path))
        }
        #endif
        return viewer
    }

    @MainActor
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let app = App<CaptureViewer>(title: "Rune Capture Viewer", size: Vec2(1_180, 740),
                                     minSize: Vec2(780, 520), state: initialState(args)) { viewer, _ in
            viewer.view()
        }
        .poll { viewer, now, tx in viewer.poll(now, tx: &tx) }
        .onKey { viewer, event, tx in viewer.key(event, tx: &tx) }
        .scene("demo") { viewer, _ in loadDemo(into: &viewer) }
        #if os(WASI)
        try app.run(arguments: args)
        #else
        try app.onOpenFiles { viewer, paths, _ in
            if let path = paths.first { viewer.open(path) }
        }.run(arguments: args)
        #endif
    }
}
