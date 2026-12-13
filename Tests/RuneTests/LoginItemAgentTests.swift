import Foundation
import Testing
@testable import Rune

@Suite struct LoginItemAgentTests {
    private typealias Mac = LoginItemMacOS
    private let main = LoginItemOptions().appId("dev.rune.login-agent-tests")
    private let file = "dev.rune.helper.plist"

    @Test func launchArgumentEscapingChecksLiteralBytesInsideUnicodeClusters() {
        let accented = "📂/cafe\u{301}/"
        #expect(LoginItemLinux.formatExecArg(accented) == accented)
        #expect(LoginItemLinux.formatExecArg(accented + "%\u{301}%U") == accented + "%%\u{301}%%U")
        #expect(LoginItemWindows.quoteWin32Arg(accented) == accented)
        #expect(LoginItemWindows.quoteWin32Arg(accented + " \u{301}") == "\"" + accented + " \u{301}\"")
    }

    @Test func headlessAgentKeysAreIndependentFromTheMainAppAndOtherAgents() throws {
        try #require(LoginItem.headless())
        let helper = main.arg("--hidden").macosAgentPlist(file)
        let worker = main.macosAgentPlist("dev.rune.other.plist")
        #expect(main.macosAgentPlistName == nil)
        #expect(Mac.Target(main) == .mainApp)
        #expect(Mac.Target(helper) == .agent(plist: file))
        #expect(helper.appIdOverride == main.appIdOverride)
        #expect(helper.macosAgentPlistName == file)
        #expect(helper.launchArgs == ["--hidden"])
        #expect(LoginItem.status(main) == .disabled)
        #expect(LoginItem.enable(helper) == .success(.enabled))
        #expect(LoginItem.status(helper) == .enabled)
        #expect(LoginItem.status(main) == .disabled)
        #expect(LoginItem.status(worker) == .disabled)
        #expect(LoginItem.status(helper.appId("dev.rune.other")) == .disabled)
        #expect(LoginItem.enable(main) == .success(.enabled))
        #expect(LoginItem.disable(helper) == .success(.disabled))
        #expect(LoginItem.status(main) == .enabled)
        #expect(LoginItem.status(helper) == .disabled)
        #expect(LoginItem.disable(main) == .success(.disabled))
        let accented = main.macosAgentPlist("Café.plist")
        #expect(LoginItem.enable(accented) == .success(.enabled))
        #expect(LoginItem.status(main.macosAgentPlist("Cafe\u{301}.plist")) == .disabled)
        #expect(LoginItem.disable(accented) == .success(.disabled))
        try LoginItem.openSettings().get()
        try LoginItem.openSettings().get()
    }

    @Test func rejectsUnsafeNamesBeforeAnyBackendCall() {
        for valid in [file, "dev.rune.bg_worker-1.plist", "My App Helper.plist"] {
            #expect(LoginItem.validateMacosAgentPlist(valid) == .success(valid))
        }
        for name in [
            "", "   ", " " + file, file + " ", ".plist", ".hidden.plist", "../escape.plist",
            "a/../b.plist", "Contents/Library/LaunchAgents/foo.plist", "sub\\app.plist",
            "C:job.plist", "app..plist", "x\0.plist", "x\n.plist", "x\r.plist", "x\t.plist",
            "job", "job.PLIST", "job.plist.bak", "x/\u{301}.plist", ".\u{301}hidden.plist",
            "x..\u{301}.plist", "x\u{80}.plist", "\u{2002}foo.plist"
        ] {
            guard case .failure(.invalid(let why)) = LoginItem.validateMacosAgentPlist(name) else {
                Issue.record("Accepted unsafe plist name \(name.debugDescription)")
                continue
            }
            let options = main.macosAgentPlist(name)
            #expect(LoginItem.status(options) == .disabled)
            #expect(LoginItem.enable(options) == .failure(.invalid(why)))
            #expect(LoginItem.disable(options) == .failure(.invalid(why)))
        }
    }

    private final class Backend: Mac.Services {
        var bundlePath: String? = "/Applications/Rune Notes.app"
        var supportsSettings = true
        var available = true
        var found = true
        var serviceAvailable = true
        var checked: [String] = []
        var opened: [Mac.Target] = []
        var registrations: [Mac.Target] = []
        var removals: [Mac.Target] = []
        var settingsCount = 0
        var mainStatus = LoginItemStatus.disabled
        var agentStatus = LoginItemStatus.disabled
        var operationError: NSError?

        func supports(_ target: Mac.Target) -> Bool { available }
        func exists(_ path: String) -> Bool {
            checked.append(path)
            return found
        }
        func open(_ target: Mac.Target) -> Mac.Target? {
            opened.append(target)
            return serviceAvailable ? target : nil
        }
        func status(_ service: Mac.Target) -> LoginItemStatus {
            service == .mainApp ? mainStatus : agentStatus
        }
        func setEnabled(_ enabled: Bool, for service: Mac.Target) throws {
            if enabled { registrations.append(service) } else { removals.append(service) }
            if let operationError { throw operationError }
            if service == .mainApp { mainStatus = enabled ? .enabled : .disabled }
            else { agentStatus = enabled ? .enabled : .disabled }
        }
        func openSettings() { settingsCount += 1 }
    }

    @Test func bundlePathsAndExactServiceSelection() throws {
        let backend = Backend()
        let bundle = try #require(backend.bundlePath)
        #expect(Mac.appBundlePath(identifier: "dev.rune.notes", path: bundle) == bundle)
        #expect(Mac.appBundlePath(identifier: nil, path: bundle) == nil)
        #expect(Mac.appBundlePath(identifier: "", path: bundle) == nil)
        #expect(Mac.appBundlePath(identifier: "dev.rune.notes", path: nil) == nil)
        #expect(Mac.appBundlePath(identifier: "dev.rune.notes", path: "/usr/bin/tool") == nil)
        #expect(Mac.status(main, with: backend) == .disabled)
        #expect(Mac.setEnabled(true, main, with: backend) == .success(.enabled))
        #expect(backend.checked.isEmpty)
        let agent = main.macosAgentPlist(file)
        #expect(Mac.status(agent, with: backend) == .disabled)
        #expect(backend.checked == [bundle + "/Contents/Library/LaunchAgents/" + file])
        #expect(Mac.setEnabled(true, agent, with: backend) == .success(.enabled))
        #expect(Mac.status(agent, with: backend) == .enabled)
        #expect(Mac.setEnabled(false, agent, with: backend) == .success(.disabled))
        #expect(backend.registrations == [.mainApp, .agent(plist: file)])
        #expect(backend.removals == [.agent(plist: file)])
        #expect(Mac.status(main, with: backend) == .enabled)
        let opened = backend.opened
        backend.found = false
        #expect(Mac.status(agent, with: backend) == .notFound)
        for enabled in [true, false] {
            guard case .failure(.failed(let why)) = Mac.setEnabled(enabled, agent, with: backend) else {
                Issue.record("A missing agent must fail")
                continue
            }
            #expect(why.contains("Contents/Library/LaunchAgents/" + file))
        }
        #expect(backend.opened == opened)
    }

    @Test func unavailableAndUnbundledHostsDoNotOpenServices() throws {
        let backend = Backend()
        for item in [main, main.macosAgentPlist(file)] {
            backend.available = false
            #expect(Mac.status(item, with: backend) == .unsupported)
            #expect(Mac.setEnabled(true, item, with: backend) ==
                .failure(.unsupported("login items require macOS 13 or later")))
            backend.available = true
            backend.bundlePath = nil
            #expect(Mac.status(item, with: backend) == .notFound)
            guard case .failure(.unsupported) = Mac.setEnabled(false, item, with: backend) else {
                Issue.record("An unbundled app cannot unregister a login item")
                continue
            }
        }
        #expect(backend.opened.isEmpty)
        try Mac.openSettings(with: backend).get()
        backend.bundlePath = "/Applications/Rune.app"
        try Mac.openSettings(with: backend).get()
        backend.supportsSettings = false
        #expect(throws: LoginItemError.unsupported("opening login item settings requires macOS 13 or later")) {
            try Mac.openSettings(with: backend).get()
        }
        #expect(backend.settingsCount == 2)
        backend.serviceAvailable = false
        for item in [main, main.macosAgentPlist(file)] {
            #expect(Mac.status(item, with: backend) == .notFound)
            #expect(Mac.setEnabled(true, item, with: backend) == .failure(Mac.Target(item).missingService))
            #expect(Mac.setEnabled(false, item, with: backend) == .failure(Mac.Target(item).missingService))
        }
        #expect(backend.registrations.isEmpty)
        #expect(backend.removals.isEmpty)
        #if !os(macOS)
        guard case .failure(.unsupported) = LoginItemSystem.openSettings() else {
            Issue.record("Unexpected login settings support")
            return
        }
        #endif
    }

    @Test func postOperationStatusWinsForApprovalAndIdempotentRemoval() {
        let backend = Backend()
        let item = main.macosAgentPlist(file)
        backend.operationError = NSError(domain: "SM", code: 1, userInfo: [NSLocalizedDescriptionKey: "denied"])
        backend.agentStatus = .requiresApproval
        #expect(Mac.setEnabled(true, item, with: backend) == .success(.requiresApproval))
        backend.agentStatus = .disabled
        #expect(Mac.setEnabled(true, item, with: backend) == .failure(.denied("denied")))
        #expect(Mac.setEnabled(false, item, with: backend) == .success(.disabled))
        backend.agentStatus = .enabled
        #expect(Mac.setEnabled(false, item, with: backend) == .failure(.failed("denied")))
    }

    #if os(Linux)
    @Test func flatpakUsesTheDefaultCommandUnlessArgumentsAreSupplied() {
        typealias Linux = LoginItemLinux.Live
        let args = ["--hidden", "a b", "%1", "$HOME"]
        #expect(Linux.portalCommand(enabled: true, args: args) { .success("/app/bin/My App") } ==
            ["My App"] + args)
        #expect(Linux.portalCommand(enabled: true, args: args) { .failure(CocoaError(.fileNoSuchFile)) }.isEmpty)
        let unexpected: () -> Result<String, Error> = {
            Issue.record("Unexpected executable lookup")
            return .success("/app/bin/My App")
        }
        #expect(Linux.portalCommand(enabled: false, args: args, executable: unexpected).isEmpty)
        #expect(Linux.portalCommand(enabled: true, args: [], executable: unexpected).isEmpty)
    }
    #endif
}
