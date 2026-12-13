import Foundation

/// Routes ACTION_VIEW deliveries for one Android host. An intent can arrive
/// before any page has registered an open-URL handler.
public final class AndroidLinks: IncomingURLGlue, Sendable {
    public enum IntentSource: Sendable, Equatable {
        case create(recreated: Bool)
        case newIntent
    }

    public static let actionView = "android.intent.action.VIEW"
    public static let launchedFromHistory: UInt32 = 0x0010_0000
    public static let maxIncomingURLLength = IOSLinks.maxIncomingURLLength

    public let shares = IncomingShareInbox()
    private let inbox: IncomingURLInbox
    public init(inbox: IncomingURLInbox = IncomingURLInbox()) { self.inbox = inbox }

    public func handledElsewhere() -> Bool { false }
    public func install() -> Bool { true }
    public func remove() {}

    public static func extractViewIntentURL(
        source: IntentSource, action: String?, flags: UInt32, data: String?
    ) -> String? {
        guard source != .create(recreated: true), flags & launchedFromHistory == 0,
              action == actionView, let data else { return nil }
        return IOSLinks.sanitizeIncomingURL(data)
    }

    public static func decodeUTF16URL(_ units: [UInt16]) -> String? {
        func space(_ unit: UInt16) -> Bool { (9...13).contains(unit) || unit == 32 }
        guard let first = units.firstIndex(where: { !space($0) }),
              let last = units.lastIndex(where: { !space($0) }),
              last - first < maxIncomingURLLength,
              let decoded = String(validating: units[first...last], as: UTF16.self) else { return nil }
        return IOSLinks.sanitizeIncomingURL(decoded)
    }

    public static func decodeUTF8URL(_ bytes: [UInt8]) -> String? {
        guard let value = String(validating: bytes, as: UTF8.self) else { return nil }
        return IOSLinks.sanitizeIncomingURL(value)
    }

    @discardableResult
    public func dispatchViewIntent(
        source: IntentSource, action: String?, flags: UInt32, data: String?
    ) -> Bool {
        guard let url = Self.extractViewIntentURL(source: source, action: action, flags: flags, data: data)
        else { return false }
        return inbox.tryReceive(url)
    }

    private struct ViewIntent: Decodable {
        let action: String
        let flags: Int32
        let data: String
        let created: Bool
        let recreated: Bool
    }

    func receive(_ payload: Data) -> Bool {
        guard let value = try? JSONDecoder().decode(ViewIntent.self, from: payload) else { return false }
        return dispatchViewIntent(
            source: value.created ? .create(recreated: value.recreated) : .newIntent,
            action: value.action, flags: UInt32(bitPattern: value.flags), data: value.data
        )
    }

    public func prepare() {
        shares.prepare()
        inbox.beginWindowGroup()
        inbox.prepare(glue: self)
    }

    public func settle() {
        shares.settle()
        inbox.settle(glue: self)
    }

    func listen<State>(
        shared: AppShared<State>, hook: ((inout State, String, inout Tx) -> Void)?
    ) -> IncomingURLInbox.Listening? {
        guard let hook else { return nil }
        nonisolated(unsafe) let callback = hook
        return inbox.listen(glue: self) { [weak shared] url in
            shared?.enqueueUpdate { state, tx in callback(&state, url, &tx) }
        }
    }
}
