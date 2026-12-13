import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// MARK: - iOS links & URL schemes (`platform/ios/links.rs`, upstream 5d631b188)
//
// Outgoing link opening (`UIApplication.open(_:options:completionHandler:)`) and incoming URL
// scheme / universal link dispatch into `App.onOpenUrl`. URL validation, encoding, and incoming
// sanitization are pure Swift and compile on every host so they are unit-tested without an iOS
// device or simulator; the UIKit glue is gated behind `canImport(UIKit) && os(iOS)`.

public enum IOSLinks {
    static func formatOpenFailure(_ url: String, redactLogs: Bool) -> String {
        let request = OpenUrlRequest(url: url, redactLogs: redactLogs)
        return "rune: open_url(\(request.logURL)): UIApplication failed to open URL"
    }

    /// Upper bound (UTF-8 bytes) on an incoming URL forwarded to `App.onOpenUrl`
    /// (`MAX_INCOMING_URL_LEN`; 16 KiB accommodates OAuth callbacks with long tokens while
    /// rejecting unbounded payloads).
    public static let maxIncomingURLLength = 16_384

    /// `NSUserActivityTypeBrowsingWeb`, the activity type carrying universal links.
    public static let browsingWebActivityType = "NSUserActivityTypeBrowsingWeb"

    /// Validates an outgoing link (`http:`, `https:`, or `mailto:`) and percent-encodes non-ASCII
    /// bytes outside an `http(s)` host so Foundation IDNA-encodes the host without mangling existing
    /// `%XX` escapes (`links::prepare_outgoing_url`).
    public static func prepareOutgoingURL(_ url: String) -> Result<String, OpenUrlError> {
        do {
            let checked = try UrlOpener.validate(url)
            return .success(UrlOpener.encodeOutsideHost(checked))
        } catch let err as OpenUrlError {
            return .failure(err)
        } catch {
            return .failure(.failed(String(describing: error)))
        }
    }

    /// Builds a `URL` from an already-encoded link, falling back to `URLComponents` parsing
    /// (`links::build_ios_url`: `URLWithString:` then `NSURLComponents`).
    public static func buildURL(_ encoded: String) -> URL? {
        URL(string: encoded) ?? URLComponents(string: encoded)?.url
    }

    /// Validates and trims an incoming URL arriving from iOS (`application(_:open:options:)`,
    /// `application(_:continue:restorationHandler:)`, `scene(_:openURLContexts:)`, an embedded
    /// view's `handleOpenURL`, or a C entry point) (`links::sanitize_incoming_url`).
    ///
    /// Custom app schemes (`myapp://...`), universal links (`https://...`), and `file://` URLs are
    /// accepted as long as the string is non-empty, within `maxIncomingURLLength`, free of control
    /// characters and embedded whitespace, not scheme-relative (`//...`), and begins with a valid
    /// RFC 3986 scheme followed by a non-empty body. Case is preserved.
    public static func sanitizeIncomingURL(_ raw: String) -> String? {
        let trimmed = trimUnicodeWhitespace(raw)
        if trimmed.isEmpty || trimmed.utf8.count > maxIncomingURLLength { return nil }
        if trimmed.hasPrefix("//") { return nil }
        if trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.isWhitespace }) {
            return nil
        }
        guard let stop = trimmed.firstIndex(where: { $0 == ":" || $0 == "/" || $0 == "?" || $0 == "#" }),
              trimmed[stop] == ":" else {
            return nil
        }
        let scheme = trimmed[..<stop]
        let body = trimmed[trimmed.index(after: stop)...]
        guard let first = scheme.unicodeScalars.first,
              !body.isEmpty,
              first.isASCII, CharacterSet.letters.contains(first),
              scheme.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "+" || $0 == "-" || $0 == ".") })
        else {
            return nil
        }
        return trimmed
    }

    /// Rust `str::trim` (Unicode `White_Space`) equivalent.
    private static func trimUnicodeWhitespace(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let start = scalars.firstIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        let end = scalars.lastIndex(where: { !$0.properties.isWhitespace })!
        return String(scalars[start...end])
    }

    /// Sanitizes `raw` and hands it to `deliver`, returning `true` when accepted or buffered
    /// (`links::dispatch_incoming_url`).
    @discardableResult
    public static func dispatchIncomingURL(_ raw: String, deliver: (String) -> Bool) -> Bool {
        guard let url = sanitizeIncomingURL(raw) else { return false }
        return deliver(url)
    }

    /// Delivers an incoming URL into Rune's `App.onOpenUrl` inbox (`rune::ios::handle_open_url`).
    ///
    /// Returns `true` if the URL was valid and kept by `inbox`: delivered to a listening app or
    /// buffered before startup settled (`incoming::try_receive`); `false` once the inbox closed or
    /// when it is listening with no live listener.
    @discardableResult
    public static func handleOpenURL(_ raw: String, inbox: IncomingURLInbox = .shared) -> Bool {
        dispatchIncomingURL(raw) { url in
            inbox.tryReceive(url)
        }
    }

    /// Accepts either a `URL` or a `String` (for `handleOpenURL:` callers passing either), or an
    /// `NSURL` / `NSString`, and forwards it to `handleOpenURL` (`links::handle_nsurl_or_nsstring`).
    @discardableResult
    public static func handleOpenURLObject(_ object: Any?, inbox: IncomingURLInbox = .shared) -> Bool {
        switch object {
        case let s as String: return handleOpenURL(s, inbox: inbox)
        case let u as URL: return handleOpenURL(u.absoluteString, inbox: inbox)
        default: return false
        }
    }

    /// Handles a universal link user activity: only `NSUserActivityTypeBrowsingWeb` with a
    /// `webpageURL` is forwarded (`links::handle_user_activity`).
    @discardableResult
    public static func handleUserActivity(type: String, webpageURL: URL?, inbox: IncomingURLInbox = .shared) -> Bool {
        guard type == browsingWebActivityType, let url = webpageURL else { return false }
        return handleOpenURL(url.absoluteString, inbox: inbox)
    }

    /// Handles a batch of URLs from `UIOpenURLContext`s (`scene(_:openURLContexts:)` or
    /// `UIScene.ConnectionOptions.urlContexts`), returning `true` if at least one URL was delivered
    /// or buffered. Every URL is attempted (`links::handle_url_contexts`).
    @discardableResult
    public static func handleURLs(_ urls: [URL], inbox: IncomingURLInbox = .shared) -> Bool {
        var handled = false
        for url in urls where handleOpenURL(url.absoluteString, inbox: inbox) {
            handled = true
        }
        return handled
    }
}

/// `IncomingURLGlue` for iOS: UIKit delegates feed URLs in directly, so there is nothing to
/// install and nothing else can have taken them (`incoming.rs` iOS `platform` module:
/// `handled_elsewhere() == false`, `install() == true`, `remove()` no-op).
public final class IOSIncomingURLGlue: IncomingURLGlue, @unchecked Sendable {
    public init() {}
    public func handledElsewhere() -> Bool { false }
    public func install() -> Bool { true }
    public func remove() {}
}

#if canImport(UIKit) && os(iOS)

// MARK: - UIKit glue (`links::native`)

extension IOSLinks {
    /// Opens `url` in the system handler via `UIApplication.shared.open(_:options:completionHandler:)`
    /// (`links::native::open_url`). Validation errors are returned synchronously; the system's
    /// success flag arrives through `completion` (logged when `false`, as upstream does).
    @discardableResult
    public static func openURL(
        _ url: String,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) -> Result<Void, OpenUrlError> {
        openURL(url, redactLogs: false, completion: completion)
    }

    @discardableResult
    public static func openURL(
        _ url: String, redactLogs: Bool,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) -> Result<Void, OpenUrlError> {
        let encoded: String
        switch prepareOutgoingURL(url) {
        case .failure(let err): return .failure(err)
        case .success(let e): encoded = e
        }
        guard Thread.isMainThread else {
            return .failure(.failed("UIApplication.openURL must be called on the main thread"))
        }
        guard let nsURL = buildURL(encoded) else { return .failure(.invalid) }
        let failure = formatOpenFailure(url, redactLogs: redactLogs)
        MainActor.assumeIsolated {
            UIApplication.shared.open(nsURL, options: [:]) { success in
                if !success {
                    FileHandle.standardError.write(Data((failure + "\n").utf8))
                }
                completion?(success)
            }
        }
        return .success(())
    }

    /// Forwards `UIOpenURLContext`s (`scene(_:openURLContexts:)` / `connectionOptions.urlContexts`).
    @MainActor
    @discardableResult
    public static func handle(urlContexts: Set<UIOpenURLContext>, inbox: IncomingURLInbox = .shared) -> Bool {
        handleURLs(urlContexts.map(\.url), inbox: inbox)
    }

    /// Forwards a universal link `NSUserActivity` (`application(_:continue:restorationHandler:)`,
    /// `scene(_:continue:)`, or `connectionOptions.userActivities`).
    @MainActor
    @discardableResult
    public static func handle(userActivity: NSUserActivity, inbox: IncomingURLInbox = .shared) -> Bool {
        handleUserActivity(type: userActivity.activityType, webpageURL: userActivity.webpageURL, inbox: inbox)
    }

    /// Forwards every URL and universal link carried by scene connection options at cold launch.
    @MainActor
    @discardableResult
    public static func handle(connectionOptions: UIScene.ConnectionOptions, inbox: IncomingURLInbox = .shared) -> Bool {
        var handled = handle(urlContexts: connectionOptions.urlContexts, inbox: inbox)
        for activity in connectionOptions.userActivities where handle(userActivity: activity, inbox: inbox) {
            handled = true
        }
        return handled
    }
}

#endif
