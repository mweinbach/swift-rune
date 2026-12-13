// The platform probes only collect facts. Keep classification independent of
// the OS so route and metering policy can be exercised on any test host.
import Foundation

internal struct LinuxNetworkInterface {
    var name: String
    var operstate: String
    var carrier: Bool?
    var arpType: UInt32?
    var wireless = false
    var devtype: String?
    var hasDevice = false

    var isLoopback: Bool { name == "lo" || arpType == 772 }

    var usable: Bool {
        if isLoopback { return false }
        switch operstate {
        case "up": return carrier != false
        case "unknown": return carrier == true
        default: return false
        }
    }

    var kind: NetworkKind {
        if isLoopback { return .offline }
        let type = devtype?.lowercased()
        if wireless || type == "wlan" { return .wifi }
        if type == "wwan" || name.hasPrefix("wwan") || name.hasPrefix("rmnet")
            || name.hasPrefix("cdc-wdm") || name.hasPrefix("ccmni") {
            return .cellular
        }
        if arpType == 1, hasDevice || name.hasPrefix("eth") || name.hasPrefix("en"),
           type != "bridge", type != "vlan" { return .wired }
        return .other
    }

    var status: NetworkStatus {
        let kind = self.kind
        return NetworkStatus(expensive: kind == .cellular, kind: kind)
    }

    static func defaultRoutes(_ text: String, ipv6: Bool) -> [String] {
        var routes: [(metric: UInt32, name: String)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(ipv6 ? 0 : 1) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            let name: Substring
            let flags: Substring
            let metric: UInt32?
            if ipv6 {
                guard fields.count >= 10, fields[0] == "00000000000000000000000000000000",
                      fields[1] == "00" else { continue }
                name = fields[9]
                flags = fields[8]
                metric = UInt32(fields[5], radix: 16)
            } else {
                guard fields.count >= 4, fields[1] == "00000000" else { continue }
                name = fields[0]
                flags = fields[3]
                metric = fields.count > 6 ? UInt32(fields[6]) : nil
            }
            guard name != "lo", let bits = UInt32(flags, radix: 16), bits & 1 != 0 else { continue }
            routes.append((metric ?? .max, String(name)))
        }
        return routes.sorted { $0.metric < $1.metric }.map(\.name)
    }

    static func classify(ipv4: String, ipv6: String, interfaces: [Self]) -> NetworkStatus {
        let names = defaultRoutes(ipv4, ipv6: false) + defaultRoutes(ipv6, ipv6: true)
        for name in names {
            // The route exists even if the sandbox hides this device's sysfs metadata.
            guard let iface = interfaces.first(where: { $0.name == name }) else { return .unknown }
            if iface.usable { return iface.status }
        }
        if ipv4.allSatisfy(\.isWhitespace), ipv6.allSatisfy(\.isWhitespace),
           let iface = interfaces.first(where: \.usable) { return iface.status }
        return .offline
    }
}

internal struct WindowsNetworkPath {
    var hasRoute: Bool
    var interfaceType: UInt32
    var up: Bool
    var connected: Bool
    var level: Int32 = 0
    var cost: Int32 = 0
    var roaming = false
    var overLimit = false
    var approachingLimit = false

    var status: NetworkStatus {
        guard level != 1, hasRoute, up, connected, interfaceType != 24 else { return .offline }
        let kind: NetworkKind = switch interfaceType {
        case 71: .wifi
        case 243, 244: .cellular
        case 6, 62, 69, 117: .wired
        default: .other
        }
        return NetworkStatus(expensive: kind == .cellular || cost == 2 || cost == 3 || roaming,
                             constrained: overLimit || approachingLimit || level == 4, kind: kind)
    }
}

internal enum AppleNetworkPath {
    static func classify(satisfied: Bool, ethernet: Bool, wifi: Bool, cellular: Bool, other: Bool,
                         expensive: Bool, constrained: Bool) -> NetworkStatus {
        guard satisfied else { return .offline }
        let kind: NetworkKind = if ethernet { .wired } else if wifi { .wifi }
            else if cellular { .cellular } else if other { .other } else { .unknown }
        return NetworkStatus(expensive: expensive, constrained: constrained, kind: kind)
    }
}
