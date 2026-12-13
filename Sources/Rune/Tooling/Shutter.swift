import Foundation

/// Temporal supersampling for headless capture. Each output frame integrates
/// evenly spaced midpoint samples over the requested fraction of a frame.
public struct Shutter: Sendable, Equatable {
    public static let maxSamples: UInt32 = 64
    public static let defaultAngle: Double = 180
    public var samples: UInt32
    public var angle: Double

    public init(samples: UInt32 = 1, angle: Double = Self.defaultAngle) {
        self.samples = samples
        self.angle = angle
    }

    public static func samples(_ count: UInt32) -> Self { .init(samples: count) }
    public var isActive: Bool { samples > 1 }
    public var exposureFraction: Double { angle / 360 }

    public func validate() throws {
        guard (1...Self.maxSamples).contains(samples) else {
            throw ToolingError.invalidArgument("--shutter samples must be an integer in 1..=\(Self.maxSamples), got \(samples)")
        }
        guard angle.isFinite, angle > 0, angle <= 360 else {
            throw ToolingError.invalidArgument("--shutter angle must be finite in (0, 360] degrees, got \(angle)")
        }
    }

    public static func parse(_ spec: String) throws -> Self {
        let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard (1...2).contains(parts.count), !parts.contains("") else {
            throw ToolingError.invalidArgument("--shutter expects N or N:ANGLE (samples in 1..=\(maxSamples), angle in (0, 360]): \(spec)")
        }
        guard let count = UInt32(parts[0]) else {
            throw ToolingError.invalidArgument("--shutter expects an integer sample count in 1..=\(maxSamples), got \(spec)")
        }
        guard let angle = parts.count == 1 ? defaultAngle : Double(parts[1]) else {
            throw ToolingError.invalidArgument("--shutter angle must be a number in (0, 360] degrees, got \(spec)")
        }
        let result = Self(samples: count, angle: angle)
        try result.validate()
        return result
    }

    private func offset(_ sample: UInt32) -> Double {
        (Double(sample) + 0.5) / Double(samples) * exposureFraction
    }

    func sampleTime(frameIndex: UInt64, sampleIndex: UInt32, fps: Double) -> Double {
        (Double(frameIndex) + offset(sampleIndex)) / fps
    }

    func sampleTime(from start: Double, sampleIndex: UInt32, fps: Double) -> Double {
        start + offset(sampleIndex) / fps
    }
}
