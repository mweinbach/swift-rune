import Foundation
#if os(macOS) && canImport(ServiceManagement)
import ServiceManagement
#endif

// MARK: - macOS login-item backend (`crates/rune/src/login_item/macos.rs`)
//
// `SMAppService.mainAppService` (`ServiceManagement.framework`, macOS 13+). The status / error
// classification helpers are pure and compile everywhere for unit tests.

internal enum LoginItemMacOS {
    /// `SMAppServiceStatusNotRegistered`.
    static let smStatusNotRegistered: Int = 0
    /// `SMAppServiceStatusEnabled`.
    static let smStatusEnabled: Int = 1
    /// `SMAppServiceStatusRequiresApproval`.
    static let smStatusRequiresApproval: Int = 2
    /// `SMAppServiceStatusNotFound`.
    static let smStatusNotFound: Int = 3

    /// `EPERM` / `kSMErrorLaunchDeniedByUser` error code reported by `SMAppService`.
    static let smErrorOperationNotPermitted: Int = 1

    /// Maps an `SMAppServiceStatus` raw `NSInteger` value into `LoginItemStatus`.
    static func mapSMStatus(_ raw: Int) -> LoginItemStatus {
        switch raw {
        case smStatusNotRegistered: return .disabled
        case smStatusEnabled: return .enabled
        case smStatusRequiresApproval: return .requiresApproval
        case smStatusNotFound: return .notFound
        default: return .unsupported
        }
    }

    /// Classifies a failed `registerAndReturnError:` call using the post-call `status` and
    /// `NSError`. When the person has previously disabled the login item in System Settings,
    /// `register` fails with `Operation not permitted` while `status` is `RequiresApproval`;
    /// surface that cleanly as `.success(.requiresApproval)`.
    static func classifyRegisterError(
        statusAfter: LoginItemStatus,
        code: Int,
        description: String
    ) -> Result<LoginItemStatus, LoginItemError> {
        if statusAfter == .requiresApproval { return .success(.requiresApproval) }
        if code == smErrorOperationNotPermitted { return .failure(.denied(description)) }
        return .failure(.failed(description))
    }

    /// Classifies a failed `unregisterAndReturnError:` call using the post-call `status`.
    /// Unregistering an item that is already unregistered is treated as idempotent success.
    static func classifyUnregisterError(
        statusAfter: LoginItemStatus,
        description: String
    ) -> Result<LoginItemStatus, LoginItemError> {
        if statusAfter == .disabled { return .success(.disabled) }
        return .failure(.failed(description))
    }

    enum Target: Equatable {
        case mainApp
        case agent(plist: String)

        init(_ options: LoginItemOptions) {
            if let file = options.macosAgentPlistName { self = .agent(plist: file) }
            else { self = .mainApp }
        }

        var missingService: LoginItemError {
            switch self {
            case .mainApp: return .failed("SMAppService.mainAppService returned nil")
            case .agent(let file): return .failed("SMAppService.agentServiceWithPlistName: returned nil for \"\(file)\"")
            }
        }
    }

    static func appBundlePath(identifier: String?, path: String?) -> String? {
        guard let identifier, !identifier.isEmpty, let path, path.hasSuffix(".app") else { return nil }
        return path
    }

    static func agentPlistPath(_ bundle: String, _ name: String) -> String {
        (bundle as NSString).appendingPathComponent("Contents/Library/LaunchAgents/" + name)
    }

    protocol Services {
        associatedtype Service
        func supports(_ target: Target) -> Bool
        var supportsSettings: Bool { get }
        var bundlePath: String? { get }
        func exists(_ path: String) -> Bool
        func open(_ target: Target) -> Service?
        func status(_ service: Service) -> LoginItemStatus
        func setEnabled(_ enabled: Bool, for service: Service) throws
        func openSettings()
    }

    private static func service<B: Services>(_ options: LoginItemOptions, with backend: B)
        -> Result<B.Service, LoginItemError> {
        let target = Target(options)
        guard backend.supports(target) else {
            return .failure(.unsupported("login items require macOS 13 or later"))
        }
        guard let bundle = backend.bundlePath else {
            return .failure(.unsupported("the app isn't running from an .app bundle with a bundle identifier"))
        }
        if case let .agent(file) = target, !backend.exists(agentPlistPath(bundle, file)) {
            return .failure(.failed("bundled macOS LaunchAgent plist \"\(file)\" was not found at Contents/Library/LaunchAgents/\(file)"))
        }
        guard let selected = backend.open(target) else { return .failure(target.missingService) }
        return .success(selected)
    }

    static func status<B: Services>(_ options: LoginItemOptions, with backend: B) -> LoginItemStatus {
        guard backend.supports(Target(options)) else { return .unsupported }
        guard case let .success(item) = service(options, with: backend) else { return .notFound }
        return backend.status(item)
    }

    static func setEnabled<B: Services>(_ enabled: Bool, _ options: LoginItemOptions, with backend: B)
        -> Result<LoginItemStatus, LoginItemError> {
        service(options, with: backend).flatMap { service in
            do {
                try backend.setEnabled(enabled, for: service)
                return .success(backend.status(service))
            } catch {
                let reason = error as NSError
                let after = backend.status(service)
                return enabled
                    ? classifyRegisterError(statusAfter: after, code: reason.code, description: reason.localizedDescription)
                    : classifyUnregisterError(statusAfter: after, description: reason.localizedDescription)
            }
        }
    }

    static func openSettings<B: Services>(with backend: B) -> Result<Void, LoginItemError> {
        guard backend.supportsSettings else {
            return .failure(.unsupported("opening login item settings requires macOS 13 or later"))
        }
        backend.openSettings()
        return .success(())
    }

    #if os(macOS) && canImport(ServiceManagement)
    struct Live: Services {
        // The package targets macOS 14 or newer. Both main-app and
        // LaunchAgent service selectors are available from macOS 13.
        func supports(_ target: Target) -> Bool { true }
        var supportsSettings: Bool { true }
        var bundlePath: String? {
            appBundlePath(identifier: Bundle.main.bundleIdentifier, path: Bundle.main.bundlePath)
        }
        func exists(_ path: String) -> Bool {
            let url = URL(fileURLWithPath: path)
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        func open(_ target: Target) -> SMAppService? {
            switch target {
            case .mainApp: return .mainApp
            case .agent(let name): return .agent(plistName: name)
            }
        }
        func status(_ service: SMAppService) -> LoginItemStatus {
            mapSMStatus(Int(service.status.rawValue))
        }
        func setEnabled(_ enabled: Bool, for service: SMAppService) throws {
            if enabled { try service.register() } else { try service.unregister() }
        }
        func openSettings() { SMAppService.openSystemSettingsLoginItems() }

        static func status(_ options: LoginItemOptions) -> LoginItemStatus {
            autoreleasepool { LoginItemMacOS.status(options, with: Live()) }
        }

        static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            autoreleasepool { LoginItemMacOS.setEnabled(true, options, with: Live()) }
        }

        static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            autoreleasepool { LoginItemMacOS.setEnabled(false, options, with: Live()) }
        }
    }
    #endif
}
