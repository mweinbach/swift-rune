import Foundation
import RunePreview

struct PreviewCommand {
    static let help = """
    Build or verify an offline story preview bundle.

    Usage
      rune preview --story <name> [options]
      rune preview --verify <bundle-dir> [--json]

    Source
      --head <dir>                  Existing preview bundle or HTML exports
      --baseline <dir>              Optional baseline to compare
      --app-bin <exe>               Invoke a built app with --scene and --html
      --manifest-path <file>        Package.swift or Cargo.toml for live capture
      -p, --package <name>          Package to capture
      --bin <name>                  Executable product name
      -F, --features <a,b>          Traits for Swift or features for Cargo

    Scenario
      --story <name>                Required unless --verify is supplied
      --title <text>                Title, defaults to the story name
      --scene <name>                Named scene, defaults to the story name
      --variant <label>             Declared variant of pre-captured HTML
      --width <px>                  Repeat or use a comma-separated list of up to 16 widths
      --height <px>                 Viewport height, default 720
      --scale <s>                   Device pixel scale in (0, 16], default 2
      --theme <dark|light>          Color theme, default dark
      --font-pack <id>              Font pack identifier, default builtin-inter
      --fixture <id>                Fixture identifier, defaults to the story slug
      --seed <u64>                  Declared fixture seed, default 0
      --clock <timestamp>           Virtual clock label
      --script <file.json>          Action script to summarize
      --base-rev / --head-rev       Commit identifiers
      --base-ref / --head-ref       Git ref labels
      --no-git                      Skip automatic HEAD lookup
      --handoff-displacement <px>   Measured visual handoff displacement

    Delivery
      --interactive <dir>           Story WASM assets for optional activation
      --requires-jspi[=<bool>]      Declare a JSPI requirement
      --webgl2                      Declare a WebGL2 fallback
      --no-webgpu                   WebGPU is optional
      --out <dir>                   Defaults to target/rune-preview/<story-slug>
      --verify <dir>                Check the manifest and all asset digests
      --force                       Allow writing in a non-empty non-bundle directory
      --json                        Write the result as JSON
    """

    var story = ""
    var title = ""
    var fixtureID = ""
    var fontPackID = ""
    var virtualClock = ""
    var scene: String?
    var variant: String?
    var head: String?
    var baseline: String?
    var script: String?
    var interactive: String?
    var widths: [UInt32] = []
    var height: UInt32 = 720
    var scale: Float = 2
    var seed: UInt64 = 0
    var theme: PreviewTheme = .dark
    var handoff: Double?
    var requiresJSPI = false
    var requiresWebGPU = true
    var supportsWebGL2 = false
    var git = GitMetadata()
    var automaticGit = true
    var manifestPath: String?
    var package: String?
    var bin: String?
    var appBin: String?
    var features: [String] = []
    var output = ""
    var verify: String?
    var force = false
    var json = false

    init(_ raw: [String]) throws {
        var args = Arguments(raw)
        var sawStory = false, sawOutput = false
        func positive(_ name: String, _ value: String) throws -> UInt32 {
            guard let number = UInt32(value), number > 0 else {
                throw CLIError.usage("invalid \(name) '\(value)', expected a positive integer")
            }
            return number
        }
        while let (name, inline) = args.next() {
            switch name {
            case "-h", "--help": throw CLIHelpRequested()
            case "--requires-jspi": requiresJSPI = try args.bool(name, inline)
            case "--no-webgpu": requiresWebGPU = false
            case "--webgl2": supportsWebGL2 = true
            case "--no-git": automaticGit = false
            case "--force": force = true
            case "--json": json = true
            case "--story": sawStory = true; story = try args.value(name, inline)
            case "--title": title = try args.value(name, inline)
            case "--variant": variant = try args.value(name, inline)
            case "--scene": scene = try args.value(name, inline)
            case "--head": head = try args.value(name, inline)
            case "--baseline": baseline = try args.value(name, inline)
            case "--script": script = try args.value(name, inline)
            case "--interactive": interactive = try args.value(name, inline)
            case "--width":
                let items = Arguments.list(try args.value(name, inline))
                guard !items.isEmpty else { throw CLIError.usage("--width requires at least one positive integer") }
                widths += try items.map { try positive(name, $0) }
            case "--height": height = try positive(name, args.value(name, inline))
            case "--scale":
                let text = try args.value(name, inline)
                guard let value = Float(text), value.isFinite, value > 0, value <= 16 else {
                    throw CLIError.usage("invalid --scale '\(text)', expected a finite number in (0, 16]")
                }
                scale = value
            case "--theme":
                let text = try args.value(name, inline)
                guard let value = PreviewTheme(rawValue: text) else {
                    throw CLIError.usage("invalid --theme '\(text)', expected 'dark' or 'light'")
                }
                theme = value
            case "--font-pack": fontPackID = try args.value(name, inline)
            case "--fixture": fixtureID = try args.value(name, inline)
            case "--clock": virtualClock = try args.value(name, inline)
            case "--seed":
                let text = try args.value(name, inline)
                guard let value = UInt64(text) else { throw CLIError.usage("invalid --seed '\(text)', expected an unsigned integer") }
                seed = value
            case "--handoff-displacement":
                let text = try args.value(name, inline)
                guard let value = Double(text), value.isFinite, value >= 0 else {
                    throw CLIError.usage("invalid --handoff-displacement '\(text)', expected a finite number >= 0")
                }
                handoff = value
            case "--base-rev": git.baselineRev = try args.value(name, inline)
            case "--head-rev": git.headRev = try args.value(name, inline)
            case "--base-ref": git.baselineRef = try args.value(name, inline)
            case "--head-ref": git.headRef = try args.value(name, inline)
            case "--app-bin": appBin = try args.value(name, inline)
            case "--manifest-path": manifestPath = try args.value(name, inline)
            case "-p", "--package": package = try args.value(name, inline)
            case "--bin": bin = try args.value(name, inline)
            case "-F", "--features": features += Arguments.list(try args.value(name, inline))
            case "--out": sawOutput = true; output = try args.value(name, inline)
            case "--verify": verify = try args.value(name, inline)
            default: throw CLIError.usage("unknown argument for `rune preview`: \(name)")
            }
        }

        if verify != nil {
            guard !sawStory, head == nil, baseline == nil, interactive == nil, !sawOutput,
                  appBin == nil, manifestPath == nil else {
                throw CLIError.usage("--verify cannot be combined with preview bundle build flags")
            }
            return
        }

        func trimmed(_ value: String, fallback: String) -> String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? fallback : trimmed
        }
        story = trimmed(story, fallback: "")
        guard sawStory else { throw CLIError.usage("`rune preview` requires --story <name> (or --verify <bundle-dir>)") }
        guard !story.isEmpty else { throw CLIError.usage("--story must not be empty") }
        let slug = sanitizeSlug(story)
        title = trimmed(title, fallback: story)
        fixtureID = trimmed(fixtureID, fallback: slug)
        fontPackID = trimmed(fontPackID, fallback: "builtin-inter")
        virtualClock = trimmed(virtualClock, fallback: "1970-01-01T00:00:00Z")
        if !sawOutput { output = "target/rune-preview/\(slug)" }
        widths = Set(widths).sorted()
        guard widths.count <= PreviewLimits.maxViewports else {
            throw CLIError.usage("too many --width values (\(widths.count)), maximum is \(PreviewLimits.maxViewports)")
        }
        if head == nil && variant != nil && (appBin != nil || manifestPath != nil) {
            throw CLIError.usage("Live --html capture exports named scenes. Pass --head <dir> to compare a playground variant.")
        }
    }

    /// The driver reports progress only after each stage has succeeded. This
    /// also makes the optional loading order and terminal states testable.
    enum Stage: Equatable {
        case validating, head, baseline, actions, interactive, building, writing, complete, failed
    }

    func next(after stage: Stage) -> Stage? {
        switch stage {
        case .validating: return .head
        case .head where baseline != nil: return .baseline
        case .head, .baseline, .actions:
            if stage != .actions && script != nil { return .actions }
            return interactive == nil ? .building : .interactive
        case .interactive: return .building
        case .building: return .writing
        case .writing: return .complete
        case .failed, .complete: return nil
        }
    }

    func run(progress: (Stage) -> Void = { _ in }) throws -> String {
        if let verify {
            let dir = URL(fileURLWithPath: verify, isDirectory: true)
            let manifest = try loadManifest(from: dir)
            try verifyBundleAssets(in: dir, manifest: manifest)
            return try summary(manifest, directory: verify, verified: true)
        }
        var stage = Stage.validating
        var budget = ByteBudget(limit: PreviewLimits.maxTotalBundleBytes)
        var current = PreviewSide()
        var previous = PreviewSide()
        var actions: [ActionStep] = []
        var assets: InteractiveInput?
        var bundle: RenderedBundle?
        progress(stage)
        do {
            while let step = next(after: stage) {
                stage = step
                progress(step)
                switch step {
                case .head:
                    current = try acquireHead(budget: &budget)
                case .baseline:
                    if let baseline {
                        previous = try PreviewSide.load(baseline, widths: current.frames.keys.sorted(),
                                                        height: height, label: "baseline", budget: &budget)
                    }
                case .actions:
                    if let script {
                        let raw = try readStringBounded(URL(fileURLWithPath: script), limit: UInt64(PreviewLimits.maxManifestBytes))
                        actions = try parseActionScriptJSON(raw)
                    }
                case .interactive:
                    if let interactive { assets = try loadInteractive(interactive, budget: &budget) }
                case .building:
                    bundle = try assemble(current, baseline: previous, actions: actions, interactive: assets)
                case .writing:
                    guard let bundle else { throw CLIError("missing rendered bundle") }
                    try write(bundle)
                case .complete:
                    guard let bundle else { throw CLIError("missing rendered bundle") }
                    return try summary(bundle.manifest, directory: output, verified: false)
                case .failed, .validating: throw CLIError("invalid preview stage")
                }
            }
            throw CLIError("preview ended before writing the bundle")
        } catch {
            progress(.failed)
            throw error
        }
    }
}
