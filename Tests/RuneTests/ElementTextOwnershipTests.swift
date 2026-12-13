import Testing
@testable import Rune

@Suite("Shared typography on mounted elements", .serialized)
struct ElementTextOwnershipTests {
    @Test func elementsStayCompactAndCopyOnWrite() throws {
        #expect(MemoryLayout<El<Void>>.stride <= 512)
        let first: El<Void> = textStatic("A label which is intentionally longer than the inline capacity")
            .font(TextStyle(size: 14, weight: 600)).wrap()
        var second: El<Void> = text("other").font(TextStyle(size: 14, weight: 600)).wrap()
        #expect(first.textContent?.isStatic == true)
        #expect(first.textStyleRef.sharesStorage(with: second.textStyleRef))
        second.textStyle.weight = 400
        second.textStyle.spanStyles = [SpanStyle(0..<2)]
        #expect(first.textStyle.weight == 600 && first.textStyle.spanStyles.isEmpty)
        #expect(second.textStyle.weight == 400 && second.textStyle.spanStyles.count == 1)
        #expect(!first.textStyleRef.sharesStorage(with: second.textStyleRef))
        let handle = SharedText("e\u{301}\0text")
        let shared: El<Void> = text(handle)
        #expect(shared.textContent?.asShared === handle)
        var secret = shared.secure()
        #expect(secret.textContent?.isSecureStorage == true)
        #expect(secret.textContent?.asShared == nil)
        let bytes = try #require(secret.textContent?.withUTF8 { Array($0) })
        #expect(bytes == Array(handle.value.utf8))
        secret.plainText = "updated"
        #expect(secret.textContent?.isSecureStorage == true)
        #expect(secret.plainText == "updated" && shared.plainText == handle.value)
        secret.plainText = nil
        #expect(secret.textContent == nil)
    }

    @Test func replacingContentClearsByteRangesAndLeavesOtherCopiesIntact() {
        let original: El<Void> = richShared("hello world", [RichSpan(0..<5).bold()])
            .key("label").noWrapRange(0..<5).uncopied(6..<11)
            .replaceRange(0..<5, "a").a11yReplace(6..<11, "b")
            .inline(at: 5, slot: InlineBox(width: 7, height: 12), child: el())
        let next = SharedText("other")
        let copy = original.setContent(next)
        #expect(copy.textContent?.asShared === next)
        #expect(copy.children.isEmpty && copy.textStyle.noWrapRanges.isEmpty)
        #expect(copy.richSpans == nil && copy.sharedSpans.asSlice.isEmpty)
        #expect(copy.uncopiedRanges.isEmpty && copy.a11yReplacements.isEmpty)
        #expect(copy.replacementsOverride == nil)
        #expect(original.plainText == "hello world" && original.children.count == 1)
        #expect(original.sharedSpans.isShared && !original.a11yReplacements.isEmpty)
        let empty: El<Void> = el().setContent("not a label")
        #expect(empty.plainText == nil)
        let secret = original.secure().setContent(next)
        #expect(secret.textContent?.isSecureStorage == true)
        #expect(secret.textContent?.asShared == nil && secret.a11yReplacements.isEmpty)
    }

    @Test func sharedRichContentUsesFlatSpansOnlyWhenDisjoint() throws {
        let buffer = SharedText("Hello world")
        let flat = [RichSpan(0..<5).bold(), RichSpan(6..<11).italic()]
        let normal: El<Void> = richShared(buffer, flat)
        #expect(normal.textContent?.asShared === buffer)
        #expect(normal.textStyle.wrap == .wrap && normal.sharedSpans.isShared)
        let overlapping = [RichSpan(0..<8).bold(), RichSpan(5..<9).italic()]
        let merged: El<Void> = richShared(buffer, overlapping)
        let baseline: El<Void> = rich(buffer.value, overlapping).wrap()
        #expect(!merged.sharedSpans.isShared)
        #expect(merged.richSpans == baseline.richSpans)
        let runtime = Runtime(state: (), viewport: Vec2(240, 80)) { _, _ in normal }
        #expect(!runtime.frame(at: 0).primitives.isEmpty)
    }
}
