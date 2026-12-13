import Testing
@testable import Rune

@Suite("Owned UTF-8 secret storage")
struct SecretStringParityTests {
    @Test("Debug and reflection never expose a value")
    func redacted() {
        for value in ["", "a", "long sensitive value with 🔑"] {
            let secret = SecretString(value)
            #expect(String(describing: secret) == "Secret(***)")
            #expect(String(reflecting: secret) == "Secret(***)")
            #expect(Mirror(reflecting: secret).children.isEmpty)
        }
    }

    @Test("Replacement, reservation, scalar boundaries and equality")
    func editing() {
        let secret = SecretString.empty()
        #expect(secret.isEmpty && secret.capacity == 0)
        var source = "héllo"
        secret.replaceFrom(&source)
        #expect(source.isEmpty)
        #expect(secret.ctEqStr("héllo") && !secret.ctEqStr("hello"))
        #expect(secret.charCount == 5 && secret.len == 6)
        secret.replaceRange(1..<3, with: "💡")
        #expect(secret.ctEq(SecretString("h💡llo")))
        secret.push("é")
        secret.pushStr("?!")
        #expect(secret.exposeSecret { $0 } == "h💡lloé?!")
        secret.truncate(5)
        #expect(secret.ctEqStr("h💡"))
        let previous = secret.capacity
        secret.reserve(256)
        #expect(secret.capacity > previous && secret.capacity >= secret.len + 256)
        #expect(secret.ctEqStr("h💡"))
        let cap = secret.capacity
        secret.replaceStr("short")
        #expect(secret.capacity == cap && secret.ctEqStr("short"))
        secret.clear()
        #expect(secret.capacity == cap && secret.isEmpty)
        secret.clearAndShrink()
        #expect(secret.capacity == 0)
    }

    @Test("Taking the value transfers the allocation and clears all aliases")
    func take() {
        let owner = SecretString("submit-me")
        let alias = owner
        let address = owner.withUTF8 { UInt(bitPattern: $0.baseAddress) }
        let taken = owner.take()
        #expect(alias.isEmpty && alias.capacity == 0)
        #expect(taken.withUTF8 { UInt(bitPattern: $0.baseAddress) } == address)
        #expect(taken.ctEqStr("submit-me"))
        owner.pushStr("new")
        #expect(!owner.ctEq(taken))
    }
}
