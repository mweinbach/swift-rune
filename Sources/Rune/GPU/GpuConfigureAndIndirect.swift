import Foundation

// MARK: - Surface Configure Gate (`crates/rune-gpu/src/configure.rs`)

/// Keeps surface configures and other threads' submissions apart (`rune_gpu::configure::Gate`).
///
/// A submission from another thread that lands between `Surface::configure`'s wait and empty-queue
/// check can trigger `GpuWaitTimeout`. Every configure runs inside `configuring(_:)`, while
/// background threads submit through `trySubmit(_:)`, which returns `nil` without blocking if a
/// configure is currently in flight.
public final class GpuConfigureGate: @unchecked Sendable {
    public static let shared = GpuConfigureGate()

    private let lock = NSLock()

    public init() {}

    /// Runs `configure` once no thread is inside `trySubmit`, keeping them out until it returns.
    public func configuring<R>(_ configure: () throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try configure()
    }

    /// Runs `submit` unless a surface is being configured right now; returns `nil` otherwise
    /// without blocking so callbacks on the configuring thread can never deadlock.
    public func trySubmit<R>(_ submit: () throws -> R) rethrows -> R? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        return try submit()
    }
}

// MARK: - Lazy Private Render-Target Initialization (`crates/rune-gpu/src/lazy_init.rs`)

/// Per-(mip, layer) lazy zero-initialization state machine for Private render-target textures.
public enum LazyTextureInit {
    /// Subresource dimensions of a 2D or 2D-array texture.
    public struct Shape: Sendable, Equatable, Hashable {
        public let mips: UInt32
        public let layers: UInt32

        public init(mips: UInt32, layers: UInt32) {
            self.mips = max(mips, 1)
            self.layers = max(layers, 1)
        }

        public var count: Int { Int(mips) * Int(layers) }

        public func index(of sub: Subresource) -> Int? {
            guard sub.mip < mips && sub.layer < layers else { return nil }
            return Int(sub.layer) * Int(mips) + Int(sub.mip)
        }
    }

    /// One `(mip, layer)` subresource of a texture.
    public struct Subresource: Sendable, Equatable, Hashable {
        public var mip: UInt32
        public var layer: UInt32

        public init(mip: UInt32, layer: UInt32) {
            self.mip = mip
            self.layer = layer
        }
    }

    /// A rectangular range of mip levels and array layers.
    public struct SubresourceRange: Sendable, Equatable, Hashable {
        public var baseMip: UInt32
        public var mips: UInt32
        public var baseLayer: UInt32
        public var layers: UInt32

        public init(baseMip: UInt32, mips: UInt32, baseLayer: UInt32, layers: UInt32) {
            self.baseMip = baseMip
            self.mips = mips
            self.baseLayer = baseLayer
            self.layers = layers
        }

        private var endMip: UInt32 { baseMip + min(mips, .max - baseMip) }
        private var endLayer: UInt32 { baseLayer + min(layers, .max - baseLayer) }

        public func contains(_ sub: Subresource) -> Bool {
            sub.mip >= baseMip && sub.mip < endMip && sub.layer >= baseLayer && sub.layer < endLayer
        }

        func covers(_ range: Self) -> Bool {
            baseMip <= range.baseMip && baseLayer <= range.baseLayer
                && endMip >= range.endMip && endLayer >= range.endLayer
        }

        func forEachSubresource(_ body: (Subresource) throws -> Void) rethrows {
            for layer in baseLayer..<endLayer {
                for mip in baseMip..<endMip { try body(.init(mip: mip, layer: layer)) }
            }
        }

        /// Remove exactly one cell from a rectangular mip/layer range, keeping
        /// at most two full-width slabs and the two residual strips on its row.
        public func without(_ sub: Subresource) -> [Self] {
            guard contains(sub) else { return [self] }
            var parts = [Self]()
            if sub.layer > baseLayer {
                parts.append(.init(baseMip: baseMip, mips: mips, baseLayer: baseLayer, layers: sub.layer - baseLayer))
            }
            if sub.layer + 1 < endLayer {
                parts.append(.init(baseMip: baseMip, mips: mips, baseLayer: sub.layer + 1,
                                   layers: endLayer - (sub.layer + 1)))
            }
            if sub.mip > baseMip {
                parts.append(.init(baseMip: baseMip, mips: sub.mip - baseMip, baseLayer: sub.layer, layers: 1))
            }
            if sub.mip + 1 < endMip {
                parts.append(.init(baseMip: sub.mip + 1, mips: endMip - (sub.mip + 1), baseLayer: sub.layer, layers: 1))
            }
            return parts
        }

        public static func single(mip: UInt32, layer: UInt32) -> SubresourceRange {
            SubresourceRange(baseMip: mip, mips: 1, baseLayer: layer, layers: 1)
        }
    }

    public enum LoadKind: Sendable, Equatable, Hashable {
        case clear
        case load
        case dontCare
    }

    public enum StoreKind: Sendable, Equatable, Hashable {
        case store
        case discard
    }

    /// Bitset of uninitialized subresources (`1` = uninitialized). Inline `UInt64` up to 64
    /// subresources, spilling to `[UInt64]` beyond 64.
    public enum UninitBits: Sendable, Equatable {
        case inline(UInt64)
        case heap([UInt64])

        public static func allSet(count: Int) -> UninitBits {
            if count <= 0 {
                return .inline(0)
            }
            if count <= 64 {
                let mask: UInt64 = count == 64 ? UInt64.max : ((1 << UInt64(count)) - 1)
                return .inline(mask)
            }
            let words = (count - 1) / 64 + 1
            var bits = [UInt64](repeating: UInt64.max, count: words)
            let rem = count % 64
            if rem != 0 {
                bits[words - 1] = (1 << UInt64(rem)) - 1
            }
            return .heap(bits)
        }

        static func empty(count: Int) -> UninitBits {
            guard count > 64 else { return .inline(0) }
            return .heap([UInt64](repeating: 0, count: (count - 1) / 64 + 1))
        }

        mutating func set(_ index: Int) {
            guard index >= 0 else { return }
            let bit = UInt64(1) << (index % 64)
            switch self {
            case .inline(let mask):
                if index < 64 { self = .inline(mask | bit) }
            case .heap(var words):
                guard index / 64 < words.count else { return }
                self = .inline(0)
                words[index / 64] |= bit
                self = .heap(words)
            }
        }

        public func get(_ index: Int) -> Bool {
            guard index >= 0 else { return false }
            switch self {
            case let .inline(mask):
                return index < 64 && ((mask >> UInt64(index)) & 1) != 0
            case let .heap(words):
                let word = index / 64
                guard word < words.count else { return false }
                return ((words[word] >> UInt64(index % 64)) & 1) != 0
            }
        }

        public mutating func clear(_ index: Int) {
            guard index >= 0 else { return }
            switch self {
            case var .inline(mask):
                if index < 64 {
                    mask &= ~(1 << UInt64(index))
                    self = .inline(mask)
                }
            case var .heap(words):
                let word = index / 64
                if word < words.count {
                    self = .inline(0)
                    words[word] &= ~(1 << UInt64(index % 64))
                    self = .heap(words)
                }
            }
        }

        public var isEmpty: Bool {
            switch self {
            case let .inline(mask): return mask == 0
            case let .heap(words): return words.allSatisfy { $0 == 0 }
            }
        }
    }

    public enum State: Sendable, Equatable {
        case initialized
        case uninitialized(shape: Shape, uninit: UninitBits)

        public static func new(shape: Shape) -> State {
            let count = shape.count
            if count == 0 { return .initialized }
            return .uninitialized(shape: shape, uninit: .allSet(count: count))
        }

        public func isUninit(_ sub: Subresource) -> Bool {
            switch self {
            case .initialized:
                return false
            case let .uninitialized(shape, uninit):
                return shape.index(of: sub).map { uninit.get($0) } ?? false
            }
        }
    }

    public enum Event: Sendable, Equatable {
        case attach(sub: Subresource, load: LoadKind, store: StoreKind)
        case read(SubresourceRange)
        case writeFull(SubresourceRange)
        case writePartial(SubresourceRange)
    }

    public enum Effect: Sendable, Equatable {
        case promoteLoadToClear
        case clearSubresource(Subresource)
    }

    /// Pure transition function for lazy texture initialization.
    public static func step(state: inout State, event: Event) -> [Effect] {
        guard case .uninitialized(let shape, var uninit) = state else {
            return []
        }
        var effects: [Effect] = []
        switch event {
        case let .attach(sub, load, store):
            if let idx = shape.index(of: sub), uninit.get(idx) {
                if load != .clear {
                    effects.append(.promoteLoadToClear)
                }
                if store == .store {
                    uninit.clear(idx)
                }
            }
        case let .read(range), let .writePartial(range):
            let endLayer = min(range.baseLayer.addingReportingOverflow(range.layers).overflow ? UInt32.max : range.baseLayer + range.layers, shape.layers)
            let endMip = min(range.baseMip.addingReportingOverflow(range.mips).overflow ? UInt32.max : range.baseMip + range.mips, shape.mips)
            if range.baseLayer < endLayer && range.baseMip < endMip {
                for layer in range.baseLayer..<endLayer {
                    for mip in range.baseMip..<endMip {
                        let sub = Subresource(mip: mip, layer: layer)
                        if let idx = shape.index(of: sub), uninit.get(idx) {
                            uninit.clear(idx)
                            effects.append(.clearSubresource(sub))
                        }
                    }
                }
            }
        case let .writeFull(range):
            let endLayer = min(range.baseLayer.addingReportingOverflow(range.layers).overflow ? UInt32.max : range.baseLayer + range.layers, shape.layers)
            let endMip = min(range.baseMip.addingReportingOverflow(range.mips).overflow ? UInt32.max : range.baseMip + range.mips, shape.mips)
            if range.baseLayer < endLayer && range.baseMip < endMip {
                for layer in range.baseLayer..<endLayer {
                    for mip in range.baseMip..<endMip {
                        if let idx = shape.index(of: Subresource(mip: mip, layer: layer)) {
                            uninit.clear(idx)
                        }
                    }
                }
            }
        }
        state = uninit.isEmpty ? .initialized : .uninitialized(shape: shape, uninit: uninit)
        return effects
    }

    /// Thread-safe lazy-initialization tracker with a fast path once fully initialized.
    public final class Tracker: @unchecked Sendable {
        private final class Storage {
            let lock = NSLock()
            let shape: Shape
            var state: State

            init(shape: Shape, initialized: Bool) {
                self.shape = shape
                state = initialized ? .initialized : State.new(shape: shape)
            }
        }

        private let storage: Storage
        private let range: SubresourceRange

        public convenience init(mips: UInt32, layers: UInt32) {
            self.init(shape: Shape(mips: mips, layers: layers), initialized: false)
        }

        private init(shape: Shape, initialized: Bool) {
            storage = Storage(shape: shape, initialized: initialized)
            range = .init(baseMip: 0, mips: shape.mips, baseLayer: 0, layers: shape.layers)
        }

        private init(storage: Storage, range: SubresourceRange) {
            self.storage = storage
            self.range = range
        }

        /// A CPU-zeroed shared texture starts readable but remains discardable.
        public static func initialized(mips: UInt32, layers: UInt32) -> Tracker {
            Tracker(shape: Shape(mips: mips, layers: layers), initialized: true)
        }

        /// Translate texture-view operations to the backing texture's bitset.
        /// Overlapping slices observe the same writes and discards.
        public func view(_ local: SubresourceRange) -> Tracker? {
            guard let absolute = bounded(local), absolute.layers == local.layers,
                  absolute.mips == local.mips else { return nil }
            if absolute == range { return self }
            return Tracker(storage: storage, range: absolute)
        }

        private func bounded(_ local: SubresourceRange) -> SubresourceRange? {
            guard local.baseMip < range.mips, local.baseLayer < range.layers,
                  local.mips > 0, local.layers > 0 else { return nil }
            return .init(baseMip: range.baseMip + local.baseMip, mips: min(local.mips, range.mips - local.baseMip),
                         baseLayer: range.baseLayer + local.baseLayer, layers: min(local.layers, range.layers - local.baseLayer))
        }

        private func absolute(_ sub: Subresource) -> Subresource? {
            guard sub.mip < range.mips, sub.layer < range.layers else { return nil }
            return .init(mip: range.baseMip + sub.mip, layer: range.baseLayer + sub.layer)
        }

        /// Call after a pass that actually stored with discard. A subsequent
        /// partial write, read or load must expose zeroes in this slice only.
        public func markDiscarded(_ sub: Subresource) {
            guard let sub = absolute(sub), let index = storage.shape.index(of: sub) else { return }
            storage.lock.withLock {
                var bits: UninitBits
                switch storage.state {
                case .initialized: bits = .empty(count: storage.shape.count)
                case .uninitialized(_, let old): bits = old
                }
                storage.state = .initialized
                bits.set(index)
                storage.state = .uninitialized(shape: storage.shape, uninit: bits)
            }
        }

        public func isUninit(_ sub: Subresource) -> Bool {
            guard let sub = absolute(sub) else { return false }
            return storage.lock.withLock { storage.state.isUninit(sub) }
        }

        public var hasUninit: Bool {
            storage.lock.withLock {
                guard case .uninitialized = storage.state else { return false }
                if range.mips == storage.shape.mips && range.layers == storage.shape.layers { return true }
                for layer in range.baseLayer..<(range.baseLayer + range.layers) {
                    for mip in range.baseMip..<(range.baseMip + range.mips) {
                        if storage.state.isUninit(.init(mip: mip, layer: layer)) { return true }
                    }
                }
                return false
            }
        }

        func rootRange(_ local: SubresourceRange) -> SubresourceRange? { bounded(local) }

        func rootSubresource(_ sub: Subresource) -> Subresource? { absolute(sub) }

        var trackedRange: SubresourceRange { range }

        public func uninitialized(in local: SubresourceRange) -> [Subresource] {
            guard let bounds = bounded(local) else { return [] }
            return storage.lock.withLock {
                guard case .uninitialized = storage.state else { return [] }
                var result: [Subresource] = []
                bounds.forEachSubresource { sub in
                    if storage.state.isUninit(sub) {
                        result.append(.init(mip: sub.mip - range.baseMip, layer: sub.layer - range.baseLayer))
                    }
                }
                return result
            }
        }

        public func step(_ event: Event) -> [Effect] {
            stepWith(event) { $0 }
        }

        /// Run zeroing and the first write under the same lock that publishes
        /// initialization. The callback must not re-enter this tracker or a view.
        func stepWith<Value>(_ event: Event, perform: ([Effect]) throws -> Value) rethrows -> Value {
            let mapped: Event
            switch event {
            case let .attach(sub, load, store):
                guard let sub = absolute(sub) else { return try perform([]) }
                mapped = .attach(sub: sub, load: load, store: store)
            case let .read(local):
                guard let local = bounded(local) else { return try perform([]) }
                mapped = .read(local)
            case let .writeFull(local):
                guard let local = bounded(local) else { return try perform([]) }
                mapped = .writeFull(local)
            case let .writePartial(local):
                guard let local = bounded(local) else { return try perform([]) }
                mapped = .writePartial(local)
            }
            return try storage.lock.withLock {
                let prior = storage.state
                var effects = LazyTextureInit.step(state: &storage.state, event: mapped)
                if range.baseMip != 0 || range.baseLayer != 0 {
                    for i in effects.indices {
                        if case .clearSubresource(let sub) = effects[i] {
                            effects[i] = .clearSubresource(.init(mip: sub.mip - range.baseMip,
                                                                 layer: sub.layer - range.baseLayer))
                        }
                    }
                }
                do { return try perform(effects) }
                catch {
                    storage.state = prior
                    throw error
                }
            }
        }
    }
}

// MARK: - Indirect Compute Dispatch Validation (`crates/rune-gpu/src/indirect.rs`)

/// Portable GPU buffer usage bitset matching `wgpu::BufferUsages`.
public struct GpuBufferUsage: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let mapRead = GpuBufferUsage(rawValue: 1 << 0)
    public static let mapWrite = GpuBufferUsage(rawValue: 1 << 1)
    public static let copySrc = GpuBufferUsage(rawValue: 1 << 2)
    public static let copyDst = GpuBufferUsage(rawValue: 1 << 3)
    public static let index = GpuBufferUsage(rawValue: 1 << 4)
    public static let vertex = GpuBufferUsage(rawValue: 1 << 5)
    public static let uniform = GpuBufferUsage(rawValue: 1 << 6)
    public static let storage = GpuBufferUsage(rawValue: 1 << 7)
    public static let indirect = GpuBufferUsage(rawValue: 1 << 8)
    public static let queryResolve = GpuBufferUsage(rawValue: 1 << 9)
}

/// The Metal and WebGPU indirect draw layouts are four or five contiguous words.
public enum IndirectDrawKind: Sendable, Equatable, Hashable {
    case draw
    case drawIndexed

    public var stride: UInt64 {
        self == .draw ? IndirectDispatchValidator.drawArgsSize : IndirectDispatchValidator.drawIndexedArgsSize
    }

    fileprivate var argumentName: String { self == .draw ? "DrawIndirectArgs" : "DrawIndexedIndirectArgs" }
}

/// Shared range checks for indirect compute and render commands.
public enum IndirectDispatchValidator {
    /// Required byte alignment for `dispatch_workgroups_indirect` offsets in WebGPU and Metal.
    public static let indirectOffsetAlignment: UInt64 = 4
    public static let dispatchOffsetAlignment = indirectOffsetAlignment
    public static let drawArgsSize: UInt64 = 16
    public static let drawIndexedArgsSize: UInt64 = 20
    /// Byte size of `DispatchIndirectArgs` (`[UInt32; 3]`, matching `MTLDispatchThreadgroupsIndirectArguments`).
    public static let dispatchArgsSize: UInt64 = 12

    public struct ValidationError: Error, Sendable, Equatable, CustomStringConvertible {
        public let message: String
        public init(_ message: String) { self.message = message }

        // Keep interpolation and string construction outside successful command encoding.
        @inline(never) init(reporting message: @autoclosure () -> String) { self.message = message() }
        public var description: String { message }
    }

    /// Validates an indirect compute dispatch buffer and offset before encoding Metal's
    /// `dispatchThreadgroups(indirectBuffer:indirectBufferOffset:threadsPerThreadgroup:)`.
    public static func validateDispatch(
        usage: GpuBufferUsage,
        offset: UInt64,
        bufferSize: UInt64
    ) -> Result<Int, ValidationError> {
        validateRange(call: "dispatch_workgroups_indirect", arguments: "DispatchIndirectArgs",
                      usage: usage, offset: offset, bytes: dispatchArgsSize, bufferSize: bufferSize)
    }

    /// Checks every record, including the end pointer, before a single- or multi-draw.
    public static func validateDraw(
        callName: String, kind: IndirectDrawKind, usage: GpuBufferUsage,
        offset: UInt64, count: UInt32, bufferSize: UInt64
    ) -> Result<Int, ValidationError> {
        let (bytes, overflow) = kind.stride.multipliedReportingOverflow(by: UInt64(count))
        guard !overflow else {
            return .failure(ValidationError(reporting: "\(callName) count \(count) overflows \(kind.stride)-byte \(kind.argumentName)"))
        }
        return validateRange(call: callName, arguments: kind.argumentName, usage: usage,
                             offset: offset, bytes: bytes, bufferSize: bufferSize)
    }

    private static func validateRange(
        call: String, arguments: String, usage: GpuBufferUsage,
        offset: UInt64, bytes: UInt64, bufferSize: UInt64
    ) -> Result<Int, ValidationError> {
        guard usage.contains(.indirect) else {
            return .failure(ValidationError(reporting: "\(call) buffer is missing BufferUsages::INDIRECT"))
        }
        guard offset % indirectOffsetAlignment == 0 else {
            return .failure(ValidationError(reporting: "\(call) offset \(offset) must be a multiple of \(indirectOffsetAlignment) bytes"))
        }
        let (end, overflow) = offset.addingReportingOverflow(bytes)
        guard !overflow else {
            return .failure(ValidationError(reporting: "\(call) offset \(offset) overflows \(bytes)-byte \(arguments)"))
        }
        guard end <= bufferSize else {
            return .failure(ValidationError(reporting: "\(call) range \(offset)..\(end) exceeds buffer size \(bufferSize)"))
        }
        guard Int(exactly: end) != nil, let start = Int(exactly: offset) else {
            return .failure(ValidationError(reporting: "\(call) range \(offset)..\(end) exceeds platform pointer width"))
        }
        return .success(start)
    }
}

// MARK: - Windows DX12 Compiler & D3D11 Interop Policies (`dx12_compiler.rs`, `d3d11_interop.rs`)

/// DX12 shader compiler choice matching `wgpu::Dx12Compiler` (`crates/rune-gpu/src/dx12_compiler.rs`).
public enum Dx12CompilerChoice: Sendable, Equatable, Hashable {
    case fxc
    case dynamicDxc(dxcPath: String)
}

/// Resolves dynamic DXC beside the executable without consulting `PATH` or CWD (`dx12_compiler.rs`).
public enum Dx12CompilerPicker {
    public static let dxcDll: String = "dxcompiler.dll"

    public static func pick() -> Dx12CompilerChoice {
        #if os(Windows)
        // Once per process; an app path named first with `setDxcPath` wins (upstream 31882495b).
        return shared.pick(exe: CommandLine.arguments.first)
        #else
        return .fxc
        #endif
    }

    public static func fromExe(_ exePath: String?) -> Dx12CompilerChoice {
        guard let exePath, !exePath.isEmpty else { return .fxc }
        let url = URL(fileURLWithPath: exePath)
        let dir = url.deletingLastPathComponent().path
        guard isAbsolutePath(exePath) else { return .fxc }
        return fromExeDir(dir)
    }

    public static func fromExeDir(_ exeDir: String) -> Dx12CompilerChoice {
        guard isAbsolutePath(exeDir) else { return .fxc }
        let candidate = URL(fileURLWithPath: exeDir).appendingPathComponent(dxcDll).path
        var isDir: ObjCBool = false
        guard isAbsolutePath(candidate),
              FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir),
              !isDir.boolValue
        else {
            return .fxc
        }
        return .dynamicDxc(dxcPath: candidate)
    }

    private static func isAbsolutePath(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        // Windows drive-letter or UNC paths (`C:\...`, `C:/...`, `\\server\...`).
        let chars = Array(path)
        if chars.count >= 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/") {
            return true
        }
        if path.hasPrefix("\\\\") { return true }
        return false
    }
}

/// Cross-platform validation & caching helpers matching `crates/rune-gpu/src/d3d11_interop.rs` (#2956).
public enum D3d11InteropPolicy {
    /// Validates a bare Windows System32 DLL filename (non-empty, no path separators, drive prefixes,
    /// or embedded NULs) and returns its ASCII-lowercased cache key (`system_dll_cache_key`).
    public static func systemDllCacheKey(_ name: String) -> String? {
        guard isValidSystemDllName(name) else { return nil }
        guard name.utf8.contains(where: { (65...90).contains($0) }) else { return name }
        return String(decoding: name.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    /// Validate a bare filename directly in UTF-8 without allocating a cache key.
    public static func isValidSystemDllName(_ name: String) -> Bool {
        !name.isEmpty && !name.utf8.contains { byte in
            byte == 0 || byte == 0x2f || byte == 0x3a || byte == 0x5c
        }
    }

    /// Validates dimensions for a shared D3D12/D3D11 render-target texture.
    public static func isValidSharedTargetSize(width: UInt32, height: UInt32) -> Bool {
        width > 0 && height > 0
    }
}

/// Process-wide cache of System32 `HMODULE` handles keyed by ASCII-lowercased DLL filename
/// (`crates/rune-gpu/src/d3d11_interop.rs::SystemDllCache`, #2956).
///
/// Both `load` and `free` run outside the internal lock so a Windows PEB loader lock inside
/// `LoadLibraryExW`/`FreeLibrary` can never invert lock order with this cache. If two threads race
/// to load the same DLL, the losing thread frees its duplicate handle outside the lock so the
/// process holds one loader reference per cached DLL. Failed loads (`nil` or `0`) are not cached.
public final class SystemDllCache: @unchecked Sendable {
    private let lock = NSLock()
    private var modules: [String: UInt] = [:]

    public init() {}

    public func getOrLoad(
        _ name: String,
        load: (String) -> UInt?,
        free: (UInt) -> Void
    ) -> UInt? {
        guard let key = D3d11InteropPolicy.systemDllCacheKey(name) else {
            return nil
        }
        if let existing = lock.withLock({ modules[key] }) {
            return existing
        }
        guard let loaded = load(name), loaded != 0 else {
            return nil
        }
        let (winner, duplicate): (UInt, UInt?) = lock.withLock {
            if let existing = modules[key] {
                return (existing, loaded)
            }
            modules[key] = loaded
            return (loaded, nil)
        }
        if let dup = duplicate {
            free(dup)
        }
        return winner
    }
}
