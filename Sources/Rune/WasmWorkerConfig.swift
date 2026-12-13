import Foundation

/// A zero-import guest allocates input by byte count, executes a request
/// of that length, and exposes the output pointer and linear memory.
public struct WasmWorkerExports: Equatable, Sendable {
    public var alloc: String
    public var call: String
    public var outPtr: String
    public var memory: String

    public init(
        alloc: String = "alloc_input", call: String = "run", outPtr: String = "out_ptr", memory: String = "memory"
    ) {
        self.alloc = alloc
        self.call = call
        self.outPtr = outPtr
        self.memory = memory
    }

    /// ABI used by the bundled ratex-math guest.
    public static func mathCompat() -> Self { Self(call: "render_tex") }

    var names: [String] { [alloc, call, outPtr, memory] }

    public func validate() throws(WasmWorkerError) {
        for name in names where !Self.isValid(name) {
            throw .invalidConfig("invalid wasm export identifier")
        }
    }

    static func isValid(_ name: String) -> Bool {
        func start(_ c: UInt8) -> Bool {
            (0x41...0x5a).contains(c) || (0x61...0x7a).contains(c) || c == 0x5f || c == 0x24
        }
        let bytes = name.utf8
        guard let first = bytes.first, start(first), bytes.count <= 128 else { return false }
        return bytes.dropFirst().allSatisfy { start($0) || (0x30...0x39).contains($0) }
    }
}

public enum WasmWorkerStatus: Equatable, Sendable {
    case unloaded, loading, idle, starting, ready, busy, backoff, failed, disposed
}

public enum WasmWorkerError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidConfig(String), invalidModule(String), fetchFailed
    case inputTooLarge(length: Int, max: Int), outputTooLarge(length: UInt32, max: Int)
    case queueFull(capacity: Int)
    case initFailed, initTimedOut, requestTimedOut, workerCrashed, guestFailed
    case wire(WasmWorkerWire.Error), disposed

    public var description: String {
        switch self {
        case .invalidConfig(let reason): return "invalid wasm worker config: \(reason)"
        case .invalidModule(let reason): return "invalid wasm module: \(reason)"
        case .fetchFailed: return "failed to fetch wasm module"
        case .inputTooLarge(let n, let max): return "request input \(n) B exceeds max cap \(max) B"
        case .outputTooLarge(let n, let max): return "worker output \(n) B exceeds max cap \(max) B"
        case .queueFull(let n): return "wasm worker request queue is full (capacity \(n))"
        case .initFailed: return "wasm worker failed to initialize module"
        case .initTimedOut: return "wasm worker timed out during initialization"
        case .requestTimedOut: return "wasm worker request timed out"
        case .workerCrashed: return "wasm worker crashed"
        case .guestFailed: return "wasm guest reported an error"
        case .wire(let error): return "wasm worker wire error: \(error)"
        case .disposed: return "wasm worker has been terminated"
        }
    }
}

/// Deadlines are in milliseconds. The queue limit counts buffered requests,
/// in addition to at most one running request per worker.
public struct WasmWorkerConfig: Sendable, Equatable {
    public static let wasmMagic: [UInt8] = [0, 0x61, 0x73, 0x6d]
    public static let minWasmBytes = 8
    public static let defaultMaxWasmBytes: Int = 4 * 1024 * 1024
    public static let defaultMaxInputBytes: Int = 64 * 1024
    public static let defaultMaxOutputBytes: Int = 1024 * 1024
    public static let defaultMaxQueued: Int = 64
    public static let defaultFetchTimeoutMS: UInt32 = 30_000
    public static let defaultInitDeadlineMS: UInt32 = 5_000
    public static let defaultRequestDeadlineMS: UInt32 = 250
    public static let defaultMaxBackoffMS: UInt32 = 8_000

    public var maxWasmBytes: Int
    public var maxInputBytes: Int
    public var maxOutputBytes: Int
    public var maxQueued: Int
    public var fetchTimeoutMS: UInt32
    public var initDeadlineMS: UInt32
    public var requestDeadlineMS: UInt32
    public var maxBackoffMS: UInt32
    public var exports: WasmWorkerExports

    public init(
        maxWasmBytes: Int = WasmWorkerConfig.defaultMaxWasmBytes, maxInputBytes: Int = WasmWorkerConfig.defaultMaxInputBytes,
        maxOutputBytes: Int = WasmWorkerConfig.defaultMaxOutputBytes, maxQueued: Int = WasmWorkerConfig.defaultMaxQueued,
        fetchTimeoutMS: UInt32 = WasmWorkerConfig.defaultFetchTimeoutMS, initDeadlineMS: UInt32 = WasmWorkerConfig.defaultInitDeadlineMS,
        requestDeadlineMS: UInt32 = WasmWorkerConfig.defaultRequestDeadlineMS, maxBackoffMS: UInt32 = WasmWorkerConfig.defaultMaxBackoffMS,
        exports: WasmWorkerExports = .init()
    ) {
        self.maxWasmBytes = maxWasmBytes
        self.maxInputBytes = maxInputBytes
        self.maxOutputBytes = maxOutputBytes
        self.maxQueued = maxQueued
        self.fetchTimeoutMS = fetchTimeoutMS
        self.initDeadlineMS = initDeadlineMS
        self.requestDeadlineMS = requestDeadlineMS
        self.maxBackoffMS = maxBackoffMS
        self.exports = exports
    }

    public func validate() throws(WasmWorkerError) {
        guard maxWasmBytes >= Self.minWasmBytes && maxWasmBytes <= UInt32.max else {
            throw .invalidConfig("max_wasm_bytes out of valid range")
        }
        guard maxInputBytes > 0 && maxInputBytes <= UInt32.max else {
            throw .invalidConfig("max_input_bytes out of valid range")
        }
        guard maxOutputBytes > 0 && maxOutputBytes <= UInt32.max else {
            throw .invalidConfig("max_output_bytes out of valid range")
        }
        guard maxQueued > 0 else { throw .invalidConfig("max_queued must be at least 1") }
        guard fetchTimeoutMS != 0 else { throw .invalidConfig("fetch_timeout_ms must be non-zero") }
        guard initDeadlineMS != 0 else { throw .invalidConfig("init_deadline_ms must be non-zero") }
        guard requestDeadlineMS != 0 else { throw .invalidConfig("request_deadline_ms must be non-zero") }
        try exports.validate()
    }

    public func withMaxWasmBytes(_ value: Int) -> Self {
        var copy = self
        copy.maxWasmBytes = value
        return copy
    }

    public func withMaxInputBytes(_ value: Int) -> Self {
        var copy = self
        copy.maxInputBytes = value
        return copy
    }

    public func withMaxOutputBytes(_ value: Int) -> Self {
        var copy = self
        copy.maxOutputBytes = value
        return copy
    }

    public func withMaxQueued(_ value: Int) -> Self {
        var copy = self
        copy.maxQueued = value
        return copy
    }

    public func withFetchTimeoutMS(_ value: UInt32) -> Self {
        var copy = self
        copy.fetchTimeoutMS = value
        return copy
    }

    public func withInitDeadlineMS(_ value: UInt32) -> Self {
        var copy = self
        copy.initDeadlineMS = value
        return copy
    }

    public func withRequestDeadlineMS(_ value: UInt32) -> Self {
        var copy = self
        copy.requestDeadlineMS = value
        return copy
    }

    public func withMaxBackoffMS(_ value: UInt32) -> Self {
        var copy = self
        copy.maxBackoffMS = value
        return copy
    }

    public func withExports(_ value: WasmWorkerExports) -> Self {
        var copy = self
        copy.exports = value
        return copy
    }

    public func validateWasmBytes(_ bytes: [UInt8]) throws(WasmWorkerError) {
        guard bytes.count >= Self.minWasmBytes else { throw .invalidModule("wasm payload shorter than 8-byte header") }
        guard bytes.count <= maxWasmBytes else { throw .invalidModule("wasm payload exceeds max_wasm_bytes") }
        guard bytes.starts(with: Self.wasmMagic) else { throw .invalidModule("wasm payload missing \\0asm magic") }
    }

    public static func validateModuleURL(_ raw: String) throws(WasmWorkerError) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty && value.utf8.count <= 4096 else {
            throw .invalidConfig("module URL must be non-empty and <= 4096 bytes")
        }
        guard !value.utf8.contains(where: { $0 < 0x20 || $0 == 0x7f }) else {
            throw .invalidConfig("module URL contains control characters")
        }
        let lower = value.lowercased()
        guard !["javascript:", "data:", "vbscript:"].contains(where: lower.hasPrefix) else {
            throw .invalidConfig("disallowed module URL scheme")
        }
        return value
    }
}
