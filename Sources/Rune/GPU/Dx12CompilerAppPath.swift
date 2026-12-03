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
