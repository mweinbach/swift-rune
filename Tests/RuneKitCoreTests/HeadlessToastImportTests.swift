import RuneHeadless
import Testing

@MainActor
struct HeadlessToastImportTests {
    @Test func buildsRecognizedNotificationsAndStoresAppOwnedPayloads() throws {
        final class Draft {
            var name: String
            init(_ name: String) { self.name = name }
        }
        var stack = ToastStack<Draft>()
        #expect(stack.step(.shown(key: "draft", options: Draft("Saved"), secs: 4, now: 10)) == [.wakeAt(14)])
        stack.entriesMut { $0[0].options.name = "Replaced" }
        let entry: ToastEntry<Draft> = try #require(stack.front)
        let placement: ToastPlacement = try #require(stack.place(id: entry.id) { _ in 60 })
        #expect(placement.visible && placement.content)
        #expect(entry.options.name == "Replaced")
        let toast = Toast<Int>.alert(entry.key).label(entry.options.name).liveRegion(.off)
            .onEscape { count, _ in count += 1 }.build()
        let region = ToastRegion<Int>().pin(left: 20, top: 30).toast(toast).build()
        #expect(region.keyId == "toast-region" && toast.keyId == "draft")
    }
}
