import Foundation

// MARK: - Shared headless detection for desktop services (login_item / message_dialog / spotlight)

/// Process-wide headless detection shared by the desktop service shims ported in upstream
/// r6xx (`login_item::headless`, `message_dialog::headless`, `spotlight::headless`).
///
/// Mirrors upstream's `cfg!(test) || credentials::headless_runtime_noted() || <MEMORY_ENV>=memory
/// || tooling::headless_run().is_some() || crate::is_headless()` chain: headless entry points
/// (`--snap`, `--script`, `--tree`, `--html`, `App.headlessRuntime`), XCTest/SwiftPM test runs,
/// and an opt-in per-service env var never touch the host OS.
internal enum DesktopServicesHeadless {
    /// Whether the process is running headless for a service whose memory override is `memoryEnv`.
    static func isHeadless(
        memoryEnv: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if CredentialsHeadlessFlag.shared.isHeadlessRuntimeNoted { return true }
        if let memoryEnv, environment[memoryEnv] == "memory" { return true }
        if isRunningUnderTests(environment: environment) { return true }
        if HeadlessRun.current != nil { return true }
        if ToolingProcessArgs.isHeadless() { return true }
        return false
    }

    /// `cfg!(test)` equivalent: XCTest / swift-testing / SwiftPM test runner detection.
    static func isRunningUnderTests(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["SWIFTPM_TEST_RUN"] != nil {
            return true
        }
        #if canImport(ObjectiveC)
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        #endif
        let exe = CommandLine.arguments.first ?? ""
        if exe.hasSuffix(".xctest") || exe.contains(".xctest/") || exe.hasSuffix("PackageTests") {
            return true
        }
        return false
    }
}

/// Process-wide default app id used by desktop services when options leave it unset
/// (upstream `rune::set_app_id` / `tooling::app_id()`).
///
/// Set once early (for example from `App.appId(_:)` in `onReady`) so login items, Spotlight
/// domains, and similar per-app registrations share one identifier.
public enum RuneAppIdentity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: String?

    /// The registered default app id, if any.
    public static var appId: String? {
        lock.withLock { value }
    }

    /// Registers the default app id used when service options do not override it.
    public static func setAppId(_ id: String?) {
        lock.withLock { value = id }
    }
}
