import Foundation

extension SharedContent: Equatable {
    // Comparing reports must never open files, prompt a document provider or
    // start a network transfer. Script-supplied byte arrays are already local.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.text == rhs.text, lhs.subject == rhs.subject, lhs.html == rhs.html,
              lhs.mime == rhs.mime, lhs.files.count == rhs.files.count else { return false }
        func memory(_ handle: RuneFileHandle) -> MemoryFileHandleProvider? {
            let base = (handle.provider as? MimeTaggedFileHandleProvider)?.base ?? handle.provider
            return base as? MemoryFileHandleProvider
        }
        return zip(lhs.files, rhs.files).allSatisfy { left, right in
            guard left.name == right.name, left.path == right.path, left.mime == right.mime else { return false }
            switch (memory(left), memory(right)) {
            case let (.some(a), .some(b)): return a === b || (try? a.readData()) == (try? b.readData())
            case (nil, nil): return true
            default: return false
            }
        }
    }
}

extension HeadlessRunner {
    static func parseShare(_ raw: Any) throws -> SharedContent {
        if let text = raw as? String {
            guard !text.isEmpty else { throw ToolingError.invalidArgument("share text string must be non-empty") }
            return .init(text: text)
        }
        guard let object = raw as? [String: Any] else {
            throw ToolingError.invalidArgument("share must be a non-empty string or a JSON object")
        }
        for key in object.keys.sorted() where !["text", "subject", "html", "mime", "files"].contains(key) {
            throw ToolingError.invalidArgument("unknown share key \(key.debugDescription); expected text, subject, html, mime, or files")
        }
        func string(_ key: String) throws -> String? {
            guard let value = object[key], !(value is NSNull) else { return nil }
            guard let text = value as? String else {
                throw ToolingError.invalidArgument("share.\(key) must be a string")
            }
            return text
        }
        var files = [RuneFileHandle]()
        if let value = object["files"], !(value is NSNull) {
            guard let entries = value as? [Any] else {
                throw ToolingError.invalidArgument("share.files must be an array")
            }
            files = try entries.map(parseShareFile)
        }
        let content = try SharedContent(
            text: string("text"), subject: string("subject"), html: string("html"), files: files, mime: string("mime")
        )
        guard !content.isEmpty else {
            throw ToolingError.invalidArgument("share must include at least one of text, subject, html, or files")
        }
        return content
    }

    private static func parseShareFile(_ entry: Any) throws -> RuneFileHandle {
        if let path = entry as? String {
            guard !path.isEmpty else {
                throw ToolingError.invalidArgument("share.files path entries must be non-empty strings")
            }
            let name = URL(fileURLWithPath: path).lastPathComponent
            return RuneFileHandle(name: name.isEmpty ? path : name, path: path)
        }
        guard let file = entry as? [String: Any] else {
            throw ToolingError.invalidArgument("share.files entries must be path strings or {name, bytes|text, mime?} objects")
        }
        for key in file.keys.sorted() where !["name", "bytes", "text", "mime"].contains(key) {
            throw ToolingError.invalidArgument("unknown share.files entry key \(key.debugDescription)")
        }
        guard let name = file["name"] as? String, !name.isEmpty else {
            throw ToolingError.invalidArgument("share.files object entries need a non-empty \"name\" string")
        }
        var bytes = Data()
        if let raw = file["bytes"] {
            guard file["text"] == nil else {
                throw ToolingError.invalidArgument("share.files object entry cannot set both \"bytes\" and \"text\"")
            }
            guard let input = raw as? [Any] else {
                throw ToolingError.invalidArgument("share.files.bytes must be an array of byte integers")
            }
            bytes.reserveCapacity(input.count)
            for item in input {
                guard let number = item as? NSNumber, !isJSONBool(item),
                      let byte = UInt8(number.stringValue) else {
                    throw ToolingError.invalidArgument("share.files.bytes entries must be byte integers 0..=255")
                }
                bytes.append(byte)
            }
        } else if let raw = file["text"] {
            guard let text = raw as? String else {
                throw ToolingError.invalidArgument("share.files.text must be a string")
            }
            bytes = Data(text.utf8)
        }
        let fileHandle = RuneFileHandle.fromBytes(name: name, bytes: bytes)
        guard let mime = file["mime"], !(mime is NSNull) else { return fileHandle }
        guard let value = mime as? String else {
            throw ToolingError.invalidArgument("share.files.mime must be a string")
        }
        return value.isEmpty ? fileHandle : fileHandle.withMime(value)
    }
}
