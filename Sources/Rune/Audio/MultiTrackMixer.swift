import Foundation
#if os(Android)
import Android
#endif

public enum SoloMode: Sendable, Equatable { case soloInPlace, soloOverridesMute }
public enum OutputLimiter: Sendable, Equatable { case none, hardClip, softClip }

public enum MixerError: Error, Sendable, Equatable {
    case invalidFormat(String)
    case invalidConfig(String)
    case sampleRateMismatch(expected: UInt32, actual: UInt32)
    case trackNotFound(AudioTrackID)
    case eventQueueFull(capacity: Int)
    case source(ScrubError)
}

public enum MixerEventKind: Sendable, Equatable {
    case setGain(Float), setPan(Float), setMute(Bool), setSolo(Bool)
}

public struct MixerEvent: Sendable, Equatable {
    public let sampleFrame: UInt64
    public let trackID: AudioTrackID
    public let kind: MixerEventKind

    public init(sampleFrame: UInt64, trackID: AudioTrackID, kind: MixerEventKind) {
        self.sampleFrame = sampleFrame
        self.trackID = trackID
        self.kind = kind
    }
}

public struct MixerConfig: Sendable, Equatable {
    public let sampleRate: UInt32
    public let channels: UInt16
    public let maxBlockFrames: Int
    public let maxEvents: Int
    public let soloMode: SoloMode
    public let limiter: OutputLimiter
    public let rampFrames: Int
    public let masterGain: Float

    public init(sampleRate: UInt32, channels: UInt16, maxBlockFrames: Int = 2_048, maxEvents: Int = 1_024,
                soloMode: SoloMode = .soloInPlace, limiter: OutputLimiter = .none,
                rampFrames: Int = 0, masterGain: Float = 1) throws {
        do { try validateScrubFormat(sampleRate, channels) }
        catch { throw MixerError.invalidFormat(String(describing: error)) }
        guard maxEvents >= 0 else { throw MixerError.invalidConfig("Negative event capacity") }
        self.sampleRate = sampleRate
        self.channels = channels
        self.maxBlockFrames = min(max(maxBlockFrames, 1), 16_384)
        self.maxEvents = maxEvents
        self.soloMode = soloMode
        self.limiter = limiter
        self.rampFrames = min(max(0, rampFrames), 1_024)
        self.masterGain = masterGain.isFinite ? min(4, max(0, masterGain)) : 1
    }
}

/// Mixes random-access tracks on the shared sample timeline. Automation events split
/// blocks at exact sample boundaries. Only one scratch buffer is needed for all tracks.
public struct MultiTrackMixer: Sendable {
    public let config: MixerConfig
    private var nextID: UInt64 = 1
    private var tracks: [MixerTrack] = []
    private var events: [MixerEvent] = []
    private var scratch: [Float]
    public private(set) var masterGain: Float
    public private(set) var isMasterMuted = false

    public init(config: MixerConfig) {
        self.config = config
        masterGain = config.masterGain
        scratch = Array(repeating: 0, count: config.maxBlockFrames * Int(AUDIO_MAX_CHANNELS))
        events.reserveCapacity(min(config.maxEvents, 65_536))
    }

    public var sampleRate: UInt32 { config.sampleRate }
    public var channels: UInt16 { config.channels }
    public var trackCount: Int { tracks.count }
    public var pendingEventCount: Int { events.count }
    public var scratchBytes: Int { scratch.count * MemoryLayout<Float>.size }
    public var anySolo: Bool { tracks.contains { $0.handle.isSolo } }

    public mutating func setMasterGain(_ gain: Float) {
        if gain.isFinite { masterGain = min(max(gain, 0), 4) }
    }

    public mutating func setMasterMuted(_ muted: Bool) { isMasterMuted = muted }

    @discardableResult
    public mutating func addTrack(_ source: any PcmWindowSource, config: TrackConfig = .init()) throws -> TrackHandle {
        let rate = source.sampleRate, count = source.channels
        do { try validateScrubFormat(rate, count) }
        catch { throw MixerError.invalidFormat(String(describing: error)) }
        guard rate == sampleRate else { throw MixerError.sampleRateMismatch(expected: sampleRate, actual: rate) }
        let handle = try TrackHandle(AudioTrackID(rawValue: nextID), config)
        tracks.append(MixerTrack(handle: handle, source: source, channels: Int(count)))
        nextID += 1
        return handle
    }

    public mutating func removeTrack(_ id: AudioTrackID) throws {
        guard let i = tracks.firstIndex(where: { $0.handle.id == id }) else { throw MixerError.trackNotFound(id) }
        tracks.remove(at: i)
        events.removeAll { $0.trackID == id }
    }

    public func trackHandle(_ id: AudioTrackID) -> TrackHandle? {
        tracks.first { $0.handle.id == id }?.handle
    }

    /// Store events in reverse order so the render path only ever pops the last
    /// element. Insertion before equal timestamps preserves FIFO order on playback.
    public mutating func scheduleEvent(_ event: MixerEvent) throws {
        guard trackHandle(event.trackID) != nil else { throw MixerError.trackNotFound(event.trackID) }
        guard events.count < config.maxEvents else { throw MixerError.eventQueueFull(capacity: config.maxEvents) }
        var lower = 0
        var upper = events.count
        while lower < upper {
            let pivot = lower + (upper - lower) / 2
            if events[pivot].sampleFrame > event.sampleFrame { lower = pivot + 1 }
            else { upper = pivot }
        }
        events.insert(event, at: lower)
    }

    public mutating func clearScheduledEvents() { events.removeAll(keepingCapacity: true) }

    @discardableResult
    public mutating func mixBlock(startFrame: UInt64, into output: inout [Float]) throws -> Int {
        try output.withUnsafeMutableBufferPointer { try mixBlock(startFrame: startFrame, into: $0) }
    }

    @discardableResult
    public mutating func mixBlock(startFrame: UInt64, into output: UnsafeMutableBufferPointer<Float>) throws -> Int {
        let ch = Int(config.channels)
        guard output.count.isMultiple(of: ch) else { throw MixerError.invalidFormat("Incomplete output frame") }
        output.update(repeating: 0)
        let frames = output.count / ch
        let end = startFrame + min(UInt64(frames), UInt64.max - startFrame)
        var cursor = startFrame
        var offset = 0
        while cursor < end {
            while let event = events.last, event.sampleFrame <= cursor {
                events.removeLast()
                trackHandle(event.trackID)?.apply(event.kind)
            }
            let stop = min(end, events.last?.sampleFrame ?? end)
            let count = min(config.maxBlockFrames, Int(stop - cursor))
            let samples = count * ch
            let destination = UnsafeMutableBufferPointer(rebasing: output[offset..<(offset + samples)])
            let soloing = anySolo
            for i in tracks.indices {
                try tracks[i].mix(startFrame: cursor, count: count, soloing: soloing,
                                  config: config, scratch: &scratch, output: destination)
            }
            cursor += UInt64(count)
            offset += samples
        }
        let master = isMasterMuted ? 0 : masterGain
        if master == 0 {
            output.update(repeating: 0)
            return frames
        }
        let applyGain = abs(master - 1) > Float.ulpOfOne
        for i in output.indices {
            let scaled = applyGain ? output[i] * master : output[i]
            let value: Float = scaled.isFinite ? scaled : 0
            switch config.limiter {
            case .none: output[i] = value
            case .hardClip: output[i] = min(1, max(-1, value))
            case .softClip: output[i] = tanh(value)
            }
        }
        return frames
    }
}
