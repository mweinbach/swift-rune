import Foundation
import Rune
#if os(Windows)
import CRuneHelloFloorBare
#endif

/// Step drawn by `hello-floor` (`examples/hello-floor/src/main.rs::Step`).
///
/// - `empty`: filled window, no text (device, swap chain, frame);
/// - `text` (default): one line of text (font stack + glyph atlas page);
/// - `effect`: text under a frosted backdrop-blur bar (effect pipelines + blur pyramid).
public enum HelloFloorStep: String, Sendable, Equatable, CaseIterable {
    case empty
    case text
    case effect
}

/// State for `RuneHelloFloor` (`examples/hello-floor/src/main.rs::State`).
public struct HelloFloorState: Sendable, Equatable {
    public var step: HelloFloorStep

    public init(step: HelloFloorStep = .text) {
        self.step = step
    }
}

/// Parses `HELLO_FLOOR_STEP` (`empty`, `effect`, or default `text`).
public func parseHelloFloorStep(_ raw: String?) -> HelloFloorStep {
    switch raw?.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "empty": return .empty
    case "effect": return .effect
    default: return .text
    }
}

/// Parses `HELLO_FLOOR_MEMORY_POLICY` (`memory-usage`, `performance`, or `manual:<min>-<max>` in MiB).
public func parseHelloFloorMemoryPolicy(_ raw: String) -> GpuMemoryPolicy? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch trimmed {
    case "memory-usage":
        return .memoryUsage
    case "performance":
        return .performance
    default:
        guard trimmed.hasPrefix("manual:") else { return nil }
        let spec = trimmed.dropFirst("manual:".count)
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let minMiB = UInt64(parts[0].trimmingCharacters(in: .whitespaces)),
              let maxMiB = UInt64(parts[1].trimmingCharacters(in: .whitespaces)),
              minMiB <= maxMiB else {
            return nil
        }
        let mib: UInt64 = 1024 * 1024
        let lower = minMiB.multipliedReportingOverflow(by: mib).overflow ? UInt64.max : minMiB * mib
        let upper = maxMiB.multipliedReportingOverflow(by: mib).overflow ? UInt64.max : maxMiB * mib
        return .manual(blockSize: lower..<upper)
    }
}

/// Parses `HELLO_FLOOR_WARM` (`none`, `all`, or `backdrop`).
public func parseHelloFloorWarm(_ raw: String) -> PrewarmEffects? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "none": return PrewarmEffects.none
    case "all": return PrewarmEffects.all
    case "backdrop": return PrewarmEffects.backdropBlur
    default: return nil
    }
}

/// View for `hello-floor` (`examples/hello-floor/src/main.rs::view`).
public func helloFloorView(_ s: HelloFloorState, _ cx: inout Cx<HelloFloorState>) -> El<HelloFloorState> {
    _ = cx
    let t = Tok.theme(dark: true)
    let page: El<HelloFloorState> = col().wFull().hFull().center().bg(t.bg)
    switch s.step {
    case .empty:
        return page
    case .text:
        return page.child(text("Hello, world").font(Tok.Typography.title).color(t.text))
    case .effect:
        return page
            .child(text("Hello, world").font(Tok.Typography.title).color(t.text))
            .child(
                el()
                    .key("frost")
                    .absolute(x: 120.0, y: 150.0)
                    .size(240.0, 60.0)
                    .rounded(12.0)
                    .backdropBlur(8.0)
            )
    }
}

/// `--bare` runs the Win32 sample in this process. Use the standalone
/// `rune-hello-floor-bare` product for measurements without the Swift runtime.
public enum HelloFloorBare {
    public static let diagnosticMessage = "hello-floor-bare measures Direct3D: Windows only"

    public static func isSupportedPlatform() -> Bool {
        #if os(Windows)
        return true
        #else
        return false
        #endif
    }

    public static func runBareMessage() -> String {
        diagnosticMessage
    }
}

/// Source compatibility for clients of the original portable diagnostic.
public typealias HelloFloorBareStub = HelloFloorBare

@main
public enum RuneHelloFloorApp {
    public static func makeSpec(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppSpec<HelloFloorState> {
        let step = parseHelloFloorStep(environment["HELLO_FLOOR_STEP"])
        return AppSpec<HelloFloorState>(
            title: "Hello floor",
            size: Vec2(480.0, 320.0),
            state: HelloFloorState(step: step),
            view: helloFloorView
        )
    }

    public static func makeApp(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<HelloFloorState> {
        let step = parseHelloFloorStep(environment["HELLO_FLOOR_STEP"])
        var app = App<HelloFloorState>(
            title: "Hello floor",
            size: Vec2(480.0, 320.0),
            state: HelloFloorState(step: step),
            view: helloFloorView
        )
        if let rawPolicy = environment["HELLO_FLOOR_MEMORY_POLICY"],
           let policy = parseHelloFloorMemoryPolicy(rawPolicy) {
            app = app.gpuMemoryPolicy(policy)
        }
        if let rawWarm = environment["HELLO_FLOOR_WARM"],
           let warm = parseHelloFloorWarm(rawWarm) {
            app = app.prewarmEffects(warm)
        }
        return app
    }

    public static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--bare" {
            #if os(Windows)
            let api = args.count > 1 ? args[1] : "win32"
            let step = args.count > 2 ? args[2] : "frame"
            exit(rune_hello_floor_bare(api, step))
            #else
            FileHandle.standardError.write(Data((HelloFloorBare.runBareMessage() + "\n").utf8))
            return
            #endif
        }
        try makeApp().run()
    }
}
