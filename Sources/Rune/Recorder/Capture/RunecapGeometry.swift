extension Runecap {
    /// Geometry and opacity use independent, signed fixed-point units. Keeping them
    /// inline avoids a heap allocation for every delta during replay.
    public struct Quantized: Sendable, Equatable {
        public var rect: SIMD4<Int32>
        public var opacity: Int32

        public init(rect: SIMD4<Int32> = .zero, opacity: Int32 = 0) {
            self.rect = rect
            self.opacity = opacity
        }

        public init(_ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32, _ opacity: Int32) {
            self.init(rect: SIMD4(x, y, width, height), opacity: opacity)
        }

        public var rectPt: SIMD4<Float> { SIMD4<Float>(rect) / 100 }
        public var alpha: Float { Float(opacity) / 1000 }

        subscript(index: Int) -> Int32 {
            get { index == 4 ? opacity : rect[index] }
            set {
                if index == 4 { opacity = newValue }
                else { rect[index] = newValue }
            }
        }
    }

    public struct TimelineElement: Sendable, Equatable {
        public var id: UInt32
        public var staticName: String?
        /// State immediately before the first retained frame.
        public var initialQ: Quantized?
        public init(id: UInt32, staticName: String? = nil, initialQ: Quantized? = nil) {
            self.id = id
            self.staticName = staticName
            self.initialQ = initialQ
        }
    }

    public struct TimelineDelta: Sendable, Equatable {
        public var id: UInt32
        /// Bits 0...4 correspond to x, y, width, height and opacity. Zero removes the node.
        public var mask: UInt8
        public var values: Quantized
        public var jump: Bool
        public init(id: UInt32, mask: UInt8, values: Quantized = .init(), jump: Bool = false) {
            self.id = id
            self.mask = mask
            self.values = values
            self.jump = jump
        }

        public func applying(to previous: Quantized?) -> Quantized? {
            if mask == 0 { return nil }
            if mask == 31 { return values }
            var result = previous ?? Quantized()
            for bit in 0..<5 where mask & (1 << bit) != 0 { result[bit] = values[bit] }
            return result
        }
    }

    public struct TimelineFrame: Sendable, Equatable {
        public var relMS: Double
        public var deltas: [TimelineDelta]
        public init(relMS: Double, deltas: [TimelineDelta]) {
            self.relMS = relMS
            self.deltas = deltas
        }
    }

    public struct SemanticFlags: Sendable, Equatable {
        public struct Bits: OptionSet, Sendable, Equatable {
            public let rawValue: UInt16
            public init(rawValue: UInt16) { self.rawValue = rawValue }
            public static let focusable = Bits(rawValue: 1 << 0)
            public static let focused = Bits(rawValue: 1 << 1)
            public static let focusVisible = Bits(rawValue: 1 << 2)
            public static let inert = Bits(rawValue: 1 << 3)
            public static let exiting = Bits(rawValue: 1 << 4)
            public static let moving = Bits(rawValue: 1 << 5)
            public static let clips = Bits(rawValue: 1 << 6)
            public static let scrolling = Bits(rawValue: 1 << 7)
            public static let itemSelected = Bits(rawValue: 1 << 8)
            public static let busy = Bits(rawValue: 1 << 9)
            public static let secure = Bits(rawValue: 1 << 10)
            public static let scrollX = Bits(rawValue: 1 << 11)
            public static let scrollY = Bits(rawValue: 1 << 12)
            public static let materialFallback = Bits(rawValue: 1 << 13)
            public static let hasBlur = Bits(rawValue: 1 << 14)
            public static let hasBackdropBlur = Bits(rawValue: 1 << 15)
        }
        public var bits: Bits
        public var expanded: Bool?
        public var level: UInt32?
        public var secure: Bool { bits.contains(.secure) }
        public init(_ bits: Bits = [], expanded: Bool? = nil, level: UInt32? = nil) {
            self.bits = bits
            self.expanded = expanded
            self.level = level
        }
    }

    public struct SemanticNode: Sendable, Equatable {
        public var id: UInt32
        public var parent: UInt32?
        public var role: String
        public var staticName: String?
        public var rectQ: SIMD4<Int32>
        public var opacityQ: Int32
        public var flags: SemanticFlags
        public var geometry: Quantized { Quantized(rect: rectQ, opacity: opacityQ) }

        public init(id: UInt32, parent: UInt32? = nil, role: String, staticName: String? = nil,
                    rectQ: SIMD4<Int32> = .zero, opacityQ: Int32 = 1000, flags: SemanticFlags = .init()) {
            self.id = id
            self.parent = parent
            self.role = role
            self.staticName = staticName
            self.rectQ = rectQ
            self.opacityQ = opacityQ
            self.flags = flags
        }
    }

    public struct SemanticSnapshot: Sendable, Equatable {
        public var revision: UInt64
        public var nodes: [SemanticNode]
        public init(revision: UInt64 = 0, nodes: [SemanticNode] = []) {
            self.revision = revision
            self.nodes = nodes
        }
    }

    public struct SemanticNodeUpdate: Sendable, Equatable {
        public var node: SemanticNode
        public var changedFields: [String]
        public init(node: SemanticNode, changedFields: [String]) {
            self.node = node
            self.changedFields = changedFields
        }
    }

    public struct SemanticDelta: Sendable, Equatable {
        public var baseRevision: UInt64
        public var revision: UInt64
        public var added: [SemanticNode]
        public var updated: [SemanticNodeUpdate]
        public var removed: [UInt32]
        public init(baseRevision: UInt64, revision: UInt64, added: [SemanticNode] = [],
                    updated: [SemanticNodeUpdate] = [], removed: [UInt32] = []) {
            self.baseRevision = baseRevision
            self.revision = revision
            self.added = added
            self.updated = updated
            self.removed = removed
        }
    }
}
