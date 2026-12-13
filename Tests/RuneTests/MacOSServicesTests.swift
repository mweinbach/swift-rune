import Foundation
import Testing
@testable import Rune

@Suite("Services pasteboard delivery")
struct MacOSServicesTests {
    @Test func finderFilesAvoidDuplicateURLsAndKeepOtherLinks() {
        let input = MacOSServiceInput.build(
            text: "body", userData: "translate",
            items: [
                ("file:///tmp/first%20note.txt", "file:///tmp/first%20note.txt"),
                ("file:///tmp/second", "https://example.net/second"),
                (nil, "https://example.net/third"),
            ],
            fallback: ("file:///tmp/ignored", "https://example.net/ignored"),
            fetchImage: { png in png ? Data([1, 2]) : nil }
        )
        #expect(input.text == "body")
        #expect(input.userData == "translate")
        #expect(input.urls == ["https://example.net/second", "https://example.net/third"])
        #expect(input.files.map(\.path) == ["/tmp/first note.txt", "/tmp/second"])
        #expect(input.image == [1, 2])
    }

    @Test func boundsApplyBeforeFallbackAndOversizedValuesAreOmitted() {
        let url = String(repeating: "a", count: MacOSServiceInput.maxURL + 1)
        let input = MacOSServiceInput.build(
            text: nil, userData: String(repeating: "β", count: MacOSServiceInput.maxUserData),
            items: Array(repeating: (nil, url), count: MacOSServiceInput.maxItems) + [(nil, "too-late")],
            fallback: ("file:///tmp/item", "file:///tmp/item"),
            fetchImage: { png in png ? Data() : Data([8]) }
        )
        #expect(input.userData == nil && input.text == nil)
        #expect(input.urls.isEmpty)
        #expect(input.files.map(\.path) == ["/tmp/item"])
        #expect(input.image == [8])
        #expect(MacOSServiceInput.bounded("é", 1) == nil)
        #expect(MacOSServiceInput.bounded("é", 2) == "é")
    }
}

#if os(macOS)
import AppKit
import ObjectiveC

extension MacOSServicesTests {
    @Test @MainActor func dynamicSelectorCopiesThePasteboardAndClearsTheError() throws {
        let message = "runeSwiftTestService"
        #expect(!MacOSServiceProvider.register("bad:name"))
        #expect(MacOSServiceProvider.register(message))
        #expect(MacOSServiceProvider.register(message))
        let selector = try #require(MacOSServiceProvider.selector(for: message))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        var delivered: [ServiceRequest] = []
        let target = MacOSServiceProvider { delivered.append($0) }
        target.active = true
        let method = try #require(class_getInstanceMethod(MacOSServiceProvider.self, selector))
        typealias Invoke = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, UnsafeMutableRawPointer?) -> Void
        let invoke = unsafeBitCast(method_getImplementation(method), to: Invoke.self)
        var error = UnsafeMutableRawPointer(bitPattern: 1)
        invoke(target, selector, board, "action" as NSString, &error)
        board.clearContents()
        #expect(error == nil)
        #expect(delivered == [ServiceRequest(message: message, input: ServiceInput(text: "before", userData: "action"))])
        invoke(target, selector, NSNumber(value: 1), NSDate(), nil)
        #expect(delivered.last?.input == ServiceInput())
        target.active = false
        invoke(target, selector, nil, nil, nil)
        #expect(delivered.count == 2)
    }
}
#endif
