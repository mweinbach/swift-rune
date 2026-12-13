#if os(Windows) && canImport(CRuneDesktopServices)
import CRuneDesktopServices
import Dispatch

internal final class WindowsNetworkWatch: Sendable {
    private let queue = DispatchQueue(label: "rune.network.ip-helper", qos: .utility)
    private let emit: NetworkWatch.Emit

    private init(_ emit: @escaping NetworkWatch.Emit) {
        self.emit = emit
    }

    private func refresh() {
        // IP Helper forbids cancelling from inside a notification. Queue
        // snapshots serially and return from the native callback immediately.
        queue.async { [emit] in
            let path = rune_network_path()
            emit(WindowsNetworkPath(
                hasRoute: path.has_route != 0, interfaceType: path.interface_type,
                up: path.up != 0, connected: path.connected != 0,
                level: path.level, cost: path.cost, roaming: path.roaming != 0,
                overLimit: path.over_limit != 0, approachingLimit: path.approaching_limit != 0).status)
        }
    }

    static func start(_ emit: @escaping NetworkWatch.Emit) -> NetworkWatch.Cancel? {
        let watch = WindowsNetworkWatch(emit)
        let context = Unmanaged.passUnretained(watch).toOpaque()
        guard let handle = rune_network_start({ raw in
            guard let raw else { return }
            Unmanaged<WindowsNetworkWatch>.fromOpaque(raw).takeUnretainedValue().refresh()
        }, context) else { return nil }
        watch.refresh()
        return { withExtendedLifetime(watch) { rune_network_stop(handle) } }
    }
}
#endif
