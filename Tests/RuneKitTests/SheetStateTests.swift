import Rune
import RuneKit
import Testing

@Suite("Adaptive sheet detents")
struct SheetStateTests {
    private let phone = SheetMetrics(viewport: Vec2(400, 800), safeArea: [48, 0, 34, 0])

    @Test func openCloseAndClampedDetents() {
        var sheet = SheetState()
        #expect(sheet.phase.isClosed && !sheet.isOpen)
        #expect(Array(sheet.open()) == [.opened(.medium)])
        #expect(sheet.open().isEmpty)
        #expect(Array(sheet.toggleDetent()) == [.detentChanged(.large)])
        #expect(sheet.openAt(.large).isEmpty)
        #expect(Array(sheet.close()) == [.dismissed])
        #expect(sheet.close().isEmpty)
        #expect(sheet.setDetent(.medium).isEmpty)
        sheet.setConfig(.init().detents([.large]))
        #expect(sheet.detent == .large)
        #expect(Array(sheet.openAt(.medium)) == [.opened(.large)])
        #expect(sheet.toggleDetent().isEmpty)
        #expect(sheet.setDetent(.medium).isEmpty)
        sheet.config = sheet.config.detents([.medium])
        #expect(sheet.detent == .medium)
        #expect(sheet.config.detents([]).hasBothDetents)
    }

    @Test func keyboardAndSafeAreaOverlapsAreCountedOnce() {
        let cfg = SheetConfig()
        var metrics = phone
        let layout = metrics.layout(.large, config: cfg)
        #expect(layout.height == 736 && layout.maxHeight == 740)
        #expect(layout.contentBottomPadding == 34 && layout.bottomOffset == 0)
        metrics.keyboardInset = 10
        let small = metrics.layout(.large, config: cfg)
        #expect(small.height == 730 && small.contentBottomPadding == 24)
        #expect(metrics.bottomInset == 34)
        metrics.keyboardInset = 360
        let large = metrics.layout(.large, config: cfg)
        #expect(large.height == 380 && large.mediumHeight == 380)
        #expect(large.bottomOffset == 360 && large.contentBottomPadding == 0)
        #expect(metrics.bottomInset == 360)
        #expect(SheetDetent.medium.height(metrics, config: cfg) == 380)
        metrics.keyboardInset = 900
        #expect(metrics.layout(.large, config: cfg).height == 0)
    }

    @Test func malformedMetricsAndFractionsAreSanitized() {
        let metrics = SheetMetrics(viewport: .init(.nan, -.infinity), safeArea: [-8, 0, .infinity], keyboardInset: .nan)
        #expect(metrics == SheetMetrics())
        let cfg = SheetConfig().mediumFraction(.nan).largeFraction(.infinity)
            .topMargin(.nan).desktopBreakpoint(.infinity).snapVelocity(.nan)
            .dismissVelocity(.infinity).dismissFraction(.nan)
        #expect(cfg == .init())
        #expect(cfg.largeFraction(0).largeFraction == cfg.mediumFraction)
        #expect(cfg.mediumFraction(2).largeFraction == 0.95)
        #expect(cfg.mediumFraction(-1).mediumFraction == 0.15)
        #expect(cfg.dismissFraction(-2).dismissFraction == 0.05)
        var sheet = SheetState()
        sheet.open()
        sheet.step(.dragStart(metrics: phone, now: .nan))
        sheet.step(.dragMove(dy: .infinity, metrics: phone, now: .infinity))
        #expect(sheet.visualDragDY(phone) == 0)
        #expect(sheet.scrimOpacity(phone) == 1)
    }

    @Test func desktopBreakpointIsInclusiveAndExplicit() {
        let config = SheetConfig()
        #expect(config.resolvePresentation(639) == .sheet)
        #expect(config.resolvePresentation(.nan) == .sheet)
        #expect(config.resolvePresentation(640) == .dialog)
        #expect(config.desktopPresentation(.popover).resolvePresentation(900) == .popover)
        #expect(config.desktopPresentation(.sheet).resolvePresentation(900) == .sheet)
        #expect(config.desktopBreakpoint(0).resolvePresentation(100) == .dialog)
    }

    @Test func slowMovementSnapsAtMidpoint() {
        var sheet = SheetState()
        sheet.open()
        sheet.step(.dragStart(metrics: phone, now: 0))
        sheet.step(.dragMove(dy: -167, metrics: phone, now: 1))
        #expect(sheet.isDragging && sheet.detent == .medium)
        #expect(Array(sheet.step(.dragEnd(dy: -167, metrics: phone, now: 1.2))) == [.snapped(.medium)])
        sheet.step(.dragStart(metrics: phone, now: 2))
        #expect(Array(sheet.step(.dragEnd(dy: -168, metrics: phone, now: 3))) ==
            [.detentChanged(.large), .snapped(.large)])
        #expect(sheet.detent == .large && !sheet.isDragging)
    }

    @Test func dismissalFadesScrimAndClosesOnce() {
        var sheet = SheetState()
        #expect(sheet.scrimOpacity(phone) == 0)
        sheet.open()
        sheet.step(.dragStart(metrics: phone, now: 0))
        sheet.step(.dragMove(dy: 200, metrics: phone, now: 1))
        #expect(sheet.visualDragDY(phone) == 200)
        #expect(sheet.scrimOpacity(phone) == 0.5)
        #expect(Array(sheet.step(.dragEnd(dy: 200, metrics: phone, now: 1.1))) == [.dismissed])
        #expect(sheet.phase == .closed && sheet.scrimOpacity(phone) == 0)
        #expect(sheet.step(.dragEnd(dy: 200, metrics: phone, now: 1.2)).isEmpty)
    }

    @Test func flickStepsLargeDownBeforeDismissing() {
        var sheet = SheetState()
        sheet.open()
        func release(_ dy: Float) -> [SheetEffect] {
            sheet.step(.dragStart(metrics: phone, now: 0))
            sheet.step(.dragMove(dy: dy, metrics: phone, now: 0.05))
            return Array(sheet.step(.dragEnd(dy: dy, metrics: phone, now: 0.06)))
        }
        #expect(release(-40) == [.detentChanged(.large), .snapped(.large)])
        #expect(release(40) == [.detentChanged(.medium), .snapped(.medium)])
        #expect(release(40) == [.dismissed])
        #expect(sheet.phase.isClosed)
    }

    @Test func nonDismissibleSheetResistsOverscrollAndSnapRestoresStop() {
        var sheet = SheetState(config: .init().dismissible(false))
        sheet.open()
        sheet.step(.dragStart(metrics: phone, now: 0))
        sheet.step(.dragMove(dy: 600, metrics: phone, now: 0.15))
        #expect(sheet.visualDragDY(phone) > 0 && sheet.visualDragDY(phone) < 56)
        #expect(sheet.scrimOpacity(phone) == 1)
        #expect(Array(sheet.step(.dragEnd(dy: 600, metrics: phone, now: 0.2))) == [.snapped(.medium)])
        #expect(sheet.isOpen)
    }

    @Test func cancelledAndStaleFlicksKeepOriginalDetent() {
        var sheet = SheetState()
        sheet.open()
        sheet.step(.dragStart(metrics: phone, now: 0))
        sheet.step(.dragMove(dy: -350, metrics: phone, now: 0.1))
        #expect(Array(sheet.step(.dragCancel)) == [.snapped(.medium)])
        #expect(sheet.visualDragDY(phone) == 0)
        sheet.step(.dragStart(metrics: phone, now: 1))
        sheet.step(.dragMove(dy: 50, metrics: phone, now: 1.05))
        #expect(Array(sheet.step(.dragEnd(dy: 50, metrics: phone, now: 1.4))) == [.snapped(.medium)])
        sheet.setReducedMotion(true)
        #expect(sheet.reducedMotion)
    }

    @Test func upwardOverscrollAndKeyboardOffsetAreBounded() {
        var sheet = SheetState()
        sheet.openAt(.large)
        sheet.step(.dragStart(metrics: phone, now: 0))
        sheet.step(.dragMove(dy: -500, metrics: phone, now: 0.1))
        #expect(sheet.visualDragDY(phone) > -56 && sheet.visualDragDY(phone) < 0)
        sheet.step(.dragMove(dy: 5000, metrics: phone, now: 0.3))
        #expect(sheet.visualDragDY(phone) == 736)
        #expect(sheet.scrimOpacity(phone) == 0)
        sheet.setDetent(.medium)
        #expect(!sheet.isDragging && sheet.detent == .medium)
    }
}
