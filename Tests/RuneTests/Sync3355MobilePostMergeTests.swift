import Foundation
import Testing
@testable import Rune

/// S4 post-merge wiring checks: iOS incoming URLs use `IncomingURLInbox.tryReceive`, the web
/// key-modifier snapshot maps to the runtime `KeyModifierState`, and web print jobs honor
/// `PrintOptions`.
@Suite("Sync3355 Mobile post-merge wiring")
struct Sync3355MobilePostMergeTests {
    private final class Glue: IncomingURLGlue, @unchecked Sendable {
        func handledElsewhere() -> Bool { false }
        func install() -> Bool { true }
        func remove() {}
    }

    @Test("iOS handleOpenURL reports false once the inbox settled with no listener (try_receive)")
    func handleOpenURLAfterSettleWithoutListener() {
        let inbox = IncomingURLInbox()
        let glue = Glue()
        inbox.prepare(glue: glue)
        #expect(IOSLinks.handleOpenURL("myapp://cold", inbox: inbox))
        inbox.settle(glue: glue)
        #expect(!IOSLinks.handleOpenURL("myapp://late", inbox: inbox))
    }

    @Test("Web key modifier snapshot maps lock, AltGraph and Hyper bits onto KeyModifierState")
    func webKeyModifierStateMapsToRuntime() {
        let web = WebKeyModifierState(shift: true, capsLock: true, numLock: false, scrollLock: true, altGraph: true, hyper: true)
        let state = web.runtimeState
        #expect(state.capsLock)
        #expect(!state.numLock)
        #expect(state.scrollLock)
        #expect(state.altGraph)
        #expect(state.hyper)
        #expect(state == KeyModifierState().withCapsLock(true).withScrollLock(true).withAltGraph(true).withHyper(true))
        #expect(WebKeyModifierState().runtimeState == KeyModifierState())
    }

    @Test("Web print jobs take page size, clamped margins and job name from PrintOptions")
    func webPrintJobHonorsPrintOptions() throws {
        let options = PrintOptions()
            .jobName("Report <Q3>")
            .paperSize(.letter)
            .orientation(.landscape)
            .margins(.uniform(18))
        let (w, h) = options.effectivePagePoints()
        let css = WebPrint.pageCSS(pageWidth: w, pageHeight: h, margins: .uniform(18))
        #expect(css.hasPrefix("@page { size: 792.00pt 612.00pt; margin: 18.00pt 18.00pt 18.00pt 18.00pt; }"))

        guard case let .html(doc) = WebPrint.job(.html("<p>hi</p>"), options: options) else {
            Issue.record("expected an HTML job")
            return
        }
        #expect(doc.contains("<title>Report &lt;Q3&gt;</title>"))
        #expect(doc.contains("<style data-rune-print>\(css)</style>"))

        guard case let .pdf(bytes, title) = WebPrint.job(.pdf([0x25, 0x50, 0x44, 0x46]), options: options) else {
            Issue.record("expected a PDF job")
            return
        }
        #expect(bytes == Data([0x25, 0x50, 0x44, 0x46]))
        #expect(title == "Report <Q3>")

        let page = try PrintPage.fromRGBA(width: 1, height: 1, rgba: [255, 0, 0, 255]).get()
        guard case let .pages(pages, pageCSS, pageTitle) = WebPrint.job(.pages([page]), options: options) else {
            Issue.record("expected a raster pages job")
            return
        }
        #expect(pages == [WebPrint.Page(width: 1, height: 1, rgba: Data([255, 0, 0, 255]))])
        #expect(pageCSS == css)
        #expect(pageTitle == "Report <Q3>")

        #expect(WebPrint.Margins(PrintMargins(topPt: 1, rightPt: 2, bottomPt: 3, leftPt: 4))
            == WebPrint.Margins(top: 1, right: 2, bottom: 3, left: 4))
    }
}
