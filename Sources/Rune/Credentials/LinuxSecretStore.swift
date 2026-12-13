// crates/rune/src/credentials/secret_service.rs
#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Glibc

/// One Secret Service session per public operation. GIO owns the response
/// views until the next RPC. Only the final credential payload escapes.
final class LinuxSecretStore: LinuxSecretServiceOps {
    private let handle: OpaquePointer

    private init() throws(CredentialError) {
        guard let session = rune_secret_session_new() else { throw .unsupported }
        handle = session
        _ = try checked(rune_secret_open(session), "OpenSession")
    }

    deinit { rune_secret_close(handle) }

    static func write(service: String, account: String, secret: [UInt8], exact: Bool) throws(CredentialError) {
        var session = try LinuxSecretStore()
        if exact {
            try LinuxSecretService.writeAccountWith(ops: &session, service: service, account: account, secret: secret)
        } else {
            try LinuxSecretService.writeWith(ops: &session, service: service, account: account, secret: secret)
        }
    }

    static func read(service: String, account: String?) throws(CredentialError) -> Credential? {
        var session = try LinuxSecretStore()
        if let account {
            return try LinuxSecretService.readAccountWith(ops: &session, service: service, account: account)
        }
        return try LinuxSecretService.readWith(ops: &session, service: service)
    }

    static func delete(service: String, account: String?) throws(CredentialError) -> Bool {
        var session = try LinuxSecretStore()
        if let account {
            return try LinuxSecretService.deleteAccountWith(ops: &session, service: service, account: account)
        }
        return try LinuxSecretService.deleteAllWith(ops: &session, service: service)
    }

    private func checked(_ raw: UnsafePointer<RuneSecretReply>, _ operation: String)
        throws(CredentialError) -> RuneSecretReply {
        let reply = raw.pointee
        guard reply.failed != 0 else { return reply }
        if reply.denied != 0 { throw .denied }
        let name = reply.remote_error.map { String(cString: $0) } ?? ""
        switch name {
        case "org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner",
             "org.freedesktop.DBus.Error.UnknownInterface", "org.freedesktop.DBus.Error.UnknownMethod",
             "org.freedesktop.DBus.Error.UnknownObject":
            throw .unsupported
        case "org.freedesktop.Secret.Error.IsLocked", "org.freedesktop.DBus.Error.AccessDenied":
            throw .denied
        default:
            if name.hasPrefix("org.freedesktop.DBus.Error.Spawn.") || (operation == "OpenSession" && name.isEmpty) {
                throw .unsupported
            }
            throw .failed("Secret Service \(operation)")
        }
    }

    private func paths(_ raw: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> [String] {
        guard let raw else { return [] }
        var result = [String]()
        while let path = raw[result.count] { result.append(String(cString: path)) }
        return result
    }

    func searchItems(service: String) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
        try searchItems(service: service, account: nil)
    }

    func searchItems(service: String, account: String?) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
        let reply = try checked(rune_secret_search(handle, service, account), "SearchItems")
        return (paths(reply.paths), paths(reply.locked))
    }

    func unlock(objects: [String]) throws(CredentialError) -> (alreadyUnlocked: [String], prompt: String) {
        let storage = objects.map { strdup($0) }
        defer { for path in storage { free(path) } }
        guard storage.allSatisfy({ $0 != nil }) else { throw .failed("Secret Service Unlock") }
        let pointers: [UnsafePointer<CChar>?] = storage.map { UnsafePointer($0) } + [nil]
        let reply = try checked(rune_secret_unlock(handle, pointers), "Unlock")
        return (paths(reply.paths), String(cString: reply.prompt))
    }

    func promptUnlock(prompt: String) throws(CredentialError) -> [String] {
        let reply = try checked(rune_secret_prompt(handle, prompt, RUNE_SECRET_PROMPT_UNLOCK), "Unlock prompt")
        return paths(reply.paths)
    }

    func readAlias(_ alias: String) throws(CredentialError) -> String {
        let reply = try checked(rune_secret_alias(handle, alias), "ReadAlias")
        return String(cString: reply.path)
    }

    func createCollection(label: String, alias: String) throws(CredentialError) -> (created: String, prompt: String) {
        let reply = try checked(rune_secret_collection(handle, label, alias), "CreateCollection")
        return (String(cString: reply.path), String(cString: reply.prompt))
    }

    func promptObjectPath(prompt: String) throws(CredentialError) -> String {
        let reply = try checked(rune_secret_prompt(handle, prompt, RUNE_SECRET_PROMPT_PATH), "Create prompt")
        return String(cString: reply.path)
    }

    func createItem(collection: String, service: String, account: String, label: String, secret: [UInt8])
        throws(CredentialError) -> (created: String, prompt: String) {
        let reply = try checked(rune_secret_create(handle, collection, service, account, label, secret, secret.count),
                                "CreateItem")
        return (String(cString: reply.path), String(cString: reply.prompt))
    }

    func itemModified(item: String) throws(CredentialError) -> UInt64 {
        try checked(rune_secret_modified(handle, item), "Modified").modified
    }

    func itemAccount(item: String) throws(CredentialError) -> String {
        let reply = try checked(rune_secret_account(handle, item), "Attributes")
        return String(cString: reply.path)
    }

    func getSecret(item: String) throws(CredentialError) -> [UInt8] {
        let reply = try checked(rune_secret_get(handle, item), "GetSecret")
        return Array(UnsafeBufferPointer(start: reply.bytes, count: reply.length))
    }

    func deleteItem(item: String) throws(CredentialError) -> String {
        let reply = try checked(rune_secret_delete(handle, item), "Delete")
        return String(cString: reply.prompt)
    }

    func deleteItemOutcome(item: String) throws(CredentialError) -> LinuxSecretService.DeleteOutcome {
        let raw = rune_secret_delete(handle, item)!
        do {
            let reply = try checked(raw, "Delete")
            return .deleted(String(cString: reply.prompt))
        } catch {
            let name = raw.pointee.remote_error.map { String(cString: $0) } ?? ""
            return try LinuxSecretService.deletionError(name, failure: error)
        }
    }

    func promptUnit(prompt: String) throws(CredentialError) {
        _ = try checked(rune_secret_prompt(handle, prompt, RUNE_SECRET_PROMPT_DELETE), "Delete prompt")
    }
}
#endif
