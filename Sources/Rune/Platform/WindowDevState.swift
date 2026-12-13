#if os(macOS) || os(Linux) || os(Windows)
import Foundation

/// One keyed snapshot per launch. Desktop callbacks touch the model
/// only while draining the queue on the window event thread.
@MainActor
final class WindowDevState {
    typealias Entries = [(key: String, payload: [UInt8])]

    private let path: URL
    private let address: (host: String, port: UInt16)?
    private var entries: [TextUTF8Key: [UInt8]]
    private var bridge: DevStateDesktopBridge?
    private var queue: Triggers?

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if DEBUG
        guard let file = DevState.parseSnapshotPath(environment[DevState.stateFileEnv]) else { return nil }
        path = file
        address = DevState.parseControlAddr(environment[DevState.stateControlEnv])
        entries = [:]
        for entry in DevState.takeSnapshotEntries(at: file) {
            entries[TextUTF8Key(entry.key)] = entry.payload
        }
        #else
        return nil
        #endif
    }

    func take(_ key: String) -> [UInt8]? { entries.removeValue(forKey: TextUTF8Key(key)) }

    func start(wake: @escaping @Sendable () -> Void) {
        guard bridge == nil else { return }
        entries.removeAll()
        let pending = Triggers(wake: wake)
        queue = pending
        let enqueue: @Sendable (DevStateSaveTrigger) -> Bool = { [weak pending] trigger in
            pending?.send(trigger) ?? false
        }
        let bridge = DevStateDesktopBridge.start(path: path, controlAddr: address, wake: enqueue)
        bridge.installUnixSigterm(wake: enqueue)
        self.bridge = bridge
    }

    /// True requests immediate orderly exit after the synchronous save.
    func drain(_ collect: () -> Entries) -> Bool {
        guard let bridge, let queue else { return false }
        var exit = false
        for event in queue.take() {
            switch event {
            case .save(let ack):
                bridge.enqueueSave(collect(), ack: ack)
            case .saveAndExit:
                if !bridge.savedForRestart { bridge.saveSync(collect()) }
                exit = true
            }
        }
        return exit
    }

    func finish(clean: Bool = true, _ collect: () -> Entries) {
        guard let bridge else { return }
        for event in queue?.take(close: true) ?? [] {
            if case .save(let ack) = event { ack?(false) }
        }
        if clean && !bridge.savedForRestart { bridge.saveSync(collect()) }
        bridge.shutdown()
        self.bridge = nil
        queue = nil
    }

    private final class Triggers: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = [DevStateSaveTrigger]()
        private var closed = false
        private let wake: @Sendable () -> Void

        init(wake: @escaping @Sendable () -> Void) { self.wake = wake }
        func send(_ trigger: DevStateSaveTrigger) -> Bool {
            let accepted = lock.withLock {
                if closed { return false }
                pending.append(trigger)
                return true
            }
            if accepted { wake() }
            return accepted
        }
        func take(close: Bool = false) -> [DevStateSaveTrigger] {
            lock.withLock {
                if close { closed = true }
                defer { pending = [] }
                return pending
            }
        }
    }
}
#endif
