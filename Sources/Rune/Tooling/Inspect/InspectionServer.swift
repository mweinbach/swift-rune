#if !os(WASI)
import Foundation

/// The host can transfer a reply to a frame wait, encoder or capture worker.
/// Resolve exactly once, including a shutdown reply when a job is dropped.
final class InspectionReply: @unchecked Sendable {
    private let lock = NSLock()
    private let id: InspectionID?
    private var complete: (@Sendable (Data?) -> Void)?

    init(id: InspectionID?, complete: @escaping @Sendable (Data?) -> Void) {
        self.id = id
        self.complete = complete
    }

    var expectsResponse: Bool { id != nil }

    private func finish(_ line: (InspectionID) -> Data) {
        let send = lock.withLock {
            let callback = complete
            complete = nil
            return callback
        }
        send?(id.map(line))
    }

    func success(_ result: Any) {
        finish { InspectionWire.success(id: $0, result: result) }
    }

    func failure(_ code: InspectionErrorCode, _ message: String, data: Any? = nil) {
        finish { InspectionWire.failure(id: $0, code: code, message: message, data: data) }
    }

    deinit { failure(.shutdown, "inspector server disconnected") }
}

struct InspectionIncoming: Sendable {
    let request: InspectionRequest
    let reply: InspectionReply
}

/// A one-shot response channel. No UI state crosses into the socket worker.
final class InspectionResponse: @unchecked Sendable {
    private let condition = NSCondition()
    private var line: Data?

    func resolve(_ bytes: Data) {
        condition.lock()
        if line == nil { line = bytes }
        condition.broadcast()
        condition.unlock()
    }

    func wait() -> Data {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let line { return line }
            condition.wait()
        }
    }
}

/// Shared queue for all connection workers. Credits are released on reply,
/// not on dequeue, so a client cannot fill the queue with delayed jobs.
final class InspectionMailbox: @unchecked Sendable {
    typealias Contract = RuneInspectionProtocol
    private struct Slot: Sendable {
        let client: UInt64
        let response: InspectionResponse?
        let id: InspectionID?
    }

    private let lock = NSLock()
    private let wake: Waker
    private var active: Set<UInt64> = []
    private var next: UInt64 = 0
    private var pending: [InspectionIncoming] = []
    private var inflight: [UInt64: Slot] = [:]
    private var idleDisconnect = false
    private var closed = false

    init(wake: Waker) { self.wake = wake }
    var stopped: Bool { lock.withLock { closed } }
    var hasPending: Bool { lock.withLock { !pending.isEmpty } }
    var inflightCount: Int { lock.withLock { inflight.count } }

    func connected() -> UInt64? {
        lock.withLock {
            guard !closed && active.count < Contract.maxClients else { return nil }
            next &+= 1
            active.insert(next)
            return next
        }
    }

    func disconnected(_ client: UInt64) {
        let idle = lock.withLock {
            guard active.remove(client) != nil, active.isEmpty else { return false }
            idleDisconnect = true
            return true
        }
        if idle { wake.wake() }
    }

    func takeIdleDisconnect() -> Bool {
        lock.withLock {
            let pending = idleDisconnect
            idleDisconnect = false
            return pending
        }
    }

    func submit(_ request: InspectionRequest, from client: UInt64) -> InspectionResponse? {
        if request.id == nil, case .wait = request.method { return nil }
        let response = request.id.map { _ in InspectionResponse() }
        let error: InspectionFailure? = lock.withLock {
            guard !closed && active.contains(client) else {
                return InspectionFailure("inspector socket shutting down", code: .shutdown)
            }
            guard pending.count < Contract.maxPendingRequests, inflight.count < Contract.maxInflightGlobal,
                  inflight.values.lazy.filter({ $0.client == client }).count < Contract.maxInflightPerClient else {
                return InspectionFailure("too many in-flight inspector requests", code: .overloaded)
            }
            next &+= 1
            let token = next
            inflight[token] = Slot(client: client, response: response, id: request.id)
            let reply = InspectionReply(id: request.id) { [weak self] line in
                guard let self else { return }
                let slot = self.lock.withLock { self.inflight.removeValue(forKey: token) }
                if let line { slot?.response?.resolve(line) }
            }
            pending.append(.init(request: request, reply: reply))
            return nil
        }
        if let error {
            if let id = request.id {
                response?.resolve(InspectionWire.failure(id: id, code: error.code, message: error.message))
            }
        } else {
            wake.wake()
        }
        return response
    }

    func take(_ limit: Int = Contract.maxPendingRequests) -> [InspectionIncoming] {
        lock.withLock {
            let count = min(max(limit, 0), pending.count)
            let output = Array(pending.prefix(count))
            pending.removeFirst(count)
            return output
        }
    }

    func shutdown() {
        let (jobs, slots): ([InspectionIncoming], [UInt64: Slot]) = lock.withLock {
            closed = true
            let queued = pending, held = inflight
            pending = []
            inflight = [:]
            active.removeAll()
            return (queued, held)
        }
        for item in slots.values {
            if let id = item.id {
                item.response?.resolve(InspectionWire.failure(id: id, code: .shutdown, message: "inspector socket shutting down"))
            }
        }
        withExtendedLifetime(jobs) {}
    }

    deinit { shutdown() }
}

protocol InspectionListener: AnyObject, Sendable {
    func shutdown()
}

final class InspectionServer {
    let mailbox: InspectionMailbox
    let stdin: Bool
    private let listener: (any InspectionListener)?
    let boundEndpoint: MobileInspectionEndpoint?

    init(endpoint: MobileInspectionEndpoint, wake: Waker) throws {
        #if !DEBUG && !RUNE_TOOLING && !RUNE_HOT
        throw InspectionFailure("mobile inspection requires Rune developer tooling")
        #elseif os(Windows)
        mailbox = InspectionMailbox(wake: wake)
        stdin = false
        let socket = try InspectionWindowsLoopback(endpoint: endpoint, mailbox: mailbox)
        boundEndpoint = socket.boundEndpoint
        listener = socket
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        mailbox = InspectionMailbox(wake: wake)
        stdin = false
        let socket = try InspectionUnixListener(endpoint: endpoint, mailbox: mailbox)
        boundEndpoint = socket.boundEndpoint
        listener = socket
        #else
        throw InspectionFailure("mobile listener requires Unix sockets")
        #endif
    }

    init(path: String, wake: Waker) throws {
        let mailbox = InspectionMailbox(wake: wake)
        self.mailbox = mailbox
        boundEndpoint = nil
        stdin = path == "stdin"
        if stdin {
            listener = nil
            InspectionConnection.startStandardInput(mailbox: mailbox)
        } else {
            #if os(Windows)
            listener = try InspectionPipeListener(path: path, mailbox: mailbox)
            #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
            listener = try InspectionUnixListener(path: path, mailbox: mailbox)
            #else
            throw InspectionFailure("--inspect-socket requires a Unix domain socket or Windows named pipe")
            #endif
        }
    }

    func shutdown() {
        mailbox.shutdown()
        listener?.shutdown()
    }

    deinit { shutdown() }
}
#endif
