// The application and the zero-import Mermaid guest never share linear memory.
// RW01 frames enclose a little-endian payload, independently of MD01/MD02 styles.
import Rune

enum MermaidWorkerWire {
    typealias Failure = MermaidWire.Failure
    static let maxInput = 256 * 1024
    static let maxOutput = 2 * 1024 * 1024
    static let maxMeasures = 512
    static let maxSpans = 256
    static let maxRounds = 8
    static let headerSize = 16

    struct Writer {
        private(set) var bytes: [UInt8]

        init(_ opcode: UInt8) {
            bytes = [opcode]
        }

        mutating func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func counted<C: Collection>(_ data: C) throws where C.Element == UInt8 {
            guard data.count <= maxInput - bytes.count - 4 else { throw Failure.limitExceeded }
            append(UInt32(data.count))
            bytes.append(contentsOf: data)
        }

        mutating func fence(_ id: FenceId) throws {
            guard let index = UInt64(exactly: id.index), let offset = UInt64(exactly: id.offset)
            else { throw Failure.invalidTag }
            append(id.document)
            append(index)
            append(offset)
        }
    }

    static func frame(_ payload: [UInt8], id: UInt32) throws -> [UInt8] {
        guard id != 0 else { throw Failure.invalidTag }
        guard payload.count <= maxInput else { throw Failure.limitExceeded }
        var bytes: [UInt8] = [82, 87, 48, 49, 1, 1, 0, 0]
        bytes.reserveCapacity(payload.count + headerSize)
        withUnsafeBytes(of: id.littleEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: payload)
        return bytes
    }

    static func payload(_ bytes: [UInt8], expected id: UInt32) throws -> [UInt8] {
        guard bytes.count >= headerSize else { throw Failure.truncated }
        guard bytes.count <= maxOutput + headerSize else { throw Failure.limitExceeded }
        guard bytes.starts(with: [82, 87, 48, 49, 1]) else { throw Failure.badMagic }
        guard bytes[5] == 2 || bytes[5] == 3, bytes[6] == 0, bytes[7] == 0, id != 0
        else { throw Failure.badKind }
        func word(_ at: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }
        guard word(8) == id, word(12) == UInt32(bytes.count - headerSize) else { throw Failure.invalidTag }
        guard bytes[5] == 2 else {
            if bytes.count == headerSize + 1, bytes.last == 1 { throw WorkerFailure.rejected }
            throw WorkerFailure.trapped
        }
        return Array(bytes.dropFirst(headerSize))
    }

    enum WorkerFailure: Error, Equatable { case rejected, trapped, measureLoop }

    static func supported(_ source: String, maxItems: Int) throws -> [UInt8] {
        var writer = Writer(5)
        writer.append(UInt32(clamping: maxItems))
        try writer.counted(source.utf8)
        return writer.bytes
    }

    static func forget(_ id: FenceId) throws -> [UInt8] {
        var writer = Writer(6)
        try writer.fence(id)
        return writer.bytes
    }

    static let clearCache: [UInt8] = [7]

    /// The font fingerprint includes app-specific family, variation and shaping settings
    /// absent from the guest's abbreviated font structure.
    struct Render {
        let source: String
        let options: [UInt8]
        let font: TextStyle
        let svg: Bool
        let flag: Bool
        let fence: FenceId?
        let reset: Bool
        var epoch: UInt64

        init(source: String, options: [UInt8], font: TextStyle, svg: Bool, flag: Bool,
             epoch: UInt64, fence: FenceId? = nil, reset: Bool = false) {
            self.source = source
            self.options = options
            self.font = font
            self.svg = svg
            self.flag = flag
            self.fence = fence
            self.reset = reset
            self.epoch = epoch
        }

        func encode(supplying answers: [[UInt8]] = []) throws -> [UInt8] {
            var writer = Writer(svg ? (answers.isEmpty ? 3 : 4) : (answers.isEmpty ? 1 : 2))
            var flags: UInt32 = flag ? 1 : 0
            if !svg, fence != nil { flags |= reset ? 12 : 4 }
            writer.append(flags)
            writer.append(epoch)
            var hasher = Hasher()
            hasher.combine(font)
            writer.append(UInt64(bitPattern: Int64(hasher.finalize())))
            if !svg {
                writer.append(fence == nil ? UInt8(0) : 1)
                if let fence { try writer.fence(fence) }
            }
            try writer.counted(source.utf8)
            try writer.counted(options)
            if answers.isEmpty { return writer.bytes }
            guard answers.count <= maxMeasures else { throw Failure.limitExceeded }
            writer.append(UInt32(answers.count))
            var data = writer.bytes
            for answer in answers {
                guard answer.count <= maxInput - data.count else { throw Failure.limitExceeded }
                data.append(contentsOf: answer)
            }
            return data
        }

        /// If the diagram and the answers cannot share one message, supply complete
        /// entries in bounded groups and replay the original render after the ACKs.
        func requests(supplying answers: [[UInt8]]) throws -> [[UInt8]] {
            if let single = try? encode(supplying: answers) { return [single] }
            let last = try encode()
            var result: [[UInt8]] = []
            var start = 0
            while start < answers.count {
                var count = 0, room = maxInput - 13
                while start + count < answers.count, count < maxMeasures, answers[start + count].count <= room {
                    room -= answers[start + count].count
                    count += 1
                }
                guard count > 0 else { throw Failure.limitExceeded }
                var writer = Writer(8)
                writer.append(epoch)
                writer.append(UInt32(count))
                var data = writer.bytes
                for answer in answers[start..<(start + count)] { data.append(contentsOf: answer) }
                result.append(data)
                start += count
            }
            result.append(last)
            return result
        }
    }

    enum Reply {
        case scene([UInt8]), svg([UInt8]), measures([Query]), supported(Bool), ack
    }

    static func decode(_ payload: [UInt8]) throws -> Reply {
        let reader = try MermaidWire.Reader(payload: payload, limit: maxOutput)
        let reply: Reply
        switch try reader.byte() {
        case 1: return .scene(Array(payload.dropFirst()))
        case 2:
            let n = try reader.count(maxMeasures)
            var queries: [Query] = []
            queries.reserveCapacity(n)
            for _ in 0..<n { queries.append(try Query(reader, payload: payload)) }
            reply = .measures(queries)
        case 3: return .svg(Array(payload.dropFirst()))
        case 4: reply = .supported(try reader.flag())
        case 5: reply = .ack
        default: throw Failure.invalidTag
        }
        try reader.finish()
        return reply
    }

    struct Query {
        enum Role: UInt8 { case plain, wrap, balanced, lines }

        /// Echo the original key verbatim, preserving float bits and font fingerprint.
        let key: ArraySlice<UInt8>
        let role: Role
        let text: String
        let size: Float
        let weight: Float
        let lineHeight: Float
        let italic: Bool
        let maxWidth: Float?
        let spans: [RichSpan]

        init(_ reader: MermaidWire.Reader, payload: [UInt8]) throws {
            let start = reader.cursor
            guard let role = try Role(rawValue: reader.byte()) else { throw Failure.invalidTag }
            let flags = try reader.byte()
            guard flags <= 3 else { throw Failure.invalidTag }
            self.role = role
            italic = flags & 1 != 0
            size = try reader.dimension(positive: true)
            weight = try reader.dimension()
            lineHeight = try reader.dimension()
            _ = try reader.word()
            _ = try reader.word()
            maxWidth = flags & 2 != 0 ? try reader.dimension() : nil
            text = try reader.string()
            let n = try Int(reader.byte()) | (Int(reader.byte()) << 8)
            guard n <= maxSpans else { throw Failure.limitExceeded }
            guard n == 0 || role != .lines else { throw Failure.invalidTag }
            var spans: [RichSpan] = []
            for _ in 0..<n {
                let lower = try reader.count(), upper = try reader.count()
                let size = try reader.dimension(positive: true)
                guard lower <= upper, upper <= text.utf8.count,
                      MermaidWire.isBoundary(lower, in: text), MermaidWire.isBoundary(upper, in: text)
                else { throw Failure.invalidCodeRange }
                spans.append(RichSpan(lower..<upper).mono().size(size))
            }
            self.spans = spans
            key = payload[start..<reader.cursor]
        }

        /// Reconstruct the guest's query in the active app font context.
        func answer(using base: TextStyle) throws -> [UInt8] {
            var font = base
            font.size = size
            font.weight = weight
            font.lineHeight = lineHeight > 0 ? lineHeight : nil
            font.italic = italic
            var bytes = Array(key)
            func word(_ value: UInt32) {
                withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
            }
            if role == .lines {
                let lines = TextMeasure.measureLines(text, style: font, maxWidth: maxWidth)
                guard lines.count <= MermaidWire.maxNodes else { throw Failure.limitExceeded }
                word(UInt32(lines.count))
                for (range, baseline) in lines {
                    guard baseline.isFinite, range.lowerBound >= 0, range.upperBound <= text.utf8.count,
                          MermaidWire.isBoundary(range.lowerBound, in: text),
                          MermaidWire.isBoundary(range.upperBound, in: text) else { throw Failure.invalidCodeRange }
                    word(UInt32(range.lowerBound))
                    word(UInt32(range.upperBound))
                    word(baseline.bitPattern)
                }
                return bytes
            }
            func measure(_ width: Float?) -> Vec2 {
                MermaidTextMeasurer.measure(text, spans: spans, font: font, maxWidth: width)
            }
            var answer = measure(role == .plain ? maxWidth : nil)
            let maxW = maxWidth ?? 200
            let wrapped = role != .plain && answer.x > maxW
            if wrapped {
                answer = measure(maxW)
                if role == .balanced {
                    var lo: Float = 0, hi = answer.x
                    while hi.isFinite, hi - lo > 1 {
                        let mid = (lo + hi) * 0.5
                        guard mid > lo, mid < hi else { break }
                        let candidate = measure(mid)
                        if candidate.y > answer.y + 0.5 {
                            lo = mid
                        } else {
                            hi = mid
                            answer.x = candidate.x
                        }
                    }
                }
            }
            word((answer.x.isFinite ? max(0, answer.x) : 0).bitPattern)
            word((answer.y.isFinite ? max(0, answer.y) : 0).bitPattern)
            bytes.append(wrapped ? 1 : 0)
            return bytes
        }
    }
}
