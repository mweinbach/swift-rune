@_exported import struct Rune.FrameFastPaths
@_exported import struct Rune.RemountBlockerCounts
@_exported import struct Rune.CrossBoundaryCounts
@_exported import struct Rune.RemountFastPathSnapshot
@_exported import struct Rune.UploadFastPathSnapshot
@_exported import struct Rune.UploadRejectCounts
@_exported import struct RunePerf.BinRange
@_exported import enum RunePerf.BudgetVerdict
@_exported import struct RunePerf.CacheCounts
@_exported import struct RunePerf.LatencyHistogram
@_exported import enum RunePerf.Quantile
@_exported import struct RunePerf.ThreadTraffic
@_exported import struct RunePerf.Usage
import let RunePerf.latencyWindow

/// The monitor cannot warm beyond the histogram’s rolling frame count.
public let maxMinimumSamples = UInt16(latencyWindow)
public let defaultExportCapacity = 2_000
public let defaultQuietAttemptThresholdUs: UInt32 = 500

public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case zeroWorkBudget
    case invalidMinimumSamples
    case invalidRateThreshold

    public var description: String {
        switch self {
        case .zeroWorkBudget: "work_budget must be greater than zero"
        case .invalidMinimumSamples: "minimum_samples must be within 1..=\(maxMinimumSamples)"
        case .invalidRateThreshold: "rate thresholds must be finite and non-negative"
        }
    }
}

/// Sampling and export limits for one monitored window.
public struct MonitorConfig: Equatable, Sendable {
    public var workBudget: Duration
    public var minimumSamples: UInt16
    public var unchangedHzThreshold: Double
    public var quietDrawnHz: Double
    public var peakHold: Duration
    public var exportCapacity: Int
    public var quietAttemptThresholdUs: UInt32

    public init(
        workBudget: Duration = .milliseconds(5),
        minimumSamples: UInt16 = 200,
        unchangedHzThreshold: Double = 10,
        quietDrawnHz: Double = 1,
        peakHold: Duration = .milliseconds(1_500),
        exportCapacity: Int = defaultExportCapacity,
        quietAttemptThresholdUs: UInt32 = defaultQuietAttemptThresholdUs
    ) {
        self.workBudget = workBudget
        self.minimumSamples = minimumSamples
        self.unchangedHzThreshold = unchangedHzThreshold
        self.quietDrawnHz = quietDrawnHz
        self.peakHold = max(.zero, peakHold)
        self.exportCapacity = max(0, exportCapacity)
        self.quietAttemptThresholdUs = quietAttemptThresholdUs
    }

    public func validate() throws(ConfigError) {
        guard workBudget > .zero else { throw .zeroWorkBudget }
        guard (1...maxMinimumSamples).contains(minimumSamples) else { throw .invalidMinimumSamples }
        guard unchangedHzThreshold.isFinite, unchangedHzThreshold >= 0,
              quietDrawnHz.isFinite, quietDrawnHz >= 0 else { throw .invalidRateThreshold }
    }
}
