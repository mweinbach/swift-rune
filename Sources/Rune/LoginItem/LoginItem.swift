import Foundation

// MARK: - Launch at login (`crates/rune/src/login_item.rs`, upstream 0a3441c31 + fbbee6d7b)

/// Whether the app is currently registered to launch at login (`login_item::LoginItemStatus`).
public enum LoginItemStatus: Sendable, Equatable, Hashable {
    /// Registered and allowed to launch at login.
    case enabled
    /// Not registered to launch at login.
    case disabled
    /// Registered (or previously disabled by the person in system settings) and waiting for
    /// approval in macOS System Settings → Login Items or Windows Task Manager / Startup Apps.
    case requiresApproval
    /// The platform could not locate the app's bundle or service registration (for example an
    /// unbundled macOS binary).
    case notFound
    /// This platform or environment does not support login-item queries or registration.
    case unsupported

    /// Whether the app is actively enabled to launch at login.
    public var isEnabled: Bool { self == .enabled }

    /// Whether this platform/environment supports login-item status reporting.
    public var isSupported: Bool { self != .unsupported }
}

/// Why registering or unregistering the login item failed (`login_item::LoginItemError`).
public enum LoginItemError: Error, Sendable, Equatable, Hashable, CustomStringConvertible {
    /// The app id, display name, or a launch argument is empty or contains disallowed characters.
    case invalid(String)
    /// This platform or environment does not support login-item registration.
    case unsupported(String)
    /// The person or a system policy denied the request.
    case denied(String)
    /// The OS call or filesystem operation failed.
    case failed(String)

    public var description: String {
        switch self {
        case .invalid(let why): return "invalid login item options: \(why)"
        case .unsupported(let why): return "login item unsupported: \(why)"
        case .denied(let why): return "login item denied: \(why)"
        case .failed(let why): return "login item failed: \(why)"
        }
    }
}

/// Optional identity and launch arguments for a login item (`login_item::LoginItemOptions`).
///
/// Leaving fields unset derives the app id from `RuneAppIdentity.appId` (falling back to the
/// running executable's file stem on desktop targets) and the display name from the app id.
public struct LoginItemOptions: Sendable, Equatable, Hashable {
    /// The explicit app id override, if set.
    public private(set) var appIdOverride: String?
    /// The explicit display name override, if set.
    public private(set) var displayNameOverride: String?
    /// A bundled LaunchAgent filename. Without a name, macOS uses the main app.
    public private(set) var macosAgentPlistName: String?
    /// Extra command-line arguments configured for login launch.
    public private(set) var launchArgs: [String] = []

    /// Empty options using Rune's default app id and no extra launch arguments.
    public init() {}

    /// Override the identifier used for the Windows Run value name and Linux `<app-id>.desktop`
    /// file name (a reverse-DNS id such as `com.example.notes` is conventional).
    public func appId(_ id: String) -> LoginItemOptions {
        var copy = self; copy.appIdOverride = id; return copy
    }

    /// Override the human-readable name written to the Linux XDG autostart `Name=` entry.
    public func displayName(_ name: String) -> LoginItemOptions {
        var copy = self; copy.displayNameOverride = name; return copy
    }

    /// Select a LaunchAgent from the app's Contents/Library/LaunchAgents directory.
    /// The name must end in .plist and contain no path components.
    public func macosAgentPlist(_ plistName: String) -> Self {
        var copy = self
        copy.macosAgentPlistName = plistName
        return copy
    }

    /// Append one command-line argument passed when the app launches at login (such as
    /// `"--hidden"`). Applied on Windows and Linux; ignored by macOS `SMAppService.mainAppService`.
    public func arg(_ arg: String) -> LoginItemOptions {
        var copy = self; copy.launchArgs.append(arg); return copy
    }

    /// Append multiple command-line arguments passed when the app launches at login.
    public func args<S: Sequence>(_ args: S) -> LoginItemOptions where S.Element == String {
        var copy = self; copy.launchArgs.append(contentsOf: args); return copy
    }
}

/// Launch-at-login registration for desktop apps (`rune::login_item`).
///
/// Each desktop platform uses its native mechanism:
///
/// - **macOS 13+**: `SMAppService.mainAppService` (`ServiceManagement.framework`) for the running
///   `.app` bundle or `SMAppService.agent(plistName:)` for an explicit LaunchAgent.
///   When the person has disabled the app in System Settings → Login Items,
///   `status` and `enable` report `.requiresApproval`. Older macOS releases return `.unsupported`;
///   unbundled binaries report `.notFound` from `status` and `.unsupported` from `enable`/`disable`.
/// - **Windows**: the per-user `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` registry value
///   scoped to the app's id, quoting the running executable and extra arguments for
///   `CommandLineToArgvW`. Also inspects `Explorer\StartupApproved\Run` so an entry disabled in
///   Task Manager / Windows Settings reports `.requiresApproval`.
/// - **Linux**: an XDG autostart entry at `$XDG_CONFIG_HOME/autostart/<app-id>.desktop` (falling
///   back to `$HOME/.config/autostart`), written atomically with Desktop Entry `Exec=` escaping
///   (preferring `$APPIMAGE` over the running executable when set and non-empty). Inside a
///   Flatpak sandbox (`/.flatpak-info`) the Background portal handles registration.
///   It has no read-only query, so `status` returns `.unsupported` there.
/// - **Web, Android, iOS**: `.unsupported`.
///
/// Every call may touch the filesystem, registry, or an OS daemon and can block. Never call it on
/// the UI thread during frames or input.
///
/// Headless runs (`--snap`, `--script`, `--tree`, `--html`, `App.headlessRuntime`, tests, and
/// `RUNE_LOGIN_ITEM=memory`) never touch the host OS: they share an in-memory map for the process.
public enum LoginItem {
    /// Environment variable that, when set to `memory`, switches to the in-memory backend
    /// (`login_item::MEMORY_ENV`).
    public static let memoryEnv: String = "RUNE_LOGIN_ITEM"

    /// Opens System Settings → Login Items on macOS. Headless hosts skip the request.
    public static func openSettings() -> Result<Void, LoginItemError> {
        if headless() { return .success(()) }
        return LoginItemSystem.openSettings()
    }

    /// Queries whether the current app is registered to launch at login, using default options.
    public static func status() -> LoginItemStatus {
        status(LoginItemOptions())
    }

    /// Queries whether the current app is registered to launch at login with explicit `options`.
    public static func status(_ options: LoginItemOptions) -> LoginItemStatus {
        if case .failure = validateExplicit(options) {
            return .disabled
        }
        if headless() {
            return memory.get(memoryKey(options)) ?? .disabled
        }
        return LoginItemSystem.status(options)
    }

    /// Registers the current app to launch at login, using default options.
    @discardableResult
    public static func enable() -> Result<LoginItemStatus, LoginItemError> {
        enable(LoginItemOptions())
    }

    /// Registers the current app to launch at login with explicit `options`.
    @discardableResult
    public static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
        if case .failure(let err) = validateExplicit(options) { return .failure(err) }
        if headless() {
            memory.set(memoryKey(options), .enabled)
            return .success(.enabled)
        }
        return LoginItemSystem.enable(options)
    }

    /// Unregisters the current app from launching at login, using default options.
    ///
    /// Idempotent: succeeds with `.disabled` when the app is not registered.
    @discardableResult
    public static func disable() -> Result<LoginItemStatus, LoginItemError> {
        disable(LoginItemOptions())
    }

    /// Unregisters the current app from launching at login with explicit `options`.
    ///
    /// Idempotent: succeeds with `.disabled` when the app is not registered.
    @discardableResult
    public static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
        if case .failure(let err) = validateExplicit(options) { return .failure(err) }
        if headless() {
            memory.set(memoryKey(options), .disabled)
            return .success(.disabled)
        }
        return LoginItemSystem.disable(options)
    }

    /// Registers or unregisters the current app to launch at login, using default options.
    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Result<LoginItemStatus, LoginItemError> {
        setEnabled(enabled, LoginItemOptions())
    }

    /// Registers or unregisters the current app to launch at login with explicit `options`.
    @discardableResult
    public static func setEnabled(
        _ enabled: Bool,
        _ options: LoginItemOptions
    ) -> Result<LoginItemStatus, LoginItemError> {
        enabled ? enable(options) : disable(options)
    }

    // MARK: Validation (`validate_app_id` / `validate_display_name` / `validate_arg`)

    internal static func validateAppId(_ id: String) -> Result<String, LoginItemError> {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed != id {
            return .failure(.invalid("app id must be non-empty without leading or trailing whitespace"))
        }
        if id.hasPrefix(".") || id.contains("..") || id.contains("/") || id.contains("\\") {
            return .failure(.invalid("app id must not contain path separators or leading dots"))
        }
        if id.unicodeScalars.contains(where: isControl) {
            return .failure(.invalid("app id must not contain NUL or control characters"))
        }
        return .success(id)
    }

    internal static func validateDisplayName(_ name: String) -> Result<String, LoginItemError> {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.invalid("display name must not be empty"))
        }
        if name.unicodeScalars.contains(where: isControl) {
            return .failure(.invalid("display name must not contain NUL or control characters"))
        }
        return .success(name)
    }

    internal static func validateArg(_ arg: String) -> Result<String, LoginItemError> {
        if arg.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\r" || $0 == "\n" }) {
            return .failure(.invalid("launch arguments must not contain NUL or newlines"))
        }
        return .success(arg)
    }

    /// Rust `char::is_control` (Unicode general category `Cc`).
    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control
    }

    internal static func validateMacosAgentPlist(_ name: String) -> Result<String, LoginItemError> {
        let scalars = name.unicodeScalars
        guard scalars.first?.properties.isWhitespace == false, scalars.last?.properties.isWhitespace == false else {
            return .failure(.invalid("macOS agent plist name must be non-empty without leading or trailing whitespace"))
        }
        if scalars.first == "." || zip(scalars, scalars.dropFirst()).contains(where: { $0 == "." && $1 == "." })
            || scalars.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" }) {
            return .failure(.invalid("macOS agent plist name must be a file name without path separators or leading dots"))
        }
        if scalars.contains(where: isControl) {
            return .failure(.invalid("macOS agent plist name must not contain NUL or control characters"))
        }
        guard name.hasSuffix(".plist") else {
            return .failure(.invalid("macOS agent plist name must end with \".plist\" (for example \"com.example.job.plist\")"))
        }
        return .success(name)
    }

    internal static func validateExplicit(_ options: LoginItemOptions) -> Result<Void, LoginItemError> {
        if let id = options.appIdOverride, case .failure(let err) = validateAppId(id) {
            return .failure(err)
        }
        if let name = options.displayNameOverride, case .failure(let err) = validateDisplayName(name) {
            return .failure(err)
        }
        if let name = options.macosAgentPlistName, case .failure(let error) = validateMacosAgentPlist(name) {
            return .failure(error)
        }
        for arg in options.launchArgs {
            if case .failure(let err) = validateArg(arg) { return .failure(err) }
        }
        return .success(())
    }

    /// Resolves the app id: explicit override, then `RuneAppIdentity.appId`, then the running
    /// executable's file stem (`login_item::resolve_app_id`).
    internal static func resolveAppId(
        _ options: LoginItemOptions,
        defaultAppId: String? = RuneAppIdentity.appId,
        executablePath: String? = CommandLine.arguments.first
    ) -> Result<String, LoginItemError> {
        if let id = options.appIdOverride {
            return validateAppId(id)
        }
        if let id = defaultAppId {
            return validateAppId(id)
        }
        if let exe = executablePath, !exe.isEmpty {
            let stem = URL(fileURLWithPath: exe).deletingPathExtension().lastPathComponent
            if case .success(let valid) = validateAppId(stem) {
                return .success(valid)
            }
        }
        return .failure(.invalid("could not determine app id; call RuneAppIdentity.setAppId or LoginItemOptions.appId"))
    }

    /// Resolves the display name: explicit override, else `fallbackId`
    /// (`login_item::resolve_display_name`).
    internal static func resolveDisplayName(
        _ options: LoginItemOptions,
        fallbackId: String
    ) -> Result<String, LoginItemError> {
        if let name = options.displayNameOverride {
            return validateDisplayName(name)
        }
        return .success(fallbackId)
    }

    // MARK: In-memory headless backend

    internal final class MemoryStore: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [TextUTF8Key: LoginItemStatus] = [:]

        func get(_ key: String) -> LoginItemStatus? { lock.withLock { entries[TextUTF8Key(key)] } }
        func set(_ key: String, _ status: LoginItemStatus) { lock.withLock { entries[TextUTF8Key(key)] = status } }
        func clear() { lock.withLock { entries.removeAll() } }
    }

    internal static let memory = MemoryStore()

    internal static func memoryKey(_ options: LoginItemOptions) -> String {
        let base = options.appIdOverride ?? RuneAppIdentity.appId ?? "default"
        guard let name = options.macosAgentPlistName else { return base }
        return base + "\0macos-agent:" + name
    }

    /// Clears the shared in-memory map (`login_item::clear_memory_for_test`).
    internal static func clearMemoryForTests() {
        memory.clear()
    }

    internal static func headless() -> Bool {
        DesktopServicesHeadless.isHeadless(memoryEnv: memoryEnv)
    }
}

/// Crate-root alias for `LoginItem.status()` (`rune::login_item_status`).
public func loginItemStatus() -> LoginItemStatus {
    LoginItem.status()
}

/// Crate-root alias for `LoginItem.setEnabled(_:)` (`rune::set_login_item`).
@discardableResult
public func setLoginItem(_ enabled: Bool) -> Result<LoginItemStatus, LoginItemError> {
    LoginItem.setEnabled(enabled)
}

// MARK: - Platform dispatch

internal enum LoginItemSystem {
    static func openSettings() -> Result<Void, LoginItemError> {
        #if os(macOS) && canImport(ServiceManagement)
        return autoreleasepool { LoginItemMacOS.openSettings(with: LoginItemMacOS.Live()) }
        #elseif os(Linux)
        return .failure(.unsupported("opening login item settings is not supported on Linux"))
        #elseif os(Windows)
        return .failure(.unsupported("opening login item settings is not supported on Windows"))
        #else
        return .failure(.unsupported("this platform does not support opening login item settings"))
        #endif
    }

    static func status(_ options: LoginItemOptions) -> LoginItemStatus {
        #if os(macOS)
        return LoginItemMacOS.Live.status(options)
        #elseif os(Windows)
        return LoginItemWindows.Live.status(options)
        #elseif os(Linux)
        return LoginItemLinux.Live.status(options)
        #else
        return .unsupported
        #endif
    }

    static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
        #if os(macOS)
        return LoginItemMacOS.Live.enable(options)
        #elseif os(Windows)
        return LoginItemWindows.Live.enable(options)
        #elseif os(Linux)
        return LoginItemLinux.Live.enable(options)
        #else
        return .failure(.unsupported("this platform does not support login items"))
        #endif
    }

    static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
        #if os(macOS)
        return LoginItemMacOS.Live.disable(options)
        #elseif os(Windows)
        return LoginItemWindows.Live.disable(options)
        #elseif os(Linux)
        return LoginItemLinux.Live.disable(options)
        #else
        return .failure(.unsupported("this platform does not support login items"))
        #endif
    }
}
