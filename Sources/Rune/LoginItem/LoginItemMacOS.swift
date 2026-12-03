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

    #if os(macOS) && canImport(ServiceManagement)
    enum Live {
        private static func isBundled() -> Bool {
            let bundle = Bundle.main
            return bundle.bundleIdentifier != nil && bundle.bundlePath.hasSuffix(".app")
        }

        private static func readStatus(_ service: SMAppService) -> LoginItemStatus {
            mapSMStatus(service.status.rawValue)
        }

        private static let notBundled = "the app isn't running from an .app bundle with a bundle identifier"

        static func status(_ options: LoginItemOptions) -> LoginItemStatus {
            autoreleasepool {
                let service = SMAppService.mainApp
                if !isBundled() { return .notFound }
                return readStatus(service)
            }
        }

        static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            autoreleasepool {
                let service = SMAppService.mainApp
                if !isBundled() { return .failure(.unsupported(notBundled)) }
                do {
                    try service.register()
                    return .success(readStatus(service))
                } catch {
                    let ns = error as NSError
                    return classifyRegisterError(
                        statusAfter: readStatus(service),
                        code: ns.code,
                        description: ns.localizedDescription
                    )
                }
            }
        }

        static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            autoreleasepool {
                let service = SMAppService.mainApp
                if !isBundled() { return .failure(.unsupported(notBundled)) }
                do {
                    try service.unregister()
                    return .success(readStatus(service))
                } catch {
                    let ns = error as NSError
                    return classifyUnregisterError(
                        statusAfter: readStatus(service),
                        description: ns.localizedDescription
                    )
                }
            }
        }
    }
    #endif
}
