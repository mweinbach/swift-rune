import XCTest
import Foundation
@testable import Rune

/// Ports `crates/rune/src/login_item/tests.rs` (upstream 0a3441c31 + fbbee6d7b).
final class Sync3355DesktopServicesLoginItemTests: XCTestCase {
    private typealias Linux = LoginItemLinux
    private typealias Mac = LoginItemMacOS
    private typealias Win = LoginItemWindows

    func testStatusHelpersClassifyEnabledAndSupported() {
        XCTAssertTrue(LoginItemStatus.enabled.isEnabled)
        XCTAssertFalse(LoginItemStatus.disabled.isEnabled)
        XCTAssertFalse(LoginItemStatus.requiresApproval.isEnabled)
        XCTAssertFalse(LoginItemStatus.notFound.isEnabled)
        XCTAssertFalse(LoginItemStatus.unsupported.isEnabled)

        XCTAssertTrue(LoginItemStatus.enabled.isSupported)
        XCTAssertTrue(LoginItemStatus.disabled.isSupported)
        XCTAssertTrue(LoginItemStatus.requiresApproval.isSupported)
        XCTAssertTrue(LoginItemStatus.notFound.isSupported)
        XCTAssertFalse(LoginItemStatus.unsupported.isSupported)
    }

    func testInMemoryHeadlessIsolationRoundTripsAndSeparatesAppIds() {
        XCTAssertTrue(LoginItem.headless(), "tests must never touch the host login items")
        LoginItem.clearMemoryForTests()
        let appA = LoginItemOptions().appId("com.example.alpha")
        let appB = LoginItemOptions().appId("com.example.beta")

        XCTAssertEqual(LoginItem.status(appA), .disabled)
        XCTAssertEqual(LoginItem.enable(appA), .success(.enabled))
        XCTAssertEqual(LoginItem.status(appA), .enabled)
        XCTAssertEqual(LoginItem.status(appB), .disabled)

        XCTAssertEqual(LoginItem.setEnabled(true, appB), .success(.enabled))
        XCTAssertEqual(LoginItem.disable(appA), .success(.disabled))
        XCTAssertEqual(LoginItem.status(appA), .disabled)
        XCTAssertEqual(LoginItem.status(appB), .enabled)

        XCTAssertEqual(setLoginItem(true), .success(.enabled))
        XCTAssertEqual(loginItemStatus(), .enabled)
        XCTAssertEqual(setLoginItem(false), .success(.disabled))
        XCTAssertEqual(loginItemStatus(), .disabled)
    }

    private func isInvalid(_ result: Result<LoginItemStatus, LoginItemError>) -> Bool {
        if case .failure(.invalid) = result { return true }
        return false
    }

    func testValidationRejectsBadAppIdsDisplayNamesAndArgs() {
        for badId in ["", "  ", " padded", ".hidden", "../escape", "a/b", "a\\b", "a\0b", "a\nb"] {
            XCTAssertTrue(isInvalid(LoginItem.enable(LoginItemOptions().appId(badId))), "expected invalid for app id \(badId.debugDescription)")
        }
        for badName in ["", "   ", "bad\nname", "bad\0name"] {
            let opts = LoginItemOptions().appId("com.example.app").displayName(badName)
            XCTAssertTrue(isInvalid(LoginItem.enable(opts)), "expected invalid for display name \(badName.debugDescription)")
        }
        for badArg in ["line\nbreak", "cr\rbreak", "nul\0byte"] {
            let opts = LoginItemOptions().appId("com.example.app").arg(badArg)
            XCTAssertTrue(isInvalid(LoginItem.enable(opts)), "expected invalid for arg \(badArg.debugDescription)")
        }
        // Invalid explicit options report Disabled from status.
        XCTAssertEqual(LoginItem.status(LoginItemOptions().appId("a/b")), .disabled)

        let opts = LoginItemOptions().appId("dev.rune.sample").displayName("Rune Sample").args(["--hidden"])
        XCTAssertEqual(LoginItem.resolveAppId(opts), .success("dev.rune.sample"))
        XCTAssertEqual(LoginItem.resolveDisplayName(opts, fallbackId: "fallback"), .success("Rune Sample"))
        XCTAssertEqual(LoginItem.resolveDisplayName(LoginItemOptions(), fallbackId: "fallback"), .success("fallback"))
        XCTAssertEqual(opts.appIdOverride, "dev.rune.sample")
        XCTAssertEqual(opts.displayNameOverride, "Rune Sample")
        XCTAssertEqual(opts.launchArgs, ["--hidden"])
        XCTAssertTrue(LoginItemError.unsupported("no").description.contains("unsupported"))

        // Fallback chain: registered default id, then executable stem.
        XCTAssertEqual(LoginItem.resolveAppId(LoginItemOptions(), defaultAppId: "com.example.default", executablePath: "/x/y"), .success("com.example.default"))
        XCTAssertEqual(LoginItem.resolveAppId(LoginItemOptions(), defaultAppId: nil, executablePath: "/opt/bin/notes"), .success("notes"))
        XCTAssertTrue({
            if case .failure(.invalid) = LoginItem.resolveAppId(LoginItemOptions(), defaultAppId: nil, executablePath: nil) { return true }
            return false
        }())
    }

    func testMacOSStatusAndErrorClassificationMapSMAppServiceCodes() {
        XCTAssertEqual(Mac.mapSMStatus(Mac.smStatusNotRegistered), .disabled)
        XCTAssertEqual(Mac.mapSMStatus(Mac.smStatusEnabled), .enabled)
        XCTAssertEqual(Mac.mapSMStatus(Mac.smStatusRequiresApproval), .requiresApproval)
        XCTAssertEqual(Mac.mapSMStatus(Mac.smStatusNotFound), .notFound)
        XCTAssertEqual(Mac.mapSMStatus(99), .unsupported)

        XCTAssertEqual(
            Mac.classifyRegisterError(statusAfter: .requiresApproval, code: Mac.smErrorOperationNotPermitted, description: "Operation not permitted"),
            .success(.requiresApproval)
        )
        XCTAssertEqual(
            Mac.classifyRegisterError(statusAfter: .disabled, code: Mac.smErrorOperationNotPermitted, description: "Operation not permitted"),
            .failure(.denied("Operation not permitted"))
        )
        XCTAssertEqual(
            Mac.classifyRegisterError(statusAfter: .notFound, code: 22, description: "Invalid argument"),
            .failure(.failed("Invalid argument"))
        )
        XCTAssertEqual(Mac.classifyUnregisterError(statusAfter: .disabled, description: "Job not found"), .success(.disabled))
        XCTAssertEqual(Mac.classifyUnregisterError(statusAfter: .enabled, description: "Busy"), .failure(.failed("Busy")))

        #if os(macOS)
        // `SMAppServiceStatus` raw values match the constants.
        XCTAssertEqual(Mac.smStatusEnabled, 1)
        #endif
    }

    func testWindowsCommandQuotingAndParsingHandleSpacesQuotesAndBackslashes() {
        XCTAssertEqual(Win.quoteWin32Arg("--hidden"), "--hidden")
        XCTAssertEqual(Win.quoteWin32Arg(""), #""""#)
        XCTAssertEqual(Win.quoteWin32Arg("two words"), #""two words""#)
        XCTAssertEqual(Win.quoteWin32Arg(#"say "hi""#), #""say \"hi\"""#)
        XCTAssertEqual(Win.quoteWin32Arg(#"C:\My Dir\"#), #""C:\My Dir\\""#)

        let cmd = Win.formatCommand(#"C:\Program Files\Rune App\rune.exe"#, ["--hidden", "with space"])
        XCTAssertEqual(cmd, #""C:\Program Files\Rune App\rune.exe" --hidden "with space""#)
        XCTAssertEqual(Win.parseCommandExe(cmd), #"C:\Program Files\Rune App\rune.exe"#)
        XCTAssertEqual(Win.parseCommandExe(#"C:\Apps\rune.exe --hidden"#), #"C:\Apps\rune.exe"#)
        XCTAssertNil(Win.parseCommandExe("   "))
    }

    func testWindowsRegistryStateAndHResultClassification() {
        let enabledBytes: [UInt8] = [0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let disabledBytes: [UInt8] = [0x03, 0, 0, 0, 0x10, 0x20, 0, 0, 0, 0, 0, 0]
        XCTAssertFalse(Win.startupApprovedDisabled(enabledBytes))
        XCTAssertTrue(Win.startupApprovedDisabled(disabledBytes))
        XCTAssertFalse(Win.startupApprovedDisabled([]))

        XCTAssertEqual(Win.classifyRegistryState(runValue: nil, approvedBytes: nil), .disabled)
        XCTAssertEqual(Win.classifyRegistryState(runValue: "", approvedBytes: nil), .disabled)
        XCTAssertEqual(Win.classifyRegistryState(runValue: #""C:\App\rune.exe""#, approvedBytes: nil), .enabled)
        XCTAssertEqual(Win.classifyRegistryState(runValue: #""C:\App\rune.exe""#, approvedBytes: enabledBytes), .enabled)
        XCTAssertEqual(Win.classifyRegistryState(runValue: #""C:\App\rune.exe""#, approvedBytes: disabledBytes), .requiresApproval)

        XCTAssertTrue(Win.isHResultNotFound(Win.hresultFileNotFound))
        XCTAssertTrue(Win.isHResultNotFound(Win.hresultPathNotFound))
        XCTAssertFalse(Win.isHResultNotFound(Win.hresultAccessDenied))
        XCTAssertTrue(Win.isHResultAccessDenied(Win.hresultAccessDenied))
        XCTAssertEqual(Win.hresultFromWin32(2), Win.hresultFileNotFound)
        XCTAssertEqual(Win.hresultFromWin32(5), Win.hresultAccessDenied)
        XCTAssertEqual(Win.hresultFromWin32(0), 0)
    }

    func testLinuxXDGAutostartDirAndDesktopEscaping() {
        XCTAssertEqual(Linux.desktopFilename("dev.rune.app"), "dev.rune.app.desktop")
        XCTAssertEqual(Linux.desktopFilename("dev.rune.app.desktop"), "dev.rune.app.desktop")

        XCTAssertEqual(
            Linux.autostartDirFromEnv { ["XDG_CONFIG_HOME": "/tmp/xdg-config", "HOME": "/home/tester"][$0] },
            "/tmp/xdg-config/autostart"
        )
        // Relative XDG_CONFIG_HOME must be ignored per XDG Base Directory spec.
        XCTAssertEqual(
            Linux.autostartDirFromEnv { ["XDG_CONFIG_HOME": "relative/config", "HOME": "/home/tester"][$0] },
            "/home/tester/.config/autostart"
        )
        XCTAssertNil(Linux.autostartDirFromEnv { _ in nil })
        XCTAssertNil(Linux.autostartDirFromEnv { ["HOME": ""][$0] })

        XCTAssertEqual(Linux.escapeDesktopString(" Leading"), #"\sLeading"#)
        XCTAssertEqual(Linux.escapeDesktopString(#"a\b"#), #"a\\b"#)
        XCTAssertEqual(Linux.escapeDesktopString("tab\there\nnl\r"), #"tab\there\nnl\r"#)

        XCTAssertEqual(Linux.formatExecArg("/usr/bin/rune"), "/usr/bin/rune")
        XCTAssertEqual(Linux.formatExecArg("/opt/My App/rune"), #""/opt/My App/rune""#)
        XCTAssertEqual(Linux.formatExecArg("100%"), "100%%")
        XCTAssertEqual(Linux.formatExecArg(""), #""""#)
        // Inside quotes: `$` becomes `\$` for Exec, then `\\$` for .desktop string escaping.
        XCTAssertEqual(Linux.formatExecArg("a $b"), #""a \\$b""#)
        XCTAssertEqual(
            Linux.formatExecLine("/opt/My App/rune", ["--hidden", "--tag=100%"]),
            #""/opt/My App/rune" --hidden --tag=100%%"#
        )
    }

    func testLinuxDesktopEntryParseAndTempDirRoundTrip() throws {
        let entry = Linux.formatDesktopEntry(displayName: "Rune Notes", exe: "/opt/Rune Notes/notes", args: ["--hidden"])
        XCTAssertEqual(
            entry,
            "[Desktop Entry]\nType=Application\nVersion=1.0\nName=Rune Notes\nExec=\"/opt/Rune Notes/notes\" --hidden\nX-GNOME-Autostart-enabled=true\n"
        )
        XCTAssertEqual(Linux.parseDesktopEntryStatus(entry), .enabled)

        XCTAssertEqual(Linux.parseDesktopEntryStatus("[Desktop Entry]\nExec=/bin/app\nHidden=true\n"), .disabled)
        XCTAssertEqual(Linux.parseDesktopEntryStatus("[Desktop Entry]\nExec=/bin/app\nX-GNOME-Autostart-enabled=false\n"), .disabled)
        // Keys inside another section must not enable or disable the main [Desktop Entry].
        XCTAssertEqual(
            Linux.parseDesktopEntryStatus("[Desktop Entry]\nExec=/bin/app\n\n[Desktop Action Extra]\nHidden=true\n"),
            .enabled
        )
        XCTAssertEqual(Linux.parseDesktopEntryStatus("[Desktop Entry]\nName=NoExec\n"), .disabled)
        XCTAssertEqual(Linux.parseDesktopEntryStatus("# comment\r\n[Desktop Entry]\r\nExec = /bin/app \r\nHidden=FALSE\r\n"), .enabled)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-login-item-test-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
            .path
        try? FileManager.default.removeItem(atPath: tempDir)
        defer { try? FileManager.default.removeItem(atPath: tempDir) }

        let id = "dev.rune.test-app"
        XCTAssertEqual(Linux.statusInDir(tempDir, appId: id), .disabled)
        XCTAssertEqual(
            Linux.enableInDir(tempDir, appId: id, displayName: "Rune Test", exe: "/opt/Rune Test/app", args: ["--minimized"]),
            .success(.enabled)
        )
        XCTAssertEqual(Linux.statusInDir(tempDir, appId: id), .enabled)
        let writtenPath = (tempDir as NSString).appendingPathComponent("dev.rune.test-app.desktop")
        let written = try String(contentsOfFile: writtenPath, encoding: .utf8)
        XCTAssertTrue(written.contains("Name=Rune Test\n"))
        XCTAssertTrue(written.contains("Exec=\"/opt/Rune Test/app\" --minimized\n"))
        // Re-enabling replaces atomically and leaves no temp files behind.
        XCTAssertEqual(
            Linux.enableInDir(tempDir, appId: id, displayName: "Rune Test 2", exe: "/opt/app", args: []),
            .success(.enabled)
        )
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDir)
        XCTAssertEqual(leftovers, ["dev.rune.test-app.desktop"])

        XCTAssertEqual(Linux.disableInDir(tempDir, appId: id), .success(.disabled))
        XCTAssertEqual(Linux.statusInDir(tempDir, appId: id), .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: writtenPath))
        // Idempotent second disable.
        XCTAssertEqual(Linux.disableInDir(tempDir, appId: id), .success(.disabled))
    }

    private struct ExeError: Error, CustomStringConvertible {
        var description: String
    }

    func testLinuxAutostartExePrefersNonEmptyAppImageEnvAndQuotesSpaces() {
        let mountExe: () -> Result<String, Error> = { .success("/tmp/.mount_RuneAbCdEf/usr/bin/rune") }

        // Unset $APPIMAGE falls back to the running executable.
        XCTAssertEqual(Linux.autostartExeFromEnv({ _ in nil }, currentExe: mountExe), .success("/tmp/.mount_RuneAbCdEf/usr/bin/rune"))
        // Empty $APPIMAGE falls back to the running executable.
        XCTAssertEqual(
            Linux.autostartExeFromEnv({ $0 == "APPIMAGE" ? "" : nil }, currentExe: mountExe),
            .success("/tmp/.mount_RuneAbCdEf/usr/bin/rune")
        )
        // Non-empty $APPIMAGE overrides (even if the executable lookup would fail).
        let appimageSimple = "/home/tester/Applications/Rune.AppImage"
        XCTAssertEqual(
            Linux.autostartExeFromEnv({ $0 == "APPIMAGE" ? appimageSimple : nil }, currentExe: {
                XCTFail("should not call current exe")
                return .failure(ExeError(description: "should not call current_exe"))
            }),
            .success(appimageSimple)
        )
        // $APPIMAGE with spaces is resolved and properly quoted in the generated Exec= line.
        let appimageSpaces = "/home/tester/My Apps/Rune Notes.AppImage"
        guard case .success(let resolved) = Linux.autostartExeFromEnv({ $0 == "APPIMAGE" ? appimageSpaces : nil }, currentExe: mountExe) else {
            return XCTFail("non-empty APPIMAGE resolves")
        }
        XCTAssertEqual(resolved, appimageSpaces)
        let entry = Linux.formatDesktopEntry(displayName: "Rune Notes", exe: resolved, args: ["--hidden"])
        XCTAssertTrue(entry.contains("Exec=\"/home/tester/My Apps/Rune Notes.AppImage\" --hidden\n"), entry)
        XCTAssertEqual(Linux.parseDesktopEntryStatus(entry), .enabled)

        // Fallback propagates executable lookup errors when $APPIMAGE is unset.
        guard case .failure(.failed(let message)) = Linux.autostartExeFromEnv({ _ in nil }, currentExe: { .failure(ExeError(description: "missing")) }) else {
            return XCTFail("expected failed")
        }
        XCTAssertTrue(message.contains("current exe"))
    }
}
