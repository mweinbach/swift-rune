import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Text measurement borrowing")
struct TextMeasurementBorrowTests {
    private enum Stop: Error { case now }
    private static let style = TextStyle(size: 14, lineHeight: 20)

    @Test func nestingAndErrorsRestoreTheOuterWindow() throws {
        let previous = ThreadTextMeasurer.current.lent
        let a = TextSystem(), b = TextSystem()
        defer { TextMeasure.rest() }
        try a.lend {
            #expect(ThreadTextMeasurer.current.lent === a)
            let value: Int = b.lend {
                #expect(ThreadTextMeasurer.current.lent === b)
                return 5
            }
            #expect(value == 5)
            #expect(ThreadTextMeasurer.current.lent === a)
            do {
                try b.lend { () throws -> Void in
                    #expect(ThreadTextMeasurer.current.lent === b)
                    throw Stop.now
                }
                Issue.record("Expected the throw to leave the inner loan")
            } catch Stop.now {}
            #expect(ThreadTextMeasurer.current.lent === a)
        }
        #expect(ThreadTextMeasurer.current.lent === previous)
    }

    @Test func recursiveMeasuresAndScopedFontsDoNotAliasABusyWindow() {
        let thread = ThreadTextMeasurer.current
        let app = TextSystem()
        defer { TextMeasure.rest() }
        app.lend {
            thread.withSystem { outer in
                #expect(outer === app)
                thread.withSystem { fallback in
                    #expect(fallback !== app)
                    let before = fallback.currentFontEpoch
                    withFonts([], sans: "Scope One", mono: "Scope Mono") {
                        thread.withSystem { other in
                            #expect(other !== app && other !== fallback)
                            #expect(other.currentFontEpoch != before)
                        }
                    }
                    #expect(fallback.currentFontEpoch == before)
                }
            }
            #expect(thread.lent === app)
            withFontFamilies(sans: "Alternate Sans", mono: "Alternate Mono") {
                thread.withSystem { override in
                    #expect(override !== app)
                    #expect(override.currentFontEpoch == fontEpoch())
                }
            }
            thread.withSystem { #expect($0 === app) }
        }
    }

    @Test func restReleasesIdleFallbackWithoutDroppingAWindowOrBusyLoan() {
        TextMeasure.rest()
        let thread = ThreadTextMeasurer.current
        weak var previous: TextSystem?
        thread.withSystem { busy in
            previous = busy
            TextMeasure.rest()
            _ = busy.measure("fallback", style: Self.style, maxWidth: 120, pixelScale: 1)
        }
        #expect(previous != nil)
        thread.withSystem { #expect($0 === previous) }
        let app = TextSystem()
        app.lend {
            TextMeasure.rest()
            #expect(previous == nil)
            #expect(thread.lent === app)
        }
        let next = TextMeasure.measure("fallback", style: Self.style, maxWidth: 120)
        #expect(next.x > 0 && next.y > 0)
        TextMeasure.rest()
    }

    @Test func contentWidthsUseOwnedLayoutsWithoutPollutingTheWindowCache() {
        let app = TextSystem()
        let raw = "interleaved narrow wide"
        let before = app.cachedLayoutCount
        let widths = app.lend { TextMeasure.contentWidths(raw, style: Self.style) }
        #expect(app.cachedLayoutCount == before)
        var style = Self.style
        style.wrap = .wrap
        let narrow = app.layoutKeyed(text: raw, style: style, maxWidth: 0, pixelScale: 1, emitGlyphs: false)
        let wide = app.layoutKeyed(text: raw, style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: false)
        #expect(widths.min == narrow.shaped.size.x)
        #expect(widths.max == wide.shaped.size.x)
        #expect(widths.min < widths.max)
    }

    @Test func explicitFontSetChangesReplaceOnlyTheCorrectFallback() throws {
        #if !os(WASI)
        let font = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let thread = ThreadTextMeasurer.current
        TextMeasure.rest()
        defer { TextMeasure.rest() }
        let outer = thread.withSystem { $0 }
        let scoped = withFonts([font], sans: "Inter", mono: "Inter") {
            #expect(FontFamiliesRegistry.setEmojiFamily("Scoped Emoji"))
            let first = thread.withSystem { $0 }
            let original = FontFamiliesRegistry.snapshot()
            #expect(first !== outer)
            #expect(!original.fonts.isEmpty)
            withFontFamilies(sans: "Alternate", mono: "Inter") {
                thread.withSystem { nested in
                    let current = FontFamiliesRegistry.snapshot()
                    #expect(current.fontSet === original.fontSet)
                    #expect(current.emojiFamily == "Scoped Emoji")
                    #expect(nested === first)
                    #expect(nested.currentFontEpoch == fontEpoch())
                }
            }
            withFonts([], sans: "Fresh", mono: "Mono") {
                let current = FontFamiliesRegistry.snapshot()
                #expect(current.fonts.isEmpty)
                #expect(current.emojiFamily == nil)
            }
            #expect(FontFamiliesRegistry.currentEpoch() == original.epoch)
            return first
        }
        thread.withSystem { #expect($0 !== scoped) }
        #endif
    }

    @Test func scriptAndEmojiChoicesFollowFamilyScopesButNotExplicitFontGuards() {
        withFonts([], sans: "Outer", mono: "Mono") {
            let outer = TextSystem()
            #expect(outer.setScriptFallback("Hebr", "Outer Hebrew"))
            #expect(outer.setEmojiFamily("Outer Emoji"))
            let generation = fontEpoch()
            withFontFamilies(sans: "Inner", mono: "Mono") {
                ThreadTextMeasurer.current.withSystem { current in
                    #expect(current.scriptFallback("Hebr") == ["Outer Hebrew"])
                    #expect(current.emojiFamily == "Outer Emoji")
                    #expect(current.families().sans == "Inner")
                }
                withFonts([], sans: "Fresh", mono: "Mono") {
                    ThreadTextMeasurer.current.withSystem { fresh in
                        #expect(fresh.scriptFallback("Hebr").isEmpty)
                        #expect(fresh.emojiFamily == nil)
                    }
                }
            }
            #expect(fontEpoch() == generation)
            ThreadTextMeasurer.current.withSystem {
                #expect($0.scriptFallback("Hebr") == ["Outer Hebrew"])
                #expect($0.emojiFamily == "Outer Emoji")
            }
        }
        TextMeasure.rest()
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func anotherThreadCannotStealTheMeasurementFaces() throws {
        let bytes = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        final class Report: @unchecked Sendable {
            let lock = NSLock()
            var results: [Bool] = []
            func record(_ matches: Bool) { lock.withLock { results.append(matches) } }
        }
        let report = Report()
        let ready = DispatchSemaphore(value: 0)
        let advance = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let original = TextSystem(fonts: [bytes], families: ("Inter", "Inter"))
            let thread = ThreadTextMeasurer.current
            let first = thread.withSystem { $0 }
            let before = FontFamiliesRegistry.snapshot()
            ready.signal()
            advance.wait()
            let after = FontFamiliesRegistry.snapshot()
            report.record(before.scope != 0 && after.scope == before.scope && before.epoch == after.epoch)
            report.record(before.fontSet != nil && after.fontSet === before.fontSet)
            let changed = TextSystem(fonts: [bytes], families: ("Inter", "Alternate"))
            let next = FontFamiliesRegistry.snapshot()
            report.record(next.scope == before.scope && next.fontSet === before.fontSet && next.epoch != before.epoch)
            report.record(original.families().mono == "Inter" && changed.families().mono == "Alternate")
            thread.withSystem { system in
                report.record(system === first && system.families().mono == "Alternate")
            }
            withFontFamilies(sans: "Scoped", mono: "Mono") {
                report.record(FontFamiliesRegistry.snapshot().fontSet === before.fontSet)
            }
            TextMeasure.rest()
            done.signal()
        }
        ready.wait()
        Thread.detachNewThread {
            _ = TextSystem()
            report.record(FontFamiliesRegistry.snapshot().fonts.isEmpty)
            advance.signal()
        }
        done.wait()
        #expect(report.lock.withLock { report.results } == Array(repeating: true, count: 7))
        // Reset the process default on a fresh thread without changing
        // the calling thread’s selected font collection.
        Thread.detachNewThread {
            _ = TextSystem()
            done.signal()
        }
        done.wait()
    }
    #endif

    #if canImport(Dispatch)
    @Test func threadScopesRemainIndependent() {
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            let sans = "Thread \(i)"
            withFonts([], sans: sans, mono: "Mono") {
                let generation = fontEpoch()
                for _ in 0..<12 {
                    #expect(FontFamiliesRegistry.snapshot().sans == sans)
                    ThreadTextMeasurer.current.withSystem { #expect($0.currentFontEpoch == generation) }
                }
            }
            TextMeasure.rest()
        }
    }
    #endif
}
