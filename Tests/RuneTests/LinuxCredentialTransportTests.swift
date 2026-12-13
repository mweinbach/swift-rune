#if os(Linux) && canImport(CRuneLinux)
import Foundation
import Testing
@testable import Rune

@Suite("Linux private Secret Service")
struct LinuxCredentialTransportTests {
    /// Only run with the isolated, activation-free bus provisioned by
    /// Tests/Support/LinuxCredentials/test.py. Use a fresh service per run.
    @Test func privateCredentialTransport() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let bus = environment["RUNE_TEST_SECRET_BUS"], !bus.isEmpty,
              bus == environment["DBUS_SESSION_BUS_ADDRESS"] else { return }
        let service = "dev.rune.test.\(UUID().uuidString)"
        let store = Credentials.systemDirect()
        let binary: [UInt8] = [0, 0xff, 0xfe, 37, 0]
        #expect(try !store.delete(service: service))
        try store.writeAccount(service: service, account: "Á", secret: binary)
        try store.writeAccount(service: service, account: "A\u{301}", secret: [UInt8]())
        #expect(try store.readAccount(service: service, account: "Á")?.secret == binary)
        #expect(try store.readAccount(service: service, account: "A\u{301}")?.secret == [])
        #expect(try store.read(service: service)?.secret == [])
        #expect(throws: CredentialError.denied) {
            try store.deleteAccount(service: service, account: "Á")
        }
        #expect(try store.readAccount(service: service, account: "Á")?.secret == binary)
        #expect(try store.deleteAccount(service: service, account: "Á"))
        #expect(try !store.deleteAccount(service: service, account: "Á"))
        #expect(try store.readAccount(service: service, account: "A\u{301}")?.secret == [])
        try store.write(service: service, account: "new", secret: [1])
        #expect(try store.readAccount(service: service, account: "A\u{301}") == nil)
        #expect(try store.read(service: service)?.secret == [1])
        #expect(try store.delete(service: service))
        #expect(try !store.delete(service: service))
        for cause in ["gone", "unknown", "still-there"] {
            try store.writeAccount(service: service, account: cause, secret: [2])
            if cause == "still-there" {
                #expect(throws: CredentialError.unsupported) {
                    try store.deleteAccount(service: service, account: cause)
                }
                #expect(try store.deleteAccount(service: service, account: cause))
            } else {
                #expect(try !store.deleteAccount(service: service, account: cause))
            }
        }
    }
}
#endif
