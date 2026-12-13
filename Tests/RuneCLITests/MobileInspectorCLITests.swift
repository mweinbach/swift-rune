import Foundation
import CRuneDev
import Testing
@testable import Rune
@testable import RuneCLI

@Suite("Mobile inspection from the local CLI")
struct MobileInspectorCLITests {
    @Test func remoteAndMalformedTunnelsAreUsageErrors() {
        for raw in ["localhost:7", "127.0.0.2:9", "0.0.0.0:21", "[::]:2345", "[::ffff:127.0.0.1]:1",
                    "127.0.0.1:65536", "127.0.0.1:30/", "192.168.2.3:90", "127.0.0.1:1\n"] {
            do {
                _ = try InspectClient(path: "tcp://" + raw).call("hello")
                Issue.record("accepted \(raw)")
            } catch let error as CLIError {
                #expect(error.code == 2)
            } catch {
                Issue.record("expected a usage error, received \(error)")
            }
        }
    }

    #if (os(Linux) || os(macOS) || os(Windows)) && (DEBUG || RUNE_TOOLING || RUNE_HOT)
    @Test(arguments: [false, true])
    func acceptedPeerCanFinishAfterListenerCloses(ipv6: Bool) throws {
        let family: Int32 = ipv6 ? 1 : 0
        var port: UInt16 = 0, error: Int32 = 0
        let listener = try #require(rune_dev_inspect_listen(family, &port, &error))
        var closed = false
        defer { if !closed { rune_dev_control_close(listener) } }
        #expect(port > 0 && error == 0)
        #expect(rune_dev_inspect_accept(listener, 5) == nil)
        let client = try #require(rune_dev_inspect_connect(family, port))
        defer { rune_dev_peer_close(client) }
        let peer = try #require(rune_dev_inspect_accept(listener, 1_000))
        defer { rune_dev_peer_close(peer) }
        rune_dev_control_close(listener)
        closed = true
        var byte: UInt8 = 0
        #expect(rune_dev_inspect_read(peer, &byte, 1, 5) == -1)
        let line = Array("hello\n".utf8)
        #expect(rune_dev_inspect_write(client, line, Int32(line.count)) == 1)
        for expected in line {
            try #require(rune_dev_inspect_read(peer, &byte, 1, 1_000) == 1)
            #expect(byte == expected)
        }
        #expect(rune_dev_inspect_write(peer, [0x0a], 1) == 1)
        #expect(rune_dev_inspect_read(client, &byte, 1, 1_000) == 1)
        #expect(byte == 0x0a)
    }

    @Test(arguments: [false, true])
    func forwardedTunnelUsesBoundedJSONLines(ipv6: Bool) throws {
        let wake = Waker()
        let server = try InspectionServer(endpoint: .tcp(ipv6: ipv6, port: 0), wake: wake)
        defer { server.shutdown() }
        let endpoint = try #require(server.boundEndpoint)
        #expect(endpoint.display.hasPrefix(ipv6 ? "tcp://[::1]:" : "tcp://127.0.0.1:"))
        wake.setCallback { [weak mailbox = server.mailbox] in
            for job in mailbox?.take() ?? [] {
                job.reply.success(InspectionWire.hello(defaultWindow: "main", windows: [], frame: 9, stdin: false,
                                                       backgroundLocked: false, transport: endpoint.transport))
            }
        }
        let client = InspectClient(path: endpoint.display)
        let result = try #require(try client.call("hello") as? [String: Any])
        #expect(result["transport"] as? String == "tcp-loopback")
        #expect(result["frame"] as? Int == 9)
        #expect(result["runeRev"] as? String == RuneInspectionProtocol.runeRevision)
    }
    #endif
}
