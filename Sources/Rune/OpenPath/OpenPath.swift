import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(macOS)
import AppKit
#endif

// MARK: - Open & Reveal Local Paths (`crates/rune/src/open_path.rs`)

extension PathAction {
    /// Diagnostic verb matching upstream `PathAction::verb`.
    internal var verb: String {
        switch self {
        case .open: return "open_path"
        case .reveal: return "reveal_path"
        }
    }
}

/// Pure validation and formatting helpers for `Tx.openPath` / `Tx.revealPath` (`open_path.rs`).
public enum OpenPathValidation {
    /// Desktop platforms support opening/revealing local paths; mobile and web return `.unsupported`.
    public static var isSupportedPlatform: Bool {
        #if os(macOS) || os(Windows) || os(Linux)
        return true
        #else
        return false
        #endif
    }

    /// Validates `path` syntactically without performing any filesystem I/O (`open_path::check`).
    public static func check(
        _ path: String,
        supported: Bool = isSupportedPlatform
    ) -> Result<String, OpenPathError> {
        guard supported else { return .failure(.unsupported) }
        if path.isEmpty { return .failure(.empty) }
        if path.utf8.contains(0) { return .failure(.invalid) }
        return .success(path)
    }

    /// Encodes an absolute Unix path's raw bytes as an RFC 8089 `file://` URI for
    /// `org.freedesktop.FileManager1.ShowItems` (`open_path::file_uri_from_bytes`).
    public static func fileURI(fromPathBytes bytes: [UInt8]) -> String? {
        guard bytes.first == UInt8(ascii: "/"), !bytes.contains(0) else { return nil }
        var out = "file://"
        out.reserveCapacity(out.count + bytes.count + 16)
        for b in bytes {
            let isUnreserved = (b >= 0x41 && b <= 0x5A) // A-Z
                || (b >= 0x61 && b <= 0x7A) // a-z
                || (b >= 0x30 && b <= 0x39) // 0-9
                || b == UInt8(ascii: "-")
                || b == UInt8(ascii: ".")
                || b == UInt8(ascii: "_")
                || b == UInt8(ascii: "~")
                || b == UInt8(ascii: "/")
            if isUnreserved {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out.append(String(format: "%%%02X", b))
            }
        }
        return out
    }

    /// Directory opened with `xdg-open` when `revealPath` falls back without `FileManager1`
    /// (`open_path::reveal_fallback_target`).
    public static func revealFallbackTarget(for path: String) -> String {
        let trimmed = path == "/" ? "/" : (path.hasSuffix("/") ? String(path.dropLast()) : path)
        guard let slash = trimmed.lastIndex(of: "/") else {
            return "."
        }
        if slash == trimmed.startIndex {
            return "/"
        }
        let parent = String(trimmed[..<slash])
        return parent.isEmpty ? "." : parent
    }

    /// Guards a path passed to `xdg-open` so it never starts with `-` (`open_path::xdg_open_arg`).
    public static func xdgOpenArg(for path: String) -> String {
        if path.hasPrefix("-") {
            return "./\(path)"
        }
        return path
    }

    /// Converts UTF-16 path units for Windows Shell APIs (`ShellExecuteW`, `ILCreateFromPathW`):
    /// strips `\\?\` from drive paths, turns `\\?\UNC\` into `\\`, normalizes `/` to `\`,
    /// and appends a terminating NUL (`open_path::windows_shell_wide_from_units`).
    public static func windowsShellWideUnits(from units: [UInt16]) -> [UInt16] {
        let slash = UInt16(UInt8(ascii: "/"))
        let backslash = UInt16(UInt8(ascii: "\\"))
        let question = UInt16(UInt8(ascii: "?"))
        let colon = UInt16(UInt8(ascii: ":"))

        func norm(_ u: UInt16) -> UInt16 { u == slash ? backslash : u }
        func eqAsciiCI(_ u: UInt16, _ ch: UInt8) -> Bool {
            guard u < 0x80 else { return false }
            let lowerU = (u >= 0x41 && u <= 0x5A) ? UInt8(u + 32) : UInt8(u)
            let lowerC = (ch >= 0x41 && ch <= 0x5A) ? (ch + 32) : ch
            return lowerU == lowerC
        }

        let hasVerbatim = units.count >= 4
            && units[0] == backslash
            && units[1] == backslash
            && units[2] == question
            && units[3] == backslash

        var out: [UInt16] = []
        out.reserveCapacity(units.count + 1)

        if hasVerbatim,
           units.count >= 8,
           eqAsciiCI(units[4], UInt8(ascii: "U")),
           eqAsciiCI(units[5], UInt8(ascii: "N")),
           eqAsciiCI(units[6], UInt8(ascii: "C")),
           norm(units[7]) == backslash {
            out.append(backslash)
            out.append(backslash)
            out.append(contentsOf: units[8...].map(norm))
        } else if hasVerbatim,
                  units.count >= 6,
                  units[4] < 0x80,
                  ((units[4] >= 0x41 && units[4] <= 0x5A) || (units[4] >= 0x61 && units[4] <= 0x7A)),
                  units[5] == colon {
            out.append(contentsOf: units[4...].map(norm))
        } else {
            out.append(contentsOf: units.map(norm))
        }
        out.append(0)
        return out
    }
}

/// Native and headless dispatcher for `PathRequest`s (`open_path.rs`).
public final class OpenPathDispatcher: @unchecked Sendable {
    #if canImport(Dispatch) && (os(macOS) || os(Linux))
    private static let workerQueue = DispatchQueue(label: "rune-open-path", qos: .userInitiated)
    #endif

    private let lock = NSLock()
    private var recordedRequests: [PathRequest] = []
    private var headlessFlag: Bool

    public var headless: Bool {
        get { lock.withLock { headlessFlag } }
        set { lock.withLock { headlessFlag = newValue } }
    }

    public init(headless: Bool = true) {
        self.headlessFlag = headless
    }

    /// Dispatches `requests`: records them when `headless == true`, otherwise invokes `launch`.
    public func dispatch(
        _ requests: [PathRequest],
        launch: (PathRequest) -> Result<Void, OpenPathError> = OpenPathDispatcher.dispatchNative
    ) {
        for req in requests {
            let isHeadless = lock.withLock { () -> Bool in
                if headlessFlag {
                    recordedRequests.append(req)
                    return true
                }
                return false
            }
            if !isHeadless {
                if case .failure(let err) = launch(req) {
                    let message = "rune: \(req.action.verb)(\(req.path)): \(err)\n"
                    if let data = message.data(using: .utf8) {
                        FileHandle.standardError.write(data)
                    }
                }
            }
        }
    }

    /// Takes recorded headless path requests, oldest first (`Runtime::take_path_requests`).
    public func takeRequests() -> [PathRequest] {
        lock.withLock {
            let out = recordedRequests
            recordedRequests.removeAll()
            return out
        }
    }

    /// Resolves relative paths against the current working directory (intended for worker thread).
    internal static func resolvePath(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        let cwd = FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: cwd, isDirectory: true)
            .appendingPathComponent(path)
            .standardizedFileURL
            .path
    }

    /// Executes a single `PathRequest` natively off the UI thread (`open_path::dispatch_native`).
    public static func dispatchNative(_ request: PathRequest) -> Result<Void, OpenPathError> {
        if case .failure(let err) = OpenPathValidation.check(request.path) {
            return .failure(err)
        }
        #if os(macOS)
        workerQueue.async {
            runMacOS(request)
        }
        return .success(())
        #elseif os(Linux)
        workerQueue.async {
            runLinux(request)
        }
        return .success(())
        #else
        return .failure(.unsupported)
        #endif
    }

    #if os(macOS)
    private static func runMacOS(_ request: PathRequest) {
        let resolved = resolvePath(request.path)
        let isDir: Bool
        switch request.action {
        case .open:
            var dirFlag: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved, isDirectory: &dirFlag) else {
                return
            }
            isDir = dirFlag.boolValue
        case .reveal:
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else {
                return
            }
            isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
        }
        let action = request.action
        DispatchQueue.main.async {
            let url = URL(fileURLWithPath: resolved, isDirectory: isDir)
            switch action {
            case .open:
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open(url, configuration: config) { _, _ in }
            case .reveal:
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
    #endif

    #if os(Linux)
    private static func runLinux(_ request: PathRequest) {
        let resolved = resolvePath(request.path)
        let target: String
        switch request.action {
        case .open:
            target = resolved
        case .reveal:
            target = OpenPathValidation.revealFallbackTarget(for: resolved)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["xdg-open", OpenPathValidation.xdgOpenArg(for: target)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
    #endif
}
