import Testing
@testable import Rune

@Suite struct DesktopLaunchTimingTests {
    @Test func presentationPrecedesInputAndMissingMasksDeferTextCompletion() {
        LaunchMarks.withTestScope {
            func count(_ name: String) -> Int {
                LaunchMarks.marks().filter { $0.name == name }.count
            }
            let atlas = GlyphAtlas(width: 64, height: 64)
            LaunchMarks.loopWaits()
            #expect(count("input.ready") == 0)
            let missed = atlas.placeMask(width: 70, height: 1, bitmap: Array(repeating: 255, count: 70))
            #expect(missed == nil)
            LaunchMarks.framePresented()
            #expect(count("frame.first.presented") == 1)
            #expect(count("text.complete") == 0)
            LaunchMarks.loopWaits()
            #expect(count("input.ready") == 1)
            let valid = atlas.placeMask(width: 1, height: 1, bitmap: [255])
            #expect(valid != nil)
            LaunchMarks.framePresented()
            LaunchMarks.loopWaits()
            #expect(count("frame.first.presented") == 1)
            #expect(count("input.ready") == 1)
            #expect(count("text.complete") == 1)
            let complete = LaunchMarks.marks().map(\.name).filter {
                ["frame.first.presented", "input.ready", "text.complete"].contains($0)
            }
            #expect(complete == ["frame.first.presented", "input.ready", "text.complete"])
        }
    }

    @Test func invalidMaskSizesDoNotMarkValidTextIncomplete() {
        LaunchMarks.withTestScope {
            let atlas = GlyphAtlas(width: 64, height: 64)
            #expect(atlas.placeMask(width: Int.max, height: 2, bitmap: []) == nil)
            LaunchMarks.framePresented()
            #expect(LaunchMarks.marks().contains { $0.name == "text.complete" })
        }
    }
}
