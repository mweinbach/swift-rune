import Foundation
import Testing
@testable import Rune

@Suite("Sync2921AppServicesModulesTests")
struct Sync2921AppServicesModulesTests {

    // MARK: - Credentials (crates/rune/src/credentials.rs + credentials/apple.rs)

    private final class MockAppleKeychainOps: AppleKeychainOps, @unchecked Sendable {
        var usesMatchLimitAllOnDelete: Bool
        var updateResult: Int32 = AppleKeychainStatus.itemNotFound
        var addResult: Int32 = AppleKeychainStatus.success
        var copyResult: (Int32, AppleKeychainCopyResult?) = (AppleKeychainStatus.itemNotFound, nil)
        var deleteResult: Int32 = AppleKeychainStatus.success

        var lastUpdateQuery: [AppleKeychainKey: AppleKeychainValue]?
        var lastUpdateChanges: [AppleKeychainKey: AppleKeychainValue]?
        var lastAddAttributes: [AppleKeychainKey: AppleKeychainValue]?
        var lastCopyQuery: [AppleKeychainKey: AppleKeychainValue]?
        var lastDeleteQuery: [AppleKeychainKey: AppleKeychainValue]?
        var callLog: [String] = []

        init(usesMatchLimitAllOnDelete: Bool = true) {
            self.usesMatchLimitAllOnDelete = usesMatchLimitAllOnDelete
        }

        func secItemUpdate(
            query: [AppleKeychainKey: AppleKeychainValue],
            changes: [AppleKeychainKey: AppleKeychainValue]
        ) -> Int32 {
            callLog.append("update")
            lastUpdateQuery = query
            lastUpdateChanges = changes
            return updateResult
        }

        func secItemAdd(attributes: [AppleKeychainKey: AppleKeychainValue]) -> Int32 {
            callLog.append("add")
            lastAddAttributes = attributes
            return addResult
        }

        func secItemCopyMatching(
            query: [AppleKeychainKey: AppleKeychainValue]
        ) -> (Int32, AppleKeychainCopyResult?) {
            callLog.append("copy")
            lastCopyQuery = query
            return copyResult
        }

        func secItemDelete(query: [AppleKeychainKey: AppleKeychainValue]) -> Int32 {
            callLog.append("delete")
            lastDeleteQuery = query
            return deleteResult
        }
    }

    @Test("Credentials memory store CRUD, overwrite, validation, and isolation")
    func credentialsMemoryCRUDAndValidation() throws {
        let a = Credentials.memory()
        let b = Credentials.memory()
        #expect(!a.isPersistent)
        #expect(a.description == "Credentials::memory")

        // Validation rejects empty service and embedded NUL in service or account.
        #expect(throws: CredentialError.empty) {
            try a.write(service: "", account: "u", secret: [1])
        }
        #expect(throws: CredentialError.invalid) {
            try a.write(service: "svc\0bad", account: "u", secret: [1])
        }
        #expect(throws: CredentialError.invalid) {
            try a.write(service: "svc", account: "u\0bad", secret: [1])
        }
        #expect(throws: CredentialError.empty) {
            _ = try a.read(service: "")
        }
        #expect(throws: CredentialError.invalid) {
            try a.delete(service: "a\0b")
        }

        // Write / read / overwrite / isolation.
        #expect(try a.read(service: "com.rune.test") == nil)
        try a.write(service: "com.rune.test", account: "alice", secretString: "s3cr3t")
        let read1 = try a.read(service: "com.rune.test")
        #expect(read1?.account == "alice")
        #expect(read1?.secretString == "s3cr3t")
        #expect(read1?.secretData == Data("s3cr3t".utf8))
        #expect(try b.read(service: "com.rune.test") == nil)

        try a.write(service: "com.rune.test", account: "bob", secret: Data([0xDE, 0xAD]))
        let read2 = try a.read(service: "com.rune.test")
        #expect(read2?.account == "bob")
        #expect(read2?.secret == [0xDE, 0xAD])

        // Delete existing and missing both succeed.
        try a.delete(service: "com.rune.test")
        #expect(try a.read(service: "com.rune.test") == nil)
        try a.delete(service: "com.rune.test")
    }

    @Test("Credentials.system() uses memory store under XCTest / RUNE_CREDENTIALS=memory / headless")
    func credentialsSystemMemoryGuard() {
        #expect(Credentials.shouldUseMemoryStore(environment: [credentialMemoryEnv: "memory"]))
        let sys = Credentials.system(environment: [credentialMemoryEnv: "memory"])
        #expect(!sys.isPersistent)
    }

    @Test func exactKeychainOperationsNeverMatchSiblingAccounts() throws {
        let ops = MockAppleKeychainOps(usesMatchLimitAllOnDelete: true)
        try AppleKeychainCredentials.writeWith(ops, service: "s", account: "a", secret: [3], exact: true)
        #expect(ops.lastUpdateQuery?[.attrAccount] == .string("a"))
        #expect(ops.lastUpdateChanges == [.valueData: .data([3])])
        #expect(ops.lastAddAttributes?[.attrAccount] == .string("a"))
        #expect(try AppleKeychainCredentials.readWith(ops, service: "s", account: "a") == nil)
        #expect(ops.lastCopyQuery?[.attrAccount] == .string("a"))
        #expect(try AppleKeychainCredentials.deleteWith(ops, service: "s", account: "a"))
        #expect(ops.lastDeleteQuery?[.attrAccount] == .string("a"))
        #expect(ops.lastDeleteQuery?[.matchLimit] == nil)
        ops.deleteResult = AppleKeychainStatus.itemNotFound
        #expect(try !AppleKeychainCredentials.deleteWith(ops, service: "s", account: "a"))
    }

    @Test("AppleKeychainCredentials updates before add, maps errSecDuplicateItem/denied, and gates matchLimitAll")
    func appleKeychainOpsBehavior() throws {
        // First write: update -> itemNotFound, then add -> success.
        let ops = MockAppleKeychainOps(usesMatchLimitAllOnDelete: true)
        ops.updateResult = AppleKeychainStatus.itemNotFound
        ops.addResult = AppleKeychainStatus.success
        try AppleKeychainCredentials.writeWith(ops, service: "svc", account: "acc", secret: [1, 2, 3])
        #expect(ops.callLog == ["update", "add"])
        #expect(ops.lastAddAttributes?[.attrService] == .string("svc"))
        #expect(ops.lastAddAttributes?[.attrAccount] == .string("acc"))
        #expect(ops.lastAddAttributes?[.valueData] == .data([1, 2, 3]))

        // Existing item: update succeeds, add NOT called.
        ops.callLog.removeAll()
        ops.updateResult = AppleKeychainStatus.success
        try AppleKeychainCredentials.writeWith(ops, service: "svc", account: "acc2", secret: [9])
        #expect(ops.callLog == ["update"])

        // Denied / authFailed / interactionNotAllowed -> .denied.
        ops.updateResult = AppleKeychainStatus.userCanceled
        #expect(throws: CredentialError.denied) {
            try AppleKeychainCredentials.writeWith(ops, service: "svc", account: "a", secret: [1])
        }
        ops.updateResult = AppleKeychainStatus.interactionNotAllowed
        #expect(throws: CredentialError.denied) {
            try AppleKeychainCredentials.writeWith(ops, service: "svc", account: "a", secret: [1])
        }

        // Duplicate item maps to .failed mentioning errSecDuplicateItem.
        ops.updateResult = AppleKeychainStatus.duplicateItem
        do {
            try AppleKeychainCredentials.writeWith(ops, service: "svc", account: "a", secret: [1])
            Issue.record("expected duplicateItem error")
        } catch CredentialError.failed(let msg) {
            #expect(msg.contains("errSecDuplicateItem"))
        }

        // Read existing & missing.
        ops.copyResult = (AppleKeychainStatus.success, AppleKeychainCopyResult(account: "acc2", secret: [4, 5]))
        let cred = try AppleKeychainCredentials.readWith(ops, service: "svc")
        #expect(cred == Credential(account: "acc2", secret: [4, 5]))
        #expect(ops.lastCopyQuery?[.matchLimit] == .matchLimitOne)

        ops.copyResult = (AppleKeychainStatus.itemNotFound, nil)
        #expect(try AppleKeychainCredentials.readWith(ops, service: "svc") == nil)

        // Delete: macOS includes matchLimitAll; iOS omits matchLimit.
        ops.deleteResult = AppleKeychainStatus.success
        try AppleKeychainCredentials.deleteWith(ops, service: "svc")
        #expect(ops.lastDeleteQuery?[.matchLimit] == .matchLimitAll)

        let iosOps = MockAppleKeychainOps(usesMatchLimitAllOnDelete: false)
        try AppleKeychainCredentials.deleteWith(iosOps, service: "svc")
        #expect(iosOps.lastDeleteQuery?[.matchLimit] == nil)
    }

    // MARK: - Haptics (crates/rune/src/haptics.rs + platform/macos/haptics.rs)

    private final class RecordingHapticPerformer: MacOSHapticPerformer, @unchecked Sendable {
        private let lock = NSLock()
        private var recordedStorage: [(MacOSHapticPattern, MacOSHapticPerformanceTime)] = []

        var recorded: [(MacOSHapticPattern, MacOSHapticPerformanceTime)] {
            lock.withLock { recordedStorage }
        }

        func performPattern(_ pattern: MacOSHapticPattern, time: MacOSHapticPerformanceTime) {
            lock.withLock { recordedStorage.append((pattern, time)) }
        }
    }

    @Test("HapticQueue 30ms same-kind cooldown, different-kind bypass, and 32-entry ring buffer overflow")
    func hapticCooldownAndRingBuffer() {
        var queue = HapticQueue()
        #expect(queue.push(.selection, at: 1.000) == .performed)
        // Same variant within 30ms -> throttled.
        #expect(queue.push(.selection, at: 1.029) == .throttled)
        // Different variant bypasses cooldown and starts fresh window.
        #expect(queue.push(.alignment, at: 1.029) == .performed)
        // Original variant now differs from latest (.alignment) -> fires.
        #expect(queue.push(.selection, at: 1.029) == .performed)
        // At exactly +30ms cooldown expires -> fires.
        #expect(queue.push(.selection, at: 1.059) == .performed)
        #expect(queue.take() == [.selection, .alignment, .selection, .selection])
        #expect(queue.isEmpty)

        // Overflow ring buffer beyond 32 entries: drops oldest, keeps newest 32 in FIFO order.
        for i in 0..<40 {
            let kind: Haptic = (i % 2 == 0) ? .impact(.soft) : .impact(.rigid)
            #expect(queue.push(kind, at: Double(i)) == .performed)
        }
        #expect(queue.count == HapticConstants.maxPending)
        let drained = queue.take()
        #expect(drained.count == 32)
        // The platform maps intensities at playback. The queue must keep
        // each requested strength unchanged, including soft and rigid.
        let expected: [Haptic] = (8..<40).map { i in
            .impact(i.isMultiple(of: 2) ? .soft : .rigid)
        }
        #expect(drained == expected)

        // Flush suppresses when headless/not-playing.
        _ = queue.push(.levelChange, at: 100.0)
        var played: [Haptic] = []
        queue.flush(play: false, openUrlsNatively: true) { played.append($0) }
        #expect(played.isEmpty)
        #expect(queue.isEmpty)
    }

    @Test("AppleHaptics maps macOS patterns and returns unsupported for notifications")
    func appleHapticsPatternMapping() {
        let performer = RecordingHapticPerformer()
        #expect(AppleHaptics.performWith(performer, haptic: .selection) == .performed)
        #expect(AppleHaptics.performWith(performer, haptic: .impact(.light)) == .performed)
        #expect(AppleHaptics.performWith(performer, haptic: .impact(.heavy)) == .performed)
        #expect(AppleHaptics.performWith(performer, haptic: .success) == .unsupported)
        #expect(AppleHaptics.performWith(performer, haptic: .warning) == .unsupported)
        #expect(AppleHaptics.performWith(performer, haptic: .error) == .unsupported)

        #expect(performer.recorded.map(\.0) == [.levelChange, .alignment, .generic])
        #expect(performer.recorded.allSatisfy { $0.1 == .now })
    }

    // MARK: - OpenPath (crates/rune/src/open_path.rs)

    @Test("OpenPathValidation checks paths, RFC 8089 file URI, reveal fallback, xdg-open arg, and Windows verbatim paths")
    func openPathValidationAndFormatting() {
        #expect(OpenPathValidation.check("", supported: true) == .failure(.empty))
        #expect(OpenPathValidation.check("/tmp/a\0b", supported: true) == .failure(.invalid))
        #expect(OpenPathValidation.check("/tmp/ok", supported: false) == .failure(.unsupported))
        #expect(OpenPathValidation.check("/tmp/ok", supported: true) == .success("/tmp/ok"))

        // RFC 8089 file:// encoding.
        #expect(OpenPathValidation.fileURI(fromPathBytes: Array("relative".utf8)) == nil)
        #expect(OpenPathValidation.fileURI(fromPathBytes: Array("/tmp/a\0b".utf8)) == nil)
        #expect(OpenPathValidation.fileURI(fromPathBytes: Array("/tmp/hello world#1.txt".utf8)) == "file:///tmp/hello%20world%231.txt")

        // Reveal fallback & xdg-open leading dash guard.
        #expect(OpenPathValidation.revealFallbackTarget(for: "/a/b/file.txt") == "/a/b")
        #expect(OpenPathValidation.revealFallbackTarget(for: "/top") == "/")
        #expect(OpenPathValidation.revealFallbackTarget(for: "/") == "/")
        #expect(OpenPathValidation.revealFallbackTarget(for: "bare.txt") == ".")
        #expect(OpenPathValidation.xdgOpenArg(for: "-flag.txt") == "./-flag.txt")
        #expect(OpenPathValidation.xdgOpenArg(for: "/tmp/file.txt") == "/tmp/file.txt")

        // Windows verbatim drive and UNC normalization.
        let driveIn = Array(#"\\?\C:/Users/Alice/doc.txt"#.utf16)
        let driveOut = OpenPathValidation.windowsShellWideUnits(from: driveIn)
        #expect(driveOut.last == 0)
        #expect(String(utf16CodeUnits: driveOut.dropLast(), count: driveOut.count - 1) == #"C:\Users\Alice\doc.txt"#)

        let uncIn = Array(#"\\?\UNC\server/share/a.txt"#.utf16)
        let uncOut = OpenPathValidation.windowsShellWideUnits(from: uncIn)
        #expect(String(utf16CodeUnits: uncOut.dropLast(), count: uncOut.count - 1) == #"\\server\share\a.txt"#)

        // Headless dispatcher records requests in FIFO order.
        let dispatcher = OpenPathDispatcher(headless: true)
        let reqs = [
            PathRequest(path: "/tmp/a.txt", action: .open),
            PathRequest(path: "/tmp/b.txt", action: .reveal),
        ]
        dispatcher.dispatch(reqs)
        #expect(dispatcher.takeRequests() == reqs)
        #expect(dispatcher.takeRequests().isEmpty)
    }

    // MARK: - Power (crates/rune/src/power.rs)

    @Test("stepMacPower deduplicates normal, reordered, and dark wakes plus screen lock")
    func powerMacStateMachine() {
        var state: MacWakeState = .awake
        #expect(stepMacPower(state: &state, signal: .willSleep) == .willSleep)
        #expect(state == .sleeping)

        // ScreensDidWake arriving BEFORE DidWake -> single user wake.
        #expect(stepMacPower(state: &state, signal: .screensDidWake) == nil)
        #expect(state == .wakingUser)
        #expect(stepMacPower(state: &state, signal: .didWake(displayAsleep: true)) == .didWake(user: true))
        #expect(state == .awake)

        // Dark wake upgrades to user wake when screens later wake.
        #expect(stepMacPower(state: &state, signal: .willSleep) == .willSleep)
        #expect(stepMacPower(state: &state, signal: .didWake(displayAsleep: true)) == .didWake(user: false))
        #expect(state == .darkAwake)
        #expect(stepMacPower(state: &state, signal: .screensDidWake) == .didWake(user: true))
        #expect(state == .awake)
        // Duplicate screensDidWake while awake is ignored.
        #expect(stepMacPower(state: &state, signal: .screensDidWake) == nil)

        // Screen lock/unlock always pass through.
        #expect(stepMacPower(state: &state, signal: .screenLocked) == .screenLocked)
        #expect(stepMacPower(state: &state, signal: .screenUnlocked) == .screenUnlocked)
    }

    @Test("stepWinPower, mapWinSessionChange, and logind helpers deduplicate accurately")
    func powerWinAndLinuxStateMachines() {
        var win: WinWakeState = .awake
        #expect(stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmSuspend, isResumeAutomatic: { true }) == .willSleep)
        // User wake: AUTOMATIC (not automatic) emits user:true, following SUSPEND is deduplicated.
        #expect(stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmResumeAutomatic, isResumeAutomatic: { false }) == .didWake(user: true))
        #expect(stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmResumeSuspend, isResumeAutomatic: { false }) == nil)
        #expect(win == .awake)

        // Dark wake: AUTOMATIC (automatic) emits user:false, later SUSPEND upgrades to user:true.
        _ = stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmSuspend, isResumeAutomatic: { true })
        #expect(stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmResumeAutomatic, isResumeAutomatic: { true }) == .didWake(user: false))
        #expect(stepWinPower(state: &win, wparam: WinPowerConstants.pbtApmResumeSuspend, isResumeAutomatic: { true }) == .didWake(user: true))

        #expect(mapWinSessionChange(wparam: WinPowerConstants.wtsSessionLock) == .screenLocked)
        #expect(mapWinSessionChange(wparam: WinPowerConstants.wtsSessionUnlock) == .screenUnlocked)
        #expect(mapWinSessionChange(wparam: 0x9999) == nil)

        #expect(mapLogindPrepareForSleep(goingToSleep: true) == .willSleep)
        #expect(mapLogindPrepareForSleep(goingToSleep: false) == .didWake(user: true))

        var locked: Bool? = nil
        #expect(stepLogindLockedHint(lastLocked: &locked, locked: true) == .screenLocked)
        #expect(stepLogindLockedHint(lastLocked: &locked, locked: true) == nil)
        #expect(stepLogindLockedHint(lastLocked: &locked, locked: false) == .screenUnlocked)
        #expect(stepLogindLockedHint(lastLocked: &locked, locked: false) == nil)
    }

    @Test("PowerWatch starts lazily and shuts down cleanly")
    func powerWatchLifecycle() {
        let watch = PowerWatch()
        #expect(!watch.isRunning)
        watch.sync(needed: false) { _ in }
        #expect(!watch.isRunning)
        watch.sync(needed: true) { _ in }
        #expect(watch.isRunning)
        watch.sync(needed: false) { _ in }
        #expect(!watch.isRunning)
    }
}
