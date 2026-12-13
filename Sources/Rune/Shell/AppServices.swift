import Foundation

/// Input copied synchronously from an NSServices pasteboard or supplied by a
/// tooling script. URLs retain their original text. Files are local file URLs.
public struct ServiceInput: Sendable, Equatable {
    public var text: String?
    public var urls: [String]
    public var files: [URL]
    public var image: [UInt8]?
    public var userData: String?

    public init(text: String? = nil, urls: [String] = [], files: [URL] = [], image: [UInt8]? = nil,
                userData: String? = nil) {
        self.text = text
        self.urls = urls
        self.files = files
        self.image = image
        self.userData = userData
    }
}

struct ServiceRequest: Sendable, Equatable {
    let message: String
    let input: ServiceInput
}

func isValidServiceMessage(_ message: String) -> Bool {
    let bytes = message.utf8
    func initial(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || byte == 95
    }
    guard bytes.count <= 256, let first = bytes.first, initial(first) else { return false }
    return bytes.dropFirst().allSatisfy { initial($0) || (48...57).contains($0) }
}

struct ServiceHandlers<State> {
    typealias Handler = (inout State, ServiceInput, inout Tx) -> Void
    private var entries: [(message: String, handler: Handler)] = []

    var messages: [String] { entries.map(\.message) }
    subscript(_ message: String) -> Handler? { entries.first { $0.message == message }?.handler }

    mutating func insert(_ message: String, handler: @escaping Handler) {
        guard isValidServiceMessage(message) else { return }
        if let index = entries.firstIndex(where: { $0.message == message }) {
            entries[index].handler = handler
        } else {
            entries.append((message, handler))
        }
    }

    func messages(including windows: [AnyWindowSpec]) -> [String] {
        var all = messages
        var seen = Set(all)
        for window in windows {
            for message in window.serviceMessages where seen.insert(message).inserted { all.append(message) }
        }
        return all
    }
}

extension App {
    /// Register the selector stem from an Info.plist NSServices entry.
    /// Reusing a message replaces its handler. Headless scripts can invoke
    /// the same callback on every platform without a system registration.
    public func onService(_ message: String, _ handler: @escaping (inout State, ServiceInput, inout Tx) -> Void) -> Self {
        var copy = self
        copy.serviceHandlers.insert(message, handler: handler)
        return copy
    }

    var serviceMessages: [String] { serviceHandlers.messages(including: childWindows) }
}

extension AppWindowSpec {
    public func onService(_ message: String, _ handler: @escaping (inout State, ServiceInput, inout Tx) -> Void) -> Self {
        var copy = self
        copy.serviceHandlers.insert(message, handler: handler)
        return copy
    }

    var serviceMessages: [String] { serviceHandlers.messages(including: childWindows) }
}

extension Runtime {
    @discardableResult
    public func dispatchService(_ message: String, input: ServiceInput, at now: Double? = nil) -> Bool {
        guard let handler = serviceHandlers[message] else { return false }
        update(at: now) { state, tx in handler(&state, input, &tx) }
        return true
    }

    @MainActor
    func listenForServices(shared: AppShared<State>?, glue: any ServiceGlue, inbox: ServiceInbox = .shared) {
        serviceListening = nil
        guard let shared, !serviceHandlers.messages.isEmpty else { return }
        let id = runtimeId
        serviceListening = inbox.listen(serviceHandlers.messages, glue: glue) { [weak shared] request in
            shared?.enqueueHotAction { runtime, now in
                guard runtime.runtimeId == id, runtime.serviceListening != nil else { return }
                runtime.dispatchService(request.message, input: request.input, at: now)
            }
        }
    }
}

/// Registration occurs on AppKit's main actor. Delivery can arrive while
/// registration runs, so glue calls and listener callbacks stay outside the
/// inbox lock.
@MainActor
protocol ServiceGlue {
    func handledElsewhere() -> Bool
    func install(_ messages: [String]) -> Bool
    func remove()
}

final class ServiceListening: Sendable {
    private let inbox: ServiceInbox
    private let id: UInt64
    fileprivate init(inbox: ServiceInbox, id: UInt64) {
        self.inbox = inbox
        self.id = id
    }
    deinit { inbox.stop(id) }
}

/// Buffer up to 64 cold-launch invocations and route each to the first
/// listening window for its selector. Dropping a listener enables failover.
final class ServiceInbox: @unchecked Sendable {
    static let shared = ServiceInbox()
    typealias Sink = @Sendable (ServiceRequest) -> Void

    private enum Phase { case unprepared, launch, listening, closed }
    private struct Listener {
        let id: UInt64
        let messages: Set<String>
        let sink: Sink
    }
    private let lock = NSLock()
    private var phase = Phase.unprepared
    private var launching = true
    private var next: UInt64 = 0
    private var buffered: [ServiceRequest] = []
    private var listeners: [Listener] = []

    private func valid(_ messages: [String]) -> [String] {
        var seen = Set<String>()
        return messages.filter { isValidServiceMessage($0) && seen.insert($0).inserted }
    }

    @MainActor
    func prepare(_ messages: [String], glue: any ServiceGlue) {
        let valid = valid(messages)
        let initial = lock.withLock { phase }
        guard !valid.isEmpty, initial != .closed else { return }
        if initial == .unprepared && glue.handledElsewhere() { return }
        if glue.install(valid) {
            lock.withLock { if phase == .unprepared { phase = .launch } }
        }
    }

    @MainActor
    func listen(_ messages: [String], glue: any ServiceGlue, sink: @escaping Sink) -> ServiceListening? {
        let valid = valid(messages)
        guard !valid.isEmpty, glue.install(valid) else { return nil }
        let names = Set(valid)
        let (id, matched): (UInt64, [ServiceRequest]) = lock.withLock {
            let id = next
            next &+= 1
            if phase == .closed { launching = false }
            phase = .listening
            let matched = buffered.filter { names.contains($0.message) }
            buffered.removeAll { names.contains($0.message) }
            if buffered.isEmpty { buffered = [] }
            listeners.append(.init(id: id, messages: names, sink: sink))
            return (id, matched)
        }
        for request in matched { sink(request) }
        return ServiceListening(inbox: self, id: id)
    }

    fileprivate func stop(_ id: UInt64) {
        // Retain the removed sink until after unlocking in case a captured
        // listener is released along with it.
        let removed: Listener? = lock.withLock {
            guard let index = listeners.firstIndex(where: { $0.id == id }) else { return nil }
            return listeners.remove(at: index)
        }
        withExtendedLifetime(removed) {}
    }

    @MainActor
    func settle(glue: any ServiceGlue) {
        let remove = lock.withLock {
            buffered = []
            launching = false
            guard listeners.isEmpty else { return false }
            let active = phase == .launch || phase == .listening
            phase = .closed
            return active
        }
        if remove { glue.remove() }
    }

    @MainActor
    func shutdown(glue: any ServiceGlue) {
        let (active, removed): (Bool, [Listener]) = lock.withLock {
            let active = phase == .launch || phase == .listening
            let removed = listeners
            phase = .unprepared
            launching = true
            buffered = []
            listeners = []
            return (active, removed)
        }
        withExtendedLifetime(removed) {}
        if active { glue.remove() }
    }

    @discardableResult
    func receive(_ request: ServiceRequest) -> Bool {
        guard isValidServiceMessage(request.message) else { return false }
        let result: (accepted: Bool, sink: Sink?) = lock.withLock {
            if let listener = listeners.first(where: { $0.messages.contains(request.message) }) {
                return (true, listener.sink)
            }
            guard launching, phase != .closed, buffered.count < 64 else { return (false, nil) }
            buffered.append(request)
            return (true, nil)
        }
        result.sink?(request)
        return result.accepted
    }
}
