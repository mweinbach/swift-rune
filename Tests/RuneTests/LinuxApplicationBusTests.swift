#if os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("Linux document activation and single-instance bus", .serialized)
struct LinuxApplicationBusTests {
    private final class Delivery: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var all: [String] { lock.withLock { events } }
        func push(_ value: String) { lock.withLock { events.append(value) } }
        func files(_ files: [URL]) { push(files.map(\.absoluteString).joined(separator: " ")) }
    }

    @Test func launchOpenAndSocketDeliveriesDistinguishLocalUrisFromLinks() {
        let input = InstanceHandoff(args: [
            "rune://open", "file:///tmp/A%20B", "file://remote/a", "/tmp/document", "--endpoint",
            "https://example.org", "FILE://LOCALHOST/tmp/%FF?query#frag", "file:///tmp/%00",
            "FiLe:///tmp/%ZZ", OSString(bytes: [0xFF]), "RUNE://two"
        ])
        let routes = SingleInstance.LaunchRoutes(input.utf8Arguments, schemes: ["rune", "file"])
        #expect(routes.links == ["rune://open", "RUNE://two"])
        #expect(routes.files.map(\.absoluteString) == ["file:///tmp/A%20B", "file:///tmp/%FF"])
        #expect(routes.accepted == ["rune://open", "file:///tmp/A%20B",
                                   "FILE://LOCALHOST/tmp/%FF?query#frag", "RUNE://two"])
        #expect(!routes.reopens)
        let file = SingleInstance.LaunchRoutes(["file:///tmp/doc"], schemes: [])
        #expect(!file.reopens && file.links.isEmpty && file.files.count == 1)
        #expect(SingleInstance.LaunchRoutes(["file://remote/a", "file:relative", "https://server"],
                                            schemes: ["rune", "file"]).reopens)
        #expect(SingleInstance.launchLinks(from: input.utf8Arguments, schemes: ["rune", "file"]) == routes.links)
    }

    @Test func launchFilesPrecedeBufferedBatchAndGoToFirstLiveWindow() throws {
        let documents = IncomingFilesInbox()
        let urls = IncomingURLInbox()
        let first = Delivery()
        let second = Delivery()
        let glue = DesktopArgsGlue()
        documents.receive([URL(fileURLWithPath: "/tmp/arrived")])
        documents.prepare(glue: glue)
        documents.launched([URL(fileURLWithPath: "/tmp/launch")])
        let firstGuard = try #require(documents.listen(glue: glue, sink: first.files))
        let secondGuard = try #require(documents.listen(glue: glue, sink: second.files))
        let links = try #require(urls.listen(glue: glue, sink: first.push))
        let routes = SingleInstance.LaunchRoutes(["rune://first", "file:///tmp/a", "rune://second", "file:///tmp/b"],
                                                 schemes: ["rune"])
        routes.deliver(urls: urls, documents: documents)
        #expect(first.all == ["file:///tmp/launch", "file:///tmp/arrived", "rune://first", "rune://second",
                              "file:///tmp/a file:///tmp/b"])
        #expect(second.all.isEmpty)
        firstGuard.cancel()
        documents.receive([URL(fileURLWithPath: "/tmp/next")])
        #expect(second.all == ["file:///tmp/next"])
        secondGuard.cancel()
        links.cancel()
        documents.settle(glue: glue)
        documents.receive([URL(fileURLWithPath: "/tmp/after")])
        documents.beginWindowGroup()
        documents.receive([URL(fileURLWithPath: "/tmp/group")])
        let next = try #require(documents.listen(glue: glue, sink: second.files))
        #expect(second.all == ["file:///tmp/next", "file:///tmp/group"])
        next.cancel()
    }

    /// Run in a private dbus-run-session with RUNE_TEST_APPLICATION_BUS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_APPLICATION_BUS"] == "1"))
    func liveServiceHandlesActivationOpenActionSocketAndRelease() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rune-bus-" + UUID().uuidString)
        let id = "org.rune.Document-\(ProcessInfo.processInfo.processIdentifier)"
        let path = try #require(LinuxDBusApplication.objectPath(for: id))
        let existing = SingleInstance.urlSchemes
        SingleInstance.setUrlSchemes(["rune"])
        defer {
            SingleInstance.release()
            InstanceLaunches.shared.served()
            _ = InstanceLaunches.shared.takeToken()
            SingleInstance.prepareRelaunch()
            SingleInstance.setUrlSchemes(existing.map(Array.init))
            try? FileManager.default.removeItem(at: root)
        }
        func command(_ args: [String]) throws -> String {
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/gdbus")
            process.arguments = ["call", "--session", "--timeout", "3"] + args
            process.standardOutput = stdout
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            return String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        func owned() throws -> Bool {
            try command(["--dest", "org.freedesktop.DBus", "--object-path", "/org/freedesktop/DBus",
                         "--method", "org.freedesktop.DBus.NameHasOwner", id]).contains("true")
        }
        func call(_ method: String, _ args: [String]) throws {
            _ = try command(["--dest", id, "--object-path", path,
                             "--method", "org.freedesktop.Application." + method] + args)
        }
        let delivered = Delivery()
        let glue = DesktopArgsGlue()
        let inbox = InstanceLaunches.shared
        inbox.started()
        SingleInstance.prepareRelaunch()
        IncomingURLInbox.shared.beginWindowGroup()
        IncomingFilesInbox.shared.beginWindowGroup()
        IncomingArgsInbox.shared.beginWindowGroup()
        IncomingArgsInbox.shared.prepare(glue: glue)
        #expect(try !owned())
        try #require(SingleInstance.claim(id: id, baseDirectory: root.path))
        UnixInstance.startDBus(enabled: false)
        #expect(try !owned())
        UnixInstance.startDBus(enabled: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while try !owned() {
            try #require(ProcessInfo.processInfo.systemUptime < deadline)
        }
        try call("Activate", ["{'activation-token': <'launch'>}"])
        #expect(inbox.takeToken() == "launch")
        #expect(!inbox.launchesWaiting)
        try call("Open", ["['rune://open','file:///tmp/%FF','file://outside/doc','https://outside']",
                           "{'desktop-startup-id': <'startup'>}"])
        let urls = try #require(IncomingURLInbox.shared.listen(glue: glue, sink: delivered.push))
        let docs = try #require(IncomingFilesInbox.shared.listen(glue: glue, sink: delivered.files))
        let args = try #require(IncomingArgsInbox.shared.listen(glue: glue) { launch in
            delivered.push("args:" + launch.arguments.joined(separator: " "))
        })
        defer { urls.cancel(); docs.cancel(); args.cancel() }
        #expect(delivered.all == ["rune://open", "file:///tmp/%FF"])
        #expect(inbox.takeToken() == "startup")
        SingleInstance.onRelaunch { delivered.push("reopen"); return true }
        try call("ActivateAction", ["'command'", "[]", "{'activation-token': <''>, 'desktop-startup-id': <'legacy'>}"])
        #expect(inbox.takeToken() == "legacy")
        try call("Open", ["['file:///tmp/doc','rune://live']",
                           "{'activation-token': <'token'>, 'desktop-startup-id': <'unused'>}"])
        #expect(inbox.takeToken() == "token")
        #expect(inbox.launchesWaiting)
        inbox.served()
        try call("Open", ["['https://outside']", "{}"])
        #expect(delivered.all == ["rune://open", "file:///tmp/%FF", "reopen", "rune://live", "file:///tmp/doc", "reopen"])
        let handoff = InstanceFrame.encodeV3(id: UUID().uuidString, token: "from-socket", cwd: "/tmp",
                                              args: ["--flag", "file:///tmp/doc", "rune://socket"])
        try #require(!UnixInstance.claim(id: id, packet: handoff, baseDirectory: root.path))
        let deliveredBy = ProcessInfo.processInfo.systemUptime + 2
        while delivered.all.count < 9, ProcessInfo.processInfo.systemUptime < deliveredBy {
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(Array(delivered.all.suffix(3)) == ["args:--flag file:///tmp/doc rune://socket",
                                                  "rune://socket", "file:///tmp/doc"])
        #expect(inbox.takeToken() == "from-socket")
        SingleInstance.release()
        #expect(try !owned())
        UnixInstance.startDBus(enabled: true)
        #expect(try !owned())
    }
}
#endif
