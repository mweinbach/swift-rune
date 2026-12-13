// crates/rune/src/open_url/scheme.rs and runtime/frame/host_bridge.rs
import Foundation
#if os(Windows)
import CRuneWin32
import Dispatch
#endif

/// The app queue owns this request until a runtime drains it. A dropped
/// update must wake its caller even when no window was ever constructed.
final class PendingUrlScheme: @unchecked Sendable {
    static let key = "rune.claimUrlScheme"
    let scheme: String
    private let lock = NSLock()
    private var handle: RegisterUrlScheme?

    init(_ normalized: String, reply: RegisterUrlScheme) {
        scheme = normalized
        handle = reply
    }

    deinit {
        handle?.resolve(.failure(.failed("the app ended before the request ran")))
    }

    func take() -> RegisterUrlScheme? {
        lock.withLock {
            defer { handle = nil }
            return handle
        }
    }
}

extension Runtime {
    func claimUrlScheme(_ tx: Tx) {
        guard let request = tx.runtimeActions[PendingUrlScheme.key] as? PendingUrlScheme,
              let reply = request.take() else { return }
        if urlOpener.headless || OffscreenScope.dialogsSuppressed {
            urlOpener.recordScheme(request.scheme)
            reply.resolve(.success(()))
        } else {
            UrlSchemeRegistry.registerNative(scheme: request.scheme, handle: reply)
        }
    }

    /// Returns the normalized schemes requested on this headless runtime
    /// since its last drain. Live windows leave registration to the OS.
    public func takeUrlSchemeRequests() -> [String] {
        urlOpener.takeSchemes()
    }
}

#if os(Windows)
extension UrlSchemeRegistry {
    static func registerWindows(_ scheme: String, handle: RegisterUrlScheme) {
        // Registry writes may block on system filters.
        DispatchQueue.global(qos: .utility).async {
            let error = scheme.withCString { rune_win_register_url_scheme($0) }
            if error == 0 { handle.resolve(.success(())) }
            else { handle.resolve(.failure(.failed("\(scheme): Win32 error \(error)"))) }
        }
    }
}
#endif
