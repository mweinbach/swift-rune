// crates/rune-cli/src/inspect/tests.rs
#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import Rune
@testable import RuneCLI

@Suite("Inspection CLI local endpoints")
struct InspectionLoopbackTests {
    /// Exercise both ends of the protocol, including line framing, wake delivery,
    /// and the first handshake on a separate connection from the command.
    private func withEndpoint(long: Bool, _ test: (String) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("rune-cli-\(UUID())", isDirectory: true)
        let path = (long ? root.appendingPathComponent(String(repeating: "d", count: 126)) : root)
            .appendingPathComponent("inspect.sock")
        try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let wake = Waker()
        let server = try InspectionServer(path: path.path, wake: wake)
        defer { server.shutdown() }
        wake.setCallback { [weak mailbox = server.mailbox] in
            for job in mailbox?.take() ?? [] {
                switch job.request.method {
                case .hello:
                    var hello = InspectionWire.hello(defaultWindow: "main", windows: [], frame: 0,
                                                     stdin: false, backgroundLocked: false)
                    if long { hello["runeRev"] = "feedface99999999999999999999999999999999" }
                    job.reply.success(hello)
                case let .input(events, _):
                    guard events.count == 1, let event = events.first, case .move = event.action,
                          case let .xy(x, y) = event.position else {
                        job.reply.failure(.input, "expected a pointer move")
                        continue
                    }
                    job.reply.success(["x": x, "y": y])
                case let .snap(path, _):
                    job.reply.success(["receivedPath": path])
                default:
                    job.reply.failure(.methodNotFound, "unhandled method")
                }
            }
        }
        try test(path.path)
        #expect(server.mailbox.inflightCount == 0)
        server.shutdown()
        #expect(!files.fileExists(atPath: path.path))
    }

    @Test func inputRoundTripIncludesCoordinatesAndNoCompatibilityWarning() throws {
        try withEndpoint(long: false) { path in
            let command = try InspectCommand([
                "--socket", path, "input", #"{"type":"move","x":12,"y":19}"#,
            ])
            var warnings: [String] = []
            let result = try command.execute(stdin: { Data() }, forward: InspectClient(path: path).sendRPC,
                                             warning: { warnings.append($0) })
            let values = try #require(result as? [String: Any])
            #expect(values["x"] as? Int == 12)
            #expect(values["y"] as? Int == 19)
            #expect(warnings.isEmpty)
        }
    }

    @Test func longSocketPreservesCurrentDirectoryAndRelativeOutput() throws {
        let cwd = FileManager.default.currentDirectoryPath
        try withEndpoint(long: true) { path in
            #expect(path.utf8.count > 120)
            let command = try InspectCommand(["snap", "--socket", path, "relative-shot.png"])
            var warnings: [String] = []
            let result = try command.execute(stdin: { Data() }, forward: InspectClient(path: path).sendRPC,
                                             warning: { warnings.append($0) })
            let reply = try #require(result as? [String: Any])
            #expect(reply["receivedPath"] as? String == URL(fileURLWithPath: cwd).appendingPathComponent("relative-shot.png").path)
            #expect(warnings.count == 1 && warnings[0].contains("feedface9"))
        }
        #expect(FileManager.default.currentDirectoryPath == cwd)
    }
}
#endif
