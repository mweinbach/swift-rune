import Foundation
#if os(Windows) && canImport(WinSDK)
import WinSDK
#endif

// MARK: - Windows login-item backend (`crates/rune/src/login_item/windows.rs`)
//
// Per-user `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` and
// `Explorer\StartupApproved\Run` (for entries disabled in Task Manager / Settings). The command
// formatting and state classification helpers are pure and compile everywhere for unit tests.

internal enum LoginItemWindows {
    /// Per-user Run key executed at interactive Windows logon.
    static let runKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
    /// Per-user Task Manager / Startup Apps approval overrides for `Run` values.
    static let startupApprovedRunKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run"

    /// `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)` (2).
    static let hresultFileNotFound: Int32 = Int32(bitPattern: 0x8007_0002)
    /// `HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)` (3).
    static let hresultPathNotFound: Int32 = Int32(bitPattern: 0x8007_0003)
    /// `HRESULT_FROM_WIN32(ERROR_ACCESS_DENIED)` (5).
    static let hresultAccessDenied: Int32 = Int32(bitPattern: 0x8007_0005)

    /// Quotes one command-line argument according to Win32 `CommandLineToArgvW` rules.
    static func quoteWin32Arg(_ arg: String) -> String {
        if !arg.isEmpty && !arg.utf8.contains(where: {
            $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: "\"")
        }) {
            return arg
        }
        var out = "\""
        var backslashes = 0
        for ch in arg.unicodeScalars {
            switch ch {
            case "\\":
                backslashes += 1
            case "\"":
                out += String(repeating: "\\", count: backslashes * 2 + 1)
                out += "\""
                backslashes = 0
            default:
                out += String(repeating: "\\", count: backslashes)
                backslashes = 0
                out.unicodeScalars.append(ch)
            }
        }
        out += String(repeating: "\\", count: backslashes * 2)
        out += "\""
        return out
    }

    /// Formats a Windows `Run` registry value: quoted executable path followed by quoted arguments.
    static func formatCommand(_ exe: String, _ args: [String]) -> String {
        var out = "\"\(exe)\""
        for arg in args {
            out += " "
            out += quoteWin32Arg(arg)
        }
        return out
    }

    /// Extracts the executable path from a Windows `Run` registry string (quoted or unquoted).
    static func parseCommandExe(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.hasPrefix("\"") {
            let rest = trimmed.dropFirst()
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            let exe = String(rest[..<end])
            return exe.isEmpty ? nil : exe
        }
        let exe = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        guard let exe, !exe.isEmpty else { return nil }
        return exe
    }

    /// Returns `true` when a `StartupApproved\Run` `REG_BINARY` value marks the item disabled by
    /// the person in Task Manager or Windows Settings (first byte has bit 0 set: `0x03`, `0x01`,
    /// etc.; enabled entries use `0x02` or `0x06`).
    static func startupApprovedDisabled(_ bytes: [UInt8]) -> Bool {
        guard let first = bytes.first else { return false }
        return (first & 0x01) != 0
    }

    /// Combines the `Run` value and optional `StartupApproved\Run` bytes into a status.
    static func classifyRegistryState(runValue: String?, approvedBytes: [UInt8]?) -> LoginItemStatus {
        guard let runValue, parseCommandExe(runValue) != nil else { return .disabled }
        if let approvedBytes, startupApprovedDisabled(approvedBytes) { return .requiresApproval }
        return .enabled
    }

    static func isHResultNotFound(_ hresult: Int32) -> Bool {
        hresult == hresultFileNotFound || hresult == hresultPathNotFound
    }

    static func isHResultAccessDenied(_ hresult: Int32) -> Bool {
        hresult == hresultAccessDenied
    }

    /// `HRESULT_FROM_WIN32` for a Win32 error code.
    static func hresultFromWin32(_ code: UInt32) -> Int32 {
        code == 0 ? 0 : Int32(bitPattern: (code & 0x0000_FFFF) | 0x8007_0000)
    }

    #if os(Windows) && canImport(WinSDK)
    enum Live {
        private static func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

        private static func mapRegErr(_ what: String, _ status: LSTATUS) -> LoginItemError {
            let hr = hresultFromWin32(UInt32(bitPattern: status))
            if isHResultAccessDenied(hr) {
                return .denied("\(what): Win32 error \(status)")
            }
            return .failed("\(what): Win32 error \(status)")
        }

        private static func readValue(subkey: String, name: String, flags: DWORD) -> [UInt8]? {
            let subkeyW = wide(subkey)
            let nameW = wide(name)
            var size: DWORD = 0
            let probe = RegGetValueW(HKEY_CURRENT_USER, subkeyW, nameW, flags, nil, nil, &size)
            guard probe == LSTATUS(ERROR_SUCCESS) else { return nil }
            var buffer = [UInt8](repeating: 0, count: Int(size))
            let status = buffer.withUnsafeMutableBytes { raw in
                RegGetValueW(HKEY_CURRENT_USER, subkeyW, nameW, flags, nil, raw.baseAddress, &size)
            }
            guard status == LSTATUS(ERROR_SUCCESS) else { return nil }
            return Array(buffer.prefix(Int(size)))
        }

        private static func readString(subkey: String, name: String) -> String? {
            guard let bytes = readValue(subkey: subkey, name: name, flags: DWORD(RRF_RT_REG_SZ)) else { return nil }
            var units = [UInt16](repeating: 0, count: bytes.count / 2)
            for i in 0..<units.count {
                units[i] = UInt16(bytes[2 * i]) | (UInt16(bytes[2 * i + 1]) << 8)
            }
            if let nul = units.firstIndex(of: 0) { units = Array(units[..<nul]) }
            return String(decoding: units, as: UTF16.self)
        }

        private static func readStatus(forId id: String) -> LoginItemStatus {
            let runValue = readString(subkey: runKey, name: id)
            let approved = readValue(subkey: startupApprovedRunKey, name: id, flags: DWORD(RRF_RT_REG_BINARY))
            return classifyRegistryState(runValue: runValue, approvedBytes: approved)
        }

        private static func currentExe() -> String? {
            var buffer = [UInt16](repeating: 0, count: 32_768)
            let len = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
            guard len > 0 else { return nil }
            return String(decoding: buffer[0..<Int(len)], as: UTF16.self)
        }

        static func status(_ options: LoginItemOptions) -> LoginItemStatus {
            guard case .success(let id) = LoginItem.resolveAppId(options) else { return .notFound }
            return readStatus(forId: id)
        }

        static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            let id: String
            switch LoginItem.resolveAppId(options) {
            case .success(let value): id = value
            case .failure(let err): return .failure(err)
            }
            guard let exe = currentExe() else { return .failure(.failed("current exe: unavailable")) }
            if exe.isEmpty || exe.unicodeScalars.contains(where: { $0 == "\"" || $0 == "\0" || $0 == "\r" || $0 == "\n" }) {
                return .failure(.invalid("executable path cannot be represented in the Windows Run key"))
            }
            let cmd = formatCommand(exe, options.launchArgs)
            var key: HKEY? = nil
            let open = RegCreateKeyExW(HKEY_CURRENT_USER, wide(runKey), 0, nil, 0, REGSAM(KEY_SET_VALUE | KEY_QUERY_VALUE), nil, &key, nil)
            guard open == LSTATUS(ERROR_SUCCESS), let key else { return .failure(mapRegErr("open Run key", open)) }
            defer { RegCloseKey(key) }
            let data = wide(cmd)
            let set = data.withUnsafeBytes { raw in
                RegSetValueExW(key, wide(id), 0, DWORD(REG_SZ), raw.bindMemory(to: BYTE.self).baseAddress, DWORD(raw.count))
            }
            guard set == LSTATUS(ERROR_SUCCESS) else { return .failure(mapRegErr("set Run value", set)) }
            return .success(readStatus(forId: id))
        }

        static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            let id: String
            switch LoginItem.resolveAppId(options) {
            case .success(let value): id = value
            case .failure(let err): return .failure(err)
            }
            var key: HKEY? = nil
            let open = RegOpenKeyExW(HKEY_CURRENT_USER, wide(runKey), 0, REGSAM(KEY_SET_VALUE), &key)
            if isHResultNotFound(hresultFromWin32(UInt32(bitPattern: open))) { return .success(.disabled) }
            guard open == LSTATUS(ERROR_SUCCESS), let key else { return .failure(mapRegErr("open Run key", open)) }
            defer { RegCloseKey(key) }
            let removed = RegDeleteValueW(key, wide(id))
            if removed == LSTATUS(ERROR_SUCCESS) || isHResultNotFound(hresultFromWin32(UInt32(bitPattern: removed))) {
                return .success(.disabled)
            }
            return .failure(mapRegErr("remove Run value", removed))
        }
    }
    #endif
}
