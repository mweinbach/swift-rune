import Foundation

/// Browser printing (upstream `26e7915b1`, `print/web.rs` + `platform/web/platform.js`): print
/// jobs queue on the web host and the page drains them (`rune_web_print`) into a hidden
/// `<iframe>` that calls `window.print()` (`rune-web-print.mjs`).
public enum WebPrint {
    /// Page margins in PostScript points (`PrintMargins`).
    public struct Margins: Sendable, Equatable {
        public var top: Float
        public var right: Float
        public var bottom: Float
        public var left: Float

        public init(top: Float, right: Float, bottom: Float, left: Float) {
            self.top = top
            self.right = right
            self.bottom = bottom
            self.left = left
        }

        public static func uniform(_ pt: Float) -> Margins { Margins(top: pt, right: pt, bottom: pt, left: pt) }

        /// Scales opposing margins down so at least one point of the page stays printable
        /// (`PrintMargins::clamped`).
        public func clamped(pageWidth: Float, pageHeight: Float) -> Margins {
            let maxX = max(pageWidth - 1, 0)
            let maxY = max(pageHeight - 1, 0)
            var out = self
            let horiz = left + right
            if horiz > maxX && horiz > 0 {
                let scale = maxX / horiz
                out.left = left * scale
                out.right = right * scale
            }
            let vert = top + bottom
            if vert > maxY && vert > 0 {
                let scale = maxY / vert
                out.top = top * scale
                out.bottom = bottom * scale
            }
            return out
        }
    }

    private static func pt(_ v: Float) -> String { String(format: "%.2f", Double(v)) }

    /// The `@page` + print-layout stylesheet for a page size and (clamped) margins
    /// (`build_page_css`).
    public static func pageCSS(pageWidth w: Float, pageHeight h: Float, margins: Margins) -> String {
        let m = margins.clamped(pageWidth: w, pageHeight: h)
        return "@page { size: \(pt(w))pt \(pt(h))pt; margin: \(pt(m.top))pt \(pt(m.right))pt \(pt(m.bottom))pt \(pt(m.left))pt; }\n"
            + "html, body { margin: 0; padding: 0; background: #fff; }\n"
            + ".rune-print-page { width: 100%; height: 100vh; display: flex; align-items: center; justify-content: center; page-break-after: always; break-after: page; }\n"
            + ".rune-print-page:last-child { page-break-after: auto; break-after: auto; }\n"
            + ".rune-print-page img { max-width: 100%; max-height: 100%; object-fit: contain; display: block; }"
    }

    /// Escapes HTML text content, e.g. a `<title>` (`escape_html`).
    public static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Wraps an HTML document or fragment with the print stylesheet and job title
    /// (`build_html_document`): a document gets the `<style>` before `</head>` (or ahead of
    /// `<html>`); a fragment becomes a full document titled with the job name.
    public static func htmlDocument(_ html: String, css: String, jobName: String) -> String {
        let styleTag = "<style data-rune-print>\(css)</style>"
        // ASCII-only lowering keeps byte offsets aligned with `html` (`to_ascii_lowercase`).
        let lowerBytes = html.utf8.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }
        let lower = String(decoding: lowerBytes, as: UTF8.self)
        if let offset = Self.byteOffset(of: Array("</head>".utf8), in: lowerBytes) {
            let split = html.utf8.index(html.startIndex, offsetBy: offset)
            return String(html[..<split]) + styleTag + String(html[split...])
        }
        if lower.contains("<html") {
            return styleTag + html
        }
        let title = escapeHTML(jobName)
        return "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(title)</title>\(styleTag)</head><body>\(html)</body></html>"
    }

    /// One rasterized RGBA page.
    private static func byteOffset(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] {
            if Array(haystack[start..<(start + needle.count)]) == needle { return start }
        }
        return nil
    }

    /// One rasterized RGBA page.
    public struct Page: Sendable, Equatable {
        public var width: UInt32
        public var height: UInt32
        public var rgba: Data
        public init(width: UInt32, height: UInt32, rgba: Data) {
            self.width = width
            self.height = height
            self.rgba = rgba
        }
    }

    /// A job for the page's print bridge (`PreparedSource`).
    public enum Job: Sendable, Equatable {
        case pdf(Data, title: String)
        case html(String)
        case pages([Page], css: String, title: String)
    }

    struct WireJob: Encodable {
        struct WirePage: Encodable { var width: UInt32; var height: UInt32; var rgba: String }
        var kind: String
        var pdf: String?
        var html: String?
        var pages: [WirePage]?
        var css: String?
        var title: String?
    }

    static func wire(_ job: Job) -> WireJob {
        switch job {
        case let .pdf(bytes, title):
            return WireJob(kind: "pdf", pdf: bytes.base64EncodedString(), title: title)
        case let .html(html):
            return WireJob(kind: "html", html: html)
        case let .pages(pages, css, title):
            return WireJob(kind: "pages",
                           pages: pages.map { .init(width: $0.width, height: $0.height, rgba: $0.rgba.base64EncodedString()) },
                           css: css, title: escapeHTML(title))
        }
    }

    /// The JSON array the page drains, or `nil` when nothing is queued.
    public static func encode(_ jobs: [Job]) -> Data? {
        guard !jobs.isEmpty else { return nil }
        return try? JSONEncoder().encode(jobs.map(wire))
    }

    /// The active page's print queue (`WebAppHost.installPrintSink`); `nil` reports unsupported.
    nonisolated(unsafe) static var sink: (@MainActor (PreparedPrintSource, PrintOptions) -> PrintResult)?

    /// `RunePrint.System.print` on WASI: hands the prepared job to the active page.
    static func submit(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
        guard let sink else { return .success(.unsupported) }
        // The browser host is single-threaded: printing runs on the page's main actor.
        return MainActor.assumeIsolated { sink(source, options) }
    }

    /// Converts a prepared cross-platform job + `PrintOptions` (paper size, orientation, clamped
    /// margins, job name) into the page's print job (`print::web::live::print`).
    static func job(_ source: PreparedPrintSource, options: PrintOptions) -> Job {
        let (w, h) = options.effectivePagePoints()
        let css = pageCSS(pageWidth: w, pageHeight: h, margins: Margins(options.pageMargins))
        switch source {
        case let .pdf(bytes):
            return .pdf(Data(bytes), title: options.jobNameStr)
        case let .html(html):
            return .html(htmlDocument(html, css: css, jobName: options.jobNameStr))
        case let .pages(pages):
            return .pages(pages.map { Page(width: $0.width, height: $0.height, rgba: Data($0.rgba)) },
                          css: css, title: options.jobNameStr)
        }
    }
}

extension WebPrint.Margins {
    /// The cross-platform `PrintMargins` in points.
    public init(_ margins: PrintMargins) {
        self.init(top: margins.topPt, right: margins.rightPt, bottom: margins.bottomPt, left: margins.leftPt)
    }
}

extension WebAppHost {
    /// Prints a validated `PrintJob` through the page (`print::web::live::print`): PDFs go to the
    /// iframe as-is, HTML is wrapped with the `@page` stylesheet, raster pages become `<img>`
    /// pages. Returns `.submitted` once queued.
    @discardableResult
    public func submitPrint(_ job: PrintJob) -> PrintResult {
        switch job.prepare() {
        case let .failure(error): return .failure(error)
        case let .success(source):
            enqueuePrint(WebPrint.job(source, options: job.printOptions))
            return .success(.submitted)
        }
    }

    /// Installs this host as the destination for `PrintJob.print()` / `printPDF` and friends on
    /// web (`RunePrint.System` routes there on WASI).
    public func installPrintSink() {
        WebPrint.sink = { [weak self] source, options in
            guard let self else { return .success(.unsupported) }
            self.enqueuePrint(WebPrint.job(source, options: options))
            return .success(.submitted)
        }
    }

    /// Queues a print job for the page and asks for a frame so it is drained promptly.
    public func enqueuePrint(_ job: WebPrint.Job) {
        printJobs.append(job)
        runtime.waker.wake()
    }

    /// Prints an HTML document or fragment wrapped with the `@page` stylesheet.
    public func printHTML(_ html: String, pageWidth: Float, pageHeight: Float, margins: WebPrint.Margins, jobName: String) {
        let css = WebPrint.pageCSS(pageWidth: pageWidth, pageHeight: pageHeight, margins: margins)
        enqueuePrint(.html(WebPrint.htmlDocument(html, css: css, jobName: jobName)))
    }

    /// Drains queued jobs as JSON for `rune_web_print`.
    public func takePrintJobsJSON() -> Data? {
        defer { printJobs.removeAll() }
        return WebPrint.encode(printJobs)
    }
}
