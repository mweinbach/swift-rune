extension RunecapJSONReader {
    mutating func size() throws -> Int {
        guard let size = Int(exactly: try int() as UInt64) else { throw Error.invalidPayload("size overflow") }
        return size
    }

    mutating func reason() throws -> Runecap.TruncationReason {
        guard let reason = Runecap.TruncationReason(rawValue: try string()) else {
            throw Error.invalidPayload("unknown truncation reason")
        }
        return reason
    }

    mutating func bits() throws -> Runecap.SemanticFlags.Bits {
        .init(rawValue: UInt16(truncatingIfNeeded: try int() as UInt32))
    }

    mutating func viewport() throws -> SIMD2<Float> {
        try tuple { c in
            let width = try c.float()
            try c.expect(44)
            return SIMD2(width, try c.float())
        }
    }

    mutating func rect() throws -> SIMD4<Int32> {
        try tuple { c in
            var rect = SIMD4<Int32>.zero
            for i in 0..<4 {
                if i != 0 { try c.expect(44) }
                rect[i] = try c.int()
            }
            return rect
        }
    }

    mutating func quantized(mask: UInt8 = 31) throws -> Runecap.Quantized {
        try tuple { c in
            var value = Runecap.Quantized()
            var first = true
            for i in 0..<5 where mask & (1 << i) != 0 {
                if !first { try c.expect(44) }
                value[i] = try c.int()
                first = false
            }
            return value
        }
    }

    mutating func frameInterval() throws -> Runecap.FrameInterval {
        try tuple { c in
            let index: UInt64 = try c.int()
            try c.expect(44)
            let ms = try c.float()
            guard ms >= 0 else { throw Error.invalidPayload("negative interval") }
            return .init(frameIndex: index, dtMS: ms)
        }
    }

    mutating func timelineFrame() throws -> Runecap.TimelineFrame {
        try tuple { c in
            let ms = try c.double()
            try c.expect(44)
            let deltas: [Runecap.TimelineDelta] = try c.array("deltas", max: Runecap.maxElements) {
                try $0.tuple { d in
                    let id: UInt32 = try d.int()
                    try d.expect(44)
                    let mask: UInt8 = try d.int()
                    guard mask < 32 else { throw Error.invalidPayload("delta mask exceeds 5 bits") }
                    try d.expect(44)
                    let jump = try d.int() as UInt64 != 0
                    try d.expect(44)
                    return .init(id: id, mask: mask, values: try d.quantized(mask: mask), jump: jump)
                }
            }
            return .init(relMS: ms, deltas: deltas)
        }
    }

    mutating func observedEvent() throws -> Runecap.ObservedEvent {
        try tuple { c in
            let index: UInt32 = try c.int()
            try c.expect(44)
            let tag = try c.string()
            try c.expect(44)
            let a: Int64 = try c.int()
            try c.expect(44)
            let b: Int64 = try c.int()
            func uint(_ value: Int64) throws -> UInt32 {
                guard let u = UInt32(exactly: value) else { throw Error.invalidPayload("invalid size") }
                return u
            }
            let kind: Runecap.EventKind = switch tag {
            case "ptr_btn": .pointerButton(pressed: a != 0)
            case "ptr_move": .pointerMove
            case "wheel": .wheel
            case "touch": .touch
            case "gesture": .gesture
            case "focused": .focused(a != 0)
            case "occluded": .occluded(a != 0)
            case "resized": .resized(width: try uint(a), height: try uint(b))
            case "scale": .scaleFactorChanged(scaleQ: try uint(a))
            case "close_req": .closeRequested
            default: throw Error.invalidPayload("unknown event kind")
            }
            return .init(frameIndex: index, kind: kind)
        }
    }
}
