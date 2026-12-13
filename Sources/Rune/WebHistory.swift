import Foundation

public enum HistoryAction: String, Sendable, Codable {
    case push, replace
}

/// A same-page navigation. Headless runtimes record the resolved URL of each accepted request.
public struct HistoryRequest: Sendable, Equatable, Codable {
    public var url: String
    public var action: HistoryAction

    public init(url: String, action: HistoryAction) {
        self.url = url
        self.action = action
    }
}

public typealias UrlChangeHandler<State> = (inout State, String, inout Tx) -> Void

extension Tx {
    /// Add a same-origin history entry without loading another document or firing onURLChange.
    public mutating func pushURL(_ url: String) throws { try requestHistory(url, .push) }
    public mutating func pushUrl(_ url: String) throws { try pushURL(url) }

    /// Update the current entry in place, preserving the browser's Back stack.
    public mutating func replaceURL(_ url: String) throws { try requestHistory(url, .replace) }
    public mutating func replaceUrl(_ url: String) throws { try replaceURL(url) }

    private mutating func requestHistory(_ url: String, _ action: HistoryAction) throws {
        let link = try UrlOpener.checkHistoryURL(url)
        historyRequests.append(HistoryRequest(url: link, action: action))
    }

    /// Ask the browser to prompt before leaving a page with unsaved changes.
    /// Browsers may suppress the prompt until the user has interacted with the page.
    public mutating func setConfirmLeave(_ enabled: Bool) { confirmLeaveRequest = enabled }
}

extension UrlOpener {
    internal static func checkHistoryURL(_ url: String) throws -> String {
        let link = try checkLink(url, relative: true)
        guard !link.hasPrefix("mailto:") else { throw OpenUrlError.unsupportedScheme("mailto") }
        return link
    }
}

/// Mirror platform/web_math/history for deterministic headless navigation. Live pages let
/// the browser resolve the URL, then publish the actual href only after history accepts it.
internal struct WebHistoryURL {
    private let scheme: String
    private let authority: Substring
    private let tail: Substring

    init?(_ url: String) {
        guard let sep = url.range(of: "://") else { return nil }
        scheme = url[..<sep.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        let rest = url[sep.upperBound...]
        let boundary = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        authority = rest[..<boundary]
        tail = rest[boundary...]
        if authority.isEmpty { return nil }
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: UInt16
    }

    private var origin: Origin? {
        var host = authority
        if let userEnd = host.lastIndex(of: "@") { host = host[host.index(after: userEnd)...] }
        var port: UInt16 = scheme == "http" ? 80 : 443
        let separator: String.Index?
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return nil }
            let suffix = host[host.index(after: end)...]
            guard suffix.isEmpty || suffix.hasPrefix(":") else { return nil }
            separator = suffix.isEmpty ? nil : suffix.startIndex
        } else {
            separator = host.firstIndex(of: ":")
        }
        if let separator {
            let digits = host[host.index(after: separator)...]
            if !digits.isEmpty {
                guard let value = UInt16(digits) else { return nil }
                port = value
            }
            host = host[..<separator]
        }
        guard !host.isEmpty else { return nil }
        return Origin(scheme: scheme, host: host.lowercased(), port: port)
    }

    private static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        let trailing = path.hasSuffix("/") || path.hasSuffix("/.") || path.hasSuffix("/..")
        return "/" + parts.joined(separator: "/") + (trailing && !parts.isEmpty ? "/" : "")
    }

    static func resolve(base: String?, target: String) -> String? {
        guard let base, let page = Self(base) else { return target }
        if let absolute = Self(target) {
            if let origin = page.origin, origin != absolute.origin { return nil }
            return target
        }
        let prefix = "\(page.scheme)://\(page.authority)"
        let beforeHash = page.tail.prefix { $0 != "#" }
        let path = beforeHash.prefix { $0 != "?" }
        let basePath = path.isEmpty ? "/" : String(path)
        if target.hasPrefix("#") {
            return prefix + basePath + beforeHash[path.endIndex...] + target
        }
        if target.hasPrefix("?") { return prefix + basePath + target }
        let next = target.prefix { $0 != "?" && $0 != "#" }
        let directory = basePath.lastIndex(of: "/").map { String(basePath[...$0]) } ?? "/"
        let combined = next.hasPrefix("/") ? String(next) : directory + next
        return prefix + normalized(combined) + target[next.endIndex...]
    }
}

/// The direction or key that released keyboard focus from an inline canvas.
public enum FocusExit: String, Sendable, Equatable {
    case forward
    case backward
    case escape
}

internal final class WebPageState {
    var preserveHostFocus = false
    var tabExit: FocusExit?
    var url: String?
    let reads = ViewReadDependency()
    var live = false
    var confirmLeave = false
    var panic: WebPanicInfo?
    var history: [HistoryRequest] = []
}

extension Cx {
    /// The host page URL, including query and fragment, if supplied by this host.
    public func currentURL() -> String? {
        envState.webPage?.reads.record()
        return envState.webPage?.url
    }
    public func currentUrl() -> String? { currentURL() }
}

extension Runtime {
    public func currentURL() -> String? { webPage.url }
    public func currentUrl() -> String? { currentURL() }

    /// Seed or synchronize the URL without reporting a user navigation.
    @discardableResult
    public func setCurrentURL(_ url: String?) -> Bool {
        let clean = url?.isEmpty == true ? nil : url
        guard webPage.url != clean else { return false }
        webPage.url = clean
        _ = webPage.reads.changed(in: memo)
        markNeedsCommit()
        return true
    }

    @discardableResult
    public func setCurrentUrl(_ url: String?) -> Bool { setCurrentURL(url) }

    /// Deliver a Back, Forward or fragment change, coalescing paired popstate/hashchange events.
    @discardableResult
    public func notifyURLChange(_ url: String) -> Bool {
        guard !url.isEmpty, setCurrentURL(url) else { return false }
        if let hook = onURLChange, !isPanicked {
            performUpdate(at: currentTime, phase: .handler) { state, tx in
                hook(&state, url, &tx)
            }
        }
        return true
    }

    @discardableResult
    public func notifyUrlChange(_ url: String) -> Bool { notifyURLChange(url) }

    public func takeHistoryRequests() -> [HistoryRequest] {
        defer { webPage.history = [] }
        return webPage.history
    }

    internal func applyPageRequests(_ tx: Tx) {
        guard !tx.historyRequests.isEmpty || tx.confirmLeaveRequest != nil,
              !OffscreenScope.dialogsSuppressed else { return }
        if let enabled = tx.confirmLeaveRequest { webPage.confirmLeave = enabled }
        if webPage.live {
            #if os(WASI) && RUNE_BROWSER_TEXT
            for request in tx.historyRequests {
                if let href = try? WebApp.updateHistory(request.url, action: request.action) {
                    setCurrentURL(href)
                }
            }
            #else
            webPage.history.append(contentsOf: tx.historyRequests)
            #endif
        } else if urlOpener.headless {
            for request in tx.historyRequests {
                guard let href = WebHistoryURL.resolve(base: webPage.url, target: request.url) else { continue }
                setCurrentURL(href)
                webPage.history.append(HistoryRequest(url: href, action: request.action))
            }
        }
    }
}
