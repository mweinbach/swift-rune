// crates/rune/src/tooling.rs
/// Builds a fresh model from a specification and an optional named scene.
/// Host requests made through the scene transaction are intentionally local
/// to this call. To run those requests, launch the application with --scene.
public func initialState<State>(_ spec: AppSpec<State>, scene: String? = nil) throws -> State {
    var state = spec.makeState()
    guard let scene else { return state }
    guard let apply = spec.sceneRegistry[scene] else {
        let names = spec.sceneRegistry.names
        let available = names.isEmpty ? "No scenes are registered." : "Available scenes include " + names.joined(separator: ", ")
        throw ToolingError.invalidArgument("no scene \(String(reflecting: scene)). \(available)")
    }
    var tx = Tx()
    apply(&state, &tx)
    return state
}

extension App {
    /// Start a builder from an existing specification without creating its
    /// state or dropping scene presets, capture sinks or file-drop hooks.
    public init(_ spec: AppSpec<State>) {
        self = AppWindowSpec(key: "main", app: spec).windowApp()
        windowOptionsValue.minSize = spec.minSize
        windowOptionsValue.colorScheme = spec.colorScheme
        sharedHandle.shared.shortcuts.named(title)
    }
}

/// Supply application arguments directly before launching Rune or embedding
/// a LayerHost. This stores the first array verbatim, including --help.
public func setExtraArgs(_ args: [String]) { ToolingProcessArgs.setExtraArgs(args) }

/// Remaining application arguments after Rune consumed its launch flags.
public func extraArgs() -> [String] { ToolingProcessArgs.extraArgs() }

/// An explicit launch scope takes precedence over the process arguments.
public func isHeadless() -> Bool { ToolingProcessArgs.isHeadless() }

/// The same flag descriptions used by the argument parser and help text.
public func flags() -> [ToolingFlagSpec] { ToolingArgs.flags() }

/// Explicitly run an application offscreen, including when no CLI flags
/// request an output file. Use HeadlessRunner.run to retain returned pixels.
@MainActor
public func headless<State>(_ app: App<State>, args: ToolingArgs = ToolingArgs()) throws {
    try args.validate()
    try RuneStartup.validateApp(app, args: args)
    if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(args.extraArgs) }
    try StartupScope.runHeadlessProcess(args) { _ in
        _ = try HeadlessRunner.run(app, args: args)
    }
}

/// Launch a single specification using the same native or scripted
/// startup as `RuneApp.run`.
@MainActor
public func run<State>(_ spec: AppSpec<State>, arguments: [String]? = nil) throws {
    try RuneApp.run(spec, arguments: arguments)
}

/// Launch a specification with a compositor attached for the run.
@MainActor
public func runWith<State, C: Compositor>(
    _ spec: AppSpec<State>, compositor: C, arguments: [String]? = nil
) throws where C.State == State {
    try App(spec).compositor(compositor).run(arguments: arguments)
}

/// Launch a display-aware factory with explicit process options.
@MainActor
public func runWindowsWith(
    options: RunOptions, _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    try runWindowsWithCpuFirst(options: options, cpuFirst: .auto, factory)
}

/// Supply an early macOS prewarm hint before the factory runs. For a CPU-only
/// app, specify `.only` here and on each window. RUNE_CPU_FIRST takes priority.
/// On other platforms the hint has no effect on window creation.
@MainActor
public func runWindowsWithCpuFirst(
    options: RunOptions = RunOptions(), cpuFirst: CpuFirst,
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    try runWindowFactoryProcess(options: options, arguments: nil, cpuFirst: cpuFirst, factory)
}

/// Run with a macOS prewarm hint while keeping extra arguments and any
/// headless report scoped to this invocation.
@MainActor
public func tryRunWindowsWithCpuFirst(
    options: RunOptions = RunOptions(), cpuFirst: CpuFirst,
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    _ = try RuneStartup.runWindowsReport(options, arguments: nil, cpuFirst: cpuFirst) { _, scope in
        try factory(RuneStartup.startupDisplays(scope))
    }
}
