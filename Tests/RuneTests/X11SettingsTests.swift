// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite("X11 setting queries")
struct X11SettingsTests {
    @Test func lastValidXftResourceWins() {
        for invalid in ["", "Xft.antialias: 1", "Xft.dpi2: 144", "Xft.dpi: 0", "Xft.dpi: -96",
                        "Xft.dpi: NaN", "Xft.dpi: inf", "Xft.dpi: bogus"] {
            #expect(X11Settings.resourceDPI(invalid) == nil)
        }
        #expect(X11Settings.resourceDPI("  Xft.dpi: 120.25") == 120.25)
        #expect(X11Settings.resourceDPI("Xft.dpi: 96\nXft.dpi:\t144\nXft.dpi: broken") == 144)
        // Preserve the additional spacing accepted by the Swift reader.
        #expect(X11Settings.resourceDPI("Xft.dpi : 123") == 123)
    }

    private func settings(little: Bool, dpi: Int32) -> [UInt8] {
        var bytes: [UInt8] = [little ? 0x6c : 0x42, 0, 0, 0]
        func number(_ value: UInt32, width: Int = 4) {
            for i in 0..<width {
                bytes.append(UInt8(truncatingIfNeeded: value >> (8 * (little ? i : width - 1 - i))))
            }
        }
        func header(_ kind: UInt8, key: String) {
            bytes += [kind, 0]
            number(UInt32(key.utf8.count), width: 2)
            bytes += key.utf8
            while !bytes.count.isMultiple(of: 4) { bytes.append(0) }
            number(7)
        }
        number(13)
        number(3)
        header(1, key: "Xft/RGBA")
        number(3)
        bytes += [114, 103, 98, 0]
        header(2, key: "Test/Color")
        number(0)
        number(0)
        header(0, key: "Xft/DPI")
        number(UInt32(bitPattern: dpi))
        return bytes
    }

    @Test(arguments: [true, false])
    func handlesBothByteOrdersAndRejectsTruncatedProperties(little: Bool) {
        let bytes = settings(little: little, dpi: 120 * 1024)
        #expect(X11Settings.string("Xft/RGBA", in: bytes) == "rgb")
        #expect(X11Settings.dpi(bytes) == 120)
        #expect(X11Settings.dpi(settings(little: little, dpi: 144 * 1024 + 256)) == 144.25)
        for unset: Int32 in [-1, .min, 0] {
            #expect(X11Settings.dpi(settings(little: little, dpi: unset)) == nil)
        }
        for end in bytes.indices {
            #expect(X11Settings.dpi(Array(bytes.prefix(end))) == nil)
        }
        for i in [0, 12, 14, 15, 28, 29, 30, 31, bytes.count - 10] {
            var malformed = bytes
            malformed[i] = 255
            #expect(X11Settings.dpi(malformed) == nil)
        }
    }

    @Test func missingAnswersKeepAConnectionAndFailuresRetryAtMostOnce() {
        let cache = X11QueryCache<Int>()
        var calls = 0
        func connect() -> Int? { calls += 1; return calls }
        let empty: Int? = cache.query(connect: connect) { _ in .noAnswer }
        #expect(empty == nil && calls == 1)
        let same = cache.query(connect: connect) { .answer($0) }
        #expect(same == 1 && calls == 1)
        let failed: Int? = cache.query(connect: connect) { _ in .disconnected }
        #expect(failed == nil && calls == 2)
        let failedFresh: Int? = cache.query(connect: connect) { _ in .disconnected }
        #expect(failedFresh == nil && calls == 3)
        let absent: Int? = cache.query(connect: { nil }) { _ in .answer(-1) }
        #expect(absent == nil)
        let recovered = cache.query(connect: connect) { .answer($0) }
        #expect(recovered == 4)
    }
}
