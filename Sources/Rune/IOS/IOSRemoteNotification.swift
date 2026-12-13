import Foundation
#if os(iOS)
import UIKit
#endif

/// Completion sent to a background fetch. Values match UIBackgroundFetchResult.
public enum RemoteNotificationFetchResult: Int, Sendable, Equatable {
    case newData = 0
    case noData = 1
    case failed = 2

    public init() { self = .noData }
}

/// The registration callback carries the opaque APNs device token or the
/// system's registration error. Tokens are bytes and have no fixed length.
public struct RemoteNotificationError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String?) {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.message = trimmed.isEmpty ? "remote notification registration failed" : trimmed
    }
    public var errorDescription: String? { message }
}

public typealias RemoteNotificationToken = Result<[UInt8], RemoteNotificationError>

/// May be retained by asynchronous work. Dropping the last reference before
/// calling finish answers noData to UIKit. A second finish has no effect.
public final class RemoteNotificationCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (RemoteNotificationFetchResult) -> Void)?

    public init(_ body: @escaping @Sendable (RemoteNotificationFetchResult) -> Void) { callback = body }

    public func finish(_ result: RemoteNotificationFetchResult) {
        let deliver = lock.withLock {
            let value = callback
            callback = nil
            return value
        }
        deliver?(result)
    }

    deinit { finish(.noData) }
}

extension App {
    /// Receives registration successes and errors in the first listening view.
    public func onRemoteNotificationToken(
        _ hook: @escaping (inout State, RemoteNotificationToken, inout Tx) -> Void
    ) -> Self {
        var app = self
        app.onRemoteNotificationTokenHook = hook
        return app
    }

    /// Handles a silent push or background fetch. The payload is the JSON
    /// representation of the APNs userInfo dictionary.
    public func onRemoteNotification(
        _ hook: @escaping (inout State, String, RemoteNotificationCompletion, inout Tx) -> Void
    ) -> Self {
        var app = self
        app.onRemoteNotificationHook = hook
        return app
    }
}

extension Tx {
    /// Request an APNs token in an iOS application. This doesn't request
    /// permission to show alerts. Headless and other hosts ignore the request.
    public mutating func registerRemoteNotifications() {
        runtimeActions["registerRemoteNotifications"] = true
    }

    internal var requestsRemoteNotifications: Bool {
        runtimeActions["registerRemoteNotifications"] as? Bool == true
    }
}

internal struct IncomingRemoteNotification: Sendable {
    let userInfoJSON: String
    let completion: RemoteNotificationCompletion
}

/// Buffer until initial views have registered. Once settled, a missing
/// listener rejects new items immediately. A later embedded view can listen
/// again without inheriting old deliveries. No callback runs under a lock.
internal final class RemoteNotificationChannel<Item: Sendable>: @unchecked Sendable {
    typealias Sink = @Sendable (Item) -> Void
    private let lock = NSLock()
    private var buffering = true
    private var pending: [Item] = []
    private var listeners: [(id: UInt64, sink: Sink)] = []
    private var nextID: UInt64 = 0

    final class Listening {
        private let channel: RemoteNotificationChannel
        private let id: UInt64
        init(_ channel: RemoteNotificationChannel, id: UInt64) {
            self.channel = channel
            self.id = id
        }
        deinit { channel.remove(id) }
    }

    private func remove(_ id: UInt64) {
        let removed = lock.withLock { () -> Sink? in
            guard let index = listeners.firstIndex(where: { $0.id == id }) else { return nil }
            return listeners.remove(at: index).sink
        }
        withExtendedLifetime(removed) {}
    }

    func listen(_ sink: @escaping Sink) -> Listening {
        let (id, saved) = lock.withLock {
            nextID &+= 1
            listeners.append((nextID, sink))
            buffering = false
            let initial = pending
            pending = []
            return (nextID, initial)
        }
        for item in saved { sink(item) }
        return Listening(self, id: id)
    }

    func settle() {
        let discarded = lock.withLock {
            buffering = false
            let retained = pending
            pending = []
            return retained
        }
        // Releasing an unhandled push can synchronously invoke a completion
        // that attempts to submit another event.
        withExtendedLifetime(discarded) {}
    }

    @discardableResult
    func receive(_ item: Item) -> Bool {
        let (accepted, sink) = lock.withLock { () -> (Bool, Sink?) in
            if buffering {
                pending.append(item)
                return (true, nil)
            }
            return (!listeners.isEmpty, listeners.first?.sink)
        }
        sink?(item)
        return accepted
    }
}

internal final class RemoteNotificationInbox: Sendable {
    static let shared = RemoteNotificationInbox()
    let tokens = RemoteNotificationChannel<RemoteNotificationToken>()
    let notifications = RemoteNotificationChannel<IncomingRemoteNotification>()

    func settle() {
        tokens.settle()
        notifications.settle()
    }
}

private final class RemoteNotificationQueue: @unchecked Sendable {
    typealias Batch = (tokens: [RemoteNotificationToken], notifications: [IncomingRemoteNotification])
    private let lock = NSLock()
    private var pending: Batch = ([], [])
    private var closed = false
    private let wake: @Sendable () -> Void

    init(wake: @escaping @Sendable () -> Void) { self.wake = wake }

    var hasPending: Bool { lock.withLock { !pending.tokens.isEmpty || !pending.notifications.isEmpty } }

    func enqueue(_ add: (inout Batch) -> Void) {
        let accepted = lock.withLock {
            guard !closed else { return false }
            add(&pending)
            return true
        }
        if accepted { wake() }
    }

    func take(close: Bool = false) -> Batch {
        lock.withLock {
            if close { closed = true }
            let batch = pending
            pending = ([], [])
            return batch
        }
    }
}

internal final class RemoteNotificationHost<State> {
    private let queue: RemoteNotificationQueue
    private let onToken: ((inout State, RemoteNotificationToken, inout Tx) -> Void)?
    private let onNotification: ((inout State, String, RemoteNotificationCompletion, inout Tx) -> Void)?
    private var tokens: RemoteNotificationChannel<RemoteNotificationToken>.Listening?
    private var notifications: RemoteNotificationChannel<IncomingRemoteNotification>.Listening?

    init(_ app: App<State>, inbox: RemoteNotificationInbox = .shared, wake: @escaping @Sendable () -> Void) {
        let events = RemoteNotificationQueue(wake: wake)
        queue = events
        onToken = app.onRemoteNotificationTokenHook
        onNotification = app.onRemoteNotificationHook
        if onToken != nil {
            tokens = inbox.tokens.listen { token in events.enqueue { $0.tokens.append(token) } }
        }
        if onNotification != nil {
            notifications = inbox.notifications.listen { push in events.enqueue { $0.notifications.append(push) } }
        }
    }

    var hasPending: Bool { queue.hasPending }

    @discardableResult
    func drain(_ runtime: Runtime<State>, at now: Double? = nil) -> Bool {
        let batch = queue.take()
        if let onToken {
            for token in batch.tokens { runtime.update(at: now) { state, tx in onToken(&state, token, &tx) } }
        }
        if let onNotification {
            for note in batch.notifications {
                runtime.update(at: now) { state, tx in onNotification(&state, note.userInfoJSON, note.completion, &tx) }
            }
        }
        return !batch.tokens.isEmpty || !batch.notifications.isEmpty
    }

    func shutdown() {
        tokens = nil
        notifications = nil
        _ = queue.take(close: true)
    }

    deinit { shutdown() }
}

/// Forward UIApplicationDelegate callbacks here when embedding a Rune view.
/// A RuneIOSAppDelegate subclass forwards the three callbacks automatically.
public enum IOSRemoteNotifications {
    public static func registerRemoteNotifications() {
        #if os(iOS)
        if Thread.isMainThread {
            MainActor.assumeIsolated { UIApplication.shared.registerForRemoteNotifications() }
        } else {
            Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
        }
        #endif
    }

    @discardableResult
    public static func handleRemoteNotificationToken(_ token: RemoteNotificationToken) -> Bool {
        #if os(iOS)
        return RemoteNotificationInbox.shared.tokens.receive(token)
        #else
        return false
        #endif
    }

    @discardableResult
    public static func handleRemoteNotification(
        _ userInfoJSON: String, completion: @escaping @Sendable (RemoteNotificationFetchResult) -> Void
    ) -> Bool {
        #if os(iOS)
        return RemoteNotificationInbox.shared.notifications.receive(IncomingRemoteNotification(
            userInfoJSON: userInfoJSON, completion: RemoteNotificationCompletion(completion)
        ))
        #else
        completion(.noData)
        return false
        #endif
    }

    static func payloadJSON(_ data: Data) -> String {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// JSON-compatible APNs values pass through. Custom values from host
    /// applications are converted to descriptions with a bounded depth.
    public static func payloadJSON(_ userInfo: [AnyHashable: Any]) -> String {
        func normalized(_ item: Any, depth: Int) -> Any {
            guard depth < 32 else { return NSNull() }
            if item is NSNull || item is String { return item }
            if let number = item as? NSNumber { return number.doubleValue.isFinite ? number : NSNull() }
            if let array = item as? [Any] { return array.map { normalized($0, depth: depth + 1) } }
            if let map = item as? [AnyHashable: Any] {
                var result: [String: Any] = [:]
                for (key, value) in map {
                    result[String(describing: key.base)] = normalized(value, depth: depth + 1)
                }
                return result
            }
            return String(describing: item)
        }
        let object: Any = JSONSerialization.isValidJSONObject(userInfo) ? userInfo : normalized(userInfo, depth: 0)
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return payloadJSON(data)
    }
}

#if os(iOS)
extension IOSRemoteNotifications {
    /// The only ABI-specific state captured by a Sendable completion. UIKit
    /// receives the result and releases its completion block on the main actor.
    private final class UIKitCompletion: @unchecked Sendable {
        let body: (UIBackgroundFetchResult) -> Void
        init(_ body: @escaping (UIBackgroundFetchResult) -> Void) { self.body = body }
        func finish(_ result: RemoteNotificationFetchResult) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    switch result {
                    case .newData: body(.newData)
                    case .noData: body(.noData)
                    case .failed: body(.failed)
                    }
                }
            } else {
                DispatchQueue.main.async { [self] in finish(result) }
            }
        }
    }

    @MainActor @discardableResult
    public static func handleRemoteNotification(
        _ userInfo: [AnyHashable: Any], completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) -> Bool {
        let relay = UIKitCompletion(completionHandler)
        return handleRemoteNotification(payloadJSON(userInfo)) { relay.finish($0) }
    }
}

@MainActor
open class RuneIOSAppDelegate: UIResponder, UIApplicationDelegate {
    open override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        IOSNativeMenu.build(builder)
    }

    open override func validate(_ command: UICommand) {
        if !IOSNativeMenu.validate(command) { super.validate(command) }
    }

    open override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == IOSNativeMenu.action { return IOSNativeMenu.canPerform(sender: sender) }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc(runeMenuCommand:) open func performRuneMenuCommand(_ sender: UICommand) {
        IOSNativeMenu.perform(sender: sender)
    }

    open func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        IOSRemoteNotifications.handleRemoteNotificationToken(.success(Array(token)))
    }

    open func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        IOSRemoteNotifications.handleRemoteNotificationToken(.failure(RemoteNotificationError(error.localizedDescription)))
    }

    open func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                          fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        IOSRemoteNotifications.handleRemoteNotification(userInfo, completionHandler: completionHandler)
    }
}
#endif
