import Foundation
import RuneRef

/// Portable per-window state. Android's Activity bundle must leave room for
/// the system's own view hierarchy, navigation state and other components.
public let maxSavedStateBytes = 256 * 1024

public struct SavedState: Sendable, Equatable {
    public static let maxBytes = maxSavedStateBytes
    private let storage: [UInt8]

    public init?(_ bytes: [UInt8]) {
        guard bytes.count <= Self.maxBytes else { return nil }
        storage = bytes
    }

    public static func new(_ bytes: [UInt8]) -> Self? { Self(bytes) }
    public func asBytes() -> [UInt8] { storage }
    public consuming func intoBytes() -> [UInt8] { storage }
    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
}

/// The RNSS0001 envelope uses unsigned little-endian lengths. Validate all
/// counts and the BLAKE3 checksum before dispatching any page callbacks.
struct SavedStateBundle: Sendable {
    static let magic = Array("RNSS0001".utf8)
    static let headerLength = 44
    static let maxKeys = 64
    static let maxKeyBytes = 256
    var visibleStack: [String] = []
    var entries: [(String, [UInt8])] = []
    var rawRoot = false

    enum EncodeError: Error, Equatable { case empty, invalidStructure, oversized }

    func bytes(for key: String) -> [UInt8]? {
        entries.first { $0.0.utf8.elementsEqual(key.utf8) }?.1
    }

    mutating func take(_ key: String, root: Bool = false) -> [UInt8]? {
        if rawRoot && root && !entries.isEmpty { return entries.removeFirst().1 }
        guard let i = entries.firstIndex(where: { $0.0.utf8.elementsEqual(key.utf8) }) else { return nil }
        return entries.remove(at: i).1
    }

    static func validKey(_ key: String) -> Bool { (1...maxKeyBytes).contains(key.utf8.count) }

    func encode() throws -> [UInt8] {
        guard !entries.isEmpty || visibleStack.count > 1 else { throw EncodeError.empty }
        guard entries.count <= Self.maxKeys, visibleStack.count <= Self.maxKeys else {
            throw EncodeError.invalidStructure
        }
        var bytes = Self.headerLength + 8
        for key in visibleStack {
            guard Self.validKey(key) else { throw EncodeError.invalidStructure }
            bytes += 4 + key.utf8.count
        }
        for (key, payload) in entries {
            guard Self.validKey(key), !payload.isEmpty else { throw EncodeError.invalidStructure }
            guard payload.count <= maxSavedStateBytes else { throw EncodeError.oversized }
            bytes += 8 + key.utf8.count + payload.count
        }
        guard bytes <= maxSavedStateBytes else { throw EncodeError.oversized }
        var body: [UInt8] = []
        body.reserveCapacity(bytes - Self.headerLength)
        func integer(_ value: Int) {
            withUnsafeBytes(of: UInt32(value).littleEndian) { body.append(contentsOf: $0) }
        }
        func name(_ key: String) {
            integer(key.utf8.count)
            body.append(contentsOf: key.utf8)
        }
        integer(visibleStack.count)
        for key in visibleStack { name(key) }
        integer(entries.count)
        for (key, payload) in entries {
            name(key)
            integer(payload.count)
            body += payload
        }
        var envelope = Self.magic
        envelope.reserveCapacity(bytes)
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { envelope.append(contentsOf: $0) }
        envelope += Blake3.hash(body)
        envelope += body
        return envelope
    }

    static func decode(_ bytes: [UInt8]) -> Self? {
        guard !bytes.isEmpty, bytes.count <= maxSavedStateBytes else { return nil }
        guard bytes.starts(with: magic) else { return Self(entries: [("main", bytes)], rawRoot: true) }
        guard bytes.count >= headerLength else { return nil }
        var cursor = magic.count
        func readInt() -> Int? {
            guard bytes.count - cursor >= 4 else { return nil }
            defer { cursor += 4 }
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self) }
            return Int(exactly: UInt32(littleEndian: value))
        }
        func readValue(limit: Int) -> ArraySlice<UInt8>? {
            guard let n = readInt(), n > 0, n <= limit, n <= bytes.count - cursor else { return nil }
            defer { cursor += n }
            return bytes[cursor..<(cursor + n)]
        }
        func readKey() -> String? {
            guard let slice = readValue(limit: maxKeyBytes) else { return nil }
            return String(bytes: slice, encoding: .utf8)
        }
        guard readInt() == bytes.count - headerLength,
              bytes[12..<headerLength].elementsEqual(Blake3.hash(Array(bytes[headerLength...]))) else { return nil }
        cursor = headerLength
        guard let n = readInt(), n <= maxKeys else { return nil }
        var bundle = Self()
        for _ in 0..<n {
            guard let key = readKey() else { return nil }
            bundle.visibleStack.append(key)
        }
        guard let count = readInt(), count <= maxKeys, count + n > 0 else { return nil }
        for _ in 0..<count {
            guard let key = readKey(), let value = readValue(limit: maxSavedStateBytes) else { return nil }
            bundle.entries.append((key, Array(value)))
        }
        return cursor == bytes.count ? bundle : nil
    }
}

enum SavedStateScope {
    @TaskLocal static var staged: SavedStateBundle?
    static func withBytes<T>(_ bytes: [UInt8]?, _ body: () throws -> T) rethrows -> T {
        try $staged.withValue(bytes.flatMap(SavedStateBundle.decode), operation: body)
    }
}

enum SavedStateResult {
    case empty, oversized, bytes([UInt8])
}

struct SavedStateHooks<State> {
    var save: ((State) -> [UInt8])?
    var restore: ((inout State, [UInt8]) -> Void)?
    private(set) var initial: [UInt8]?
    private var staged = false

    init() {
        if let bundle = SavedStateScope.staged {
            staged = true
            initial = bundle.bytes(for: "main")
        }
    }

    mutating func rebind(_ key: String) {
        if staged { initial = SavedStateScope.staged?.bytes(for: key) }
    }

    mutating func setInitial(_ bytes: [UInt8]) {
        staged = false
        initial = Self.valid(bytes) ? bytes : nil
    }

    static func valid(_ bytes: [UInt8]) -> Bool { !bytes.isEmpty && bytes.count <= maxSavedStateBytes }

    func snapshot(_ state: State) -> SavedStateResult {
        guard let bytes = save?(state), !bytes.isEmpty else { return .empty }
        return bytes.count <= maxSavedStateBytes ? .bytes(bytes) : .oversized
    }

    func restoreInitial(_ state: inout State) {
        if let initial { restore?(&state, initial) }
    }

    mutating func apply(_ bytes: [UInt8], to runtime: Runtime<State>) -> Bool {
        guard Self.valid(bytes) else { return false }
        guard let restore else { setInitial(bytes); return false }
        runtime.update { state, _ in restore(&state, bytes) }
        initial = nil
        return true
    }
}

public final class SavedStateRuntime<State> {
    public let runtime: Runtime<State>
    private var hooks: SavedStateHooks<State>
    init(_ runtime: Runtime<State>, hooks: SavedStateHooks<State>) {
        self.runtime = runtime
        self.hooks = hooks
        if hooks.restore != nil { self.hooks.setInitial([]) }
    }

    public var state: State {
        get { runtime.state }
        set { runtime.update { state, _ in state = newValue } }
    }

    public func saveState() -> [UInt8]? {
        guard case let .bytes(bytes) = runtime.withTurnRead({ hooks.snapshot($0) }) else { return nil }
        return bytes
    }

    @discardableResult public func restoreSavedState(_ bytes: [UInt8]) -> Bool {
        hooks.apply(bytes, to: runtime)
    }

    @discardableResult public func setOnRestoreState(_ body: @escaping (inout State, [UInt8]) -> Void) -> Bool {
        hooks.restore = body
        guard let pending = hooks.initial else { return false }
        return restoreSavedState(pending)
    }
}

public extension App {
    func onSaveState(_ save: @escaping (State) -> [UInt8]) -> Self {
        var app = self
        app.savedStateHooks.save = save
        return app
    }

    func onRestoreState(_ restore: @escaping (inout State, [UInt8]) -> Void) -> Self {
        var app = self
        app.savedStateHooks.restore = restore
        return app
    }

    func savedState(_ save: @escaping (State) -> [UInt8], _ restore: @escaping (inout State, [UInt8]) -> Void) -> Self {
        onSaveState(save).onRestoreState(restore)
    }

    func withSavedState(_ bytes: [UInt8]) -> Self {
        var app = self
        app.savedStateHooks.setInitial(bytes)
        return app
    }

    func initialSavedState() -> [UInt8]? { savedStateHooks.initial }

    func intoSavedStateRuntime(_ viewport: Vec2? = nil, env: Env = Env()) -> SavedStateRuntime<State> {
        var app = self
        if app.savedStateHooks.initial == nil, let bytes = SavedStateScope.staged?.bytes(for: "main") {
            app.savedStateHooks.setInitial(bytes)
        }
        return SavedStateRuntime(app.headlessRuntime(size: viewport, env: env), hooks: app.savedStateHooks)
    }
}

public extension AppWindowSpec {
    func onSaveState(_ save: @escaping (State) -> [UInt8]) -> Self {
        var spec = self
        spec.savedStateHooks.save = save
        return spec
    }

    func onRestoreState(_ restore: @escaping (inout State, [UInt8]) -> Void) -> Self {
        var spec = self
        spec.savedStateHooks.restore = restore
        return spec
    }

    func savedState(_ save: @escaping (State) -> [UInt8], _ restore: @escaping (inout State, [UInt8]) -> Void) -> Self {
        onSaveState(save).onRestoreState(restore)
    }

    func withSavedState(_ bytes: [UInt8]) -> Self {
        var spec = self
        spec.savedStateHooks.setInitial(bytes)
        return spec
    }

    func initialSavedState() -> [UInt8]? { savedStateHooks.initial }
}

extension App {
    /// The native Activity may have been constructed before entering its
    /// scoped launch, so pick up its root payload here too.
    func restoringAndroidRoot() -> Self {
        guard savedStateHooks.initial == nil, let staged = SavedStateScope.staged?.bytes(for: "main") else {
            return self
        }
        return withSavedState(staged)
    }
}

#if os(Android) && canImport(CRuneAndroid)
import CRuneAndroid

func androidTakeSavedState(_ activity: UnsafeMutableRawPointer?) -> [UInt8]? {
    var state: [UInt8]?
    withUnsafeMutablePointer(to: &state) { sink in
        rune_android_take_saved_state(activity, sink) { sink, bytes, count in
            guard let sink, let bytes, count > 0, count <= maxSavedStateBytes else { return }
            sink.assumingMemoryBound(to: [UInt8]?.self).pointee = Array(UnsafeBufferPointer(
                start: bytes, count: Int(count)))
        }
    }
    return state
}
#endif
