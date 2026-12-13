import Foundation

// MARK: - Cross-platform printing (`crates/rune/src/print.rs`)
//
// Ported from upstream anomalyco/rune 26e7915b1 (printing API + pure-Rust PDF encoder),
// 8de63fd63 / 044b6dc5a (macOS alloc/init build fixes, lint cleanups).
//
// Apps can print pre-built PDF bytes (`PrintJob.pdf` / `printPDF`), Rune-rendered raster pages
// (`PrintJob.pixels`, `PrintJob.pages`, `PrintJob.rasterPages`, `printPixels`, `printPages`), or
// HTML documents (`PrintJob.html`):
//
// - **macOS**: AppKit `NSPrintInfo` + `NSPrintOperation`, using PDFKit (`PDFDocument`) for single-
//   and multi-page PDF documents with native preview, an `NSImageView` fallback for single raster
//   pages, and `NSAttributedString` + `NSTextView` for HTML. Must run on the main thread; returns
//   `.success(.unsupported)` off the main thread.
// - **Windows**: Win32 `PrintDlgW` (loaded dynamically from `comdlg32.dll` via
//   `LOAD_LIBRARY_SEARCH_SYSTEM32`) + GDI `StartDocW` / `StartPage` / `StretchDIBits` / `EndPage` /
//   `EndDoc` printing rasterized pages at the printer's native DPI with margin-aware
//   aspect-preserving scaling; `ShellExecuteW` with the `"print"` verb for raw PDF and HTML.
// - **Linux**: CUPS `lp` with `lpr` fallback (the upstream XDG `org.freedesktop.portal.Print` path
//   is gated behind upstream's optional `dbus` feature; Swift has no D-Bus transport, so it mirrors
//   the non-`dbus` build).
// - **Web**: owned by the web host slice; returns `.unsupported` here.
// - **Headless / tests / Android / iOS**: validates inputs and returns `.success(.unsupported)`
//   without launching OS print UI or spawning spooler jobs.
//
// Raster pages can also be encoded directly into a multi-page PDF 1.4 document with zero external
// dependencies via `encodePagesToPDF` or `PrintJob.toPDF()`.

/// Namespace for printing constants and internal platform backends (`rune::print`).
public enum RunePrint {
    /// Default print job name when none is supplied or the provided name is blank
    /// (`print::DEFAULT_JOB_NAME`).
    public static let defaultJobName: String = "Document"

    /// Default page margin in PostScript points (36 pt = 0.5 in) (`print::DEFAULT_MARGIN_PT`).
    public static let defaultMarginPt: Float = 36.0

    /// Maximum copy count accepted by `PrintOptions.copies` (`print::MAX_COPIES`).
    public static let maxCopies: UInt32 = 999

    /// Minimum custom paper dimension in PostScript points (72 pt = 1 in).
    static let minPaperPt: Float = 72.0

    /// Maximum custom paper dimension in PostScript points (14,400 pt = 200 in, PDF 1.4 limit).
    static let maxPaperPt: Float = 14_400.0

    static func sanitizePaperPt(_ value: Float, fallback: Float) -> Float {
        if value.isFinite && value > 0.0 {
            return Swift.min(Swift.max(value, minPaperPt), maxPaperPt)
        }
        return fallback
    }

    static func sanitizeMarginPt(_ value: Float) -> Float {
        if value.isFinite && value > 0.0 {
            return Swift.min(value, maxPaperPt)
        }
        return 0.0
    }
}

/// Page orientation for a `PrintJob` (`print::PageOrientation`).
public enum PageOrientation: Sendable, Hashable {
    /// Taller than wide (default).
    case portrait
    /// Wider than tall.
    case landscape

    public static let `default`: PageOrientation = .portrait
}

/// Physical paper size for a `PrintJob` (`print::PaperSize`).
///
/// Dimensions are in PostScript points (`1 pt = 1/72 in`). `PageOrientation.landscape` rotates the
/// page so width >= height.
public enum PaperSize: Sendable, Equatable {
    /// US Letter: 8.5 × 11 in (612 × 792 pt). Default.
    case letter
    /// ISO A4: 210 × 297 mm (595.28 × 841.89 pt).
    case a4
    /// US Legal: 8.5 × 14 in (612 × 1008 pt).
    case legal
    /// Custom paper size in PostScript points (`1 pt = 1/72 in`).
    case custom(widthPt: Float, heightPt: Float)

    public static let `default`: PaperSize = .letter

    /// Unrotated portrait dimensions `(short_pt, long_pt)` in PostScript points, with custom values
    /// sanitized into `[72.0, 14400.0]`.
    public func portraitPoints() -> (Float, Float) {
        let w: Float
        let h: Float
        switch self {
        case .letter: (w, h) = (612.0, 792.0)
        case .a4: (w, h) = (595.28, 841.89)
        case .legal: (w, h) = (612.0, 1008.0)
        case let .custom(widthPt, heightPt):
            w = RunePrint.sanitizePaperPt(widthPt, fallback: 612.0)
            h = RunePrint.sanitizePaperPt(heightPt, fallback: 792.0)
        }
        return w <= h ? (w, h) : (h, w)
    }

    /// Effective `(width_pt, height_pt)` in PostScript points after applying `orientation`.
    public func points(_ orientation: PageOrientation) -> (Float, Float) {
        let (short, long) = portraitPoints()
        switch orientation {
        case .portrait: return (short, long)
        case .landscape: return (long, short)
        }
    }
}

/// Page margins in PostScript points (`1 pt = 1/72 in`) (`print::PrintMargins`).
public struct PrintMargins: Sendable, Equatable {
    /// Top margin in PostScript points.
    public private(set) var topPt: Float
    /// Right margin in PostScript points.
    public private(set) var rightPt: Float
    /// Bottom margin in PostScript points.
    public private(set) var bottomPt: Float
    /// Left margin in PostScript points.
    public private(set) var leftPt: Float

    private init(raw top: Float, right: Float, bottom: Float, left: Float) {
        self.topPt = top
        self.rightPt = right
        self.bottomPt = bottom
        self.leftPt = left
    }

    /// Default margins: `RunePrint.defaultMarginPt` on every side.
    public init() {
        self = .uniform(RunePrint.defaultMarginPt)
    }

    /// Creates margins from individual top, right, bottom, and left distances in PostScript points.
    /// Negative or non-finite values are clamped to `0.0`.
    public init(topPt: Float, rightPt: Float, bottomPt: Float, leftPt: Float) {
        self.init(
            raw: RunePrint.sanitizeMarginPt(topPt),
            right: RunePrint.sanitizeMarginPt(rightPt),
            bottom: RunePrint.sanitizeMarginPt(bottomPt),
            left: RunePrint.sanitizeMarginPt(leftPt)
        )
    }

    /// Creates identical margins on all four sides in PostScript points.
    public static func uniform(_ pt: Float) -> PrintMargins {
        let v = RunePrint.sanitizeMarginPt(pt)
        return PrintMargins(raw: v, right: v, bottom: v, left: v)
    }

    /// Zero margins (full-bleed up to the printer's hardware printable area).
    public static func none() -> PrintMargins {
        PrintMargins(raw: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
    }

    /// Clamps opposing margins so at least `1.0 pt` of printable width and height remains inside
    /// `(pageW, pageH)`.
    public func clamped(pageW: Float, pageH: Float) -> PrintMargins {
        let maxX = Swift.max(pageW - 1.0, 0.0)
        let maxY = Swift.max(pageH - 1.0, 0.0)

        let horiz = leftPt + rightPt
        let left: Float
        let right: Float
        if horiz > maxX && horiz > 0.0 {
            let scale = maxX / horiz
            left = leftPt * scale
            right = rightPt * scale
        } else {
            left = leftPt
            right = rightPt
        }

        let vert = topPt + bottomPt
        let top: Float
        let bottom: Float
        if vert > maxY && vert > 0.0 {
            let scale = maxY / vert
            top = topPt * scale
            bottom = bottomPt * scale
        } else {
            top = topPt
            bottom = bottomPt
        }

        return PrintMargins(raw: top, right: right, bottom: bottom, left: left)
    }
}

/// Configuration for a `PrintJob` (`print::PrintOptions`).
public struct PrintOptions: Sendable, Equatable {
    private var _jobName: String
    private var _orientation: PageOrientation
    private var _paperSize: PaperSize
    private var _margins: PrintMargins
    private var _copies: UInt32
    private var _showDialog: Bool

    /// Creates default print options: US Letter, portrait, 0.5 in (36 pt) margins, 1 copy, job name
    /// `"Document"`, showing the native print dialog.
    public init() {
        _jobName = RunePrint.defaultJobName
        _orientation = .portrait
        _paperSize = .letter
        _margins = PrintMargins()
        _copies = 1
        _showDialog = true
    }

    /// Sets the spooler job name / document title. Control characters are stripped and blank names
    /// fall back to `RunePrint.defaultJobName`.
    public func jobName(_ name: String) -> PrintOptions {
        var copy = self
        var cleaned = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where scalar.properties.generalCategory != .control {
            cleaned.append(scalar)
        }
        let trimmed = RunePrint.trimWhitespace(String(cleaned))
        copy._jobName = trimmed.isEmpty ? RunePrint.defaultJobName : trimmed
        return copy
    }

    /// Sets the page orientation (`.portrait` or `.landscape`).
    public func orientation(_ orientation: PageOrientation) -> PrintOptions {
        var copy = self
        copy._orientation = orientation
        return copy
    }

    /// Sets the physical paper size (`PaperSize`).
    public func paperSize(_ paperSize: PaperSize) -> PrintOptions {
        var copy = self
        copy._paperSize = paperSize
        return copy
    }

    /// Sets page margins (`PrintMargins`).
    public func margins(_ margins: PrintMargins) -> PrintOptions {
        var copy = self
        copy._margins = margins
        return copy
    }

    /// Sets the requested copy count, clamped to `1...RunePrint.maxCopies`.
    public func copies(_ copies: UInt32) -> PrintOptions {
        var copy = self
        copy._copies = Swift.min(Swift.max(copies, 1), RunePrint.maxCopies)
        return copy
    }

    /// Controls whether the platform print dialog is shown (`true`, default) or the job is sent
    /// directly to the default printer where supported (`false`).
    public func showDialog(_ showDialog: Bool) -> PrintOptions {
        var copy = self
        copy._showDialog = showDialog
        return copy
    }

    /// Configured job name.
    public var jobNameStr: String { _jobName }

    /// Configured page orientation.
    public var pageOrientation: PageOrientation { _orientation }

    /// Configured paper size.
    public var pagePaperSize: PaperSize { _paperSize }

    /// Configured page margins (unclamped).
    public var pageMargins: PrintMargins { _margins }

    /// Configured copy count (always in `1...RunePrint.maxCopies`).
    public var copyCount: UInt32 { _copies }

    /// Whether the native print dialog should be presented.
    public var showsDialog: Bool { _showDialog }

    /// Effective `(width_pt, height_pt)` in PostScript points after applying orientation.
    public func effectivePagePoints() -> (Float, Float) {
        _paperSize.points(_orientation)
    }

    /// Clamped printable rectangle `(x_pt, y_pt, width_pt, height_pt)` in PDF bottom-left
    /// coordinates.
    public func printableRectPoints() -> (Float, Float, Float, Float) {
        let (pageW, pageH) = effectivePagePoints()
        let m = _margins.clamped(pageW: pageW, pageH: pageH)
        let availW = Swift.max(pageW - m.leftPt - m.rightPt, 1.0)
        let availH = Swift.max(pageH - m.topPt - m.bottomPt, 1.0)
        return (m.leftPt, m.bottomPt, availW, availH)
    }
}

extension RunePrint {
    /// Rust `str::trim`: strips leading/trailing Unicode `White_Space` scalars.
    static func trimWhitespace(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end && scalars[start].properties.isWhitespace { start += 1 }
        while end > start && scalars[end - 1].properties.isWhitespace { end -= 1 }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }
}

/// One validated RGBA8 raster page (top-down rows, straight-alpha sRGB, `width * height * 4`
/// bytes) (`print::PrintPage`).
public struct PrintPage: Sendable, Hashable {
    /// Page width in pixels.
    public let width: UInt32
    /// Page height in pixels.
    public let height: UInt32
    /// Tightly packed top-down straight-alpha sRGB RGBA8 bytes.
    public let rgba: [UInt8]

    private init(validatedWidth width: UInt32, height: UInt32, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    /// Creates a page from raw straight-alpha sRGB RGBA8 pixels (top row first).
    public static func fromRGBA(width: UInt32, height: UInt32, rgba: [UInt8]) -> Result<PrintPage, PrintError> {
        if width == 0 || height == 0 {
            return .failure(.invalid("print page dimensions must be non-zero"))
        }
        let (pixels, of1) = Int(width).multipliedReportingOverflow(by: Int(height))
        let (expected, of2) = pixels.multipliedReportingOverflow(by: 4)
        if of1 || of2 {
            return .failure(.invalid("print page dimensions overflow"))
        }
        if rgba.count != expected {
            return .failure(.invalid(
                "print page RGBA length \(rgba.count) does not match \(width)x\(height)x4 (\(expected))"
            ))
        }
        return .success(PrintPage(validatedWidth: width, height: height, rgba: rgba))
    }

    /// Snapshots a `Pixels` handle as a printable RGBA8 page.
    public static func fromPixels(_ pixels: Pixels) -> Result<PrintPage, PrintError> {
        guard let (width, height, rgba) = pixels.toRGBA() else {
            return .failure(.invalid("print page Pixels handle is empty"))
        }
        return fromRGBA(width: width, height: height, rgba: rgba)
    }

    /// Throwing convenience for `fromRGBA` (`PrintPage::from_rgba`).
    public init(width: UInt32, height: UInt32, rgba: [UInt8]) throws(PrintError) {
        self = try PrintPage.fromRGBA(width: width, height: height, rgba: rgba).get()
    }

    /// Throwing convenience for `fromPixels` (`TryFrom<&Pixels> for PrintPage`).
    public init(_ pixels: Pixels) throws(PrintError) {
        self = try PrintPage.fromPixels(pixels).get()
    }
}

/// Content to print in a `PrintJob` (`print::PrintSource`).
public enum PrintSource: Sendable {
    /// A single Rune `Pixels` image handle.
    case pixels(Pixels)
    /// One or more Rune `Pixels` image handles, printed one per page.
    case pages([Pixels])
    /// One or more validated RGBA8 raster pages, printed one per page.
    case rasterPages([PrintPage])
    /// A pre-built PDF document (must begin with `%PDF-`).
    case pdf([UInt8])
    /// An HTML document or fragment string.
    case html(String)
}

/// Non-error outcome of executing a `PrintJob` (`print::PrintOutcome`).
public enum PrintOutcome: Sendable, Hashable {
    /// The job was submitted to the platform print dialog / spooler.
    case submitted
    /// The user dismissed or cancelled the native print dialog without printing.
    case cancelled
    /// Printing is unavailable in this environment (for example headless runs, tests, Android, iOS,
    /// off-main-thread macOS, or Linux without `lp` / `lpr`), or this source kind is unsupported on
    /// this platform.
    case unsupported

    /// Returns `true` if the print job was submitted.
    public var isSubmitted: Bool { self == .submitted }
    /// Returns `true` if the user cancelled the print dialog.
    public var isCancelled: Bool { self == .cancelled }
    /// Returns `true` if printing was unsupported in the current environment.
    public var isUnsupported: Bool { self == .unsupported }
}

/// Why a print request failed validation or OS execution (`print::PrintError`).
public enum PrintError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The input document, page list, or pixel buffer was invalid.
    case invalid(String)
    /// The requested operation (for example `PrintJob.toPDF()` on an HTML source) is not supported.
    case unsupported
    /// The operating system print subsystem reported an error.
    case failed(String)

    public var description: String {
        switch self {
        case let .invalid(why): return "invalid print input: \(why)"
        case .unsupported: return "printing is unsupported for this source or platform"
        case let .failed(why): return "print failed: \(why)"
        }
    }
}

/// Result type returned by `PrintJob.print()` and the convenience print functions
/// (`print::PrintResult`).
public typealias PrintResult = Result<PrintOutcome, PrintError>

/// Validated, normalized content ready for a platform print backend (`print::PreparedSource`).
enum PreparedPrintSource: Sendable {
    case pdf([UInt8])
    case pages([PrintPage])
    case html(String)
}

/// Builder for a cross-platform print job (`print::PrintJob`).
///
/// ```swift
/// let outcome = PrintJob.pdf(pdfBytes)
///     .jobName("Recovery Codes")
///     .paperSize(.letter)
///     .orientation(.portrait)
///     .margins(.uniform(36))
///     .print()
/// ```
public struct PrintJob: Sendable {
    /// Configured `PrintSource`.
    public let source: PrintSource
    private var _options: PrintOptions

    /// Creates a print job from any `PrintSource`.
    public init(_ source: PrintSource) {
        self.source = source
        self._options = PrintOptions()
    }

    /// Creates a print job from pre-built PDF bytes.
    public static func pdf(_ pdfBytes: [UInt8]) -> PrintJob { PrintJob(.pdf(pdfBytes)) }

    /// Creates a single-page print job from a `Pixels` handle.
    public static func pixels(_ pixels: Pixels) -> PrintJob { PrintJob(.pixels(pixels)) }

    /// Creates a multi-page print job from `Pixels` handles (one per page).
    public static func pages(_ pages: [Pixels]) -> PrintJob { PrintJob(.pages(pages)) }

    /// Creates a multi-page print job from validated `PrintPage` buffers.
    public static func rasterPages(_ pages: [PrintPage]) -> PrintJob { PrintJob(.rasterPages(pages)) }

    /// Creates a print job from an HTML document or fragment.
    public static func html(_ html: String) -> PrintJob { PrintJob(.html(html)) }

    /// Replaces the job's `PrintOptions`.
    public func options(_ options: PrintOptions) -> PrintJob {
        var copy = self
        copy._options = options
        return copy
    }

    /// Sets the job name / document title.
    public func jobName(_ name: String) -> PrintJob { options(_options.jobName(name)) }

    /// Sets the page orientation.
    public func orientation(_ orientation: PageOrientation) -> PrintJob {
        options(_options.orientation(orientation))
    }

    /// Sets the physical paper size.
    public func paperSize(_ paperSize: PaperSize) -> PrintJob { options(_options.paperSize(paperSize)) }

    /// Sets the page margins.
    public func margins(_ margins: PrintMargins) -> PrintJob { options(_options.margins(margins)) }

    /// Sets the copy count (clamped to `1...RunePrint.maxCopies`).
    public func copies(_ copies: UInt32) -> PrintJob { options(_options.copies(copies)) }

    /// Controls whether the platform print dialog is displayed.
    public func showDialog(_ showDialog: Bool) -> PrintJob { options(_options.showDialog(showDialog)) }

    /// Configured `PrintOptions`.
    public var printOptions: PrintOptions { _options }

    /// Validates the job's source and produces a PDF 1.4 byte vector.
    ///
    /// - `.pdf`: validates the `%PDF-` header and returns a copy of the bytes.
    /// - `.pixels`, `.pages`, `.rasterPages`: encodes all pages into a multi-page PDF 1.4 document
    ///   honoring `printOptions`.
    /// - `.html`: returns `.failure(.unsupported)`.
    public func toPDF() -> Result<[UInt8], PrintError> {
        switch prepare() {
        case let .failure(error): return .failure(error)
        case let .success(.pdf(bytes)): return .success(bytes)
        case let .success(.pages(pages)): return encodePagesToPDF(pages, options: _options)
        case .success(.html): return .failure(.unsupported)
        }
    }

    /// Validates the job and submits it to the platform print dialog / spooler.
    ///
    /// Input validation always runs first so malformed inputs return `.failure(.invalid(_))` even in
    /// headless/test runs. In headless mode and tests, valid jobs return `.success(.unsupported)`
    /// without touching OS printing APIs.
    public func print() -> PrintResult {
        let prepared: PreparedPrintSource
        switch prepare() {
        case let .failure(error): return .failure(error)
        case let .success(value): prepared = value
        }
        if OffscreenScope.dialogsSuppressed || RunePrint.headless() {
            return .success(.unsupported)
        }
        return RunePrint.System.print(prepared, options: _options)
    }

    func prepare() -> Result<PreparedPrintSource, PrintError> {
        switch source {
        case let .pdf(bytes):
            if case let .failure(error) = RunePrint.PDF.validatePDF(bytes) { return .failure(error) }
            return .success(.pdf(bytes))
        case let .pixels(pixels):
            return PrintPage.fromPixels(pixels).map { .pages([$0]) }
        case let .pages(pages):
            if pages.isEmpty {
                return .failure(.invalid("print job has no pages"))
            }
            var out: [PrintPage] = []
            out.reserveCapacity(pages.count)
            for (i, pixels) in pages.enumerated() {
                switch PrintPage.fromPixels(pixels) {
                case let .success(page): out.append(page)
                case let .failure(.invalid(msg)): return .failure(.invalid("page \(i + 1): \(msg)"))
                case let .failure(other): return .failure(other)
                }
            }
            return .success(.pages(out))
        case let .rasterPages(pages):
            if pages.isEmpty {
                return .failure(.invalid("print job has no pages"))
            }
            return .success(.pages(pages))
        case let .html(html):
            if RunePrint.trimWhitespace(html).isEmpty {
                return .failure(.invalid("HTML print document is empty"))
            }
            return .success(.html(html))
        }
    }
}

/// Reports whether native printing is available in the current environment (`print_supported`).
///
/// Always returns `false` in headless/test runs and on Android and iOS.
public func printSupported() -> Bool {
    if RunePrint.headless() {
        return false
    }
    return RunePrint.System.isSupported()
}

/// Convenience helper: prints pre-built PDF bytes with `options` (`print_pdf`).
public func printPDF(_ pdfBytes: [UInt8], options: PrintOptions) -> PrintResult {
    PrintJob.pdf(pdfBytes).options(options).print()
}

/// Convenience helper: prints a single `Pixels` image handle with `options` (`print_pixels`).
public func printPixels(_ pixels: Pixels, options: PrintOptions) -> PrintResult {
    PrintJob.pixels(pixels).options(options).print()
}

/// Convenience helper: prints one or more `Pixels` pages with `options` (`print_pages`).
public func printPages(_ pages: [Pixels], options: PrintOptions) -> PrintResult {
    PrintJob.pages(pages).options(options).print()
}

/// Encodes one or more `PrintPage` raster images into a self-contained multi-page PDF 1.4 document
/// using exact PostScript point page sizes and margins from `options` (`encode_pages_to_pdf`).
public func encodePagesToPDF(_ pages: [PrintPage], options: PrintOptions) -> Result<[UInt8], PrintError> {
    RunePrint.PDF.encodePages(pages, options: options)
}

// MARK: - Headless detection + platform dispatch

extension RunePrint {
    /// Process-wide `--snap` / `--script` / tooling headless flag, parsed once (`tooling::is_headless`).
    private static let processHeadless: Bool = ToolingProcessArgs.isHeadless()

    /// Upstream `cfg!(test)`: true under `swift test` (XCTest or swift-testing hosts).
    static func runningUnderTests(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["SWIFTPM_TEST_RUN"] != nil {
            return true
        }
        #if canImport(ObjectiveC)
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        #endif
        let name = ProcessInfo.processInfo.processName.lowercased()
        if name.contains("xctest") || name.contains("packagetests") || name.contains("swiftpm-testing-helper") {
            return true
        }
        return false
    }

    /// `print::headless`: tests, headless credential runtime, published headless run, or
    /// `--snap`-style tooling args all suppress native print UI.
    static func headless() -> Bool {
        runningUnderTests()
            || Credentials.isHeadlessRuntimeNoted
            || HeadlessRun.current != nil
            || processHeadless
    }

    /// Native backend selection (`use macos::live as system` etc.).
    enum System {
        static func isSupported() -> Bool {
            #if os(macOS) && canImport(AppKit)
            return RunePrint.MacOS.Live.isSupported()
            #elseif os(Windows)
            return RunePrint.Windows.Live.isSupported()
            #elseif os(Linux)
            return RunePrint.Linux.Live.isSupported()
            #elseif os(WASI)
            return WebPrint.sink != nil
            #else
            return false
            #endif
        }

        static func print(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            #if os(macOS) && canImport(AppKit)
            return RunePrint.MacOS.Live.print(source, options: options)
            #elseif os(Windows)
            return RunePrint.Windows.Live.print(source, options: options)
            #elseif os(Linux)
            return RunePrint.Linux.Live.print(source, options: options)
            #elseif os(WASI)
            return WebPrint.submit(source, options: options)
            #else
            _ = source
            _ = options
            return .success(.unsupported)
            #endif
        }
    }
}
