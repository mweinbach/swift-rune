import Foundation
#if os(macOS) && canImport(AppKit)
import AppKit
#if canImport(PDFKit)
import PDFKit
#endif
#endif

// MARK: - macOS printing (`crates/rune/src/print/macos.rs`)
//
// AppKit `NSPrintInfo` + `NSPrintOperation` and PDFKit (`PDFDocument`). Ported from upstream
// 26e7915b1 with the 8de63fd63 / 044b6dc5a alloc/init fixes (Swift's typed AppKit initializers
// make those `Allocated<AnyObject>` fixes implicit).
//
// Pure configuration and response-mapping helpers live outside `#if os(macOS)` so they compile and
// run in unit tests on every platform.

extension RunePrint {
    enum MacOS {
        /// `NSPaperOrientationPortrait` (`0` in AppKit's `NSPrintInfo.h`).
        static let paperOrientationPortrait: Int = 0
        /// `NSPaperOrientationLandscape` (`1` in AppKit's `NSPrintInfo.h`).
        static let paperOrientationLandscape: Int = 1
        /// `kPDFPrintPageScaleToFit` (`1` in PDFKit's `PDFDocument.h`).
        static let pdfPrintScaleToFit: Int = 1

        /// Platform-neutral specification of an AppKit `NSPrintInfo` + `NSPrintOperation` run.
        struct MacPrintPlan: Equatable, Sendable {
            /// Portrait sheet dimensions `(short_pt, long_pt)` passed to `paperSize` before
            /// `orientation`.
            var paperSizePt: (Double, Double)
            /// Raw `NSPaperOrientation` value (0 = Portrait, 1 = Landscape).
            var orientationRaw: Int
            /// Margins `[top, right, bottom, left]` in PostScript points.
            var marginsPt: [Double]
            /// Copy count placed in `NSPrintInfo.dictionary()[NSPrintInfo.AttributeKey.copies]`.
            var copies: UInt32
            /// Job title passed to `NSPrintOperation.jobTitle`.
            var jobTitle: String
            /// Passed to `showsPrintPanel` and `showsProgressPanel`.
            var showsPanel: Bool

            static func fromOptions(_ options: PrintOptions) -> MacPrintPlan {
                let (short, long) = options.pagePaperSize.portraitPoints()
                let (effW, effH) = options.effectivePagePoints()
                let m = options.pageMargins.clamped(pageW: effW, pageH: effH)
                let orientationRaw: Int
                switch options.pageOrientation {
                case .portrait: orientationRaw = paperOrientationPortrait
                case .landscape: orientationRaw = paperOrientationLandscape
                }
                return MacPrintPlan(
                    paperSizePt: (Double(short), Double(long)),
                    orientationRaw: orientationRaw,
                    marginsPt: [Double(m.topPt), Double(m.rightPt), Double(m.bottomPt), Double(m.leftPt)],
                    copies: options.copyCount,
                    jobTitle: options.jobNameStr,
                    showsPanel: options.showsDialog
                )
            }

            static func == (lhs: MacPrintPlan, rhs: MacPrintPlan) -> Bool {
                lhs.paperSizePt.0 == rhs.paperSizePt.0
                    && lhs.paperSizePt.1 == rhs.paperSizePt.1
                    && lhs.orientationRaw == rhs.orientationRaw
                    && lhs.marginsPt == rhs.marginsPt
                    && lhs.copies == rhs.copies
                    && lhs.jobTitle == rhs.jobTitle
                    && lhs.showsPanel == rhs.showsPanel
            }
        }

        /// Maps the boolean returned by `-[NSPrintOperation runOperation]` to a `PrintOutcome`.
        static func mapRunOperationResult(_ didRun: Bool) -> PrintOutcome {
            didRun ? .submitted : .cancelled
        }
    }
}

#if os(macOS) && canImport(AppKit)
extension RunePrint.MacOS {
    enum Live {
        static func isSupported() -> Bool {
            Thread.isMainThread
        }

        static func print(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            guard Thread.isMainThread else {
                return .success(.unsupported)
            }
            return MainActor.assumeIsolated {
                autoreleasepool {
                    printOnMain(source, options: options)
                }
            }
        }

        @MainActor
        private static func printOnMain(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            // Ensure AppKit's shared application exists even if printing before a window opens.
            _ = NSApplication.shared

            let plan = MacPrintPlan.fromOptions(options)
            let info: NSPrintInfo
            switch buildPrintInfo(plan) {
            case let .success(value): info = value
            case let .failure(error): return .failure(error)
            }

            switch source {
            case let .pdf(pdfBytes):
                return printPDFWithPDFKit(pdfBytes, info: info, plan: plan) ?? .success(.unsupported)
            case let .pages(pages):
                let pdfBytes: [UInt8]
                switch RunePrint.PDF.encodePages(pages, options: options) {
                case let .success(bytes): pdfBytes = bytes
                case let .failure(error): return .failure(error)
                }
                if let result = printPDFWithPDFKit(pdfBytes, info: info, plan: plan) {
                    return result
                }
                guard let first = pages.first else { return .success(.unsupported) }
                return printSinglePageImageView(first, info: info, plan: plan, options: options)
            case let .html(html):
                return printHTML(html, info: info, plan: plan, options: options)
            }
        }

        @MainActor
        private static func buildPrintInfo(_ plan: MacPrintPlan) -> Result<NSPrintInfo, PrintError> {
            guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else {
                return .failure(.failed("NSPrintInfo copy returned nil"))
            }
            info.paperSize = NSSize(width: plan.paperSizePt.0, height: plan.paperSizePt.1)
            info.orientation = NSPrintInfo.PaperOrientation(rawValue: plan.orientationRaw) ?? .portrait
            info.topMargin = plan.marginsPt[0]
            info.rightMargin = plan.marginsPt[1]
            info.bottomMargin = plan.marginsPt[2]
            info.leftMargin = plan.marginsPt[3]
            info.isHorizontallyCentered = true
            info.isVerticallyCentered = true
            info.dictionary().setObject(
                NSNumber(value: Int(plan.copies)),
                forKey: NSPrintInfo.AttributeKey.copies.rawValue as NSString
            )
            return .success(info)
        }

        /// Configures and executes an `NSPrintOperation` on the main thread.
        @MainActor
        private static func runOperation(_ op: NSPrintOperation?, plan: MacPrintPlan) -> PrintResult {
            guard let op else {
                return .failure(.failed("NSPrintOperation creation returned nil"))
            }
            op.jobTitle = plan.jobTitle
            op.showsPrintPanel = plan.showsPanel
            op.showsProgressPanel = plan.showsPanel
            let ran = op.run()
            return .success(RunePrint.MacOS.mapRunOperationResult(ran))
        }

        /// Returns `nil` when PDFKit is unavailable (upstream `Err(())`).
        @MainActor
        private static func printPDFWithPDFKit(
            _ pdfBytes: [UInt8],
            info: NSPrintInfo,
            plan: MacPrintPlan
        ) -> PrintResult? {
            #if canImport(PDFKit)
            guard let doc = PDFDocument(data: Data(pdfBytes)) else {
                return .failure(.invalid("PDFKit could not parse PDF document"))
            }
            let op = doc.printOperation(
                for: info,
                scalingMode: PDFPrintScalingMode(rawValue: RunePrint.MacOS.pdfPrintScaleToFit) ?? .pageScaleToFit,
                autoRotate: true
            )
            return runOperation(op, plan: plan)
            #else
            return nil
            #endif
        }

        @MainActor
        private static func printSinglePageImageView(
            _ page: PrintPage,
            info: NSPrintInfo,
            plan: MacPrintPlan,
            options: PrintOptions
        ) -> PrintResult {
            let w = Int(page.width)
            let h = Int(page.height)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: w,
                pixelsHigh: h,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bitmapFormat: .alphaNonpremultiplied,
                bytesPerRow: w * 4,
                bitsPerPixel: 32
            ), let dst = rep.bitmapData else {
                return .failure(.failed("NSBitmapImageRep init failed"))
            }
            page.rgba.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: src.count)
                }
            }

            let image = NSImage(size: NSSize(width: Double(page.width), height: Double(page.height)))
            image.addRepresentation(rep)

            let (_, _, availW, availH) = options.printableRectPoints()
            let frame = NSRect(x: 0, y: 0, width: Double(availW), height: Double(availH))
            let view = NSImageView(frame: frame)
            view.image = image
            view.imageScaling = .scaleProportionallyUpOrDown

            return runOperation(NSPrintOperation(view: view, printInfo: info), plan: plan)
        }

        @MainActor
        private static func printHTML(
            _ html: String,
            info: NSPrintInfo,
            plan: MacPrintPlan,
            options: PrintOptions
        ) -> PrintResult {
            guard let attr = NSAttributedString(html: Data(html.utf8), documentAttributes: nil) else {
                return .failure(.failed("AppKit could not parse HTML for printing"))
            }
            let (_, _, availW, availH) = options.printableRectPoints()
            let frame = NSRect(x: 0, y: 0, width: Double(availW), height: Double(availH))
            let textView = NSTextView(frame: frame)
            textView.textStorage?.setAttributedString(attr)
            textView.sizeToFit()
            return runOperation(NSPrintOperation(view: textView, printInfo: info), plan: plan)
        }
    }
}
#endif
