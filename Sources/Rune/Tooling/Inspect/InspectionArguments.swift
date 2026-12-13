import Foundation

extension ToolingArgs {
    mutating func applyInspectionEnvironment(_ environment: [String: String], devTooling: Bool) {
        guard devTooling else { return }
        if inspectSocket == nil, let value = environment["RUNE_INSPECT_SOCKET"], !value.isEmpty {
            inspectSocket = value
        }
        if inspectSocket != nil, !inspectBackground, let value = environment["RUNE_INSPECT_BACKGROUND"] {
            inspectBackground = ["1", "true", "yes", "on"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    func validateInspectionArguments() throws {
        guard let socket = inspectSocket else {
            if inspectBackground { throw ToolingError.invalidArgument("--inspect-background requires --inspect-socket") }
            return
        }
        guard toolingDevEnabled() else { throw ToolingError.invalidArgument("--inspect-socket requires Rune developer tooling") }
        guard !socket.isEmpty, !socket.utf8.contains(0) else {
            throw ToolingError.invalidArgument("--inspect-socket needs a non-empty socket path")
        }
        if realtime && isNative {
            throw ToolingError.invalidArgument("--inspect-socket cannot combine --realtime with --native")
        }
        if durationAuto {
            throw ToolingError.invalidArgument("--inspect-socket with --duration requires a numeric duration in seconds")
        }
        if let durationOverride, !durationOverride.isFinite || durationOverride <= 0 {
            throw ToolingError.invalidArgument("--duration with --inspect-socket must be finite and above zero")
        }
        if desktopPath != nil {
            throw ToolingError.invalidArgument("--inspect-socket cannot combine with --desktop backdrop capture")
        }
        let scripted = scriptArg != nil || tracePath != nil || frameCount != nil || framesDir != nil || outDir != nil
        if snapPath != nil || treePath != nil || htmlPath != nil || (!isNative && scripted) || videoPath != nil ||
            stripPath != nil || listScenes || listStories || listWindows || untilIdle != nil || clipOut != nil ||
            shutter != nil || firstPixels || snapOnPatch != nil || hotControl != nil {
            throw ToolingError.invalidArgument("--inspect-socket cannot combine with one-shot capture, script, export, or listing flags")
        }
    }
}

extension WindowOptions {
    public func inspectDenyInput(_ deny: Bool = true) -> Self {
        var copy = self
        copy.inspectDenyInput = deny
        return copy
    }

    public func isInspectInputDenied() -> Bool { inspectDenyInput }
}

extension AppSpec {
    /// Opt a mobile developer build into local inspection. Pass a literal
    /// loopback address such as `127.0.0.1:9421` or an Android abstract
    /// socket name such as `localabstract:rune-demo`. This setting takes
    /// precedence over the launch Intent and `RUNE_INSPECT_SOCKET`.
    public func inspectSocket(_ endpoint: String) -> Self {
        var copy = self
        copy.inspectSocketEndpoint = endpoint
        return copy
    }

    /// Keep the inspection tree visible while rejecting synthetic input and actions.
    /// A window created from this spec inherits the policy.
    public func inspectDenyInput(_ deny: Bool = true) -> Self {
        var copy = self
        copy.inspectInputDenied = deny
        return copy
    }
}

extension App {
    /// Enable the local inspector on a developer build of a mobile app.
    /// Use a literal loopback TCP endpoint or, on Android, localabstract:name.
    /// Leaving this unset permits an opt-in environment or debug Intent.
    public func inspectSocket(_ endpoint: String) -> Self {
        var copy = self
        copy.inspectSocketEndpoint = endpoint
        return copy
    }

    /// Keep inspection readable while rejecting synthetic actions and input.
    public func inspectDenyInput(_ deny: Bool = true) -> Self {
        var copy = self
        copy.windowOptionsValue.inspectDenyInput = deny
        return copy
    }
}

extension AppWindowSpec {
    public func inspectDenyInput(_ deny: Bool = true) -> Self {
        var copy = self
        copy.options.inspectDenyInput = deny
        copy.appSpec.inspectInputDenied = deny
        #if os(macOS) || os(Windows) || os(Linux)
        copy.desktopBuilder?.windowOptionsValue.inspectDenyInput = deny
        #endif
        return copy
    }
}
