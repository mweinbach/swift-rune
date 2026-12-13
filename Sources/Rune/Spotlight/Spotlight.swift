import Foundation

// MARK: - Spotlight indexing (`crates/rune/src/spotlight.rs`, upstream a3b1dc777)

/// Default Uniform Type Identifier used when `SpotlightItem.contentType` is not set
/// (`UTTypeContent` / `"public.content"`) (`spotlight::DEFAULT_CONTENT_TYPE`).
public let spotlightDefaultContentType: String = "public.content"

/// Apple CoreSpotlight `CSSearchableItemActionType` string fallback.
internal let spotlightActionType: String = "com.apple.corespotlightitem"

/// Apple CoreSpotlight `CSSearchableItemActivityIdentifier` `userInfo` key fallback.
internal let spotlightActivityIdKey: String = "kCSSearchableItemActivityIdentifier"

/// PNG 8-byte magic signature checked by `SpotlightItem.validate()` when a thumbnail is set.
private let spotlightPNGSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

/// Why a Spotlight indexing or deletion call could not be performed (`spotlight::SpotlightError`).
public enum SpotlightError: Error, Sendable, Equatable, Hashable, CustomStringConvertible {
    /// Spotlight indexing is unsupported on this platform (non-macOS) or unavailable on this
    /// machine (`CSSearchableIndex.isIndexingAvailable` is false).
    case unsupported
    /// An item, identifier, or domain failed validation before reaching the system index.
    case invalid(String)
    /// The platform Spotlight backend rejected or could not build the request.
    case failed(String)

    public var description: String {
        switch self {
        case .unsupported: return "Spotlight indexing is unavailable on this platform"
        case .invalid(let why): return "invalid Spotlight input: \(why)"
        case .failed(let why): return "Spotlight operation failed: \(why)"
        }
    }
}

/// One searchable item submitted to the system search index (macOS CoreSpotlight)
/// (`spotlight::SpotlightItem`).
///
/// Build with `SpotlightItem(id:title:)` and chain optional metadata builders. Strings are
/// normalized on set: NUL bytes are stripped, surrounding whitespace is trimmed, empty optional
/// fields are cleared, and keywords are trimmed, filtered, and deduplicated in insertion order.
public struct SpotlightItem: Sendable, Equatable, Hashable {
    /// The normalized unique identifier (`uniqueIdentifier`).
    public private(set) var id: String
    /// The normalized display title (`title`).
    public private(set) var title: String
    /// The optional normalized domain identifier (`domainIdentifier`).
    public private(set) var domainId: String?
    /// The optional normalized description (`contentDescription`).
    public private(set) var descriptionText: String?
    /// The normalized, deduplicated keyword list.
    public private(set) var keywordList: [String] = []
    /// The normalized Uniform Type Identifier (defaults to `spotlightDefaultContentType`).
    public private(set) var contentTypeId: String = spotlightDefaultContentType
    /// The optional inline PNG thumbnail bytes.
    public private(set) var thumbnailPNGBytes: [UInt8]?
    /// The optional local thumbnail URL or path.
    public private(set) var thumbnailURLString: String?
    /// The optional expiration timestamp as seconds relative to the Unix epoch.
    public private(set) var expirationUnixSecs: Int64?

    /// Creates a searchable item with its unique identifier (`uniqueIdentifier`) and display title.
    ///
    /// Both values are trimmed and stripped of NUL bytes; `Spotlight.index` rejects items whose
    /// normalized `id` or `title` is empty.
    public init(id: String, title: String) {
        self.id = Spotlight.normalizeText(id)
        self.title = Spotlight.normalizeText(title)
    }

    /// Sets the item's grouping domain (`domainIdentifier`), enabling bulk removal with
    /// `Spotlight.deleteDomain`. Empty or whitespace-only values clear the domain.
    public func domain(_ domain: String) -> SpotlightItem {
        var copy = self; copy.domainId = Spotlight.normalizeOptional(domain); return copy
    }

    /// Sets the summary text shown below the title in Spotlight (`contentDescription`).
    /// Empty or whitespace-only values clear the description.
    public func description(_ description: String) -> SpotlightItem {
        var copy = self; copy.descriptionText = Spotlight.normalizeOptional(description); return copy
    }

    /// Appends one search keyword. Empty, whitespace-only, or duplicate keywords are ignored
    /// while preserving insertion order.
    public func keyword(_ keyword: String) -> SpotlightItem {
        var copy = self
        if let word = Spotlight.normalizeOptional(keyword), !copy.keywordList.contains(word) {
            copy.keywordList.append(word)
        }
        return copy
    }

    /// Appends search keywords. Empty, whitespace-only, or duplicate entries are ignored while
    /// preserving insertion order.
    public func keywords<S: Sequence>(_ keywords: S) -> SpotlightItem where S.Element == String {
        var copy = self
        for kw in keywords { copy = copy.keyword(kw) }
        return copy
    }

    /// Sets the Uniform Type Identifier (`contentType`), such as `"public.text"`. Empty or
    /// whitespace-only values reset to `"public.content"`.
    public func contentType(_ contentType: String) -> SpotlightItem {
        var copy = self
        copy.contentTypeId = Spotlight.normalizeOptional(contentType) ?? spotlightDefaultContentType
        return copy
    }

    /// Attaches inline PNG bytes for the item's Spotlight preview (`thumbnailData`). An empty
    /// buffer clears the thumbnail.
    public func thumbnailPNG(_ bytes: [UInt8]) -> SpotlightItem {
        var copy = self; copy.thumbnailPNGBytes = bytes.isEmpty ? nil : bytes; return copy
    }

    /// Attaches inline PNG bytes for the item's Spotlight preview (`thumbnailData`).
    public func thumbnailPNG(_ data: Data) -> SpotlightItem {
        thumbnailPNG([UInt8](data))
    }

    /// Sets a local `file://` URL or absolute POSIX path for the item's Spotlight thumbnail
    /// (`thumbnailURL`). Empty or whitespace-only values clear the URL.
    public func thumbnailURL(_ url: String) -> SpotlightItem {
        var copy = self; copy.thumbnailURLString = Spotlight.normalizeOptional(url); return copy
    }

    /// Sets when Spotlight should expire and remove this item (`expirationDate`).
    public func expiration(_ at: Date) -> SpotlightItem {
        var copy = self; copy.expirationUnixSecs = Spotlight.unixSecs(at); return copy
    }

    /// Validates this item before indexing.
    ///
    /// Checks that `id` and `title` are non-empty, `contentType` contains no whitespace or control
    /// characters, the PNG thumbnail (when present) starts with a PNG signature, and the thumbnail
    /// URL (when present) is a local `file://` URL or absolute path.
    public func validate() -> Result<Void, SpotlightError> {
        if id.isEmpty {
            return .failure(.invalid("spotlight item id must not be empty"))
        }
        if title.isEmpty {
            return .failure(.invalid("spotlight item title must not be empty"))
        }
        if contentTypeId.isEmpty
            || contentTypeId.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control }) {
            return .failure(.invalid("spotlight content_type must be a valid Uniform Type Identifier"))
        }
        if let png = thumbnailPNGBytes, !Spotlight.isValidPNGHeader(png) {
            return .failure(.invalid("spotlight thumbnail_png must be PNG-encoded bytes"))
        }
        if let url = thumbnailURLString, !Spotlight.isValidThumbnailURL(url) {
            return .failure(.invalid("spotlight thumbnail_url must be a local file:// URL or absolute path"))
        }
        return .success(())
    }
}

/// System search indexing (CoreSpotlight on macOS) (`rune::spotlight`).
///
/// Apps build searchable entries with `SpotlightItem` and publish or remove them with `index`,
/// `delete`, `deleteDomain`, and `deleteAll`. Indexing dispatches asynchronously to macOS
/// `CSSearchableIndex` without blocking the UI thread. Opened results route back into the app via
/// `App.onSpotlightOpen(_:)`.
///
/// On non-macOS targets `isAvailable` is `false` and indexing/deletion calls validate arguments
/// then return `.unsupported`. Headless runs validate arguments and succeed as a no-op without
/// touching the system index.
public enum Spotlight {
    /// Whether Spotlight indexing is available in this process now (`spotlight_available`).
    public static var isAvailable: Bool {
        if headless() { return false }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.isAvailable()
        #else
        return false
        #endif
    }

    /// Adds or updates `items` in the system Spotlight index (`spotlight_index`).
    @discardableResult
    public static func index(_ items: [SpotlightItem]) -> Result<Void, SpotlightError> {
        for item in items {
            if case .failure(let err) = item.validate() { return .failure(err) }
        }
        if headless() { return .success(()) }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.index(items)
        #else
        return .failure(.unsupported)
        #endif
    }

    /// Removes indexed Spotlight items matching `ids` (`spotlight_delete`).
    @discardableResult
    public static func delete<S: Sequence>(_ ids: S) -> Result<Void, SpotlightError> where S.Element == String {
        let normalized: [String]
        switch validateIds(ids) {
        case .success(let value): normalized = value
        case .failure(let err): return .failure(err)
        }
        if headless() { return .success(()) }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.delete(normalized)
        #else
        _ = normalized
        return .failure(.unsupported)
        #endif
    }

    /// Removes all indexed Spotlight items belonging to `domain` (`spotlight_delete_domain`).
    @discardableResult
    public static func deleteDomain(_ domain: String) -> Result<Void, SpotlightError> {
        let normalized: String
        switch validateDomain(domain) {
        case .success(let value): normalized = value
        case .failure(let err): return .failure(err)
        }
        if headless() { return .success(()) }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.deleteDomain(normalized)
        #else
        _ = normalized
        return .failure(.unsupported)
        #endif
    }

    /// Removes every Spotlight item indexed by this app (`spotlight_delete_all`).
    @discardableResult
    public static func deleteAll() -> Result<Void, SpotlightError> {
        if headless() { return .success(()) }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.deleteAll()
        #else
        return .failure(.unsupported)
        #endif
    }

    /// Replaces one domain in FIFO order. Empty input deletes the domain.
    /// Each item without its own domain inherits the replacement domain.
    @discardableResult
    public static func replaceDomain(_ domain: String, items: [SpotlightItem]) -> Result<Void, SpotlightError> {
        replaceDomainThen(domain, items: items, onDone: SpotlightSerialQueue.log("replaceDomain"))
    }

    /// Synchronous failure returns an error without calling `onDone`. An
    /// accepted request completes exactly once, after deletion and any index.
    /// Headless requests validate and complete synchronously.
    @discardableResult
    public static func replaceDomainThen(
        _ domain: String, items: [SpotlightItem],
        onDone: @escaping @Sendable (Result<Void, SpotlightError>) -> Void
    ) -> Result<Void, SpotlightError> {
        replaceDomain(domain, items: items, headless: headless(), onDone: onDone)
    }

    internal static func replaceDomain(
        _ domain: String, items: [SpotlightItem], headless: Bool,
        onDone: @escaping SpotlightSerialQueue.Completion
    ) -> Result<Void, SpotlightError> {
        let normalized: String
        switch validateDomain(domain) {
        case .failure(let error): return .failure(error)
        case .success(let name): normalized = name
        }
        for item in items {
            if case .failure(let error) = item.validate() { return .failure(error) }
        }
        if headless {
            onDone(.success(()))
            return .success(())
        }
        #if os(macOS) && canImport(CoreSpotlight)
        return SpotlightMacOS.replaceDomain(normalized, items: items, onDone: onDone)
        #else
        _ = normalized
        return .failure(.unsupported)
        #endif
    }

    // MARK: Helpers

    /// Test override for `crate::is_headless()` (nil = detect).
    nonisolated(unsafe) internal static var headlessOverride: Bool? = nil

    internal static func headless() -> Bool {
        if let headlessOverride { return headlessOverride }
        return DesktopServicesHeadless.isHeadless(memoryEnv: nil)
    }

    internal static func normalizeText(_ raw: String) -> String {
        let stripped = raw.contains("\0") ? raw.replacingOccurrences(of: "\0", with: "") : raw
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    internal static func normalizeOptional(_ raw: String) -> String? {
        let cleaned = normalizeText(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    internal static func isValidPNGHeader(_ bytes: [UInt8]) -> Bool {
        bytes.count >= spotlightPNGSignature.count && Array(bytes.prefix(spotlightPNGSignature.count)) == spotlightPNGSignature
    }

    internal static func isValidThumbnailURL(_ url: String) -> Bool {
        if url.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return false
        }
        if url.hasPrefix("file://") {
            var rest = Substring(url.dropFirst("file://".count))
            if rest.hasPrefix("localhost") { rest = rest.dropFirst("localhost".count) }
            return rest.hasPrefix("/") && rest.utf8.count > 1
        }
        return url.hasPrefix("/") && url.utf8.count > 1
    }

    internal static func unixSecs(_ at: Date) -> Int64 {
        let interval = at.timeIntervalSince1970
        if interval >= 0 {
            return interval >= Double(Int64.max) ? Int64.max : Int64(interval.rounded(.down))
        }
        // Rust: `-(duration_before_epoch.as_secs())` (truncated toward zero).
        let before = -interval
        return before >= Double(Int64.max) ? Int64.min : -Int64(before.rounded(.down))
    }

    internal static func validateIds<S: Sequence>(_ ids: S) -> Result<[String], SpotlightError> where S.Element == String {
        var out: [String] = []
        for raw in ids {
            let id = normalizeText(raw)
            if id.isEmpty {
                return .failure(.invalid("spotlight item id must not be empty"))
            }
            out.append(id)
        }
        return .success(out)
    }

    internal static func validateDomain(_ domain: String) -> Result<String, SpotlightError> {
        let normalized = normalizeText(domain)
        if normalized.isEmpty {
            return .failure(.invalid("spotlight domain must not be empty"))
        }
        return .success(normalized)
    }

    /// Extracts the CoreSpotlight unique item identifier from an `NSUserActivity`'s type and
    /// `userInfo`, returning `nil` for non-Spotlight activities (universal links, Handoff), missing
    /// `userInfo`, non-string values, or blank identifiers
    /// (`macos::extract_spotlight_id_from_user_activity`).
    public static func itemIdentifier(
        activityType: String,
        userInfo: [AnyHashable: Any]?,
        actionType: String? = nil,
        activityIdKey: String? = nil
    ) -> String? {
        let isSpotlight = activityType == spotlightActionType || (actionType.map { $0 == activityType } ?? false)
        guard isSpotlight, let userInfo else { return nil }
        let primaryKey = activityIdKey ?? spotlightActivityIdKey
        var value = userInfo[AnyHashable(primaryKey)]
        if value == nil && primaryKey != spotlightActivityIdKey {
            value = userInfo[AnyHashable(spotlightActivityIdKey)]
        }
        guard let id = value as? String else { return nil }
        return id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : id
    }
}

// MARK: - Incoming Spotlight opens (`open_url/incoming.rs` `SPOTLIGHT_INBOX`)

/// Native glue the Spotlight inbox installs while someone may listen (upstream `incoming::Glue`).
public protocol SpotlightOpenGlue: AnyObject, Sendable {
    /// Whether the host app already handles `continueUserActivity` itself.
    func handledElsewhere() -> Bool
    /// Installs Rune's `continueUserActivity` routing; returns whether it is active.
    func install() -> Bool
    /// Deactivates Rune's routing.
    func remove()
}

/// Process-wide inbox for CoreSpotlight item identifiers opened from Spotlight.
///
/// Before startup settles, identifiers are buffered and handed to the first listener; afterwards
/// the first still-listening window takes each open, and `tryReceive` returns `false` when nobody
/// listens. Apps with their own `NSApplicationDelegate` can forward
/// `application(_:continue:restorationHandler:)` through `SpotlightActivity.receive(_:)`.
public final class SpotlightOpenInbox: @unchecked Sendable {
    /// The shared inbox fed by the macOS `continueUserActivity` hook.
    public static let shared = SpotlightOpenInbox()

    /// Guard for one listener; dropping (or `cancel()`) stops its deliveries.
    public final class Listening: @unchecked Sendable {
        private weak var inbox: SpotlightOpenInbox?
        fileprivate let token: UInt64

        fileprivate init(inbox: SpotlightOpenInbox, token: UInt64) {
            self.inbox = inbox
            self.token = token
        }

        /// Stops delivering opens to this listener.
        public func cancel() {
            inbox?.unlisten(token)
            inbox = nil
        }

        deinit { inbox?.unlisten(token) }
    }

    private let lock = NSLock()
    private var buffered: [String] = []
    private var settled = false
    private var installed = false
    private var nextToken: UInt64 = 1
    private var listeners: [(token: UInt64, sink: @Sendable (String) -> Void)] = []

    public init() {}

    /// Before the event loop starts: installs native glue unless the host handles it elsewhere.
    public func prepare(_ glue: SpotlightOpenGlue) {
        if glue.handledElsewhere() { return }
        let ok = glue.install()
        lock.withLock { installed = ok }
    }

    /// Adds a listener; buffered launch-time opens are delivered to the first listener at once.
    public func listen(_ sink: @escaping @Sendable (String) -> Void) -> Listening {
        let (token, flush): (UInt64, [String]) = lock.withLock {
            let token = nextToken
            nextToken += 1
            listeners.append((token, sink))
            var flush: [String] = []
            if listeners.count == 1 {
                flush = buffered
                buffered.removeAll()
            }
            return (token, flush)
        }
        for id in flush { sink(id) }
        return Listening(inbox: self, token: token)
    }

    /// After the first windows started: drops native glue when nobody listens.
    public func settle(_ glue: SpotlightOpenGlue) {
        let remove: Bool = lock.withLock {
            settled = true
            let remove = listeners.isEmpty && installed
            if remove { installed = false }
            return remove
        }
        if remove { glue.remove() }
    }

    /// Delivers one identifier. Returns `true` if a listener took it (or it was buffered before
    /// startup settled), `false` if no window listens (`receive_spotlight_open`).
    @discardableResult
    public func tryReceive(_ id: String) -> Bool {
        let sink: (@Sendable (String) -> Void)? = lock.withLock {
            if let first = listeners.first { return first.sink }
            if !settled { buffered.append(id) }
            return nil
        }
        if let sink {
            sink(id)
            return true
        }
        return lock.withLock { !settled }
    }

    /// Whether any listener is registered.
    public var hasListeners: Bool { lock.withLock { !listeners.isEmpty } }

    fileprivate func unlisten(_ token: UInt64) {
        lock.withLock { listeners.removeAll { $0.token == token } }
    }

    /// Simulates the first listening window closing (upstream drops its `Listening` guard).
    internal func dropFirstListenerForTesting() {
        lock.withLock { if !listeners.isEmpty { listeners.removeFirst() } }
    }
}

/// Per-app queue of opened Spotlight identifiers drained by the composed poll hook.
internal final class SpotlightOpenQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []
    private var waker: Waker?
    var listening: SpotlightOpenInbox.Listening?

    func push(_ id: String) {
        let w: Waker? = lock.withLock { ids.append(id); return waker }
        w?.wake()
    }

    func take() -> [String] {
        lock.withLock { defer { ids.removeAll() }; return ids }
    }

    func setWaker(_ waker: Waker) {
        lock.withLock { self.waker = waker }
    }
}

extension App {
    /// macOS: runs on the UI thread with the unique identifier of each CoreSpotlight item the
    /// person opens from Spotlight (indexed with `Spotlight.index`) (`App::on_spotlight_open`).
    ///
    /// Handled through AppKit's `application:continueUserActivity:restorationHandler:` for
    /// `CSSearchableItemActionType`, extracting `CSSearchableItemActivityIdentifier`. Launch-time
    /// opens arriving before the window starts are buffered and delivered on its first frame;
    /// opens while running wake the event loop and run in a normal update transaction. Never
    /// called on non-macOS platforms.
    ///
    /// Composes with `setup(_:)` and `poll(_:)`: call it after those builders so their hooks are
    /// chained rather than replaced.
    public func onSpotlightOpen(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> App<State> {
        #if os(macOS) && canImport(AppKit)
        return onSpotlightOpen(hook, inbox: .shared, glue: SpotlightMacOSGlue.shared)
        #else
        return onSpotlightOpen(hook, inbox: .shared, glue: nil)
        #endif
    }

    internal func onSpotlightOpen(
        _ hook: @escaping (inout State, String, inout Tx) -> Void,
        inbox: SpotlightOpenInbox,
        glue: SpotlightOpenGlue?
    ) -> App<State> {
        var copy = self
        let queue = SpotlightOpenQueue()
        let previousSetup = copy.setupHook
        copy.setupHook = { waker in
            previousSetup?(waker)
            queue.setWaker(waker)
            if let glue { inbox.prepare(glue) }
            queue.listening = inbox.listen { id in queue.push(id) }
            if let glue { inbox.settle(glue) }
        }
        let previousPoll = copy.pollHook
        copy.pollHook = { state, now, tx in
            var changed = previousPoll?(&state, now, &tx) ?? false
            for id in queue.take() {
                hook(&state, id, &tx)
                changed = true
            }
            return changed
        }
        return copy
    }
}
