import Foundation

public enum AndroidSourceSpec: Sendable, Equatable {
    case filePath(String)
    case uri(String)
    case stream(MediaStream)
}

public struct AndroidOpenSpec: Sendable {
    public var source: AndroidSourceSpec
    public var headers: [(name: String, value: String)]
    public var videoEnabled: Bool
    public var muted: Bool
    public var volume: Float
    public var wake: @Sendable () -> Void

    public init(
        source: AndroidSourceSpec, headers: [(name: String, value: String)] = [],
        videoEnabled: Bool, muted: Bool, volume: Float, wake: @escaping @Sendable () -> Void
    ) {
        self.source = source
        self.headers = headers
        self.videoEnabled = videoEnabled
        self.muted = muted
        self.volume = volume
        self.wake = wake
    }
}

public struct AndroidSessionStatus: Sendable, Equatable {
    public var ready: Bool
    public var ended: Bool
    public var seeking: Bool
    public var error: String?
    public var durationUs: Int64
    public var positionUs: Int64
    public var width: UInt32
    public var height: UInt32
    public var rotationDegrees: Int32
    public var fps: Float
    public var hasAudio: Bool

    public init(
        ready: Bool = false, ended: Bool = false, seeking: Bool = false,
        error: String? = nil, durationUs: Int64 = -1, positionUs: Int64 = 0, width: UInt32 = 0,
        height: UInt32 = 0, rotationDegrees: Int32 = 0, fps: Float = 0, hasAudio: Bool = false
    ) {
        self.ready = ready
        self.ended = ended
        self.seeking = seeking
        self.error = error
        self.durationUs = durationUs
        self.positionUs = positionUs
        self.width = width
        self.height = height
        self.rotationDegrees = rotationDegrees
        self.fps = fps
        self.hasAudio = hasAudio
    }

    public func metadata(kind: MediaKind) throws -> VideoMeta {
        if let error { throw AndroidMediaError(error) }
        let size: (UInt32, UInt32)?
        if kind == .video {
            try AndroidMedia.validateFrameDimensions(width: width, height: height)
            size = AndroidMedia.orientation(degrees: rotationDegrees).upright(width: width, height: height)
        } else {
            size = nil
        }
        return VideoMeta(
            kind: kind, duration: durationUs > 0 ? AndroidMedia.seconds(durationUs) : nil,
            size: size, hasSound: hasAudio, reportedFrameDuration: AndroidMedia.frameDuration(fps)
        )
    }
}

public protocol AndroidPlayerSession: AnyObject, Sendable {
    func status() -> AndroidSessionStatus
    func setRate(_ rate: Float)
    func setVolume(_ volume: Float)
    func setMuted(_ muted: Bool)
    func seek(to positionUs: Int64, exact: Bool)
    func restart(rate: Float)
    func takeFrame() throws -> AndroidDecodedFrame?
    func pauseForBackground()
    func close()
}

public protocol AndroidPlayerFactory: Sendable {
    func open(_ spec: AndroidOpenSpec) throws -> any AndroidPlayerSession
    func probeMetadata(
        _ source: AndroidSourceSpec, headers: [(name: String, value: String)], videoEnabled: Bool
    ) throws -> AndroidSessionStatus
    func decodeStill(
        _ source: AndroidSourceSpec, headers: [(name: String, value: String)], atUs: Int64
    ) throws -> AndroidDecodedFrame
}

extension AndroidMedia {
    static func microseconds(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let us = (seconds * 1_000_000).rounded()
        return us >= Double(Int64.max) ? .max : Int64(us)
    }

    static func seconds(_ us: Int64) -> Double? {
        us < 0 ? nil : Double(us) / 1_000_000
    }

    static func frameDuration(_ fps: Float) -> Double? {
        fps.isFinite && fps > 0 && fps <= 1000 ? 1 / Double(fps) : nil
    }

    static func orientation(degrees: Int32) -> Orient {
        switch ((degrees % 360) + 360) % 360 {
        case 90: .rotate90CW
        case 180: .rotate180
        case 270: .rotate270CW
        default: .up
        }
    }

    static func gain(muted: Bool, volume: Float) -> Float {
        muted || !volume.isFinite ? 0 : min(1, max(0, volume))
    }

    static func sanitizeRate(_ rate: Float) -> Float {
        rate.isFinite && rate > 0 ? min(64, max(0.01, rate)) : 1
    }

    enum FrameTiming: Equatable {
        case presentNow, waitMs(Int), dropLate
    }

    static func frameTiming(ptsUs: Int64, clockUs: Int64, rate: Float) -> FrameTiming {
        let (delta, overflow) = ptsUs.subtractingReportingOverflow(clockUs)
        if overflow { return ptsUs < 0 ? .dropLate : .waitMs(5000) }
        if delta < -45_000 { return .dropLate }
        if delta <= 2_000 { return .presentNow }
        let wait = (Double(delta) / Double(sanitizeRate(rate)) / 1000).rounded()
        return wait > 0 ? .waitMs(Int(min(5000, wait))) : .presentNow
    }

    static func validateHeaders(_ headers: [(name: String, value: String)]) throws {
        for (name, value) in headers {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 || $0 == 58 }) else {
                throw AndroidMediaError("invalid HTTP request header name")
            }
            if value.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) {
                throw AndroidMediaError("invalid HTTP request header value for '\(name)'")
            }
        }
    }

    static func validateURL(_ input: String) throws -> String {
        let url = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw AndroidMediaError("media URL is empty") }
        guard !url.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
            throw AndroidMediaError("media URL contains invalid control characters")
        }
        guard let separator = url.range(of: "://") else {
            throw AndroidMediaError("media URL is missing a scheme")
        }
        let tail = url[separator.upperBound...]
        switch url[..<separator.lowerBound].lowercased() {
        case "http", "https", "content":
            guard !tail.isEmpty else { throw AndroidMediaError("media URL has an empty host") }
            return url
        case "file":
            if tail.hasPrefix("/") { return url }
            if tail.hasPrefix("localhost/") { return "file:///" + tail.dropFirst("localhost/".count) }
            throw AndroidMediaError("unsupported file URL host (only local file:/// URLs are allowed)")
        default:
            throw AndroidMediaError("unsupported media URL scheme")
        }
    }

    static func resolve(
        _ source: MediaSource, headers: [(name: String, value: String)], checkFile: Bool = true
    ) throws -> AndroidSourceSpec {
        try validateHeaders(headers)
        switch source {
        case .file(let url):
            let path = url.path
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !path.utf8.contains(0) else {
                throw AndroidMediaError("invalid media file path")
            }
            #if !os(WASI)
            if checkFile {
                let info = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
                guard info[.type] as? FileAttributeType == .typeRegular else {
                    throw AndroidMediaError("not a file: \(path)")
                }
            }
            #endif
            return .filePath(path)
        case .url(let url):
            return .uri(try validateURL(url.absoluteString))
        case .stream(let stream):
            guard stream.length > 0 else { throw AndroidMediaError("media stream is empty") }
            return .stream(stream)
        }
    }

    /// Deterministic command gate shared by JNI implementations and tests.
    /// A close consumes a session once, even if it races a worker failure.
    enum SessionState: Equatable {
        case idle, opening, ready(playing: Bool, seeking: Bool), backgroundPaused(resumePlaying: Bool)
        case ended, failed, closed

        enum Event {
            case open, prepared, setRate(Float), seekStart(Int64), seekComplete, endOfStream
            case backgroundStop, foregroundResume, fail, close
        }

        enum Action: Equatable {
            case none, startOpen, applyRate(Float), beginSeek(Int64), finishSeek
            case pauseAudioAndDecode, resumeAfterBackground, stopAndRelease
        }

        mutating func step(_ event: Event) -> Action {
            if self == .closed { return .none }
            switch event {
            case .close:
                self = .closed
                return .stopAndRelease
            case .fail:
                self = .failed
                return .stopAndRelease
            case .open where self == .idle:
                self = .opening
                return .startOpen
            case .prepared where self == .opening:
                self = .ready(playing: false, seeking: false)
            case .setRate(let rate):
                let playing = rate.isFinite && rate > 0
                switch self {
                case .ready(_, let seeking):
                    self = .ready(playing: playing, seeking: seeking)
                    return .applyRate(playing ? AndroidMedia.sanitizeRate(rate) : 0)
                case .ended where playing:
                    self = .ready(playing: true, seeking: false)
                    return .applyRate(AndroidMedia.sanitizeRate(rate))
                case .backgroundPaused:
                    self = .backgroundPaused(resumePlaying: playing)
                default: break
                }
            case .seekStart(let target):
                switch self {
                case .ready(let playing, _): self = .ready(playing: playing, seeking: true)
                case .ended: self = .ready(playing: false, seeking: true)
                default: return .none
                }
                return .beginSeek(max(0, target))
            case .seekComplete:
                if case .ready(let playing, true) = self {
                    self = .ready(playing: playing, seeking: false)
                    return .finishSeek
                }
            case .endOfStream:
                if case .ready = self { self = .ended; return .pauseAudioAndDecode }
            case .backgroundStop:
                if case .ready(let playing, _) = self {
                    self = .backgroundPaused(resumePlaying: playing)
                    return .pauseAudioAndDecode
                }
            case .foregroundResume:
                if case .backgroundPaused(let resume) = self {
                    self = .ready(playing: resume, seeking: false)
                    if resume { return .resumeAfterBackground }
                }
            default: break
            }
            return .none
        }
    }
}
