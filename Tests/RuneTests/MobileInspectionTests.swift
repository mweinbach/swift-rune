import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Mobile inspection endpoint policy")
struct MobileInspectionPolicyTests {
    #if (os(macOS) || os(Windows) || os(iOS)) && (DEBUG || RUNE_TOOLING || RUNE_HOT)
    @Test func unsupportedAbstractNamespaceHasAnActionableError() {
        do {
            let server = try InspectionServer(endpoint: .abstract("rune-inspect"), wake: Waker())
            server.shutdown()
            Issue.record("a host without abstract sockets accepted a Linux endpoint")
        } catch let failure as InspectionFailure {
            #expect(failure.message.contains("Android or Linux"))
            #expect(failure.message.contains("127.0.0.1"))
        } catch {
            Issue.record("expected an inspector diagnostic: \(error)")
        }
    }
    #endif

    @Test func appSpecRoundTripRetainsTheEndpointAndInputPolicy() {
        let endpoint = "tcp://127.0.0.1:9913"
        let app = App(state: 0) { _, _ in el() }.inspectSocket(endpoint).inspectDenyInput()
        let spec = app.intoSpec()
        #expect(spec.inspectSocketEndpoint == endpoint)
        #expect(spec.inspectInputDenied)
        let window = AppWindowSpec(key: "main", app: spec)
        #expect(window.options.isInspectInputDenied())
        let rebuilt = window.mapApp { $0 }.appSpec
        #expect(rebuilt.inspectSocketEndpoint == endpoint)
        #expect(rebuilt.inspectInputDenied)
        let interactive = window.inspectDenyInput(false)
        #expect(!interactive.options.isInspectInputDenied())
        #expect(!interactive.appSpec.inspectInputDenied)
        let overridden = window.options(WindowOptions.default)
        #expect(!overridden.appSpec.inspectInputDenied)
        #expect(window.options.isInspectInputDenied())
    }

    @Test func strictLiteralLoopbackAndAndroidAbstractNamespace() throws {
        for raw in ["127.0.0.1:9421", "tcp://127.0.0.1:9421"] {
            #expect(try MobileInspectionEndpoint(raw) == .tcp(ipv6: false, port: 9421))
        }
        #expect(try MobileInspectionEndpoint("tcp://[::1]:0") == .tcp(ipv6: true, port: 0))
        #expect(try MobileInspectionEndpoint("[::1]:65535").display == "tcp://[::1]:65535")
        let name = "rune_test.1-2:" + String(repeating: "z", count: 92)
        #expect(try MobileInspectionEndpoint("localabstract:" + name) == .abstract(name))
        for invalid in ["", "0.0.0.0:1", "tcp://0.0.0.0:2", "[::]:3", "tcp://[::]:4", "192.168.1.42:5",
                        "10.0.0.2:6", "8.8.8.8:7", "127.0.0.2:8", "localhost:9", "example.com:1",
                        "http://127.0.0.1:2", "127.0.0.1:3/path", " 127.0.0.1:1", "127.0.0.1:0\n",
                        "127.0.0.1:0\0", "127.0.0.1:+9", "127.0.0.1:65536", "localabstract:",
                        "localabstract:bad/name", "localabstract:bad\\name", "localabstract:bad space",
                        "localabstract:" + name + "x"] {
            #expect(throws: MobileInspectionEndpoint.Invalid.self) { try MobileInspectionEndpoint(invalid) }
        }
    }

    @Test func activationRequiresToolingAndExplicitOptIn() throws {
        func resolve(_ enabled: Bool, _ app: String?, _ intent: String?, _ env: String?) throws -> String? {
            try MobileInspectionEndpoint.resolve(devTooling: enabled, explicit: app, intentExtra: intent,
                                                  environment: env)?.display
        }
        let app = "tcp://127.0.0.1:1", extra = "localabstract:rune", environment = "tcp://[::1]:34"
        #expect(try resolve(true, nil, nil, nil) == nil)
        #expect(try resolve(false, nil, "", "") == nil)
        #expect(try resolve(true, app, extra, environment) == app)
        #expect(try resolve(true, nil, extra, environment) == extra)
        #expect(try resolve(true, nil, "", environment) == environment)
        #expect(throws: MobileInspectionEndpoint.Invalid.self) { try resolve(true, "", extra, environment) }
        for source in [(app as String?, nil as String?, nil as String?), (nil, extra, nil), (nil, nil, environment)] {
            #expect(throws: MobileInspectionEndpoint.Invalid.self) {
                try resolve(false, source.0, source.1, source.2)
            }
        }
    }
}

#if (os(macOS) || os(Linux)) && (DEBUG || RUNE_TOOLING || RUNE_HOT)
#if os(Linux)
import Glibc
#else
import Darwin
#endif

private final class LocalInspectorPeer {
    let fd: Int32

    init(_ endpoint: MobileInspectionEndpoint) throws {
        let family: Int32
        switch endpoint {
        case .tcp: family = AF_INET
        case .abstract: family = AF_UNIX
        }
        #if os(Linux)
        let socketFD = socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let socketFD = socket(family, SOCK_STREAM, 0)
        #endif
        guard socketFD >= 0 else { throw InspectionFailure("socket unavailable (\(errno))") }
        var connected = false
        defer { if !connected { _ = close(socketFD) } }
        func open<A>(_ address: inout A, _ length: Int) throws {
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socketFD, $0, socklen_t(length)) }
            }
            guard result == 0 else { throw InspectionFailure("could not connect (\(errno))") }
        }
        switch endpoint {
        case .tcp(let ipv6, let port):
            guard !ipv6 else { throw InspectionFailure("expected IPv4") }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
            try open(&address, MemoryLayout<sockaddr_in>.size)
        case .abstract(let name):
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.dropFirst().copyBytes(from: name.utf8) }
            try open(&address, MemoryLayout<sa_family_t>.size + 1 + name.utf8.count)
        }
        connected = true
        fd = socketFD
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { _ = close(fd) }

    func write(_ request: String) throws {
        #if os(Linux)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        try Data((request + "\n").utf8).withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let sent = send(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset, flags)
                if sent <= 0 { throw InspectionFailure("failed to write request (\(errno))") }
                offset += sent
            }
        }
    }

    func read(pump: () -> Void) throws -> InspectionObject {
        let limit = ProcessInfo.processInfo.systemUptime + 8
        var source = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while ProcessInfo.processInfo.systemUptime < limit {
            pump()
            guard poll(&source, 1, 3) > 0 else { continue }
            let count = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { throw InspectionFailure("connection closed before reply") }
            data.append(contentsOf: bytes[..<count])
            if data.last == 10 {
                return try #require(JSONSerialization.jsonObject(with: data) as? InspectionObject)
            }
        }
        throw InspectionFailure("timed out waiting for local reply")
    }
}

@Suite("Mobile inspector socket sessions")
struct MobileInspectionTests {
    private let wake = Waker()
    private func page(key: String = "main", deny: Bool = false) -> AppWindowSpec<Int> {
        .fromApp(key, App(title: key, size: Vec2(240, 128), state: 0) { count, _ in
            let button: El<Int> = el().key("inc").size(96, 30).role(.button).label("Increment")
                .onClick { value, tx in value += 1; tx.commit() }
            return col().size(200, 100).child(button).child(text("count:\(count)").key("count"))
                .child(text("DO_NOT_LEAK").secure().key("pin"))
        }.inspectDenyInput(deny))
    }

    @Test func realCommandsUseThePresentedStackAndBoundedParser() throws {
        let stack = AndroidPageStack(waker: wake)
        defer { stack.shutdown() }
        stack.setHostVisible(true)
        stack.setHostFocused(true)
        stack.openPage(page())
        stack.setViewport(Vec2(240, 128), scale: 1)
        _ = stack.stepTopFrame()
        let controller = try #require(MobileInspectionController.launch(explicit: "127.0.0.1:0", wake: wake))
        defer { controller.shutdown() }
        let peer = try LocalInspectorPeer(try #require(controller.boundEndpoint))
        var placeholders: [MobileInspectionPage] = []
        func pump() {
            if controller.pump(stack.inspectionPages() + placeholders) {
                if let key = stack.topPage?.key {
                    stack.setFrameTime(controller.frameTime(key: key, proposed: 1.0 / 60.0))
                }
                _ = stack.stepTopFrame(dt: 0)
                if let runtime = stack.inspectionPages().first?.target as? Runtime<Int>,
                   runtime.hasPendingFrameCaptures {
                    // Simulate a host answering from the image it presented.
                    runtime.answerRenderedCaptures(Frame(width: 240, height: 128,
                        rgba: Array(repeating: 255, count: 240 * 128 * 4)))
                }
                controller.pump(stack.inspectionPages() + placeholders)
            }
        }
        func call(_ method: String, _ params: InspectionObject = [:], error: InspectionErrorCode? = nil) throws -> InspectionObject {
            let data = InspectionWire.encode(["id": 1, "jsonrpc": "2.0", "method": method, "params": params])
            try peer.write(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
            let row = try peer.read(pump: pump)
            if let error {
                let failure = try #require(row["error"] as? InspectionObject)
                #expect(failure["code"] as? Int == error.rawValue)
                return failure
            }
            if let failure = row["error"] { throw InspectionFailure(String(describing: failure)) }
            return try #require(row["result"] as? InspectionObject)
        }

        let hello = try call("hello")
        #expect(hello["transport"] as? String == "tcp-loopback")
        #expect(hello["defaultWindow"] as? String == "main")
        #expect(hello["version"] as? Int == Int(RuneInspectionProtocol.version))
        let tree = try call("tree")
        let revision = try #require(tree["revision"] as? Int)
        #expect(String(describing: tree).contains("count:0"))
        #expect(!String(describing: tree).contains("DO_NOT_LEAK"))
        #expect(try call("find", ["key": "inc"])["total"] as? Int == 1)
        let tap = try call("input", ["type": "tap", "key": "inc", "awaitFrame": true])
        // The production Rust dispatch loop increments per expanded event
        // (move, down, up), even though the mobile fixture reports one tap.
        #expect(tap["dispatched"] as? Int == 3)
        #expect(tap["presented"] as? Bool == true)
        #expect(try call("wait", ["text": "count:1", "idle": true, "timeout": 2])["matched"] as? Bool == true)
        _ = try call("tree.diff", ["sinceRevision": revision])
        _ = try call("action", ["key": "inc", "action": "click", "revision": revision], error: .staleRevision)
        let current = try #require(try call("tree")["revision"] as? Int)
        let click = try call("action", ["key": "inc", "action": "click", "revision": current, "awaitFrame": true])
        #expect(click["presented"] as? Bool == true)
        #expect(try call("wait", ["text": "count:2", "timeout": 2])["matched"] as? Bool == true)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = directory.appendingPathComponent("mobile.png")
        let capture = directory.appendingPathComponent("mobile.runecap")
        let snap = try call("snap", ["path": png.path, "rect": [11, 10, 13, 17]])
        #expect(snap["width"] as? Int == 13 && snap["height"] as? Int == 17)
        let bytes = try Data(contentsOf: png)
        #expect(Array(bytes.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
        _ = try call("capture.save", ["path": capture.path, "buildId": "mobile"])
        #expect(try Runecap.read(from: capture).identity.buildID == "mobile")
        #expect(!String(decoding: try Data(contentsOf: capture), as: UTF8.self).contains("DO_NOT_LEAK"))

        // A later target's policy rejects the entire batch, even before that
        // page has a runtime. Do not dispatch the first button press.
        placeholders = [.init(key: "lazy", target: nil, visible: false, inputDenied: true)]
        _ = try call("input", ["events": [
            ["type": "tap", "key": "inc"], ["window": "lazy"], ["type": "tap", "key": "inc"]
        ]], error: .inputDenied)
        #expect(String(describing: try call("tree")).contains("count:2"))
        placeholders.removeAll()

        _ = try call("window.resize", ["width": 80, "height": 80], error: .window)
        _ = try call("window.foreground", error: .window)
        _ = try call("record.stop", error: .recording)
        _ = try call("quit", ["confirm": false], error: .guardRequired)
        _ = try call("quit", ["confirm": true], error: .window)
        _ = try call("window.appearance", ["scheme": "dark", "reduceMotion": true, "awaitFrame": true])
        let clock = try call("clock", ["mode": "virtual"])
        let step = try call("clock", ["advance": 0.25, "awaitFrame": false])
        let start = try #require(clock["t"] as? Double)
        let sampled = try #require(step["t"] as? Double)
        #expect(abs(sampled - start - 0.25) < 0.00001)
        #expect(controller.frameTime(key: "main", proposed: 88) == sampled)
        _ = try call("clock", ["mode": "wall"])
        let wall = RuneExecutionContext.hostUptime
        let resumed = controller.frameTime(key: "main", proposed: 88, wall: wall, scale: 0.25)
        let next = controller.frameTime(key: "main", proposed: 88, wall: wall + 1, scale: 0.25)
        #expect(abs(next - resumed - 0.25) < 0.00001)

        stack.openPage(page(key: "protected", deny: true))
        _ = stack.stepTopFrame()
        let windows = try call("windows")
        #expect(windows["defaultWindow"] as? String == "protected")
        let listed = try #require(windows["windows"] as? [InspectionObject])
        #expect(listed.first?["inputDenied"] as? Bool == true)
        #expect(listed.last?["shown"] as? Bool == false)
        _ = try call("snap", ["window": "main", "path": png.path], error: .window)
        _ = try call("input", ["type": "tap", "key": "inc"], error: .inputDenied)
        _ = try call("action", ["revision": 0, "key": "inc", "action": "click"], error: .inputDenied)
        _ = try call("input", ["window": "main", "type": "tap", "key": "inc", "awaitFrame": true], error: .window)
        _ = try call("input", ["window": "main", "events": [
            ["type": "tap", "key": "inc"], ["window": "protected"], ["type": "tap", "key": "inc"]
        ]], error: .inputDenied)

        try peer.write("{not-json")
        let malformed = try peer.read(pump: pump)
        #expect((malformed["error"] as? InspectionObject)?["code"] as? Int == InspectionErrorCode.parse.rawValue)
        try? peer.write(String(repeating: "x", count: RuneInspectionProtocol.maxRequestBytes + 64))
        let tooBig = try peer.read(pump: pump)
        #expect((tooBig["error"] as? InspectionObject)?["code"] as? Int == InspectionErrorCode.invalidRequest.rawValue)
    }

    @Test func detachCancelsWaitAndAllowsOnlyThatControllerToReattach() throws {
        let rt = Runtime(state: 0) { _, _ in el() }
        _ = rt.frame(at: 0)
        let page = MobileInspectionPage(key: "main", target: rt, visible: true, inputDenied: false, frame: 1)
        #if os(Linux)
        let endpoint = "localabstract:rune-\(UUID().uuidString)"
        #else
        let endpoint = "127.0.0.1:0"
        #endif
        let controller = try #require(MobileInspectionController.launch(explicit: nil, intent: endpoint, wake: wake, environment: nil))
        defer { controller.shutdown() }
        let old = try #require(controller.boundEndpoint)
        let peer = try LocalInspectorPeer(old)
        try peer.write(#"{"jsonrpc":"2.0","id":1,"method":"hello"}"#)
        let hello = try peer.read { controller.pump([page]) }
        #expect((hello["result"] as? InspectionObject)?["transport"] as? String == old.transport)
        try peer.write(#"{"jsonrpc":"2.0","id":42,"method":"wait","params":{"frame":99,"timeout":20}}"#)
        let start = ProcessInfo.processInfo.systemUptime
        let reply = try peer.read {
            controller.pump([page])
            if controller.session?.nextDeadline != nil { controller.detach() }
        }
        #expect(ProcessInfo.processInfo.systemUptime - start < 3)
        #expect(reply["id"] as? Int == 42)
        #expect((reply["error"] as? InspectionObject)?["code"] as? Int == InspectionErrorCode.shutdown.rawValue)
        #expect(throws: InspectionFailure.self) { try LocalInspectorPeer(old) }
        controller.attach()
        _ = try LocalInspectorPeer(try #require(controller.boundEndpoint))
        controller.shutdown()
        controller.attach()
        #expect(controller.boundEndpoint == nil)
        #expect(MobileInspectionController.launch(explicit: nil, wake: wake, environment: nil) == nil)
    }
}
#endif
