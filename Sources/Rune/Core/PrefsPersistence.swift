// crates/rune-core/src/prefs.rs
import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import CRuneWin32
#endif

extension PrefsError: CustomStringConvertible, LocalizedError {
    public var description: String {
        switch self {
        case .serialize(let why): "can't store the value: \(why)"
        case .quotaExceeded(let why): "preferences storage quota exceeded: \(why)"
        case .storageBlocked(let why): "preferences storage blocked: \(why)"
        case .io(let why): "can't save preferences: \(why)"
        }
    }

    public var errorDescription: String? { description }

    /// DOM exception names take priority over legacy numbers and messages.
    public static func classifyStorageError(name: String? = nil, code: UInt32? = nil,
                                            detail: String) -> PrefsError {
        switch name?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "QuotaExceededError", "NS_ERROR_DOM_QUOTA_REACHED": return .quotaExceeded(detail)
        case "SecurityError": return .storageBlocked(detail)
        default: break
        }
        switch code {
        case 22, 1014: return .quotaExceeded(detail)
        case 18: return .storageBlocked(detail)
        default: break
        }
        if detail.contains("QuotaExceededError") || detail.contains("NS_ERROR_DOM_QUOTA_REACHED") {
            return .quotaExceeded(detail)
        }
        let lower = detail.lowercased()
        if detail.contains("SecurityError") || detail == "no window" || detail == "no localStorage" ||
            ["storage disabled", "storage is disabled", "storage blocked", "storage is blocked",
             "access is denied", "private browsing", "operation is insecure"].contains(where: lower.contains) {
            return .storageBlocked(detail)
        }
        return .io(detail)
    }

    static func ioError(_ error: Error, depth: Int = 0) -> PrefsError {
        if let failure = error as? PrefsError { return failure }
        if let failure = error as? StringStoreError { return failure.prefsError }
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == CocoaError.fileWriteOutOfSpace.rawValue {
            return .quotaExceeded(e.localizedDescription)
        }
        #if os(Windows)
        if e.domain == "RuneWin32Error" && [39, 112, 1295].contains(e.code) {
            return .quotaExceeded(e.localizedDescription)
        }
        #elseif !os(WASI)
        if e.domain == NSPOSIXErrorDomain && (e.code == Int(ENOSPC) || e.code == Int(EDQUOT)) {
            return .quotaExceeded(e.localizedDescription)
        }
        #endif
        if depth < 4, let nested = e.userInfo[NSUnderlyingErrorKey] as? NSError, nested !== e,
           case .quotaExceeded = ioError(nested, depth: depth + 1) {
            return .quotaExceeded(e.localizedDescription)
        }
        return .io(e.localizedDescription)
    }
}

enum PrefsMutation {
    case set(String, Data)
    case remove(String)
    case clear

    @discardableResult
    func apply(to values: inout [String: Data]) -> Bool {
        switch self {
        case .set(let key, let value):
            values[key] = value
            return true
        case .remove(let key):
            return values.removeValue(forKey: key) != nil
        case .clear:
            values.removeAll()
            return true
        }
    }
}

enum PrefsPersistence {
    static func decode(_ raw: Data) -> [String: Data]? {
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        return try? object.mapValues {
            try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys])
        }
    }

    static func encode(_ snapshot: [String: Data], pretty: Bool = false) throws -> Data {
        if snapshot.isEmpty { return Data("{}".utf8) }
        do {
            let object = try snapshot.mapValues {
                try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed)
            }
            return try JSONSerialization.data(withJSONObject: object,
                                               options: pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys])
        } catch { throw PrefsError.serialize(error.localizedDescription) }
    }

    /// Readers use the shared sidecar if it already exists. They never make
    /// directories, and only upgrade on corrupt input after a second read.
    private static func withFileLock<T>(_ file: URL, exclusive: Bool, _ body: () throws -> T) throws -> T {
        #if os(WASI)
        throw PrefsError.io("prefs files are unsupported on web")
        #else
        if exclusive {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        let lock = file.appendingPathExtension("lock")
        #if os(Windows)
        var handle: UnsafeMutableRawPointer?
        let code = (Array(lock.path.utf16) + [0]).withUnsafeBufferPointer {
            rune_win_prefs_lock($0.baseAddress, exclusive ? 1 : 0, &handle)
        }
        guard code == 0 else {
            throw NSError(domain: "RuneWin32Error", code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: "LockFileEx failed with Windows error \(code)"
            ])
        }
        defer { rune_win_prefs_unlock(handle) }
        #else
        let fd = open(lock.path, (exclusive ? O_CREAT | O_RDWR : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            if !exclusive && errno == ENOENT { return try body() }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = close(fd) }
        while flock(fd, exclusive ? LOCK_EX : LOCK_SH) != 0 {
            if errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        #endif
        return try body()
        #endif
    }

    private enum InvalidFile: Error { case corrupt }

    private static func read(_ file: URL, exclusive: Bool) throws -> [String: Data]? {
        let raw: Data
        do { raw = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        if let map = decode(raw) { return map }
        guard exclusive else { throw InvalidFile.corrupt }
        let bad = file.appendingPathExtension("bad")
        do { try Prefs.renameReplace(from: file, to: bad) }
        catch {
            try writeAtomic(raw, to: bad)
            try? FileManager.default.removeItem(at: file)
        }
        return nil
    }

    static func load(_ file: URL) throws -> [String: Data] {
        do {
            return try withFileLock(file, exclusive: false) { try read(file, exclusive: false) ?? [:] }
        } catch InvalidFile.corrupt {
            return try withFileLock(file, exclusive: true) { try read(file, exclusive: true) ?? [:] }
        }
    }

    static func mutate(_ file: URL, _ mutation: PrefsMutation, empty: Bool) throws -> [String: Data] {
        #if !os(WASI)
        switch mutation {
        case .clear:
            if !FileManager.default.fileExists(atPath: file.path) { return [:] }
        case .remove where empty:
            if !FileManager.default.fileExists(atPath: file.path) { return [:] }
        default: break
        }
        #endif
        return try withFileLock(file, exclusive: true) {
            let existing = try read(file, exclusive: true)
            var result = existing ?? [:]
            if mutation.apply(to: &result) {
                try writeAtomic(try encode(result, pretty: true), to: file)
            }
            return result
        }
    }

    private static func writeAtomic(_ data: Data, to file: URL) throws {
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".prefs.\(UUID().uuidString).tmp")
        do {
            try data.write(to: tmp, options: [.withoutOverwriting])
            try Prefs.renameReplace(from: tmp, to: file)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}
