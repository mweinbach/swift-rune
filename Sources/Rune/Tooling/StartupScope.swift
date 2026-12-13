import Foundation

/// Per-invocation state of the fallible startup APIs. A nested launch must
/// restore the caller's display list, arguments, audio mode, and report even
/// when the script, scene, or output fails. The native run loop is synchronous.
internal final class StartupScope {
    private static let key = "rune.tooling.startup"
    static var current: StartupScope? { RuneExecutionContext.locals[key] as? StartupScope }

    let extra: [String]
    let headless: Bool
    var displays: [DisplayInfo] = []
    var report: HeadlessRun?
    var script: (source: String, steps: [ScriptStep])?
    var scriptDesktop: VirtualDesktop?
    var windowScript: (source: String, steps: [ScriptStep])?
    typealias Backdrop = (pixelWidth: Int, pixelHeight: Int, rgba: [UInt8], desktop: VirtualDesktop)
    var backdrop: (source: String, scale: Float, size: Vec2?, script: TextUTF8Key?, image: Backdrop)?

    init(_ args: ToolingArgs, forceHeadless: Bool = false) {
        extra = args.extraArgs
        headless = forceHeadless || args.isHeadlessRequested
    }

    /// Prepare the same launch context as the fallible APIs, including for
    /// single-window specs. Legacy Swift callers can still read the process
    /// report after the outermost run. A nested run leaves its caller intact.
    static func runHeadlessProcess(
        _ args: ToolingArgs, _ body: (StartupScope) throws -> Void
    ) throws {
        let scope = StartupScope(args, forceHeadless: true)
        let report = try scope.run {
            try scope.prepare(args)
            try body(scope)
        }
        if current == nil, let report { HeadlessRun.publish(report) }
    }

    @discardableResult
    func run(_ body: () throws -> Void) rethrows -> HeadlessRun? {
        let locals = RuneExecutionContext.locals
        let outer = locals[Self.key]
        locals[Self.key] = self
        let previousAudio = headless ? swapHeadlessAudioForThread(true) : nil
        defer {
            if headless { setHeadlessAudioForThread(previousAudio) }
            locals[Self.key] = outer
        }
        if headless {
            try CredentialsHeadlessFlag.shared.withHeadlessScope(body)
        } else {
            try body()
        }
        return report
    }

    /// Read inputs before invoking a window factory. Reuse exactly the same
    /// script for replay even if an editor updates it during startup.
    func prepare(_ args: ToolingArgs) throws {
        if headless { discardPrewarm() }
        if let path = args.windowScriptPath {
            do { windowScript = (path, try HeadlessRunner.readWindowScript(from: path)) }
            catch { throw ToolingError.invalidArgument("\(path) \(error.localizedDescription)") }
        }
        guard headless else { return }
        var data: Data?
        if let source = args.scriptArg {
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let inline = trimmed.hasPrefix("[") || trimmed.hasPrefix("{")
            do {
                let raw = try HeadlessWindows.scriptData(source)
                data = raw
                script = (source, try HeadlessRunner.parseScript(jsonData: raw))
            } catch {
                let label = inline ? "--script" : source
                throw ToolingError.invalidArgument("\(label) \(error.localizedDescription)")
            }
        }
        if let path = args.desktopPath {
            do {
                let image = try DesktopComposite.loadBackdrop(imagePath: path, args: args, scriptData: data)
                backdrop = (path, args.pixelScale, args.viewportOverride, args.scriptArg.map(TextUTF8Key.init), image)
                scriptDesktop = image.desktop
                displays = image.desktop.displayInfos()
            } catch {
                throw ToolingError.invalidArgument("\(path) \(error.localizedDescription)")
            }
        } else {
            let desktop = try VirtualDesktop.fromScript(jsonData: data, scale: Double(args.pixelScale))
            scriptDesktop = desktop
            displays = desktop.displayInfos()
        }
    }
}

extension RuneStartup {
    /// Help is an early successful return. It must not construct a runtime or
    /// invoke the application's state or window factories.
    static func arguments(_ supplied: [String]?) throws -> ToolingArgs? {
        let argv = supplied ?? Array(CommandLine.arguments.dropFirst())
        if supplied == nil, !processToolingEnabled() {
            var result = ToolingArgs()
            result.extraArgs = argv
            return result
        }
        #if os(WASI) && !RUNE_TOOLING
        return try ToolingArgs.parseChecked(argv)
        #else
        let extra = ToolingArgs.parse(argv).extraArgs
        if toolingDevEnabled() && (extra.contains("--help") || extra.contains("-h")) {
            RuneStandardIO.error(ToolingArgs.helpText())
            return nil
        }
        var args = try ToolingArgs.parseChecked(argv)
        args.returnsFinalImage = false
        #if !os(WASI)
        if args.hotEnabled { HotPatchHub.shared.enable() }
        if try HotPatchHub.parkIfRequested(args, environment: ProcessInfo.processInfo.environment,
                                         executable: Bundle.main.executableURL?.path) {
            return nil
        }
        #endif
        #if !os(WASI) && (DEBUG || RUNE_TOOLING)
        if supplied == nil {
            args.applyInspectionEnvironment(ProcessInfo.processInfo.environment, devTooling: true)
            try args.validate()
        }
        #endif
        return args
        #endif
    }

    static func validateScene(_ args: ToolingArgs, names: [String]) throws {
        guard let scene = args.sceneName, !args.listScenes, !args.listStories else { return }
        guard names.contains(where: { TextUTF8Key.equalBytes($0, scene) }) else {
            let available = names.isEmpty ? "No scenes are registered." : "Available scenes include " + names.joined(separator: ", ")
            throw ToolingError.invalidArgument("no scene \(String(reflecting: scene)). \(available)")
        }
    }

    static func validateApp<State>(_ app: App<State>, args: ToolingArgs) throws {
        if args.windowName == nil || args.windowName == "main" {
            let names = app.sceneRegistry.names
            try validateScene(args, names: names)
        }
        if !args.listStories, args.hasPlayground, let story = args.playgroundName,
           let host = app.playgroundHost, host.storyIndex(matching: story) == nil {
            throw ToolingError.invalidArgument("no story \(String(reflecting: story))")
        }
    }
}


/// A run whose check summary has already been printed. Throwing APIs return
/// the message to the caller, while the process entry point exits silently.
public struct ToolingCheckFailed: Error, LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A type-erased factory may supply a separate argument list for each
/// window. Check all of them before constructing the first runtime.
private protocol WindowStartupValidation {
    func validateStartup(inheriting args: ToolingArgs) throws -> Bool
    func validateQueuedHeadlessArguments() throws
}

extension AnyWindowSpec {
    /// A scripted open may arrive well after startup validation. Reject bad
    /// per-window options before calling that window's initializer.
    func validateQueuedHeadlessArguments() throws {
        try (nativeHostEntry as? WindowStartupValidation)?.validateQueuedHeadlessArguments()
    }
}

extension AppWindowSpec {
    func tryResolveArgs(inherited: () -> ToolingArgs) throws -> ToolingArgs {
        if let args { return try ToolingArgs.parseChecked(args) }
        return inherited()
    }
}

extension TypedHostedWindowEntry: WindowStartupValidation {
    fileprivate func validateQueuedHeadlessArguments() throws {
        guard spec.args != nil else { return }
        let own = try spec.tryResolveArgs { ToolingArgs() }
        let app = spec.appSpec
        try RuneStartup.validateScene(own, names: app.sceneRegistry.names)
    }

    fileprivate func validateStartup(inheriting args: ToolingArgs) throws -> Bool {
        let own: ToolingArgs
        if let explicit = spec.args {
            guard let parsed = try RuneStartup.arguments(explicit) else { return false }
            own = parsed
        } else {
            own = args
        }
        let app = spec.appSpec
        try RuneStartup.validateScene(own, names: app.sceneRegistry.names)
        return true
    }
}

extension RuneStartup {
    static func validateWindows(_ windows: [AnyWindowSpec], args: ToolingArgs) throws -> Bool {
        let selected = args.windowName.flatMap { key in
            windows.firstIndex { TextUTF8Key.equalBytes($0.key, key) }
        } ?? 0
        // A shared view has no initializer or scenes of its own. Its
        // primary produces the selected scene's model before peers open.
        let sceneIndex = windows.indices.contains(selected) && windows[selected].isShared ? 0 : selected
        for (index, window) in windows.enumerated() {
            guard let entry = window.nativeHostEntry as? WindowStartupValidation else { continue }
            let inherited = inheritedHeadlessArgs(args, selected: index == selected, applyScene: index == sceneIndex)
            guard try entry.validateStartup(inheriting: inherited) else { return false }
        }
        return true
    }

    @MainActor
    static func startupDisplays(_ scope: StartupScope) throws -> [DisplayInfo] {
        if scope.headless { return scope.displays }
        #if os(macOS) || os(Linux) || os(Windows)
        return try DesktopDisplays.connected()
        #else
        return displays()
        #endif
    }

    @MainActor
    static func runWindowsReport(_ options: RunOptions, arguments: [String]?, cpuFirst: CpuFirst = .auto,
                                 factory: (ToolingArgs, StartupScope) throws -> [AnyWindowSpec]) throws -> HeadlessRun? {
        guard let parsed = try self.arguments(arguments ?? options.arguments) else { return nil }
        let scope = StartupScope(parsed)
        return try scope.run {
            try scope.prepare(parsed)
            if scope.headless {
                try RuneMultiWindow.$openedScope.withValue(RuneMultiWindow.OpenedScope()) {
                    let windows = try factory(parsed, scope)
                    try RuneMultiWindow.runConfigured(windows, options: options, parsed: parsed)
                }
            } else {
                try RuneMultiWindow.runNativeFactory(options: options, parsed: parsed, cpuFirst: cpuFirst) {
                    (try factory(parsed, scope), nil)
                }
            }
        }
    }
}

/// The same fallible startup as tryRunWindowsWithArgs, returning this run's
/// headless report without replacing an existing caller's published report.
@MainActor
public func tryRunWindowsWithArgsReport(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) throws -> HeadlessRun? {
    try RuneStartup.runWindowsReport(options, arguments: arguments) { args, _ in factory(args) }
}

@MainActor
@_disfavoredOverload
public func tryRunWindowsWithArgsReport(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws -> HeadlessRun? {
    try RuneStartup.runWindowsReport(options, arguments: arguments) { _, scope in
        try factory(RuneStartup.startupDisplays(scope))
    }
}

@MainActor
@_disfavoredOverload
public func tryRunWindowsWithArgs(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    _ = try tryRunWindowsWithArgsReport(options: options, arguments: arguments, factory)
}

@MainActor
public func tryRunWindowsWithReport(
    options: RunOptions = RunOptions(),
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws -> HeadlessRun? {
    try RuneStartup.runWindowsReport(options, arguments: nil) { _, scope in
        try factory(RuneStartup.startupDisplays(scope))
    }
}

@MainActor
public func tryRunWindowsWith(
    options: RunOptions = RunOptions(),
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    _ = try tryRunWindowsWithReport(options: options, factory)
}
