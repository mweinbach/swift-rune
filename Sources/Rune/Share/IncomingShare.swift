import Foundation

/// A single inbound system share. The MIME hint describes the whole offer.
/// A document is opened only if the application reads its file handle.
public struct SharedContent: Sendable {
    public var text: String?
    public var subject: String?
    public var html: String?
    public var files: [RuneFileHandle]
    public var mime: String?

    public init(text: String? = nil, subject: String? = nil, html: String? = nil,
                files: [RuneFileHandle] = [], mime: String? = nil) {
        self.text = text.flatMap(Self.normalized)
        self.subject = subject.flatMap(Self.normalized)
        self.html = html.flatMap(Self.normalized)
        self.files = files
        self.mime = mime.flatMap(Self.normalized)
    }

    public static func new() -> Self { Self() }
    private static func normalized(_ value: String) -> String? { value.isEmpty ? nil : value }
    public var isEmpty: Bool {
        text?.isEmpty != false && subject?.isEmpty != false && html?.isEmpty != false && files.isEmpty
    }
    public consuming func withText(_ value: String) -> Self { text = Self.normalized(value); return self }
    public consuming func withSubject(_ value: String) -> Self { subject = Self.normalized(value); return self }
    public consuming func withHTML(_ value: String) -> Self { html = Self.normalized(value); return self }
    public consuming func withMIME(_ value: String) -> Self { mime = Self.normalized(value); return self }
    public consuming func withFile(_ file: RuneFileHandle) -> Self { files.append(file); return self }
    public consuming func withFiles<S: Sequence>(_ more: S) -> Self where S.Element == RuneFileHandle {
        files.append(contentsOf: more)
        return self
    }
}

public typealias IncomingShareHandler<State> = (inout State, SharedContent, inout Tx) -> Void

public extension App {
    /// Registers a consumer for shares directed to this app by the OS.
    func onShare(_ body: @escaping IncomingShareHandler<State>) -> Self {
        var app = self
        app.onShareHook = body
        return app
    }
}

public extension AppWindowSpec {
    func onShare(_ body: @escaping IncomingShareHandler<State>) -> Self {
        var spec = self
        spec.onShareHook = body
        return spec
    }
}

public extension Runtime {
    @discardableResult
    func dispatchShare(_ content: SharedContent, at now: Double? = nil) -> Bool {
        guard !content.isEmpty, let hook = onShare else { return false }
        update(at: now) { s, tx in hook(&s, content, &tx) }
        return true
    }
}

/// Per-host startup buffering. On warm delivery the oldest live listener
/// receives a share. Its cancellation transfers ownership to the next one.
public final class IncomingShareInbox: @unchecked Sendable {
    public typealias Sink = @Sendable (SharedContent) -> Void
    private let lock = NSLock()
    private var startup = true
    private var closed = false
    private var nextID: UInt64 = 0
    private var pending: [SharedContent] = []
    private var listeners: [(id: UInt64, sink: Sink)] = []

    public init() {}

    public final class Listening: Sendable {
        private let inbox: IncomingShareInbox
        private let id: UInt64
        fileprivate init(inbox: IncomingShareInbox, id: UInt64) { self.inbox = inbox; self.id = id }
        public func cancel() { inbox.remove(id) }
        deinit { cancel() }
    }

    public func prepare() {
        lock.withLock {
            if listeners.isEmpty { startup = true; closed = false }
        }
    }

    public func settle() {
        let abandoned = lock.withLock { () -> [SharedContent] in
            startup = false
            closed = listeners.isEmpty
            let old = pending
            pending = []
            return old
        }
        withExtendedLifetime(abandoned) {}
    }

    public func listen(_ sink: @escaping Sink) -> Listening? {
        lock.lock()
        guard !closed else { lock.unlock(); return nil }
        nextID &+= 1
        let id = nextID
        listeners.append((id, sink))
        startup = false
        let buffered = pending
        pending = []
        lock.unlock()
        for value in buffered { sink(value) }
        return Listening(inbox: self, id: id)
    }

    func listen<State>(shared: AppShared<State>, hook: IncomingShareHandler<State>?) -> Listening? {
        guard hook != nil else { return nil }
        return listen { [weak shared] content in shared?.pushShare(content) }
    }

    @discardableResult public func tryReceive(_ content: SharedContent) -> Bool {
        guard !content.isEmpty else { return false }
        lock.lock()
        if startup { pending.append(content); lock.unlock(); return true }
        let sink = listeners.first?.sink
        lock.unlock()
        guard let sink else { return false }
        sink(content)
        return true
    }

    private func remove(_ id: UInt64) {
        let removed = lock.withLock { () -> Sink? in
            guard let i = listeners.firstIndex(where: { $0.id == id }) else { return nil }
            return listeners.remove(at: i).sink
        }
        withExtendedLifetime(removed) {}
    }
}
