import Foundation

/// Standard forms returned by a backend before validating untrusted payloads.
/// A nil text and an empty text have different paste semantics.
public struct ClipboardReadForms: Sendable {
    public var text: String?
    public var html: String?
    public var rtf: String?
    public var png: Data?
    public var image: ClipboardImage?
    public var files: [URL]
    public var url: String?
    public var urlTitle: String?
    public var offeredTypes: [String]

    public init(text: String? = nil, html: String? = nil, rtf: String? = nil,
                png: Data? = nil, image: ClipboardImage? = nil, files: [URL] = [],
                url: String? = nil, urlTitle: String? = nil, offeredTypes: [String] = []) {
        self.text = text
        self.html = html
        self.rtf = rtf
        self.png = png
        self.image = image
        self.files = files
        self.url = url
        self.urlTitle = urlTitle
        self.offeredTypes = offeredTypes
    }
}

extension ClipboardContent {
    public static func fromReadForms(_ forms: ClipboardReadForms) -> Self? {
        func bounded(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.utf8.count <= ClipboardHTMLSanitizer.maxInputBytes else { return nil }
            return value
        }
        let image = forms.image ?? forms.png.flatMap(ClipboardImage.fromPNG)
        var content = Self(forms.text ?? "", html: bounded(forms.html), rtf: bounded(forms.rtf),
                           image: image, files: forms.files)
        if let url = forms.url {
            content = content.addingURL(url, title: forms.urlTitle, textFallback: false)
        }
        if forms.text == nil && !content.isRich {
            guard !forms.offeredTypes.isEmpty else { return nil }
            content.offeredOnly = true
        }
        content.offeredTypes = forms.offeredTypes
        return content
    }

    /// Reads only forms advertised for this paste. A legacy X11 owner that
    /// rejects TARGETS is probed for plain text alone.
    static func assembleOfferedContent(
        _ offered: [String], all: Bool, read: (_ requested: String, _ matched: String) -> Data?
    ) -> Self? {
        func bytes(_ mime: String) -> Data? {
            ClipboardMIME.match(offered, mime).flatMap { read(mime, $0) }
        }
        func text(_ data: Data) -> String? { String(data: data, encoding: .utf8) }
        var forms = ClipboardReadForms(offeredTypes: all ? offered : [])
        if offered.isEmpty {
            for probe in ["UTF8_STRING", ClipboardMIME.textUTF8, ClipboardMIME.textPlain] {
                if let plain = read(probe, probe).flatMap(text) { forms.text = plain; break }
            }
        } else {
            forms.text = bytes(ClipboardMIME.textUTF8).flatMap(text)
            forms.html = bytes(ClipboardMIME.html).flatMap(text)
            if all {
                forms.png = bytes(ClipboardMIME.png)
                if let uris = bytes(ClipboardMIME.uriList) {
                    forms.files = ClipboardURIList.parseFileURLs(uris)
                    forms.url = ClipboardURIList.parseFirstURL(uris)
                }
            }
        }
        return Self.fromReadForms(forms)
    }

    public func withHTML(_ html: String) -> Self {
        var copy = self
        copy.html = html
        return copy
    }

    public func withRTF(_ rtf: String) -> Self {
        var copy = self
        copy.rtf = rtf
        return copy
    }

    public func withImage(_ image: ClipboardImage) -> Self {
        var copy = self
        copy.image = image
        return copy
    }

    public func withFiles(_ files: [URL]) -> Self {
        var copy = self
        copy.files.append(contentsOf: files)
        return copy
    }

    public func withWebFiles(_ files: [WebFile]) -> Self {
        var copy = self
        copy.webFiles.append(contentsOf: files)
        return copy
    }

    public func withOfferedTypes(_ types: [String]) -> Self {
        var copy = self
        copy.offeredTypes = types
        return copy
    }

    /// Returns just text, HTML and RTF. Clipboard provenance stays attached
    /// so the runtime can still verify rich-text pills.
    public func textForms() -> Self? {
        guard !offeredOnly || isRich else { return nil }
        var copy = self
        copy.image = nil
        copy.files = []
        copy.webFiles = []
        copy.url = nil
        copy.urlTitle = nil
        copy.customTypes = []
        return !isEmpty && copy.isEmpty ? nil : copy
    }
}
