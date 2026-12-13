import Foundation

extension LaunchMarks {
    /// A matched begin/end pair in the launch timeline.
    public struct Span: Equatable, Sendable {
        public let name: String
        public let begin: Date
        public let end: Date

        public init(name: String, begin: Date, end: Date) {
            self.name = name
            self.begin = begin
            self.end = end
        }

        public var duration: TimeInterval { max(0, end.timeIntervalSince(begin)) }
        public func contains(_ instant: Date) -> Bool { begin <= instant && instant <= end }
    }

    // Existing LaunchMarks clients consume Date. Advance a single wall
    // clock origin with monotonic elapsed time to survive clock resets.
    private static let spanOrigin = (date: Date(), uptime: RuneExecutionContext.hostUptime)

    static func spanNow() -> Date {
        let origin = spanOrigin
        return origin.date.addingTimeInterval(RuneExecutionContext.hostUptime - origin.uptime)
    }

    public func spanStart() -> Date? { spansOn() ? Self.spanNow() : nil }

    public func spanEnd(_ begin: Date?, _ names: (String, String)) {
        guard let begin else { return }
        markAt(names.0, at: begin)
        markAt(names.1, at: Self.spanNow())
    }

    /// Always run the step. Recording is opt-in, and each name records
    /// its first observation, as with an ordinary launch mark.
    @discardableResult
    public func timed<Value>(_ names: (String, String), _ step: () throws -> Value) rethrows -> Value {
        let start = spanStart()
        let result = try step()
        spanEnd(start, names)
        return result
    }

    public func spanNote(_ key: String, _ value: String) {
        if spansOn() { note(key, value) }
    }

    public func spans() -> [Span] { Self.pairSpans(marks()) }

    public static func pairSpans(_ marks: [(name: String, date: Date)]) -> [Span] {
        var ends: [String: Date] = [:]
        for (name, when) in marks where name.hasSuffix(".end") {
            let key = String(name.dropLast(4))
            if ends[key] == nil { ends[key] = when }
        }
        var result: [Span] = []
        for (name, begin) in marks where name.hasSuffix(".begin") {
            let key = String(name.dropLast(6))
            if let end = ends[key] { result.append(Span(name: key, begin: begin, end: end)) }
        }
        result.sort {
            if $0.begin != $1.begin { return $0.begin < $1.begin }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.name.utf8.lexicographicallyPrecedes($1.name.utf8)
        }
        return result
    }

    public static func spanStart() -> Date? { shared.spanStart() }
    public static func spanEnd(_ begin: Date?, _ names: (String, String)) { shared.spanEnd(begin, names) }
    public static func spanNote(_ key: String, _ value: String) { shared.spanNote(key, value) }
    public static func spans() -> [Span] { shared.spans() }
    @discardableResult
    public static func timed<Value>(_ names: (String, String), _ step: () throws -> Value) rethrows -> Value {
        try shared.timed(names, step)
    }
}
