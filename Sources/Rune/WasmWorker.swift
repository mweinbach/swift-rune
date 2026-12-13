import Foundation

/// A browser worker hosting a separately built, zero-import WebAssembly
/// guest. Construction is lazy. Its first request fetches or starts the guest.
/// Use this object from the browser reactor and retain it while work is pending.
/// Dropping or terminating it completes outstanding requests with .disposed.
public final class WasmWorker {
    public typealias Completion = (Result<[UInt8], WasmWorkerError>) -> Void
    private struct Job {
        let bytes: [UInt8]
        let finish: Completion
    }

    private typealias Machine = WasmWorkerMachine<Job>
    private let bridge: WasmWorkerBridge
    private let id: UInt32
    private let url: String?
    private var module: [UInt8]?
    private var machine: Machine
    private var waker: Waker?

    public var config: WasmWorkerConfig { machine.config }
    public var status: WasmWorkerStatus { machine.status }
    public var pendingCount: Int { machine.pendingCount }

    #if os(WASI)
    public convenience init(url: String, config: WasmWorkerConfig = .init()) throws(WasmWorkerError) {
        try self.init(url: url, config: config, bridge: .reactor)
    }

    public convenience init(bytes: [UInt8], config: WasmWorkerConfig = .init()) throws(WasmWorkerError) {
        try self.init(bytes: bytes, config: config, bridge: .reactor)
    }

    public static func fromURL(
        _ url: String, config: WasmWorkerConfig = .init()
    ) throws(WasmWorkerError) -> WasmWorker {
        try WasmWorker(url: url, config: config)
    }

    public static func fromBytes(
        _ bytes: [UInt8], config: WasmWorkerConfig = .init()
    ) throws(WasmWorkerError) -> WasmWorker {
        try WasmWorker(bytes: bytes, config: config)
    }
    #endif

    init(url: String, config: WasmWorkerConfig = .init(), bridge: WasmWorkerBridge) throws(WasmWorkerError) {
        try config.validate()
        self.url = try WasmWorkerConfig.validateModuleURL(url)
        self.bridge = bridge
        machine = Machine(config: config, lazy: true)
        id = try bridge.allocate()
        bridge.register(self, id: id)
    }

    init(bytes: [UInt8], config: WasmWorkerConfig = .init(), bridge: WasmWorkerBridge) throws(WasmWorkerError) {
        try config.validate()
        try config.validateWasmBytes(bytes)
        self.url = nil
        self.module = bytes
        self.bridge = bridge
        machine = Machine(config: config, lazy: false)
        id = try bridge.allocate()
        bridge.register(self, id: id)
    }

    deinit { terminate() }

    public func setWaker(_ value: Waker) { waker = value }

    /// Admission failures throw synchronously without scheduling a callback.
    /// Every accepted request invokes its callback exactly once.
    public func request(_ payload: [UInt8], onComplete: @escaping Completion) throws(WasmWorkerError) {
        try machine.checkAdmit(payload.count)
        drive(.enqueue(Job(bytes: payload, finish: onComplete), inputLength: payload.count))
    }

    public func terminate() {
        guard status != .disposed else { return }
        drive(.dispose)
    }

    /// Check the transport cap before copying from the shared reactor buffer.
    func accepts(_ kind: WasmWorkerBridge.Event, length: Int) -> Bool {
        guard length > 0 else { return false }
        switch kind {
        case .fetched: return length <= config.maxWasmBytes
        case .reply, .fatalReply: return length - WasmWorkerWire.headerBytes <= config.maxOutputBytes
        default: return false
        }
    }

    func receive(_ event: WasmWorkerBridge.Event, token: UInt32, bytes: [UInt8]?) {
        switch event {
        case .fetched:
            guard case .fetching(let expected) = machine.state, expected == token else { return }
            if let bytes, (try? config.validateWasmBytes(bytes)) != nil {
                module = bytes
                drive(.moduleFetched(token, ok: true))
            } else {
                drive(.moduleFetched(token, ok: false))
            }
        case .ready: drive(.ready(token))
        case .spawnFailed: drive(.spawnFailed(token))
        case .initFailed: drive(.initFailed(token))
        case .crashed: drive(.crashed(token))
        case .postFailed: drive(.postFailed(token))
        case .reply, .fatalReply: drive(.reply(token, frame: bytes ?? [], fatal: event == .fatalReply))
        case .due: drive(.due(token))
        }
    }

    private func drive(_ event: Machine.Event) {
        let effects = machine.step(event, now: bridge.now())
        let disposing: Bool
        if case .dispose = event {
            disposing = true
            bridge.release(id)
            module = nil
        } else {
            disposing = false
        }
        for effect in effects {
            // Completion may synchronously terminate this host. Suppress
            // any remaining post/spawn and fail the undelivered callbacks.
            if case .complete(let job, let result) = effect {
                if status == .ready { bridge.send(.cancelTimer, id) }
                job.finish(status == .disposed ? .failure(.disposed) : result)
                waker?.wake()
                continue
            }
            if disposing || status == .disposed { continue }
            run(effect)
        }
    }

    private func run(_ effect: Machine.Effect) {
        switch effect {
        case .fetchModule(let attempt):
            guard let url else { return drive(.moduleFetched(attempt, ok: false)) }
            bridge.send(.fetch, id, attempt, UInt32(config.maxWasmBytes), config.fetchTimeoutMS, payload: Array(url.utf8))
        case .abortFetch(let attempt):
            bridge.send(.abort, id, attempt)
        case .spawn(let worker):
            guard let module else { return drive(.spawnFailed(worker)) }
            let names = config.exports.names.joined(separator: "\0")
            bridge.send(
                .spawn, id, worker, UInt32(config.maxInputBytes), UInt32(config.maxOutputBytes),
                metadata: Array(names.utf8), payload: module
            )
        case .kill(let worker):
            bridge.send(.kill, id, worker)
        case .post(let worker, let request, let job):
            guard let frame = try? WasmWorkerWire.encodeRequestFrame(
                requestID: request, payload: job.bytes, maxInputBytes: config.maxInputBytes
            ) else { return drive(.postFailed(request)) }
            bridge.send(.post, id, request, worker, payload: frame)
        case .timer(let attempt, let deadline):
            let worker: UInt32
            switch machine.state {
            case .busy(let id, _, let token, _) where token == attempt: worker = id
            case .starting(let id, _) where id == attempt: worker = id
            case .backoff(let id, _) where id == attempt: worker = 0
            default: return
            }
            bridge.send(.timer, id, attempt, 0, worker, deadline: deadline)
        case .complete:
            break
        }
    }
}
