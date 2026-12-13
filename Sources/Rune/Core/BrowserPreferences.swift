#if os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText
import Foundation

/// One synchronous operation copies an exact UTF-8 snapshot even when the
/// browser value changes before Swift can allocate the receiving buffer.
struct BrowserPreferences: StringStore {
    private func run(_ op: Int32, _ key: String, _ value: String = "") -> Result<String?, StringStoreError> {
        var size: UInt32 = 0
        let status = key.withCString { keyPtr in
            value.withCString { valuePtr in
                rune_browser_storage_op(op, keyPtr, key.utf8.count, valuePtr, value.utf8.count, &size)
            }
        }
        if status == 0 { return .success(nil) }
        guard let count = Int(exactly: size) else { return .failure("storage response too large") }
        var bytes = [UInt8](repeating: 0, count: count)
        let copied = bytes.withUnsafeMutableBufferPointer {
            rune_browser_storage_read($0.baseAddress, $0.count)
        }
        guard copied == 1 else { return .failure("failed to read storage response") }
        let detail = String(decoding: bytes, as: UTF8.self)
        switch status {
        case 1: return .success(detail)
        case -2: return .failure(.quotaExceeded(detail))
        case -3: return .failure(.storageBlocked(detail))
        default: return .failure(StringStoreError(detail))
        }
    }

    func get(_ key: String) -> Result<String?, StringStoreError> { run(0, key) }
    func set(_ key: String, value: String) -> Result<Void, StringStoreError> { run(1, key, value).map { _ in } }
    func remove(_ key: String) -> Result<Void, StringStoreError> { run(2, key).map { _ in } }

    struct Response: Sendable {
        var flag: Bool?
        var estimate: StorageEstimate?
    }

    private typealias Completion = CheckedContinuation<Response?, Never>
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counter: UInt32 = 0
    nonisolated(unsafe) private static var pending: [UInt32: Completion] = [:]

    static func request(_ operation: Int32) async -> Response? {
        await withCheckedContinuation { completion in
            let token = lock.withLock {
                repeat { counter &+= 1 } while counter == 0 || pending[counter] != nil
                pending[counter] = completion
                return counter
            }
            if rune_browser_storage_request(operation, token) == 0 {
                complete(token, response: nil)
            }
        }
    }

    static func complete(_ token: UInt32, response: Response?) {
        let completion = lock.withLock { pending.removeValue(forKey: token) }
        completion?.resume(returning: response)
    }

    static func cancelRequests() {
        let active = lock.withLock {
            defer { pending = [:] }
            return pending
        }
        for completion in active.values { completion.resume(returning: nil) }
    }
}

@_cdecl("rune_web_storage_completed")
public func runeWebStorageCompleted(_ token: UInt32, _ status: Int32, _ usage: Double, _ quota: Double) {
    let result: BrowserPreferences.Response?
    switch status {
    case 0, 1: result = .init(flag: status == 1)
    case 2: result = .init(estimate: StorageEstimate.parse(usage: usage, quota: quota))
    default: result = nil
    }
    BrowserPreferences.complete(token, response: result)
}
#endif
