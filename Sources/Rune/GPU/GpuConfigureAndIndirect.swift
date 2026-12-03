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
            let words = (count + 63) / 64
            var bits = [UInt64](repeating: UInt64.max, count: words)
            let rem = count % 64
            if rem != 0 {
                bits[words - 1] = (1 << UInt64(rem)) - 1
            }
            return .heap(bits)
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
        private let lock = NSLock()
        private var anyUninit: Bool
        private var state: State

        public init(mips: UInt32, layers: UInt32) {
            let initial = State.new(shape: Shape(mips: mips, layers: layers))
            self.state = initial
            if case .initialized = initial {
                self.anyUninit = false
            } else {
                self.anyUninit = true
            }
        }

        public var hasUninit: Bool {
            lock.withLock { anyUninit }
        }

        public func step(_ event: Event) -> [Effect] {
            lock.withLock {
                guard anyUninit else { return [] }
                let effects = LazyTextureInit.step(state: &state, event: event)
                if case .initialized = state {
                    anyUninit = false
                }
                return effects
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

/// Validation for indirect compute dispatch arguments (`crates/rune-gpu/src/indirect.rs`).
public enum IndirectDispatchValidator {
    /// Required byte alignment for `dispatch_workgroups_indirect` offsets in WebGPU and Metal.
    public static let dispatchOffsetAlignment: UInt64 = 4
    /// Byte size of `DispatchIndirectArgs` (`[UInt32; 3]`, matching `MTLDispatchThreadgroupsIndirectArguments`).
    public static let dispatchArgsSize: UInt64 = 12

    public struct ValidationError: Error, Sendable, Equatable, CustomStringConvertible {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    /// Validates an indirect compute dispatch buffer and offset before encoding Metal's
    /// `dispatchThreadgroups(indirectBuffer:indirectBufferOffset:threadsPerThreadgroup:)`.
    public static func validateDispatch(
        usage: GpuBufferUsage,
        offset: UInt64,
        bufferSize: UInt64
    ) -> Result<Int, ValidationError> {
        guard usage.contains(.indirect) else {
            return .failure(ValidationError("dispatch_workgroups_indirect buffer is missing BufferUsages::INDIRECT"))
        }
        guard offset % dispatchOffsetAlignment == 0 else {
            return .failure(ValidationError("dispatch_workgroups_indirect offset \(offset) must be a multiple of \(dispatchOffsetAlignment) bytes"))
        }
        let (end, overflow) = offset.addingReportingOverflow(dispatchArgsSize)
        guard !overflow else {
            return .failure(ValidationError("dispatch_workgroups_indirect offset \(offset) overflows \(dispatchArgsSize)-byte DispatchIndirectArgs"))
        }
        guard end <= bufferSize else {
            return .failure(ValidationError("dispatch_workgroups_indirect range \(offset)..\(end) exceeds buffer size \(bufferSize)"))
        }
        guard let intOffset = Int(exactly: offset) else {
            return .failure(ValidationError("dispatch_workgroups_indirect offset \(offset) exceeds platform pointer width"))
        }
        return .success(intOffset)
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
        guard !name.isEmpty else { return nil }
        for scalar in name.unicodeScalars {
            if scalar == "\\" || scalar == "/" || scalar == ":" || scalar == "\0" {
                return nil
            }
        }
        return String(decoding: name.utf8.map { b in
            (b >= 65 && b <= 90) ? (b + 32) : b
        }, as: UTF8.self)
    }

    /// Rejects empty DLL names or names containing path separators, drive prefixes, or embedded NULs
    /// so System32-only loading never resolves from CWD or an attacker-controlled path.
    public static func isValidSystemDllName(_ name: String) -> Bool {
        systemDllCacheKey(name) != nil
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
