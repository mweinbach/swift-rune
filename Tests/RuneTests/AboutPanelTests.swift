import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("Standard About panel")
struct AboutPanelTests {
    @Test func preservesDefaultsAndExplicitEmptyBuilds() {
        let base = AboutPanel()
        #expect(base.options.isEmpty)
        let versioned = base.name("Rune").version("1.8")
        #expect(versioned.options["Version"] == nil)
        #expect(versioned.build("").options["Version"] == .string(""))
        #expect(versioned.options == ["ApplicationName": .string("Rune"), "ApplicationVersion": .string("1.8")])
    }

    @Test func optionKeysAndKindsMatchAppKitAndRepeatedBuildersReplace() {
        let panel = AboutPanel().name("old").version("old").build("old")
            .copyright("old").credits("old").icon([0, 1, 2])
            .name("Editor").version("1").build("927").copyright("© Rune").credits("One\nTwo")
            .icon(Data([4, 5]))
        #expect(panel.options == [
            "ApplicationName": .string("Editor"), "ApplicationVersion": .string("1"),
            "Version": .string("927"), "Copyright": .string("© Rune"),
            "Credits": .attributedString("One\nTwo"), "ApplicationIcon": .image(Data([4, 5])),
        ])
    }

    #if os(macOS)
    @MainActor @Test func nativeDictionaryPreservesTypedOptionsAndRejectsInvalidIcons() throws {
        #expect(try AboutPanel().nativeOptions().isEmpty)
        for bytes in [Data(), Data([1, 2, 3])] {
            #expect(throws: AboutPanel.Failure.unreadableIcon) { _ = try AboutPanel().icon(bytes).nativeOptions() }
        }
        let png = try #require(ClipboardImage.fromRGBA(width: 1, height: 1, rgba: Data([0, 128, 255, 255])))
        let options = try AboutPanel().name("Rune").version("1.0").build("").credits("A\nB")
            .copyright("© Rune").icon(png.pngData).nativeOptions()
        #expect(options.count == 6)
        #expect(options[.applicationName] as? String == "Rune")
        #expect(options[.applicationVersion] as? String == "1.0")
        #expect(options[.version] as? String == "")
        #expect(options[.init(rawValue: "Copyright")] as? String == "© Rune")
        #expect(options[.applicationIcon] is NSImage)
        let credits = try #require(options[.credits] as? NSAttributedString)
        #expect(credits.string == "A\nB")
        #expect(credits.attribute(.font, at: 0, effectiveRange: nil) is NSFont)
        #expect(credits.attribute(.foregroundColor, at: 0, effectiveRange: nil) is NSColor)
    }

    @Test func rejectsCallingFromBackgroundThread() async {
        let failure = await Task.detached { () -> AboutPanel.Failure? in
            guard !Thread.isMainThread else { return nil }
            do { try AboutPanel().show(); return nil } catch { return error as? AboutPanel.Failure }
        }.value
        #expect(failure == .notMainThread)
    }
    #else
    @Test func unsupportedPlatformReturnsAnExplicitFailure() {
        #expect(throws: AboutPanel.Failure.unsupported) { try AboutPanel().show() }
    }
    #endif
}
