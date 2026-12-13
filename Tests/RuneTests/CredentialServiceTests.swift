// crates/rune/src/credentials/{account_tests,delete_tests}.rs
import Testing
@testable import Rune

@Suite("Credential service scopes and deletion races")
struct CredentialServiceTests {
    private struct Service: LinuxSecretServiceOps {
        struct Item {
            let account: String
            let bytes: [UInt8]
            let modified: UInt64
            var locked = false
        }
        var items: [String: Item] = [:]
        var responses: [String: LinuxSecretService.DeleteOutcome] = [:]
        var vanished: Set<String> = []
        var searches: [String?] = []
        var prompts: [String] = []
        var unlocked: [String] = []
        var readSecrets: [String] = []
        var refusePrompt = false
        var created = "/new"
        var createdByPrompt: String?
        var pending: String?

        mutating func searchItems(service: String) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
            try searchItems(service: service, account: nil)
        }
        mutating func searchItems(service: String, account: String?) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
            searches.append(account)
            let paths = items.keys.sorted().filter { path in
                guard let account else { return true }
                return items[path]!.account.utf8.elementsEqual(account.utf8)
            }
            return (paths.filter { !items[$0]!.locked }, paths.filter { items[$0]!.locked })
        }
        mutating func unlock(objects: [String]) throws(CredentialError) -> (alreadyUnlocked: [String], prompt: String) {
            unlocked += objects
            for path in objects { items[path]?.locked = false }
            return (objects, "/")
        }
        func promptUnlock(prompt: String) throws(CredentialError) -> [String] { throw .denied }
        func readAlias(_ alias: String) throws(CredentialError) -> String { "/default" }
        func createCollection(label: String, alias: String) throws(CredentialError) -> (created: String, prompt: String) {
            throw .denied
        }
        func promptObjectPath(prompt: String) throws(CredentialError) -> String { createdByPrompt ?? "/" }
        mutating func createItem(collection: String, service: String, account: String, label: String, secret: [UInt8])
            throws(CredentialError) -> (created: String, prompt: String) {
            let path = createdByPrompt ?? created
            if path != "/" { items[path] = Item(account: account, bytes: secret, modified: 12) }
            return (created, createdByPrompt == nil ? "/" : "/created")
        }
        func itemModified(item: String) throws(CredentialError) -> UInt64 { items[item]!.modified }
        func itemAccount(item: String) throws(CredentialError) -> String { items[item]!.account }
        mutating func getSecret(item: String) throws(CredentialError) -> [UInt8] {
            readSecrets.append(item)
            return items[item]!.bytes
        }
        mutating func deleteItem(item: String) throws(CredentialError) -> String {
            items[item] = nil
            return "/"
        }
        mutating func deleteItemOutcome(item: String) throws(CredentialError) -> LinuxSecretService.DeleteOutcome {
            if vanished.contains(item) { items[item] = nil }
            guard let result = responses[item] else { return .deleted(try deleteItem(item: item)) }
            if case .deleted = result { pending = item }
            return result
        }
        mutating func promptUnit(prompt: String) throws(CredentialError) {
            prompts.append(prompt)
            if refusePrompt { throw .denied }
            if let pending { items[pending] = nil }
        }
    }

    private let service = "dev.rune.test"
    private let stale = CredentialError.failed("Item.Delete failed")

    @Test func distinguishesMissingObjectsFromUnknownMethodsAndOtherFailures() throws {
        for name in ["org.freedesktop.Secret.Error.NoSuchObject", "org.freedesktop.DBus.Error.UnknownObject"] {
            #expect(try LinuxSecretService.deletionError(name, failure: stale) == .missing)
        }
        #expect(try LinuxSecretService.deletionError("org.freedesktop.DBus.Error.UnknownMethod", failure: stale)
            == .maybeMissing(stale))
        for name in ["org.freedesktop.DBus.Error.AccessDenied", "UnknownObject", ""] {
            #expect(throws: stale) { try LinuxSecretService.deletionError(name, failure: stale) }
        }
        #expect(try !Win32Credentials.deleteResult(fromError: 1168))
        #expect(throws: CredentialError.denied) { try Win32Credentials.deleteResult(fromError: 5) }
        #expect(throws: CredentialError.failed("CredDeleteW failed (87)")) {
            try Win32Credentials.deleteResult(fromError: 87)
        }
    }

    @Test func raceAfterSearchRechecksExactAccountIncludingLockedItems() throws {
        for vanished in [false, true] {
            for locked in [false, true] {
                var ops = Service()
                ops.items["/item"] = .init(account: "A", bytes: [0, 1], modified: 0, locked: locked)
                ops.items["/sibling"] = .init(account: "a", bytes: [2], modified: 1, locked: true)
                ops.responses["/item"] = .maybeMissing(stale)
                if vanished { ops.vanished.insert("/item") }
                if vanished {
                    let result = try LinuxSecretService.deleteAccountWith(ops: &ops, service: service, account: "A")
                    #expect(!result)
                } else {
                    #expect(throws: stale) {
                        try LinuxSecretService.deleteAccountWith(ops: &ops, service: service, account: "A")
                    }
                }
                #expect(ops.searches == ["A", "A"])
                #expect(ops.unlocked == (locked ? ["/item"] : []))
                #expect(ops.items["/sibling"]?.locked == true)
                #expect(ops.readSecrets.isEmpty)
            }
        }
    }

    @Test func absentMixedAndPromptedDeletesCountOnlyConfirmedRemovals() throws {
        var ops = Service()
        #expect(try !LinuxSecretService.deleteAllWith(ops: &ops, service: service))
        ops.items["/a"] = .init(account: "a", bytes: [], modified: 1)
        ops.items["/b"] = .init(account: "b", bytes: [], modified: 2)
        ops.vanished = ["/a"]
        ops.responses = ["/a": .missing, "/b": .deleted("/confirm")]
        ops.refusePrompt = true
        #expect(throws: CredentialError.denied) {
            try LinuxSecretService.deleteAllWith(ops: &ops, service: service)
        }
        #expect(ops.items.keys.sorted() == ["/b"])
        ops.refusePrompt = false
        #expect(try LinuxSecretService.deleteAllWith(ops: &ops, service: service))
        #expect(try !LinuxSecretService.deleteAllWith(ops: &ops, service: service))
        #expect(ops.prompts == ["/confirm", "/confirm"])
        #expect(ops.readSecrets.isEmpty)
    }

    @Test func writeRemovesOnlyUnlockedDuplicatesAfterConfirmedCreation() throws {
        for accountOnly in [false, true] {
            var ops = Service()
            ops.items["/old"] = .init(account: "a", bytes: [], modified: 1)
            ops.items["/locked"] = .init(account: "a", bytes: [0], modified: 2, locked: true)
            ops.items["/other"] = .init(account: "b", bytes: [], modified: 3)
            ops.created = "/"
            ops.createdByPrompt = "/made"
            if accountOnly {
                try LinuxSecretService.writeAccountWith(ops: &ops, service: service, account: "a", secret: [0, 255])
            } else {
                try LinuxSecretService.writeWith(ops: &ops, service: service, account: "a", secret: [0, 255])
            }
            #expect(ops.items["/old"] == nil)
            #expect(ops.items["/locked"]?.locked == true)
            #expect((ops.items["/other"] != nil) == accountOnly)
            #expect(ops.items["/made"]?.bytes == [0, 255])
            #expect(ops.unlocked == ["/default"])
            #expect(ops.readSecrets.isEmpty)
        }
        var missingPath = Service()
        missingPath.created = "/"
        missingPath.items["/old"] = .init(account: "a", bytes: [], modified: 1)
        try LinuxSecretService.writeWith(ops: &missingPath, service: service, account: "a", secret: [])
        #expect(missingPath.searches.isEmpty)
        #expect(missingPath.items["/old"] != nil)
    }

    @Test func readResolvesTiesBeforeFetchingOnlyTheWinningSecret() throws {
        var ops = Service()
        ops.items["/x"] = .init(account: "a", bytes: [1], modified: 1)
        ops.items["/y"] = .init(account: "a", bytes: [2], modified: 1, locked: true)
        ops.items["/z"] = .init(account: "b", bytes: [3], modified: 2, locked: true)
        let item = try LinuxSecretService.readAccountWith(ops: &ops, service: service, account: "a")
        #expect(item?.secret == [2])
        #expect(ops.readSecrets == ["/y"])
        #expect(ops.unlocked == ["/y"])
        let newest = try LinuxSecretService.readWith(ops: &ops, service: service)
        #expect(newest?.account == "b")
        #expect(ops.readSecrets == ["/y", "/z"])
    }

    @Test func windowsNamesBoundUTF16AfterEncodingAndPreserveLegacyTargets() throws {
        let bare = try Win32Credentials.target(service: service, account: nil)
        #expect(bare == Array(service.utf16) + [0])
        let exact = try Win32Credentials.target(service: service, account: "A")
        #expect(exact.last == 0)
        #expect(exact != bare)
        #expect(try exact != Win32Credentials.target(service: service, account: "a"))
        #expect(try exact != Win32Credentials.target(service: service.uppercased(), account: "A"))
        let atLimit = String(repeating: "🧭", count: 256)
        #expect(try Win32Credentials.target(service: service, account: atLimit).last == 0)
        #expect(throws: CredentialError.invalid) {
            try Win32Credentials.target(service: service, account: atLimit + "a")
        }
        let long = String(repeating: "a", count: Win32Credentials.maxGenericTargetNameLength - 1)
        #expect(try Win32Credentials.target(service: long, account: nil).count == long.utf16.count + 1)
        #expect(throws: CredentialError.invalid) { try Win32Credentials.target(service: long, account: "a") }
        #expect(throws: CredentialError.invalid) { try Win32Credentials.target(service: long + "b", account: nil) }
        #expect(throws: CredentialError.invalid) { try Win32Credentials.encodeWide("", maxUnitsWithNul: 0) }
        try Win32Credentials.validateWrite(service: service, account: atLimit, secretCount: 2_560)
        #expect(throws: CredentialError.invalid) {
            try Win32Credentials.validateWrite(service: service, account: atLimit, secretCount: 2_561)
        }
    }

    @Test func credentialCopiesKeepIndependentByteOwnershipAndRedactMirrors() throws {
        var bytes: [UInt8] = [0, 0xff, 7, 8]
        let credential = Credential(account: "é", secret: bytes)
        let saved = credential
        bytes[1] = 0
        var exposed = saved.secret
        exposed[2] = 42
        #expect(credential.secret == [0, 0xff, 7, 8])
        #expect(credential.secretString == nil)
        #expect(credential == Credential(account: "é", secretData: saved.secretData))
        #expect(credential != Credential(account: "e\u{301}", secretData: saved.secretData))
        #expect(credential != Credential(account: "é", secret: exposed))
        let mirror = Mirror(reflecting: credential).children.first { $0.label == "secret" }
        #expect(mirror?.value as? String == "<redacted>")
    }

    @Test func singleServiceDeleteWinsOnceAndRetainedReadsSurviveReplacements() async throws {
        let store = Credentials.memory()
        try store.write(service: service, account: "a", secret: [5])
        let before = try #require(try store.read(service: service))
        let removals = try await withThrowingTaskGroup(of: Bool.self) { group in
            let name = service
            for _ in 0..<32 {
                group.addTask { try store.delete(service: name) }
            }
            var count = 0
            for try await deleted in group where deleted { count += 1 }
            return count
        }
        #expect(removals == 1)
        try store.write(service: service, account: "a", secret: [9])
        #expect(before.secret == [5])
        #expect(try store.read(service: service)?.secret == [9])
    }
}
