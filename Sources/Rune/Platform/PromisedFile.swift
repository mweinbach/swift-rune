import Foundation

/// A lazy outbound file. Copies of the same promise share the writer and its cached result.
/// On macOS, Finder requests the contents on a background queue after the user drops the file.
public struct PromisedFile: Sendable, Equatable {
    public let name: String
    public private(set) var mimeType: String?
    public private(set) var size: UInt64?
    private let storage: Storage

    public init(_ name: String, write: @escaping @Sendable (URL) throws -> Void) {
        self.name = Self.sanitize(name)
        self.storage = Storage(write)
    }

    public static func bytes(_ name: String, produce: @escaping @Sendable () throws -> Data) -> Self {
        Self(name) { url in try produce().write(to: url) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.storage === rhs.storage && lhs.name == rhs.name && lhs.mimeType == rhs.mimeType && lhs.size == rhs.size
    }

    public func mime(_ type: String) -> Self {
        var copy = self
        if DragItem.isValidMime(type) { copy.mimeType = type }
        return copy
    }

    public func sizeHint(_ bytes: UInt64) -> Self {
        var copy = self
        copy.size = bytes
        return copy
    }

    /// Called once on the writing thread if producing the contents fails.
    public func onError(_ callback: @escaping @Sendable (any Error) -> Void) -> Self {
        storage.condition.lock()
        if storage.write != nil { storage.onError = callback }
        storage.condition.unlock()
        return self
    }

    private final class Storage: @unchecked Sendable {
        let condition = NSCondition()
        var write: (@Sendable (URL) throws -> Void)?
        var onError: (@Sendable (any Error) -> Void)?
        var result: Result<URL, any Error>?

        init(_ writer: @escaping @Sendable (URL) throws -> Void) { write = writer }
    }

    /// Run the writer once. Concurrent requests wait for the original, then reuse that file.
    public func fulfill(to url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        storage.condition.lock()
        guard let write = storage.write else {
            while storage.result == nil { storage.condition.wait() }
            let result = storage.result!
            storage.condition.unlock()
            let previous = try result.get()
            if previous != url { try FileManager.default.copyItem(at: previous, to: url) }
            return
        }
        storage.write = nil
        let onError = storage.onError
        storage.onError = nil
        storage.condition.unlock()

        let result = Result { try write(url); return url }
        storage.condition.lock()
        storage.result = result
        storage.condition.broadcast()
        storage.condition.unlock()
        if case let .failure(error) = result {
            onError?(error)
            throw error
        }
    }

    /// Produce a single safe POSIX and Windows leaf, preserving a short extension on truncation.
    static func sanitize(_ raw: String) -> String {
        var leaf = ""
        let forbidden: Set<Unicode.Scalar> = ["<", ">", ":", "\"", "|", "?", "*"]
        var separator = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar.properties.isBidiControl { continue }
            if scalar == "/" || scalar == "\\" { separator = true; continue }
            if separator { leaf = ""; separator = false }
            leaf.unicodeScalars.append(forbidden.contains(scalar) ? "_" : scalar)
        }
        leaf = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        while leaf.last == "." || leaf.last?.isWhitespace == true { leaf.removeLast() }
        guard !leaf.isEmpty else { return "file" }
        let stem = leaf.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
        if ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(stem)
            || (stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT"))
                && ("1"..."9").contains(String(stem.suffix(1)))) {
            leaf = "_" + leaf
        }
        // A scalar uses at least as many UTF-8 bytes as UTF-16 units.
        guard leaf.utf8.count > 255 else { return leaf }
        var ext = ""
        if let i = leaf.lastIndex(of: "."), i != leaf.startIndex, leaf[i...].utf8.count <= 64 {
            ext = String(leaf[i...])
        }
        var prefix = ""
        for scalar in leaf.unicodeScalars {
            guard prefix.utf8.count + scalar.utf8.count + ext.utf8.count <= 255 else { break }
            prefix.unicodeScalars.append(scalar)
        }
        var result = prefix + ext
        while result.last == "." || result.last?.isWhitespace == true { result.removeLast() }
        return result.isEmpty ? "file" : result
    }
}

extension DragItem {
    public func promise(_ name: String, write: @escaping @Sendable (URL) throws -> Void) -> Self {
        promisedFile(PromisedFile(name, write: write))
    }

    public func promiseBytes(_ name: String, produce: @escaping @Sendable () throws -> Data) -> Self {
        promisedFile(.bytes(name, produce: produce))
    }

    public func promisedFile(_ promise: PromisedFile) -> Self {
        var copy = self
        copy.promises.append(promise)
        return copy
    }
}

/// AppKit can report a successful operation after Escape, or request file contents after
/// a successful drag ended. Share the cancellation decision with the promise queue.
final class MacOSDragSessionState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var ended = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    var isEnded: Bool { lock.withLock { ended } }

    func escape() {
        lock.lock()
        if !ended { cancelled = true }
        lock.unlock()
    }

    func finish(_ outcome: DragOutcome) -> DragOutcome? {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return nil }
        ended = true
        let escaped = cancelled
        if outcome == .cancelled || outcome == .notAccepted || outcome == .escaped { cancelled = true }
        return escaped ? .cancelled : outcome
    }

    func fulfill(_ file: PromisedFile, to destination: URL) throws {
        guard !isCancelled else { throw CocoaError(.userCancelled) }
        try file.fulfill(to: destination)
    }
}

/// A local AppKit monitor sees Escape before the window. Let AppKit end native tracking,
/// suppress the matching event and key-up in Rune, and leave a new Escape press alone.
struct MacOSDragEscapeFilter {
    private var latched = false
    private var monitoredTime: Double?

    mutating func retireIfStale(_ state: MacOSDragSessionState?, primaryDown: Bool) -> Bool {
        guard let state, !state.isEnded, !primaryDown else { return false }
        if !state.isCancelled { latched = false }
        monitoredTime = nil
        return true
    }

    mutating func monitor(_ state: MacOSDragSessionState, timestamp: Double) {
        guard !state.isCancelled, !state.isEnded else { return }
        state.escape()
        latched = true
        monitoredTime = timestamp > 0 && timestamp.isFinite ? timestamp : nil
    }

    mutating func consume(_ state: MacOSDragSessionState?, pressed: Bool, repeating: Bool, timestamp: Double) -> Bool {
        defer { monitoredTime = nil }
        if pressed && !repeating && monitoredTime == timestamp { return true }
        if pressed, let state, !state.isCancelled, !state.isEnded {
            state.escape()
            latched = true
            return true
        }
        guard latched else { return false }
        if !pressed { latched = false; return true }
        if repeating { return true }
        latched = false
        return false
    }
}
