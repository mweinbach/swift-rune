import Foundation
#if os(Linux) && canImport(CRuneDesktopServices)
import CRuneDesktopServices
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#elseif canImport(WASILibc)
import WASILibc
#endif

// MARK: - Linux login-item backend (`crates/rune/src/login_item/linux.rs`)
//
// XDG autostart (`$XDG_CONFIG_HOME/autostart/<app-id>.desktop`) for standard desktop sessions.
// The pure helpers compile on every platform so they can be unit-tested anywhere; the live
// backend is `#if os(Linux)`.

internal enum LoginItemLinux {
    private static let tmpSeq = TmpSequence()

    private final class TmpSequence: @unchecked Sendable {
        private let lock = NSLock()
        private var next: UInt64 = 1
        func take() -> UInt64 { lock.withLock { defer { next &+= 1 }; return next } }
    }

    /// Normalises `appId` into a `<app-id>.desktop` filename without doubling `.desktop`.
    static func desktopFilename(_ appId: String) -> String {
        let stem = appId.hasSuffix(".desktop") ? String(appId.dropLast(".desktop".count)) : appId
        return "\(stem).desktop"
    }

    /// Whether `path` is absolute for the host (`Path::is_absolute`).
    private static func isAbsolutePath(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        #if os(Windows)
        let scalars = Array(path.unicodeScalars)
        if scalars.count >= 3, scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/" { return true }
        if path.hasPrefix("\\\\") { return true }
        #endif
        return false
    }

    private static func join(_ base: String, _ parts: String...) -> String {
        var url = URL(fileURLWithPath: base, isDirectory: true)
        for part in parts { url.appendPathComponent(part) }
        return url.path
    }

    /// Resolves the XDG autostart directory from environment variables per the XDG Base Directory
    /// specification (`$XDG_CONFIG_HOME/autostart` when absolute, else `$HOME/.config/autostart`).
    static func autostartDirFromEnv(_ variable: (String) -> String?) -> String? {
        if let xdg = variable("XDG_CONFIG_HOME"), !xdg.isEmpty, isAbsolutePath(xdg) {
            return join(xdg, "autostart")
        }
        guard let home = variable("HOME"), !home.isEmpty, isAbsolutePath(home) else {
            return nil
        }
        return join(home, ".config", "autostart")
    }

    /// Resolves the executable path written to the XDG autostart `Exec=` line.
    ///
    /// Inside an AppImage the running executable points into a temporary FUSE mount (such as
    /// `/tmp/.mount_AppXXXXXX/usr/bin/app`) that vanishes after exit or reboot. When the AppImage
    /// runtime exports a non-empty `$APPIMAGE`, prefer that path (fbbee6d7b).
    static func autostartExeFromEnv(
        _ variable: (String) -> String?,
        currentExe: () -> Result<String, Error>
    ) -> Result<String, LoginItemError> {
        if let appimage = variable("APPIMAGE"), !appimage.isEmpty {
            return .success(appimage)
        }
        switch currentExe() {
        case .success(let path): return .success(path)
        case .failure(let err): return .failure(.failed("current exe: \(err)"))
        }
    }

    /// Escapes a Desktop Entry `string` / `localestring` value per the Freedesktop Desktop Entry
    /// specification (`\`, `\n`, `\r`, `\t`, and a leading space as `\s`).
    static func escapeDesktopString(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for (idx, ch) in value.unicodeScalars.enumerated() {
            switch ch {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case " " where idx == 0: out += "\\s"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    private static func isExecReserved(_ ch: Unicode.Scalar) -> Bool {
        switch ch {
        case " ", "\t", "\n", "\"", "'", "\\", ">", "<", "~", "|", "&", ";", "$", "*", "?", "#", "(", ")", "`":
            return true
        default:
            return false
        }
    }

    /// Formats one `Exec=` argument per the Freedesktop Desktop Entry specification:
    /// 1. Escapes `%` as `%%` so field codes are not expanded.
    /// 2. Quotes arguments that are empty or contain reserved characters, escaping `"`, `` ` ``,
    ///    `$`, and `\` inside double quotes.
    /// 3. Applies general Desktop Entry string-value escaping (`\` -> `\\`, etc.).
    static func formatExecArg(_ arg: String) -> String {
        let pctEscaped = arg.utf8.contains(UInt8(ascii: "%"))
            ? arg.replacingOccurrences(of: "%", with: "%%", options: .literal)
            : arg
        let token: String
        if pctEscaped.isEmpty || pctEscaped.unicodeScalars.contains(where: isExecReserved) {
            var quoted = "\""
            for ch in pctEscaped.unicodeScalars {
                if ch == "\"" || ch == "`" || ch == "$" || ch == "\\" {
                    quoted += "\\"
                }
                quoted.unicodeScalars.append(ch)
            }
            quoted += "\""
            token = quoted
        } else {
            token = pctEscaped
        }
        return escapeDesktopString(token)
    }

    /// Formats the full `Exec=` value for an executable and optional arguments.
    static func formatExecLine(_ exe: String, _ args: [String]) -> String {
        var out = formatExecArg(exe)
        for arg in args {
            out += " "
            out += formatExecArg(arg)
        }
        return out
    }

    /// Builds the full `.desktop` file contents for an XDG autostart entry.
    static func formatDesktopEntry(displayName: String, exe: String, args: [String]) -> String {
        "[Desktop Entry]\nType=Application\nVersion=1.0\nName=\(escapeDesktopString(displayName))\nExec=\(formatExecLine(exe, args))\nX-GNOME-Autostart-enabled=true\n"
    }

    /// Parses an XDG autostart `.desktop` file's `[Desktop Entry]` section into a status.
    static func parseDesktopEntryStatus(_ contents: String) -> LoginItemStatus {
        var inDesktopEntry = false
        var hasExec = false
        var hidden = false
        var gnomeEnabled: Bool? = nil

        for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var line = String(rawLine)
            if line.hasSuffix("\r") { line.removeLast() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inDesktopEntry = line == "[Desktop Entry]"
                continue
            }
            if !inDesktopEntry { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "Exec":
                hasExec = !value.isEmpty
            case "Hidden":
                hidden = value.lowercased() == "true"
            case "X-GNOME-Autostart-enabled":
                if value.lowercased() == "true" {
                    gnomeEnabled = true
                } else if value.lowercased() == "false" {
                    gnomeEnabled = false
                }
            default:
                break
            }
        }

        if hidden || gnomeEnabled == false { return .disabled }
        return hasExec ? .enabled : .disabled
    }

    static func statusInDir(_ dir: String, appId: String) -> LoginItemStatus {
        let path = join(dir, desktopFilename(appId))
        guard let data = FileManager.default.contents(atPath: path),
              let contents = String(data: data, encoding: .utf8) else {
            return .disabled
        }
        return parseDesktopEntryStatus(contents)
    }

    static func enableInDir(
        _ dir: String,
        appId: String,
        displayName: String,
        exe: String,
        args: [String]
    ) -> Result<LoginItemStatus, LoginItemError> {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        } catch {
            return .failure(.failed("create autostart directory: \(error.localizedDescription)"))
        }
        let filename = desktopFilename(appId)
        let target = join(dir, filename)
        let seq = tmpSeq.take()
        let tmp = join(dir, ".\(filename).\(ProcessInfo.processInfo.processIdentifier).\(seq).tmp")
        let contents = formatDesktopEntry(displayName: displayName, exe: exe, args: args)
        do {
            try Data(contents.utf8).write(to: URL(fileURLWithPath: tmp))
        } catch {
            try? fm.removeItem(atPath: tmp)
            return .failure(.failed("write autostart file: \(error.localizedDescription)"))
        }
        #if os(Windows)
        // MSVCRT `rename` refuses to overwrite; the XDG backend only runs live on Linux.
        try? fm.removeItem(atPath: target)
        #endif
        if rename(tmp, target) != 0 {
            let message = String(cString: strerror(errno))
            try? fm.removeItem(atPath: tmp)
            return .failure(.failed("install autostart file: \(message)"))
        }
        return .success(.enabled)
    }

    static func disableInDir(_ dir: String, appId: String) -> Result<LoginItemStatus, LoginItemError> {
        let target = join(dir, desktopFilename(appId))
        let fm = FileManager.default
        guard fm.fileExists(atPath: target) else { return .success(.disabled) }
        do {
            try fm.removeItem(atPath: target)
            return .success(.disabled)
        } catch {
            if !fm.fileExists(atPath: target) { return .success(.disabled) }
            return .failure(.failed("remove autostart file: \(error.localizedDescription)"))
        }
    }

    #if os(Linux)
    enum Live {
        private static func inFlatpak() -> Bool {
            FileManager.default.fileExists(atPath: "/.flatpak-info")
        }

        private static func env(_ key: String) -> String? {
            ProcessInfo.processInfo.environment[key]
        }

        private static func currentExe() -> Result<String, Error> {
            do {
                return .success(try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))
            } catch {
                if let path = Bundle.main.executablePath { return .success(path) }
                return .failure(error)
            }
        }

        static func status(_ options: LoginItemOptions) -> LoginItemStatus {
            if inFlatpak() {
                // `org.freedesktop.portal.Background` has no read-only query method.
                return .unsupported
            }
            guard case .success(let id) = LoginItem.resolveAppId(options) else { return .notFound }
            guard let dir = autostartDirFromEnv(env) else { return .unsupported }
            return statusInDir(dir, appId: id)
        }

        static func enable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            if inFlatpak() {
                return flatpakRequest(enabled: true, args: options.launchArgs)
            }
            let id: String
            switch LoginItem.resolveAppId(options) {
            case .success(let value): id = value
            case .failure(let err): return .failure(err)
            }
            let displayName: String
            switch LoginItem.resolveDisplayName(options, fallbackId: id) {
            case .success(let value): displayName = value
            case .failure(let err): return .failure(err)
            }
            guard let dir = autostartDirFromEnv(env) else {
                return .failure(.unsupported("no XDG_CONFIG_HOME or HOME directory found"))
            }
            let exe: String
            switch autostartExeFromEnv(env, currentExe: currentExe) {
            case .success(let value): exe = value
            case .failure(let err): return .failure(err)
            }
            return enableInDir(dir, appId: id, displayName: displayName, exe: exe, args: options.launchArgs)
        }

        static func disable(_ options: LoginItemOptions) -> Result<LoginItemStatus, LoginItemError> {
            if inFlatpak() {
                return flatpakRequest(enabled: false, args: [])
            }
            let id: String
            switch LoginItem.resolveAppId(options) {
            case .success(let value): id = value
            case .failure(let err): return .failure(err)
            }
            guard let dir = autostartDirFromEnv(env) else {
                return .failure(.unsupported("no XDG_CONFIG_HOME or HOME directory found"))
            }
            return disableInDir(dir, appId: id)
        }

        /// Let the portal launch the Flatpak's default command unless the
        /// caller supplied arguments. Custom commands use only the executable
        /// name, since the host and the sandbox have different mount points.
        static func portalCommand(enabled: Bool, args: [String], executable: () -> Result<String, Error>) -> [String] {
            guard enabled, !args.isEmpty, case .success(let path) = executable(),
                  let name = path.split(separator: "/").last else { return [] }
            return [String(name)] + args
        }

        private static func flatpakRequest(enabled: Bool, args: [String]) -> Result<LoginItemStatus, LoginItemError> {
            #if canImport(CRuneDesktopServices)
            let argv = portalCommand(enabled: enabled, args: args, executable: currentExe)
            let storage = argv.map { strdup($0) }
            defer { for pointer in storage { free(pointer) } }
            guard storage.allSatisfy({ $0 != nil }) else { return .failure(.failed("background portal command")) }
            let pointers: [UnsafePointer<CChar>?] = storage.map { UnsafePointer($0) } + [nil]
            var diagnostic: UnsafeMutablePointer<CChar>?
            let code = rune_linux_login_item(RuneAppIdentity.appId, enabled ? 1 : 0, pointers, &diagnostic)
            defer { rune_login_item_free(diagnostic) }
            let message = diagnostic.map { String(cString: $0) } ?? "background portal"
            switch code {
            case 1: return .success(.enabled)
            case 0: return .success(.disabled)
            case -2: return .failure(.unsupported(message))
            case -3: return .failure(.denied(message))
            default: return .failure(.failed(message))
            }
            #else
            return .failure(.unsupported("XDG Background portal is unavailable"))
            #endif
        }
    }
    #endif
}
