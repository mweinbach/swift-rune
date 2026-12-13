// crates/rune/src/platform/network/tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Native route classification and shared network watch")
struct HostNetworkTests {
    @Test func applePathRequiresSatisfactionAndPrefersEthernet() {
        func path(_ satisfied: Bool, _ ethernet: Bool, _ wifi: Bool, _ cellular: Bool, _ other: Bool) -> NetworkStatus {
            AppleNetworkPath.classify(satisfied: satisfied, ethernet: ethernet, wifi: wifi,
                                      cellular: cellular, other: other, expensive: true, constrained: true)
        }
        #expect(path(false, true, true, true, true) == .offline)
        #expect(path(true, true, true, true, true) == .init(expensive: true, constrained: true, kind: .wired))
        #expect(path(true, false, true, true, true).kind == .wifi)
        #expect(path(true, false, false, true, true).kind == .cellular)
        #expect(path(true, false, false, false, true).kind == .other)
        #expect(path(true, false, false, false, false).kind == .unknown)
    }

    @Test func windowsPathHonorsMediaStateAndOptionalCostHints() {
        func path(_ type: UInt32) -> WindowsNetworkPath {
            .init(hasRoute: true, interfaceType: type, up: true, connected: true)
        }
        for type: UInt32 in [6, 62, 69, 117] { #expect(path(type).status == .onlineWith(.wired)) }
        for type: UInt32 in [243, 244] {
            #expect(path(type).status == .init(expensive: true, kind: .cellular))
        }
        #expect(path(24).status == .offline)
        #expect(path(131).status == .onlineWith(.other))
        var wifi = path(71)
        #expect(wifi.status == .onlineWith(.wifi))
        wifi.level = 4
        wifi.cost = 2
        #expect(wifi.status == .init(expensive: true, constrained: true, kind: .wifi))
        wifi.level = 1
        #expect(wifi.status == .offline)
        wifi = path(71)
        wifi.roaming = true
        wifi.overLimit = true
        #expect(wifi.status == .init(expensive: true, constrained: true, kind: .wifi))
        wifi = path(71)
        wifi.approachingLimit = true
        wifi.cost = 3
        #expect(wifi.status.isMetered && wifi.status.constrained && wifi.status.expensive)
        wifi.connected = false
        #expect(wifi.status == .offline)
        wifi = path(71)
        wifi.up = false
        #expect(wifi.status == .offline)
        wifi = path(71)
        wifi.hasRoute = false
        #expect(wifi.status == .offline)
    }

    private let routes = """
        Iface Destination Gateway Flags RefCnt Use Metric Mask
        wlan0 00000000 0100A8C0 0003 0 0 600 00000000
        enp3s0 00000000 0101A8C0 0003 0 0 100 00000000
        lo 00000000 0101A8C0 0001 0 0 0 00000000
        enp3s0 0001A8C0 00000000 0001 0 0 100 00FFFFFF
        ccmni1 00000000 0101A8C0 0000 0 0 0
        """
    private let v6 = """
        00000000000000000000000000000000 00 0 0 0 00000020 0 0 00000001 wwan0
        00000000000000000000000000000000 00 0 0 0 0000000f 0 0 00000001 tun0
        00000000000000000000000000000000 01 0 0 0 00000001 0 0 00000001 rmnet0
        00000000000000000000000000000000 00 0 0 0 00000002 0 0 00000000 rmnet0
        """

    @Test func linuxMetricAndFallbackDependOnUsableInterfaces() {
        typealias Device = LinuxNetworkInterface
        #expect(Device.defaultRoutes(routes, ipv6: false) == ["enp3s0", "wlan0"])
        #expect(Device.defaultRoutes(v6, ipv6: true) == ["tun0", "wwan0"])
        var eth = Device(name: "enp3s0", operstate: "up", arpType: 1)
        var wifi = Device(name: "wlan0", operstate: "unknown", carrier: true, wireless: true)
        let cellular = Device(name: "wwan0", operstate: "up", carrier: true)
        let tun = Device(name: "tun0", operstate: "up", carrier: false)
        let lo = Device(name: "test0", operstate: "up", carrier: true, arpType: 772)
        let wan = NetworkStatus(expensive: true, kind: .cellular)
        func current(_ routes4: String, _ routes6: String) -> NetworkStatus {
            Device.classify(ipv4: routes4, ipv6: routes6, interfaces: [lo, wifi, eth, tun, cellular])
        }
        #expect(current(routes, v6) == .onlineWith(.wired))
        eth.carrier = false
        #expect(current(routes, v6) == .onlineWith(.wifi))
        wifi.carrier = nil
        #expect(current(routes, v6) == wan)
        #expect(current(routes, "") == .offline)
        #expect(current("", "\n") == wan)
        #expect(current("Iface Destination\n", "") == .offline)
        #expect(Device.classify(ipv4: routes, ipv6: "", interfaces: []) == .unknown)
        #expect(!lo.usable)
        #expect(Device(name: "en0", operstate: "up", arpType: 1, devtype: "Bridge").kind == .other)
        #expect(Device(name: "eth1", operstate: "up", arpType: 1, devtype: "VLAN").kind == .other)
        #expect(Device(name: "usb0", operstate: "up", arpType: 1, hasDevice: true).kind == .wired)
        #expect(Device(name: "test", operstate: "up", devtype: "WLAN").kind == .wifi)
        for name in ["wwan3", "rmnet0", "cdc-wdm1", "ccmni2"] {
            #expect(Device(name: name, operstate: "up", arpType: 1, hasDevice: true).status == wan)
        }
    }

    @Test func sharedMonitorReplaysTransitionsAndDropsObsoleteCallbacks() {
        var sources: [NetworkWatch.Emit] = []
        var stops = 0
        let monitor = NetworkWatch { emit in
            sources.append(emit)
            emit(.onlineWith(.wifi))
            return { stops += 1 }
        }
        let make = {
            Runtime(state: [NetworkStatus](), viewport: Vec2(120, 90)) { _, _ in el() }
        }
        let a = make()
        let b = make()
        a.attachNetworkWatch(monitor)
        b.attachNetworkWatch(monitor)
        #expect(sources.isEmpty)
        a.onNetworkChange = { values, status, _ in values.append(status) }
        #expect(sources.count == 1)
        #expect(a.state.isEmpty && b.networkStatus() == .unknown)
        _ = a.frame(at: 0)
        _ = b.pollHidden(at: 0)
        let wifi = NetworkStatus.onlineWith(.wifi)
        #expect(a.state == [wifi])
        #expect(b.networkStatus() == wifi)
        let late = make()
        late.attachNetworkWatch(monitor)
        _ = late.frame(at: 0)
        #expect(late.networkStatus() == wifi)
        b.onNetworkChange = { values, status, _ in values.append(status) }
        #expect(sources.count == 1)
        guard let first = sources.first else { return }
        first(wifi)
        var invalid = NetworkStatus(expensive: true, constrained: true, kind: .cellular)
        invalid.online = false
        first(invalid)
        first(.offline)
        first(wifi)
        _ = a.appWake(at: 0.1)
        _ = a.frame(at: 0.1)
        _ = b.pollHidden(at: 0.1)
        #expect(a.state == [wifi, .offline, wifi])
        #expect(b.state == [.offline, wifi])
        a.onNetworkChange = nil
        #expect(stops == 0)
        b.detachNetworkWatch()
        b.detachNetworkWatch()
        #expect(stops == 1)
        let next = make()
        next.attachNetworkWatch(monitor)
        _ = next.frame(at: 1)
        #expect(next.networkStatus() == .unknown)
        next.onNetworkChange = { values, status, _ in values.append(status) }
        #expect(sources.count == 2)
        first(.offline)
        _ = next.frame(at: 2)
        #expect(next.state == [wifi])
        next.detachNetworkWatch()
        #expect(stops == 2)
    }

    @Test func observedViewOptsInAndStopsWhenReadDisappears() {
        var starts = 0
        var stops = 0
        let monitor = NetworkWatch { emit in
            starts += 1
            emit(.offline)
            return { stops += 1 }
        }
        var status = NetworkStatus.unknown
        let rt = Runtime(state: true, viewport: Vec2(100, 100)) { active, cx in
            if active { status = cx.networkStatus() }
            return el()
        }
        rt.attachNetworkWatch(monitor)
        #expect(starts == 0)
        _ = rt.frame(at: 0)
        #expect(starts == 1)
        _ = rt.frame(at: 0.1)
        #expect(status == .offline)
        rt.update { active, _ in active = false }
        _ = rt.frame(at: 0.2)
        #expect(stops == 1)
        rt.detachNetworkWatch()
        #expect(stops == 1)
    }

    @Test func iosReplaysStatusAtSurfaceAttachment() {
        var state = IOSHostState()
        func step(_ event: IOSHostEvent) -> [IOSHostEffect] { IOSHostMachine.step(&state, event) }
        #expect(step(.networkStatusChanged(.offline)) == [.setNetworkStatus(.offline)])
        #expect(step(.networkStatusChanged(.offline)).isEmpty)
        let attached = step(.windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        #expect(attached.contains(.setNetworkStatus(.offline)))
        _ = step(.frameDone(animating: false, wakeAfterSecs: nil))
        let wifi = NetworkStatus.onlineWith(.wifi)
        let next = step(.networkStatusChanged(wifi))
        #expect(next.contains(.setNetworkStatus(wifi)) && next.contains(.startDisplayLink))
        #expect(step(.networkStatusChanged(wifi)).isEmpty)
    }

    #if os(Linux) && canImport(CRuneDesktopServices)
    @Test func linuxSnapshotReadsMetadataAndCapsRouteTables() throws {
        let fs = FileManager.default
        let base = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fs.removeItem(at: base) }
        let devices = base.appendingPathComponent("dev")
        let wifi = devices.appendingPathComponent("wlan0")
        let eth = devices.appendingPathComponent("enp3s0")
        try fs.createDirectory(at: wifi, withIntermediateDirectories: true)
        try fs.createDirectory(at: eth, withIntermediateDirectories: true)
        func write(_ parent: URL, _ name: String, _ text: String) throws {
            try text.write(to: parent.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func read() -> NetworkStatus { LinuxNetworkWatch.snapshot(proc: base.path, sys: devices.path) }
        try write(base, "route", routes)
        try write(wifi, "operstate", "unknown\n")
        try write(wifi, "carrier", "1\n")
        try write(wifi, "uevent", "INTERFACE=wlan0\nDEVTYPE=wlan\n")
        try write(eth, "operstate", "UP\n")
        try write(eth, "type", "1")
        #expect(read() == .onlineWith(.wired))
        try write(eth, "carrier", "0")
        #expect(read() == .onlineWith(.wifi))
        try write(base, "route", String(repeating: " ", count: 65536) + "\n" + routes)
        #expect(read() == .onlineWith(.wifi))
        try write(base, "route", "header\n" + String(repeating: "x", count: 65536) + "\n" + routes)
        #expect(read() == .offline)
    }
    #endif
}
