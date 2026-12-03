import Foundation
import Testing
@testable import Rune

/// Port of upstream `crates/rune/src/print/tests.rs` (26e7915b1 + 044b6dc5a) plus byte-exact PDF
/// goldens generated from the upstream Rust `print/pdf.rs` encoder. The web test
/// (`web_page_css_and_html_wrapping`) belongs to the web host slice.
@Suite("Sync3355DesktopServicesPrintTests")
struct Sync3355DesktopServicesPrintTests {

    // MARK: Helpers

    private func solidPage(_ width: UInt32, _ height: UInt32, _ rgba: [UInt8]) -> PrintPage {
        var buf: [UInt8] = []
        buf.reserveCapacity(Int(width * height * 4))
        for _ in 0..<(width * height) { buf.append(contentsOf: rgba) }
        return try! PrintPage.fromRGBA(width: width, height: height, rgba: buf).get()
    }

    /// Same deterministic pattern as the Rust golden harness.
    private func gradientPage(_ w: UInt32, _ h: UInt32) -> PrintPage {
        var v: [UInt8] = []
        for y in 0..<h {
            for x in 0..<w {
                v.append(UInt8(x * 37 % 256))
                v.append(UInt8(y * 53 % 256))
                v.append(UInt8((x + y) * 11 % 256))
                v.append(UInt8((x * y) % 256))
            }
        }
        return try! PrintPage.fromRGBA(width: w, height: h, rgba: v).get()
    }

    private func pixelsFromRGBA(_ width: UInt32, _ height: UInt32, _ rgba: [UInt8]) -> Pixels {
        let px = Pixels()
        px.set(width: width, height: height, rgba: rgba)
        return px
    }

    private func fnv1a(_ bytes: [UInt8]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    private func bytesFromHex(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var it = hex.utf8.makeIterator()
        func nibble(_ c: UInt8) -> UInt8 {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x61...0x66: return c - 0x61 + 10
            default: return c - 0x41 + 10
            }
        }
        while let hi = it.next(), let lo = it.next() {
            out.append(nibble(hi) << 4 | nibble(lo))
        }
        return out
    }

    private func latin1(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(Unicode.Scalar($0)) })
    }

    private func encode(_ pages: [PrintPage], _ options: PrintOptions) -> [UInt8] {
        try! encodePagesToPDF(pages, options: options).get()
    }

    private func isInvalid<T>(_ result: Result<T, PrintError>) -> Bool {
        if case .failure(.invalid) = result { return true }
        return false
    }

    /// Parses the `startxref` offset and verifies every indirect object entry in the `xref` table
    /// points directly at `"<id> 0 obj\n"` in `pdf`.
    private func assertValidPDFXref(_ pdf: [UInt8], _ expectedObjCount: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(pdf.starts(with: Array("%PDF-1.4\n".utf8)), "PDF must start with %PDF-1.4", sourceLocation: sourceLocation)
        #expect(Array(pdf.suffix(6)) == Array("%%EOF\n".utf8), "PDF must end with %%EOF", sourceLocation: sourceLocation)

        func find(_ needle: String, in hay: [UInt8], from start: Int = 0, backwards: Bool = false) -> Int? {
            let n = Array(needle.utf8)
            guard hay.count >= n.count else { return nil }
            let indices = Array(start...(hay.count - n.count))
            for i in (backwards ? indices.reversed() : indices) where hay[i..<(i + n.count)].elementsEqual(n) {
                return i
            }
            return nil
        }
        /// Splits ASCII bytes on `\n`, dropping a trailing `\r` per line (Rust `str::lines`).
        func asciiLines(_ bytes: ArraySlice<UInt8>) -> [String] {
            bytes.split(separator: 0x0A, omittingEmptySubsequences: false).map { line in
                let trimmed = line.last == 0x0D ? line.dropLast() : line
                return String(decoding: trimmed, as: UTF8.self)
            }
        }

        guard let startxrefPos = find("startxref\n", in: pdf, backwards: true) else {
            Issue.record("startxref marker", sourceLocation: sourceLocation)
            return
        }
        let afterStartxref = pdf[(startxrefPos + "startxref\n".utf8.count)...]
        let firstLine = asciiLines(afterStartxref).first ?? ""
        guard let xrefOffset = Int(firstLine.trimmingCharacters(in: .whitespaces)) else {
            Issue.record("numeric xref offset", sourceLocation: sourceLocation)
            return
        }
        #expect(Array(pdf[xrefOffset...]).starts(with: Array("xref\n".utf8)),
                "startxref offset \(xrefOffset) must point to xref", sourceLocation: sourceLocation)

        guard let trailerPos = find("trailer\n", in: pdf, from: xrefOffset) else {
            Issue.record("trailer marker", sourceLocation: sourceLocation)
            return
        }
        var lines = asciiLines(pdf[xrefOffset..<trailerPos]).makeIterator()
        #expect(lines.next() == "xref", sourceLocation: sourceLocation)
        #expect(lines.next() == "0 \(expectedObjCount + 1)", sourceLocation: sourceLocation)
        #expect(lines.next() == "0000000000 65535 f", sourceLocation: sourceLocation)

        for objID in 1...expectedObjCount {
            guard let entry = lines.next() else {
                Issue.record("xref entry for object \(objID)", sourceLocation: sourceLocation)
                return
            }
            #expect(entry.count == 18, "xref line without CRLF must be 18 chars (20 bytes with CRLF)", sourceLocation: sourceLocation)
            #expect(entry.hasSuffix(" 00000 n"), sourceLocation: sourceLocation)
            guard let offset = Int(entry.prefix(10)) else {
                Issue.record("10-digit xref offset", sourceLocation: sourceLocation)
                return
            }
            let expectedPrefix = Array("\(objID) 0 obj\n".utf8)
            #expect(Array(pdf[offset...]).starts(with: expectedPrefix),
                    "object \(objID) offset \(offset) should start with \(objID) 0 obj", sourceLocation: sourceLocation)
        }
    }

    // MARK: print_options_defaults_and_clamping

    @Test("PrintOptions defaults, job-name cleanup, copy clamping, paper orientation, custom paper and margin sanitizing")
    func printOptionsDefaultsAndClamping() {
        let opts = PrintOptions()
        #expect(opts.jobNameStr == RunePrint.defaultJobName)
        #expect(opts.pageOrientation == .portrait)
        #expect(opts.pagePaperSize == .letter)
        #expect(opts.pageMargins == PrintMargins.uniform(RunePrint.defaultMarginPt))
        #expect(opts.copyCount == 1)
        #expect(opts.showsDialog)
        #expect(opts.effectivePagePoints() == (612.0, 792.0))

        // Job name strips control characters and falls back when blank.
        #expect(PrintOptions().jobName("  \n\t\0 ").jobNameStr == RunePrint.defaultJobName)
        #expect(PrintOptions().jobName("Recovery\u{0}\n Codes").jobNameStr == "Recovery Codes")

        // Copies clamp to 1...maxCopies.
        #expect(PrintOptions().copies(0).copyCount == 1)
        #expect(PrintOptions().copies(5).copyCount == 5)
        #expect(PrintOptions().copies(50_000).copyCount == RunePrint.maxCopies)

        // Paper orientation swaps width/height cleanly.
        let land = PrintOptions().paperSize(.a4).orientation(.landscape)
        let (w, h) = land.effectivePagePoints()
        #expect(abs(w - 841.89) < 0.01)
        #expect(abs(h - 595.28) < 0.01)

        // Custom paper clamps non-finite, tiny, and huge dimensions.
        #expect(PaperSize.custom(widthPt: .nan, heightPt: -10.0).points(.portrait) == (612.0, 792.0))
        #expect(PaperSize.custom(widthPt: 10.0, heightPt: 20_000.0).points(.portrait) == (72.0, 14_400.0))
        #expect(PaperSize.custom(widthPt: 500.0, heightPt: 300.0).points(.portrait) == (300.0, 500.0))
        #expect(PaperSize.custom(widthPt: 500.0, heightPt: 300.0).points(.landscape) == (500.0, 300.0))

        // Margins sanitize negative/NaN and clamp when exceeding page dimensions.
        let m = PrintMargins(topPt: -5.0, rightPt: .nan, bottomPt: .infinity, leftPt: 20.0)
        #expect(m.topPt == 0.0)
        #expect(m.rightPt == 0.0)
        #expect(m.bottomPt == 0.0)
        #expect(m.leftPt == 20.0)

        let huge = PrintMargins.uniform(500.0)
        let (x, y, pw, ph) = PrintOptions().margins(huge).printableRectPoints()
        #expect(pw >= 1.0 && ph >= 1.0)
        #expect(abs(x - 305.5) < 0.05)
        #expect(abs(y - 395.5) < 0.05)
        // Rust golden: `(305.5, 395.5, 1.0, 1.0)`.
        #expect(x == 305.5 && y == 395.5 && pw == 1.0 && ph == 1.0)
    }

    // MARK: pdf_encoder_single_page_portrait_and_landscape

    @Test("PDF encoder single page: portrait Letter literal title, landscape A4 UTF-16 title")
    func pdfEncoderSinglePagePortraitAndLandscape() {
        let page = solidPage(16, 8, [255, 255, 255, 255])

        let portraitOpts = PrintOptions()
            .jobName("Recovery Codes (1)")
            .paperSize(.letter)
            .orientation(.portrait)
            .margins(.uniform(36.0))
        let pdfPortrait = encode([page], portraitOpts)
        assertValidPDFXref(pdfPortrait, 6)
        let s = latin1(pdfPortrait)
        #expect(s.contains("/Type /Catalog /Pages 2 0 R"))
        #expect(s.contains("/Type /Pages /Kids [4 0 R] /Count 1"))
        #expect(s.contains("/MediaBox [0 0 612 792]"))
        #expect(s.contains("/Title (Recovery Codes \\(1\\))"))
        #expect(s.contains("/Type /XObject /Subtype /Image /Width 16 /Height 8"))
        #expect(s.contains("/Filter /RunLengthDecode"))

        let landscapeOpts = PrintOptions()
            .jobName("Unicode 日本語")
            .paperSize(.a4)
            .orientation(.landscape)
            .margins(.none())
        let pdfLand = encode([page], landscapeOpts)
        assertValidPDFXref(pdfLand, 6)
        let sl = latin1(pdfLand)
        #expect(sl.contains("/MediaBox [0 0 841.89 595.28]"))
        #expect(sl.contains("/Title <FEFF"))
    }

    // MARK: pdf_encoder_multipage_structure_and_raw_fallback

    @Test("PDF encoder multi-page structure, RLE vs raw fallback, Legal media box")
    func pdfEncoderMultipageStructureAndRawFallback() {
        // Page 1: mostly white (triggers /RunLengthDecode).
        let p1 = solidPage(32, 32, [255, 255, 255, 255])
        // Page 2: 2x2 high-entropy non-repeating RGB (RLE is larger -> raw fallback without /Filter).
        let p2 = try! PrintPage.fromRGBA(
            width: 2,
            height: 2,
            rgba: [10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255]
        ).get()
        // Page 3: semi-transparent red composited onto white.
        let p3 = solidPage(4, 4, [255, 0, 0, 128])

        let opts = PrintOptions().paperSize(.legal)
        let bytes = encode([p1, p2, p3], opts)
        // 3 base objects (Catalog, Pages, Info) + 3 * 3 page objects = 12 objects.
        assertValidPDFXref(bytes, 12)

        let text = latin1(bytes)
        #expect(text.contains("/Type /Pages /Kids [4 0 R 7 0 R 10 0 R] /Count 3"))
        #expect(text.contains("/MediaBox [0 0 612 1008]"))
        #expect(text.contains("/Width 32 /Height 32 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /RunLengthDecode"))
        #expect(text.contains("/Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 12"))
    }

    // MARK: pdf_rle_roundtrip_edge_cases

    @Test("RunLengthDecode encoder round-trips edge cases and always ends with EOD 128")
    func pdfRLERoundtripEdgeCases() {
        let cases: [[UInt8]] = [
            [],
            [42],
            [1, 2],
            [7, 7, 7],
            [UInt8](repeating: 0xFF, count: 127),
            [UInt8](repeating: 0xFF, count: 128),
            [UInt8](repeating: 0xFF, count: 129),
            [UInt8](repeating: 0xFF, count: 300),
            Array(0...255),
            [1, 2, 3, 4] + [UInt8](repeating: 9, count: 130) + [5, 6, 7, 7, 8] + [UInt8](repeating: 0, count: 64),
        ]
        for c in cases {
            let encoded = RunePrint.PDF.rleEncode(c)
            #expect(encoded.last == 128)
            let decoded = try? RunePrint.PDF.rleDecode(encoded).get()
            #expect(decoded == c)
        }
        // Byte-exact against upstream `rle_encode`.
        let mixed: [UInt8] = [1, 2, 3, 4] + [UInt8](repeating: 9, count: 130) + [5, 6, 7, 7, 8] + [UInt8](repeating: 0, count: 64)
        #expect(RunePrint.PDF.rleEncode(mixed) == bytesFromHex("030102030481090609090506070708c10080"))
        #expect(RunePrint.PDF.rleDecode([0]).isFailure)
        #expect(RunePrint.PDF.rleDecode([200]).isFailure)
        #expect(RunePrint.PDF.rleDecode([1, 5, 6]).isFailure)
    }

    // MARK: pdf_alpha_compositing_onto_white

    @Test("Straight-alpha RGBA composites onto white paper")
    func pdfAlphaCompositingOntoWhite() {
        let rgba: [UInt8] = [
            0, 0, 0, 0, // fully transparent -> white (255, 255, 255)
            10, 20, 30, 255, // fully opaque -> (10, 20, 30)
            0, 0, 0, 128, // ~50% black on white -> (127, 127, 127)
        ]
        #expect(RunePrint.PDF.rgbaToRGBOnWhite(rgba) == [255, 255, 255, 10, 20, 30, 127, 127, 127])
    }

    // MARK: print_job_validation_and_headless_noop

    @Test("PrintJob validation errors and headless no-op outcomes")
    func printJobValidationAndHeadlessNoop() {
        // In tests/headless, printSupported is always false.
        #expect(!printSupported())
        #expect(RunePrint.headless())

        // Empty / invalid inputs fail validation even in headless mode.
        #expect(isInvalid(PrintJob.pdf([]).print()))
        #expect(isInvalid(PrintJob.pdf(Array("not a pdf".utf8)).print()))
        #expect(isInvalid(PrintJob.pages([]).print()))
        #expect(isInvalid(PrintJob.rasterPages([]).print()))
        #expect(isInvalid(PrintJob.pixels(Pixels()).print()))
        #expect(isInvalid(PrintJob.html("   \n\t ").print()))
        #expect(isInvalid(PrintPage.fromRGBA(width: 0, height: 4, rgba: [])))
        #expect(isInvalid(PrintPage.fromRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 0, count: 12))))
        #expect(isInvalid(encodePagesToPDF([], options: PrintOptions())))

        // Exact upstream messages.
        #expect(PrintPage.fromRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 0, count: 12))
            == .failure(.invalid("print page RGBA length 12 does not match 2x2x4 (16)")))
        #expect(PrintJob.pages([Pixels()]).print() == .failure(.invalid("page 1: print page Pixels handle is empty")))
        #expect(PrintJob.pdf([]).print() == .failure(.invalid("PDF document is empty")))
        #expect(PrintJob.pdf(Array("%PDF-".utf8)).print() == .failure(.invalid("PDF document must start with %PDF-")))
        #expect(PrintError.invalid("x").description == "invalid print input: x")
        #expect(PrintError.unsupported.description == "printing is unsupported for this source or platform")
        #expect(PrintError.failed("y").description == "print failed: y")

        // Valid inputs succeed with Unsupported in headless/test runs without launching OS UI.
        let px = pixelsFromRGBA(2, 2, [UInt8](repeating: 255, count: 16))
        let pdfBytes = try! PrintJob.pixels(px).toPDF().get()
        assertValidPDFXref(pdfBytes, 6)

        #expect(printPDF(pdfBytes, options: PrintOptions()) == .success(.unsupported))
        #expect(printPixels(px, options: PrintOptions()) == .success(.unsupported))
        #expect(printPages([px], options: PrintOptions()) == .success(.unsupported))
        #expect(PrintJob.html("<p>Hello</p>").print() == .success(.unsupported))
        #expect(PrintJob.html("<p>Hello</p>").toPDF() == .failure(.unsupported))
        #expect(PrintJob.pdf(pdfBytes).toPDF() == .success(pdfBytes))

        #expect(PrintOutcome.submitted.isSubmitted)
        #expect(PrintOutcome.cancelled.isCancelled)
        #expect(PrintOutcome.unsupported.isUnsupported)

        // Builder forwards onto options.
        let job = PrintJob.pdf(pdfBytes).jobName("Invoice").copies(4).showDialog(false).paperSize(.a4)
        #expect(job.printOptions.jobNameStr == "Invoice")
        #expect(job.printOptions.copyCount == 4)
        #expect(!job.printOptions.showsDialog)
        #expect(job.printOptions.pagePaperSize == .a4)
    }

    // MARK: windows_gdi_scaling_and_bgrx_math

    @Test("Windows GDI DPI/margin scaling, BGRX compositing, UTF-16 and temp-stem helpers")
    func windowsGdiScalingAndBGRXMath() {
        typealias W = RunePrint.Windows
        // 600 DPI US Letter (8.5 x 11 in = 5100 x 6600 px) with 0.25 in (150 px) hardware margin.
        let caps = W.GdiPageCaps(
            physicalW: 5100, physicalH: 6600, offsetX: 150, offsetY: 150,
            printableW: 4800, printableH: 6300, dpiX: 600, dpiY: 600
        )

        // 0.5 in (36 pt = 300 px) requested margin -> inner box starts at 300 - 150 = 150 in GDI
        // coords, width = 5100 - 600 = 4500, height = 6600 - 600 = 6000.
        let rect = W.computeGdiDestRect(caps, srcW: 1000, srcH: 1000, margins: .uniform(36.0))
        #expect(rect.width == 4500)
        #expect(rect.height == 4500)
        #expect(rect.x == 150)
        #expect(rect.y == 150 + (6000 - 4500) / 2)

        // Asymmetric DPI (600 x 300): a square 100x100 image prints physically square.
        let asymCaps = W.GdiPageCaps(
            physicalW: 4800, physicalH: 2400, offsetX: 0, offsetY: 0,
            printableW: 4800, printableH: 2400, dpiX: 600, dpiY: 300
        )
        let asym = W.computeGdiDestRect(asymCaps, srcW: 100, srcH: 100, margins: .none())
        #expect(asym.width == 4800)
        #expect(asym.height == 2400)

        // Oversized margins fall back cleanly to the full printable area.
        let fallback = W.computeGdiDestRect(caps, srcW: 4800, srcH: 6300, margins: .uniform(1000.0))
        #expect(fallback == W.GdiDestRect(x: 0, y: 0, width: 4800, height: 6300))

        // Top-down BGRX white compositing.
        #expect(W.rgbaToTopDownBGRXOnWhite([10, 20, 30, 255, 0, 0, 0, 0]) == [30, 20, 10, 255, 255, 255, 255, 255])

        // UTF-16 encoding strips interior NULs and appends terminator.
        #expect(W.encodeWide("A\0B") == [UInt16(UInt8(ascii: "A")), UInt16(UInt8(ascii: "B")), 0])
        #expect(W.sanitizeTempStem("My Report: 2026!") == "My_Report__2026")
        #expect(W.sanitizeTempStem("///") == "document")

        // BITMAPINFO bytes: 40-byte header + RGBQUAD, negative height for top-down rows.
        let bmi = W.bitmapInfoBytes(width: 2, height: 3, sizeImage: 24)
        #expect(bmi.count == 44)
        #expect(Array(bmi[0..<4]) == [40, 0, 0, 0])
        #expect(Array(bmi[8..<12]) == [0xFD, 0xFF, 0xFF, 0xFF])
        #expect(Array(bmi[14..<16]) == [32, 0])
    }

    // MARK: windows_print_abi_struct_sizes

    @Test("Win32 PRINTDLGW / DOCINFOW Swift mirrors match the 64-bit C ABI")
    func windowsPrintABIStructSizes() {
        guard MemoryLayout<Int>.size == 8 else { return }
        #expect(MemoryLayout<RunePrint.Windows.PrintDlgWStruct>.stride == 120)
        #expect(MemoryLayout<RunePrint.Windows.DocInfoW>.stride == 40)
        #expect(RunePrint.Windows.PrintDlgWStruct().lStructSize == 120)
        #expect(RunePrint.Windows.DocInfoW().cbSize == 40)
        #expect(MemoryLayout<RunePrint.Windows.PrintDlgWStruct>.offset(of: \.flags) == 40)
        #expect(MemoryLayout<RunePrint.Windows.PrintDlgWStruct>.offset(of: \.hInstance) == 56)
        #expect(MemoryLayout<RunePrint.Windows.PrintDlgWStruct>.offset(of: \.hSetupTemplate) == 112)
    }

    // MARK: macos_print_plan_and_response_mapping

    @Test("macOS print plan maps options onto NSPrintInfo values and runOperation results")
    func macosPrintPlanAndResponseMapping() {
        let opts = PrintOptions()
            .jobName("Invoice #7")
            .paperSize(.a4)
            .orientation(.landscape)
            .margins(PrintMargins(topPt: 18.0, rightPt: 24.0, bottomPt: 30.0, leftPt: 36.0))
            .copies(3)
            .showDialog(false)

        let plan = RunePrint.MacOS.MacPrintPlan.fromOptions(opts)
        #expect(abs(plan.paperSizePt.0 - 595.28) < 0.01)
        #expect(abs(plan.paperSizePt.1 - 841.89) < 0.01)
        #expect(plan.orientationRaw == RunePrint.MacOS.paperOrientationLandscape)
        #expect(plan.marginsPt == [18.0, 24.0, 30.0, 36.0])
        #expect(plan.copies == 3)
        #expect(plan.jobTitle == "Invoice #7")
        #expect(!plan.showsPanel)

        #expect(RunePrint.MacOS.mapRunOperationResult(true) == .submitted)
        #expect(RunePrint.MacOS.mapRunOperationResult(false) == .cancelled)
    }

    // MARK: linux_portal_and_cli_builders

    @Test("Linux display detection, portal settings/page setup, response classification, lp/lpr args")
    func linuxPortalAndCLIBuilders() {
        typealias L = RunePrint.Linux
        #expect(!L.hasDisplayEnv(nil, nil))
        #expect(!L.hasDisplayEnv("", ""))
        #expect(L.hasDisplayEnv(":0", nil))
        #expect(L.hasDisplayEnv(nil, "wayland-0"))

        let opts = PrintOptions()
            .jobName("Recovery Codes")
            .paperSize(.a4)
            .orientation(.landscape)
            .copies(2)

        #expect(L.portalPrintSettings(opts) == [
            L.PortalSetting(key: "orientation", value: "landscape"),
            L.PortalSetting(key: "n-copies", value: "2"),
        ])

        let setup = L.PortalPageSetup.fromOptions(opts)
        #expect(setup.ppdName == "A4")
        #expect(setup.orientation == "landscape")
        #expect(abs(setup.widthMM - 210.0) < 0.1)
        #expect(abs(setup.heightMM - 297.0) < 0.1)

        #expect(L.classifyPortalResponse(0) == .success(.submitted))
        #expect(L.classifyPortalResponse(1) == .success(.cancelled))
        #expect(L.classifyPortalResponse(2) == .failure(.failed("XDG Print portal failed with status 2")))

        #expect(L.buildLpArgs(opts, pdfPath: "/tmp/job.pdf")
            == ["-t", "Recovery Codes", "-n", "2", "-o", "media=A4", "-o", "landscape", "--", "/tmp/job.pdf"])
        #expect(L.buildLprArgs(opts, pdfPath: "/tmp/job.pdf")
            == ["-T", "Recovery Codes", "-#", "2", "-o", "landscape", "--", "/tmp/job.pdf"])

        #expect(L.paperPPDName(.letter) == "Letter")
        #expect(L.paperPPDName(.legal) == "Legal")
        #expect(L.paperPPDName(.custom(widthPt: 500.4, heightPt: 300.6)) == "Custom.301x500pt")
    }

    // MARK: Byte-exact goldens from upstream Rust `print/pdf.rs`

    @Test("PDF bytes match upstream Rust encoder exactly (full hex golden + FNV-1a digests)")
    func pdfBytesMatchUpstreamGoldens() {
        // A: 2x2 white page, default options (US Letter, 36 pt margins, title "Document").
        let goldenA = bytesFromHex(
            "255044462d312e340a25e2e3cfd30a312030206f626a0a3c3c202f54797065202f436174616c6f67202f5061676573203220302052203e3e0a656e646f626a0a322030206f626a0a3c3c202f54797065202f5061676573202f4b696473205b34203020525d202f436f756e742031203e3e0a656e646f626a0a332030206f626a0a3c3c202f5469746c652028446f63756d656e7429202f50726f6475636572202852756e6529203e3e0a656e646f626a0a342030206f626a0a3c3c202f54797065202f50616765202f506172656e74203220302052202f4d65646961426f78205b30203020363132203739325d202f5265736f7572636573203c3c202f584f626a656374203c3c202f496d30203620302052203e3e203e3e202f436f6e74656e7473203520302052203e3e0a656e646f626a0a352030206f626a0a3c3c202f4c656e677468203334203e3e0a73747265616d0a710a35343020302030203534302033362031323620636d0a2f496d3020446f0a510a656e6473747265616d0a656e646f626a0a362030206f626a0a3c3c202f54797065202f584f626a656374202f53756274797065202f496d616765202f57696474682032202f4865696768742032202f436f6c6f725370616365202f446576696365524742202f42697473506572436f6d706f6e656e742038202f46696c746572202f52756e4c656e6774684465636f6465202f4c656e6774682033203e3e0a73747265616d0af5ff800a656e6473747265616d0a656e646f626a0a787265660a3020370a3030303030303030303020363535333520660d0a30303030303030303135203030303030206e0d0a30303030303030303634203030303030206e0d0a30303030303030313231203030303030206e0d0a30303030303030313737203030303030206e0d0a30303030303030333037203030303030206e0d0a30303030303030333930203030303030206e0d0a747261696c65720a3c3c202f53697a652037202f526f6f74203120302052202f496e666f203320302052203e3e0a7374617274787265660a3536300a2525454f460a"
        )
        let a = encode([solidPage(2, 2, [255, 255, 255, 255])], PrintOptions())
        #expect(a.count == 775)
        #expect(a == goldenA)

        // B: 3 pages, A4 landscape, fractional margins, Unicode title with parens, 3 copies.
        let optsB = PrintOptions()
            .jobName("Unicode 日本語 (x)")
            .paperSize(.a4)
            .orientation(.landscape)
            .margins(PrintMargins(topPt: 18.3, rightPt: 24.7, bottomPt: 30.1, leftPt: 36.9))
            .copies(3)
        let b = encode([gradientPage(37, 23), solidPage(32, 32, [255, 0, 0, 128]), gradientPage(5, 300)], optsB)
        #expect(b.count == 11720)
        #expect(fnv1a(b) == 0xda2c_c53c_255c_44d6)

        // C: custom paper, escaped literal title, 640x480 high-entropy page.
        let optsC = PrintOptions()
            .jobName("a\\b(c)d")
            .paperSize(.custom(widthPt: 300.5, heightPt: 450.25))
            .margins(.uniform(10.333))
        let c = encode([gradientPage(640, 480)], optsC)
        #expect(c.count == 922_378)
        #expect(fnv1a(c) == 0x876c_41d1_88e8_a0cc)

        // RGB compositing + RLE on a gradient.
        let rgb = RunePrint.PDF.rgbaToRGBOnWhite(gradientPage(17, 9).rgba)
        #expect(fnv1a(rgb) == 0xf3c9_d116_6853_9c5e)
        let rle = RunePrint.PDF.rleEncode(rgb)
        #expect(rle.count == 402)
        #expect(fnv1a(rle) == 0x60bb_12ba_164e_ab76)

        #expect(RunePrint.PDF.encodePDFTextString("Unicode 日本語 😀")
            == "<FEFF0055006E00690063006F00640065002065E5672C8A9E0020D83DDE00>")
    }

    @Test("fmt_pt formatting matches upstream f32 rounding/trimming")
    func fmtPtMatchesUpstream() {
        let cases: [(Float, String)] = [
            (0.0, "0"), (612.0, "612"), (841.89, "841.89"), (595.28, "595.28"),
            (12.345, "12.35"), (12.355, "12.36"), (-3.5, "-3.5"), (0.004, "0"),
            (0.005, "0.01"), (100.1, "100.1"), (99.999, "100"), (7.125, "7.13"),
            (14399.99, "14399.99"), (1.0 / 3.0, "0.33"), (305.5, "305.5"),
        ]
        for (value, expected) in cases {
            #expect(RunePrint.PDF.fmtPt(value) == expected, "fmtPt(\(value))")
        }
    }

    @Test("Headless detection reports test runs; PrintPage throwing initializers mirror TryFrom")
    func headlessAndThrowingInitializers() throws {
        #expect(RunePrint.runningUnderTests())
        let px = pixelsFromRGBA(1, 1, [1, 2, 3, 4])
        let page = try PrintPage(px)
        #expect(page.width == 1 && page.height == 1 && page.rgba == [1, 2, 3, 4])
        #expect(throws: PrintError.self) { try PrintPage(width: 0, height: 1, rgba: []) }
    }
}

private extension Result {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}
