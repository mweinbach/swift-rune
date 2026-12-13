import Foundation

/// Intent validation is independent of JNI. An untrusted name is metadata,
/// never a path. Only content providers produce file handles.
public enum AndroidIncomingShare {
    public static let actionSend = "android.intent.action.SEND"
    public static let actionSendMultiple = "android.intent.action.SEND_MULTIPLE"
    public static let maxTextLength = 4 * 1024 * 1024
    public static let maxSubjectLength = 4096
    public static let maxMIMELength = 256
    public static let maxFiles = 256

    public struct File: Decodable, Sendable, Equatable {
        public let uri: String
        public let name: String
        public let mime: String?
        public let size: UInt64?
        public init(uri: String, name: String = "", mime: String? = nil, size: UInt64? = nil) {
            self.uri = uri
            self.name = name
            self.mime = mime
            self.size = size
        }
    }

    public struct Validated: Sendable, Equatable {
        public let text: String?
        public let subject: String?
        public let html: String?
        public let mime: String?
        public let files: [File]

        public func build(_ make: (File) -> RuneFileHandle) -> SharedContent {
            SharedContent(text: text, subject: subject, html: html, files: files.map(make), mime: mime)
        }
    }

    public static func sanitizeSharedURI(_ value: String) -> String? {
        guard let clean = IOSLinks.sanitizeIncomingURL(value), clean.utf8.count > 10,
              String(decoding: clean.utf8.prefix(10), as: UTF8.self).lowercased() == "content://",
              clean.utf8.dropFirst(10).first != 47 else { return nil }
        return clean
    }

    public static func sanitizeMIME(_ value: String) -> String? {
        guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard trimmed.utf8.count <= maxMIMELength,
              !trimmed.unicodeScalars.contains(where: { $0.properties.isWhitespace }) else { return nil }
        let parts = trimmed.utf8.split(separator: 47, omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty ? trimmed : nil
    }

    public static func sanitizeText(_ value: String, maxLength: Int) -> String? {
        guard !value.isEmpty, value.utf8.count <= maxLength, !value.utf8.contains(0) else { return nil }
        return value
    }

    public static func decodeUTF16Text(_ units: [UInt16], maxLength: Int) -> String? {
        guard !units.isEmpty, units.count <= maxLength,
              let text = String(validating: units, as: UTF16.self) else { return nil }
        return sanitizeText(text, maxLength: maxLength)
    }

    public static func sanitizeDisplayName(_ name: String, uri: String) -> String {
        func clean(_ raw: String) -> String? {
            let part = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last
            let scalars = (part ?? "").unicodeScalars.filter { $0.properties.generalCategory != .control }
            let value = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty || value == "." || value == ".." ? nil : value
        }
        if let value = clean(name) { return value }
        let path = uri.prefix { $0 != "?" && $0 != "#" }
        let tail = path.split { $0 == "/" || $0 == ":" }.last
        return tail.flatMap { clean(String($0)) } ?? "document"
    }

    public static func extract(
        source: AndroidLinks.IntentSource, action: String?, flags: UInt32 = 0, text: String? = nil,
        subject: String? = nil, html: String? = nil, mime: String? = nil, files: [File] = []
    ) -> Validated? {
        guard source != .create(recreated: true), flags & AndroidLinks.launchedFromHistory == 0,
              action == actionSend || action == actionSendMultiple else { return nil }
        let text = text.flatMap { sanitizeText($0, maxLength: maxTextLength) }
        let subject = subject.flatMap { sanitizeText($0, maxLength: maxSubjectLength) }
        let html = html.flatMap { sanitizeText($0, maxLength: maxTextLength) }
        var checked: [File] = []
        var seen: Set<[UInt8]> = []
        for entry in files {
            if checked.count >= maxFiles { break }
            guard let uri = sanitizeSharedURI(entry.uri), seen.insert(Array(uri.utf8)).inserted else { continue }
            checked.append(File(uri: uri, name: sanitizeDisplayName(entry.name, uri: uri),
                                mime: entry.mime.flatMap(sanitizeMIME), size: entry.size))
        }
        guard text != nil || subject != nil || html != nil || !checked.isEmpty else { return nil }
        return Validated(text: text, subject: subject, html: html, mime: mime.flatMap(sanitizeMIME), files: checked)
    }
}

extension AndroidLinks {
    private struct ShareIntent: Decodable {
        let action: String
        let flags: Int32
        let created: Bool
        let recreated: Bool
        let text: String?
        let subject: String?
        let html: String?
        let mime: String?
        let files: [AndroidIncomingShare.File]
    }

    private struct SharedDocument: FileHandleProvider {
        let source: any FileHandleProvider
        let mime: String?
        let size: UInt64?
        func readData() throws -> Data { try source.readData() }
        func readRange(offset: UInt64, length: Int) throws -> Data {
            try source.readRange(offset: offset, length: length)
        }
        func writeData(_ data: Data) throws {
            throw FileDialogError("shared Android document handle is read-only")
        }
    }

    func receiveShare(_ data: Data, makeProvider: ((String) -> any FileHandleProvider)? = AndroidPicker.platformProvider) -> Bool {
        guard let intent = try? JSONDecoder().decode(ShareIntent.self, from: data),
              let share = AndroidIncomingShare.extract(
                source: intent.created ? .create(recreated: intent.recreated) : .newIntent,
                action: intent.action, flags: UInt32(bitPattern: intent.flags), text: intent.text,
                subject: intent.subject, html: intent.html, mime: intent.mime, files: intent.files) else { return false }
        var content = SharedContent(text: share.text, subject: share.subject, html: share.html, mime: share.mime)
        if let makeProvider {
            content.files = share.files.map { file in
                .fromProvider(name: file.name, provider: SharedDocument(source: makeProvider(file.uri),
                                                                         mime: file.mime, size: file.size))
            }
        }
        return shares.tryReceive(content)
    }
}
