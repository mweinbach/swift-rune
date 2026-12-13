// crates/rune/src/credentials/windows.rs
extension Win32Credentials {
    /// The original single-service API and exact accounts use separate
    /// Credential Manager targets. Check limits on the encoded key, too.
    static func target(service: String, account: String?) throws(CredentialError) -> [UInt16] {
        let name: String
        if let account {
            guard account.utf16.prefix(maxUsernameLength).count < maxUsernameLength,
                  service.utf16.prefix(maxGenericTargetNameLength).count < maxGenericTargetNameLength else {
                throw .invalid
            }
            name = accountTargetName(service: service, account: account)
        } else {
            name = service
        }
        return try encodeWide(name, maxUnitsWithNul: maxGenericTargetNameLength)
    }
}

#if os(Windows) && canImport(CRuneWin32)
import CRuneWin32

extension Win32Credentials {
    static func write(service: String, account: String, secret: [UInt8], exact: Bool) throws(CredentialError) {
        guard secret.count <= maxCredentialBlobSize else { throw .invalid }
        let key = try target(service: service, account: exact ? account : nil)
        let user = try encodeWide(account, maxUnitsWithNul: maxUsernameLength)
        let result = rune_win_credential_write(key, user, secret, UInt32(secret.count))
        if result != 0 { throw errorFromCode(call: "CredWriteW", code: result) }
    }

    static func read(service: String, account: String?) throws(CredentialError) -> Credential? {
        let key = try target(service: service, account: account)
        var value = RuneWinCredential()
        let result = rune_win_credential_read(key, &value)
        if result == errorNotFound { return nil }
        guard result == 0 else { throw errorFromCode(call: "CredReadW", code: result) }
        defer { rune_win_credential_release(&value) }
        let name = value.account.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
        let bytes = UnsafeBufferPointer(start: value.bytes, count: Int(value.length))
        return Credential(account: name, copyingSecret: bytes)
    }

    static func delete(service: String, account: String?) throws(CredentialError) -> Bool {
        let key = try target(service: service, account: account)
        let result = rune_win_credential_delete(key)
        if result == 0 { return true }
        return try deleteResult(fromError: result)
    }
}
#endif
