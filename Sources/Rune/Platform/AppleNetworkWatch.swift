#if (os(macOS) || os(iOS)) && canImport(Network)
import Dispatch
import Network

internal enum AppleNetworkWatch {
    static func start(_ emit: @escaping NetworkWatch.Emit) -> NetworkWatch.Cancel {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            emit(AppleNetworkPath.classify(
                satisfied: path.status == .satisfied,
                ethernet: path.usesInterfaceType(.wiredEthernet),
                wifi: path.usesInterfaceType(.wifi),
                cellular: path.usesInterfaceType(.cellular),
                other: path.usesInterfaceType(.other),
                expensive: path.isExpensive, constrained: path.isConstrained))
        }
        monitor.start(queue: DispatchQueue(label: "rune.network.path", qos: .utility))
        return { monitor.cancel() }
    }
}
#endif
