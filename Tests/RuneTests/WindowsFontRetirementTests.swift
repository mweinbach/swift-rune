#if os(Windows) && canImport(CRuneDesktopText)
import CRuneDesktopText
import Foundation
import Testing
@testable import Rune

@Suite("DirectWrite font retirement", .serialized)
struct WindowsFontRetirementTests {
    @Test func retiringTheLoaderRetainsBothOldAndNewUsesOfARegisteredFont() throws {
        let source = try #require(DefaultFonts.fontURL(named: "Inter-Regular"))
        let system = TextSystem()
        let sample = "Inter QjW"
        func register() throws {
            let data = try Data(contentsOf: source)
            try #require(data.withUnsafeBytes { raw in
                rune_desktop_register_font_bytes(raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count))
            } != 0)
        }
        try register()
        let line = try #require(rune_windows_line_create(sample, Int32(sample.utf8.count),
            "Inter", 29, 400, 0, 0, 1, 1))
        defer { rune_desktop_line_destroy(line) }
        let before = rune_desktop_line_metrics(line)
        let count = rune_windows_loader_file_count()
        #expect(count > 0)
        try register()
        #expect(rune_windows_loader_file_count() == count)
        system.rest()
        #expect(rune_windows_loader_file_count() == count)
        system.releaseHidden()
        #expect(rune_windows_loader_file_count() == 0)
        let width = before.ink_width, height = before.ink_height
        try #require(width > 0 && height > 0)
        var coverage = [UInt8](repeating: 0, count: Int(width * height))
        let ok = coverage.withUnsafeMutableBufferPointer {
            rune_desktop_line_mask(line, before.ink_x, before.ink_y, width, height, $0.baseAddress)
        }
        #expect(ok != 0 && coverage.contains { $0 > 0 })
        let rebuilt = try #require(rune_windows_line_create(sample, Int32(sample.utf8.count),
            "Inter", 29, 400, 0, 0, 1, 1))
        defer { rune_desktop_line_destroy(rebuilt) }
        #expect(rune_windows_loader_file_count() == count)
        #expect(rune_desktop_line_metrics(rebuilt).advance == before.advance)
        for idle in [false, true] {
            for i in 0...65 {
                let temp = try #require(rune_windows_line_create("A", 1, "Inter", Float(12 + i), 400, 0, 0, 1, 1))
                rune_desktop_line_destroy(temp)
            }
            #expect(rune_windows_loader_file_count() > 0)
            if idle { system.rest() } else { system.trimUnused() }
            #expect(rune_windows_loader_file_count() == 0)
        }
    }
}
#endif
