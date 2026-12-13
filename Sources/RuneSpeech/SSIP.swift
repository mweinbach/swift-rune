#if os(Linux)
import Foundation

/// Speech Dispatcher protocol values independent of the socket state.
enum SSIP {
    static let maxMarks = 4096

    enum Endpoint: Sendable, Equatable {
        case unix(String)
        case tcp(String, UInt16)

        static func resolve(_ env: [String: String]) -> Self? {
            let trim = CharacterSet.whitespacesAndNewlines
            if let address = env["SPEECHD_ADDRESS"]?.trimmingCharacters(in: trim), !address.isEmpty {
                if address.hasPrefix("unix_socket:") {
                    let path = address.dropFirst("unix_socket:".count).trimmingCharacters(in: trim)
                    if !path.isEmpty { return .unix(path) }
                } else if address.hasPrefix("inet_socket:") {
                    let value = address.dropFirst("inet_socket:".count).trimmingCharacters(in: trim)
                    if let colon = value.lastIndex(of: ":"),
                       let port = UInt16(value[value.index(after: colon)...]) {
                        return .tcp(String(value[..<colon]), port)
                    }
                    if !value.isEmpty { return .tcp(value, 6560) }
                } else {
                    return .unix(address)
                }
            }
            for (key, suffix) in [("XDG_RUNTIME_DIR", "speech-dispatcher"), ("HOME", ".speech-dispatcher")] {
                guard var path = env[key]?.trimmingCharacters(in: trim), !path.isEmpty else { continue }
                while path.last == "/" { path.removeLast() }
                return .unix("\(path)/\(suffix)/speechd.sock")
            }
            return nil
        }
    }

    struct Message: Equatable {
        let code: Int
        let lines: [String]
        let message: String
        var ok: Bool { (200...299).contains(code) }
        var isEvent: Bool { (700...705).contains(code) }
        var id: UInt64? { lines.first.flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) } }

        func event(for id: UtteranceID) -> SpeechEvent? {
            switch code {
            case 700:
                guard lines.count > 2, let range = SSIP.wordMark(lines[2]) else { return nil }
                return .word(id: id, byteRange: range)
            case 701: return .started(id: id)
            case 702: return .finished(id: id)
            case 703: return .cancelled(id: id)
            case 704: return .paused(id: id)
            case 705: return .resumed(id: id)
            default: return nil
            }
        }
    }

    struct Parser {
        private var pending: Int?
        private var lines: [String] = []

        mutating func feed(_ line: String) -> Message? {
            // The three digits and separator must occupy exactly four ASCII bytes.
            let bytes = line.utf8
            let first = bytes.prefix(4)
            guard first.count == 4, first.prefix(3).allSatisfy({ (48...57).contains($0) }),
                  first.last == 45 || first.last == 32,
                  let code = Int(String(decoding: first.prefix(3), as: UTF8.self)) else { return nil }
            var tail = bytes.dropFirst(4)
            while tail.last == 13 || tail.last == 10 { tail = tail.dropLast() }
            let text = String(decoding: tail, as: UTF8.self)
            if code != pending { lines.removeAll() }
            if first.last == 45 {
                pending = code
                lines.append(text)
                return nil
            }
            let result = Message(code: code, lines: lines, message: text)
            pending = nil
            lines = []
            return result
        }
    }

    static func wordMark(_ mark: String) -> Range<Int>? {
        guard mark.first == "w", let split = mark.firstIndex(of: "_"),
              let start = Int(mark[..<split].dropFirst()), start >= 0,
              let end = Int(mark[mark.index(after: split)...]), start <= end else { return nil }
        return start..<end
    }

    /// Mark names contain original UTF-8 offsets even when XML escaping expands the data.
    static func ssml(_ text: String) -> String {
        let bytes = text.utf8
        var result = "<speak>"
        func append(_ range: Range<Int>) {
            let start = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
            let end = bytes.index(bytes.startIndex, offsetBy: range.upperBound)
            for scalar in text.unicodeScalars[start..<end] {
                switch scalar {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "'": result += "&apos;"
                case "\"": result += "&quot;"
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        var cursor = 0
        for _ in 0..<maxMarks {
            guard let word = SpeechOffsets.nextWord(in: text, after: cursor) else { break }
            append(cursor..<word.lowerBound)
            result += "<mark name=\"w\(word.lowerBound)_\(word.upperBound)\"/>"
            append(word)
            cursor = word.upperBound
        }
        append(cursor..<bytes.count)
        result += "</speak>"
        return result
    }

    static func dotStuff(_ payload: String) -> String {
        var out = ""
        for var line in payload.utf8.split(separator: 10, omittingEmptySubsequences: false) {
            if line.last == 13 { line = line.dropLast() }
            if line.first == 46 { out += "." }
            out += String(decoding: line, as: UTF8.self)
            out += "\r\n"
        }
        return out + ".\r\n"
    }

    static func voices(_ lines: [String]) -> [SpeechVoice] {
        lines.enumerated().compactMap { index, line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            let name = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let language = fields.count == 1 ? "" : fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = language.lowercased() == "none" ? "" : language.replacingOccurrences(of: "_", with: "-")
            return .init(id: name, name: name, language: tag, isDefault: index == 0)
        }
    }

    static func clean(_ value: String) -> String {
        String(value.unicodeScalars.filter { $0 != "\r" && $0 != "\n" && $0 != "\0" })
    }

    private static func percent(_ value: Float) -> Int {
        Int(max(-100, min(100, value.rounded())))
    }
    static func rate(_ value: Float) -> Int { percent(50 * log2(value)) }
    static func pitch(_ value: Float) -> Int { percent(100 * log2(value)) }
    static func volume(_ value: Float) -> Int { percent(value * 200 - 100) }
}
#endif
