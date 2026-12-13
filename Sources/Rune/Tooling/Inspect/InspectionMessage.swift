#if !os(WASI)
import Foundation

typealias InspectionObject = [String: Any]

enum InspectionErrorCode: Int, Sendable {
    case parse = -32700, invalidRequest = -32600, methodNotFound = -32601, invalidParams = -32602
    case overloaded = -32000, window = -32001, input = -32002, capture = -32003
    case timeout = -32004, shutdown = -32005, clock = -32006, staleRevision = -32007
    case actionRejected = -32008, inputDenied = -32009, guardRequired = -32010, recording = -32011
}

struct InspectionFailure: Error, LocalizedError {
    let code: InspectionErrorCode
    let message: String
    var errorDescription: String? { message }
    init(_ message: String, code: InspectionErrorCode = .invalidParams) {
        self.code = code
        self.message = message
    }

    @inline(never)
    static func diagnostic(_ message: @autoclosure () -> String,
                           code: InspectionErrorCode = .invalidParams) -> InspectionFailure {
        InspectionFailure(message(), code: code)
    }
}

/// An absent JSON-RPC id denotes a notification. An explicit `null` is an id
/// and must be echoed. Keep numeric ids in their original integer widths.
enum InspectionID: Sendable, Equatable {
    case null
    case string(String)
    case signed(Int64)
    case unsigned(UInt64)
    case double(Double)

    init(_ raw: Any) throws {
        if raw is NSNull { self = .null }
        else if let value = raw as? String { self = .string(value) }
        else if let number = raw as? NSNumber, !HeadlessRunner.isJSONBool(raw), number.doubleValue.isFinite {
            if let value = UInt64(number.stringValue) { self = .unsigned(value) }
            else if let value = Int64(number.stringValue) { self = .signed(value) }
            else { self = .double(number.doubleValue) }
        } else {
            throw InspectionFailure("request \"id\" must be a string, number, or null", code: .invalidRequest)
        }
    }

    var json: Any {
        switch self {
        case .null: NSNull()
        case .string(let value): value
        case .signed(let value): value
        case .unsigned(let value): value
        case .double(let value): value
        }
    }
}

enum InspectionWire {
    typealias Contract = RuneInspectionProtocol

    static func hello(defaultWindow: String?, windows: [InspectionObject], frame: UInt64,
                      stdin: Bool, backgroundLocked: Bool, transport: String? = nil) -> InspectionObject {
        #if os(Windows)
        let socket = "windows-named-pipe"
        #else
        let socket = "unix"
        #endif
        return [
            "protocol": Contract.name, "version": Contract.version, "minVersion": Contract.minimumVersion,
            "runeVersion": Contract.runeVersion, "runeRev": Contract.runeRevision, "transport": transport ?? (stdin ? "stdin" : socket),
            "backgroundLocked": backgroundLocked, "methods": Contract.methods, "defaultWindow": defaultWindow as Any,
            "windows": windows, "frame": frame,
        ]
    }

    static func success(id: InspectionID, result: Any) -> Data {
        encode(["jsonrpc": "2.0", "id": id.json, "result": result])
    }

    @inline(never)
    static func failure(id: InspectionID, code: InspectionErrorCode, message: String, data: Any? = nil) -> Data {
        var detail: InspectionObject = ["code": code.rawValue, "message": message]
        detail["data"] = data
        return encode(["jsonrpc": "2.0", "id": id.json, "error": detail])
    }

    static func encode(_ message: InspectionObject) -> Data {
        do {
            var line = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
            line.append(10)
            return line
        } catch {
            return Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32003,\"message\":\"cannot encode inspector reply\"}}\n".utf8)
        }
    }
}

enum InspectionMethod: Sendable {
    case hello, windows, tree
    case treeDiff(since: UInt64?, allowKeys: [String])
    case find(InspectionQuery)
    case action(InspectionAction)
    case captureSave(path: String, maxBytes: Int, allowKeys: [String], buildID: String?)
    case snap(path: String, rect: InspectionRect?)
    case input(events: [ScriptStep], paced: Bool)
    case wait(InspectionWait)
    case clock(mode: InspectionClockMode?, advance: Double?)
    case resize(width: Float, height: Float)
    case appearance(InspectionAppearance)
    case foreground(confirm: Bool)
    case recordStart(InspectionRecordConfig)
    case recordStop
    case quit(confirm: Bool)
}

struct InspectionRequest: Sendable {
    let id: InspectionID?
    let window: String?
    let method: InspectionMethod
    let awaitFrame: Bool
    let timeout: Double
}

struct InspectionQuery: Sendable {
    var role: String?, key: String?, testID: String?, label: String?, text: String?, within: String?
    var nth: UInt64?
    var limit = 20
}

struct InspectionAction: Sendable {
    enum Target: Equatable, Sendable { case key(String), nodeID(UInt32) }
    enum Kind: String, Sendable { case click, focus, expand, collapse, increment, decrement, scrollIntoView, contextMenu, custom }
    var revision: UInt64
    var target: Target
    var kind: Kind
    var customID: String?
}

struct InspectionRect: Sendable, Equatable {
    var x: Float, y: Float, width: Float, height: Float
}

struct InspectionWait: Sendable {
    var key: String?, text: String?
    var idle = false
    var frame: UInt64?
}

enum InspectionClockMode: String, Sendable { case wall, virtual }

struct InspectionAppearance: Sendable {
    enum Scheme: String, Sendable { case light, dark, system }
    var scheme: Scheme?
    var reduceMotion: Bool?, reduceTransparency: Bool?, increaseContrast: Bool?
    var textScale: Float?
}

struct InspectionRecordConfig: Sendable {
    enum Format: String, Sendable, CaseIterable { case mp4, mov, webm, gif }
    static let maxPixels = 4096 * 4096
    var path: String
    var format: Format
    var fps: Double = 30
    var maxDuration: Double = 60
    var maxFrames: UInt64 = 1_800
    var maxBytes: UInt64 = 128 * 1024 * 1024
    var seekable = false
}
#endif
