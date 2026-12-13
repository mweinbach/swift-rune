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
        if Credentials.isHeadlessRuntimeNoted { return true }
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

/// Own the winning identifier so a temporary substring may go out of scope.
/// Conversion runs once, even if multiple threads race to register a default.
internal final class AppIdSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    var id: String? { lock.withLock { value } }

    func register(_ id: @autoclosure () -> String) {
        lock.withLock {
            if value == nil { value = id() }
        }
    }

    func replace(with id: String?) {
        lock.withLock { value = id }
    }
}

/// Register a process-wide desktop application identifier before starting Rune.
/// The first registration wins. Each window may override it using `App.appId(_:)`
/// or `AppWindowSpec.appId(_:)`.
public func setAppId(_ id: some StringProtocol) {
    RuneAppIdentity.process.register(String(id))
}

/// Default application identity for desktop windows and system services.
public enum RuneAppIdentity {
    fileprivate static let process = AppIdSlot()

    /// The registered default app id, if any.
    public static var appId: String? {
        process.id
    }

    /// Explicitly replace or clear the host's default. Existing Swift hosts can
    /// continue to reconfigure this value. Use the free `setAppId(_:)` function
    /// for one-time registration during startup.
    public static func setAppId(_ id: String?) {
        process.replace(with: id)
    }
}
