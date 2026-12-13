#if os(Linux)
import CRuneDesktopServices
import Foundation

internal final class LinuxTaskbar: @unchecked Sendable {
    static let shared = LinuxTaskbar()
    private let lock = NSLock()
    private var windows = LauncherWindows()
    private var multiprocess = false
    private var worker: OpaquePointer?
    private let pump = LauncherPump()

    deinit {
        if let worker { rune_linux_launcher_close(worker) }
    }

    func register(_ window: UInt64, appID: String) {
        update { $0.register(window, appID: appID, process: RuneAppIdentity.appId) }
    }

    func set(_ window: UInt64, state: TaskbarState) {
        update { $0.set(window, state: state, process: RuneAppIdentity.appId) }
    }

    func remove(_ window: UInt64) {
        update { $0.remove(window, process: RuneAppIdentity.appId) }
    }

    func setDesktopID(_ id: String) {
        update { $0.setDesktopID(id, process: RuneAppIdentity.appId) }
    }

    func setMultiprocess(_ enabled: Bool) {
        lock.withLock {
            guard multiprocess != enabled else { return }
            multiprocess = enabled
            if let worker { rune_linux_launcher_multiprocess(worker, enabled ? 1 : 0) }
        }
    }

    private func update(_ body: (inout LauncherWindows) -> [LauncherUpdate]) {
        lock.withLock {
            let updates = body(&windows)
            guard !updates.isEmpty else { return }
            if worker == nil {
                worker = rune_linux_launcher_start(Unmanaged.passUnretained(pump).toOpaque(), launcherEvent)
                guard let worker else { return }
                if multiprocess { rune_linux_launcher_multiprocess(worker, 1) }
            }
            guard let worker else { return }
            for update in updates {
                rune_linux_launcher_post(worker, update.desktopID, update.state.count, update.state.rank,
                                         update.state.urgent ? 1 : 0)
            }
        }
    }
}

/// All calls arrive serially on the GIO worker. Name acquisition can wait for a D-Bus reply
/// without stalling the window loop, which only queues local updates.
private final class LauncherPump {
    private var entries: [LauncherIdentity: LauncherPeer] = [:]
    private var multiprocess = false

    func receive(_ bus: OpaquePointer, event: Int32, desktop: String, sender: String, mine: String,
                 state: LauncherEntryState) {
        switch Int(event) {
        case RUNE_LAUNCHER_MULTIPROCESS:
            multiprocess = state.count != 0
            for id in Array(entries.keys) {
                let actions = entries[id]!.setMultiprocess(multiprocess)
                run(actions, on: bus, for: id)
            }
        case RUNE_LAUNCHER_VANISHED:
            for id in Array(entries.keys) {
                let actions = entries[id]!.vanished(sender)
                run(actions, on: bus, for: id)
            }
        default:
            guard let id = LauncherIdentity(desktop) else { return }
            let actions: [LauncherPeer.Action]
            if event == RUNE_LAUNCHER_LOCAL {
                var entry = entries[id] ?? LauncherPeer()
                let setup = entry.setMultiprocess(multiprocess)
                actions = setup + entry.setLocal(state)
                entries[id] = entry
            } else {
                guard var entry = entries[id] else { return }
                switch Int(event) {
                case RUNE_LAUNCHER_REPORT: actions = entry.receive(state, from: sender, mine: mine)
                case RUNE_LAUNCHER_CLEAR: actions = entry.receive(.empty, from: sender, mine: mine)
                case RUNE_LAUNCHER_OWNER: actions = entry.ownerChanged(sender, mine: mine)
                default: return
                }
                entries[id] = entry
            }
            run(actions, on: bus, for: id)
        }
    }

    private func run(_ actions: [LauncherPeer.Action], on bus: OpaquePointer, for id: LauncherIdentity) {
        for action in actions {
            switch action {
            case .acquire:
                let owner = rune_linux_launcher_acquire(bus, id.desktopID, id.name, id.peerPath) != 0
                let followup = entries[id]!.acquired(owner: owner)
                run(followup, on: bus, for: id)
            case .release:
                rune_linux_launcher_release(bus, id.name)
            case .emit(let state):
                let progress = state.progressFields
                rune_linux_launcher_emit(bus, id.uri, id.launcherPath, state.count,
                                         progress.value, progress.visible ? 1 : 0, state.urgent ? 1 : 0)
            case .clear:
                rune_linux_launcher_send(bus, id.name, id.peerPath, 1, 0, 0, 0)
            case .report(let state):
                rune_linux_launcher_send(bus, id.name, id.peerPath, 0, state.count, state.rank, state.urgent ? 1 : 0)
            }
        }
    }
}

private func launcherEvent(_ bus: OpaquePointer?, _ context: UnsafeMutableRawPointer?, _ event: Int32,
                           _ desktop: UnsafePointer<CChar>?, _ sender: UnsafePointer<CChar>?, _ mine: UnsafePointer<CChar>?,
                           _ count: Int64, _ rank: UInt8, _ urgent: Int32) {
    guard let context, let bus else { return }
    let pump = Unmanaged<LauncherPump>.fromOpaque(context).takeUnretainedValue()
    pump.receive(bus, event: event, desktop: desktop.map(String.init(cString:)) ?? "",
                 sender: sender.map(String.init(cString:)) ?? "", mine: mine.map(String.init(cString:)) ?? "",
                 state: LauncherEntryState(count: count, rank: rank, urgent: urgent != 0))
}
#endif
