#if canImport(CRuneMedia) && (os(Windows) || os(Linux))
import CRuneMedia
import Dispatch
import Foundation

internal enum RecorderBackend {
    static func permission() -> MicPermission {
        switch rune_mic_permission() {
        case 1: return .granted
        case -1: return .denied
        case -2: return .restricted
        default: return .undetermined
        }
    }

    static func preflight() -> Result<Void, RecorderError> { .success(()) }
    static func requestPermission(_ callback: @escaping @Sendable (MicPermission) -> Void) {
        callback(permission())
    }

    static func start(shared: RecorderShared, attempt: UInt64, url: URL,
                      options: RecorderOptions) -> Result<RecorderBackendSession, RecorderError> {
        .success(startCapture(shared: shared, attempt: attempt, url: url, options: options, synthetic: false))
    }

    static func inputError(_ error: AudioInputError, deviceId: String?) -> RecorderError {
        switch error {
        case .deviceNotFound(let reason):
            if let deviceId { return RecorderError("input device '\(deviceId)' was not found") }
            if reason.contains("no default") { return "no microphone is connected" }
            return RecorderError("no microphone is connected: \(reason)")
        case .permissionDenied(let reason):
            let detail = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty { return "microphone access is denied" }
            return RecorderError("microphone access is denied: \(detail)")
        case .invalidConfig(let reason):
            return RecorderError("invalid recording settings: \(reason)")
        case .unsupported:
            return "recording isn't supported on this platform"
        case .openFailed(let reason):
            return RecorderError("couldn't start recording from the microphone: \(reason)")
        }
    }

    static func startCapture(shared: RecorderShared, attempt: UInt64, url: URL,
                             options: RecorderOptions, synthetic: Bool,
                             input: AudioInputStream? = nil) -> RecorderBackendSession {
        let session = RecorderBackendSession()
        var options = options
        // The requested rate stays observable in config(). The capture and sink use the
        // same negotiated rate to keep encoded timestamps, duration and meters in sync.
        if options.format == .opusWebM { options.sampleRate = WebMRecording.sampleRate }
        #if os(Windows)
        if options.format == .aac && options.sampleRate != 44_100 { options.sampleRate = 48_000 }
        #endif
        let capture = DesktopMicCapture(shared: shared, attempt: attempt, url: url,
                                        options: options, session: session)
        let thread = Thread { capture.run(synthetic: synthetic, input: input) }
        thread.name = "rune-recorder"
        thread.start()
        return session
    }
}

/// The encoding thread drains a bounded capture ring. Runtime callbacks have a separate serial
/// queue so a waker can call stop synchronously without waiting for its own capture thread.
private final class DesktopMicCapture: @unchecked Sendable {
    private enum End {
        case stop(RecorderBackendSession.CheckedReply<Result<Double, RecorderError>>)
        case cancel(RecorderBackendSession.CheckedReply<Void>)
        case disappeared(String)
        case ownerReleased
    }

    private weak var shared: RecorderShared?
    private let attempt: UInt64
    private let url: URL
    private let options: RecorderOptions
    private let session: RecorderBackendSession
    private let notifications = DispatchQueue(label: "rune.recorder.events")

    init(shared: RecorderShared, attempt: UInt64, url: URL, options: RecorderOptions, session: RecorderBackendSession) {
        self.shared = shared
        self.attempt = attempt
        self.url = url
        self.options = options
        self.session = session
    }

    private func openStream(synthetic: Bool) throws -> AudioInputStream {
        var config = AudioInputConfig(sampleRate: options.sampleRate, channels: options.channels)
            .bufferDuration(.milliseconds(500))
        if let id = options.deviceId { config = config.deviceId(id) }
        do {
            return try synthetic ? AudioInputDesktop.generatedStream(config) : AudioInputStream.open(config)
        } catch {
            throw RecorderBackend.inputError(error, deviceId: options.deviceId)
        }
    }

    func run(synthetic: Bool, input: AudioInputStream?) {
        RecorderBackend.markRecorderThread()
        do {
            let stream = try input ?? openStream(synthetic: synthetic)
            defer { stream.stop() }
            guard stream.sampleRate() == options.sampleRate && stream.channels() == options.channels else {
                throw RecorderError("invalid recording settings: capture and output formats differ")
            }
            let output = try DesktopRecordingFile(url: url, options: options)
            notifications.async { [weak shared, attempt] in shared?.began(attempt: attempt) }
            let end = try record(stream, output: output)
            if case .cancel(let reply) = end {
                output.close()
                session.complete(.failure(RecorderError("The recording was cancelled")))
                reply.send(())
                return
            }
            let saved = Result { try output.finish() }.mapError { RecorderError(String(describing: $0)) }
            output.close()
            session.complete(saved)
            switch end {
            case .stop(let reply): reply.send(saved)
            case .disappeared(let reason):
                switch saved {
                case .success(let duration):
                    notifications.async { [weak shared, attempt] in
                        shared?.interrupted(attempt: attempt, reason: reason, duration: duration)
                    }
                case .failure(let error): notifyFailure(error)
                }
            case .ownerReleased, .cancel: break
            }
        } catch {
            let failure = RecorderError(String(describing: error))
            session.complete(.failure(failure))
            notifyFailure(failure)
        }
    }

    private func notifyFailure(_ error: RecorderError) {
        notifications.async { [weak shared, attempt] in shared?.beganFailure(attempt: attempt, error: error.message) }
    }

    private func record(_ stream: AudioInputStream, output: DesktopRecordingFile) throws -> End {
        let channels = Int(stream.channels())
        let rate = stream.sampleRate() * UInt32(channels)
        var scratch = [Float](repeating: 0, count: 4096)
        var meter = RecorderMeter()
        var paused = false
        func drain() throws {
            while true {
                let count = stream.tryReadSamples(into: &scratch)
                if count <= 0 { return }
                let frames = count / channels
                if paused || frames == 0 { continue }
                meter.pushSamples(rate: rate, count: frames * channels) { scratch[$0] }
                try output.append(scratch, frames: frames)
            }
        }

        while shared != nil {
            if let command = session.pop(timeout: Recorder.meterInterval) {
                switch command {
                case .stop(let reply):
                    stream.stop()
                    do {
                        if !paused { try drain() }
                    } catch {
                        // The stop command is already out of the queue. Return its own reply
                        // even if writing the last captured packet fails.
                        reply.send(.failure(RecorderError(String(describing: error))))
                        throw error
                    }
                    return .stop(reply)
                case .cancel(let reply):
                    stream.stop()
                    return .cancel(reply)
                case .pause:
                    if !paused {
                        try drain()
                        meter = RecorderMeter()
                        paused = true
                    }
                case .resume:
                    stream.clear()
                    paused = false
                case .synchronize(let reply):
                    reply.send(())
                }
                continue
            }
            try drain()
            if !paused {
                let level = meter.level()
                notifications.async { [weak shared, attempt] in shared?.metered(attempt: attempt, level: level) }
            }
            if case .deviceLost(let reason) = stream.state() {
                stream.stop()
                if !paused { try drain() }
                let detail = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "the input device went away" : reason
                return .disappeared("recording stopped: \(detail)")
            }
        }
        stream.stop()
        if !paused { try drain() }
        return .ownerReleased
    }
}
#endif
