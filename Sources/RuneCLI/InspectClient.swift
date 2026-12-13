import CRuneDev
import Foundation
import Rune

/// One bounded JSON-RPC line per connection. Transport errors remain distinct
/// from server errors so callers can report the server's code to an MCP peer.
struct InspectClient {
    typealias Object = [String: Any]
    static let maxReplyBytes = 8 * 1024 * 1024
    static let maxRequestBytes = RuneInspectionProtocol.maxRequestBytes
    var path: String

    func call(_ method: String, parameters: Object = [:], id: Int = 1) throws -> Any {
        let response = try sendRPC(["jsonrpc": "2.0", "method": method, "params": parameters, "id": id])
        if let error = response["error"] as? Object {
            let code = CLIJSON.number(error["code"])?.stringValue ?? "unknown"
            let message = CLIJSON.terminal(error["message"] as? String ?? "unknown error")
            throw CLIError("\(method) failed (\(code)): \(message)")
        }
        guard let result = response["result"] else { throw CLIError("inspector returned neither result nor error") }
        return result
    }

    func sendRPC(_ request: Object) throws -> Object {
        let message = try CLIJSON.encode(request, pretty: false)
        guard message.utf8.count <= Self.maxRequestBytes else { throw CLIError("inspector request exceeds 1 MiB") }
        let line = Array((message + "\n").utf8)
        let response: [UInt8]
        if path.hasPrefix("tcp://") {
            let endpoint: MobileInspectionEndpoint
            do { endpoint = try MobileInspectionEndpoint(path) }
            catch { throw CLIError.usage(error.description) }
            guard case .tcp(let ipv6, let port) = endpoint else {
                throw CLIError.usage("tcp:// requires a literal loopback address")
            }
            guard let peer = rune_dev_inspect_connect(ipv6 ? 1 : 0, port) else {
                throw CLIError("failed to connect to \(path)")
            }
            defer { rune_dev_peer_close(peer) }
            guard rune_dev_inspect_write(peer, line, Int32(line.count)) != 0 else {
                throw CLIError("failed to write to \(path)")
            }
            let timeout = UInt32(Self.timeout(request) * 1000)
            response = try Self.readLine { bytes in
                let n = rune_dev_inspect_read(peer, bytes.baseAddress, Int32(bytes.count), timeout)
                guard n >= 0 else { throw CLIError("failed to read reply from \(path)") }
                return Int(n)
            }
        } else {
            response = try exchange(line, timeout: Self.timeout(request))
        }
        guard let reply = try JSONSerialization.jsonObject(with: Data(response)) as? Object else {
            throw CLIError("invalid JSON-RPC reply")
        }
        return reply
    }

    static func timeout(_ request: Object) -> Double {
        let params = request["params"] as? Object
        guard let interval = CLIJSON.number(params?["timeout"])?.doubleValue, interval.isFinite, interval >= 0 else { return 30 }
        return min(310, max(30, interval + 5))
    }

    static func validateUnixPath(_ path: String) throws {
        guard !path.isEmpty else { throw CLIError.usage("Unix inspect socket path must not be empty") }
        guard !path.utf8.contains(0) else { throw CLIError.usage("Unix inspect socket path must not contain NUL bytes") }
        guard let last = path.split(separator: "/", omittingEmptySubsequences: false).last, !last.isEmpty, last != ".", last != ".."
        else { throw CLIError.usage("Unix inspect socket path must end with a socket filename") }
    }

    static func windowsPipe(_ path: String) throws -> String {
        guard let name = RuneInspectionProtocol.localPipeName(path) else {
            throw CLIError.usage("Windows inspection requires a local named pipe starting with \\\\.\\pipe\\ within 256 UTF-16 units")
        }
        return name
    }

    static func readLine(_ read: (UnsafeMutableRawBufferPointer) throws -> Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var line: [UInt8] = []
        while true {
            let n = try buffer.withUnsafeMutableBytes(read)
            guard n > 0 else {
                if !line.isEmpty { return line }
                throw CLIError("inspector socket closed before replying")
            }
            let slice = buffer[..<n]
            let end = slice.firstIndex(of: 10) ?? n
            guard end <= maxReplyBytes - line.count else { throw CLIError("inspector reply exceeds 8 MiB") }
            line.append(contentsOf: buffer[..<end])
            if end < n { return line }
        }
    }
}
