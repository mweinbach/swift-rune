import Foundation

/// Per-reactor command transport. IDs are local to one page. Each live host
/// has a separate worker, fetch and timer. A weak registry lets a host's
/// deinitializer tear those resources down while requests are in flight.
final class WasmWorkerBridge {
    enum Kind: UInt32 { case fetch = 1, abort, spawn, kill, post, timer, release, cancelTimer }
    enum Event: Int32 { case fetched = 1, ready, spawnFailed, initFailed, crashed, postFailed, reply, fatalReply, due }

    struct Command {
        let kind: Kind
        let host: UInt32
        let token: UInt32
        let arg1: UInt32
        let arg2: UInt32
        let metadata: [UInt8]
        let payload: [UInt8]
        let deadline: Double?

        var byteCount: Int { 24 + metadata.count + payload.count }

        func write(_ buffer: UnsafeMutableRawBufferPointer, now: Double) {
            let first = deadline.map { UInt32(min(Double(Int32.max), max(0, ($0 - now).rounded(.up)))) } ?? arg1
            let fields = [kind.rawValue, host, token, first, arg2, UInt32(metadata.count)]
            for (i, word) in fields.enumerated() {
                buffer.storeBytes(of: word.littleEndian, toByteOffset: i * 4, as: UInt32.self)
            }
            if !metadata.isEmpty { buffer[24...].copyBytes(from: metadata) }
            if !payload.isEmpty { buffer[(24 + metadata.count)...].copyBytes(from: payload) }
        }
    }

    private struct WeakHost {
        weak var value: WasmWorker?
    }

    let now: () -> Double
    private let wake: () -> Void
    private var closing = false
    private var sequence: UInt32 = 0
    private var hosts: [UInt32: WeakHost] = [:]
    private var commands = QueueDeque<Command>()

    init(now: @escaping () -> Double, wake: @escaping () -> Void = {}) {
        self.now = now
        self.wake = wake
    }

    func allocate() throws(WasmWorkerError) -> UInt32 {
        guard !closing else { throw .disposed }
        repeat { sequence &+= 1 } while sequence == 0 || hosts[sequence] != nil
        return sequence
    }

    func register(_ host: WasmWorker, id: UInt32) { hosts[id] = WeakHost(value: host) }
    func host(_ id: UInt32) -> WasmWorker? { hosts[id]?.value }

    func release(_ id: UInt32) {
        hosts[id] = nil
        send(.release, id)
    }

    func send(
        _ kind: Kind, _ id: UInt32, _ token: UInt32 = 0, _ arg1: UInt32 = 0, _ arg2: UInt32 = 0,
        metadata: [UInt8] = [], payload: [UInt8] = [], deadline: Double? = nil
    ) {
        guard !closing else { return }
        commands.pushBack(.init(
            kind: kind, host: id, token: token, arg1: arg1, arg2: arg2,
            metadata: metadata, payload: payload, deadline: deadline
        ))
        wake()
    }

    func next() -> Command? {
        while let request = commands.popFront() {
            if request.kind == .release || host(request.host) != nil { return request }
        }
        return nil
    }

    func dispose() {
        guard !closing else { return }
        closing = true
        let live = hosts.values.compactMap(\.value)
        for host in live { host.terminate() }
        commands.removeAll()
        hosts.removeAll()
        closing = false
    }
}

#if os(WASI)
extension WasmWorkerBridge {
    // JavaScript services the queue on the same single-threaded reactor that
    // owns the host. App callbacks may run outside MainActor annotations.
    nonisolated(unsafe) static let reactor = WasmWorkerBridge(
        now: { ProcessInfo.processInfo.systemUptime * 1000 },
        wake: { WASIEventLoop.wakeApp() }
    )
}

@MainActor @_cdecl("rune_web_worker_next")
public func runeWebWorkerNext() -> Int {
    let bridge = WasmWorkerBridge.reactor
    guard let request = bridge.next() else { return 0 }
    return RuneWebServiceBuffer.write(request.byteCount) { request.write($0, now: bridge.now()) }
}

@MainActor @_cdecl("rune_web_worker_event")
public func runeWebWorkerEvent(_ hostID: UInt32, _ code: Int32, _ token: UInt32, _ length: Int) {
    guard let event = WasmWorkerBridge.Event(rawValue: code),
          let worker = WasmWorkerBridge.reactor.host(hostID) else { return }
    let bytes = worker.accepts(event, length: length) ? RuneWebServiceBuffer.read(length) : nil
    let before = worker.pendingCount
    worker.receive(event, token: token, bytes: bytes)
    if worker.pendingCount < before { RuneWebServiceBuffer.requestPaint() }
}

@MainActor @_cdecl("rune_web_worker_dispose")
public func runeWebWorkerDispose() {
    WasmWorkerBridge.reactor.dispose()
}
#endif
