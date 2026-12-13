import Foundation

// Port of upstream 31882495b `rune::set_dxc_path` (`crates/rune-gpu/src/dx12_compiler.rs`).
//
// Swift Rune does not run wgpu, and its only runtime HLSL compile (CRuneWin32 DecodedPlanes.cpp)
// goes through FXC (`d3dcompiler_47.dll` from System32). The DX12 compiler *policy* is mirrored
// in `Dx12CompilerPicker` for parity and for hosts that load DXC themselves; this file adds the
// app-named `dxcompiler.dll` path with upstream's "whichever is first wins" ordering.

/// The app's `dxcompiler.dll` path slot (`APP_DXC: OnceLock<Option<PathBuf>>` + `COMPILER`):
/// `setDxcPath` and the first `pick` race to set it, and whichever is first wins, so a path
/// `setDxcPath` accepted is the one `pick` uses.
public final class Dx12DxcPathSlot: @unchecked Sendable {
    private let lock = NSLock()
    /// `nil` = unset; `.some(nil)` = `pick` looked first; `.some(path)` = the app's path.
    private var appDxc: String??
    private var compiler: Dx12CompilerChoice?
    private var fallbackNotice: String?
    private var reportedFallback = false

    public init() {}

    /// `set_dxc_path`: names the `dxcompiler.dll` to compile DX12 shaders with. Returns `false`
    /// (changing nothing) once a compiler was picked or after a first call.
    @discardableResult
    public func setDxcPath(_ path: String) -> Bool {
        lock.withLock {
            guard appDxc == nil else { return false }
            appDxc = .some(path)
            return true
        }
    }

    /// `pick`: the compiler chosen once for this slot: the app's path through `fromDll` when one
    /// was set first, else the executable's directory through `fromExe`.
    public func pick(exe: @autoclosure () -> String?) -> Dx12CompilerChoice {
        lock.withLock {
            if fallbackNotice != nil { return .fxc }
            if let compiler { return compiler }
            if appDxc == nil { appDxc = .some(nil) }
            let chosen: Dx12CompilerChoice
            if case let .some(.some(dll)) = appDxc {
                chosen = Dx12CompilerPicker.fromDll(dll)
            } else {
                chosen = Dx12CompilerPicker.fromExe(exe())
            }
            compiler = chosen
            return chosen
        }
    }

    /// Only a verified recovery changes the cached choice. Failed adapters,
    /// features and unrelated initialization errors can be retried with DXC.
    @discardableResult
    public func latchFxcFallback(dxcPath: String) -> Bool {
        lock.withLock {
            guard fallbackNotice == nil else { return false }
            fallbackNotice = Dx12CompilerPicker.fxcFallbackMessage(dxcPath)
            return true
        }
    }

    /// Release all locks before reporting. A diagnostic subscriber can itself
    /// create a window and consult the same compiler slot.
    @discardableResult
    public func flushFallbackNotice(emit: (String) -> Void) -> Bool {
        let message: String? = lock.withLock {
            guard let fallbackNotice, !reportedFallback else { return nil }
            reportedFallback = true
            return fallbackNotice
        }
        guard let message else { return false }
        emit(message)
        return true
    }

    public func create<Instance>(
        exe: @autoclosure () -> String?,
        build: (Dx12CompilerChoice) -> Instance,
        isReady: (Instance) -> Bool
    ) -> Instance {
        Dx12CompilerPicker.createWithFxcFallback(
            pick(exe: exe()), build: build, isReady: isReady,
            onFallback: { path in self.latchFxcFallback(dxcPath: path) })
    }

}

extension Dx12CompilerPicker {
    /// The process-wide slot `setDxcPath` and `pick` share.
    public static let shared = Dx12DxcPathSlot()

    /// `rune::set_dxc_path` (Windows): names the app's `dxcompiler.dll` for a single-file app that
    /// keeps it somewhere other than beside its executable. Same rules as the one beside the
    /// executable (an absolute path to a file, else FXC). Call it before the GPU starts: once
    /// `pick` has chosen, or after a first call, it changes nothing and returns `false`.
    @discardableResult
    public static func setDxcPath(_ path: String) -> Bool {
        shared.setDxcPath(path)
    }

    /// `from_dll`: `dynamicDxc` only for an absolute path to a regular file, `fxc` otherwise.
    public static func fromDll(_ dll: String) -> Dx12CompilerChoice {
        guard isAbsoluteDllPath(dll) else { return .fxc }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dll, isDirectory: &isDir), !isDir.boolValue else {
            return .fxc
        }
        return .dynamicDxc(dxcPath: dll)
    }

    private static func isAbsoluteDllPath(_ path: String) -> Bool {
        if path.hasPrefix("/") || path.hasPrefix("\\\\") { return true }
        let chars = Array(path)
        return chars.count >= 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
    }
}


extension Dx12CompilerPicker {
    /// Retry a dynamic compiler only if its instance lacks DX12. The caller
    /// supplies the backend-specific readiness check so an instance with GL
    /// or Vulkan adapters alone doesn't accidentally lock in FXC.
    public static func createWithFxcFallback<Instance>(
        _ compiler: Dx12CompilerChoice,
        build: (Dx12CompilerChoice) -> Instance,
        isReady: (Instance) -> Bool,
        onFallback: (String) -> Void
    ) -> Instance {
        let first = build(compiler)
        guard !isReady(first), case let .dynamicDxc(path) = compiler else { return first }
        let second = build(.fxc)
        if isReady(second) { onFallback(path) }
        return second
    }

    @inline(never) static func fxcFallbackMessage(_ path: String) -> String {
        "DX12 dynamic DXC failed to initialize from \(String(reflecting: path)), falling back to FXC (d3dcompiler_47.dll)"
    }

    @discardableResult
    public static func latchFxcFallback(dxcPath: String) -> Bool {
        shared.latchFxcFallback(dxcPath: dxcPath)
    }

    @discardableResult
    public static func flushFallbackNotice() -> Bool {
        shared.flushFallbackNotice { message in
            #if !os(WASI)
            FileHandle.standardError.write(Data("rune-gpu: \(message)\n".utf8))
            #endif
            Diagnostic.emit(.shader, .degraded, .shaderPrecompiledFallback, window: nil, message: message)
        }
    }

    /// Entry point for DX12 instance factories. In Swift, the native window
    /// renderer uses GL or Metal and doesn't require DXC to be installed.
    public static func create<Instance>(build: (Dx12CompilerChoice) -> Instance,
                                        isReady: (Instance) -> Bool) -> Instance {
        let instance = createWithFxcFallback(pick(), build: build, isReady: isReady) {
            latchFxcFallback(dxcPath: $0)
        }
        flushFallbackNotice()
        return instance
    }
}
