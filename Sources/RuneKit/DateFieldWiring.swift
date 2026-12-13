import Rune

extension DateSegment {
    func digitBounds(maxDay: UInt8) -> SegmentDigitBounds {
        switch self {
        case .year: (4, UInt32(dateValueMinYear), UInt32(dateValueMaxYear), false)
        case .month: (2, 1, 12, false)
        case .day: (2, 1, UInt32(maxDay), false)
        }
    }
}

extension DateFieldState: SegmentEditor {
    typealias Value = DateValue
    typealias Segment = DateSegment
    typealias Spec = DateSpec

    static func segments(_ spec: DateSpec) -> [DateSegment] { dateSegments(spec.order) }
    func digitBounds(_ segment: DateSegment, _ spec: DateSpec) -> SegmentDigitBounds? {
        segment.digitBounds(maxDay: maxDayForCurrent())
    }
    mutating func applyDigit(_ value: UInt32, to segment: DateSegment, _ spec: DateSpec) {
        applySegmentNumber(segment, value)
    }
    mutating func clear(_ segment: DateSegment, _ spec: DateSpec) {
        clearSegment(segment, allowEmpty: spec.allowEmpty)
    }
    mutating func period(_ text: String, _ spec: DateSpec) -> Bool { false }
}
