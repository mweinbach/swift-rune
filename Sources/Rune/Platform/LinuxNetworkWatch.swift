#if os(Linux) && canImport(CRuneDesktopServices)
import CRuneDesktopServices
import Dispatch
import Foundation
import Glibc

enum LinuxSystemFiles {
    static func read(_ path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        // procfs and sysfs report synthetic file sizes. A bounded read loop
        // also handles route tables returned in multiple short pages.
        var bytes = Data()
        let cap = 64 * 1024
        do {
            while bytes.count < cap, let chunk = try file.read(upToCount: cap - bytes.count),
                  !chunk.isEmpty {
                bytes.append(chunk)
            }
        } catch { return nil }
        return String(data: bytes, encoding: .utf8)
    }

}

internal enum LinuxNetworkWatch {
    static func snapshot(proc: String = "/proc/net", sys: String = "/sys/class/net") -> NetworkStatus {
        let read = LinuxSystemFiles.read
        let ipv4 = read(proc + "/route") ?? ""
        let ipv6 = read(proc + "/ipv6_route") ?? ""
        let fs = FileManager.default
        let names = (try? fs.contentsOfDirectory(atPath: sys)) ?? []
        let interfaces = names.map { name in
            let dir = sys + "/" + name + "/"
            func attr(_ file: String) -> String? {
                read(dir + file)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let devtype = attr("uevent")?.split(separator: "\n").first { $0.hasPrefix("DEVTYPE=") }
                .map { $0.dropFirst("DEVTYPE=".count).trimmingCharacters(in: .whitespaces) }
            return LinuxNetworkInterface(
                name: name, operstate: attr("operstate")?.lowercased() ?? "",
                carrier: attr("carrier").flatMap { UInt8($0) }.map { $0 != 0 },
                arpType: attr("type").flatMap { UInt32($0) },
                wireless: fs.fileExists(atPath: dir + "wireless") || fs.fileExists(atPath: dir + "phy80211"),
                devtype: devtype, hasDevice: fs.fileExists(atPath: dir + "device"))
        }
        return LinuxNetworkInterface.classify(ipv4: ipv4, ipv6: ipv6, interfaces: interfaces)
    }

    static func start(_ emit: @escaping NetworkWatch.Emit) -> NetworkWatch.Cancel? {
        let fd = rune_network_open_routes()
        guard fd >= 0 else { return nil }
        let queue = DispatchQueue(label: "rune.network.routes", qos: .utility)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { _ = Glibc.close(fd) }
        source.setEventHandler {
            let changed = rune_network_drain_routes(fd)
            if changed > 0 { emit(snapshot()) }
            if changed < 0 { source.cancel() }
        }
        queue.async { emit(snapshot()) }
        source.resume()
        return { source.cancel() }
    }
}
#endif
